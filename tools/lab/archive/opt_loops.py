#!/usr/bin/env python3
"""opt_loops.py [-v] tag... - endpoints of route_paths.rpt sorted into functional loops; counts at 0.05/0.1/0.2/0.3 ns behind the worst path"""
import re, sys, os, collections, statistics as st
sys.path.insert(0, os.path.dirname(__file__))
from opt_paths import load, reg, mod, PER
from opt_pins import kind
def loop(s, e):
  S, E = mod(s), mod(e); rs, re_ = reg(s), reg(e)
  if 'warm_rst' in rs or 'init_cnt' in rs: return 'R  reset net'
  per = ('s3', 'vid_mem', 'sound', 'mixer', 'ide', 'hdmi_av', 'rtc', 'pit', 'dma', 'ps2', 'fdc', 'udp_client', 'pic', 'soc.top', 'pcf8563', 'lfb_rbuf')
  if S in per or E in per:
    return 'P2 core <-> devices' if (S not in per or E not in per) else 'P1 inside devices'
  if S == 'l2' or E == 'l2' or E == 'ddr4_bridge' or S == 'ddr4_bridge': return 'M  L2 / DDR bridge'
  if S.startswith('fpu') and E.startswith('fpu'): return 'F  FPU inside'
  if S == 'sys' or E == 'sys': return 'S  system unit'
  if S == 'mmu' and E == 'mmu': return 'T  page walk / TLB inside'
  fe = lambda m: m == 'fe' or m.startswith('fe.') or m == 'bpu' or m == 'l1i'
  if fe(S) and fe(E):
    nxt = ('f1_pc', 'f1_set', 'uc_f2', 'uc_mode', 'f1_came', 'uc_b_', 'uc_c_', 'd1_pfx', 'ibuf_pc', 'ibuf_cnt', 'ibuf_has', 'cm_', 'fb_cnt', 'fb_head', 'fb_tail', 'f2_meta', 'd2_', 'd3_')
    if S == 'fe.uc' and E == 'bpu': return 'A1 uop cache tags -> predictor address'
    if S == 'bpu': return 'A2 predictor tables -> redirect of the fetch'
    if S == 'l1i' and (E in ('fe.uc', 'bpu') or re.search(r'f1_pc|f1_set|f2_meta|uc_f2', re_)): return 'A3 L1I tags -> next address'
    if S == 'l1i': return 'B  L1I tags -> line -> align -> predecode'
    if S == 'fe.uc': return 'A4 uop cache tags -> next set / data address'
    if re.search(r'f1_pc|f1_set|uc_f2|uc_mode|redirect', rs) or E in ('fe.uc', 'bpu'): return 'A5 f1_pc, FFs -> next address'
    return 'C  length decode, shift, decode (DEC path)'
  if fe(E): return 'A6 back end -> fetch (redirect)'
  if fe(S) and E.startswith(('be', 'lsu')): return 'D  rename / dispatch'
  if S.startswith('l1d') and E in ('lsu', 'l1d'): return 'H1 L1D tags -> load data'
  if S.startswith('l1d') and E.startswith('be'): return 'H2 L1D tags -> wakeup'
  if S == 'lsu' and re.search(r'sq_head|sq\[|st_split|dev_st', rs): return 'J  store drain (sq_head)'
  if S == 'lsu' and re.search(r's1_sq_hit|s1_last_hit|s1_sq_dlo|s1_last_dlo|s1_|mmio_ld|mb_', re_) or (S == 'lsu' and E in ('l1d', 'mmu')): return 'G  load pick -> store compare / L1D address'
  if S == 'lsu' and E.startswith('be'): return 'H3 LSU -> wakeup / issue'
  if S == 'lsu': return 'G2 LSU other'
  if S.startswith('be') and re.search(r'^be:(iq_fp\d\[valid\]|iq_\w+\[valid\]|rob_cnt|.*free)', rs) and (E == 'lsu' or 'ckpt' in re_ or 'rat' in re_ or 'rob_b' in e or 'iqp_' in e or 'tail' in re_): return 'D  rename / dispatch'
  if S.startswith('be') and E == 'lsu' : return 'E  AGU + TLB -> LQ/SQ'
  if S.startswith('be') and E in ('l1d', 'mmu'): return 'E  AGU + TLB -> LQ/SQ'
  if S.startswith('be') and E.startswith('fpu'): return 'F2 back end -> FPU'
  if S.startswith('fpu'): return 'F3 FPU -> back end'
  if S.startswith('be') and E == 'muldiv' or S == 'muldiv': return 'X  mul/div write-back'
  if S.startswith('be') and E.startswith('be'):
    if re.search(r'rob_head|rob_valid|rob_done|rob_last|rob_if|scan_|ret_q|arch_|flush_rng|rob_cnt|ret\b|aret|rep_trk', rs) and not re.search(r'ex\d_q|exm_|exf', re_): return 'K  retire / exceptions'
    if re.search(r'be:(iq_|u_age|int_spec|flg_spec|cf_spec|rob_head_iq|fp\d_int|exf1_ds|fpu_ds|ld_s|ex\w*_rob)', rs) and re.search(r'ex\d_q|exm_|exf\d', re_): return 'I1 select -> operands (issue to EX)'
    if re.search(r'iq_\w+\[(rdy|spec|g\d|cnt|valid)', re_) or re.search(r'spec_ready', re_): return 'I2 select -> wakeup'
    if re.search(r'be:(ex\d_q|wb\d|exm_)', rs): return 'E2 execute, bypass, branch resolve'
    if re.search(r'ex\d_q|exm_|exf\d', re_): return 'I1 select -> operands (issue to EX)'
    if re.search(r'rob_|scan_|ret_|dbg_', re_): return 'K  retire / exceptions'
    return 'D  rename / dispatch' if re.search(r'rat|ckpt|rob_b|iqp_|free', re_) else 'Z  back end other'
  return 'Z  other'
