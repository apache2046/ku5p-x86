#!/usr/bin/env python3
"""vdtrace.py <tree>[,<tree>] [windows|all] [think] [-v]: replays recorded frames of games in the Voodoo bench of the work trees (.build/wt/<tree>); one line a frame, checksums compared between the trees; -v: where the clocks go"""
import labpath
import concurrent.futures as cf, os, re, subprocess, sys
W = labpath.W + '/.build/'; T = W + 'lab/voodoo/trace/'; A = [a for a in sys.argv[1:] if a != '-v']; verbose = '-v' in sys.argv
trees = A[0].split(','); wins = A[1].split(',') if len(A) > 1 and A[1] != 'all' else ['ut_begin', 'ut_middle', 'ut_end', 'unreal_begin', 'unreal_middle', 'unreal_end']; think = A[2] if len(A) > 2 else '0'
def one(j):
    t, w = j; o = f'{W}lab/voodoo/replay/{t}'; os.makedirs(o, exist_ok=True); r = subprocess.run(['nice', '-n', '10', f'{W}wt/{t}/sim/tb_voodoo_bench', 'trace', T + w + '.vdt', f'{T}ref/{w}.tex', f'{o}/{w}' if think == '0' else '-', think], capture_output=True, text=True); return r.stdout + r.stderr[-500:] + (f'rc {r.returncode}' if r.returncode else '')
J = [(t, w) for w in wins for t in trees]
with cf.ThreadPoolExecutor(8) as x: R = dict(zip(J, x.map(one, J)))
bad = 0; S = {t: [0, 0, 0] for t in trees}
for w in wins:
    C = {}
    for t in trees:
        o = R[(t, w)]
        if verbose: print('=====', t, w); print(o)
        F = re.findall(r'frame (\d+): colour (\w+), depth (\w+), .*?: (\d+) clocks = ([\d.]+) ms, (\d+) triangles, (\d+) pixels .*?([\d.]+) pixels a clock', o); C[t] = [f[1:3] for f in F]
        for f in F: S[t][0] += float(f[4]); S[t][1] += int(f[6]); S[t][2] += 1; print(f'{t:6} {w} {f[0]}: {f[4]} ms, {f[5]} triangles, {f[6]} pixels, {f[7]} a clock, {f[1]} {f[2]}')
        if think != '0' or not F: print(t, w, o[-3000:] if not F and think == '0' else ' '.join(re.findall(r'\d+ frames, .*', o)))
    if len(trees) > 1 and len(set(map(str, C.values()))) != 1: bad += 1; print('   DIFFERENT PICTURES')
for t in trees:
    if S[t][2]: print(f'{t}: {S[t][0] / S[t][2]:.2f} ms a frame, {S[t][1] / S[t][0] / 1e5:.3f} pixels a clock')
sys.exit(bad != 0)
