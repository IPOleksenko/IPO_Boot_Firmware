#include "romstage_hw.h"

/* SMBus host controller I/O register offsets */
#define SMBUS_HST_STS       0x00u
#define SMBUS_HST_CNT       0x02u
#define SMBUS_HST_CMD       0x03u
#define SMBUS_XMIT_SLVA     0x04u
#define SMBUS_HST_D0        0x05u

#define SMBUS_STS_BUSY      0x01u
#define SMBUS_STS_INTR      0x02u
#define SMBUS_STS_ERR_MASK  0x1Cu

/* Avoid 0x0500..0x051F (reserved bios debug/config ports),
 * 0x0600 (ACPI PMBASE), and 0xC000..0xEFFF (bios PCI I/O allocator). */
#define SMBUS_DEFAULT_IO    0x0B00u

/* Legacy host bridge SDRAM/DRAM timing registers */
#define I440_DRAMC          0x57u
#define I440_DRAMT          0x58u /* i440FX DRAMT (0x68 is FDHC!) */
#define I440_DRB0           0x60u
#define I440_RPS            0x74u
#define I440_SDRAMC         0x76u
#define I440_PGPOL          0x78u

#define SDRAMC_NORMAL       0x0000u
#define SDRAMC_NOP          0x0020u
#define SDRAMC_PRECHARGE    0x0040u
#define SDRAMC_MRS          0x0060u
#define SDRAMC_CBR_REFRESH  0x0080u

/* PCIe host bridge memory controller registers */
#define Q35_MCHBAR_LO       0x48u
#define Q35_MCHBAR_HI       0x4Cu
#define Q35_PCIEXBAR_LO     0x60u
#define Q35_PCIEXBAR_HI     0x64u
#define Q35_DRC             0x7Cu
#define Q35_TOM             0xA0u
#define Q35_TOLUD           0xB0u

typedef struct {
    uint32_t mb;
    uint8_t  ranks;
    uint8_t  pad[3];
} spd_slot_t;

typedef struct {
    spd_slot_t *slots;
    uint32_t    slot_cap;
    uint32_t    slot_count;
    uint32_t    total_mb;
    uint32_t    dimm_count;
    uint8_t     mem_type;
    uint8_t     cl_max;
    uint8_t     trcd_ns;
    uint8_t     trp_ns;
    uint8_t     tras_ns;
} spd_summary_t;

static uint8_t spd_set_slot_info(spd_summary_t *spd, uint32_t slot, uint32_t mb, uint8_t ranks) {
    if (!spd) return 0u;
    if (slot >= spd->slot_cap) {
        uint32_t new_cap = (spd->slot_cap > 0u) ? spd->slot_cap : 8u;
        while (new_cap <= slot) new_cap *= 2u;
        spd_slot_t *nb = (spd_slot_t *)rs_realloc(spd->slots, (size_t)new_cap * sizeof(spd_slot_t));
        if (!nb) return 0u;
        for (uint32_t i = spd->slot_cap; i < new_cap; i++) {
            nb[i].mb = 0u;
            nb[i].ranks = 0u;
            nb[i].pad[0] = 0u;
            nb[i].pad[1] = 0u;
            nb[i].pad[2] = 0u;
        }
        spd->slots = nb;
        spd->slot_cap = new_cap;
    }
    spd->slots[slot].mb = mb;
    spd->slots[slot].ranks = (ranks == 0u) ? 1u : ranks;
    if (slot + 1u > spd->slot_count) {
        spd->slot_count = slot + 1u;
    }
    return 1u;
}

static uint8_t smbus_probe_cb(uint8_t bus, uint8_t dev, uint8_t fn, uint32_t id, void *ctx) {
    uint16_t *out_io = (uint16_t *)ctx;
    uint16_t vid = (uint16_t)(id & 0xFFFFu);
    uint16_t did = (uint16_t)(id >> 16);
    uint32_t cls = pci_read32(bus, dev, fn, 0x08u);
    uint8_t base_cls = (uint8_t)(cls >> 24);
    uint8_t sub_cls = (uint8_t)((cls >> 16) & 0xFFu);
    /* PIIX4/PIIX4E (8086:7113) exposes SMBus inside its PM function (class 0x06/0x80),
     * not class 0x0C/0x05; accept both. */
    uint8_t is_piix4_smbus = (vid == 0x8086u && (did == 0x7113u || did == 0x719Bu));
    if (!is_piix4_smbus && (base_cls != PCI_CLASS_SERIAL_BUS || sub_cls != PCI_SUBCLASS_SMBUS)) {
        return 0u;
    }

    /* Legacy 0x7113/0x719B southbridges put SMBus base at 0x90 (16 B I/O, HOSTC 0xD2);
     * newer controllers use BAR4 (0x20, 32 B I/O), with HOSTC at 0x40 on 0x8086 parts. */
    uint8_t bar_reg = is_piix4_smbus ? 0x90u : 0x20u;
    uint32_t io_mask = is_piix4_smbus ? 0xFFF0u : 0xFFE0u;
    uint32_t bar = pci_read32(bus, dev, fn, bar_reg);
    uint16_t io_base = (uint16_t)(bar & io_mask);
    if ((bar & 1u) == 0u || io_base == 0u || io_base >= (uint16_t)io_mask) {
        io_base = 0u;
        if (!is_piix4_smbus) {
            /* Fall back to BAR0 (0x10) on third-party SMBus controllers */
            uint32_t bar0 = pci_read32(bus, dev, fn, 0x10u);
            uint16_t b0 = (uint16_t)(bar0 & 0xFFE0u);
            if ((bar0 & 1u) != 0u && b0 != 0u && b0 < 0xFFE0u) {
                io_base = b0;
            }
        }
        if (io_base == 0u) {
            io_base = SMBUS_DEFAULT_IO;
            pci_write32(bus, dev, fn, bar_reg, (uint32_t)io_base | 0x01u);
        }
    }

    if (vid == 0x8086u) {
        uint8_t hostc_reg = (bar_reg == 0x90u) ? 0xD2u : 0x40u;
        uint8_t hc = pci_read8(bus, dev, fn, hostc_reg);
        pci_write8(bus, dev, fn, hostc_reg, (uint8_t)(hc | 0x01u));
    }
    uint16_t cmd = pci_read16(bus, dev, fn, 0x04u);
    pci_write16(bus, dev, fn, 0x04u, (uint16_t)(cmd | 0x01u));
    *out_io = io_base;
    return 1u;
}

