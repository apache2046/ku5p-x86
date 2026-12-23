"""nli1.py: experiment v/nli (copy of v/l1f): XNLI: ideal next-line prefetch of the L1I: with each refill the next line of the page is installed too, at once, if the L2 has it and the L1D has no modified copy (simulation only: looks into the arrays)"""
import os, shutil, sys
from ku import *
D = S + '/v/nli'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/sim'); shutil.copytree(S + '/v/l1f/rtl', D + '/rtl')
for f in os.listdir(S + '/v/l1f/sim'):
    if f.endswith(('.cpp', '.svh', '.h')): shutil.copy(f'{S}/v/l1f/sim/{f}', D + '/sim')
p = D + '/rtl/l1i_cache.sv'; t = open(p).read()
def rep(a, b, n=1):
    global t
    if t.count(a) != n: sys.exit(f'{t.count(a)} times: {a[:120]!r}')
    t = t.replace(a, b)
rep("  // Performance Counters\n  output logic [31:0]  cnt_hits,\n", "`ifdef XNLI\n  input  logic         nl_ok,\n  input  logic [255:0] nl_data,\n`endif\n  // Performance Counters\n  output logic [31:0]  cnt_hits,\n")
rep("  // Synchronous BRAM data ports + single-write LUTRAM val/plru\n  always_ff @(posedge clk) begin\n", """`ifdef XNLI
  int unsigned n_nl;
  always_ff @(posedge clk) if (rst) n_nl <= 0; else if (refill_go && nl_ok && (miss_line_q[11:5] != 7'h7F)) begin
    logic [31:5] l; logic [8:0] ix; logic [17:0] tg; logic [3:0] v; logic [3:0] h; logic [1:0] w;
    l = miss_line_q + 27'd1; ix = l[13:5]; tg = l[31:14]; v = val_mem[ix];
    h = v & {u_tag3.mem[ix] == tg, u_tag2.mem[ix] == tg, u_tag1.mem[ix] == tg, u_tag0.mem[ix] == tg};
    if (h == 4'd0) begin
      w = !v[0] ? 2'd0 : !v[1] ? 2'd1 : !v[2] ? 2'd2 : !v[3] ? 2'd3 : plru_victim(plru_mem[ix]); n_nl <= n_nl + 1;
      case (w) 2'd0: begin data_w0[ix] <= nl_data; u_tag0.mem[ix] <= tg; end 2'd1: begin data_w1[ix] <= nl_data; u_tag1.mem[ix] <= tg; end
               2'd2: begin data_w2[ix] <= nl_data; u_tag2.mem[ix] <= tg; end default: begin data_w3[ix] <= nl_data; u_tag3.mem[ix] <= tg; end endcase
      val_mem[ix][w] <= 1'b1; plru_mem[ix] <= plru_update(plru_mem[ix], w);
    end
  end
`endif
  // Synchronous BRAM data ports + single-write LUTRAM val/plru
  always_ff @(posedge clk) begin
""")
open(p, 'w').write(t)
p = D + '/rtl/x86_k62_top.sv'; t = open(p).read()
a = "  l1i_cache u_l1i (\n"; assert t.count(a) == 1
t = t.replace(a, """`ifdef XNLI
  logic nl_ok; logic [255:0] nl_data;
  always_comb begin
    logic [31:5] l; logic [63:0] g; logic [3:0] h, xh;
    l = l1i_l2_addr + 27'd1; g = u_l2.l2_tags[l[17:5]];
    for (int w = 0; w < 4; w++) h[w] = g[w*16 + 15] && (g[w*16 +: 14] == l[31:18]);
    xh = {u_l1d.u_mst3.mem[l[14:5]] == {1'b1, l[31:15]}, u_l1d.u_mst2.mem[l[14:5]] == {1'b1, l[31:15]}, u_l1d.u_mst1.mem[l[14:5]] == {1'b1, l[31:15]}, u_l1d.u_mst0.mem[l[14:5]] == {1'b1, l[31:15]}};
    nl_ok = (|h) && !(|(xh & u_l1d.u_dp_st.mem[l[14:5]][6:3])) && !(u_l1d.wb_v_q && (u_l1d.wb_addr_q == l));
    nl_data = h[0] ? u_l2.l2_data_w0[l[17:5]] : h[1] ? u_l2.l2_data_w1[l[17:5]] : h[2] ? u_l2.l2_data_w2[l[17:5]] : u_l2.l2_data_w3[l[17:5]];
  end
`endif
""" + a + "`ifdef XNLI\n    .nl_ok(nl_ok), .nl_data(nl_data),\n`endif\n"); open(p, 'w').write(t); print('ok')
