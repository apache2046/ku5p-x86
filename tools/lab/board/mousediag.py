"""mousediag.py [n] [seed]: like the first part of mousechk.py, but every move is written down: where to, where the cursor is after it has come to rest, how the error changes, and the counters of the link; then 5 s without any input: does the cursor stay?"""
import os, labpath; labpath.cd('board')
import json, random, sys, time, urllib.request
sys.path.insert(0, '.')
from bd import B
b = B(); N = int(sys.argv[1]) if len(sys.argv) > 1 else 60; r = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
st = lambda: json.loads(urllib.request.urlopen(b.u + '/state', timeout=5).read())
def rest(t=0.12):
    """the position once it has not changed for t seconds"""
    a = st(); q = (a['cx'], a['cy']); t0 = t1 = time.time()
    while time.time() - t1 < t and time.time() - t0 < 2:
        a = st(); n = (a['cx'], a['cy'])
        if n != q: q = n; t1 = time.time()
    return q, a
s = st(); W, H = s['w'], s['h']; print('state', s)
q0 = rest()[0]; time.sleep(3); q1 = rest()[0]; print('3 s without input:', q0, '->', q1)
b.move(W // 2, H // 2); q, a = rest(0.5); ox, oy = q[0] - W // 2, q[1] - H // 2; print('origin', (ox, oy)); last = (0, 0); bad = 0; seen = {}
for i in range(N):
    x, y = r.randrange(4, W - 20), r.randrange(4, H - 20); b.move(x, y); q, a = rest(); e = (q[0] - ox - x, q[1] - oy - y); seen[e] = seen.get(e, 0) + 1; bad += e != (0, 0)
    if e != last: print(f'{i:4d} to {(x, y)}: error {last} -> {e}', {k: a[k] for k in a if k not in ('w', 'h', 'cx', 'cy')})
    last = e
print(f'{bad} of {N} wrong; errors', sorted(seen.items(), key=lambda v: -v[1])[:12]); print('state', st())