static uint16_t smbus_probe_controller(void) {
    uint16_t io_base = 0u;
    (void)pci_for_each_fn(0u, smbus_probe_cb, &io_base);
    return io_base;
}

static uint8_t smbus_read_byte(uint16_t io_base, uint8_t spd_addr, uint8_t reg, uint8_t *out_val) {
    if (io_base == 0u) return 0u;
    if (inb(io_base + SMBUS_HST_STS) == 0xFFu) return 0u;

    uint32_t timeout = 2000u;
    while ((inb(io_base + SMBUS_HST_STS) & SMBUS_STS_BUSY) != 0u && timeout > 0u) {
        io_delay();
        timeout--;
    }
    if (timeout == 0u) return 0u;

    outb(io_base + SMBUS_HST_STS, 0xFEu);
    outb(io_base + SMBUS_XMIT_SLVA, (uint8_t)((spd_addr << 1) | 0x01u));
    outb(io_base + SMBUS_HST_CMD, reg);
    outb(io_base + SMBUS_HST_CNT, 0x48u);

    timeout = 50000u;
    while (timeout > 0u) {
        uint8_t st = inb(io_base + SMBUS_HST_STS);
        if ((st & SMBUS_STS_ERR_MASK) != 0u) {
            outb(io_base + SMBUS_HST_STS, st);
            return 0u;
        }
        if ((st & SMBUS_STS_INTR) != 0u) {
            *out_val = inb(io_base + SMBUS_HST_D0);
            outb(io_base + SMBUS_HST_STS, st);
            return 1u;
        }
        io_delay();
        timeout--;
    }
    /* Issue KILL, poll FAILED (bit 4) / !BUSY, and clear status so stalled slots don't wedge */
    outb(io_base + SMBUS_HST_CNT, 0x02u);
    for (uint32_t kt = 0u; kt < 2000u; kt++) {
        uint8_t kst = inb(io_base + SMBUS_HST_STS);
        if ((kst & 0x10u) != 0u || (kst & SMBUS_STS_BUSY) == 0u) {
            break;
        }
        io_delay();
    }
    outb(io_base + SMBUS_HST_CNT, 0x00u);
    outb(io_base + SMBUS_HST_STS, 0xFEu);
    return 0u;
}

static uint32_t decode_ddr2_rank_mb(uint8_t spd31) {
    if (spd31 == 0x20u) return 128u;
    if (spd31 == 0x40u) return 256u;
    if (spd31 == 0x80u) return 512u;
    if (spd31 == 0x01u) return 1024u;
    if (spd31 == 0x02u) return 2048u;
    if (spd31 == 0x04u) return 4096u;
    if (spd31 == 0x08u) return 8192u;
    if (spd31 == 0x10u) return 16384u;
    return 0u;
}

static uint8_t highest_bit_index(uint8_t mask) {
    uint8_t bit = 0;
    for (uint8_t i = 0; i < UINT8_BIT_WIDTH; i++) {
        if (mask & (uint8_t)(1u << i)) bit = i;
    }
    return bit;
}

typedef void (*spd_slot_cb_t)(uint16_t smbus_io, uint8_t slot, uint8_t addr, uint8_t mtype, void *ctx);

static void smbus_for_each_spd_slot(uint16_t smbus_io, spd_slot_cb_t cb, void *ctx) {
    if (smbus_io == 0u) return;
    for (uint8_t slot = 0; slot < SMBUS_SPD_MAX_SLOTS; slot++) {
        uint8_t addr = (uint8_t)(SMBUS_SPD_BASE_ADDR + slot);
        uint8_t mtype = 0u;
        if (!smbus_read_byte(smbus_io, addr, 2u, &mtype)) {
            continue;
        }
        if (mtype == 0u || mtype == 0xFFu) {
            continue;
        }
        cb(smbus_io, slot, addr, mtype, ctx);
    }
}

static uint32_t calc_ddr_dimm_mb(uint32_t cap_shift, uint32_t bus_shift,
                                 uint32_t dev_shift, uint32_t ranks) {
    /* Use 64-bit shift-only arithmetic (no __udivdi3 in freestanding -m32 -nostdlib). */
    uint64_t cap64;
    if (cap_shift + bus_shift >= dev_shift) {
        uint32_t total_shift = cap_shift + bus_shift - dev_shift;
        cap64 = (total_shift >= 32u) ? 65536u : ((uint64_t)ranks << total_shift);
    } else {
        uint32_t rshift = dev_shift - (cap_shift + bus_shift);
        cap64 = (rshift >= 32u) ? 0u : ((uint64_t)ranks >> rshift);
    }
    if (cap64 > 65536u) cap64 = 65536u;
    return (uint32_t)cap64;
}

