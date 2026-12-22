; 16-bit reset bootblock assembled at ORG 0xE000 (CS=0xF000, phys 0xFFFFE000/0xFE000).

BITS 16
ORG 0xE000

%include "contract.inc"

global boot_firmware_init

boot_firmware_init:
    jmp     short boot_firmware_boot_start
    db      "IPO_BOOT_FW", 0

    align 16
romstage_patch_hdr:
    db      "IPORST", 0, 0              ; +0:  8 B marker patched by build_rom.py
    dd      0                           ; +8:  romstage physical base (32-bit XIP in flash)
    dd      0                           ; +12: romstage size (B)
    dd      0                           ; +16: extended bios physical base (0 = in bank)
    dd      0                           ; +20: extended bios size (B)

boot_firmware_boot_start:
    cli
    cld

    ; Pure 16-bit 8086-safe probe before any 32-bit register/opcode executes.
    ; Distinguish 16-bit from 32/64-bit.
    xor     ax, ax
    mov     ds, ax
    mov     word [0x0502], 0xA55A
    mov     word [0x0504], 0x5AA5
    cmp     word [0x0502], 0xA55A
    jne     .probe_dx_16bit
    cmp     word [0x0504], 0x5AA5
    jne     .probe_dx_16bit

    mov     ss, ax
    mov     sp, 0x0600
    push    dx

    pushf
    pop     ax
    mov     cx, ax
    and     ax, 0x0FFF
    push    ax
    popf
    pushf
    pop     ax
    and     ax, 0xF000
    cmp     ax, 0xF000
    je      .is_16bit_pop_dx

    or      cx, 0x7000
    push    cx
    popf
    pushf
    pop     ax
    and     cx, 0x0FFF
    push    cx
    popf
    test    ax, 0x7000
    jz      .is_16bit_pop_dx

    pop     dx
    jmp     short .cpu_32plus_start

.is_16bit_pop_dx:
    pop     dx
    jmp     boot_16bit_fallback

.probe_dx_16bit:
    cmp     dh, 3
    jb      boot_16bit_fallback

.cpu_32plus_start:
    mov     ebp, edx                    ; Save reset signature in EBP[15:0]

    ; Map 0xF0000-0xFFFFF back to flash ROM on warm reset (exact Intel PAM0 families)
    mov     eax, HOST_BRIDGE_PCI_ADDR
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    cmp     ax, 0x8086
    jne     .pam_warm_reset_done
    shr     eax, 16
    ; Legacy 430/440/810/815/850/E7500 -> PAM0 at 0x59
    ; Match i430FX (0x0122 in Bochs, 0x122D on silicon) BEFORE Core 0x01xx mask!
    cmp     ax, 0x0122
    je      .pam_warm_reset_59
    cmp     ax, 0x122D
    je      .pam_warm_reset_59
    cmp     ax, 0x1237
    je      .pam_warm_reset_59
    cmp     ax, 0x1250
    je      .pam_warm_reset_59
    cmp     ax, 0x1130
    je      .pam_warm_reset_59
    cmp     ax, 0x2530
    je      .pam_warm_reset_59
    cmp     ax, 0x2540
    je      .pam_warm_reset_59
    cmp     ax, 0x7030
    je      .pam_warm_reset_59
    cmp     ax, 0x7100
    je      .pam_warm_reset_59
    cmp     ax, 0x7120
    jb      .chk_wr_440
    cmp     ax, 0x7124
    jbe     .pam_warm_reset_59
.chk_wr_440:
    cmp     ax, 0x7180
    jb      .chk_wr_9xx
    cmp     ax, 0x71A2
    jbe     .pam_warm_reset_59
.chk_wr_9xx:
    ; Intel 845/865/875P/915/925/945/965/Q35/G3x/P3x/G4x/X38/X48 -> PAM0 at 0x90
    cmp     ax, 0x1A30
    je      .pam_warm_reset_90
    cmp     ax, 0x2570
    je      .pam_warm_reset_90
    cmp     ax, 0x2578
    je      .pam_warm_reset_90
    cmp     ax, 0x2580
    jb      .chk_wr_core
    cmp     ax, 0x2FFF
    jbe     .pam_warm_reset_90
