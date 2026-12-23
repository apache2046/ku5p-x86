; corpus {"kind": "lfb", "cat": "", "seed": 32660, "mode": "", "guards": "the same", "fixed": "0309bbc"}
bits 32
org 0x10010
cld
fninit
mov eax, 0x9161a70c
mov edi, 0xe0000000
mov ecx, 1024
.i: mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .i
mov edi, 0x20000
mov ecx, 256
.j: mov [edi], eax
lea eax, [eax*4+eax+0x3039]
add edi, 4
dec ecx
jnz .j
mov ebx, 0xefbbc237
xor ebp, ebp
mov ecx, 28
mov esi, 0xe0000133
mov edi, 0xe0000135
.l0:
mov edx, 0xe1008200
mov [edx], ebx
add ebp, [0xe0000040]
fild qword [0xe0000136]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
add ebx, 12345
mov [esi+13], bl
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe000012f], bx
mov eax, 0x5000023
mov [0xe1008118], eax
mov edx, 0x302
.x1: in eax, dx
test eax, eax
jnz .x1
add ebp, [0xe0000118]
add ebp, [0xe0000118]
add ebp, [0xe0000118]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe000013c], ebp
mov [0xa0114], ebx
push ecx
mov edx, 0xe000012f
mov ecx, 6
.x2: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 1
dec ecx
jnz .x2
pop ecx
add ebp, [0x20194]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe000011c], ebx
dec ecx
jnz .l0
mov ecx, 7
mov esi, 0xe0000111
mov edi, 0xe0000106
.l1:
push ecx
mov edx, 0xe000013d
mov ecx, 10
.x3: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 1
dec ecx
jnz .x3
pop ecx
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe000013f], bl
movzx eax, byte [0xe0000120]
and eax, 0x3c
add ebp, [0xe0000100+eax]
push ecx
mov edx, 0xe0000139
mov ecx, 14
.x4: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 1
dec ecx
jnz .x4
pop ecx
movzx eax, byte [edi+27]
add ebp, eax
mov edx, 0xe1008200
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe0000040]
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0x20210], ebx
mov [0x20214], ebp
fild qword [0x20210]
fistp qword [0xe0000108]
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l1
mov ecx, 20
mov esi, 0xe000013a
mov edi, 0xe0000116
.l2:
add ebp, [0x20164]
movq mm0, [esi+4]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
mov edx, 0xe000013c
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edx], ebx
movq mm0, [0xe000013c]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
add ebx, 12345
mov [esi+4], bx
movq mm0, [0xe0000128]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
mov edx, 0xe000010c
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edx], ebx
movq mm0, [0xe0000108]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
add ebx, 12345
mov [0xe000012d], bl
movzx eax, byte [0xe0000136]
and eax, 0x3c
add ebp, [0xe0000100+eax]
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l2
mov ecx, 35
mov esi, 0xe0000118
mov edi, 0xe0000128
.l3:
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edi+25], bl
mov eax, 0x1d020024
mov [0xe1008118], eax
add ebp, [0xe0002000]
mov edx, 0x302
.x5: in eax, dx
test eax, eax
jnz .x5
add ebp, [0xe0000128]
add ebp, [0xe0000128]
fild qword [0xe0000115]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
add ebx, 12345
mov [0xe0000138], ebp
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l3
mov ecx, 25
mov esi, 0xe0000100
mov edi, 0xe0000108
.l4:
xor byte [0xe000013c], bl
movzx eax, byte [0xe0000135]
add ebp, eax
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0x20210], ebx
mov [0x20214], ebp
fild qword [0x20210]
fistp qword [edi+23]
movzx eax, byte [0xe000010a]
add ebp, eax
push esi
push edi
push ecx
mov esi, 0x200d4
mov edi, 0xe000010c
mov ecx, 11
rep movsd
pop ecx
pop edi
pop esi
add ebp, [0x20300]
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l4
mov ecx, 8
mov esi, 0xe000013b
mov edi, 0xe0000107
.l5:
add ebp, [esi+2]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0x20210], ebx
mov [0x20214], ebp
fild qword [0x20210]
fistp qword [esi+23]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe000011c], bl
add ebx, 12345
movd mm1, ebx
punpckldq mm1, mm1
movq [0xe0000130], mm1
emms
add ebx, 12345
mov [0xe0000110], bl
mov edx, 0xe0000118
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe000011c]
movq mm0, [0xe000012e]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
mov edx, 0xe0000112
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bx
add ebp, [0xe0000114]
fild qword [esi+3]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000126], bl
push esi
push edi
push ecx
mov esi, 0xe0000124
mov edi, 0x20300
mov ecx, 17
rep movsd
pop ecx
pop edi
pop esi
add ebp, [0x20300]
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l5
mov edx, 0x302
.x6: in eax, dx
test eax, eax
jnz .x6
mov esi, 0xe0000000
mov ecx, 1200
.h: xor ebp, [esi]
imul ebp, ebp, 0x01000193
add esi, 4
dec ecx
jnz .h
xor eax, eax
xor edx, edx
emms
cli
out 0xF4, al
hlt
