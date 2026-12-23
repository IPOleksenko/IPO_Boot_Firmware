; Shadow bios into 0xF0000-0xFFFFF DRAM, lock PAM0 read-only, validate
; header, and jump to 0xF000:0x000C.
; Runs entirely from low RAM (0x0000:0x0600) after PAM0 switches when
; 0xF000:0xE000..0xFFEF no longer holds the bootblock.
; Input: BX = 0 to stage the top 64 KiB (-16 B reset vector) from ROM.

SHADOW_STAGE_SEG    equ 0x2000      ; Staging buffer (0x20000-0x2FFFF)
SHADOW_TRAMP_SEG    equ 0x0000
SHADOW_TRAMP_OFF    equ 0x0600      ; Low-RAM trampoline outside 0xF0000-0xFFFFF

%define TRAMP_ADDR(lbl) (SHADOW_TRAMP_OFF + ((lbl) - shadow_trampoline))

shadow_and_boot:
    push    bx
    mov     si, msg_copying
    call    serial_print
    call    vga_print
    pop     bx

    test    bx, bx
    jnz     .stage_ready

    ; Copy 56 KiB payload + 8 KiB bootblock (64 KiB - 16 B) from ROM to staging DRAM
    cld
    mov     ax, BOOT_FIRMWARE_SEG
    mov     ds, ax
    mov     ax, SHADOW_STAGE_SEG
    mov     es, ax
    xor     si, si
    xor     di, di
    xor     ax, ax
    mov     ds, ax
    mov     cl, [SCRATCH_CPU_BITS]
    mov     ax, BOOT_FIRMWARE_SEG
    mov     ds, ax
    cmp     cl, 32
    jb      .stage_copy16
    mov     cx, (FW_COPY_WORDS - 8) / 2
    rep     movsd
    jmp     short .stage_ready
.stage_copy16:
    mov     cx, FW_COPY_WORDS - 8
    rep     movsw

.stage_ready:
    ; Relocate trampoline + post-shadow verification below 0xF0000 before switching PAM0
    cld
    mov     ax, BOOT_FIRMWARE_SEG
    mov     ds, ax
    xor     ax, ax
    mov     es, ax
    mov     si, shadow_trampoline
    mov     di, SHADOW_TRAMP_OFF
    mov     cx, shadow_trampoline_end - shadow_trampoline
    rep     movsb

    xor     ax, ax
    mov     ds, ax
    jmp     SHADOW_TRAMP_SEG:SHADOW_TRAMP_OFF

shadow_trampoline:
    ; Preserve BX and clear pam_verified flag (0x0504).
    mov     [0x0502], bx
    mov     byte [0x0504], 0

    ; Program PAM0 only on supported 0x8086 host bridges (keeps 8086/286 path 16-bit safe)
    mov     ax, [SCRATCH_HOST_VID]
    cmp     ax, 0x8086
    jne     .non_intel_shadow
    mov     ax, [SCRATCH_HOST_DID]
    test    ax, ax
    jz      .non_intel_shadow

    ; Legacy Intel chipsets (430/440/810/815/850/E7500) -> PAM0 at 0x59
    ; Match i430FX (0x0122 in Bochs, 0x122D on silicon) BEFORE Core 0x01xx mask!
    cmp     ax, 0x0122
    je      .std_pam
    cmp     ax, 0x122D
    je      .std_pam
    cmp     ax, 0x1237
    je      .std_pam
    cmp     ax, 0x1250
    je      .std_pam
    cmp     ax, 0x1130
    je      .std_pam
    cmp     ax, 0x2530
    je      .std_pam
    cmp     ax, 0x2540
    je      .std_pam
    cmp     ax, 0x7030
    je      .std_pam
    cmp     ax, 0x7100
    je      .std_pam
    cmp     ax, 0x7120
    jb      .chk_pam_440
    cmp     ax, 0x7124
    jbe     .std_pam
.chk_pam_440:
    cmp     ax, 0x7180
    jb      .chk_pam_9xx
    cmp     ax, 0x71A2
    jbe     .std_pam
