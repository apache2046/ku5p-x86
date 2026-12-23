; corpus {"kind": "lfb", "cat": "", "seed": 5111, "mode": "", "guards": "frame buffer read of 8 bytes across two lines: the second half waited for its line and an older store that became known in between was not seen", "fixed": "2e821ed"}
bits 32
org 0x10010
cld
fninit
mov eax, 0x248f76db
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
mov ebx, 0x05edf12d
xor ebp, ebp
mov ecx, 38
mov esi, 0xe000013f
mov edi, 0xe000011b
.l0:
movq mm0, [0xe0000130]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
mov edx, 0xa0108
mov [edx], ebx
add ebp, [0xe0000108]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000110], bl
test byte [0xe0000139], 16
jz .x1
movzx eax, byte [edi+29]
add ebp, eax
.x1:
mov edx, 0xa010c
mov [edx], ebx
add ebp, [0xe000010c]
add ebp, [0x200c0]
movzx eax, byte [0xe0000131]
add ebp, eax
sub ebp, [0xe0000110]
mov edx, 0xe0000110
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bx
add ebp, [0xe0000110]
movzx eax, byte [0xe000011b]
add ebp, eax
add esi, 1
and esi, 0xE0000FFF
and edi, 0xE0000FFF
dec ecx
jnz .l0
mov ecx, 30
mov esi, 0xe000013b
mov edi, 0xe0000132
.l1:
add ebp, [0x200e4]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0x20210], ebx
mov [0x20214], ebp
fild qword [0x20210]
fistp qword [edi+19]
mov edx, 0xe0000140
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
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edx], ebx
fild qword [0xe000013c]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
mov edx, 0xa013b
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
lea edx, [edx+4]
lea edx, [edx-4]
mov [edx], bl
add ebp, [0xe0000138]
dec ecx
jnz .l1
mov ecx, 8
mov esi, 0xe000010d
mov edi, 0xe0000113
.l2:
mov edx, 0xe000013c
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
add ebp, [0xe000013c]
fild qword [0xe0000120]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
mov [0x20150], ebp
movq mm0, [0xe0000120]
movd eax, mm0
add ebp, eax
psrlq mm0, 32
movd eax, mm0
xor ebp, eax
emms
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [edi+22], bl
dec ecx
jnz .l2
mov ecx, 17
mov esi, 0xe000013e
mov edi, 0xe0000135
.l3:
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [esi+26], ebp
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [esi+17], bx
imul ebx, ebx, 0x01000193
imul ebx, ebx, 0x01000193
add ebx, 12345
mov [0xe0000120], bx
mov edx, 0xe0000104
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
mov [edx], bl
fild qword [0xe0000104]
fistp qword [0x20200]
add ebp, [0x20200]
xor ebp, [0x20204]
dec ecx
jnz .l3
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
