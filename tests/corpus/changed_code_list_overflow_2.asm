; corpus {"kind": "unicorn", "cat": "smc_hot", "seed": 70029, "mode": "", "guards": "more places with changing code than the list of the micro-op cache holds: the rest stayed in the cache", "fixed": "never in a bitstream (planted defect)"}
bits 32
org 0x10010
cld
mov eax, 0x00008000
mov ecx, 0x0000ffff
mov edx, 0x80000000
mov ebx, 0x00000001
mov ebp, 0xa72965fd
mov esi, 0xdc33f9dc
mov edi, 0x00000000
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x25289374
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
mov dword [0x21f20], 0x0d2d3505
mov dword [0x21f24], 0x3e66
mov eax, 0x5b01d12e
mov ebx, 0x84eae7ad
times 5 nop
mov dword [0x21f00], 40
.l0:
times 3 inc eax
times 4 inc eax
times 7 inc eax
times 7 inc eax
times 4 inc eax
times 1 inc eax
times 9 dec ebx
times 5 cwde
times (29 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_8
.g0_8:
times 6 nop
times 1 cwde
times 10 cwde
times 7 inc eax
times 6 inc eax
times 5 inc eax
times (25 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_15
.g0_15:
times 3 db 0x2e
.f0_14: db 0x66
times 2 db 0x36
db 0xC1, 0xC0, 8
times 4 nop
times 9 inc eax
times 9 cwde
times 4 dec ebx
times 10 inc eax
add [0x2000c], eax
times 6 cwde
times 7 dec ebx
times 11 inc eax
times 8 inc eax
times 2 dec ebx
times 3 inc eax
times (29 - (($ - $$ + 16) & 31)) & 31 nop
times (24 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_30
.g0_30:
times 3 db 0x2e
.f0_27: db 0x3e
times 2 db 0x36
db 0xC1, 0xC0, 10
times 1 dec ebx
times (26 - (($ - $$ + 16) & 31)) & 31 nop
times 4 db 0x3e
.f0_29: db 0x3e
times 2 db 0x36
db 0xC1, 0xC0, 7
times 3 dec ebx
times 9 nop
times (28 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_37
.g0_37:
times (25 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_38
.g0_38:
times 3 db 0x3e
.f0_32: db 0x66
times 2 db 0x36
db 0xC1, 0xC0, 14
times 3 nop
times 5 dec ebx
times 1 dec ebx
times 4 inc eax
times 3 cwde
times 3 dec ebx
times 11 inc eax
times 10 cwde
times 10 nop
times 4 cwde
add [0x2000c], eax
times 2 inc eax
times 7 cwde
times 11 dec ebx
times 4 inc eax
times 1 cwde
times 4 inc eax
times (29 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_57
.g0_57:
inc eax
times 10 dec ebx
times 2 dec ebx
times (29 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_61
.g0_61:
times 1 nop
times 7 dec ebx
times 10 dec ebx
times 5 inc eax
times 7 inc eax
times 6 dec ebx
times 1 inc eax
xor eax, [0x20010]
times 9 inc eax
times 9 cwde
inc eax
times 4 inc eax
times 4 cwde
times 9 inc eax
times 4 dec ebx
times 3 dec ebx
times 5 inc eax
times 4 dec ebx
times 8 cwde
inc eax
times (29 - (($ - $$ + 16) & 31)) & 31 nop
times 2 db 0x3e
.f0_73: db 0x3e
times 2 db 0x36
db 0xC1, 0xC0, 12
times 10 dec ebx
times 5 cwde
times 2 dec ebx
times 2 cwde
xor eax, [0x20010]
times 3 cwde
times 3 inc eax
times 2 dec ebx
times (26 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_92
.g0_92:
rol eax, 5
times 8 dec ebx
times 3 cwde
times 6 cwde
times 11 dec ebx
rol eax, 5
times 6 inc eax
times 10 nop
times 4 inc eax
times (25 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_102
.g0_102:
inc eax
times 2 cwde
xor eax, ebx
times 3 dec ebx
times 6 inc eax
times 11 dec ebx
times 1 inc eax
times 2 dec ebx
times 6 dec ebx
times 11 cwde
times 8 nop
mov edi, .f0_27
lea edi, [edi+0]
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [edi], dl
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_32], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_73], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_103], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_29], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_14], dl
times 3 inc eax
times (29 - (($ - $$ + 16) & 31)) & 31 nop
times 2 db 0x3e
.f0_103: db 0x66
times 3 db 0x36
db 0xC1, 0xC0, 12
times 2 inc eax
times 3 inc eax
times 4 nop
times 11 inc eax
times 10 inc eax
xor eax, [0x20010]
add [0x2000c], eax
times 8 cwde
times 7 dec ebx
times 10 dec ebx
times 8 cwde
times (28 - (($ - $$ + 16) & 31)) & 31 nop
times 6 nop
times 7 cwde
times 1 inc eax
bswap eax
times 11 nop
times 5 dec ebx
times 4 cwde
times 1 inc eax
times 6 inc eax
times (29 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_138
.g0_138:
times 11 nop
neg eax
times 1 inc eax
times 4 inc eax
times 4 dec ebx
times 10 cwde
times 9 inc eax
times 8 nop
times 5 cwde
times 9 inc eax
times 9 inc eax
times 3 cwde
times 8 inc eax
times 10 nop
times (27 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_153
.g0_153:
times 7 nop
times 10 cwde
xor eax, [0x20010]
times 4 cwde
times 2 dec ebx
times 5 inc eax
times 9 inc eax
times 13 nop
times 2 inc eax
times 3 inc eax
times 7 nop
times (26 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_165
.g0_165:
bswap eax
times 8 inc eax
times 5 inc eax
times 7 dec ebx
times 1 inc eax
times 1 inc eax
times 5 cwde
times 11 inc eax
times 11 inc eax
times 8 inc eax
times 4 inc eax
dec dword [0x21f00]
jnz .l0
times 5 nop
mov dword [0x21f00], 120
.l1:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [.f1_11], ebx
test eax, 512
db 0x74
.f1_0: db 0
db 0x35
dd 0x977fcc98
db 0x2d
.f1_1: dd 0x77fcc2b2
db 0x2d
.f1_2: dd 0x4be5abdc
.f1_3: db 0x05
dd 0x5512c775
times (31 - (($ - $$ + 16) & 31)) & 31 nop
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, .f1_6
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov edx, ebx
shr edx, 13
and edx, 3
mov dl, [0x21f20+edx]
mov [edi], dl
db 0x05
.f1_4: dd 0x1c49bb42
lea eax, [eax*8+eax]
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, .f1_7
mov [edi], bx
.f1_6: db 0x05
dd 0x73c8482f
db 0x66, 0x66, 0x66, 0x66, 0x66, 0x05
.f1_7: dw 54037
db 0x8D, 0x84, 0x18
.f1_8: dd 0xfd5fab17
times 8 nop
times (25 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g1_11
.g1_11:
times 2 nop
db 0x05
.f1_11: dd 0x71e55c11
times 12 nop
db 0x05
.f1_13: dd 0x397af14e
dec dword [0x21f00]
jnz .l1
mov [0x20000], eax
mov [0x20004], ebx
xor edx, edx
xor edi, edi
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
mov ecx, 8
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
