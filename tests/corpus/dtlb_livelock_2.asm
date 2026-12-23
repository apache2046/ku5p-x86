; corpus {"kind": "unicorn", "cat": "tlb_ways", "seed": 1027, "mode": "sys", "guards": "the same", "fixed": "6520c06"}
bits 32
org 0x10010
cld
mov eax, 0x00000001
mov ecx, 0x8a7a49fe
mov edx, 0xe67196ca
mov ebx, 0xb2fcbd33
mov ebp, 0x09e336e6
mov esi, 0x91c5dbdd
mov edi, 0x80000000
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x5cf2a149
.init_s:
mov [edi], eax
add eax, 0x9e3779b9
xor eax, 0x5a5a3c3c
add edi, 4
dec ecx
jnz .init_s
pop ecx
pop edi
pop eax
mov eax, 0xafc9f9d2
mov edi, 0x13d000
mov ecx, 32
.f13d000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f13d000
mov dword [0x13dffc], eax
mov dword [0x13e000], ecx
mov edi, 0x17d000
mov ecx, 32
.f17d000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f17d000
mov dword [0x17dffc], eax
mov dword [0x17e000], ecx
mov edi, 0x1bd000
mov ecx, 32
.f1bd000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f1bd000
mov dword [0x1bdffc], eax
mov dword [0x1be000], ecx
mov edi, 0x1fd000
mov ecx, 32
.f1fd000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f1fd000
mov dword [0x1fdffc], eax
mov dword [0x1fe000], ecx
fninit
mov ebx, 0x0f599c2b
xor ebp, ebp
mov dword [0x21f00], 13
mov esi, 0x13d000
mov edi, 0x13d000
.l0:
add ebp, [esi+0x70]
xor ebp, [0x17d000+0x8]
sub ebp, [esi+0x48]
imul ebp, ebp, 0x01000193
imul ebp, ebp, 0x01000193
imul ebp, ebp, 0x01000193
mov [0x1fd000+0x50], ebp
fild dword [esi+0x28]
fild dword [0x17d000+0xc]
faddp st1
fistp qword [0x13d000+0x78]
fild dword [0x1bd000+0x16]
fild dword [edi+0x24]
fmulp st1
fistp qword [0x13d000+0x0]
push esi
push edi
add esi, 8
add edi, 8
movsd
pop edi
pop esi
fild dword [0x17d000+0x6b]
fild dword [edi+0x34]
fsubp st1
fistp qword [0x1fd000+0x60]
dec dword [0x21f00]
jnz .l0
mov dword [0x21f00], 22
mov esi, 0x1fd000
mov edi, 0x1bd000
.l1:
fild dword [0x1fd000+0x4]
fild dword [0x1fd000+0x8]
fmulp st1
fistp qword [0x17d000+0x23]
fild dword [esi+0x7c]
fabs
fsqrt
fild dword [0x1bd000+0x14]
fld1
faddp st1
fdivp st1
fstp qword [0x1bd000+0x30]
imul eax, [0x17d000+0xffe], 77
add ebp, eax
mov [0x17d000+0x2c], ebp
fild dword [0x13d000+0xa]
fabs
fsqrt
fild dword [0x1bd000+0x4c]
fld1
faddp st1
fdivp st1
fstp qword [edi+0x78]
add ebp, [0x13d000+0x64]
dec dword [0x21f00]
jnz .l1
mov dword [0x21f00], 47
mov esi, 0x1fd000
mov edi, 0x13d000
.l2:
sub ebp, [edi+0x8]
xor ebp, [0x13d000+0x1c]
fild dword [0x1bd000+0x0]
fabs
fsqrt
fild dword [0x17d000+0x20]
fld1
faddp st1
fdivp st1
fstp dword [esi+0x28]
fild dword [0x1fd000+0xc]
fabs
fsqrt
fild dword [esi+0x19]
fld1
faddp st1
fdivp st1
fstp dword [0x17d000+0x54]
dec dword [0x21f00]
jnz .l2
mov dword [0x21f00], 10
mov esi, 0x13d000
mov edi, 0x1bd000
.l3:
fild dword [esi+0x68]
fild dword [0x13d000+0x20]
faddp st1
fistp qword [0x1bd000+0x5a]
push esi
push edi
add esi, 8
add edi, 16
movsd
pop edi
pop esi
fild dword [edi+0x68]
fabs
fsqrt
fild dword [0x17d000+0x70]
fld1
faddp st1
fdivp st1
fstp dword [0x17d000+0x34]
add ebp, [0x1bd000+0xffe]
xor ebp, [edi+0x18]
xor ebp, [edi+0x58]
fild dword [0x1fd000+0x6c]
fabs
fsqrt
fild dword [esi+0x4c]
fld1
faddp st1
fdivp st1
fstp qword [0x1fd000+0x20]
sub ebp, [esi+0x74]
xor ebp, [edi+0xc]
add ebp, [0x1bd000+0x28]
dec dword [0x21f00]
jnz .l3
mov dword [0x21f00], 33
mov esi, 0x17d000
mov edi, 0x17d000
.l4:
add dword [edi+0x1c], ebp
add dword [esi+0x74], ebp
fild dword [0x1bd000+0x40]
fild dword [edi+0x7d]
faddp st1
fistp qword [0x1bd000+0x60]
push esi
push edi
add esi, 24
add edi, 8
movsd
pop edi
pop esi
fild dword [0x13d000+0x36]
fild dword [0x17d000+0x0]
fmulp st1
fistp qword [0x1fd000+0x58]
fild dword [0x17d000+0x10]
fild dword [edi+0x28]
faddp st1
fistp qword [edi+0x58]
test ebp, 1
jz .s4
mov esi, 0x17d000
xor ebp, [esi+0x48]
.s4:
dec dword [0x21f00]
jnz .l4
mov dword [0x21f00], 44
mov esi, 0x1bd000
mov edi, 0x1fd000
.l5:
sub ebp, [0x17d000+0x4]
mov eax, ebp
xchg eax, [0x17d000+0x24]
add ebp, eax
fild dword [edi+0x0]
fild dword [0x1bd000+0x3c]
faddp st1
fistp qword [0x17d000+0x28]
push dword [esi+0x28]
pop dword [edi+0x2c]
sub ebp, [0x13d000+0x7c]
xor ebp, [0x1fd000+0x48]
add ebp, [0x13d000+0xc]
push esi
push edi
add esi, 0
add edi, 24
movsd
pop edi
pop esi
fild dword [0x1fd000+0xc]
fild dword [0x13d000+0xffe]
fsubp st1
fistp qword [edi+0x40]
dec dword [0x21f00]
jnz .l5
mov esi, 0x13d000
mov ecx, 34
.h13d000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h13d000
add ebp, [0x13dffc]
xor ebp, [0x13e000]
mov esi, 0x17d000
mov ecx, 34
.h17d000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h17d000
add ebp, [0x17dffc]
xor ebp, [0x17e000]
mov esi, 0x1bd000
mov ecx, 34
.h1bd000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h1bd000
add ebp, [0x1bdffc]
xor ebp, [0x1be000]
mov esi, 0x1fd000
mov ecx, 34
.h1fd000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h1fd000
add ebp, [0x1fdffc]
xor ebp, [0x1fe000]
mov [0x20000], ebp
xor eax, eax
mov edx, 0x123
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
mov ecx, 4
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
