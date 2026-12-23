; corpus {"kind": "lfb", "cat": "", "seed": 32825, "mode": "", "guards": "deadlock: early read waits for a page-crossing store, which waits for a page walk, which waits for the read", "fixed": "0309bbc"}
bits 32
org 0x10010
cld
fninit
mov eax, 0x0b1e895f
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
mov ebx, 0x04e0f481
xor ebp, ebp
mov ecx, 25
mov esi, 0xe0000fcd
mov edi, 0xe0000fc3
.l0:
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000fdb], bl
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000ffc], ebx
movzx eax, byte [edi+4]
and eax, 0x3c
add ebp, [0xe0000fc0+eax]
push esi
push edi
push ecx
mov esi, 0xe0000fdc
mov edi, 0xe0003000
mov ecx, 15
rep movsd
pop ecx
pop edi
pop esi
add ebp, [0x20300]
sub ebp, [0xe0000fcc]
sub ebp, [0xe0000fe4]
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l0
mov ecx, 34
mov esi, 0xe0000ffa
mov edi, 0xe0000fc8
.l1:
push ecx
mov edx, 0xe0000fc5
mov ecx, 5
.x1: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 2
dec ecx
jnz .x1
pop ecx
add ebx, 12345
mov [edi+31], bl
mov edx, 0xa0fd0
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe0000fd0]
add ebx, 12345
mov [0x20210], ebx
mov [0x20214], ebp
fild qword [0x20210]
fistp qword [0xe0000ffe]
add dword [esi+19], ebx
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l1
mov ecx, 7
mov esi, 0xe0000fe3
mov edi, 0xe0000ffb
.l2:
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000fea], bx
add ebx, 12345
mov [0xe0000fce], bx
mov edx, 0xa0fdc
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe0000fdc]
mov edx, 0xe1008200
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe0000040]
movzx eax, word [0xe0000ffe]
xor ebp, eax
movzx eax, byte [edi+3]
add ebp, eax
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l2
mov edx, 0x302
.x2: in eax, dx
test eax, eax
jnz .x2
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
