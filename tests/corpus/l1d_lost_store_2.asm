; corpus {"kind": "unicorn", "cat": "mem_conflict", "seed": 1028, "mode": "", "guards": "the same", "fixed": "5fd713f"}
bits 32
org 0x10010
cld
mov eax, 0x80000000
mov ecx, 0xc699203f
mov edx, 0x7fffffff
mov ebx, 0x00000001
mov ebp, 0x7fffffff
mov esi, 0x00000001
mov edi, 0x00000000
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0xc14d54cc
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
mov eax, 0xd02498c6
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
mov [esi+0x120020], eax
add eax, 0x9e3779b9
mov [esi+0x128000], eax
add eax, 0x9e3779b9
mov [esi+0x130000], eax
add eax, 0x9e3779b9
rol eax, 7
add esi, 4
cmp esi, 800
jb .fill
xor esi, esi
mov edi, 44
.loop:
fild qword [esi+0x128018]
fistp qword [esi+0x120038]
sub eax, [esi+0x118028]
test eax, 32
jz .s2
add eax, [esi+0x100004]
.s2:
add ebx, [esi+0x100010]
mov [esi+0x110020], edx
mov [esi+0x110018], eax
mov ecx, [esi+0x120024]
mov byte [esi+0x10002a], dl
mov [esi+0x110010], ecx
fild qword [esi+0x108014]
fistp qword [esi+0x108010]
add edx, ebx
add dword [esi+0x11002e], eax
fild qword [esi+0x110020]
fistp qword [esi+0x100020]
mov [esi+0x110020], eax
mov byte [esi+0x110018], bh
mov word [esi+0x100008], dx
mov word [esi+0x110022], dx
mov [esi+0x100008], eax
fild qword [esi+0x120020]
fistp qword [esi+0x100000]
add esi, 16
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
xor ebx, [esi+0x120020]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x128000]
imul ebx, ebx, 0x01000193
xor ebx, [esi+0x130000]
imul ebx, ebx, 0x01000193
add esi, 4
cmp esi, 800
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
