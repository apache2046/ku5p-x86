; corpus {"kind": "unicorn", "cat": "smc_hot", "seed": 70014, "mode": "", "guards": "more places with changing code than the list of the micro-op cache holds: the rest stayed in the cache", "fixed": "never in a bitstream (planted defect)"}
bits 32
org 0x10010
cld
mov eax, 0x80000000
mov ecx, 0x0000ffff
mov edx, 0x0000ffff
mov ebx, 0x0000ffff
mov ebp, 0xe1842b4d
mov esi, 0x7fffffff
mov edi, 0x78c72e37
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x55b9799d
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
mov eax, 0x60ec6448
mov ebx, 0x2c0bf8eb
times 16 nop
mov dword [0x21f00], 40
.l0:
times 9 inc eax
times 11 inc eax
times 8 dec ebx
times 10 inc eax
times 7 nop
times 6 inc eax
times 8 inc eax
times 5 cwde
times 11 inc eax
times 2 inc eax
times (28 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_10
.g0_10:
inc eax
times 6 inc eax
neg eax
times 3 cwde
times 8 inc eax
xor eax, [0x20010]
add [0x2000c], eax
times 8 inc eax
times 11 inc eax
times 1 dec ebx
times 1 cwde
times 3 cwde
times 3 cwde
times 11 dec ebx
times (29 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_25
.g0_25:
times (27 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_26
.g0_26:
times 2 db 0x2e
.f0_24: db 0x66
times 2 db 0x36
db 0xC1, 0xC0, 6
times 10 dec ebx
times 10 cwde
times 10 inc eax
times 5 inc eax
times 5 dec ebx
times 7 cwde
times 3 db 0x2e
.f0_31: db 0x66
times 1 db 0x36
db 0xC1, 0xC0, 8
times 10 inc eax
times 8 inc eax
add [0x2000c], eax
times 1 cwde
times 2 cwde
times 3 inc eax
times 1 inc eax
times (26 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_42
.g0_42:
times 3 db 0x2e
.f0_39: db 0x66
times 2 db 0x36
db 0xC1, 0xC0, 7
times 11 nop
times 7 inc eax
times 10 cwde
times 2 inc eax
times 9 cwde
times 5 inc eax
times 4 cwde
times (27 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_51
.g0_51:
xor eax, [0x20010]
times 2 inc eax
times 6 inc eax
times 4 inc eax
times 7 cwde
times 5 inc eax
times 4 cwde
times 7 inc eax
times 2 inc eax
times (27 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_61
.g0_61:
times 12 nop
lea eax, [eax*8+eax]
times (25 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_64
.g0_64:
times 9 nop
times 4 cwde
times 4 nop
times 8 dec ebx
times 7 inc eax
times 7 inc eax
mov edi, .f0_100
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [edi], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_24], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_80], dl
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, .f0_39
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [edi], dl
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [.f0_31], dl
mov edi, .f0_101
mov edx, ebx
shr edx, 11
and edx, 1
mov dl, [0x21f24+edx]
mov [edi], dl
times 7 cwde
times 7 nop
times 1 cwde
times (28 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_74
.g0_74:
xor eax, ebx
times 7 cwde
times 7 inc eax
times 8 inc eax
times 9 cwde
times 1 inc eax
times 8 dec ebx
times 4 cwde
times 1 inc eax
times 1 dec ebx
times 3 dec ebx
times 4 cwde
times 10 inc eax
times (27 - (($ - $$ + 16) & 31)) & 31 nop
times 3 db 0x2e
.f0_80: db 0x66
times 2 db 0x36
db 0xC1, 0xC0, 2
add [0x2000c], eax
times 11 cwde
times (27 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_92
.g0_92:
times 11 nop
times 1 dec ebx
times 1 inc eax
times 10 dec ebx
times 4 inc eax
times 5 dec ebx
times 9 cwde
times 7 dec ebx
times 4 dec ebx
times 7 cwde
bswap eax
times 4 dec ebx
times 9 inc eax
times 3 cwde
times 5 inc eax
times 11 inc eax
times 5 cwde
times (29 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_110
.g0_110:
times (27 - (($ - $$ + 16) & 31)) & 31 nop
times 4 db 0x2e
.f0_100: db 0x66
times 1 db 0x36
db 0xC1, 0xC0, 4
times (26 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_113
.g0_113:
times 3 db 0x3e
.f0_101: db 0x66
times 1 db 0x36
db 0xC1, 0xC0, 12
times 8 inc eax
times 8 inc eax
times 1 inc eax
times 3 inc eax
times 10 inc eax
bswap eax
times 7 inc eax
times 1 inc eax
times 11 nop
xor eax, ebx
times 3 dec ebx
times 11 cwde
times 10 inc eax
times 9 inc eax
times 2 dec ebx
times 5 inc eax
times 3 inc eax
times 1 inc eax
times (28 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_133
.g0_133:
times 12 nop
times 4 cwde
times 11 dec ebx
times 11 inc eax
times 8 nop
times 8 cwde
times 11 nop
times 3 cwde
add [0x2000c], eax
times 13 nop
times 8 cwde
times 9 inc eax
times 9 dec ebx
times 4 nop
times 9 inc eax
times 7 inc eax
times 5 cwde
times 4 inc eax
times 7 inc eax
times 5 inc eax
rol eax, 5
times 7 inc eax
times 11 cwde
times 10 inc eax
times 2 cwde
times 2 inc eax
times 5 inc eax
times 11 inc eax
times 11 dec ebx
times 5 inc eax
times 7 dec ebx
times 9 nop
neg eax
times 9 inc eax
times 6 nop
times 2 dec ebx
times 1 nop
times 9 inc eax
times (25 - (($ - $$ + 16) & 31)) & 31 nop
jmp short .g0_172
.g0_172:
times 4 nop
times 10 cwde
dec dword [0x21f00]
jnz .l0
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