if __name__ == '__main__':
  v = '-v' in sys.argv; tags = [t for t in sys.argv[1:] if t != '-v']
  G = {t: collections.defaultdict(list) for t in tags}; W = {}
  for t in tags:
    D = load(t); W[t] = D[0][0]
    for a in D: G[t][loop(a[4], a[5])].append(a)
    print('%s: period %.3f, WNS %+.3f, list to %+.3f' % (t, PER[t], W[t], D[-1][0]))
  keys = sorted({k for t in tags for k in G[t]})
  print('%-45s' % 'loop' + ''.join('| %-33s' % (t + '  <.05 <.1 <.2 <.3  best  worst') for t in tags))
  for k in keys:
    s = '%-45s' % k[:45]
    for t in tags:
      q = G[t].get(k, []); n = [sum(1 for a in q if a[0] <= W[t] + d) for d in (.05, .1, .2, .3)]
      s += '| ' + ('%5d %4d %4d %4d  %+.3f     ' % (*n, min(a[0] for a in q)) if q else ' ' * 33)
    print(s)
  print()
  print('%-45s %6s %6s %6s %6s %6s %7s' % ('shape (all runs, within 0.2 ns)', 'levels', 'logic', 'net', 'other', 'net %', 'CE/R %'))
  for k in keys:
    q = [(a, t) for t in tags for a in G[t].get(k, []) if a[0] <= W[t] + 0.2]
    if len(q) < 4: continue
    m = lambda f: st.mean(f(a, t) for a, t in q)
    print('%-45s %6.1f %6.2f %6.2f %6.2f %6.0f %7.0f   (%d endpoints)' % (k[:45], m(lambda a, t: a[1]), m(lambda a, t: a[2]), m(lambda a, t: a[3]), m(lambda a, t: PER[t] - a[0] - a[2] - a[3]), 100 * m(lambda a, t: a[3] / (a[2] + a[3])), 100 * m(lambda a, t: kind(a[5]) in ('CE', 'R/S')), len(q)))
    if v:
      c = collections.Counter((reg(a[4]), reg(a[5])) for a, t in q)
      for (x, y), n in c.most_common(6): print('        %4d  %s -> %s' % (n, x, y))
