; corpus {"kind": "unicorn", "cat": "x87_stress", "seed": 4711048, "mode": "", "guards": "v6.4 to s33: of two NaNs with equal significands and different signs ST(0) was the result, not the positive one", "fixed": "after s33"}
bits 32
org 0x10010
cld
mov eax, 0x80000000
mov ecx, 0xffffffff
mov edx, 0x00008000
mov ebx, 0x00000001
mov ebp, 0x0000ffff
mov esi, 0x00008000
mov edi, 0xffffffff
mov dword [0x20200], 0x00000000
mov dword [0x20204], 0x3ff00000
mov dword [0x20208], 0x00000000
mov dword [0x2020c], 0xbff00000
mov dword [0x20210], 0x00000000
mov dword [0x20214], 0x40000000
mov dword [0x20218], 0x00000000
mov dword [0x2021c], 0xc00c0000
mov dword [0x20220], 0x00000000
mov dword [0x20224], 0x3fd00000
mov dword [0x20228], 0x00000000
mov dword [0x2022c], 0x3fc00000
mov dword [0x20230], 0x54442d18
mov dword [0x20234], 0x400921fb
mov dword [0x20238], 0x8b145769
mov dword [0x2023c], 0xc005bf0a
mov dword [0x20240], 0x667f3bcd
mov dword [0x20244], 0x3ff6a09e
mov dword [0x20248], 0x55555555
mov dword [0x2024c], 0x3fd55555
mov dword [0x20250], 0x00000000
mov dword [0x20254], 0x4031a000
mov dword [0x20258], 0x00000000
mov dword [0x2025c], 0xc0451800
mov dword [0x20260], 0x00000000
mov dword [0x20264], 0x40900200
mov dword [0x20268], 0x00000000
mov dword [0x2026c], 0xbfb00000
mov dword [0x20270], 0x00000000
mov dword [0x20274], 0x401c0000
mov dword [0x20278], 0x00000000
mov dword [0x2027c], 0x40260000
mov dword [0x20300], 0xbfa00000
mov dword [0x20304], 0x40100000
mov dword [0x20308], 0x3f400000
mov dword [0x2030c], 0x40d00000
mov dword [0x20310], 0x40700000
mov dword [0x20314], 0x41700000
mov dword [0x20318], 0x41700000
mov dword [0x2031c], 0x3f400000
mov dword [0x20340], 0xfffffffb
mov dword [0x20344], 0xffffff85
mov dword [0x20348], 0x00000400
mov dword [0x2034c], 0xffffff85
mov dword [0x20350], 0x00000400
mov dword [0x20354], 0xffffff85
mov dword [0x20358], 0xfffff000
mov dword [0x2035c], 0x00000002
mov dword [0x203a0], 0x00000001
mov dword [0x203a4], 0x00000000
mov dword [0x203a8], 0xc521974f
mov dword [0x203ac], 0xffffffff
mov dword [0x203b0], 0x00000001
mov dword [0x203b4], 0x00000000
mov dword [0x203b8], 0x56789abc
mov dword [0x203bc], 0x00001234
mov word [0x20380], 0x037f
mov word [0x20382], 0x077f
mov word [0x20384], 0x0b7f
mov word [0x20386], 0x0f7f
fld qword [0x20208]
fld qword [0x20218]
fld qword [0x20218]
fsubrp st1, st0
fild qword [0x203a8]
ftst
fnstsw ax
and eax, 0x7d00
xor ebx, eax
fld st2
fstp st0
fstp qword [0x20000]
fdivr qword [0x20258]
fld qword [0x20200]
fabs
fsqrt
fstp qword [0x20008]
fld st1
fdivr qword [0x20200]
fsub st1, st0
fchs
fld st0
fucom st3
fnstsw ax
and eax, 0x7d00
xor ebx, eax
fsubr st0, st1
fild word [0x2035c]
fchs
fabs
fsqrt
fxch st4
ftst
fnstsw ax
and eax, 0x7d00
xor ebx, eax
fld qword [0x20210]
fmul dword [0x2030c]
fistp word [0x20010]
fabs
fstp st0
fcom st3
fnstsw ax
and eax, 0x7d00
xor ebx, eax
fabs
fsqrt
fstp st0
fabs
fchs
fsub st0, st1
fmul st0, st1
fsub st2, st0
fmul qword [0x20260]
fmul dword [0x2030c]
fld st1
fild word [0x20358]
fsub qword [0x20248]
fldz
fdivr qword [0x20218]
fld qword [0x20228]
fmul dword [0x2030c]
fistp qword [0x20018]
fld qword [0x20260]
fmul dword [0x20310]
fistp dword [0x20020]
fld qword [0x20210]
fmul dword [0x20314]
fistp dword [0x20028]
fdiv qword [0x20200]
fsubr st3, st0
fsubr st0, st3
fstp dword [0x20030]
fld qword [0x20228]
fsubp st5, st0
fmulp st2, st0
fabs
fsqrt
fsubr st0, st3
fld qword [0x20208]
fmul dword [0x2031c]
fistp dword [0x20038]
fld st1
fstp st0
fxch st1
fild dword [0x20350]
fld st2
fmul st0, st5
fabs
fsqrt
fsubrp st1, st0
fxch st2
fabs
fsqrt
fdiv qword [0x20200]
fchs
fdiv qword [0x20238]
fabs
fld1
faddp st1, st0
fsubr st0, st4
fchs
fsubr st0, st2
fldz
fabs
fsqrt
fdiv qword [0x20250]
fstp qword [0x20040]
fadd st0, st3
fld1
fchs
fsubrp st2, st0
fsub dword [0x20300]
fld dword [0x20310]
fld qword [0x20270]
fmul dword [0x2031c]
fistp word [0x20048]
fsub st0, st5
fstp qword [0x20050]
fild dword [0x20340]
fdiv dword [0x20300]
fadd qword [0x20208]
fabs
fabs
fsqrt
fstp dword [0x20058]
fucom st1
fnstsw ax
and eax, 0x7d00
xor ebx, eax
fdiv qword [0x20250]
fstp qword [0x20060]
fld1
fdivr qword [0x20258]
fadd dword [0x2031c]
fld dword [0x20300]
faddp st5, st0
fsub st2, st0
fldcw [0x20380]
fstp qword [0x20068]
fstp qword [0x20070]
fstp qword [0x20078]
fstp qword [0x20080]
fstp qword [0x20088]
add eax, ebx
seto  byte [0x21fc0]
setc  byte [0x21fc1]
setz  byte [0x21fc2]
sets  byte [0x21fc3]
setp  byte [0x21fc4]
setl  byte [0x21fc5]
setle byte [0x21fc6]
setbe byte [0x21fc7]
push eax
push ecx
push esi
mov eax, 0x811c9dc5
mov esi, 0x20000
mov ecx, 64
.hloop:
xor eax, [esi]
imul eax, eax, 0x01000193
add esi, 4
dec ecx
jnz .hloop
xor eax, [0x21fc0]
imul eax, eax, 0x01000193
xor eax, [0x21fc4]
imul eax, eax, 0x01000193
xor ebx, eax
pop esi
pop ecx
pop eax
hlt