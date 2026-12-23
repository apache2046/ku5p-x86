; corpus {"kind": "unicorn", "cat": "smc_storm", "seed": 41011, "mode": "sys", "guards": "the same", "fixed": "fde90d4"}
bits 32
org 0x10010
cld
mov eax, 0x7fffffff
mov ecx, 0xffffffff
mov edx, 0x7fffffff
mov ebx, 0x00000000
mov ebp, 0x681ce2a5
mov esi, 0x10cd56ff
mov edi, 0x0000ffff
push eax
push edi
push ecx
mov edi, 0x20000
mov ecx, 64
mov eax, 0x12f780fa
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
mov dword [0x180000], 0x90909090
mov dword [0x180004], 0x8930b705
mov dword [0x180008], 0x9090c35a
mov dword [0x18000c], 0x90909090
mov dword [0x180010], 0x90909090
mov dword [0x180014], 0x90909090
mov dword [0x180018], 0x90909090
mov dword [0x18001c], 0x90909090
mov esi, 0x180000
mov edi, 0x10d860
mov ecx, 10
rep movsb
mov dword [0x10d87c], 0xcc1f719a
mov dword [0x180020], 0x90909090
mov dword [0x180024], 0x2edd9805
mov dword [0x180028], 0x9090c3a3
mov dword [0x18002c], 0x90909090
mov dword [0x180030], 0x90909090
mov dword [0x180034], 0x90909090
mov dword [0x180038], 0x90909090
mov dword [0x18003c], 0x90909090
mov esi, 0x180020
mov edi, 0x10dcca
mov ecx, 10
rep movsb
mov dword [0x10dcdc], 0xd2ebef5f
mov dword [0x180040], 0x057418a8
mov dword [0x180044], 0xb0c1e305
mov dword [0x180048], 0x9090c3f0
mov dword [0x18004c], 0x90909090
mov dword [0x180050], 0x90909090
mov dword [0x180054], 0x90909090
mov dword [0x180058], 0x90909090
mov dword [0x18005c], 0x90909090
mov esi, 0x180040
mov edi, 0x104c00
mov ecx, 10
rep movsb
mov dword [0x104c1c], 0x6dc018f1
mov dword [0x180060], 0xb338d935
mov dword [0x180064], 0x07c0c141
mov dword [0x180068], 0x909090c3
mov dword [0x18006c], 0x90909090
mov dword [0x180070], 0x90909090
mov dword [0x180074], 0x90909090
mov dword [0x180078], 0x90909090
mov dword [0x18007c], 0x90909090
mov esi, 0x180060
mov edi, 0x110bc9
mov ecx, 9
rep movsb
mov dword [0x110bdc], 0xdf93abc0
mov dword [0x180080], 0x24c8c069
mov dword [0x180084], 0x90c3bbac
mov dword [0x180088], 0x90909090
mov dword [0x18008c], 0x90909090
mov dword [0x180090], 0x90909090
mov dword [0x180094], 0x90909090
mov dword [0x180098], 0x90909090
mov dword [0x18009c], 0x90909090
mov esi, 0x180080
mov edi, 0x10efe0
mov ecx, 7
rep movsb
mov dword [0x10effc], 0x7f3a1c8f
mov dword [0x1800a0], 0x90909090
mov dword [0x1800a4], 0x0daa4f05
mov dword [0x1800a8], 0x9090c388
mov dword [0x1800ac], 0x90909090
mov dword [0x1800b0], 0x90909090
mov dword [0x1800b4], 0x90909090
mov dword [0x1800b8], 0x90909090
mov dword [0x1800bc], 0x90909090
mov esi, 0x1800a0
mov edi, 0x101c80
mov ecx, 10
rep movsb
mov dword [0x101c9c], 0x37010aa5
mov eax, 0xa9a64729
mov ebx, 0xa43db6a9
mov dword [0x21f00], 25
.l0:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x101c80
mov [edi+6], bl
nop
nop
nop
call 0x101c80
add [0x110bdc], ebx
add eax, [0x110bdc]
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x104c00
mov [edi+5], bx
call 0x101c80
call 0x104c00
call 0x101c80
push ecx
mov esi, 0x101c80
mov edi, 0x10dcca
mov ecx, 10
rep movsb
pop ecx
mov dword [0x21f10], 0x10dcca
call dword [0x21f10]
xor eax, [0x110bc9]
test eax, 4
jz .s0_133
call 0x110bc9
.s0_133:
call 0x10dcca
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x10dcca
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
call 0x10dcca
imul ebx, ebx, 0x01000193
add ebx, 0x3039
and ebx, 0x7fffff7f
mov edi, 0x104c00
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
mov [edi+1], bl
nop
nop
nop
nop
nop
nop
call 0x10d860
mov edx, 0x104c00
call edx
dec dword [0x21f00]
jnz .l0
mov dword [0x21f00], 31
.l1:
mov dword [0x21f10], 0x10dcca
call dword [0x21f10]
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov edi, 0x110bc9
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
mov [edi+1], ebx
mov dword [0x21f10], 0x110bc9
call dword [0x21f10]
call 0x110bc9
xor eax, [0x10efe0]
test eax, 4
jz .s1_243
call 0x110bc9
.s1_243:
xor eax, [0x110bc9]
test eax, 4
jz .s1_248
mov dword [0x21f10], 0x101c80
call dword [0x21f10]
.s1_248:
mov dword [0x21f10], 0x110bc9
call dword [0x21f10]
dec dword [0x21f00]
jnz .l1
mov dword [0x21f00], 17
.l2:
xor eax, [0x10d860]
test eax, 4
jz .s2_260
mov edx, 0x104c00
call edx
.s2_260:
imul ebx, ebx, 0x01000193
add ebx, 0x3039
mov [0x101c85], ebx
nop
nop
nop
nop
nop
call 0x104c00
mov edx, 0x101c80
call edx
xor eax, [0x10dcca]
test eax, 4
jz .s2_277
mov dword [0x21f10], 0x10dcca
call dword [0x21f10]
.s2_277:
call 0x101c80
dec dword [0x21f00]
jnz .l2
call 0x10d860
xor eax, [0x10d860]
mov dword [0x21f10], 0x10dcca
call dword [0x21f10]
xor eax, [0x10dcca]
mov dword [0x21f10], 0x104c00
call dword [0x21f10]
xor eax, [0x104c00]
mov edx, 0x110bc9
call edx
xor eax, [0x110bc9]
call 0x10efe0
xor eax, [0x10efe0]
call 0x101c80
xor eax, [0x101c80]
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
