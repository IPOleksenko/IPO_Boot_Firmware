; Early southbridge flash/I/O decode and Super I/O COM1/KBC setup.
; Preserves EBP during register-only execution before CAR stack setup.

BITS 16

; Stackless decode routine; SI holds return offset
; Scans Bus 0 (0..31) for an Intel PCI-to-ISA/LPC bridge (class 0x06, subclass 0x01)
; so PIIX/PIIX3/PIIX4E/ICH bridges work at any slot (0:1.0, 0:4.0, 0:7.0, 0:31.0, ...).
lpc_early_flash_decode:
    ; BL = detected bridge type (0=none, 1=legacy ISA, 2=LPC)
    xor     ebx, ebx
    xor     cx, cx                      ; CL = PCI device (0..31)

.lpc_scan_loop:
    movzx   eax, cl
    shl     eax, 11
    or      eax, 0x80000000
    mov     edi, eax                    ; EDI = Bus 0, Dev CL, Fn 0 base addr

    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    cmp     ax, 0x8086
    jne     .lpc_scan_next

    ; Require PCI-to-ISA/LPC bridge (class 0x06, subclass 0x01)
    mov     eax, edi
    or      eax, 0x08
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    shr     eax, 16
    cmp     ax, 0x0601
    jne     .lpc_scan_next

    ; Re-read VID:DID to match PIIX family BEFORE checking ICH/PCH (DID >= 0x2400),
    ; because PIIX3/PIIX4/440MX DIDs (0x7000/0x7110/0x7198) are also >= 0x2400.
    mov     eax, edi
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    shr     eax, 16
    cmp     ax, 0x122E                  ; PIIX
    je      .piix_setup
    cmp     ax, 0x7000                  ; PIIX3
    je      .piix_setup
    cmp     ax, 0x7110                  ; PIIX4 / PIIX4E
    je      .piix_setup
    cmp     ax, 0x7198                  ; Intel 440MX
    je      .piix_setup
    cmp     ax, 0x7600                  ; PIIX5 (82372FB)
    je      .piix_setup
    cmp     ax, 0x2400                  ; ICH/PCH LPC bridges
    jae     .ich_setup
    jmp     .lpc_scan_next

.ich_setup:
    mov     bl, 2                       ; LPC bridge found

    ; Branch BEFORE writing 0x80/0x82:
    ;   ICH6+ (DID >= 0x2640): LPC_IO_DEC (0x80), LPC_EN (0x82), BIOS_DEC_EN1 (0xD8).
    ;   ICH1..ICH5 / 6300ESB (0x2410..0x25A1): COM_DEC (0xE0), FWH_DEC_EN1 (0xE3), LPC_EN (0xE6).
    cmp     ax, 0x2640
    jb      .ich_early_fwh

    ; ICH6+: LPC_IO_DEC (0x80: COMA=3F8, COMB=2F8) + LPC_EN (0x82: COMA/B, KBC, CNF1, CNF2)
    mov     eax, edi
    or      eax, 0x80
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    and     eax, 0xFFFFFF88             ; COMA_DEC[2:0]=000 (3F8), preserve reserved bits [3],[7]
    or      eax, 0x34030010             ; LPC_EN bits 0,1,10,12,13 + COMB=0x2F8
    mov     ecx, eax
    mov     eax, edi
    or      eax, 0x80
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    mov     eax, ecx
    out     dx, eax

    ; ICH6+: BIOS_DEC_EN1 at 0xD8 (16-bit)
    mov     eax, edi
    or      eax, 0xD8
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      ax, dx
    or      ax, 0xFFFF
    out     dx, ax
    jmp     .lpc_done

.ich_early_fwh:
    ; ICH1..ICH5 / 6300ESB: COM_DEC at byte 0xE0 (COMA=3F8, COMB=2F8)
    mov     eax, edi
    or      eax, 0xE0
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      al, dx
    and     al, 0x88
    or      al, 0x10
    out     dx, al

    ; ICH1..ICH5 / 6300ESB: FWH_DEC_EN1 at byte 0xE3
    mov     eax, edi
    or      eax, 0xE0
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA + 3
    mov     al, 0xFF
    out     dx, al

    ; ICH1..ICH5 / 6300ESB: LPC_EN at word 0xE6 (COMA/B, KBC, CNF1, CNF2)
    mov     eax, edi
    or      eax, 0xE4
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA + 2
    in      ax, dx
    or      ax, 0x3403
    out     dx, ax
    jmp     .lpc_done

.piix_setup:
    mov     bl, 1
    ; XBCS (0x4E): enable extended flash decode (bits 6-7) and KBC (bit 2)
    mov     eax, edi
    or      eax, 0x4C
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    in      eax, dx
    or      eax, 0x00C40000
    mov     ecx, eax
    mov     eax, edi
    or      eax, 0x4C
    mov     dx, PCI_CONFIG_ADDR
    out     dx, eax
    mov     dx, PCI_CONFIG_DATA
    mov     eax, ecx
    out     dx, eax
    jmp     .lpc_done

.lpc_scan_next:
    inc     cl
    cmp     cl, 32
    jb      .lpc_scan_loop

.lpc_done:
    jmp     si

; Early Super I/O init (requires CAR stack).
; Probes 0x2E and 0x4E across standard PnP unlock sequences to enable COM1 and KBC.
; Saves CAR_SUPERIO_PORT and CAR_SUPERIO_ID in CAR scratch.
sio_read_reg:
    ; DX = base port (0x2E or 0x4E), AL = index -> returns AL
    out     dx, al
    inc     dx
    in      al, dx
    dec     dx
    ret

sio_write_reg:
    ; DX = base port, AH = index, AL = value
    push    ax
    mov     al, ah
    out     dx, al
    pop     ax
    inc     dx
    out     dx, al
    dec     dx
    ret

sio_probe_and_enable_port:
    ; Input:  DX = index port (0x2E or 0x4E)
    ; Output: CF=0 with AX=chip ID if found, CF=1 otherwise
    push    bx
    push    cx
    xor     cx, cx

    ; Unlock key 1 (0x87, 0x87)
    mov     al, 0x87
    out     dx, al
    out     dx, al

    mov     al, 0x20
    call    sio_read_reg
    mov     bh, al
    mov     al, 0x21
    call    sio_read_reg
    mov     bl, al
    cmp     bx, 0xFFFF
    je      .try_smsc
    test    bx, bx
    jz      .try_smsc

    ; Type 1 Super I/O: UART1=LDN 2, KBC=LDN 5
    mov     cl, 2
    mov     ch, 5
    jmp     .enable_devices

.try_smsc:
    mov     al, 0xAA
    out     dx, al
    ; Unlock key 2 (0x55)
    mov     al, 0x55
    out     dx, al
    mov     al, 0x20
    call    sio_read_reg
    mov     bh, al
    mov     al, 0x21
    call    sio_read_reg
    mov     bl, al
    cmp     bx, 0xFFFF
    je      .try_ite
    test    bx, bx
    jz      .try_ite

    ; Type 2 Super I/O: UART1=LDN 4, KBC=LDN 7
    mov     cl, 4
    mov     ch, 7
    jmp     .enable_devices

.try_ite:
    mov     al, 0xAA
    out     dx, al
    ; Unlock key 3 (0x87, 0x01, 0x55, plus 0x55 on 0x2E or 0xAA on 0x4E)
    mov     al, 0x87
    out     dx, al
    mov     al, 0x01
    out     dx, al
    mov     al, 0x55
    out     dx, al
    cmp     dx, 0x2E
    je      .ite_2e
    mov     al, 0xAA
.ite_2e:
    out     dx, al
    mov     cl, 1                       ; Track ITE unlock mode for proper exit in .not_found

    mov     al, 0x20
    call    sio_read_reg
    mov     bh, al
    mov     al, 0x21
    call    sio_read_reg
    mov     bl, al
    cmp     bx, 0xFFFF
    je      .not_found
    test    bx, bx
    jz      .not_found

    ; Type 3 Super I/O: UART1=LDN 1, KBC=LDN 5
    mov     cl, 1
    mov     ch, 5

.enable_devices:
    ; Verify LDN register (0x07) echoes writes so FDC ports 0x3F0/0x370 never false-match
    mov     ah, 0x07
    mov     al, cl
    call    sio_write_reg
    mov     al, 0x07
    call    sio_read_reg
    cmp     al, cl
    jne     .not_found
    mov     ah, 0x07
    mov     al, 0x00
    call    sio_write_reg
    mov     al, 0x07
    call    sio_read_reg
    test    al, al
    jnz     .not_found

    ; Enable UART1 at 0x03F8, IRQ 4
    mov     ah, 0x07
    mov     al, cl
    call    sio_write_reg
    mov     ah, 0x60
    mov     al, 0x03
    call    sio_write_reg
    mov     ah, 0x61
    mov     al, 0xF8
    call    sio_write_reg
    mov     ah, 0x70
    mov     al, 0x04
    call    sio_write_reg
    mov     ah, 0x30
    mov     al, 0x01
    call    sio_write_reg

    ; Enable PS/2 KBC
    mov     ah, 0x07
    mov     al, ch
    call    sio_write_reg
    mov     ah, 0x30
    mov     al, 0x01
    call    sio_write_reg

    ; Exit PnP config mode (type 3 with CL==1 uses reg 0x02=0x02; type 1/2 use 0xAA)
    cmp     cl, 1
    jne     .exit_key_aa
    mov     ah, 0x02
    mov     al, 0x02
    call    sio_write_reg
    jmp     short .exit_done
.exit_key_aa:
    mov     al, 0xAA
    out     dx, al
.exit_done:
    mov     ax, bx
    clc
    pop     cx
    pop     bx
    ret

.not_found:
    cmp     cl, 1
    jne     .not_found_aa
    mov     ah, 0x02
    mov     al, 0x02
    call    sio_write_reg
    jmp     short .not_found_done
.not_found_aa:
    mov     al, 0xAA
    out     dx, al
.not_found_done:
    xor     ax, ax
    stc
    pop     cx
    pop     bx
    ret

superio_early_init:
    push    ax
    push    dx
    push    es

    mov     ax, CAR_STACK_SEG
    mov     es, ax
    mov     word [es:CAR_SUPERIO_PORT], 0
    mov     word [es:CAR_SUPERIO_ID], 0xFFFF

    mov     dx, 0x002E
    call    sio_probe_and_enable_port
    jnc     .sio_found

    mov     dx, 0x004E
    call    sio_probe_and_enable_port
    jnc     .sio_found

    ; Legacy Winbond W83977EF/W83877 and SMSC Super I/O config ports (e.g. ASUS P2B-LS)
    mov     dx, 0x03F0
    call    sio_probe_and_enable_port
    jnc     .sio_found

    mov     dx, 0x0370
    call    sio_probe_and_enable_port
    jc      .sio_done

.sio_found:
    mov     [es:CAR_SUPERIO_PORT], dx
    mov     [es:CAR_SUPERIO_ID], ax

.sio_done:
    pop     es
    pop     dx
    pop     ax
    ret
