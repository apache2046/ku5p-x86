"""mshr.py <raw file of missprof.py>...: load misses that are reported again for the same line within 150 clocks: the load missed under another miss and had to wait; how often, how long"""
import sys
for f in sys.argv[1:]:
    D = [l.split() for l in open(f) if l.startswith('DM')]; D = [(int(a), int(b, 16), int(c, 16) >> 5) for _, a, b, c in D]
    if not D: continue
    last = {}; n = 0; w = []; first = 0; real = 0
    for c, pc, L in D:
        if L in last and c - last[L][0] < 150: last[L][1] += 1; w.append(c - last[L][0]) if last[L][1] == 1 else None; last[L][0] = c if last[L][1] > 1 else last[L][0]
        else: last[L] = [c, 0]; first += 1
    span = D[-1][0] - D[0][0]; w.sort(); q = lambda p: w[int(len(w) * p)] if w else 0
    print(f"{f.split('/')[-1]:34s} {span} clocks, {first} lines missed, {len(w)} of them ({100 * len(w) / first:.0f}%) reported again: wait median {q(.5)}, 75% {q(.75)}, 90% {q(.9)}, sum {sum(w)} clocks = {100 * sum(w) / span:.1f}% of the time; above 6 clocks: {100 * sum(x - 6 for x in w if x > 6) / span:.1f}%")