static void spd_parse_slot_cb(uint16_t smbus_io, uint8_t slot, uint8_t addr, uint8_t mtype, void *ctx) {
    spd_summary_t *spd = (spd_summary_t *)ctx;
    uint32_t dimm_mb = 0u;
    uint8_t dimm_ranks = 1u;
    uint8_t cl = 3u, trcd = 20u, trp = 20u, tras = 45u;

    if (mtype == 0x04u) {
        /* SDRAM (0x04) */
        uint8_t ranks = 1u, b31 = 0u, b18 = 0u, b27 = 0u, b29 = 0u, b30 = 0u;
        if (smbus_read_byte(smbus_io, addr, 5u, &ranks)) {
            ranks = (uint8_t)(ranks & 0x07u);
            if (ranks == 0u || ranks > 4u) ranks = 1u;
        }
        dimm_ranks = ranks;
        if (smbus_read_byte(smbus_io, addr, 31u, &b31) && b31 != 0u) {
            /* If asymmetric (>1 bit set), b31 encodes sum of two ranks; avoid multiplying twice */
            uint8_t pop = 0u;
            for (uint8_t i = 0u; i < 8u; i++) if (b31 & (uint8_t)(1u << i)) pop++;
            dimm_mb = (pop > 1u) ? ((uint32_t)b31 * 4u) : ((uint32_t)b31 * 4u * (uint32_t)ranks);
        }
        if (smbus_read_byte(smbus_io, addr, 18u, &b18) && (b18 & 0x7Fu) != 0u) {
            cl = (uint8_t)(highest_bit_index((uint8_t)(b18 & 0x7Fu)) + 1u);
        }
        /* JEDEC SDR SDRAM SPD bytes 27/29 are in 1 ns units (0.25 ns began with DDR1) */
        if (smbus_read_byte(smbus_io, addr, 27u, &b27) && b27 != 0u) trp = b27;
        if (smbus_read_byte(smbus_io, addr, 29u, &b29) && b29 != 0u) trcd = b29;
        if (smbus_read_byte(smbus_io, addr, 30u, &b30) && b30 != 0u) tras = b30;
    } else if (mtype == 0x07u) {
        /* DDR1 (0x07): byte 31 encodes rank MiB directly in 4 MiB units (0x04=16..0x80=512 MiB);
         * byte 18 uses 0.5-CL steps from CL1 (bit0=1.0, bit1=1.5, bit2=2.0, bit3=2.5, ...). */
        uint8_t ranks = 1u, b31 = 0u, b18 = 0u, b27 = 0u, b29 = 0u, b30 = 0u;
        if (smbus_read_byte(smbus_io, addr, 5u, &ranks)) {
            ranks = (uint8_t)(ranks & 0x07u);
            if (ranks == 0u || ranks > 4u) ranks = 1u;
        }
        dimm_ranks = ranks;
        if (smbus_read_byte(smbus_io, addr, 31u, &b31) && b31 != 0u) {
            uint8_t pop = 0u;
            for (uint8_t i = 0u; i < 8u; i++) if (b31 & (uint8_t)(1u << i)) pop++;
            if (pop > 1u) {
                /* Asymmetric DIMM: byte 31 already encodes the sum of both ranks */
                dimm_mb = (uint32_t)b31 * 4u;
            } else {
                uint32_t rank_mb = (b31 <= 0x02u) ? decode_ddr2_rank_mb(b31) : ((uint32_t)b31 * 4u);
                dimm_mb = rank_mb * (uint32_t)ranks;
            }
        }
        if (smbus_read_byte(smbus_io, addr, 18u, &b18) && (b18 & 0x7Fu) != 0u) {
            /* Ceiling to integer CL (e.g., CL2.5 bit3 -> 3, CL2.0 bit2 -> 2) */
            cl = (uint8_t)((highest_bit_index((uint8_t)(b18 & 0x7Fu)) + 3u) >> 1);
        }
        if (smbus_read_byte(smbus_io, addr, 27u, &b27) && b27 != 0u) trp = (uint8_t)(b27 >> 2);
        if (smbus_read_byte(smbus_io, addr, 29u, &b29) && b29 != 0u) trcd = (uint8_t)(b29 >> 2);
        if (smbus_read_byte(smbus_io, addr, 30u, &b30) && b30 != 0u) tras = b30;
    } else if (mtype == 0x08u) {
        /* DDR2 */
        uint8_t b5 = 0u, b31 = 0u, b18 = 0u, b27 = 0u, b29 = 0u, b30 = 0u;
        uint32_t ranks = 1u;
        if (smbus_read_byte(smbus_io, addr, 5u, &b5)) {
            ranks = (uint32_t)(b5 & 0x07u) + 1u;
        }
        dimm_ranks = (uint8_t)ranks;
        if (smbus_read_byte(smbus_io, addr, 31u, &b31)) {
            dimm_mb = decode_ddr2_rank_mb(b31) * ranks;
        }
        if (smbus_read_byte(smbus_io, addr, 18u, &b18) && (b18 & 0xFCu) != 0u) {
            cl = highest_bit_index((uint8_t)(b18 & 0xFCu));
        }
        if (smbus_read_byte(smbus_io, addr, 27u, &b27) && b27 != 0u) trp = (uint8_t)(b27 >> 2);
        if (smbus_read_byte(smbus_io, addr, 29u, &b29) && b29 != 0u) trcd = (uint8_t)(b29 >> 2);
        if (smbus_read_byte(smbus_io, addr, 30u, &b30) && b30 != 0u) tras = b30;
    } else if (mtype == 0x0Bu) {
        /* DDR3: Bytes 4, 7, 8 */
        uint8_t b4 = 0u, b7 = 0u, b8 = 0u, b12 = 0u, b16 = 0u;
        if (smbus_read_byte(smbus_io, addr, 4u, &b4) &&
            smbus_read_byte(smbus_io, addr, 7u, &b7) &&
            smbus_read_byte(smbus_io, addr, 8u, &b8)) {
            uint32_t cap_shift = 5u + (uint32_t)(b4 & 0x0Fu);
            uint32_t dev_shift = 2u + (uint32_t)(b7 & 0x07u);
            uint32_t bus_shift = 3u + (uint32_t)(b8 & 0x07u);
            uint32_t ranks = (uint32_t)((b7 >> 3) & 0x07u) + 1u;
            dimm_ranks = (uint8_t)ranks;
            dimm_mb = calc_ddr_dimm_mb(cap_shift, bus_shift, dev_shift, ranks);
        }
        if (smbus_read_byte(smbus_io, addr, 12u, &b12) &&
            smbus_read_byte(smbus_io, addr, 16u, &b16) && b12 != 0u) {
            cl = (uint8_t)((b16 + b12 - 1u) / b12);
        }
    } else if (mtype == 0x0Cu) {
        /* DDR4: Bytes 4, 12, 13 */
        uint8_t b4 = 0u, b12 = 0u, b13 = 0u, b18 = 0u, b24 = 0u;
        if (smbus_read_byte(smbus_io, addr, 4u, &b4) &&
            smbus_read_byte(smbus_io, addr, 12u, &b12) &&
            smbus_read_byte(smbus_io, addr, 13u, &b13)) {
            uint32_t cap_shift = 5u + (uint32_t)(b4 & 0x0Fu);
            uint32_t dev_shift = 2u + (uint32_t)(b12 & 0x07u);
            uint32_t bus_shift = 3u + (uint32_t)(b13 & 0x07u);
            uint32_t ranks = (uint32_t)((b12 >> 3) & 0x07u) + 1u;
            dimm_ranks = (uint8_t)ranks;
            dimm_mb = calc_ddr_dimm_mb(cap_shift, bus_shift, dev_shift, ranks);
        }
        if (smbus_read_byte(smbus_io, addr, 18u, &b18) &&
            smbus_read_byte(smbus_io, addr, 24u, &b24) && b18 != 0u) {
            cl = (uint8_t)((b24 + b18 - 1u) / b18);
        }
    }

    if (dimm_mb > 0u) {
        if (!spd_set_slot_info(spd, slot, dimm_mb, dimm_ranks)) {
            return;
        }
        if (dimm_mb > 0xFFFFFFFFu - spd->total_mb) spd->total_mb = 0xFFFFFFFFu;
        else spd->total_mb += dimm_mb;
        spd->dimm_count++;
        spd->mem_type = mtype;
        if (cl > spd->cl_max) spd->cl_max = cl;
        if (trcd > spd->trcd_ns) spd->trcd_ns = trcd;
        if (trp > spd->trp_ns) spd->trp_ns = trp;
        if (tras > spd->tras_ns) spd->tras_ns = tras;

        rs_puts("[IPO_Boot_Firmware] DIMM");
        rs_dec(slot);
        rs_puts(": ");
        if (mtype == 0x04u) rs_puts("SDRAM ");
        else if (mtype == 0x07u) rs_puts("DDR ");
        else if (mtype == 0x08u) rs_puts("DDR2 ");
        else if (mtype == 0x0Bu) rs_puts("DDR3 ");
        else if (mtype == 0x0Cu) rs_puts("DDR4 ");
        else rs_puts("DRAM ");
        rs_dec(dimm_mb);
        rs_puts(" MiB (CL=");
        rs_dec(cl);
        rs_puts(")\n");
    }
}

