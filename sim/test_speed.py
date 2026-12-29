#!/usr/bin/env python3
"""test_speed.py cpu | long | voodoo [--tb <simulator>] [--save] [--jobs n]: has anything become slower? Clocks of small programs against tests/baselines/speed.json.
  cpu      what operating systems do all the time (page walks, the first write in a page, page faults, interrupts, segment loads, flags) and ten compiled programs, whose results are checked, too
  long     two more programs that take 3 times as long as all of "cpu" (bit fields, Fourier transform): after a change of memory accesses, x87 or retirement
  voodoo   a fast fill and eight scenes on the 3D card, and the checksums of their pictures
The simulation gives the same number every time, so every difference is a consequence of a change: all are printed. Wrong: one that is more than 1 % (and more than a clock) slower, or a group that is 0.3 % slower on
average. When a change is meant to cost or gain something: --save, and the reason in the commit. (Other speed checks: run_perf_suite.py probes, soc_vgawr.py --check, the longest waits in vid-port, 'time' in link-5.)"""
import argparse, concurrent.futures as cf, json, math, os, re, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, R + '/sim'); B = R + '/tests/baselines/speed.json'
import perf_sys_probes as ps, run_perf_suite as rp

# 64 pages from 1 MB on, their data in the L1 cache, their translations not in the TLB (CR3 is loaded again); D: the pages were written before
PAGES = ps.PM_HEADER + ps.SETUP_PAGING_4K + """
    mov edi, 0x100000
    mov ecx, 64
.w: mov dword [edi], 0
    add edi, 4096 + 64
    loop .w
    mov edi, 0x21400
    mov ecx, 66
.d: and dword [edi], ~0x40
    or dword [edi], 0x20 | %d
    add edi, 4
    loop .d
    mov edx, 2
.again:
    mov eax, cr3
    mov cr3, eax
    mov edi, 0x100000
    mov ecx, 64
    push edx
    rdtsc
    mov esi, eax
    xor edx, edx
    mov ebp, %d
    align 16
.op:
    %s
    add edi, 4096 + 64
    dec ecx
    jnz .op
    rdtsc
    sub eax, esi
    pop edx
    dec edx
    jz .end
    cmp ebp, 0                      ; 0: the first pass counts, for clean and for written pages alike (a second pass has other contents, and other caches)
    jne .again
.end:
    out 0xF4, al
    hlt
"""
# n times the same, after two rounds that fill the caches
LOOP = ps.PM_HEADER + """
    %s
    mov ebp, 2
.round:
    rdtsc
    mov esi, eax
    mov ecx, 50
    align 16
.op:
    %s
    dec ecx
    jnz .op
    rdtsc
    sub eax, esi
    dec ebp
    jnz .round
    out 0xF4, al
    hlt
%s
"""
FAULT = ps.SETUP_PAGING_4K + """
    mov edi, 0x14000
    xor eax, eax
    mov ecx, 512
    rep stosd
    mov dword [0x14070], 0x00080000 + pf
    mov dword [0x14074], 0x00008E00
    lidt [idtr]
    mov edi, 0x180000
"""
def cpu_probes():
    P = [(n, o, s) for n, o, u, s in ps.PROBES]
    for name, op in (('load', 'mov eax, [edi]'), ('store', 'mov [edi], ecx'), ('add', 'add [edi], ecx'), ('lock inc', 'lock inc dword [edi]'), ('xchg', 'xchg [edi], ebx'), ('bts', 'bts dword [edi], 3'), ('cmpxchg8b, equal', 'xor eax, eax\n    xor edx, edx\n    cmpxchg8b [edi]'), ('cmpxchg8b, not equal', 'mov eax, 1\n    xor edx, edx\n    cmpxchg8b [edi]')):
        for d in (0, 1): P.append((f'page {name}, {"written before" if d else "clean"}', 64, PAGES % (0x40 * d, 0, op)))
    P += [('page fault and restart', 50, LOOP % (FAULT, 'and dword [0x21600], ~1\n invlpg [edi]\n mov eax, [edi]', 'pf: or dword [0x21600], 1\n add esp, 4\n iretd\nalign 8\nidtr: dw 0x7FF\n dd 0x14000')),
          ('mov es', 200, LOOP % ('', 'mov eax, 0x10\n' + 'mov es, ax\n' * 4, '')), ('push es, pop es', 100, LOOP % ('', 'push es\n pop es\n' * 2, '')), ('pushfd, popfd', 100, LOOP % ('', 'pushfd\n popfd\n' * 2, '')),
          ('cli, sti', 100, LOOP % ('', 'cli\n sti\n' * 2, '')), ('far call and return', 50, LOOP % ('', 'call 0x08:far1', 'far1: retf')), ('lock cmpxchg', 100, LOOP % ('mov edi, 0x30000', 'lock cmpxchg [edi], edx\n' * 2, '')),
          ('random jump over an instruction', 200, LOOP % ('mov ebx, 12345', 'imul ebx, ebx, 1103515245\n add ebx, 12345\n test ebx, 0x10000\n jz $+4\n mov edi, ebx\n' * 4, '')),      # (joined with it: nothing to predict)
          ('rep stosd 4 KB', 50, LOOP % ('xor eax, eax', 'mov edi, 0x30000\n mov edx, ecx\n mov ecx, 1024\n rep stosd\n mov ecx, edx', '')), ('ld, st of 8 bytes across a line', 200, LOOP % ('mov edi, 0x3001C', 'fld qword [edi]\n fstp qword [edi]\n' * 2, ''))]
    return P
