; Cache-as-RAM (CAR) setup and teardown.
; Probes EFLAGS.ID before running CPUID and bypasses CAR on pre-CPUID or
; pre-MTRR CPUs instead of halting.
; Input: EBP[15:0] = reset EDX, BL = lpc_type (saved in EBP[23:16])

BITS 16

%include "contract.inc"

car_setup:
    mov     al, POST_CAR_START
    out     POST_PORT, al

    ; Pack lpc_type (BL) into EBP[23:16], keeping reset signature in EBP[15:0]
    and     ebp, 0x0000FFFF
    and     ebx, 0x000000FF
    shl     ebx, 16
    or      ebp, ebx

    ; Temp flags in SI until CAR scratch is zeroed:
    ;   SI[7:0]  = has_cpuid (0/1)
    ;   SI[15:8] = cpu_vendor (0=unknown, 1=type 1, 2=type 2)
    xor     esi, esi

    ; Check if 0x7000:0x7FF0 is already writable (warm reset or pre-initialized RAM)
    mov     ax, CAR_STACK_SEG
    mov     ds, ax
    mov     dword [0x7FF0], 0xA55A1234
    mov     dword [0x7FF4], 0x5AA5EDCB
    cmp     dword [0x7FF0], 0xA55A1234
    jne     .cold_pre_dram
    cmp     dword [0x7FF4], 0x5AA5EDCB
    jne     .cold_pre_dram

    ; RAM at 0x70000 responds; use temp stack at 0x7000:0x8000 to probe EFLAGS.ID
    mov     ax, CAR_STACK_SEG
    mov     ss, ax
    xor     esp, esp
    mov     sp, CAR_STACK_PTR

    pushfd
    pop     eax
    mov     ecx, eax
    xor     eax, 0x00200000             ; Toggle EFLAGS.ID (bit 21)
    push    eax
    popfd
    pushfd
    pop     eax
    push    ecx
    popfd
    xor     eax, ecx
    test    eax, 0x00200000
    jz      .car_bypass                 ; Pre-CPUID CPU: skip CPUID and MSR writes

    mov     si, 1                       ; has_cpuid = 1
    jmp     .check_vendor_and_mtrr

.cold_pre_dram:
    ; Cold boot without DRAM at 0x70000: check reset EDX family in EBP[11:8]
    mov     eax, ebp
    and     eax, 0x0F00
    cmp     eax, 0x0500
    jb      .car_bypass                 ; Family < 5 lacks reliable CPUID; skip CAR
    mov     si, 1

.check_vendor_and_mtrr:
    ; Classify CPUID leaf 0 vendor ID (1=type 1, 2=type 2)
    xor     eax, eax
    cpuid
    cmp     ebx, 0x756E6547
    jne     .chk_amd
    cmp     edx, 0x49656E69
    jne     .chk_amd
    cmp     ecx, 0x6C65746E
    jne     .chk_amd
    or      si, (1 << 8)
    jmp     .chk_mtrr_bit

.chk_amd:
    cmp     ebx, 0x68747541
    jne     .chk_mtrr_bit
    cmp     edx, 0x69746E65
    jne     .chk_mtrr_bit
    cmp     ecx, 0x444D4163
    jne     .chk_mtrr_bit
    or      si, (2 << 8)

.chk_mtrr_bit:
    mov     eax, 1
    cpuid
    test    edx, (1 << 12)              ; CPUID.1:EDX[12] = MTRR
    jnz     .has_mtrr
    jmp     .car_bypass                 ; Pre-MTRR CPU: skip CAR setup

.has_mtrr:
    ; Query MAXPHYADDR for MTRR PHYSMASK0 high bits
    mov     eax, 0x80000000
    cpuid
    cmp     eax, 0x80000008
    jb      .use_default_pae
    mov     eax, 0x80000008
    cpuid
    and     eax, 0xFF
    test    eax, eax
    jnz     .calc_mask

.use_default_pae:
    mov     eax, 1
    cpuid
    test    edx, (1 << 6)
    mov     eax, 32
    jz      .calc_mask
    mov     eax, 36