static void spd_scan_dimms(uint16_t smbus_io, spd_summary_t *spd) {
    spd->slots = NULL;
    spd->slot_cap = 0u;
    spd->slot_count = 0u;
    spd->total_mb = 0u;
    spd->dimm_count = 0u;
    spd->mem_type = 0u;
    spd->cl_max = 0u;
    spd->trcd_ns = 0u;
    spd->trp_ns = 0u;
    spd->tras_ns = 0u;

    smbus_for_each_spd_slot(smbus_io, spd_parse_slot_cb, spd);

    if (spd->cl_max == 0u) spd->cl_max = 3u;
    if (spd->trcd_ns == 0u) spd->trcd_ns = 20u;
    if (spd->trp_ns == 0u) spd->trp_ns = 20u;
    if (spd->tras_ns == 0u) spd->tras_ns = 45u;
}

static uint8_t dram_rw_test(uint32_t phys_addr) {
    volatile uint32_t *p = (volatile uint32_t *)phys_addr;
    uint32_t orig = *p;
    *p = 0x5A3C961Fu;
    io_delay();
    uint32_t r1 = *p;
    *p = 0xA5C369E0u;
    io_delay();
    uint32_t r2 = *p;
    *p = orig;
    return (r1 == 0x5A3C961Fu && r2 == 0xA5C369E0u) ? 1u : 0u;
}

