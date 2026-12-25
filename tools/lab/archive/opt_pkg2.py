#!/usr/bin/env python3
"""opt_pkg2.py tag... - how many critical endpoints each proposed change removes (each endpoint counted once, in this order), and what is left. X: same clocks, no area; Y: a rare operation or a device takes one clock more; Z: restructured, same clocks"""
import re, sys, os, collections
sys.path.insert(0, os.path.dirname(__file__))
from opt_paths import load, reg, PER
from opt_loops import loop
from opt_pins import kind
m = re.match; se = re.search
P = [  # name, test(start family, end family, loop, pin kind, start pin, end pin)
 ('X1 DDR bridge: address / data always loaded',   lambda s, e, l, k, S, E: m(r'ddr4_bridge:(pend_wdata|pend_addr|wf_addr|rf_req_addr)', e)),
 ('X2 vid_afifo: free entry always written',       lambda s, e, l, k, S, E: se(r'u_vid_mem/u_\wq/mem_reg.*/WE$', E)),
 ('X3 L1I: snoop compare from flip-flops',         lambda s, e, l, k, S, E: se(r'u_l1i/u_tag\d/mem_reg_bram_0/CLKARDCLK', S)),
 ('X4 uc_b_* enable without uc_bpu_override',      lambda s, e, l, k, S, E: s.startswith('bpu') and m(r'fe:uc_b_', e)),
 ('X5 orig_pc without reset by d2_redirect',       lambda s, e, l, k, S, E: 'd1_pfx_acc_q[orig_pc]' in e and s.startswith('bpu')),
 ('X6 ret_q payload, dbg_ret_insn_pc: no reset',   lambda s, e, l, k, S, E: k == 'R/S' and m(r'be:(ret_q\[(?!valid)|dbg_ret|ret_rep)', e)),
 ('X7 store shadow, st_s1 / pf_s1 always loaded',  lambda s, e, l, k, S, E: k == 'CE' and se(r'lsu:(last_st_wdata|mb_accum|mb_word_addr|mb_hi)|l1d:(st_s1_|pf_s1_)', e)),
 ('X8 warm reset through a flip-flop',             lambda s, e, l, k, S, E: 'warm_rst' in s or 'init_cnt' in s),
 ('Y1 divide overflow checked a state later',      lambda s, e, l, k, S, E: e.startswith('muldiv:fast_div_wb')),
 ('Y2 transcendental unit: one clock more',        lambda s, e, l, k, S, E: 'fpu.trans' in e and 'fpu.trans' in s),
 ('Y3 S3 engine, video memory, mixer: a stage',    lambda s, e, l, k, S, E: l.startswith('P1')),
 ('Z1 direction (d_cond_taken) selects last',      lambda s, e, l, k, S, E: l.startswith('A2')),
 ('Z2 index XOR made per way, way selects last',   lambda s, e, l, k, S, E: l.startswith('A1')),
 ('Z3 L1I miss: set read again (f1_stale)',        lambda s, e, l, k, S, E: l.startswith('A3')),
 ('Z4 predecode bits in the L1I arrays',           lambda s, e, l, k, S, E: l.startswith('B ') and se(r'pfx_any|is_0f|mrm|ibuf_pa|ibuf_0f', e)),
 ('Z5 retire: flags of the head entries in FFs',   lambda s, e, l, k, S, E: l.startswith('K ')),
 ('Z6 load / store compare by a match matrix',     lambda s, e, l, k, S, E: se(r's1_sq_hit|s1_last_hit|s1_sq_dlo|s1_last_dlo', e)),
]
if __name__ == '__main__':
  tags = sys.argv[1:]; depths = (0.05, 0.1, 0.2); C = {}
  print('%-46s' % 'change' + ''.join('| %-20s' % (t + ' <.05 <.1 <.2') for t in tags))
  for t in tags:
    D = load(t); w = D[0][0]; c = collections.defaultdict(lambda: [0, 0, 0]); b = {}; rest = []
    for a in D:
      s, e = reg(a[4]), reg(a[5]); l = loop(a[4], a[5]); k = kind(a[5])
      for n, f in P:
        if f(s, e, l, k, a[4], a[5]): break
      else: n = 'left'; rest.append((a[0] - w, l))
      b[n] = min(b.get(n, 9), a[0])
      for i, d in enumerate(depths):
        if a[0] <= w + d: c[n][i] += 1
    C[t] = (c, rest, b)
  for n, _ in P + [('left', None)]:
    print('%-46s' % n + ''.join('| %4d %4d %4d %6s ' % (*C[t][0][n], '%+.3f' % C[t][2][n] if n in C[t][2] else '-') for t in tags))
  for g in ('X', 'Y', 'Z', 'left'):
    print('%-46s' % ('share of ' + g) + ''.join('| ' + ' '.join('%3.0f%%' % (100 * sum(v[i] for n, v in C[t][0].items() if n[0] == g[0]) / max(1, sum(v[i] for v in C[t][0].values()))) for i in range(3)) + '        ' for t in tags))
  print('all endpoints' + ' ' * 33 + ''.join('| %4d %4d %4d        ' % tuple(sum(v[i] for v in C[t][0].values()) for i in range(3)) for t in tags))
  for t in tags:
    print('  left', t, '<0.1:', ', '.join('%s %d' % (k.split('  ')[0][:24], v) for k, v in collections.Counter(l for d, l in C[t][1] if d <= 0.1).most_common(8)))