.chk_wr_core:
    ; Intel Core/Sandy..Comet Lake host bridges -> PAM0 at 0x80
    mov     bx, ax
    and     bx, 0xFF00
    cmp     bx, 0x0100
    je      .pam_warm_reset_80
    cmp     bx, 0x0600
    je      .pam_warm_reset_80
    cmp     bx, 0x0A00
    je      .pam_warm_reset_80
    cmp     bx, 0x0C00
    je      .pam_warm_reset_80
    cmp     bx, 0x0D00
    je      .pam_warm_reset_80
    cmp     bx, 0x1600
    je      .pam_warm_reset_80
    cmp     bx, 0x1900
    je      .pam_warm_reset_80
    cmp     bx, 0x3E00
    je      .pam_warm_reset_80
    cmp     bx, 0x5900
    je      .pam_warm_reset_80
    cmp     bx, 0x9B00
    je      .pam_warm_reset_80
    jmp     .pam_warm_reset_done

.pam_warm_reset_59:
    mov     eax, 0x80000058
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA + 1     ; PAM0 at 0x59
    in      al, dx
    and     al, 0xCF
    out     dx, al
    jmp     .pam_warm_reset_done

.pam_warm_reset_80:
    mov     eax, 0x80000080
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA         ; PAM0 at 0x80
    in      al, dx
    and     al, 0xCF
    out     dx, al
    jmp     .pam_warm_reset_done

.pam_warm_reset_90:
    mov     eax, 0x80000090
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA         ; PAM0 at 0x90
    in      al, dx
    and     al, 0xCF
    out     dx, al

.pam_warm_reset_done:
    mov     ax, BOOT_FIRMWARE_SEG
    mov     ds, ax

    ; Enable southbridge flash/Super I/O decode without RAM before accessing <0xFFFF0000
    mov     si, .after_lpc_early
    jmp     lpc_early_flash_decode
.after_lpc_early:

    ; Set up CAR (bypasses MTRR setup if CPUID or MTRR is absent)
    %include "car.asm"

    ; Probe 0x2E/0x4E Super I/O to enable COM1 (0x3F8) and PS/2 KBC
    call    superio_early_init

    ; Fill romstage_handoff_t at 0x7000:CAR_HANDOFF_OFF (0x00070040)
    mov     ax, CAR_STACK_SEG
    mov     es, ax
    mov     dword [es:CAR_HANDOFF_OFF + HO_OFF_MAGIC], HO_MAGIC_VAL
    mov     al, [es:CAR_HAS_CPUID]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_HAS_CPUID], al
    mov     al, [es:CAR_HAS_MTRR]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_HAS_MTRR], al
    mov     al, [es:CAR_CPU_VENDOR]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_CPU_VENDOR], al
    mov     al, [es:CAR_LPC_TYPE]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_LPC_TYPE], al
    mov     al, [es:CAR_CPU_BITS]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_CPU_BITS], al
    mov     al, [es:CAR_HAS_LM]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_HAS_LM], al
    mov     ax, [es:CAR_SUPERIO_PORT]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_SIO_PORT], ax
    mov     ax, [es:CAR_SUPERIO_ID]
    mov     [es:CAR_HANDOFF_OFF + HO_OFF_SIO_ID], ax
    mov     word [es:CAR_HANDOFF_OFF + HO_OFF_HOST_VID], 0
    mov     word [es:CAR_HANDOFF_OFF + HO_OFF_HOST_DID], 0
    mov     dword [es:CAR_HANDOFF_OFF + HO_OFF_RAM_MB], 0
    mov     dword [es:CAR_HANDOFF_OFF + HO_OFF_RAM_BYTES], 0
    mov     dword [es:CAR_HANDOFF_OFF + HO_OFF_DRAM_OK], 0
    mov     dword [es:CAR_HANDOFF_OFF + HO_OFF_SPD_DIMMS], 0
    mov     dword [es:CAR_HANDOFF_OFF + HO_OFF_MRC_FLAGS], 0

    ; Ensure A20 is enabled before entering PM32 and accessing 0xFFFFxxxx
    call    enable_a20

    ; Enter 32-bit flat protected mode for Flash-XIP romstage (4 GiB upper alias).
    ; o32 is mandatory so GDTR.base loads all 32 bits (0xFFFFxxxx) instead of 24 bits.
    o32 lgdt [cs:boot_gdt_desc]
    mov     eax, cr0
    or      eax, 1
    mov     cr0, eax
    jmp     dword 0x0008:(0xFFFF0000 + .pm32_entry)

[BITS 32]
.pm32_entry:
    mov     ax, 0x0010
    mov     ds, ax
    mov     es, ax
    mov     ss, ax
    mov     fs, ax
    mov     gs, ax
    mov     esp, CAR_STACK32_TOP

    mov     eax, [0xFFFF0000 + romstage_patch_hdr + 8]
    test    eax, eax
    jz      .skip_romstage
    push    dword CAR_HANDOFF_PADDR
    call    eax
    add     esp, 4
.skip_romstage:

    ; Stage extended bios payload (> 56 KiB..65520 B) from flash if present
    xor     ebx, ebx                    ; EBX = fw_ext_staged (0=no, 1=ok, 2=oversized error)
    mov     esi, [0xFFFF0000 + romstage_patch_hdr + 16]
    mov     ecx, [0xFFFF0000 + romstage_patch_hdr + 20]
    test    esi, esi
    jz      .no_ext_fw
    test    ecx, ecx
    jz      .no_ext_fw
    cmp     ecx, 65520
    ja      .ext_fw_oversized
    mov     edx, ecx
    mov     edi, 0x00020000
    cld
    rep     movsb
    mov     ecx, 0x00010000
    sub     ecx, edx
    jbe     .ext_zero_done
    xor     eax, eax
    rep     stosb
.ext_zero_done:
    mov     ebx, 1
    jmp     short .no_ext_fw
.ext_fw_oversized:
    mov     ebx, 2
.no_ext_fw:

    ; Return to 16-bit Real Mode through 16-bit protected mode
    jmp     0x0018:.pm16_exit

[BITS 16]
.pm16_exit:
    mov     ax, 0x0020
    mov     ds, ax
    mov     es, ax
    mov     ss, ax
    mov     fs, ax
    mov     gs, ax

    mov     eax, cr0
    and     eax, ~1
    mov     cr0, eax
    jmp     BOOT_FIRMWARE_SEG:.back_real16

.back_real16:
    ; Hold staged flag in SI and read CAR handoff fields before teardown
    mov     si, bx

    mov     ax, CAR_STACK_SEG
    mov     ds, ax
    mov     bx, [CAR_HANDOFF_OFF + HO_OFF_HOST_VID]
    mov     dx, [CAR_HANDOFF_OFF + HO_OFF_HOST_DID]
    mov     ecx, [CAR_HANDOFF_OFF + HO_OFF_RAM_BYTES]
    mov     al, [CAR_HANDOFF_OFF + HO_OFF_HAS_MTRR]
    mov     ah, [CAR_HANDOFF_OFF + HO_OFF_CPU_BITS]
    mov     di, [CAR_HANDOFF_OFF + HO_OFF_HAS_CPUID]   ; low byte = has_cpuid

    ; Switch stack to DRAM (0x0000:0x7C00) before tearing down CAR MTRRs
    xor     bp, bp
    mov     ss, bp
    xor     esp, esp
    mov     sp, BOOT_STACK_PTR

    push    di
    push    ax
    push    bx
    push    dx
    push    ecx
    push    si
    call    car_teardown_dram
    pop     si
    pop     ecx
    pop     dx
    pop     bx
    pop     ax                          ; AH = cpu_bits (32 or 64)
    pop     di                          ; low byte = has_cpuid

    push    ax
    mov     ax, BOOT_FIRMWARE_SEG
    mov     ds, ax

    ; Clear scratch RAM (0x0000:0x0500-0x05FF) and write handoff fields
    xor     ax, ax
    mov     es, ax
    push    di
    mov     di, 0x0500
    push    cx
    mov     cx, 64
    xor     eax, eax
    cld
    rep     stosd
    pop     cx
    pop     di
    pop     ax

    mov     [es:SCRATCH_HOST_VID], bx
    mov     [es:SCRATCH_HOST_DID], dx
    mov     [es:SCRATCH_TOTAL_RAM], ecx
    mov     [es:SCRATCH_CPU_BITS], ah
    push    ax
    mov     ax, di
    mov     [es:0x0505], al             ; has_cpuid (gates wbinvd in shadow trampoline)
    pop     ax

    call    pic_init
    call    pit_init

    ; Fail loudly if extended bios exceeded 65520 bytes instead of booting a stub
    cmp     si, 2
    je      ext_fw_size_err

    ; Print banner and shadow bios (BX = fw_ext_staged)
    push    si
    mov     si, msg_banner
    call    serial_print
    call    vga_print
    pop     bx

    %include "payload_call.asm"

ext_fw_size_err:
    mov     si, msg_ext_size_err
    call    serial_print
    call    vga_print
.halt_ext_size_err:
    hlt
    jmp     .halt_ext_size_err

; Pure 16-bit Real Mode path for 8086/80186/80286 CPUs (no 32-bit registers/ops).
boot_16bit_fallback:
    xor     ax, ax
    mov     ss, ax
    mov     sp, BOOT_STACK_PTR
    mov     es, ax

    mov     di, 0x0500
    mov     cx, 128
    cld
    rep     stosw

    mov     word [es:SCRATCH_TOTAL_RAM + 2], 0x0010     ; 1 MiB conventional RAM assumption
    mov     byte [es:SCRATCH_CPU_BITS], 16

    ; Probe COM1 scratchpad (0x3FF) before initializing UART
    mov     dx, COM1_PORT + 7
    mov     al, 0xA5
    out     dx, al
    in      al, dx
    cmp     al, 0xA5
    jne     .skip_16bit_com1
    ; Initialize COM1 UART (0x3F8, 115200 8N1) using pure 16-bit ops
    mov     dx, COM1_PORT + 1
    xor     al, al
    out     dx, al
    mov     dx, COM1_PORT + 3
    mov     al, 0x80
    out     dx, al
    mov     dx, COM1_PORT
    mov     al, 0x01
    out     dx, al
    mov     dx, COM1_PORT + 1
    xor     al, al
    out     dx, al
    mov     dx, COM1_PORT + 3
    mov     al, 0x03
    out     dx, al
    mov     dx, COM1_PORT + 2
    mov     al, 0xC7
    out     dx, al
    mov     dx, COM1_PORT + 4
    mov     al, 0x0B
    out     dx, al
.skip_16bit_com1:

    mov     ax, BOOT_FIRMWARE_SEG
    mov     ds, ax
    call    pic_init
    call    pit_init

    mov     si, msg_cpu_16bit
    call    serial_print
    call    vga_print

    ; Refuse to jump into un-staged >56 KiB extended bios on 16-bit CPUs
    cmp     word [cs:romstage_patch_hdr + 16], 0
    jne     .ext_fw_16bit_err
    cmp     word [cs:romstage_patch_hdr + 18], 0
    jne     .ext_fw_16bit_err
    xor     bx, bx                      ; fw_ext_staged = 0
    jmp     shadow_and_boot
.ext_fw_16bit_err:
    mov     si, msg_ext_16bit_err
    call    serial_print
    call    vga_print
.halt_16bit_err:
    hlt
    jmp     .halt_16bit_err

; 16-bit Real Mode COM1 output
serial_tx_char:
    push    dx
    push    ax
    push    cx
    mov     ah, al
    mov     dx, COM1_PORT + 5
    in      al, dx
    cmp     al, 0xFF
    je      .tx_done
    mov     cx, 0xFFFF
.wait_empty:
    test    al, 0x20
    jnz     .send_byte
    dec     cx
    jz      .tx_done
    in      al, dx
    jmp     .wait_empty
.send_byte:
    mov     al, ah
    mov     dx, COM1_PORT
    out     dx, al
.tx_done:
    pop     cx
    pop     ax
    pop     dx
    ret

serial_print:
    push    si
    push    ax
.loop:
    lodsb
    test    al, al
    jz      .done
    cmp     al, 10
    jne     .send
    push    ax
    mov     al, 13
    call    serial_tx_char
    pop     ax
.send:
    call    serial_tx_char
    jmp     .loop
.done:
    pop     ax
    pop     si
    ret

; Enable A20 gate before entering PM32 and accessing 0xFFFFxxxx.
; Probes 0x0000:0x0500 vs 0xFFFF:0x0510; tries KBC 0x64/0x60 (0xD1/0xDF) then Fast A20 (0x92 bit 1).
enable_a20:
    push    ax
    push    cx
    push    dx
    push    ds
    push    es

    call    a20_test_enabled
    jnc     .a20_done

    ; Attempt 1: 8042 KBC output port (0xD1 / 0xDF) with bounded timeouts
    in      al, 0x64
    cmp     al, 0xFF
    je      .a20_try_fast
    call    a20_kbc_wait_ibf
    jc      .a20_try_fast
    mov     al, 0xD1
    out     0x64, al
    call    a20_kbc_wait_ibf
    jc      .a20_try_fast
    mov     al, 0xDF
    out     0x60, al
    call    a20_kbc_wait_ibf
    mov     cx, 64
.a20_kbc_settle:
    in      al, 0x80
    loop    .a20_kbc_settle

    call    a20_test_enabled
    jnc     .a20_done

.a20_try_fast:
    ; Attempt 2: Fast A20 port 0x92 bit 1 (clear bit 0 so fast reset is never triggered)
    in      al, 0x92
    cmp     al, 0xFF
    je      .a20_done
    test    al, 0x02
    jnz     .a20_done
    and     al, 0xFE
    or      al, 0x02
    out     0x92, al