static uint8_t dram_probe_addr(uint32_t addr) {
    volatile uint32_t *base_ref = (volatile uint32_t *)0x00100100u;
    volatile uint32_t *p = (volatile uint32_t *)addr;

    uint32_t orig_base = *base_ref;
    uint32_t orig_top = *p;

    *base_ref = 0x11223344u;
    *p = 0xA55A5AA5u;
    io_delay();
    uint32_t v_top = *p;
    uint32_t v_base = *base_ref;

    *p = orig_top;
    *base_ref = orig_base;

    /* Pass only if pattern matches without aliasing 0x00100100 */
    return (v_top == 0xA55A5AA5u && v_base == 0x11223344u) ? 1u : 0u;
}

static uint8_t dram_probe_at_mb(uint32_t mb, uint32_t ecam_start_mb, uint32_t ecam_end_mb) {
    /* Probe inside 2..MAX_TOLUD_MB avoiding VGA/BIOS, ECAM, and PCI MMIO holes */
    if (mb < 2u || mb > MAX_TOLUD_MB) return 0u;
    if (ecam_end_mb > ecam_start_mb && (mb - 1u) >= ecam_start_mb && (mb - 1u) < ecam_end_mb) {
        return 0u;
    }
    uint32_t addr = (mb * 1024u * 1024u) - 0x1000u;
    if (dram_probe_addr(addr)) return 1u;
    /* If 15..16 MiB ISA memory hole is enabled, fall back to 15 MiB - 4 KiB */
    if (mb == 16u) {
        return dram_probe_addr(0x00EFF000u);
    }
    return 0u;
}

static uint32_t cold_probe_ram_mb(uint8_t has_mtrr, uint8_t has_cpuid,
                                  uint32_t ecam_start_mb, uint32_t ecam_end_mb) {
    uint32_t saved_cr0 = 0u;
    if (!has_mtrr) {
        __asm__ volatile("movl %%cr0, %0" : "=r"(saved_cr0));
        uint32_t nocache_cr0 = (saved_cr0 | (1u << 30)) & ~(1u << 29);
        __asm__ volatile("movl %0, %%cr0" : : "r"(nocache_cr0) : "memory");
        if (has_cpuid) {
            __asm__ volatile("wbinvd" ::: "memory");
        }
    }

    uint32_t result = 0u;
    /* Verify base extended RAM at 1 MiB first */
    if (!dram_rw_test(0x00100100u)) {
        goto done;
    }

    uint32_t last_ok = 16u;
    if (!dram_probe_at_mb(last_ok, ecam_start_mb, ecam_end_mb)) {
        if (dram_probe_at_mb(8u, ecam_start_mb, ecam_end_mb)) result = 8u;
        else if (dram_probe_at_mb(4u, ecam_start_mb, ecam_end_mb)) result = 4u;
        else if (dram_probe_at_mb(2u, ecam_start_mb, ecam_end_mb)) result = 2u;
        goto done;
    }

    uint32_t step_mb = 32u;
    while (step_mb <= MAX_TOLUD_MB) {
        if (!dram_probe_at_mb(step_mb, ecam_start_mb, ecam_end_mb)) {
            break;
        }
        last_ok = step_mb;
        if (step_mb == MAX_TOLUD_MB) {
            result = last_ok;
            goto done;
        }
        step_mb *= 2u;
    }

    /* Binary refine [last_ok .. min(step_mb, MAX_TOLUD_MB)] in 16 MiB increments */
    uint32_t hi = (step_mb <= MAX_TOLUD_MB) ? step_mb : MAX_TOLUD_MB;
    uint32_t lo = last_ok;
    while (lo + 16u <= hi) {
        uint32_t mid = (hi - lo == 16u) ? hi : ((lo + ((hi - lo) / 2u)) & ~15u);
        if (mid <= lo) mid = lo + 16u;
        if (dram_probe_at_mb(mid, ecam_start_mb, ecam_end_mb)) {
            lo = mid;
        } else {
            hi = mid - 16u;
        }
    }
    result = lo;

done:
    if (!has_mtrr) {
        __asm__ volatile("movl %0, %%cr0" : : "r"(saved_cr0) : "memory");
    }
    return result;
}

static void sync_cmos_ram(uint32_t total_bytes) {
    uint32_t ext1_kb = 0u;
    if (total_bytes > 0x00100000u) {
        ext1_kb = (total_bytes - 0x00100000u) >> 10;
        if (ext1_kb > 0x3C00u) ext1_kb = 0x3C00u; /* max 15 MiB between 1..16 MiB */
    }
    cmos_write(0x17u, (uint8_t)(ext1_kb & 0xFFu));
    cmos_write(0x18u, (uint8_t)((ext1_kb >> 8) & 0xFFu));
    cmos_write(0x30u, (uint8_t)(ext1_kb & 0xFFu));
    cmos_write(0x31u, (uint8_t)((ext1_kb >> 8) & 0xFFu));
    uint32_t above_16m_64k = 0u;
    if (total_bytes > 0x01000000u) {
        above_16m_64k = (total_bytes - 0x01000000u) >> 16;
    }
    cmos_write(0x34u, (uint8_t)(above_16m_64k & 0xFFu));
    cmos_write(0x35u, (uint8_t)((above_16m_64k >> 8) & 0xFFu));

    /* Update standard PC/AT CMOS checksum over 0x10..0x2D (big-endian at 0x2E..0x2F). */
    uint16_t csum = 0u;
    for (uint8_t reg = 0x10u; reg <= 0x2Du; reg++) {
        csum = (uint16_t)(csum + (uint16_t)cmos_read(reg));
    }
    cmos_write(0x2Eu, (uint8_t)(csum >> 8));
    cmos_write(0x2Fu, (uint8_t)(csum & 0xFFu));
}

