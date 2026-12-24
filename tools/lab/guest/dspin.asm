; DSPIN: a DOS program that keeps known values in all registers for about 60 s and says so on port E9h
        org 100h
        bits 16
        mov si, m0
        call say
        push es
        mov ax, 40h
        mov es, ax
        mov eax, [es:6ch]
        add eax, 1092
        mov [end], eax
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
        push word 40h
        pop es
        mov eax, [es:6ch]
        pop es
        cmp eax, [end]
        jb l
        mov si, ok
        jmp e
bad:    mov si, wr
e:      call say
        mov ax, 4c00h
        int 21h
say:    lodsb
        out 0E9h, al
        cmp al, 10
        jne say
        ret
m0:     db "DSPIN starts", 10
ok:     db "DSPIN: all values kept", 10
wr:     db "DSPIN: WRONG", 10
n:      dd 0
end:    dd 0
