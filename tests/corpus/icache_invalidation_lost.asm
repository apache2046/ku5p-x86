; corpus {"kind": "unicorn", "cat": "uc_smc", "seed": 37037, "mode": "sys", "guards": "L1I: an invalidation compared its tags in the clock in which another line was refilled, and was lost", "fixed": "fde90d4"}
bits 32
org 0x10010
cld
mov eax, 0xffffffff
mov ecx, 0x00000001
mov edx, 0x00000000
mov ebx, 0x80000000
mov ebp, 0x80000000
mov esi, 0x5140618b
mov edi, 0x00008000
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x4f5e8643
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
mov ecx, 24
mov eax, 0
mov ebx, 0x12345678
.hot1:
add eax, 34
xor ebx, eax
rol ebx, 3
dec ecx
jnz .hot1
mov ecx, 16
mov edi, .smc_imm
.smc_loop:
.smc_site:
db 0x83, 0xC0
.smc_imm:
db 34
xor edx, eax
dec ecx
jnz .smc_loop
mov byte [edi], 45
mov ecx, 16
.smc_loop2:
call .smc_sub
dec ecx
jnz .smc_loop2
jmp .smc_done
.smc_sub:
db 0x83, 0xC3
.smc_imm2:
db 34
ret
.smc_done:
mov byte [.smc_imm2], 15
mov ecx, 10
.smc_loop3:
call .smc_sub
dec ecx
jnz .smc_loop3
mov dword [0x18000], 0xc329c083
mov edx, 0x18000
call edx
mov byte [0x18002], 48
call edx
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
mov ecx, 16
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