static inline void dram_dummy_read8(uint32_t phys_addr) {
    uint8_t dummy;
    __asm__ volatile("movb (%1), %0" : "=q"(dummy) : "r"(phys_addr) : "memory");
    (void)dummy;
}

static uint8_t is_i430_hx_vx_tx_did(uint16_t did) {
    return (did == 0x1250u || did == 0x7030u || did == 0x7100u);
}

static uint8_t is_i440_sdram_did(uint16_t did) {
    return (did >= 0x7180u && did <= 0x71A2u);
}

static uint8_t is_i440_family_did(uint16_t did) {
    /* Excludes i430HX/VX/TX (4 MiB DRB units); covers i440FX and i440LX/EX/BX/ZX/GX/MX. */
    return (did == 0x1237u || is_i440_sdram_did(did));
}

static uint8_t is_q35_mch_did(uint16_t did) {
    return (did == 0x29C0u || did == 0x29C8u || did == 0x29B0u ||
            did == 0x29D0u || did == 0x29E0u || did == 0x29F0u);
}

static void program_i440_raminit(const spd_summary_t *spd, uint32_t total_mb, uint16_t did) {
    uint8_t is_sdram = is_i440_sdram_did(did);

    /* i440FX uses DRAMT (0x58); i440BX/LX/EX/ZX/GX/MX use SDRAMC (0x76..0x77). */
    if (!is_sdram) {
        uint8_t dramt = (spd->cl_max <= 2u) ? 0x10u : 0x14u;
        if (spd->trcd_ns >= 20u || spd->trp_ns >= 20u) {
            dramt |= 0x20u;
        }
        pci_write8(0, 0, 0, I440_DRAMT, dramt);
    }

    /* Map detected memory across DRB0..DRB7 in 8 MiB units, splitting dual-rank DIMMs across 2 rows. */
    uint32_t row_units[I440_DRB_COUNT] = { 0u };
    if (spd->dimm_count > 0u && spd->slots) {
        for (uint32_t s = 0u; s < 4u && s < spd->slot_count; s++) {
            uint32_t units = spd->slots[s].mb >> 3;
            if (units == 0u) continue;
            uint32_t r0 = s * 2u;
            if (spd->slots[s].ranks >= 2u && units >= 2u) {
                uint32_t half0 = (units + 1u) >> 1;
                row_units[r0] = half0;
                row_units[r0 + 1u] = units - half0;
            } else {
                row_units[r0] = units;
            }
        }
    } else {
        uint32_t rem_units = total_mb >> 3;
        if (rem_units == 0u) rem_units = 1u;
        row_units[0] = (rem_units > 255u) ? 255u : rem_units;
    }

    uint32_t row_base[I440_DRB_COUNT] = { 0u };
    uint8_t  row_pop[I440_DRB_COUNT]  = { 0u };
    uint32_t cum = 0u;
    for (uint8_t r = 0u; r < I440_DRB_COUNT; r++) {
        uint32_t add = row_units[r];
        uint32_t next_cum = (add > 255u - cum) ? 255u : (cum + add);
        row_base[r] = cum << 23;
        row_pop[r] = (next_cum > cum) ? 1u : 0u;
        cum = next_cum;
        pci_write8(0, 0, 0, (uint8_t)(I440_DRB0 + r), (uint8_t)cum);
    }

    /* SDRAMC (0x76..0x77), PGPOL (0x78), and RPS (0x74..0x75) exist on i440LX/EX/BX/ZX/GX/MX. */
    if (is_sdram) {
        pci_write16(0, 0, 0, I440_RPS, 0x0000u);
        pci_write8(0, 0, 0, I440_PGPOL, 0x00u);

        /* Preserve timing bits [4:0] and upper byte [15:8]; update only SMS bits [7:5]. */
        uint16_t base_sdramc = (uint16_t)(pci_read16(0, 0, 0, I440_SDRAMC) & ~0x00E0u);
        uint32_t mrs_off = (spd->cl_max <= 2u) ? 0x00000150u : 0x000001D0u;

        /* JEDEC SDRAM init sequence over all populated rows: NOP -> Precharge -> 8x CBR -> MRS -> Normal */
        pci_write16(0, 0, 0, I440_SDRAMC, (uint16_t)(base_sdramc | SDRAMC_NOP));
        for (uint8_t r = 0u; r < I440_DRB_COUNT; r++) {
            if (row_pop[r]) dram_dummy_read8(row_base[r] + 0x00000400u);
        }

        pci_write16(0, 0, 0, I440_SDRAMC, (uint16_t)(base_sdramc | SDRAMC_PRECHARGE));
        for (uint8_t r = 0u; r < I440_DRB_COUNT; r++) {
            if (row_pop[r]) dram_dummy_read8(row_base[r] + 0x00000400u);
        }

        pci_write16(0, 0, 0, I440_SDRAMC, (uint16_t)(base_sdramc | SDRAMC_CBR_REFRESH));
        for (uint8_t r = 0u; r < I440_DRB_COUNT; r++) {
            if (!row_pop[r]) continue;
            for (uint32_t i = 0u; i < JEDEC_CBR_REFRESH_COUNT; i++) {
                dram_dummy_read8(row_base[r] + 0x00000400u);
            }
        }

        pci_write16(0, 0, 0, I440_SDRAMC, (uint16_t)(base_sdramc | SDRAMC_MRS));
        for (uint8_t r = 0u; r < I440_DRB_COUNT; r++) {
            if (row_pop[r]) dram_dummy_read8(row_base[r] + mrs_off);
        }

        pci_write16(0, 0, 0, I440_SDRAMC, (uint16_t)(base_sdramc | SDRAMC_NORMAL));
    }

    /* Enable 15.6 us DRAM refresh in DRAMC (0x57) bits [2:0] = 0x01; never write 0x08. */
    uint8_t dramc = pci_read8(0, 0, 0, I440_DRAMC);
    pci_write8(0, 0, 0, I440_DRAMC, (uint8_t)((dramc & ~0x07u) | 0x01u));
}

