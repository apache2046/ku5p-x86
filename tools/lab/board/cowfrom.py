"""cowfrom.py <image that failed> <image that ran before>: do the sectors written to the first one belong to the second one?"""
import struct, sys, collections
def cow(f): d = open(f[:-4] + '.cow', 'rb').read(); return {struct.unpack_from('<I', d, i)[0]: d[i + 4:i + 516] for i in range(0, len(d) // 516 * 516, 516)}
a, b = sys.argv[1:3]; A, B = cow(a), cow(b); fa, fb = open(a, 'rb'), open(b, 'rb')
def rd(f, O, s):
    if s in O: return O[s]
    f.seek(s * 512); return f.read(512)
def like(x, y): return sum(p == q for p, q in zip(x, y)) / 512
C = collections.Counter(); L = []
for s, x in sorted(A.items()):
    own, old = rd(fa, {}, s), rd(fb, B, s); k = 'as the image had it' if x == own else 'exactly the sector of the PC that ran before' if x == old else 'more like the PC before' if like(x, old) > like(x, own) + 0.02 else 'more like the image' if like(x, own) > like(x, old) + 0.02 else 'like neither'
    C[k] += 1; L.append((s, k, round(like(x, own), 2), round(like(x, old), 2)))
print(len(A), 'sectors:', dict(C)); part = {}
for s, k, p, q in L: part.setdefault('C' if s < 614400 else 'D', []).append((s, k, p, q))
for n, l in part.items(): print(n, l[:12], '...')
