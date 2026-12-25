#!/usr/bin/env python3
"""opt_rare.py tag... - loops I1 / I2 (issue): share of endpoints whose worst path starts at a condition of a rare operation; and which start registers dominate"""
import sys, os, re, collections
sys.path.insert(0, os.path.dirname(__file__))
from opt_paths import load, reg
from opt_loops import loop
RARE = re.compile(r'be:(iq_alu1\[(is_div|div_light)\]|rob_head_iq1_q|ex1_div_hold|exf1_ds_hold|fpu_ds_busy_q|muldiv_\w+|aux_hi_q|iq_fp1\[is_ds\]|fp\d_int_stall_q|fpu\d_stall_q)')
for t in sys.argv[1:]:
  D = load(t); w = D[0][0]
  for L in ('I1', 'I2'):
    q = [(a[0], reg(a[4]), reg(a[5])) for a in D if loop(a[4], a[5]).startswith(L) and a[0] <= w + 0.2]
    r = [x for x in q if RARE.match(x[1])]; o = [x for x in q if not RARE.match(x[1])]
    c = collections.Counter(x[1] for x in q)
    print('%s %s: %4d endpoints within 0.2 ns, best %s; %3d (%2.0f%%) start at a rare condition, best %s; without them best %s | %s' % (t, L, len(q), '%+.3f' % min(x[0] for x in q) if q else '-', len(r), 100 * len(r) / max(1, len(q)),
      '%+.3f' % min(x[0] for x in r) if r else '-', '%+.3f' % min(x[0] for x in o) if o else '-', ', '.join('%s %d' % (k.replace('be:', ''), v) for k, v in c.most_common(7))))