static void program_q35_mch(uint32_t total_mb) {
    /* Enable host memory controller MMIO BAR if populated (PCI 0:0.0 reg 0x48/0x4C) */
    uint32_t mchbar_lo = pci_read32(0, 0, 0, Q35_MCHBAR_LO);
    uint32_t mchbar_hi = pci_read32(0, 0, 0, Q35_MCHBAR_HI);
    if (((mchbar_lo & 0xFFFFC000u) != 0u || mchbar_hi != 0u) && (mchbar_lo & 1u) == 0u) {
        pci_write32(0, 0, 0, Q35_MCHBAR_LO, mchbar_lo | 1u);
    }

    /* Intel 3-series TOM (0xA0) is in 64 MiB units (verify exact SKU datasheet 316966 on physical Q35). */
    pci_write16(0, 0, 0, Q35_TOM, (uint16_t)(total_mb >> 6));

    uint32_t tolud_mb = (total_mb <= MAX_TOLUD_MB) ? total_mb : MAX_TOLUD_MB;
    /* Preserve 1 MiB granularity in TOLUD[15:4] instead of truncating non-64 MiB sizes. */
    uint16_t tolud_val = (uint16_t)((tolud_mb & 0x0FFFu) << 4);
    pci_write16(0, 0, 0, Q35_TOLUD, tolud_val);
}

static void get_q35_ecam_range_mb(uint16_t vid, uint16_t did,
                                  uint32_t *out_start_mb, uint32_t *out_end_mb) {
    *out_start_mb = 0u;
    *out_end_mb = 0u;
    if (vid != 0x8086u || !is_q35_mch_did(did)) return;
    uint32_t lo = pci_read32(0, 0, 0, Q35_PCIEXBAR_LO);
    uint32_t hi = pci_read32(0, 0, 0, Q35_PCIEXBAR_HI);
    if ((lo & 1u) == 0u || hi != 0u) return;
    uint32_t sel = (lo >> 1) & 0x03u;
    uint32_t size_mb = (sel == 0u) ? 256u : (sel == 1u) ? 128u : (sel == 2u) ? 64u : 0u;
    if (size_mb == 0u) return;
    uint32_t base_mb = (lo >> 20) & ~(size_mb - 1u);
    if (base_mb == 0u || base_mb > 4096u - size_mb) return;
    *out_start_mb = base_mb;
    *out_end_mb = base_mb + size_mb;
}

static uint32_t cmos_read_u16_valid(uint8_t lo_reg, uint8_t hi_reg) {
    uint8_t lo = cmos_read(lo_reg);
    uint8_t hi = cmos_read(hi_reg);
    if (lo == 0xFFu && hi == 0xFFu) return 0u;
    return (uint32_t)lo | ((uint32_t)hi << 8);
}

