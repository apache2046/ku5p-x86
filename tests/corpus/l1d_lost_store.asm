; corpus {"kind": "unicorn", "cat": "mem_conflict", "seed": 1011, "mode": "", "guards": "v6.4: a store that hit the victim line in the clock in which the line was read for its write-back was lost", "fixed": "5fd713f"}
bits 32
org 0x10010
cld
mov eax, 0x0000ffff
mov ecx, 0x0000ffff
mov edx, 0xaeb3b1f3
mov ebx, 0x420cf8f6
mov ebp, 0x0000ffff
mov esi, 0x00000001
mov edi, 0x0000ffff
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0xd2822135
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
mov eax, 0x413fd279
xor esi, esi
.fill:
mov [esi+0x100000], eax
add eax, 0x9e3779b9
mov [esi+0x108000], eax
add eax, 0x9e3779b9
mov [esi+0x110000], eax
add eax, 0x9e3779b9
mov [esi+0x118000], eax
add eax, 0x9e3779b9
mov [esi+0x120000], eax
add eax, 0x9e3779b9
mov [esi+0x128000], eax
add eax, 0x9e3779b9
mov [esi+0x130020], eax
add eax, 0x9e3779b9
mov [esi+0x138000], eax
add eax, 0x9e3779b9
rol eax, 7
add esi, 4
cmp esi, 336
jb .fill
xor esi, esi
mov edi, 60
.loop:
movzx edx, byte [esi+0x110010]
mov [esi+0x138008], ecx
add eax, [esi+0x110008]
xor eax, [esi+0x120010]
add ecx, [esi+0x108010]
mov [esi+0x120008], edx
sub eax, eax
mov byte [esi+0x110028], bh
sub edx, [esi+0x118014]
mov word [esi+0x11001c], ax
mov [esi+0x128018], ecx
mov [esi+0x138004], ebp
xor dword [esi+0x138004], ecx
sub eax, [esi+0x138028]
movzx ebp, byte [esi+0x10002d]
mov [esi+0x138028], edx
mov ebx, [esi+0x118028]
movzx ebx, byte [esi+0x10800c]
fild qword [esi+0x138010]
fistp qword [esi+0x128010]
add esi, 4
dec edi
jnz .loop
add ebx, ecx
xor ebx, edx
add ebx, ebp
xor esi, esi
.sum:
xor ebx, [esi+0x100000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x108000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x110000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x118000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x120000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x128000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x130020]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x138000]
imul ebx, ebx, 0x01000193
add esi, 4
cmp esi, 336
jb .sum
mov [0x20000], ebx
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
