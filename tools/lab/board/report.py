"""report.py <reference tag> <tag>...: all board results of some versions side by side, read from the raw result files (nothing typed in by hand): markdown table, change against the reference in percent speed
(times and realtics: old / new - 1; rates: new / old - 1)"""
import os, labpath; labpath.cd('board')
import collections, glob, json, math, re, sys
REF = dict(compress='5CE35639', gcc='77B923E2', li='3847CF7F', ijpeg='33E64AEC', perl='6992F365', go='49107033', vortexdb='DFA1CF5F', m88ksim='D1D7F1AB', swim='4D0005F6', mgrid='69DEAA87', applu='91828B60',
           turb3dft='607791C7 or 6AB9B486', hydro2d='6729CD98', tomcatv='DFD71B4E or 567D1C8F'); WRONG = []       # (from QEMU; turb3dft and tomcatv have a second right answer: QEMU calculates FSIN with 53 bits; tomcatv from s31 on, when FSIN no longer obeyed the precision control)
def rd(f): return open(f, errors='replace').read() if os.path.exists(f) else ''
def load(t):
    D = collections.OrderedDict()
    def put(g, n, v, up=True): D[g, n] = (v, up)
    for i, n in ((0, 'BOTA replay x16, s'), (7, 'LONG replay x16, s')):
        x = rd(f'res_{t}_{i}.json') or i and rd(f'res_{t}_1.json')          # (LONG was the eighth replay of the list, on lab.img it is the second)
        if x: P = json.loads(x)['prog']; m = max(p for _, p in P); put('StarCraft', n, next(a for a, p in P if p >= m - 1e-6), False) if m > 0.98 else None
    M = [json.loads(x) for x in (rd(f'mass_{t}{k}.json') for k in ('', 'b', 'c')) if x]
    if M: put('StarCraft', '200 v 200, first 5 s, fps', sum(r[0][1] for r in M) / len(M)); put('StarCraft', '200 v 200, first 20 s, fps', sum(sum(q[1] for q in r[:4]) / 4 for r in M) / len(M))
    m = re.search(r'SUMMARY.*?avg_uniq_fps=([\d.]+)', rd(f'ra_{t}_fps.txt'))
    if m: put('Red Alert', 'battle, fps', float(m[1]))
    x = rd(f'res64/{t}_full.txt'); m = [q for b in re.findall(r'^=== diablo.*?(?=^=== |^#####|\Z)', x, re.M | re.S) for q in re.findall(r'(4853) frames, ([\d.]+) seconds: ([\d.]+) fps', b)]
    m = m or re.findall(r'(\d+) frames, ([\d.]+) seconds: ([\d.]+) fps', rd(f'res64/{t}_diablo.txt'))
    if m: put('Diablo', 'timedemo, s', float(m[-1][1]), False)
    x = rd(f'res64/{t}_dg.txt'); g = ''
    for l in x.split('\n'):
        m = re.search(r'=====\s*(\w+)', l)
        if m: g = m[1].capitalize(); k = 0
        m = re.search(r'timed (\d+) gametics in (\d+) realtics', l)
        if m: k += 1; put('DOS', f'{g} demo{k}, fps', int(m[1]) * 35 / int(m[2]))
        m = re.search(r'(\d+) frames\s+([\d.]+) seconds\s+([\d.]+) fps', l)
        if m: k += 1; put('DOS', f'Quake demo{k}, fps', float(m[3]))
    x = (rd(f'res64/{t}_runs.txt') or rd(f'res64/{t}_RUNS.txt')) + '\n' + rd(f'res64/{t}_runn.txt'); g = ''; k = 0
    for l in x.split('\n'):
        m = re.search(r'=====\s*(\w+)\s+(\w+)', l)
        if m: g = {'RUNWIN': 'WinQuake 320x200', 'RUNWIN2': 'WinQuake 640x480 window', 'RUN640': 'Quake II 640x480'}.get(m[2], {'QUAKE2': 'Quake II 320x240', 'SEVENZIP': '7-Zip', 'NBENCH': 'nbench', 'SUPERPI': 'Super PI'}.get(m[1], m[1])); k = 0
        m = re.search(r'(\d+) frames,?\s+([\d.]+) seconds:?\s+([\d.]+) fps', l)
        if m: k += 1; put('Windows', f'{g} run{k}, fps', float(m[3]))
        m = re.search(r'^Tot:\s+\d+\s+(\d+)\s+(\d+)', l)
        if m: put('Windows', '7-Zip, MIPS', float(m[2]))
        m = re.search(r'^(INTEGER|FLOATING-POINT) INDEX\s*: ([\d.]+)', l)
        if m and ('Windows', 'nbench ' + m[1].lower() + ' (old index)') not in D: put('Windows', 'nbench ' + m[1].lower() + ' (old index)', float(m[2]))
        m = re.search(r'digits\s+(\d+K)', l)
        if m: pk = m[1]; bad = False
        if 'box "ERROR"' in l: bad = True
        m = re.search(r'elapsed ([\d.]+) seconds', l)
        if m: put('Windows', f'Super PI {pk}, s', None if bad else float(m[1]), False)
    for m in re.finditer(r'ERA name=(\w+) ok=(\d) ms=(\d+) crc=(\w+)', rd(f'res64/{t}_era.txt')):
        put('SPEC95-like', f'{m[1]}, s', float(m[3]) / 1000, False)
        if m[2] != '1' or m[4] not in REF.get(m[1], m[4]): WRONG.append(f'{t}: {m[1]} ok={m[2]} checksum {m[4]}, right is {REF[m[1]]}')
    x = rd(f'res64/{t}_cg.txt'); m = re.findall(r'38[23] frames ([\d.]+) seconds', x)
    if m: put('Windows games', 'Half-Life Uplink timedemo (best of 4), s', min(map(float, m)), False)
    m = re.findall(r'tribes window \d: ([\d.]+) fps', x)
    if m: put('Windows games', 'Tribes (mean of 3), fps', sum(map(float, m)) / len(m))
    for m in re.finditer(r'^(\w+) speed: ([\d.]+) pixels', rd(f'res64/{t}_scroll.txt'), re.M): put('Windows games', f'{m[1]}, map scroll speed', float(m[2]))
    x = rd(f'res64/{t}_apps.txt'); T0 = {}
    for m in re.finditer(r'^\s*(\d+) s  (start|done) (\w+) (\w+)', x, re.M):
        if m[2] == 'start': T0[m[3], m[4]] = int(m[1])
        elif (m[3], m[4]) in T0 and m[3] in ('MPLAYER', 'XVID', 'PRIME95', 'VDUB'): put('Applications', {'MPLAYER': 'MPlayer: ' + ('three benchmarks' if m[4] == 'BENCH' else 'six decodings with checksums'), 'XVID': 'Xvid: all tests', 'PRIME95': 'Prime95: self-test and four LL tests', 'VDUB': 'VirtualDub: three filter chains'}[m[3]] + ', s (10 s steps)', float(int(m[1]) - T0[m[3], m[4]]), False)
    for b in re.split(r'^=== ', x, flags=re.M)[1:]:
        q = re.findall(r'elapsed ms (\d+)', b); nm = b.split(' ')[0]
        w = re.search(r'decode ms (\d+)', b)
        if w and nm == 'winamp': put('Applications', 'Winamp: 120 s of MP3 to WAV, s', int(w[1]) / 1000, False)
        if q and nm in ('lame', 'crafty', 'mpeg2dec'): put('Applications', {'lame': 'LAME: two encodings, one decoding', 'crafty': 'Crafty: benchmark', 'mpeg2dec': 'mpeg2dec: three decodings'}[nm] + ', s', sum(map(int, q)) / 1000, False)
    x = rd(f'res64/{t}_wg.json')
    if x:
        for g, r in json.loads(x).items():
            if g != 'uplink' and not (g == 'tribes' and ('Windows games', 'Tribes (mean of 3), fps') in D) and r['size'] and list(map(int, r['size'])) != [720, 400]: put('Windows games', f'{g}, fps', r['fps'])
    return D
