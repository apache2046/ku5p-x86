"""refill.py <tree> <scene>...: histogram of the clocks between the flush by a mispredicted branch and the next dispatched micro-op, and between dispatch and resolution of the mispredicted branches"""
import os, shutil, subprocess, sys
from ku import *
SRC = sys.argv[1]; D = S + '/v/rfl'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/sim'); shutil.copytree(SRC + '/rtl', D + '/rtl')
for f in os.listdir(SRC + '/sim'):
    if f.endswith(('.cpp', '.svh', '.h')): shutil.copy(f'{SRC}/sim/{f}', D + '/sim')
p = D + '/rtl/ooo_backend.sv'; t = open(p).read(); i = t.rindex('endmodule')
t = t[:i] + '''
  // synthesis translate_off
  int unsigned h_rf [0:63], h_res [0:127], c_rf; logic in_rf; int unsigned disp_t [0:ROB_SIZE-1], tnow;
  initial begin for (int k = 0; k < 64; k++) h_rf[k] = 0; for (int k = 0; k < 128; k++) h_res[k] = 0; in_rf = 0; c_rf = 0; tnow = 0; end
  always_ff @(posedge clk) begin
    tnow <= tnow + 1;
    for (int k = 0; k < 3; k++) if (k < disp_cnt) disp_t[ROB_BITS'(rob_tail + (ROB_BITS+1)'(k))] <= tnow;
    if (rst) in_rf <= 1'b0;
    else if (br_misp_flush && !sys_flush_q && !smc_flush_q) begin in_rf <= 1'b1; c_rf <= 1; h_res[((tnow - disp_t[br_res_q.rob_idx]) > 127) ? 127 : tnow - disp_t[br_res_q.rob_idx]] <= h_res[((tnow - disp_t[br_res_q.rob_idx]) > 127) ? 127 : tnow - disp_t[br_res_q.rob_idx]] + 1; end
    else if (do_flush) in_rf <= 1'b0;
    else if (in_rf) begin c_rf <= c_rf + 1; if (disp_accept[0]) begin in_rf <= 1'b0; h_rf[c_rf > 63 ? 63 : c_rf] <= h_rf[c_rf > 63 ? 63 : c_rf] + 1; end end
  end
  final begin $write("REFILL"); for (int k = 0; k < 64; k++) if (h_rf[k] != 0) $write(" %0d:%0d", k, h_rf[k]); $write("\\nRESOLVE"); for (int k = 0; k < 128; k++) if (h_res[k] != 0) $write(" %0d:%0d", k, h_res[k]); $write("\\n"); end
  // synthesis translate_on
''' + t[i:]; open(p, 'w').write(t)
print(sh(PY, '-B', S + '/t/ckb.py', D, 'rfl', timeout=900)[-200:])
def st(l):
    v = [tuple(map(int, x.split(':'))) for x in l.split()[1:]]; n = sum(c for _, c in v); a = 0; q = []
    for k, c in v: a += c; q.append((k, a / n))
    return n, sum(k * c for k, c in v) / n, [next(k for k, f in q if f >= z) for z in (.1, .25, .5, .75, .9)]
for s in sys.argv[2:]:
    o = subprocess.run([S + '/ck/rfl/tb_ckpt', '--ram', f'{S}/ck/{s}.ram', '--regs', f'{S}/ck/{s}.regs', '--warm', '300000', '--insns', '400000', '--det'], capture_output=True, text=True).stdout
    for l in o.split('\n'):
        if l.startswith(('REFILL ', 'RESOLVE ')): n, m, q = st(l); print(f'{s:16s} {l.split()[0]:8s} {n:6d} mean {m:5.1f}  10/25/50/75/90 %: {q}'); 
        if l.startswith('REFILL '): print('   ', l[:300])
