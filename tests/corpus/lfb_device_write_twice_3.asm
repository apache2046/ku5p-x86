; corpus {"kind": "lfb", "cat": "", "seed": 32828, "mode": "", "guards": "the same", "fixed": "0309bbc"}
bits 32
org 0x10010
cld
fninit
mov eax, 0x6a9e8062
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
mov ebx, 0x72904431
xor ebp, ebp
mov ecx, 30
mov esi, 0xe0000fee
mov edi, 0xe0000fe7
.l0:
mov edx, 0xe1008200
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
add ebp, [0xe0000040]
test byte [0xe0000fd8], 4
jz .x1
movq mm0, [edi+30]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
.x1:
mov edx, 0xe0000fc8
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
add ebp, [0xe0000fcc]
movq mm0, [esi+21]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
push esi
push edi
push ecx
mov esi, 0xe0000fc8
mov edi, 0xe0003000
mov ecx, 7
rep movsd
pop ecx
pop edi
pop esi
add ebp, [0x20300]
movzx eax, byte [0xe0000fed]
add ebp, eax
dec ecx
jnz .l0
mov ecx, 19
mov esi, 0xe0000fe2
mov edi, 0xe0000fe6
.l1:
mov edx, 0xe0000ff4
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bx
add ebp, [0xe0000ff4]
add ebp, [esi+1]
movzx eax, byte [edi+10]
add ebp, eax
xor ebp, [edi+5]
dec ecx
jnz .l1
mov ecx, 29
mov esi, 0xe0000fec
mov edi, 0xe0000ffb
.l2:
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000fe8], bl
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000fe0], bx
add ebx, 12345
mov [0xe0000fe0], ebp
mov eax, 0xa00201fe
mov [0xe1008118], eax
.x2: mov eax, [0xe1009ae8]
test eax, eax
jnz .x2
add ebp, [0xe0000ff4]
add ebp, [0xe0000ff4]
fild qword [0xe0000fe8]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
mov edx, 0xe0000fdc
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
movq mm0, [0xe0000fdc]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000feb], bl
push ecx
mov edx, 0xe0000fcc
mov ecx, 9
.x3: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 1
dec ecx
jnz .x3
pop ecx
xor ebp, [esi+5]
dec ecx
jnz .l2
mov ecx, 11
mov esi, 0xe0000fcd
mov edi, 0xe0000fc8
.l3:
mov edx, 0xe0000fe0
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
movq mm0, [0xe0000fdc]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
add ebx, 12345
mov [edi+18], bl
mov edx, 0xe0000ff8
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bl
add ebp, [0xe0000ff8]
movzx eax, byte [esi+5]
add ebp, eax
test byte [edi+21], 8
jz .x4
sub ebp, [esi+18]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edi+15], bx
.x4:
mov edx, 0xe1008200
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
add ebp, [edx]
add ebp, [0xe0000040]
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l3
mov ecx, 29
mov esi, 0xe0000ff8
mov edi, 0xe0000fde
.l4:
test byte [edi+16], 32
jz .x5
xor ebp, [0xe0000fe0]
.x5:
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edi+20], bl
push ecx
mov edx, 0xe0000fd6
mov ecx, 7
.x6: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 1
dec ecx
jnz .x6
pop ecx
movzx eax, byte [edi+8]
add ebp, eax
dec ecx
jnz .l4
mov ecx, 39
mov esi, 0xe0000fdc
mov edi, 0xe0000fdd
.l5:
mov edx, 0xe1008200
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
add ebp, [edx]
add ebp, [0xe0000040]
push edx
mov edx, 0x304
in eax, dx
add ebp, eax
xor ebp, [0xe0000048]
pop edx
add byte [esi+18], bl
push edx
mov edx, 0x304
in eax, dx
add ebp, eax
xor ebp, [0xe0000048]
pop edx
mov edx, 0xa0fd0
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bl
add ebp, [0xe0000fd0]
movzx eax, byte [esi+29]
add ebp, eax
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000ffe], bl
add byte [esi+5], bl
test byte [edi+14], 2
jz .x7
movzx eax, byte [0xe0000fde]
add ebp, eax
add ebx, 12345
mov [0xe0000fe0], ebp
.x7:
dec ecx
jnz .l5
mov edx, 0x302
.x8: in eax, dx
test eax, eax
jnz .x8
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