.calc_mask:
    cmp     eax, 52
    jbe     .mask_pa_ok
    mov     eax, 52
.mask_pa_ok:
    xor     edx, edx
    cmp     eax, 32
    jbe     .mask_done
    mov     ecx, eax
    sub     ecx, 32
    mov     edx, 1
    shl     edx, cl
    dec     edx

.mask_done:
    mov     ebx, edx

    ; Check IA32_MTRRCAP.VCNT BEFORE modifying CR0, wbinvd, or MSR_MTRR_DEF_TYPE
    ; so VCNT == 0 never leaves DEF_TYPE set to UC.
    mov     ecx, 0x000000FE             ; IA32_MTRRCAP
    rdmsr
    and     eax, 0xFF                   ; VCNT (true 8-bit architectural field)
    test    eax, eax
    jz      .car_bypass
    mov     edi, eax

    ; Disable and flush caches before programming MTRR0
    mov     eax, cr0
    or      eax, (1 << 30)
    and     eax, ~(1 << 29)
    mov     cr0, eax
    wbinvd

    ; Enable MTRRs with UC default type (fixed MTRRs disabled) during CAR
    mov     ecx, MSR_MTRR_DEF_TYPE
    xor     edx, edx
    mov     eax, 0x00000800
    wrmsr

    ; Clear all variable MTRRs (0..VCNT-1) so stale warm-reset entries cannot overlap CAR
    mov     ecx, MSR_MTRR_PHYSBASE0
.clr_mtrrs:
    test    edi, edi
    jz      .clr_mtrrs_done
    xor     eax, eax
    xor     edx, edx
    wrmsr                               ; PHYSBASEi = 0
    inc     ecx
    wrmsr                               ; PHYSMASKi = 0 (Valid=0)
    inc     ecx
    dec     edi
    jmp     .clr_mtrrs
.clr_mtrrs_done:

    %if ((CAR_SIZE & (CAR_SIZE - 1)) != 0) || (CAR_SIZE < 0x1000) || (CAR_SIZE > 0x10000)
        %error "CAR_SIZE must be a power of 2 in [4 KiB, 64 KiB]"
    %endif

    ; Map CAR window (CAR_BASE..CAR_BASE+CAR_SIZE-1) as WB in MTRR0
    mov     ecx, MSR_MTRR_PHYSBASE0
    xor     edx, edx
    mov     eax, CAR_BASE | MTRR_TYPE_WB
    wrmsr

    mov     ecx, MSR_MTRR_PHYSMASK0
    mov     edx, ebx
    mov     eax, ((~(CAR_SIZE - 1)) & 0xFFFFF000) | 0x00000800
    wrmsr

    ; Briefly enable cache to populate CAR lines
    mov     eax, cr0
    and     eax, ~(1 << 30)
    mov     cr0, eax

    mov     ax, CAR_STACK_SEG
    mov     es, ax
    xor     di, di
    xor     eax, eax
    cld

    mov     cx, CAR_SIZE / 4
    rep     stosd

    ; Lock cache in no-eviction mode (CR0.CD = 1)
    mov     eax, cr0
    or      eax, (1 << 30)
    mov     cr0, eax

    mov     dl, 1                       ; has_mtrr = 1
    jmp     .finalize_car_scratch

.car_bypass:
    mov     al, POST_NOMTRR_BYPASS
    out     POST_PORT, al

    ; Enable caches (CD=0, NW=0) on pre-CPUID / pre-MTRR CPUs
    mov     eax, cr0
    and     eax, ~((1 << 30) | (1 << 29))
    mov     cr0, eax

    mov     ax, CAR_STACK_SEG
    mov     es, ax
    xor     di, di
    xor     eax, eax
    cld
    mov     cx, 64
    rep     stosd
    xor     dl, dl                      ; has_mtrr = 0

