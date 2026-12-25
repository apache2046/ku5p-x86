#!/usr/bin/env python3
"""opt_bridge_eq.py [workdir] - lock-step check of a proposed change of soc/ku5p_ddr4_bridge.sv (nothing in soc/ is changed): the address and data registers wf_addr, rf_req_addr, pend_addr_q, pend_wdata_q
are loaded whenever they are free, only the pointers and the valid bit wait for the hazard compare. Both versions get the same random requests on few lines (hazards and the pending latch all the time);
every output is compared after every edge of both clocks. A planted defect shows that the check can fail. The SoC reset lasts at least 16 clocks here (128 on the board, ku5p_pc_top.sv: soc_rst_cnt)."""
import os, re, subprocess, sys, tempfile
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))); TMP = tempfile.TemporaryDirectory(prefix='opt_'); D = sys.argv[1] if len(sys.argv) > 1 else TMP.name
os.makedirs(D, exist_ok=True); o = open(R + '/soc/ku5p_ddr4_bridge.sv').read(); open(D + '/orig.sv', 'w').write(o)
def make(bug):
  t = o.replace('module ku5p_ddr4_bridge (', 'module bridge_new (')
  def rep(a, b):
    nonlocal t
    if t.count(a) != 1: sys.exit('%d times: %r' % (t.count(a), a[:90]))
    t = t.replace(a, b)
  rep("        wf_data[wf_wptr_soc[1:0]] <= pend_v_q ? pend_wdata_q : ram_wdata;\n", "        wf_data[wf_wptr_soc[1:0]] <= pend_v_q ? pend_wdata_q : ram_wdata;\n        wf_addr[wf_wptr_soc[1:0]] <= pend_v_q ? pend_addr_q : ram_line_addr;\n")
  rep("      // 2. Accept new Read", "      if (!rf_req_full_soc) rf_req_addr[rf_req_wptr_soc[1:0]] <= pend_v_q ? pend_addr_q : ram_line_addr;\n      if (%s) begin pend_addr_q <= ram_line_addr; pend_wdata_q <= ram_wdata; end\n\n      // 2. Accept new Read" % ("1'b1" if bug else '!pend_v_q'))
  for a in ("            wf_addr[wf_wptr_soc[1:0]] <= pend_addr_q;\n", "            wf_addr[wf_wptr_soc[1:0]] <= ram_line_addr;\n", "            rf_req_addr[rf_req_wptr_soc[1:0]] <= pend_addr_q;\n", "            rf_req_addr[rf_req_wptr_soc[1:0]] <= ram_line_addr;\n",
            "            pend_addr_q  <= ram_line_addr;\n            pend_wdata_q <= ram_wdata;\n", "            pend_addr_q <= ram_line_addr;\n"): rep(a, '')
  return t
t = make(False); p = re.search(r'module bridge_new \((.*?)\n\);', t, re.S)[1]; ins, outs = [], []
for l in p.split('\n'):
  m = re.match(r'\s*(input|output)\s+logic\s*(\[[^\]]+\])?\s*(\w+)', l)
  if m: (ins if m[1] == 'input' else outs).append((m[2] or '', m[3]))
s = '`timescale 1ns/1ps\nmodule tb;\n' + ''.join("  logic %s %s = '0;\n" % x for x in ins) + ''.join('  logic %s a_%s, b_%s;\n' % (w, n, n) for w, n in outs)
for m, x in (('ku5p_ddr4_bridge', 'a'), ('bridge_new', 'b')): s += '  %s u_%s (%s);\n' % (m, x, ', '.join(['.%s(%s)' % (n, n) for _, n in ins] + ['.%s(%s_%s)' % (n, x, n) for _, n in outs]))
s += '''  always #3.0415 soc_clk = !soc_clk;
  always #2.0 ui_clk = !ui_clk;
  int rcnt = 0, bad = 0, ncmp = 0, nreq = 0, npend = 0, nrd = 0, nwr = 0, nhaz = 0, mode = 0;
  logic [28:0] rq [$]; int dly = 0; logic hold = 0;
  function automatic logic [255:0] r256(); logic [255:0] x; for (int i = 0; i < 8; i++) x = (x << 32) | 256'($urandom); return x; endfunction
  always @(negedge soc_clk) begin
    if ($urandom_range(0, 1999) == 0) mode = $urandom_range(0, 3);
    ram_pipe_en <= (mode != 3);
    if (!(ram_req && hold && !a_ram_cmd_ack)) begin
      ram_req <= (!soc_rst && ($urandom_range(0, 7) < ((mode == 1) ? 2 : 6))); ram_wr <= $urandom_range(0, 1) == 1; hold <= $urandom_range(0, 1) == 1;
      ram_line_addr <= 22'($urandom_range(0, 5)) | (22'($urandom_range(0, 1)) << 21); ram_wdata <= r256();
    end
    if ($urandom_range(0, 39999) == 0) soc_rst <= 1; else if ($urandom_range(0, 39) == 0 && rcnt > 15) soc_rst <= 0;
    rcnt = soc_rst ? rcnt + 1 : 0;
  end
  always @(posedge soc_clk) if (!soc_rst) begin nreq += int'(ram_req); npend += int'(u_a.pend_v_q); nhaz += int'(u_a.raw_haz_soc || u_a.war_haz_soc); end
  always @(negedge ui_clk) begin
    app_rdy <= $urandom_range(0, 3) != 0; app_wdf_rdy <= $urandom_range(0, 3) != 0; init_calib_complete <= 1; app_rd_data_valid <= 0;
    if (dly > 0) dly--; else if (rq.size() != 0) begin app_rd_data <= {227'(rq[0]) * 227'd1000003, rq[0]}; app_rd_data_valid <= 1; void'(rq.pop_front()); dly = $urandom_range(0, 9); end
  end
  always @(posedge ui_clk) if (a_app_en && app_rdy) begin if (a_app_cmd == 3'd1) begin rq.push_back(a_app_addr); nrd++; end else nwr++; end
'''
s += '  wire bad_c = ' + ' || '.join('(a_%s !== b_%s)' % (n, n) for _, n in outs) + ''';
  always @(posedge soc_clk) begin #0.5; ncmp++; if (bad_c) bad++; end
  always @(posedge ui_clk)  begin #0.5; ncmp++; if (bad_c) bad++; end
  initial begin soc_rst = 1; ui_rst = 1; #100 ui_rst = 0; soc_rst = 0; #6000000; $display("%0d comparisons: %0d with a difference | clocks with a request %0d, with the pending latch %0d, with a hazard %0d; reads %0d, writes %0d", ncmp, bad, nreq, npend, nhaz, nrd, nwr); $finish; end
endmodule
'''
open(D + '/tb.sv', 'w').write(s)
for k, name in enumerate(('change', 'planted defect')):
  open(D + '/new.sv', 'w').write(make(bool(k)))
  r = subprocess.run(['nice', '-n', '15', 'verilator', '--binary', '-j', '2', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', 'tb.sv', 'orig.sv', 'new.sv', '--top-module', 'tb', '-Mdir', 'o%d' % k, '-o', 'tb'], cwd=D, capture_output=True, text=True)
  if r.returncode: sys.exit(r.stderr[-1500:])
  for seed in (range(1, 7) if k == 0 else (1,)):
    x = subprocess.run(['nice', '-n', '15', './o%d/tb' % k, '+verilator+seed+%d' % seed], cwd=D, capture_output=True, text=True).stdout
    print('%-15s seed %d: %s' % (name, seed, [l for l in x.split('\n') if 'comparisons' in l][0]), flush=True)
