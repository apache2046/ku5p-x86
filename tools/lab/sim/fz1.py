"""fz1.py <tree> <seed> <address>: the instructions of a random program of fuzz_isa.py (forms) before an address and what the registers of the reference are there"""
import os, random, subprocess, sys, tempfile
T, seed, at = sys.argv[1], int(sys.argv[2]), int(sys.argv[3], 16); sys.path.insert(0, T + '/sim')
import fuzz_isa as Z
from unicorn import *
from unicorn.x86_const import *
t = Z.gen_forms(random.Random(seed), False); d = tempfile.mkdtemp(); open(d + '/u.asm', 'w').write(t + '\n'); subprocess.run(['nasm', '-f', 'bin', '-w-all', d + '/u.asm', '-o', d + '/u', '-l', d + '/u.lst'], check=True); c = open(d + '/u', 'rb').read(); L = []
u = Uc(UC_ARCH_X86, UC_MODE_32); u.mem_map(0, 0x1000000); u.mem_write(0x10010, c); u.reg_write(UC_X86_REG_ESP, 0x90000); R = [UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX, UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI, UC_X86_REG_EFLAGS]
u.hook_add(UC_HOOK_CODE, lambda m, x, z, q: L.append((x, z, bytes(m.mem_read(x, z)).hex(), [m.reg_read(r) for r in R])))
u.hook_add(UC_HOOK_INTR, lambda m, n, q: print('exception number', n))
try: u.emu_start(0x10010, 0x10010 + len(c), count=300000)
except UcError as e: print('reference:', e, hex(u.reg_read(UC_X86_REG_EIP)))
for x, z, h, r in L[-6:]:
    a = subprocess.run(['ndisasm', '-b', '32', '-o', hex(x), '-'], input=bytes.fromhex(h), capture_output=True).stdout.decode().split('\n')[0]; print(a, ' '.join(f'{v:08x}' for v in r))