.finalize_car_scratch:
    mov     ax, CAR_STACK_SEG
    mov     ss, ax
    xor     esp, esp
    mov     sp, CAR_STACK_PTR

    mov     ax, CAR_STACK_SEG
    mov     es, ax
    xor     di, di
    xor     eax, eax
    cld
    mov     cx, 64
    rep     stosd

    mov     ax, si
    mov     [es:CAR_HAS_CPUID], al
    mov     [es:CAR_HAS_MTRR], dl
    mov     [es:CAR_CPU_VENDOR], ah

    mov     eax, ebp
    shr     eax, 16
    mov     [es:CAR_LPC_TYPE], al

    ; Record supported CPU bitness (32 vs 64 via Extended CPUID EDX[29] Long Mode)
    mov     byte [es:CAR_CPU_BITS], 32
    mov     byte [es:CAR_HAS_LM], 0
    cmp     byte [es:CAR_HAS_CPUID], 1
    jne     .cpu_bits_done
    mov     eax, 0x80000000
    cpuid
    cmp     eax, 0x80000001
    jb      .cpu_bits_done
    mov     eax, 0x80000001
    cpuid
    test    edx, (1 << 29)              ; CPUID.80000001h:EDX[29] = LM
    jz      .cpu_bits_done
    mov     byte [es:CAR_HAS_LM], 1
    mov     byte [es:CAR_CPU_BITS], 64
.cpu_bits_done:

    mov     al, POST_CAR_OK
    out     POST_PORT, al
    jmp     car_setup_finished

; Tear down CAR after switching the stack to verified DRAM.
; Input: AL = has_mtrr (1 to reprogram MTRRs for DRAM WB / MMIO UC)
;        ECX = total_ram_bytes (detected top of usable RAM)
car_teardown_dram:
    test    al, al
    jz      .teardown_nomtrr

    push    ecx                         ; save total_ram_bytes on DRAM stack

    ; Ensure no-fill cache mode (CR0.CD=1, CR0.NW=0) and flush before changing MTRRs
    mov     eax, cr0
    or      eax, (1 << 30)
    and     eax, ~(1 << 29)
    mov     cr0, eax
    wbinvd

    ; Bracket all MTRR writes with DEF_TYPE.E = 0 (fixed and variable MTRRs disabled)
    mov     ecx, MSR_MTRR_DEF_TYPE
    xor     edx, edx
    xor     eax, eax
    wrmsr

    mov     eax, 0x80000000
    cpuid
    cmp     eax, 0x80000008
    jb      .td_default_pae
    mov     eax, 0x80000008
    cpuid
    and     eax, 0xFF
    test    eax, eax
    jnz     .td_calc_mask
.td_default_pae:
    mov     eax, 1
    cpuid
    test    edx, (1 << 6)
    mov     eax, 32
    jz      .td_calc_mask
    mov     eax, 36
.td_calc_mask:
    cmp     eax, 52
    jbe     .td_pa_ok
    mov     eax, 52
.td_pa_ok:
    xor     ebx, ebx
    cmp     eax, 32
    jbe     .td_mask_done
    mov     ecx, eax
    sub     ecx, 32
    mov     ebx, 1
    shl     ebx, cl
    dec     ebx
.td_mask_done:

    ; Check IA32_MTRRCAP and clear all variable MTRRs before programming UC hole(s)
    mov     ecx, 0x000000FE             ; IA32_MTRRCAP
    rdmsr
    push    eax                         ; [esp] = IA32_MTRRCAP, [esp+4] = total_ram_bytes
    and     eax, 0xFF
    mov     edi, eax                    ; EDI = VCNT

    mov     ecx, MSR_MTRR_PHYSBASE0
    mov     esi, edi
.td_clr_var:
    test    esi, esi
    jz      .td_clr_var_done
    xor     eax, eax
    xor     edx, edx
    wrmsr
    inc     ecx
    wrmsr
    inc     ecx
    dec     esi
    jmp     .td_clr_var