void mrc_run(romstage_handoff_t *ho) {
    uint32_t hb = pci_read32(0, 0, 0, 0x00u);
    uint16_t vid = (uint16_t)(hb & 0xFFFFu);
    uint16_t did = (uint16_t)(hb >> 16);
    if (hb == 0xFFFFFFFFu || hb == 0u) {
        vid = 0u;
        did = 0u;
    }
    ho->host_vid = vid;
    ho->host_did = did;

    rs_puts("[IPO_Boot_Firmware] Host Bridge: ");
    if (vid == 0u) {
        rs_puts("Not detected\n");
    } else {
        rs_puts("PCI ID [");
        rs_hex16(vid);
        rs_putc(':');
        rs_hex16(did);
        rs_puts("] ");
        if (vid == 0x8086u) {
            if (did == 0x0122u || did == 0x122Du) rs_puts("(Intel i430FX)");
            else if (did == 0x1237u) rs_puts("(Intel i440FX)");
            else if (did == 0x7190u || did == 0x7192u) rs_puts("(Intel i440BX)");
            else if (did == 0x29C0u) rs_puts("(Intel Q35 MCH)");
            else if (did < 0x2500u) rs_puts("(Intel Legacy MCH)");
            else if (did < 0x3000u) rs_puts("(Intel Bearlake/9xx MCH)");
            else rs_puts("(Intel IMC/Core)");
        } else if (vid == 0x1022u) {
            rs_puts("(AMD Host Bridge)");
        } else if (vid == 0x1106u) {
            rs_puts("(VIA Host Bridge)");
        } else if (vid == 0x1039u) {
            rs_puts("(SiS Host Bridge)");
        } else {
            rs_puts("(Generic PCI Host Bridge)");
        }
        rs_putc('\n');
    }

    uint16_t smbus_io = smbus_probe_controller();
    spd_summary_t spd;
    spd_scan_dimms(smbus_io, &spd);
    ho->spd_dimm_count = spd.dimm_count;

    uint32_t total_mb = 0u;
    uint32_t flags = 0u;
    uint32_t ecam_start_mb = 0u, ecam_end_mb = 0u;
    get_q35_ecam_range_mb(vid, did, &ecam_start_mb, &ecam_end_mb);

    if (spd.total_mb > 0u) {
        total_mb = spd.total_mb;
        flags |= MRC_FLAG_SPD;
        if (total_mb > MAX_TOLUD_MB) {
            total_mb = MAX_TOLUD_MB;
        }
        sync_cmos_ram(total_mb * 1024u * 1024u);
    } else {
        outb(POST_PORT, 0x1Fu); /* POST_WARN_SPD_FAIL */
        uint8_t cmos_diag = cmos_read(0x0Eu);
        if ((cmos_diag & 0xC0u) == 0u) {
            uint32_t ext2 = cmos_read_u16_valid(0x34u, 0x35u);
            if (ext2 > 0u) {
                total_mb = (ext2 >> 4) + 16u; /* 64 KiB blocks above 16 MiB */
                flags |= MRC_FLAG_CMOS;
            } else {
                uint32_t ext1 = cmos_read_u16_valid(0x30u, 0x31u);
                if (ext1 == 0u) {
                    ext1 = cmos_read_u16_valid(0x17u, 0x18u);
                }
                if (ext1 > 0u) {
                    total_mb = (ext1 >> 10) + 1u;
                    flags |= MRC_FLAG_CMOS;
                }
            }
        }
        if (total_mb == 0u) {
            /* Empty/invalid SPD and CMOS: fall back to direct RAM probing */
            uint32_t probed = cold_probe_ram_mb(ho->has_mtrr, ho->has_cpuid,
                                                ecam_start_mb, ecam_end_mb);
            if (probed > 0u) {
                total_mb = probed;
                flags |= MRC_FLAG_HW_PROBE;
                sync_cmos_ram(total_mb * 1024u * 1024u);
            }
        }
        if (total_mb > MAX_TOLUD_MB) total_mb = MAX_TOLUD_MB;
    }

    if (vid == 0x8086u) {
        if (is_i440_family_did(did)) {
            if (total_mb == 0u) {
                /* Retry direct probe after initial i440 DRAM init enables memory */
                program_i440_raminit(&spd, MRC_DEFAULT_RAM_MB, did);
                uint32_t probed = cold_probe_ram_mb(ho->has_mtrr, ho->has_cpuid,
                                                    ecam_start_mb, ecam_end_mb);
                if (probed > 0u) {
                    total_mb = probed;
                    flags |= MRC_FLAG_HW_PROBE;
                    sync_cmos_ram(total_mb * 1024u * 1024u);
                    program_i440_raminit(&spd, total_mb, did);
                }
            } else {
                program_i440_raminit(&spd, total_mb, did);
            }
            flags |= MRC_FLAG_CHIPSET;
        } else if (is_q35_mch_did(did)) {
            if (total_mb > 0u) {
                program_q35_mch(total_mb);
                flags |= MRC_FLAG_CHIPSET;
            }
        } else if (did == 0x0122u || did == 0x122Du) {
            rs_puts("[IPO_Boot_Firmware] MRC: Intel i430FX detected (EDO/FPM DRAM training not implemented)\n");
        } else if (is_i430_hx_vx_tx_did(did)) {
            rs_puts("[IPO_Boot_Firmware] MRC: Intel i430HX/VX/TX detected (4 MiB DRB units; DRAM training skipped)\n");
        } else {
            rs_puts("[IPO_Boot_Firmware] MRC: Newer Intel MCH/IMC detected (DRAM PHY training left to hardware)\n");
        }
    } else if (vid != 0u) {
        rs_puts("[IPO_Boot_Firmware] MRC: Non-Intel Host Bridge (chipset-specific PHY training skipped)\n");
    }

    /* Test DRAM R/W at target stack (0x7BF0) and 1 MiB before leaving CAR */
    uint8_t low_ok = dram_rw_test(0x00007BF0u);
    uint8_t high_ok = dram_rw_test(0x00100100u);
    ho->dram_verified = (low_ok && high_ok) ? 1u : 0u;
    if (total_mb == 0u && ho->dram_verified) {
        total_mb = MRC_DEFAULT_RAM_MB;
    }

    ho->total_ram_mb = total_mb;
    ho->total_ram_bytes = (total_mb >= MAX_TOLUD_MB) ? (MAX_TOLUD_MB * 1024u * 1024u) : (total_mb * 1024u * 1024u);
    ho->mrc_mode_flags = flags;

    rs_puts("[IPO_Boot_Firmware] Memory: ");
    rs_dec(total_mb);
    rs_puts(" MiB (source=");
    if (flags & MRC_FLAG_SPD) rs_puts("SPD");
    else if (flags & MRC_FLAG_CMOS) rs_puts("CMOS");
    else if (flags & MRC_FLAG_HW_PROBE) rs_puts("HW_PROBE");
    else rs_puts("DEFAULT");
    rs_puts(", R/W=");
    rs_puts(ho->dram_verified ? "OK" : "FAIL");
    rs_puts(")\n");

    if (spd.slots) {
        rs_free(spd.slots);
        spd.slots = NULL;
    }
}
