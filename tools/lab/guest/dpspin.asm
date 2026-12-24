; DPSPIN: a DPMI program (as DOS/4GW games are): 32-bit protected mode in a DOS box, known values in all registers for about 40 s; answers on port E9h
        org 100h
        bits 16
start:  mov si, m0
        call say
        mov ah, 4Ah                     ; keep 64 KB, give back the rest
        mov bx, 1000h
        int 21h
        mov ax, 1687h                   ; DPMI host?
        int 2Fh
        test ax, ax
        jnz none
        mov [entry], di
        mov [entry + 2], es
        mov bx, si                      ; memory for the host
        test bx, bx
        jnz .a
        inc bx
.a:     mov ah, 48h
        int 21h
        jc none
        mov es, ax
        mov ax, cs
        movzx eax, ax
        shl eax, 4
        mov [base], eax
        mov ax, 1                       ; 32-bit program
        call far [entry]
        jc none
        xor ax, ax                      ; protected mode: a descriptor for 32-bit code with the same base
        mov cx, 1
        int 31h
        jc none
        mov [sel], ax
        mov bx, ax
        mov cx, [base + 2]
        mov dx, [base]
        mov ax, 7
        int 31h
        xor cx, cx
        mov dx, 0FFFFh
        mov ax, 8
        int 31h
        mov cx, 40FBh
        mov ax, 9
        int 31h
        mov ax, 2                       ; the BIOS data area
        mov bx, 40h
        int 31h
        mov [bda], ax
        push word [sel]
        push word pm32
        retf
none:   mov si, no
        call say
        mov ax, 4C01h
        int 21h
say:    lodsb
        out 0E9h, al
        cmp al, 10
        jne say
        ret
        bits 32
pm32:   mov es, [bda]
        mov eax, [es:6Ch]
        add eax, 728
        mov [end], eax
        push ds
        pop es
        mov ebx, 0x11112222
        mov ecx, 0x33334444
        mov edx, 0x55556666
        mov esi, 0x77778888
        mov edi, 0x9999AAAA
        mov ebp, 0xBBBBCCCC
l:      cmp ebx, 0x11112222
        jne bad
        cmp ecx, 0x33334444
        jne bad
        cmp edx, 0x55556666
        jne bad
        cmp esi, 0x77778888
        jne bad
        cmp edi, 0x9999AAAA
        jne bad
        cmp ebp, 0xBBBBCCCC
        jne bad
        inc dword [n]
        test dword [n], 0xFFFF
        jnz l
        push es
        mov es, [bda]
        mov eax, [es:6Ch]
        pop es
        cmp eax, [end]
        jb l
        mov esi, ok
        jmp short e
bad:    mov esi, wr
e:      lodsb
        out 0E9h, al
        cmp al, 10
        jne e
        mov ax, 4C00h
        int 21h
m0:     db "DPSPIN starts", 10
ok:     db "DPSPIN: all values kept", 10
wr:     db "DPSPIN: WRONG", 10
no:     db "DPSPIN: no DPMI", 10
        align 4
entry:  dd 0
base:   dd 0
sel:    dw 0
bda:    dw 0
n:      dd 0
end:    dd 0
