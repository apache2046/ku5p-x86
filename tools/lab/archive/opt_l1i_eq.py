#!/usr/bin/env python3
"""opt_l1i_eq.py [workdir] - lock-step check of a proposed change of rtl/l1i_cache.sv (nothing in rtl/ is changed): 'the line in F2 is invalidated in this clock' from flip-flops only
   f2_snoop_hit = sn_s1_v_q && ({sn_s1_tag_q, sn_s1_idx_q} == f2_addr_q[31:5])      instead of the OR over the ways of two tag compares behind the block RAMs.
Both versions get the same random fetches, stores (snoops) and refills on few lines; every output is compared in every clock. Three planted defects show that the check can fail."""
import os, re, subprocess, sys, tempfile
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))); TMP = tempfile.TemporaryDirectory(prefix='opt_'); D = sys.argv[1] if len(sys.argv) > 1 else TMP.name
os.makedirs(D, exist_ok=True); t = open(R + '/rtl/l1i_cache.sv').read(); OLD = '  wire f2_snoop_hit = sn_s1_v_q && (sn_s1_idx_q == f2_idx) && (|(snoop_hit_w & hit_w));\n'
assert t.count(OLD) == 1
NEW = {'change': 'sn_s1_v_q && ({sn_s1_tag_q, sn_s1_idx_q} == f2_addr_q[31:5])', 'defect 1: valid bit of the snoop forgotten': '({sn_s1_tag_q, sn_s1_idx_q} == f2_addr_q[31:5])',
       'defect 2: only the set compared': 'sn_s1_v_q && (sn_s1_idx_q == f2_idx)', 'defect 3: no check at all': "1'b0"}
p = re.search(r'module l1i_cache \((.*?)\n\);', t, re.S)[1]; ins, outs = [], []
for l in p.split('\n'):
  m = re.match(r'\s*(input|output)\s+logic\s*(\[[^\]]+\])?\s*(\w+)', l)
  if m: (ins if m[1] == 'input' else outs).append((m[2] or '', m[3]))
s = 'module tb;\n' + ''.join("  logic %s %s = '0;\n" % x for x in ins) + ''.join('  logic %s a_%s, b_%s;\n' % (w, n, n) for w, n in outs)
for m, x in (('l1i_cache', 'a'), ('l1i_new', 'b')): s += '  %s u_%s (%s);\n' % (m, x, ', '.join(['.%s(%s)' % (n, n) for _, n in ins] + ['.%s(%s_%s)' % (n, x, n) for _, n in outs]))
s += '  wire bad_c = ' + ' || '.join('(a_%s != b_%s)' % (n, n) for _, n in outs) + ';\n'
s += '''  int bad = 0, n = 0, nhit = 0, nmiss = 0, nsn = 0, nsame = 0, nset = 0, lat = 0, dl = 0; int N;
  // 3 sets, 7 tags: more lines than ways, stores hit the line that is fetched in the same clock all the time
  function automatic logic [31:5] ln(); logic [17:0] tg; logic [8:0] ix; tg = 18'($urandom_range(0, 6)) * 18'h02481; ix = 9'($urandom_range(0, 2)) * 9'h0A5; return {tg, ix}; endfunction
  logic [31:5] near_q;
  initial begin
    if (!$value$plusargs("N=%d", N)) N = 4000000;
    rst = 1; repeat (4) begin clk = 0; #1; clk = 1; #1; end rst = 0;
    for (int i = 0; i < N; i++) begin
      clk = 0; #1;
      // the front end asks only while no miss is pending (rtl/fetch_decode.sv: l1i_f1_req)
      f1_addr = {ln(), 5'($urandom)}; near_q = f1_addr[31:5]; f1_req = 0; #1; f1_req = !a_miss_busy && ($urandom_range(0, 9) != 0);
      snoop_valid = $urandom_range(0, 2) == 0; snoop_line_addr = ($urandom_range(0, 1) == 0) ? near_q : ln();
      l2_ack = 0; dc_hit_ack = 0; dc_wb_line = $urandom_range(0, 40) == 0;
      if (a_l2_req) begin if (lat == 0) begin l2_ack = 1; lat = $urandom_range(0, 12); end else lat--; end
      if (a_dc_req) begin if (dl == 0) begin if (!dc_checked) begin dc_hit_ack = $urandom_range(0, 3) == 0; dc_checked = 1; end end else dl--; end else begin dc_checked = 0; dl = $urandom_range(0, 5); end
      for (int k = 0; k < 8; k++) begin l2_rdata[k*32 +: 32] = $urandom; dc_rdata[k*32 +: 32] = $urandom; end
      #1; n++;
      if (bad_c) bad++;
      if (a_f2_valid) begin if (a_f2_hit) nhit++; else nmiss++; end
      nsn += int'(u_a.snoop_hit_w != 0); nsame += int'(u_a.f2_req_q && u_a.any_hit && u_a.f2_snoop_hit); nset += int'(u_a.f2_req_q && u_a.sn_s1_v_q && (u_a.sn_s1_idx_q == u_a.f2_idx) && (u_a.sn_s1_tag_q != u_a.f2_tag));
      clk = 1; #1;
      if (bad_c) bad++;
    end
    $display("%0d clocks: %0d clocks with a difference | hits %0d, misses %0d, stores into cached lines %0d, into the line fetched in this clock %0d, into another line of its set %0d", n, bad, nhit, nmiss, nsn, nsame, nset); $finish;
  end
endmodule
'''
open(D + '/tb.sv', 'w').write(s); open(D + '/orig.sv', 'w').write(t)
for k, (name, x) in enumerate(NEW.items()):
  body = t[t.index('module l1i_cache ('):].replace('module l1i_cache (', 'module l1i_new (').replace(OLD, '  wire f2_snoop_hit = %s;\n' % x); open(D + '/new.sv', 'w').write(body)
  r = subprocess.run(['nice', '-n', '15', 'verilator', '--binary', '-j', '2', '-DSIMULATION', '-Wno-fatal', '-Wno-lint', '-Wno-style', 'tb.sv', 'orig.sv', 'new.sv', '--top-module', 'tb', '-Mdir', 'o%d' % k, '-o', 'tb'], cwd=D, capture_output=True, text=True)
  if r.returncode: sys.exit(r.stderr[-1500:])
  for seed in ((1, 2, 3) if k == 0 else (1,)):
    o = subprocess.run(['nice', '-n', '15', './o%d/tb' % k, '+verilator+seed+%d' % seed, '+N=%d' % (4000000 if k == 0 else 200000)], cwd=D, capture_output=True, text=True).stdout
    print('%-46s seed %d: %s' % (name, seed, [l for l in o.split('\n') if 'clocks' in l][0]), flush=True)
