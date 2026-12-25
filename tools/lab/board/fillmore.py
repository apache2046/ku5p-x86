"""fillmore.py <tag> [name=value]...: the column of a version in docs/results-more.json, from its raw files: refbench.py (res64/<tag>_runl.txt), newgames.py (<tag>_ng.json, <tag>a_ng.json), diskab.py (in <tag>_qual.txt), unreal.py;
values read from a picture (MDK's own test) are given by hand: name=value (the beginning of the name). --show <tag>: only prints what the raw files of a version say"""
import os, labpath; labpath.cd('board')
import json, re, sys
rd = lambda f: open('res64/' + f, errors='replace').read() if os.path.exists('res64/' + f) else ''


def values(t):
    V = {}; x = rd(f'{t}_runl.txt'); n = lambda r, s=x: [float(v) for v in re.findall(r, s, re.M)]
    for k, L in (('Dhrystone', n(r'^VAX MIPS rating:\s+([\d.]+)')), ('Whetstone', n(r'^MWIPS\s+([\d.]+)\s+[\d.]+\s*$')), ('Linpack', n(r'^Average\s+([\d.]+)'))):
        for i, a in enumerate({'Dhrystone': ('1.1', '2.1'), 'Whetstone': ('单精度', '双精度'), 'Linpack': ('100×100',)}[k]):
            if len(L) > i: V[f'{k} {a}'] = L[i]
    L = n(r'Geometric Mean\s+([\d.]+)')
    if L: V['Livermore'] = L[-1]                                                     # (the last one is that of all loops)
    for kb, a in ((4, '4 KB'), (512, '512 KB'), (2048, '2 MB')):
        m = re.search(rf'^\s*\d+\s+{kb}\s+\d+\s+1\s+1\s+4\s+0\s+[\d.]+\s+[\d.]+\s+(\d+)', x, re.M)
        if m: V['读内存，' + a] = float(m[1])
    G = {}
    for s in ('', 'a', 'd', 'g', 'h'):                                               # (a: games_a.img; the others: games repeated later)
        if rd(f'{t}{s}_ng.json'): G.update({g: r for g, r in json.loads(rd(f'{t}{s}_ng.json'))['games'].items() if g not in G or (r.get('fps') or 0) > 1})
    for g, name in (('d2demo', '暗黑破坏神 2'), ('tr2', '古墓丽影 2'), ('bgdemo', '博德之门'), ('worms2', '百战天虫 2'), ('smac', '半人马座')):
        if G.get(g, {}).get('fps'): V[name] = G[g]['fps']
    m = re.search(r'mean ([\d.]+)', str(G.get('aoe2', {}).get('own')))
    if m: V['帝国时代 2'] = float(m[1])
    L = [float(v) for v in re.findall(r'Cycle #\d+: ([\d.]+) FPS', rd(f'{t}_unreal.txt'))]
    if L: V['Unreal'] = max(L)
    q = rd(f'{t}_qual.txt'); m = re.search(r"\{'[^}]*\}", q[q.find('diskab.py'):] if 'diskab.py' in q else '')
    if m: V['_disk'] = eval(m[0], {})
    return V


if __name__ == '__main__':
    if sys.argv[1] == '--show': print(json.dumps(values(sys.argv[2]), ensure_ascii=False, indent=1)); sys.exit()
    P = labpath.W + '/docs/results-more.json'; D = json.load(open(P)); V = values(sys.argv[1]); d = V.pop('_disk', None)
    if d: print('disk:', d)
    for a in sys.argv[2:]: k, v = a.rsplit('=', 1); V[k] = float(v)
    for k, v in V.items():
        h = [r for s in ('games', 'disk', 'ref') for r in D[s] if r['name'].startswith(k)]
        if len(h) != 1: print('no row for', k, v); continue
        h[0]['new'] = v; h[0]['tag'] = sys.argv[1]
    json.dump(D, open(P, 'w'), indent=1, ensure_ascii=False); [print(f"{r['name'][:44]:46s} {r['v64']}  {r['new']}") for s in ('games', 'disk', 'ref') for r in D[s]]
