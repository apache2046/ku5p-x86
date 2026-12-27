; mbr10.asm: master boot record (440 bytes of code) for Windows 2000/XP on the bitstreams up to vd9: these raise #GP when IRETD goes to V86 mode with something in the upper half of EIP.
; NT takes the vector of INT 10h (C000:xxxx) as it is for EIP when it calls the video BIOS. So the vector gets the segment 0: a far jump to the BIOS at 0000:03C0 (vectors F0h..F2h, not used).
; With the corrected core (rtl/sys_unit.sv) nobody needs it. nasm -f bin -o mbr10.bin mbr10.asm
        bits 16
        org 0x600
        cli
        xor     ax, ax
        mov     ss, ax
        mov     sp, 0x7C00
        mov     ds, ax
        mov     es, ax
        sti
        cld
        mov     si, 0x7C00
        mov     di, 0x600
        mov     cx, 256
        rep     movsw
        jmp     0:go
go:     cmp     word [0x42], 0                  ; INT 10h: segment 0 already?
        je      part
        mov     eax, [0x40]
        mov     byte [0x3C0], 0xEA              ; JMP FAR to the old vector
        mov     [0x3C1], eax
        mov     dword [0x40], 0x3C0
part:   mov     si, 0x7BE                       ; the active partition
        mov     cx, 4
.next:  test    byte [si], 0x80
        jnz     .found
        add     si, 16
        loop    .next
        mov     bx, m_none
        jmp     stop
.found: mov     eax, [si + 8]
        mov     [dap.lba], eax
        push    si
        mov     si, dap
        mov     ah, 0x42
        int     0x13
        pop     si
        mov     bx, m_read
        jc      stop
        mov     bx, m_boot
        cmp     word [0x7DFE], 0xAA55
        jne     stop
        jmp     0:0x7C00                        ; DL: drive, SI: entry of the partition
stop:   mov     al, [bx]
        test    al, al
        jz      $
        inc     bx
        push    bx
        mov     ah, 0x0E
        mov     bx, 7
        int     0x10
        pop     bx
        jmp     stop
m_none: db      'No active partition', 0
m_read: db      'Disk cannot be read', 0
m_boot: db      'No boot sector', 0
        align   4
dap:    db      16, 0
        dw      1, 0x7C00, 0
.lba:   dd      0, 0
        times   440 - ($ - $$) db 0
