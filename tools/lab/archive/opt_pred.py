#!/usr/bin/env python3
"""opt_pred.py - does the state after placement / phys_opt predict the routed result? Numbers from opt_runs.py (all runs that were routed to the end)"""
import statistics as st
# tag, period target, post-place WNS, post-physopt WNS, TNS, first complete routing WNS, TNS, best after closing rounds
R = [('s4', 6.25, -0.132, 0.017, 0.0, 0.024, 0.0, 0.024), ('s7', 6.25, -0.473, 0.019, 0.0, 0.0, 0.0, 0.0), ('s9', 6.25, -0.587, -0.057, -3.0, 0.026, 0.0, 0.026),
  ('s11', 6.25, -0.137, 0.018, 0.0, 0.044, 0.0, 0.044), ('s13', 6.25, -0.512, 0.0, 0.0, 0.033, 0.0, 0.033), ('s14', 6.25, -0.473, 0.0, 0.0, 0.013, 0.0, 0.013),
  ('s15', 6.25, -0.567, -0.078, -5.27, -0.087, -24.8, -0.087), ('s16', 6.25, -0.312, 0.004, 0.0, -0.035, -4.05, -0.013), ('s18', 6.25, -0.490, 0.0, 0.0, 0.017, 0.0, 0.017),
  ('s19', 6.0, -1.138, -0.201, -46.3, -0.228, -118.7, -0.134), ('s21', 6.25, -0.417, 0.0, 0.0, -0.130, -27.1, -0.004), ('s22', 6.0, -0.729, -0.278, -276.5, -0.247, -215.6, -0.247),
  ('s23', 6.0833, -0.515, -0.087, -10.85, -0.062, -15.0, -0.001), ('s24', 6.25, -0.486, -0.100, -11.03, -0.062, -8.05, -0.060), ('s25', 6.0833, -0.459, -0.058, -3.71, -0.094, -35.0, -0.047),
  ('s26', 6.0833, -0.383, -0.026, -0.37, 0.016, 0.0, 0.016), ('s27', 6.0, -0.259, -0.004, -0.018, -0.042, -3.0, 0.0), ('s28', 6.0833, -0.731, -0.230, -93.25, -0.138, -45.8, -0.031)]
def rank(v): s = sorted(range(len(v)), key=lambda i: v[i]); r = [0.0] * len(v); 
def spear(a, b):
  def rk(v):
    s = sorted(v); return [s.index(x) + (s.count(x) - 1) / 2 for x in v]
  x, y = rk(a), rk(b); mx, my = st.mean(x), st.mean(y)
  return sum((p - mx) * (q - my) for p, q in zip(x, y)) / (sum((p - mx) ** 2 for p in x) * sum((q - my) ** 2 for q in y)) ** 0.5
for name, i in (('post-place WNS', 2), ('post-phys_opt WNS', 3), ('post-phys_opt TNS', 4)):
  print('%-18s rank correlation with first routed WNS %.2f, with the final WNS %.2f' % (name, spear([r[i] for r in R], [r[5] for r in R]), spear([r[i] for r in R], [r[7] for r in R])))
good = [r for r in R if r[3] >= -0.03]; bad = [r for r in R if r[3] < -0.05]
print('phys_opt WNS >= -0.03: %d runs, routed %s, final %s' % (len(good), ' '.join('%+.3f' % r[5] for r in good), ' '.join('%+.3f' % r[7] for r in good)))
print('phys_opt WNS <  -0.05: %d runs, routed %s, final %s' % (len(bad), ' '.join('%+.3f' % r[5] for r in bad), ' '.join('%+.3f' % r[7] for r in bad)))
d = [r[5] - r[3] for r in R]; print('routing changes the WNS of phys_opt by mean %+.3f, min %+.3f, max %+.3f ns' % (st.mean(d), min(d), max(d)))
print('achieved period (target - first routed WNS):', ' '.join('%s %.3f' % (r[0], r[1] - r[5]) for r in R[-8:]))
print('achieved period after closing            :', ' '.join('%s %.3f' % (r[0], r[1] - r[7]) for r in R[-8:]))
same = [r[1] - r[5] for r in R if r[0] in ('s23', 's24', 's25')]; new = [r[1] - r[5] for r in R if r[0] in ('s26', 's27', 's28')]
print('same RTL s23/s24/s25: first routed period %s, spread %.3f ns; core RTL s26/s27/s28: %s, spread %.3f ns' % (['%.3f' % x for x in same], max(same) - min(same), ['%.3f' % x for x in new], max(new) - min(new)))
