"""missana.py <raw file of missprof.py>...: patterns of the misses: same line again, next line, constant stride for a program counter; top program counters; fetch misses that follow the line before; clocks per fetch miss"""
import collections, sys
for f in sys.argv[1:]:
    D, I, IT = [], [], []; st = None
    for l in open(f):
        p = l.split()
        if p[0] == 'DM': D.append((int(p[1]), int(p[2], 16), int(p[3], 16)))
        elif p[0] == 'IM': I.append((int(p[1]), int(p[2], 16) >> 5)); st = int(p[1])
        elif p[0] == 'IE' and st is not None: IT.append(int(p[1]) - st); st = None
    n = len(D); last = {}; stride = {}; C = collections.Counter(); P = collections.Counter(); PS = collections.defaultdict(collections.Counter); recent = collections.OrderedDict(); prev = [None] * 8
    for c, pc, a in D:
        L = a >> 5; k = 'other'
        if any(L == q + 1 for q in prev if q is not None): k = 'next line of one of the last 8 misses'
        elif any(L == q - 1 for q in prev if q is not None): k = 'line before one of the last 8 misses'
        elif pc in last and pc in stride and a - last[pc] == stride[pc] and stride[pc] != 0: k = 'same stride for this instruction as last time'
        elif L in recent: k = 'line that missed before (it has been replaced since)'
        C[k] += 1; P[pc] += 1; PS[pc][k] += 1
        if pc in last: stride[pc] = a - last[pc]
        last[pc] = a; recent[L] = 1; prev = prev[1:] + [L]
    print(f.split('/')[-1], n, 'load misses,', len({a >> 5 for _, _, a in D}), 'different lines,', len({a >> 12 for _, _, a in D}), 'pages'); [print(f'   {100 * v / n:5.1f}%  {k}') for k, v in C.most_common()]
    print('   top instructions:', ', '.join(f'{pc:x} {100 * v / n:.1f}% ({PS[pc].most_common(1)[0][0][:14]})' for pc, v in P.most_common(16))); print(f'   the 50 most frequent instructions: {100 * sum(v for _, v in P.most_common(50)) / n:.0f}% of the misses')
    sets = collections.Counter((a >> 5) & 1023 for _, _, a in D); print(f'   busiest 5% of the sets: {100 * sum(v for _, v in sets.most_common(51)) / n:.0f}% of the misses')
    m = len(I); s = sum(I[i][1] == I[i - 1][1] + 1 for i in range(1, m)); s2 = sum(I[i][1] in (I[i - 1][1] + 1, I[i - 1][1] + 2) for i in range(1, m)); seen = set(); rep = 0
    for _, L in I: rep += L in seen; seen.add(L)
    print(f'   {m} fetch misses: {100 * s / max(1, m):.0f}% the line after the last one, {100 * s2 / max(1, m):.0f}% within two, {100 * rep / max(1, m):.0f}% missed before; clocks each: mean {sum(IT) / max(1, len(IT)):.1f}, median {sorted(IT)[len(IT) // 2] if IT else 0}')