def cpu(a, names=('alu4', 'copy8', 'bits3', 'idea4000', 'huff5000', 'ray96', 'coremark_algo', 'dhrystone', 'sort8111', 'nb_lu'), group='programs'):
    ps.TB = rp.TB = a.tb or R + '/sim/tb_k62'; M = {m[0]: m for m in rp.MACRO_BENCHES}
    def prog(n):
        _, path, want, extras, _, lim = M[n]; r = rp.run_macro(n, path, want, extras, 25, lim)
        return r['kcyc'] if r['pass'] else f'wrong result {r["ebx"]}, not {want}'
    def probe(p):
        try: return ps.run_probe('p', p[1], '', p[2], 25)['cycles']
        except RuntimeError as e: return str(e)[:300]
    P = cpu_probes() if group == 'programs' else []
    with cf.ThreadPoolExecutor(a.jobs) as x: X = [x.submit(prog, n) for n in reversed(names)], [x.submit(probe, p) for p in P]; return {group: dict(zip(reversed(names), (f.result() for f in X[0])))} | ({'system': {p[0]: f.result() for p, f in zip(P, X[1])}} if P else {})
def long(a): return cpu(a, ('nb_bitfield', 'nb_fourier'), 'long')
def voodoo(a):
    import voodoo_bench as vb
    if a.tb: vb.X = a.tb
    def scene(s):
        c, o = vb.run(*s); m = re.search(r': (\d+) clocks', o); f = re.search(r'frame buffer (.*)', o); return (int(m[1]), f[1]) if c == 0 and m and f else (f'exit {c}: {o[-200:]}', '')
    with cf.ThreadPoolExecutor(a.jobs) as x: V = dict(zip((' '.join(s) for s in vb.SET), x.map(scene, vb.SET)))
    return {'voodoo': {k: v[0] for k, v in V.items()}, 'pictures': {k: v[1] for k, v in V.items()}}
def compare(now):
    J = json.load(open(B)); bad = []
    for g, T in now.items():
        old = J.get(g, {}); r = []; n = 0
        for k, v in T.items():
            o = old.get(k)
            if g == 'pictures':
                if v != o: bad.append(f'{k}: another picture'); print(f'  {g:9} {k:36} {o} -> {v}   WRONG')
                continue
            if not isinstance(v, int): bad.append(k); print(f'  {g:9} {k:36} {v}   WRONG'); continue
            if o is None: bad.append(f'{k}: no number to compare with'); print(f'  {g:9} {k:36} {v} clocks, not in the table (--save)'); continue
            r.append(math.log(v / o)); n += v != o; slow = v > o * 1.01 and v > o + 1
            if slow: bad.append(f'{k}: {o} -> {v}')
            if v != o: print(f'  {g:9} {k:36} {o:>9} -> {v:>9} clocks  {100 * v / o - 100:+6.2f} %{"   SLOWER" if slow else ""}')
        for k in old.keys() - T.keys(): bad.append(f'{k}: not measured'); print(f'  {g:9} {k:36} not measured any more')
        if r:
            m = 100 * math.exp(sum(r) / len(r)) - 100; print(f'{g}: {len(r)} numbers, {n} differ, {m:+.2f} % clocks on average')
            if m > 0.3: bad.append(f'{g}: {m:+.2f} % on average')
    return bad
if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('part', choices=('cpu', 'long', 'voodoo')); ap.add_argument('--tb'); ap.add_argument('--save', action='store_true'); ap.add_argument('--jobs', type=int, default=4); a = ap.parse_args()
    now = {'cpu': cpu, 'long': long, 'voodoo': voodoo}[a.part](a); wrong = [f'{k}: {v}' for g, T in now.items() if g != 'pictures' for k, v in T.items() if not isinstance(v, int)]
    if a.save:
        if wrong: sys.exit('not saved: ' + '; '.join(wrong))
        J = json.load(open(B)) if os.path.exists(B) else {}; J.update(now); json.dump(J, open(B, 'w'), indent=1); print('saved:', {g: len(T) for g, T in now.items()}); sys.exit()
    bad = compare(now); print('FAIL: ' + '; '.join(bad) if bad else 'PASS: nothing is slower'); sys.exit(bool(bad))