.chk_pam_9xx:
    ; Intel 845/865/875P/915/925/945/965/Q35/G3x/P3x/G4x/X38/X48 -> PAM0 at 0x90
    cmp     ax, 0x1A30
    je      .q35_pam
    cmp     ax, 0x2570
    je      .q35_pam
    cmp     ax, 0x2578
    je      .q35_pam
    cmp     ax, 0x2580
    jb      .chk_pam_core
    cmp     ax, 0x2FFF
    jbe     .q35_pam
.chk_pam_core:
    ; Intel Core/Sandy..Comet Lake host bridges -> PAM0 at 0x80
    mov     di, ax
    and     di, 0xFF00
    cmp     di, 0x0100
    je      .core_pam
    cmp     di, 0x0600
    je      .core_pam
    cmp     di, 0x0A00
    je      .core_pam
    cmp     di, 0x0C00
    je      .core_pam
    cmp     di, 0x0D00
    je      .core_pam
    cmp     di, 0x1600
    je      .core_pam
    cmp     di, 0x1900
    je      .core_pam
    cmp     di, 0x3E00
    je      .core_pam
    cmp     di, 0x5900
    je      .core_pam
    cmp     di, 0x9B00
    je      .core_pam
    jmp     short .non_intel_shadow

.core_pam:
    mov     esi, HOST_BRIDGE_PCI_ADDR + 0x80
    mov     bp, PCI_CONFIG_DATA
    jmp     short .enable_rw

.non_intel_shadow:
    ; If extended >56 KiB payload was staged to 0x2000:0000 on a non-Intel chipset,
    ; attempt copying it into writable 0xF000:0000 before verify/magic checks.
    cmp     word [0x0502], 0
    je      .enter_shadow
    cld
    mov     ax, SHADOW_STAGE_SEG
    mov     ds, ax
    mov     ax, FW_SHADOW_SEG
    mov     es, ax
    xor     si, si
    xor     di, di
    mov     cx, FW_COPY_WORDS - 8
    rep     movsw
    xor     ax, ax
    mov     ds, ax
    cmp     byte [0x0505], 0
    je      .enter_shadow
    wbinvd
    jmp     .enter_shadow

.q35_pam:
    mov     esi, HOST_BRIDGE_PCI_ADDR + (HOST_PAM0_EXT & 0xFC)
    mov     bp, PCI_CONFIG_DATA + (HOST_PAM0_EXT & 0x03)
    jmp     short .enable_rw

.std_pam:
    mov     esi, HOST_BRIDGE_PCI_ADDR + (HOST_PAM0_STD & 0xFC)
    mov     bp, PCI_CONFIG_DATA + (HOST_PAM0_STD & 0x03)

.enable_rw:
    ; Enable DRAM read/write in PAM0 while preserving low nibble
    mov     eax, esi
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, bp
    in      al, dx
    and     al, 0x0F
    mov     bl, al
    or      al, PAM_RW
    out     dx, al

    ; Preserve PCI config address across rep movsw (which clobbers SI/ESI[15:0])
    push    esi

    ; Copy 64 KiB minus 16 B reset vector into shadow DRAM (0xF000:0000)
    cld
    xor     ax, ax
    mov     ds, ax
    mov     cl, [SCRATCH_CPU_BITS]
    mov     ax, SHADOW_STAGE_SEG
    mov     ds, ax
    mov     ax, FW_SHADOW_SEG
    mov     es, ax
    xor     si, si
    xor     di, di
    cmp     cl, 32
    jb      .shadow_copy16
    mov     cx, (FW_COPY_WORDS - 8) / 2
    rep     movsd
    jmp     short .shadow_copy_done
.shadow_copy16:
    mov     cx, FW_COPY_WORDS - 8
    rep     movsw
.shadow_copy_done:
    xor     ax, ax
    mov     ds, ax
    ; Flush dirty shadow writes before locking PAM0 read-only (guarded by has_cpuid)
    cmp     byte [0x0505], 0
    je      .skip_wbinvd_rw
    wbinvd
.skip_wbinvd_rw:

    ; Restore PCI config address and lock shadow DRAM read-only (PAM_RE)
    pop     eax
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, bp
    mov     al, bl
    or      al, PAM_RE
    out     dx, al

    ; Read back PAM0 and verify bits [5:4] == PAM_RE
    in      al, dx
    and     al, 0x30
    cmp     al, PAM_RE
    je      .pam_lock_ok
    mov     si, TRAMP_ADDR(tramp_msg_pam_fail)
    call    .tramp_serial_print
    call    .tramp_vga_print
    jmp     .tramp_halt

