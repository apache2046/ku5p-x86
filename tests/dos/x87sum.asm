; x87sum.asm - checksums over the results of many x87 and MMX operations with pseudo-random operands. The same program for the RTL simulator (tb_k62) and for the board:
; equal sums = the synthesised units do what the RTL does (tools/lab/sim/x87sum.py builds both, runs the simulator and compares)
;   nasm -f bin -DN=10000 x87sum.asm -o X87SUM.COM            DOS, also in a window of Windows
;   nasm -f bin -DN=10000 -DFLAT x87sum.asm -o x87sum.bin     32-bit, loaded at 100000h; ends with HLT, the sums are at 'sums'
; (FBLD and FBSTP are not here: they need the system unit, which the bare simulator does not start)
CPU 686
%ifndef N
%define N 10000
%endif
%ifdef FLAT
BITS 32
ORG 0x100000
%define PTRS 4
%define DP dd
%else
BITS 16
ORG 0x100
%define PTRS 2
%define DP dw
%endif
main:
%ifdef FLAT
    jmp short go
    align 16
hdr:  dd sums, NOPS
go:
%else
    mov ax, cs
    mov ds, ax
    mov es, ax
    cld
%endif
    xor edi, edi
nextop:
    mov eax, edi
    imul eax, eax, 0x9E3779B1
    xor eax, 0x2545F491
    mov [seed], eax
    mov esi, edi
    shl esi, 3                          ; row of the operand table: exponent of a, range, exponent of b, range (words)
    mov ebp, N
    xor ebx, ebx
.loop:
    fninit
    fldcw [cw]
    movzx eax, word [rng + esi + 4]
    movzx ecx, word [rng + esi + 6]
    push edi
    mov edi, b
    call near gen
    pop edi
    movzx eax, word [rng + esi]
    movzx ecx, word [rng + esi + 2]
    push edi
    mov edi, a
    call near gen
    pop edi
    fld tword [b]
    fld tword [a]
%ifdef FLAT
    call dword [optab + edi*4]
%else
    call word [optab + edi*2]
%endif
    fstp tword [r]
    fnstsw ax
    rol ebx, 5
    xor ebx, [r]
    rol ebx, 5
    add ebx, [r + 4]
    rol ebx, 5
    xor bx, [r + 8]
    rol ebx, 3
    and ax, 0x0400                      ; C2
    xor bx, ax
    dec ebp
    jnz .loop
    mov [sums + edi*4], ebx
    inc edi
    cmp edi, NOPS
    jb nextop
    fninit
%ifdef FLAT
    hlt
%else
    xor edi, edi
.print:
    mov eax, [sums + edi*4]
    mov cx, 8
.dig:
    rol eax, 4
    push eax
    and al, 15
    cmp al, 10
    sbb al, 69h
    das
    mov dl, al
    mov ah, 2
    int 21h
    pop eax
    loop .dig
    mov dl, ' '
    mov ah, 2
    int 21h
    inc edi
    cmp edi, NOPS
    jb .print
    mov dx, crlf
    mov ah, 9
    int 21h
    mov ax, 4C00h
    int 21h
%endif

; a number at [edi]: exponent eax + random below ecx, bit 15 of eax: positive only
gen:
    push edx
    push eax
    call near rnd
    mov [edi], eax
    call near rnd
    or eax, 0x80000000
    mov [edi + 4], eax
    call near rnd
    mov edx, eax
    shr eax, 16
    push edx
    xor edx, edx
    div ecx
    mov ecx, edx
    pop edx
    pop eax
    btr eax, 15
    jc .pos
    and edx, 0x8000
    or ecx, edx
.pos:
    add eax, ecx
    mov [edi + 8], ax
    pop edx
    ret
rnd:                                    ; xorshift, 32 bits
    mov eax, [seed]
    push ecx
    mov ecx, eax
    shl ecx, 13
    xor eax, ecx
    mov ecx, eax
    shr ecx, 17
    xor eax, ecx
    mov ecx, eax
    shl ecx, 5
    xor eax, ecx
    mov [seed], eax
    pop ecx
    ret

op_add:   faddp st1, st0
    ret
op_sub:   fsubp st1, st0
    ret