T = sys.argv[1:]; A = {t: load(t) for t in T}; K = list(dict.fromkeys(k for t in T for k in A[t])); GR = ['StarCraft', 'Red Alert', 'Diablo', 'Windows games', 'DOS', 'Windows', 'SPEC95-like', 'Applications']; K.sort(key=lambda k: GR.index(k[0]))
print('| | ' + ' | '.join(T) + ' |' + ''.join(f' {t} : {T[0]} |' for t in T[1:])); print('|---' * (2 * len(T)) + '|'); G = collections.defaultdict(list); last = ''
f = lambda v: '–' if v is None else 'error' if v[0] is None else f'{v[0]:.1f}' if v[0] < 1000 else f'{v[0]:.0f}'
for k in K:
    if k[0] != last: print(f'| **{k[0]}** |' + ' |' * (2 * len(T) - 1)); last = k[0]
    l = f'| {k[1]} | ' + ' | '.join(f(A[t].get(k)) for t in T) + ' |'; r = A[T[0]].get(k)
    for t in T[1:]:
        q = A[t].get(k)
        if r and q and r[0] and q[0]: s = q[0] / r[0] if q[1] else r[0] / q[0]; G[t, k[0]].append(s); l += f' {100 * (s - 1):+.0f}% |'
        else: l += ' |'
    print(l)
for t in T[1:]: print(f'\n{t} against {T[0]}, geometric mean: ' + ', '.join(f'{g} {100 * (math.exp(sum(map(math.log, G[t, g])) / len(G[t, g])) - 1):+.0f}% ({len(G[t, g])})' for g in dict.fromkeys(k[0] for k in K) if G[t, g]))
if WRONG: print('\nWrong results: ' + '; '.join(WRONG))
