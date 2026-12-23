"""missprof.py <tree> <scene> <warm> <insns> [--build]: demand load misses of the L1D and misses of the L1I: program counters and address patterns (v/mprof, ck/mprof; raw data ck/h/mprof_<scene>.txt)"""
import collections, os, shutil, subprocess, sys
from ku import *
SRC, sc, warm, ins = sys.argv[1:5]; D = S + '/v/mprof'
if '--build' in sys.argv or not os.path.exists(S + '/ck/mprof/tb_ckpt'):
    shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/sim'); shutil.copytree(SRC + '/rtl', D + '/rtl')
    for f in os.listdir(SRC + '/sim'):
        if f.endswith(('.cpp', '.svh', '.h')): shutil.copy(f'{SRC}/sim/{f}', D + '/sim')
    def app(f, code): p = f'{D}/rtl/{f}.sv'; t = open(p).read(); i = t.rindex('endmodule'); open(p, 'w').write(t[:i] + code + t[i:])
    app('ooo_backend', "\n  logic [31:0] dbg_pc [0:ROB_SIZE-1];\n  always_ff @(posedge clk) for (int k = 0; k < 3; k++) if (k < disp_cnt) dbg_pc[ROB_BITS'(rob_tail + (ROB_BITS+1)'(k))] <= disp_rob_info[k].pc;\n")
    app('x86_k62_top', '''
  import "DPI-C" function int trc_on(input int unsigned cyc);
  int unsigned trc_c;
  always_ff @(posedge clk) begin
    trc_c <= rst ? 0 : trc_c + 1;
    if (!rst && u_lsu.s1_valid && u_lsu.l1d_ld_resp_valid && !u_lsu.l1d_ld_resp_hit && !u_lsu.lq[u_lsu.s1_lq_idx].miss_wait && trc_on(trc_c) != 0)
      $display("DM %0d %h %h", trc_c, u_be.dbg_pc[u_lsu.lq[u_lsu.s1_lq_idx].rob_idx], u_l1d.ld_s1_addr);
    if (!rst && u_l1i.state == 0 && trc_on(trc_c) != 0 && 0) $display("X");
  end
  logic im1; always_ff @(posedge clk) begin im1 <= l1i_l2_req || l1i_dc_req; if (!rst && l1i_dc_req && !im1 && trc_on(trc_c) != 0) $display("IM %0d %h", trc_c, {l1i_l2_addr, 5'd0}); if (!rst && im1 && !l1i_dc_req && trc_on(trc_c) != 0) $display("IE %0d", trc_c); end
''')
    p = D + '/sim/tb_ckpt.cpp'; t = open(p).read(); a = 'extern "C" void perf_sys('; assert t.count(a) == 1
    open(p, 'w').write(t.replace(a, '#include <cstdlib>\nstatic unsigned long long g_ins; extern "C" int trc_on(unsigned int c) { static unsigned a = std::getenv("TRC0") ? std::atoi(std::getenv("TRC0")) : 0, n = std::getenv("TRCN") ? std::atoi(std::getenv("TRCN")) : 0; return c >= a && c < a + n; }\n' + a))
    print(sh(PY, '-B', S + '/t/ckb.py', D, 'mprof', timeout=900)[-300:])
c0 = int(int(warm) * 0.4); o = subprocess.run([S + '/ck/mprof/tb_ckpt', '--ram', f'{S}/ck/{sc}.ram', '--regs', f'{S}/ck/{sc}.regs', '--warm', warm, '--insns', ins, '--det'], env=dict(os.environ, TRC0=str(c0), TRCN='100000000'), capture_output=True, text=True).stdout
f = f'{S}/ck/h/mprof_{sc.replace("/", "_")}.txt'; open(f, 'w').write('\n'.join(l for l in o.split('\n') if l[:3] in ('DM ', 'IM ', 'IE '))); print([l[:200] for l in o.split('\n') if 'CKPT' in l], f)
