; corpus {"kind": "unicorn", "cat": "smc_storm", "seed": 41019, "mode": "sys", "guards": "the same", "fixed": "fde90d4"}
bits 32
org 0x10010
cld
mov eax, 0x00008000
mov ecx, 0x0000ffff
mov edx, 0x0000ffff
mov ebx, 0x00000000
mov ebp, 0x7fffffff
mov esi, 0x00000001
mov edi, 0x969f114c
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x9b748e5a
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
mov dword [0x180000], 0xd8d10590
mov dword [0x180004], 0x90c39e14
mov dword [0x180008], 0x90909090
mov dword [0x18000c], 0x90909090
mov dword [0x180010], 0x90909090
mov dword [0x180014], 0x90909090
mov dword [0x180018], 0x90909090
mov dword [0x18001c], 0x90909090
mov esi, 0x180000
mov edi, 0x102e00
mov ecx, 7
rep movsb
mov dword [0x102e1c], 0xd0f5ae85
mov dword [0x180020], 0x90909090
mov dword [0x180024], 0xb09c0590
mov dword [0x180028], 0xc3901d7a
mov dword [0x18002c], 0x90909090
mov dword [0x180030], 0x90909090
mov dword [0x180034], 0x90909090
mov dword [0x180038], 0x90909090
mov dword [0x18003c], 0x90909090
mov esi, 0x180020
mov edi, 0x106e03
mov ecx, 12
rep movsb
mov dword [0x106e1c], 0x26950ce3
mov dword [0x180040], 0x90909090
mov dword [0x180044], 0xb9a4eb05
mov dword [0x180048], 0x9090c388
mov dword [0x18004c], 0x90909090
mov dword [0x180050], 0x90909090
mov dword [0x180054], 0x90909090
mov dword [0x180058], 0x90909090
mov dword [0x18005c], 0x90909090
mov esi, 0x180040
mov edi, 0x116e0d
mov ecx, 10
rep movsb
mov dword [0x116e1c], 0x72a7e43f
mov dword [0x180060], 0x1009c335
mov dword [0x180064], 0x0dc0c16c
mov dword [0x180068], 0x909090c3
mov dword [0x18006c], 0x90909090
mov dword [0x180070], 0x90909090
mov dword [0x180074], 0x90909090
mov dword [0x180078], 0x90909090
mov dword [0x18007c], 0x90909090
mov esi, 0x180060
mov edi, 0x11ee00
mov ecx, 9
rep movsb
mov dword [0x11ee1c], 0xb6654467
mov dword [0x180080], 0x906ad035
mov dword [0x180084], 0x09c0c11b
mov dword [0x180088], 0x909090c3
mov dword [0x18008c], 0x90909090
mov dword [0x180090], 0x90909090
mov dword [0x180094], 0x90909090
mov dword [0x180098], 0x90909090
mov dword [0x18009c], 0x90909090
mov esi, 0x180080
mov edi, 0x1094a3
mov ecx, 9
rep movsb
mov dword [0x1094bc], 0xafff9a3e
mov dword [0x1800a0], 0x05740ea8
mov dword [0x1800a4], 0xebb25b05
mov dword [0x1800a8], 0x9090c32a
mov dword [0x1800ac], 0x90909090
mov dword [0x1800b0], 0x90909090
mov dword [0x1800b4], 0x90909090
mov dword [0x1800b8], 0x90909090
mov dword [0x1800bc], 0x90909090
mov esi, 0x1800a0
mov edi, 0x10d480
mov ecx, 10
rep movsb
mov dword [0x10d49c], 0x59ca6f4c
mov dword [0x1800c0], 0x90909090
mov dword [0x1800c4], 0xa0059090
mov dword [0x1800c8], 0x902eae5c
mov dword [0x1800cc], 0x9090c390
mov dword [0x1800d0], 0x90909090
mov dword [0x1800d4], 0x90909090
mov dword [0x1800d8], 0x90909090
mov dword [0x1800dc], 0x90909090
mov esi, 0x1800c0
mov edi, 0x1114a0
mov ecx, 14
rep movsb
mov dword [0x1114bc], 0xfa1e0e5f
mov dword [0x1800e0], 0x05909090
mov dword [0x1800e4], 0xa12a8af5
mov dword [0x1800e8], 0x90c39090
mov dword [0x1800ec], 0x90909090
mov dword [0x1800f0], 0x90909090
mov dword [0x1800f4], 0x90909090
mov dword [0x1800f8], 0x90909090
mov dword [0x1800fc], 0x90909090
mov esi, 0x1800e0
mov edi, 0x11ade0
mov ecx, 11
rep movsb
mov dword [0x11adfc], 0x0db06c61
mov dword [0x180100], 0x90909090
mov dword [0x180104], 0xb0059090
mov dword [0x180108], 0x90c151a9
mov dword [0x18010c], 0x9090c390
mov dword [0x180110], 0x90909090
mov dword [0x180114], 0x90909090
mov dword [0x180118], 0x90909090
mov dword [0x18011c], 0x90909090
mov esi, 0x180100
mov edi, 0x116dec
mov ecx, 14
rep movsb
mov dword [0x116dfc], 0xcd64dacb
mov dword [0x180120], 0x057410a8
mov dword [0x180124], 0x61ff2e05
mov dword [0x180128], 0x9090c3bc
mov dword [0x18012c], 0x90909090
mov dword [0x180130], 0x90909090
mov dword [0x180134], 0x90909090
mov dword [0x180138], 0x90909090
mov dword [0x18013c], 0x90909090
mov esi, 0x180120
mov edi, 0x112e05
mov ecx, 10
rep movsb
mov dword [0x112e1c], 0xba02db79
mov dword [0x180140], 0x05740da8
mov dword [0x180144], 0x1903f305
mov dword [0x180148], 0x9090c3fd
mov dword [0x18014c], 0x90909090
mov dword [0x180150], 0x90909090
mov dword [0x180154], 0x90909090
mov dword [0x180158], 0x90909090
mov dword [0x18015c], 0x90909090
mov esi, 0x180140
mov edi, 0x10bfe6
mov ecx, 10
rep movsb
mov dword [0x10bffc], 0xd511ed0f
mov dword [0x180160], 0x90909090
mov dword [0x180164], 0x8e342d05
mov dword [0x180168], 0x9090c3e6
mov dword [0x18016c], 0x90909090
mov dword [0x180170], 0x90909090
mov dword [0x180174], 0x90909090
mov dword [0x180178], 0x90909090
mov dword [0x18017c], 0x90909090
mov esi, 0x180160
mov edi, 0x114ff0
mov ecx, 10
rep movsb
mov eax, 0x27d7c583
mov ebx, 0x5079c673
mov dword [0x21f00], 7
.l0:
xor eax, [0x114ff0]
test eax, 4
jz .s0_185
call 0x112e05
.s0_185:
mov dword [0x21f10], 0x114ff0
call dword [0x21f10]
mov edx, 0x11ade0
call edx
mov dword [0x21f10], 0x11ade0
call dword [0x21f10]
imul ebx, ebx, 0x01000193
add ebx, 0x3039
add [0x114ff5], bx
call 0x114ff0
call 0x114ff0
mov edx, 0x10bfe6
call edx
mov edx, 0x114ff0
call edx
mov edx, 0x114ff0
call edx
mov edx, 0x114ff0
call edx
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [0x11ade4], ebx
call 0x114ff0
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [0x114ff5], ebx
call 0x114ff0
dec dword [0x21f00]
jnz .l0
mov dword [0x21f00], 9
.l1:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x11ee00
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+1], ebx
nop
nop
nop
call 0x11ee00
xor eax, [0x11ee00]
test eax, 4
jz .s1_233
mov edx, 0x116dec
call edx
.s1_233:
mov dword [0x21f10], 0x114ff0
call dword [0x21f10]
mov edx, 0x114ff0
call edx
imul ebx, ebx, 0x01000193
add ebx, 0x3039
and ebx, 0x7fffff7f
mov edi, 0x10d480
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+1], bl
nop
nop
nop
nop
call 0x11ade0
call 0x10d480
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x114ff0
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+5], ebx
mov dword [0x21f10], 0x10d480
call dword [0x21f10]
call 0x114ff0
push ecx
mov esi, 0x112e05
mov edi, 0x10d480
mov ecx, 10
rep movsb
pop ecx
call 0x10d480
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x114ff0
mov [edi+5], ebx
nop
nop
nop
nop
nop
nop
nop
nop
call 0x114ff0
dec dword [0x21f00]
jnz .l1
mov dword [0x21f00], 40
.l2:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [0x11ade4], ebx
nop
nop
nop
nop
nop
nop
nop
nop
nop
nop
nop
call 0x1114a0
mov edx, 0x11ade0
call edx
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [0x11ade4], ebx
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x11ade0
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+5], bx
call 0x11ade0
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x116e0d
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+5], ebx
mov edx, 0x102e00
call edx
mov dword [0x21f10], 0x116e0d
call dword [0x21f10]
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x102e00
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+2], bx
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x11ade0
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
lea edi, [edi+0]
mov [edi+4], ebx
call 0x102e00
mov dword [0x21f10], 0x11ade0
call dword [0x21f10]
dec dword [0x21f00]
jnz .l2
mov dword [0x21f00], 24
.l3:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x102e00
mov [edi+4], bx
nop
nop
mov dword [0x21f10], 0x106e03
call dword [0x21f10]
mov edx, 0x102e00
call edx
add [0x1114bc], ebx
add eax, [0x1114bc]
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x102e00
mov [edi+2], ebx
nop
nop
nop
nop
nop
call 0x102e00
mov edx, 0x1114a0
call edx
xor eax, [0x102e00]
test eax, 4
jz .s3_443
call 0x102e00
.s3_443:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [0x102e02], ebx
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x102e00
mov [edi+2], ebx
call 0x102e00
mov dword [0x21f10], 0x102e00
call dword [0x21f10]
push ecx
mov esi, 0x116dec
mov edi, 0x1114a0
mov ecx, 14
rep movsb
pop ecx
nop
nop
nop
nop
nop
nop
nop
nop
nop
nop
nop
call 0x102e00
call 0x1114a0
mov dword [0x21f10], 0x1114a0
call dword [0x21f10]
add [0x1114bc], ebx
add eax, [0x1114bc]
dec dword [0x21f00]
jnz .l3
call 0x102e00
xor eax, [0x102e00]
call 0x106e03
xor eax, [0x106e03]
mov dword [0x21f10], 0x116e0d
call dword [0x21f10]
xor eax, [0x116e0d]
mov dword [0x21f10], 0x11ee00
call dword [0x21f10]
xor eax, [0x11ee00]
mov edx, 0x1094a3
call edx
xor eax, [0x1094a3]
call 0x10d480
xor eax, [0x10d480]
mov edx, 0x1114a0
call edx
xor eax, [0x1114a0]
call 0x11ade0
xor eax, [0x11ade0]
call 0x116dec
xor eax, [0x116dec]
mov dword [0x21f10], 0x112e05
call dword [0x21f10]
xor eax, [0x112e05]
mov edx, 0x10bfe6
call edx
xor eax, [0x10bfe6]
mov edx, 0x114ff0
call edx
xor eax, [0x114ff0]
mov [0x20000], eax
mov esi, 0
mov edi, 0
mov edx, 0x123
xor ecx, ecx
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