op_mul:   fmulp st1, st0
    ret
op_div:   fdivp st1, st0
    ret
op_sqrt:  fsqrt
    ret
op_sin:   fsin
    ret
op_cos:   fcos
    ret
op_sincos: fsincos
    fnstsw ax
    test ax, 0x400
    jnz .big
    fsubp st1, st0
.big:
    ret
op_ptan:  fptan
    fnstsw ax
    test ax, 0x400
    jnz .big
    fstp st0
.big:
    ret
op_patan: fpatan
    ret
op_2xm1:  f2xm1
    ret
op_yl2x:  fyl2x
    ret
op_yl2xp1: fyl2xp1
    ret
op_prem:  fprem
    ret
op_prem1: fprem1
    ret
op_scale: frndint
    fscale
    ret
op_rndint: frndint
    ret
op_m64:   fstp qword [t]                ; rounded to double and single, read again, multiplied
    fstp dword [t + 8]
    fld qword [t]
    fmul dword [t + 8]
    ret
op_int:   fistp qword [t]
    fistp dword [t + 8]
    fild qword [t]
    fiadd dword [t + 8]
    ret
op_pc53:  fldcw [cw53]                  ; precision control: 53 bits, then 24
    fadd st0, st1
    fdivr st0, st1
    fldcw [cw24]
    fmul st0, st1
    ret
op_mmx:   fstp st0
    fstp st0
    movq mm0, [a]
    movq mm1, [b]
    movq mm2, mm0
    pmaddwd mm2, mm1
    movq mm3, mm0
    pmulhw mm3, mm1
    paddsw mm3, mm2
    movq mm4, mm1
    packuswb mm4, mm3
    punpcklbw mm0, mm4
    psubusb mm0, mm1
    psraw mm0, 3
    pcmpgtw mm1, mm3
    pxor mm0, mm1
    paddd mm0, mm2
    movd eax, mm0
    psrlq mm0, 32
    movd edx, mm0
    emms
    mov [t], eax
    mov [t + 4], edx
    fild qword [t]
    ret

align 4
optab: DP op_add, op_sub, op_mul, op_div, op_sqrt, op_sin, op_cos, op_sincos, op_ptan, op_patan, op_2xm1, op_yl2x, op_yl2xp1, op_prem, op_prem1, op_scale, op_rndint, op_m64, op_int, op_pc53, op_mmx
NOPS equ ($ - optab) / PTRS
align 4
%define PLUS 0x8000
rng:                                    ; exponent of a (st0), range; exponent of b (st1), range
    dw 16383-40, 80, 16383-40, 80       ; add
    dw 16383-40, 80, 16383-40, 80
    dw 1000, 15000, 16383-900, 1800     ; mul
    dw 1000, 15000, 16383-900, 1800
    dw PLUS+10, 32700, 16383, 1         ; sqrt
    dw 16383-70, 135, 16383, 1          ; sin: 2^-70 .. 2^65
    dw 16383-70, 135, 16383, 1
    dw 16383-20, 85, 16383, 1
    dw 16383-30, 60, 16383, 1
    dw 16383-40, 80, 16383-40, 80       ; patan
    dw 16383-60, 60, 16383, 1           ; 2^x-1: below 1
    dw PLUS+5000, 22000, 16383-20, 40   ; y log2 x
    dw 16383-60, 58, 16383-20, 40       ; y log2 (1+x)
    dw 16383-10, 75, 16383-10, 20       ; prem
    dw 16383-10, 75, 16383-10, 20
    dw 16383-2, 10, 16383-4, 12         ; scale
    dw 16383-3, 72, 16383, 1
    dw 16383-1100, 2200, 16383-160, 320 ; m64, m32
    dw 16383-3, 70, 16383-3, 40         ; integers
    dw 16383-40, 80, 16383-40, 80
    dw 0, 32767, 0, 32767               ; mmx: any bits
cw:   dw 0x037F
cw53: dw 0x027F
cw24: dw 0x007F
crlf: db 13, 10, '$'
align 8
seed: dd 0
align 8
a: times 16 db 0
b: times 16 db 0
r: times 16 db 0
t: times 16 db 0
sums: times NOPS dd 0
