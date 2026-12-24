"""colorshd.py [again] [hold=1200]: COLORS on the board against what a monitor must get, bit by bit: every dot of every mode; how many are exact, and the error of each colour"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time, numpy as np
W = labpath.W + '/'; HOLD = next((int(a[5:]) for a in sys.argv if a.startswith('hold=')), 1200); O = W + '.build/lab/hdmi/colors.rgb'
if 'again' not in sys.argv:
    import run
    from bd import B
    b = B(); b.key('Escape', delay=2); p = subprocess.Popen([W + '.build/bin/uvcrgb', 'rec', O, str(14 + 8 * (HOLD + 100) // 1000)]); run.start(f'd:\\colors {HOLD} d:\\colors.txt', b); p.wait(); time.sleep(1); print(b.snap('q5.png')); subprocess.run([sys.executable, '-B', 'gfile.py', 'COLORS.TXT', '--to', 'resapps'], capture_output=True)
M = [(int(a), int(b), int(c), int(g, 16)) for a, b, c, g in re.findall(r'^(\d+)x(\d+)x(\d+): green mask (\w+)', open('resapps/COLORS.TXT').read(), re.M)]; print(len(M), 'modes')
def want(w, h, b, gm):
    y, x = np.mgrid[0:h, 0:w]
    if b == 8: i = (x + 3 * y) & 255; v = (i & 63) << 2 | (i & 63) >> 4; g = i >> 6; p = np.stack([np.where((g == 0) | (g == 3), v, 0), np.where((g == 1) | (g == 3), v, 0), np.where((g == 2) | (g == 3), v, 0)], -1)
    elif b == 16:
        v = (x * 257 + y * 4093) & 0xffff; e5 = lambda a: a << 3 | a >> 2
        p = np.stack([e5(v >> 11), (v >> 5 & 63) << 2 | (v >> 9 & 3), e5(v & 31)], -1) if gm == 0x7e0 else np.stack([e5(v >> 10 & 31), e5(v >> 5 & 31), e5(v & 31)], -1)
    else: p = np.stack([x & 255, (x + y) & 255, (y * 3 + (x >> 2)) & 255], -1)
    z = 1
    if w == 320: p = p.repeat(2, 0).repeat(2, 1)
    if h > 720: p = p[[r for r in range(h) if r % 16 != 15]]
    return p
T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]; bad = 0; S = [i for i in range(n) if k[i + 1] - k[i] >= 30]
for w, h, b, gm in M:
    e = want(w, h, b, gm); H, W_ = e.shape[:2]; y, x = (720 - H) // 2, (1280 - W_) // 2; best = None
    for i in S:
        q = np.asarray(a[i])[y:y + H, x:x + W_].astype(int); d = np.abs(q - e); s = float((d.max(2) == 0).mean()); m = d.max((0, 1)).tolist(); near = float((d.max(2) <= 8).mean())
        if best is None or near > best[0]: best = (near, s, m, i)
    if best is None: print(f'{w}x{h}x{b}: no picture of this mode was recorded  <--'); bad += 1; continue
    ok = best[1] == 1.0; bad += not ok; print(f'{w}x{h}x{b}: {100 * best[1]:.2f} % of the dots exact, largest error red {best[2][0]}, green {best[2][1]}, blue {best[2][2]} (of 255), within 8: {100 * best[0]:.1f} %', '' if ok else '  <--')
print('ALL EXACT' if not bad else f'{bad} modes not exact')
