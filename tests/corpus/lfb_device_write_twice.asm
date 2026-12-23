; corpus {"kind": "lfb", "cat": "", "seed": 32508, "mode": "", "guards": "an early frame buffer read took the bus between request and answer of a device write: the device saw the write twice", "fixed": "0309bbc"}
bits 32
org 0x10010
cld
fninit
mov eax, 0x581b2011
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
mov ebx, 0xdc468589
xor ebp, ebp
mov ecx, 38
mov esi, 0xe0000108
mov edi, 0xe000011c
.l0:
mov edx, 0xe1008200
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe0000040]
fild qword [edi+19]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
push edx
mov edx, 0x304
mov eax, ebx
out dx, eax
add ebp, eax
xor ebp, [0xe0000048]
pop edx
movzx eax, word [0xe0000116]
xor ebp, eax
push ecx
mov edx, 0xe000011c
mov ecx, 13
.x1: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 1
dec ecx
jnz .x1
pop ecx
add ebx, 12345
mov [0xe000011a], bx
mov eax, 0xcb030023
mov [0xe1008118], eax
mov edx, 0x302
.x2: in eax, dx
test eax, eax
jnz .x2
add ebp, [0xe0000120]
add ebp, [0xe0000120]
add ebx, 12345
mov [esi+24], bl
sub ebp, [esi+7]
add ebp, [0x20114]
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l0
mov ecx, 29
mov esi, 0xe0000109
mov edi, 0xe0000103
.l1:
mov [0xa010c], ebx
movzx eax, word [esi+12]
xor ebp, eax
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l1
mov ecx, 11
mov esi, 0xe000010f
mov edi, 0xe0000111
.l2:
push ecx
mov edx, 0xe0000105
mov ecx, 2
.x3: movzx eax, byte [edx]
mov al, [0x20000+eax]
mov [edx], al
add edx, 2
dec ecx
jnz .x3
pop ecx
add ebx, 12345
mov [0xe0000114], ebp
add ebx, 12345
mov [esi+2], ebx
add ebp, [0xa010d]
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [esi+6], ebx
mov [0x20150], ebp
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0x20210], ebx
mov [0x20214], ebp
fild qword [0x20210]
fistp qword [edi+25]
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
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l2
mov ecx, 16
mov esi, 0xe000010b
mov edi, 0xe0000105
.l3:
mov edx, 0xa0111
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
add ebp, [0xe0000110]
movzx eax, byte [0xe0000119]
add ebp, eax
mov edx, 0xa0102
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bl
add ebp, [0xe0000100]
movzx eax, byte [0xe000011b]
and eax, 0x1c
add ebp, [0xe0000100+eax]
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l3
mov ecx, 21
mov esi, 0xe0000112
mov edi, 0xe000010f
.l4:
mov edx, 0xa0100
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], ebx
add ebp, [0xe0000100]
movq mm0, [edi+11]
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
mov [edx], bx
add ebp, [0xe000010c]
movzx eax, byte [0xe0000109]
add ebp, eax
add edi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l4
mov edx, 0x302
.x4: in eax, dx
test eax, eax
jnz .x4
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
