#!/usr/bin/env python3
"""test_voodoo_random.py [--seeds a:n] [--tb <bench>] [--make]: random operations on the Voodoo (sim/tb_voodoo_bench.cpp: every kind of state, runs of overlapping triangles, fills, pixels of the host, texels, tables): the
whole memory, the pixel counters and what the host read must be those of tests/voodoo_random.json. The answers there come from zSST as it first ran on the board, before any change for speed (two inputs that it left
undefined set to 0, the order of the host's pixels behind a triangle put right, and the common edge of two triangles given to one of them: branch agent/voodoo-reference); --make writes them anew with the given bench. Also: the order of what directly
follows a triangle ('order'); nets of triangles, every pixel once ('mesh'); triangles that push each other out of the read caches, overlapping and one by one ('evict'); fast fills of every kind of rectangle, also of nothing, against a
model ('clear'). And its speed (test_speed.py voodoo)."""
import argparse, concurrent.futures as cf, json, os, re, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); G = R + '/tests/voodoo_random.json'
def build_list():
    """the files of the card that fpga/build_ku5p_pc.tcl reads are those that there are (a new one was once left out: the simulation did not notice, the synthesis stopped)"""
    listed = set(re.findall(r'/soc/(vendor/zsst/\S+\.sv)', open(R + '/fpga/build_ku5p_pc.tcl').read())); there = {os.path.relpath(os.path.join(d, f), R + '/soc') for d, _, F in os.walk(R + '/soc/vendor/zsst') for f in F if f.endswith('.sv')}
    return sorted(listed ^ there)
def one(tb, seed, n, lim=600):
    try: r = subprocess.run([tb, 'random', str(seed), str(n)], capture_output=True, text=True, timeout=lim)
    except subprocess.TimeoutExpired: return 'time is up'
    return re.sub(r', \d+ triangles, \d+ pixels', '', ' '.join(r.stdout.split())) + (f' exit {r.returncode}' if r.returncode else '')
if __name__ == '__main__':
    ap = argparse.ArgumentParser(); ap.add_argument('--seeds', default='1:24'); ap.add_argument('--tb', default=R + '/sim/tb_voodoo_bench'); ap.add_argument('--make', action='store_true'); ap.add_argument('--jobs', type=int, default=6); a = ap.parse_args(); s0, k = map(int, a.seeds.split(':')); N = 150
    if a.tb == R + '/sim/tb_voodoo_bench':
        r = subprocess.run([sys.executable, '-B', R + '/sim/voodoo_bench.py', 'build'], capture_output=True, text=True)
        if r.returncode: sys.exit(r.stdout[-2000:] + r.stderr[-2000:])
    with cf.ThreadPoolExecutor(a.jobs) as x: V = dict(zip(range(s0, s0 + k), x.map(lambda s: one(a.tb, s, N), range(s0, s0 + k))))
    if a.make: json.dump({'operations': N, 'answers': {str(s): v for s, v in V.items()}}, open(G, 'w'), indent=0); print(len(V), 'answers written'); sys.exit()
    J = json.load(open(G)); bad = 0
    for s, v in V.items():
        if v != J['answers'][str(s)]: bad += 1; print('seed', s, 'differs:', v[-230:], '\n   expected', J['answers'][str(s)][-230:]) if bad < 4 else 0
    if L := build_list(): bad += 1; print('not in both the build list and the directory:', *L)
    o = subprocess.run([a.tb, 'order'], capture_output=True, text=True, timeout=600); print(o.stdout.strip()[-600:]); e = subprocess.run([a.tb, 'mesh'], capture_output=True, text=True, timeout=600); print(e.stdout.strip()[-600:]); o.returncode |= e.returncode; e = subprocess.run([a.tb, 'evict'], capture_output=True, text=True, timeout=600); print((e.stdout + e.stderr).strip()[-600:]); o.returncode |= e.returncode; e = subprocess.run([a.tb, 'clear'], capture_output=True, text=True, timeout=600); print((e.stdout + e.stderr).strip()[-600:]); o.returncode |= e.returncode
    if a.tb == R + '/sim/tb_voodoo_bench': e = subprocess.run([sys.executable, '-B', R + '/sim/test_speed.py', 'voodoo', '--jobs', str(a.jobs)], capture_output=True, text=True, timeout=600); print((e.stdout + e.stderr).strip()[-900:]); o.returncode |= e.returncode
    print(f'{"FAIL" if bad or o.returncode else "PASS"}: {k - bad} of {k} programs of random operations right'); sys.exit(bool(bad or o.returncode))