.pam_lock_ok:
    mov     byte [0x0504], 1            ; pam_verified = 1
    ; Invalidate stale ROM lines in I-cache/D-cache after PAM0 lock
    cmp     byte [0x0505], 0
    je      .enter_shadow
    wbinvd

.enter_shadow:
    xor     ax, ax
    mov     ds, ax
    cmp     byte [0x0504], 1
    jne     .msg_no_pam
    mov     si, TRAMP_ADDR(tramp_msg_shadow_ok)
    jmp     short .print_shadow_status
.msg_no_pam:
    mov     si, TRAMP_ADDR(tramp_msg_shadow_nopam)
.print_shadow_status:
    call    .tramp_serial_print
    call    .tramp_vga_print

    ; Check magic signature at 0xF000:0x0000 and set entry offset in BX
    mov     ax, FW_SHADOW_SEG
    mov     es, ax
    cld
    mov     si, TRAMP_ADDR(tramp_magic_bios)
    xor     di, di
    mov     cx, 12
    repe    cmpsb
    mov     bx, FW_ENTRY_OFF
    je      .tramp_check_copy

    mov     si, TRAMP_ADDR(tramp_msg_fw_invalid)
    call    .tramp_serial_print
    call    .tramp_vga_print
    jmp     .tramp_halt

.tramp_check_copy:
    ; Verify full 65520-byte shadowed image (including entry dword at 0x000C)
    ; matches staging buffer at 0x2000:0000 (16-bit safe for all CPUs).
    mov     ax, SHADOW_STAGE_SEG
    mov     ds, ax
    mov     ax, FW_SHADOW_SEG
    mov     es, ax
    xor     si, si
    xor     di, di
    mov     cx, FW_COPY_WORDS - 8
    cld
    repe    cmpsw
    je      .tramp_fw_valid

    xor     ax, ax
    mov     ds, ax
    mov     si, TRAMP_ADDR(tramp_msg_verify_fail)
    call    .tramp_serial_print
    call    .tramp_vga_print
    jmp     .tramp_halt

.tramp_fw_valid:
    xor     ax, ax
    mov     ds, ax
    mov     es, ax
    mov     si, TRAMP_ADDR(tramp_msg_fw_ok)
    call    .tramp_serial_print
    call    .tramp_vga_print

    ; Format dynamic CS:IP target (FW_SHADOW_SEG:BX) as 4-hex:4-hex\n\0
    mov     di, TRAMP_ADDR(tramp_hex_buf)
    mov     dx, FW_SHADOW_SEG
    call    .tramp_fmt_hex16
    mov     al, ':'
    stosb
    mov     dx, bx
    call    .tramp_fmt_hex16
    mov     al, 10
    stosb
    xor     al, al
    stosb

    mov     si, TRAMP_ADDR(tramp_hex_buf)
    call    .tramp_serial_print
    call    .tramp_vga_print

    xor     ax, ax
    mov     ds, ax
    mov     es, ax
    cmp     byte [SCRATCH_CPU_BITS], 32
    jb      .skip_fg_zero
    mov     fs, ax
    mov     gs, ax
.skip_fg_zero:
    mov     ss, ax
    mov     sp, BOOT_STACK_PTR
    cli

    mov     ax, FW_SHADOW_SEG
    push    ax
    push    bx
    retf

; Format 16-bit value in DX as 4 uppercase hex ASCII chars into ES:DI (8086-safe)
.tramp_fmt_hex16:
    push    cx
    push    ax
    mov     si, 4
.fmt_hex_loop:
    mov     cl, 4
    rol     dx, cl
    mov     al, dl
    and     al, 0x0F
    add     al, '0'
    cmp     al, '9'
    jbe     .fmt_hex_store
    add     al, 7
.fmt_hex_store:
    stosb
    dec     si
    jnz     .fmt_hex_loop
    pop     ax
    pop     cx
    ret

.tramp_halt:
    mov     si, TRAMP_ADDR(tramp_msg_halted)
    call    .tramp_serial_print
    call    .tramp_vga_print
.tramp_halt_loop:
    hlt
    jmp     short .tramp_halt_loop