.a20_done:
    pop     es
    pop     ds
    pop     dx
    pop     cx
    pop     ax
    ret

a20_kbc_wait_ibf:
    mov     cx, 0xFFFF
.a20_ibf_loop:
    in      al, 0x64
    test    al, 0x02
    jz      .a20_ibf_ok
    loop    .a20_ibf_loop
    stc
    ret
.a20_ibf_ok:
    clc
    ret

; CF=0 if 0x0000:0x0500 and 0xFFFF:0x0510 do not wrap; CF=1 if wrapped or low RAM unavailable.
a20_test_enabled:
    xor     ax, ax
    mov     ds, ax
    mov     ax, 0xFFFF
    mov     es, ax

    mov     ah, [ds:0x0500]
    mov     al, [es:0x0510]
    push    ax

    mov     byte [ds:0x0500], 0x5A
    in      al, 0x80
    cmp     byte [ds:0x0500], 0x5A
    jne     .a20_wrapped

    mov     byte [ds:0x0500], 0x00
    mov     byte [es:0x0510], 0xFF
    in      al, 0x80
    cmp     byte [ds:0x0500], 0xFF
    je      .a20_wrapped

    pop     ax
    mov     [es:0x0510], al
    mov     [ds:0x0500], ah
    clc
    ret

.a20_wrapped:
    pop     ax
    mov     [es:0x0510], al
    mov     [ds:0x0500], ah
    stc
    ret

; VGA text buffer output (0xB800 color or 0xB000 mono via 0x03CC bit 0)
vga_print:
    push    es
    push    si
    push    di
    push    ax
    push    bx
    push    dx

    mov     dx, 0x03CC
    in      al, dx
    cmp     al, 0xFF
    je      .no_vga
    test    al, 0x02
    jz      .no_vga

    mov     bx, 0xB000
    test    al, 0x01
    jz      .vga_seg_ok
    mov     bx, VGA_TEXT_SEG
.vga_seg_ok:

    xor     ax, ax
    mov     es, ax
    mov     di, [es:0x0500]

    mov     es, bx

.loop:
    lodsb
    test    al, al
    jz      .done
    cmp     al, 10
    je      .newline
    mov     ah, 0x0F
    stosw
    ; Clamp VGA text cursor within 80x25 buffer (4000 bytes)
    cmp     di, 4000
    jb      .loop
    xor     di, di
    jmp     .loop

.newline:
    mov     ax, di
    xor     dx, dx
    mov     bx, 160
    div     bx
    inc     ax
    mul     bx
    cmp     ax, 4000
    jb      .nl_ok
    xor     ax, ax
.nl_ok:
    mov     di, ax
    jmp     .loop

.done:
    xor     ax, ax
    mov     es, ax
    mov     [es:0x0500], di

.no_vga:
    pop     dx
    pop     bx
    pop     ax
    pop     di
    pop     si
    pop     es
    ret

%include "lpc_early.asm"
%include "pic.asm"
%include "pit.asm"

align 8
boot_gdt:
    dq 0x0000000000000000               ; 0x00: null
    dq 0x00CF9B000000FFFF               ; 0x08: 32-bit code (base=0, limit=4 GiB, A=1 for RO flash/strict CPUs)
    dq 0x00CF93000000FFFF               ; 0x10: 32-bit data (base=0, limit=4 GiB, A=1)
    dq 0xFF009BFF0000FFFF               ; 0x18: 16-bit code (base=0xFFFF0000, limit=64 KiB, A=1)
    dq 0x000093000000FFFF               ; 0x20: 16-bit data (base=0, limit=64 KiB, A=1)
boot_gdt_end:

boot_gdt_desc:
    dw (boot_gdt_end - boot_gdt - 1)
    dd (0xFFFF0000 + boot_gdt)

msg_banner          db "[IPO_Boot_Firmware] Hardware initialized. Shadowing bios...", 10, 0
msg_copying         db "[IPO_Boot_Firmware] Shadowing ROM segment 0xF000 to DRAM...", 10, 0
msg_cpu_16bit       db "[IPO_Boot_Firmware] 16-bit CPU detected. Bypassing 32-bit CAR/romstage.", 10, 0
msg_ext_16bit_err    db "[IPO_Boot_Firmware] ERROR: Extended >56 KiB bios unsupported on 16-bit CPU.", 10, 0
msg_ext_size_err     db "[IPO_Boot_Firmware] ERROR: Extended bios exceeds 65520-byte shadow limit!", 10, 0
