"""icp1.py: experiment v/icp (copy of v/l1f): XIC: ideal probe for a fetch miss: only a modified copy in the L1D (or in its write-back buffer) takes the old way, everything else is answered at once (simulation only: looks into the arrays)"""
import os, shutil, sys
from ku import *
D = S + '/v/icp'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/sim'); shutil.copytree(S + '/v/l1f/rtl', D + '/rtl')
for f in os.listdir(S + '/v/l1f/sim'):
    if f.endswith(('.cpp', '.svh', '.h')): shutil.copy(f'{S}/v/l1f/sim/{f}', D + '/sim')
shutil.copytree(S + '/v/l1f/sim/ut', D + '/sim/ut')
p = D + '/rtl/l1d_cache.sv'; t = open(p).read()
def rep(a, b, n=1):
    global t
    if t.count(a) != n: sys.exit(f'{t.count(a)} times: {a[:120]!r}')
    t = t.replace(a, b)
rep("  wire                 ic_wait     = ic_snoop_req && !ic_checked_q && sq_empty_in;\n", """`ifdef XIC
  logic [3:0] xh; logic [6:0] xd;
  always_comb begin
    xh[0] = u_mst0.mem[ic_snoop_addr[14:5]] == {1'b1, ic_snoop_addr[31:15]}; xh[1] = u_mst1.mem[ic_snoop_addr[14:5]] == {1'b1, ic_snoop_addr[31:15]};
    xh[2] = u_mst2.mem[ic_snoop_addr[14:5]] == {1'b1, ic_snoop_addr[31:15]}; xh[3] = u_mst3.mem[ic_snoop_addr[14:5]] == {1'b1, ic_snoop_addr[31:15]};
    xd = u_dp_st.mem[ic_snoop_addr[14:5]];
  end
  wire                 xic_clean = !(|(xh & xd[6:3])) && !(|ic_sg_m) && !(wb_v_q && (wb_addr_q == ic_snoop_addr)) && !st_s1_v_q && !st_rep_q;
  wire                 ic_wait     = ic_snoop_req && !ic_checked_q && sq_empty_in && !xic_clean;
`else
  wire                 xic_clean   = 1'b0;
  wire                 ic_wait     = ic_snoop_req && !ic_checked_q && sq_empty_in;
`endif
""")
i = t.index("  logic [SGN-1:0]     ld_sg_m, ic_sg_m, pf_sg_m;\n"); d = "  logic [SGN-1:0]     ld_sg_m, ic_sg_m, pf_sg_m;\n"; t = t.replace(d, ''); a = "  // Store-side tag port (u_mst0..3 & u_dp_st)"; assert t.count(a) == 1; t = t.replace(a, d + a)
rep("      if (!ic_snoop_req) ic_checked_q <= 1'b0;\n", "      if (!ic_snoop_req) ic_checked_q <= 1'b0;\n      else if (xic_clean && !ic_checked_q && sq_empty_in) ic_checked_q <= 1'b1;\n")
rep("          end else if (ic_snoop_req && !ic_checked_q && !st_s1_v_q && !st_rep_q && sq_empty_in &&\n", "          end else if (ic_snoop_req && !ic_checked_q && !xic_clean && !st_s1_v_q && !st_rep_q && sq_empty_in &&\n")
open(p, 'w').write(t); print(sh('grep', '-n', 'mem ', D + '/rtl/x86_k62_pkg.sv')[:300]); print('ok')