; Self-contained 16-bit Real Mode COM1 output (safe when 0xF000:E000 is replaced)
.tramp_serial_tx:
    push    dx
    push    ax
    push    cx
    mov     ah, al
    mov     dx, COM1_PORT + 5
    in      al, dx
    cmp     al, 0xFF
    je      .tramp_tx_done
    mov     cx, 0xFFFF
.tramp_wait_empty:
    test    al, 0x20
    jnz     .tramp_send_byte
    dec     cx
    jz      .tramp_tx_done
    in      al, dx
    jmp     short .tramp_wait_empty
.tramp_send_byte:
    mov     al, ah
    mov     dx, COM1_PORT
    out     dx, al
.tramp_tx_done:
    pop     cx
    pop     ax
    pop     dx
    ret

.tramp_serial_print:
    push    si
    push    ax
.tramp_ser_loop:
    lodsb
    test    al, al
    jz      .tramp_ser_done
    cmp     al, 10
    jne     .tramp_ser_send
    push    ax
    mov     al, 13
    call    .tramp_serial_tx
    pop     ax
.tramp_ser_send:
    call    .tramp_serial_tx
    jmp     short .tramp_ser_loop
.tramp_ser_done:
    pop     ax
    pop     si
    ret

; Self-contained 16-bit VGA text output (0xB800:0000, cursor at 0x0000:0500)
.tramp_vga_print:
    push    es
    push    si
    push    di
    push    ax
    push    bx
    push    dx

    mov     dx, 0x03CC
    in      al, dx
    cmp     al, 0xFF
    je      .tramp_no_vga
    test    al, 0x02
    jz      .tramp_no_vga

    mov     bx, 0xB000
    test    al, 0x01
    jz      .tramp_vga_seg_ok
    mov     bx, VGA_TEXT_SEG
.tramp_vga_seg_ok:

    xor     ax, ax
    mov     es, ax
    mov     di, [es:0x0500]

    mov     es, bx

.tramp_vga_loop:
    lodsb
    test    al, al
    jz      .tramp_vga_done
    cmp     al, 10
    je      .tramp_vga_nl
    mov     ah, 0x0F
    stosw
    cmp     di, 4000
    jb      .tramp_vga_loop
    xor     di, di
    jmp     short .tramp_vga_loop

.tramp_vga_nl:
    mov     ax, di
    xor     dx, dx
    mov     bx, 160
    div     bx
    inc     ax
    mul     bx
    cmp     ax, 4000
    jb      .tramp_nl_ok
    xor     ax, ax
.tramp_nl_ok:
    mov     di, ax
    jmp     short .tramp_vga_loop

.tramp_vga_done:
    xor     ax, ax
    mov     es, ax
    mov     [es:0x0500], di
    shr     di, 1
    mov     dx, 0x03D4
    mov     al, 0x0E
    out     dx, al
    inc     dx
    mov     ax, di
    mov     al, ah
    out     dx, al
    dec     dx
    mov     al, 0x0F
    out     dx, al
    inc     dx
    mov     ax, di
    out     dx, al

.tramp_no_vga:
    pop     dx
    pop     bx
    pop     ax
    pop     di
    pop     si
    pop     es
    ret

tramp_msg_shadow_ok    db "[IPO_Boot_Firmware] Shadow RAM locked (read-only). PAM verified.", 10, 0
tramp_msg_shadow_nopam db "[IPO_Boot_Firmware] PAM0 unchanged (unknown/non-Intel host bridge); verifying payload...", 10, 0
tramp_msg_pam_fail     db "[IPO_Boot_Firmware] ERROR: PAM0 read-only lock verification failed!", 10, 0
tramp_msg_fw_ok        db "[IPO_Boot_Firmware] BIOS magic & shadow copy verified. Jumping to 0x", 0
tramp_hex_buf          db "0000:0000", 10, 0
tramp_msg_fw_invalid   db "[IPO_Boot_Firmware] ERROR: BIOS magic header mismatch!", 10, 0
tramp_msg_verify_fail  db "[IPO_Boot_Firmware] ERROR: Shadow RAM copy verification mismatch!", 10, 0
tramp_msg_halted       db "[IPO_Boot_Firmware] System halted.", 10, 0
tramp_magic_bios db "IPO_BIOS", 0, 0, 0, 0
shadow_trampoline_end:
