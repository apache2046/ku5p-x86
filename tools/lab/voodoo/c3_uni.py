"""c3_uni.py <scene> [max instructions]: the scene (as it was in QEMU: the card is ordinary memory) in Unicorn, ring 3 only, flat linear memory made from the page tables, until the program enters the kernel or an unmapped page;
then the same instructions on the RTL bench (--det, --insns as many): for every byte address the same sequence of written values?"""
import collections, os, re, struct, subprocess, sys, time
import numpy as np
import labpath
from unicorn import *; from unicorn.x86_const import *
from c3_mod import Mem
s = sys.argv[1]; N = int(sys.argv[2]) if len(sys.argv) > 2 else 3000000; C = labpath.LAB + '/ck'; R = {l.split()[0]: [int(x, 16) for x in l.split()[1:]] for l in open(f'{C}/v3/{s}.regs') if l.strip() and l[0] != '#'}
m = Mem(s); mu = Uc(UC_ARCH_X86, UC_MODE_32); L2P = {}; runs = []
for d in range(768):                                  # user space; contiguous linear pages in one piece
    if not m.pd[d] & 1: continue
    for t in range(1024):
        a = d << 22 | t << 12; p = m.phys(a)
        if p is None or p >= 128 << 20 or not m.pt[d][t] & 4: continue
        L2P[a >> 12] = p >> 12
        if runs and runs[-1][0] + runs[-1][1] == a: runs[-1][1] += 4096
        else: runs.append([a, 4096])
for a, n in runs: mu.mem_map(a, n); mu.mem_write(a, m.get(a, n))
G = 0xF0000000; mu.mem_map(G, 4096)
def desc(b, l, acc, fl): return struct.pack('<HHBBBB', l & 0xFFFF, b & 0xFFFF, b >> 16 & 255, acc, fl << 4 | l >> 16 & 15, b >> 24)
fs = R['fs']; mu.mem_write(G, b'\0' * 8 + desc(0, 0xFFFFF, 0xFB, 0xC) + desc(0, 0xFFFFF, 0xF3, 0xC) + desc(fs[1], fs[2], 0xF3, 0x4) + desc(0, 0xFFFFF, 0x9B, 0xC) + desc(0, 0xFFFFF, 0x93, 0xC))
mu.reg_write(UC_X86_REG_GDTR, (0, G, 47, 0))
for r, v in ((UC_X86_REG_SS, 0x28), (UC_X86_REG_CS, 0x20)): mu.reg_write(r, v)
for r, v in ((UC_X86_REG_DS, 0x13), (UC_X86_REG_ES, 0x13), (UC_X86_REG_FS, 0x1B), (UC_X86_REG_GS, 0x13)): mu.reg_write(r, v)
for r, k in ((UC_X86_REG_EAX, 'eax'), (UC_X86_REG_EBX, 'ebx'), (UC_X86_REG_ECX, 'ecx'), (UC_X86_REG_EDX, 'edx'), (UC_X86_REG_ESI, 'esi'), (UC_X86_REG_EDI, 'edi'), (UC_X86_REG_EBP, 'ebp'), (UC_X86_REG_ESP, 'esp'), (UC_X86_REG_EFLAGS, 'eflags'), (UC_X86_REG_FPCW, 'fcw'), (UC_X86_REG_FPSW, 'fsw')): mu.reg_write(r, R[k][0])
W = []; cnt = [0]; why = ['limit']
def on_w(u, acc, a, n, v, _):
    p = L2P.get(a >> 12)
    if n > 8: v = 0
    b = (v & (1 << 8 * n) - 1).to_bytes(n, 'little')
    for k in range(n): q = L2P.get((a + k) >> 12); W.append((((q or 0xFFFFF) << 12 | (a + k) & 4095) << 8) | b[k])
mu.hook_add(UC_HOOK_MEM_WRITE, on_w)
def on_c(u, a, n, _): cnt[0] += 1; (cnt[0] >= N and u.emu_stop())
mu.hook_add(UC_HOOK_CODE, on_c)
def on_i(u, n, _): why[0] = f'interrupt {n}'; u.emu_stop()
mu.hook_add(UC_HOOK_INTR, on_i)
t0 = time.time()
try: mu.emu_start(R['eip'][0], 0xFFFFFFF0)
except UcError as e: why[0] = str(e)
e = mu.reg_read(UC_X86_REG_EIP); n = cnt[0]; print(s, f'{len(runs)} pieces, Unicorn: {n} instructions, {len(W)} bytes written, ended at {e:08x}: {why[0]}, {time.time() - t0:.0f} s', flush=True)
def rtl(*x):
    g = f'{C}/h/c3u_{s}.bin'; o = subprocess.run(['nice', '-n', '8', f'{C}/c3f/tb_ckpt', '--ram', f'{C}/v3/{s}.ram', '--regs', f'{C}/v3/{s}.regs', '--warm', '1', '--insns', str(max(1000, n + 200)), '--det', '--st-bin', g, *x], capture_output=True, text=True).stdout; print(re.search('CKPT .*', o)[0][:150])
    q = np.fromfile(g, dtype=np.uint32).reshape(-1, 4); os.remove(g); H = collections.defaultdict(list)
    for ad, be, lo, hi in q.tolist():
        for k in range(8):
            if be >> k & 1: H[(ad & ~3) + k].append((lo if k < 4 else hi) >> 8 * (k & 3) & 255)
    return H
H = rtl(); H2 = rtl("--ddr-lat", "3"); T = {a >> 3 for a, v in H.items() if (w := H2.get(a, [])) is not None and v[:min(len(v), len(w))] != w[:min(len(v), len(w))]}
U = collections.defaultdict(list)
for x in W: U[x >> 8].append(x & 255)
bad = ok = short = 0
for a, v in U.items():
    r = H.get(a, []); k = min(len(r), len(v)); short += len(v) - k
    if r[:k] != v[:k]:
        bad += 1; t = a >> 3 in T; clock = globals().get('clock', 0) + t
        if not t and bad - clock < 6: i = next(i for i in range(k) if r[i] != v[i]); print(f'  address {a:08x}: write {i} is {v[i]:02x} in Unicorn, {r[i]:02x} on the RTL')
    ok += k
print(s, f'{ok} written bytes compared, {len(U)} places, {bad} places differ, {globals().get('clock', 0)} of them also between two RTL runs with other memory latency (clock counts), {short} bytes of the last instructions not reached')
