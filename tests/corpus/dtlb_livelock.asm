; corpus {"kind": "unicorn", "cat": "tlb_ways", "seed": 1017, "mode": "sys", "guards": "livelock: pages of one D-TLB set pushed each other out between a page walk and its retry; no instruction retired", "fixed": "6520c06"}
bits 32
org 0x10010
cld
mov eax, 0x0000ffff
mov ecx, 0x00008000
mov edx, 0x80000000
mov ebx, 0x00000000
mov ebp, 0xaa1eef39
mov esi, 0x0000ffff
mov edi, 0x00008000
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x42e7cd1d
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
mov eax, 0x7cef6cc4
mov edi, 0x109000
mov ecx, 32
.f109000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f109000
mov dword [0x109ffc], eax
mov dword [0x10a000], ecx
mov edi, 0x149000
mov ecx, 32
.f149000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f149000
mov dword [0x149ffc], eax
mov dword [0x14a000], ecx
mov edi, 0x189000
mov ecx, 32
.f189000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f189000
mov dword [0x189ffc], eax
mov dword [0x18a000], ecx
mov edi, 0x1c9000
mov ecx, 32
.f1c9000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f1c9000
mov dword [0x1c9ffc], eax
mov dword [0x1ca000], ecx
mov edi, 0x209000
mov ecx, 32
.f209000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f209000
mov dword [0x209ffc], eax
mov dword [0x20a000], ecx
mov edi, 0x249000
mov ecx, 32
.f249000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f249000
mov dword [0x249ffc], eax
mov dword [0x24a000], ecx
mov edi, 0x289000
mov ecx, 32
.f289000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f289000
mov dword [0x289ffc], eax
mov dword [0x28a000], ecx
mov edi, 0x2c9000
mov ecx, 32
.f2c9000:
mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .f2c9000
mov dword [0x2c9ffc], eax
mov dword [0x2ca000], ecx
fninit
mov ebx, 0xfbd0b169
xor ebp, ebp
mov dword [0x21f00], 48
mov esi, 0x2c9000
mov edi, 0x209000
.l0:
fild dword [edi+0x1c]
fild dword [0x209000+0x24]
faddp st1
fistp qword [edi+0xffc]
fild dword [esi+0x1c]
fabs
fsqrt
fild dword [edi+0xc]
fld1
faddp st1
fdivp st1
fstp qword [0x109000+0x78]
push esi
push edi
add esi, 20
add edi, 0
movsd
pop edi
pop esi
xor ebp, [esi+0x1c]
add ebp, [0x249000+0x6c]
sub ebp, [esi+0x5c]
imul eax, [0x109000+0x34], 77
add ebp, eax
dec dword [0x21f00]
jnz .l0
mov dword [0x21f00], 11
mov esi, 0x149000
mov edi, 0x289000
.l1:
fild dword [esi+0x40]
fild dword [0x1c9000+0x18]
fsubp st1
fistp qword [0x189000+0x38]
imul eax, [esi+0x5e], 77
add ebp, eax
fild dword [edi+0x1e]
fild dword [edi+0x34]
fsubp st1
fistp qword [0x2c9000+0x60]
push esi
push edi
add esi, 28
add edi, 4
movsd
pop edi
pop esi
fild dword [esi+0x64]
fabs
fsqrt
fild dword [0x149000+0x1c]
fld1
faddp st1
fdivp st1
fstp qword [0x249000+0x48]
imul ebp, ebp, 0x01000193
imul ebp, ebp, 0x01000193
mov [esi+0x54], ebp
fild dword [0x149000+0x7c]
fild dword [edi+0x48]
faddp st1
fistp qword [0x109000+0x0]
dec dword [0x21f00]
jnz .l1
mov dword [0x21f00], 43
mov esi, 0x249000
mov edi, 0x149000
.l2:
push esi
push edi
add esi, 8
add edi, 0
movsd
pop edi
pop esi
push dword [edi+0x20]
pop dword [edi+0x24]
xor ebp, [0x2c9000+0x68]
fild dword [esi+0x20]
fabs
fsqrt
fild dword [0x209000+0x27]
fld1
faddp st1
fdivp st1
fstp qword [0x109000+0x0]
dec dword [0x21f00]
jnz .l2
mov esi, 0x109000
mov ecx, 34
.h109000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h109000
add ebp, [0x109ffc]
xor ebp, [0x10a000]
mov esi, 0x149000
mov ecx, 34
.h149000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h149000
add ebp, [0x149ffc]
xor ebp, [0x14a000]
mov esi, 0x189000
mov ecx, 34
.h189000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h189000
add ebp, [0x189ffc]
xor ebp, [0x18a000]
mov esi, 0x1c9000
mov ecx, 34
.h1c9000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h1c9000
add ebp, [0x1c9ffc]
xor ebp, [0x1ca000]
mov esi, 0x209000
mov ecx, 34
.h209000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h209000
add ebp, [0x209ffc]
xor ebp, [0x20a000]
mov esi, 0x249000
mov ecx, 34
.h249000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h249000
add ebp, [0x249ffc]
xor ebp, [0x24a000]
mov esi, 0x289000
mov ecx, 34
.h289000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h289000
add ebp, [0x289ffc]
xor ebp, [0x28a000]
mov esi, 0x2c9000
mov ecx, 34
.h2c9000:
xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h2c9000
add ebp, [0x2c9ffc]
xor ebp, [0x2ca000]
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