.td_clr_var_done:

    ; Derive UC hole(s) [tolud .. 4 GiB) from actual detected top of RAM using top-down
    ; power-of-2 decomposition so the highest MMIO/APIC/Flash space is always UC first.
    push    ebp                         ; [esp]=ebp, [esp+4]=MTRRCAP, [esp+8]=total_ram_bytes
    mov     eax, [esp + 8]
    and     eax, 0xFFF00000             ; align down to 1 MiB
    test    eax, eax
    jnz     .td_tolud_nz
    mov     eax, 0xE0000000             ; unknown RAM size: protect top 512 MiB MMIO/ROM
.td_tolud_nz:
    cmp     eax, 0xE0000000
    jbe     .td_tolud_ok
    mov     eax, 0xE0000000
.td_tolud_ok:
    mov     esi, eax
    neg     esi                         ; ESI = rem = 4 GiB - tolud (mod 2^32)
    mov     ebp, MSR_MTRR_PHYSBASE0     ; EBP = current PHYSBASE MSR index
    push    dword 0                     ; [esp] = cur_top (0 = 4 GiB)
.td_uc_loop:
    test    edi, edi
    jz      .td_uc_done
    test    esi, esi
    jz      .td_uc_done
    bsr     ecx, esi                    ; ECX = highest set bit index in rem
    mov     eax, 1
    shl     eax, cl                     ; EAX = aligned power-of-2 chunk size
    sub     esi, eax
    sub     [esp], eax                  ; cur_top -= sz
    push    eax                         ; [esp]=sz, [esp+4]=cur_top
    mov     ecx, ebp                    ; PHYSBASEi
    xor     edx, edx
    mov     eax, [esp + 4]              ; cur_top | MTRR_TYPE_UC (0x00)
    wrmsr
    pop     eax                         ; sz
    neg     eax                         ; mask_lo = ~(sz - 1) = (0 - sz)
    or      eax, 0x00000800             ; Valid = 1
    mov     edx, ebx                    ; mask_hi = MAXPHYADDR high mask
    mov     ecx, ebp
    inc     ecx                         ; PHYSMASKi
    wrmsr
    add     ebp, 2
    dec     edi
    jmp     .td_uc_loop
.td_uc_done:
    add     esp, 4                      ; pop cur_top
    pop     ebp
    pop     eax                         ; IA32_MTRRCAP
    add     esp, 4                      ; pop total_ram_bytes

    ; If fixed-range MTRRs are supported (IA32_MTRRCAP[8]), map low RAM WB,
    ; VGA VRAM (0xA0000-0xBFFFF) UC, and Option ROMs / BIOS (0xC0000-0xFFFFF) UC
    ; so unshadowed ROMs, MMIO windows, and PAM0 transitions cannot retain stale lines.
    mov     esi, 0x00000800 | MTRR_TYPE_WB
    test    eax, (1 << 8)               ; FIX bit
    jz      .td_set_def
    mov     ecx, 0x00000250             ; FIX64K_00000 (0x00000..0x7FFFF = WB)
    mov     eax, 0x06060606
    mov     edx, 0x06060606
    wrmsr
    mov     ecx, 0x00000258             ; FIX16K_80000 (0x80000..0x9FFFF = WB)
    wrmsr
    mov     ecx, 0x00000259             ; FIX16K_A0000 (0xA0000..0xBFFFF = UC)
    xor     eax, eax
    xor     edx, edx
    wrmsr
    mov     ecx, 0x00000268             ; FIX4K_C0000..F8000 (0xC0000..0xFFFFF = UC)
.td_fix4k:
    wrmsr
    inc     ecx
    cmp     ecx, 0x00000270
    jb      .td_fix4k
    or      esi, (1 << 10)              ; DEF_TYPE.FE = 1 (enable fixed MTRRs)
.td_set_def:
    ; Re-enable MTRRs with WB default type, then flush/invalidate before clearing CR0.CD
    mov     ecx, MSR_MTRR_DEF_TYPE
    xor     edx, edx
    mov     eax, esi
    wrmsr
    wbinvd

.teardown_nomtrr:
    mov     eax, cr0
    and     eax, ~((1 << 30) | (1 << 29))
    mov     cr0, eax
    ret

car_setup_finished:
