"""mkresults.py <tag>: the tables of docs/RESULTS.md: v6.4 and s23d from docs/results-v64-s23d.json (their raw files were lost when the computer was restarted on 24 December; the numbers are those of the document made from them),
the new version from its raw files (report.py). Prints markdown; what has no value in the new version stays '–'"""
import os, labpath; labpath.cd('board')
import json, math, re, sys
sys.argv, tag = [sys.argv[0], 'v64', sys.argv[1]], sys.argv[1]
import contextlib, io
with contextlib.redirect_stdout(io.StringIO()): import report
F = labpath.W + '/docs/results-v64-s23d.json'
K = {'BOTA 大战回放，16 倍速播完（秒）': ('StarCraft', 'BOTA replay x16, s'), 'LONG 后期回放，16 倍速播完（秒）': ('StarCraft', 'LONG replay x16, s'), '200 对 200 开战前 5 秒（fps，3 次平均）': ('StarCraft', '200 v 200, first 5 s, fps'),
     '200 对 200 前 20 秒（fps，3 次平均）': ('StarCraft', '200 v 200, first 20 s, fps'), '大战地图（fps）': ('Red Alert', 'battle, fps'), '演示 4,853 帧（秒）': ('Diablo', 'timedemo, s'), 'Tribes，3 个窗口平均（fps）': ('Windows games', 'Tribes (mean of 3), fps'),
     '半条命 Uplink 演示，4 遍取最好（秒）': ('Windows games', 'Half-Life Uplink timedemo (best of 4), s'),
     '英雄无敌 3（不同画面/秒）': ('Windows games', 'heroes3, fps'), '凯撒大帝 3（不同画面/秒）': ('Windows games', 'caesar3, fps'), '主题医院（不同画面/秒）': ('Windows games', 'thosp, fps'), 'Outpost 2（不同画面/秒）': ('Windows games', 'outpost2, fps'),
     'Need for Speed（不同画面/秒）': ('Windows games', 'nfs1, fps'), '怪物卡车 MTM（fps）': ('Windows games', 'mtm, fps'), 'Outpost 2 地图滚动速度（小地图像素/秒）': ('Windows games', 'outpost2, map scroll speed'), '凯撒大帝 3 地图滚动速度（小地图像素/秒）': ('Windows games', 'caesar3, map scroll speed'),
     'nbench 整数（旧指数）': ('Windows', 'nbench integer (old index)'), 'nbench 浮点（旧指数）': ('Windows', 'nbench floating-point (old index)'), 'Winamp 解码 120 秒 MP3（秒）': ('Applications', 'Winamp: 120 s of MP3 to WAV, s'),
     'mpeg2dec 三次解码（秒）': ('Applications', 'mpeg2dec: three decodings, s'), 'LAME 两次编码、一次解码（秒）': ('Applications', 'LAME: two encodings, one decoding, s'), 'Crafty 国际象棋基准（秒）': ('Applications', 'Crafty: benchmark, s')}
def parse():
    """the table of the document as it was for s23d -> json"""
    t = open(labpath.W + '/docs/RESULTS.md').read(); i = t.index('| | 原版 v6.4 | s23d | 提高 |'); G = None; R = []
    for l in t[i:].split('\n')[2:]:
        if not l.startswith('|'): break
        c = [x.strip() for x in l.strip('|').split('|')]
        if c[0].startswith('**'): G = c[0].strip('*'); continue
        n = lambda x: None if x in ('–', '') else x if '报错' in x else float(x); R.append(dict(group=G, name=c[0], v64=n(c[1]), s23d=n(c[2]), lower='秒' in c[0].split('（')[-1] and '/秒' not in c[0] or c[0].endswith(', s') or '（秒）' in c[0]))
    json.dump(R, open(F, 'w'), indent=1, ensure_ascii=False); return R
def merged(*T):
    """the results of several runs of one version: the first that has a value counts"""
    D = {}
    for x in T:
        for k, v in report.load(x).items():
            if v[0] or k not in D and x == T[-1]: D.setdefault(k, v)
    return D
R = json.load(open(F)) if os.path.exists(F) else parse(); N = merged(tag, tag + 'b', tag + 'c'); low = {k[1]: k for k in N}
def key(r):
    if r['name'] in K: return K[r['name']]
    n = r['name'].replace('640×480 窗口', '640x480 window')
    if n in low: return low[n]
    p = {'MPlayer 三项': 'MPlayer: three', 'MPlayer 六次': 'MPlayer: six', 'Xvid 全部': 'Xvid: all', 'Prime95': 'Prime95', 'VirtualDub': 'VirtualDub'}
    for a, b in p.items():
        if r['name'].startswith(a): return next((k for k in N if k[1].startswith(b)), None)
# the Windows games were installed again on 25 December (the image of the 23rd was lost, the settings of some games differ): only measurements with the new image are compared: v64n, s23dn (and v64n2, s23dn2: repeated games)
for c, T in (('v64', ('v64n', 'v64n2')), ('s23d', ('s23dn', 's23dn2'))):
    X = merged(*T); X.pop(('Windows games', 'caesar3, fps'), None) if c == 'v64' else None          # (looked at the picture: the map had reached its corner and stood still)
    for r in R:
        if r['group'] == 'Windows 游戏': q = X.get(key(r)); r[c] = q[0] if q and q[0] else None
WRONG64 = {'hydro2d, s': '校验和 EA20F5E6，应为 6729CD98', 'tomcatv, s': '937A8749，应为 DFD71B4E，s31 起 567D1C8F'}          # v6.4 computed these two wrongly (docs/WIN98-NOTES.md 4.2e): its times are shown but not compared
f = lambda v: '–' if v is None else v if isinstance(v, str) else f'{v:.1f}'; G = {}; ONE = {}; last = None
print(f'| | 原版 v6.4 | s23d | {tag} | {tag} 比 v6.4 | {tag} 比 s23d |\n|---|---|---|---|---|---|')
for r in R:
    if r['group'] != last: print(f"| **{r['group']}** | | | | | |"); last = r['group']
    q = N.get(key(r)); v = q[0] if q else None; P = []
    for j, o in ((1, r['v64']), (2, r['s23d'])):
        if j == 1 and r['name'] in WRONG64: P.append('不计')
        elif v and isinstance(o, float): s = o / v if r['lower'] else v / o; P.append(f'{100 * (s - 1):+.0f}%'); G.setdefault((j, r['group']), []).append(s); ONE[j, r['name']] = s
        else: P.append('')
    print(f"| {r['name']} | {f(r['v64'])} | {f(r['s23d'])} | {f(v)} | {P[0]} | {P[1]} |")
for i, n in ((1, 'v6.4'), (2, 's23d')): print(f'\n比 {n}（几何平均，括号里是项数）：' + '，'.join(f'{g} {100 * (math.exp(sum(map(math.log, x)) / len(x)) - 1):+.0f}% ({len(x)})' for (j, g), x in G.items() if j == i))
gm = lambda x: f'{100 * (math.exp(sum(map(math.log, x)) / len(x)) - 1):+.0f}% ({len(x)})'
print('\n比 v6.4，两组的另一种算法：Windows 游戏里不受自身定时器限制的半条命、Tribes、怪物卡车 ' + gm([s for (j, n), s in ONE.items() if j == 1 and n.startswith(('半条命', 'Tribes', '怪物卡车'))]) + '；应用程序去掉计时只有 10 秒一档的 MPlayer 三项基准 ' + gm([s for (j, n), s in ONE.items() if j == 1 and next(r['group'] for r in R if r['name'] == n) == '应用程序' and not n.startswith('MPlayer 三项')]))
print('\n算错的结果：原版 v6.4 的 ' + '、'.join(f'{n[:-3]}（{w}）' for n, w in WRONG64.items()) + '；这两项不计入比 v6.4 的平均' + ''.join('；' + x for x in report.WRONG))
print('\n没有对上的原始结果：', [k for k in N if k not in [key(r) for r in R]])
