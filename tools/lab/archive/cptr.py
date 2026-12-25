"""cptr.py <scene> <first clock> <clocks> [warm] [insns] [tree]: trace of both data caches clock by clock in a copy of the RTL (v/cptr); prints the changes"""
import os, shutil, subprocess, sys
from ku import *
sc, t0, n = sys.argv[1], sys.argv[2], sys.argv[3]; warm = sys.argv[4] if len(sys.argv) > 4 else '200000'; ins = sys.argv[5] if len(sys.argv) > 5 else '150000'; SRC = sys.argv[6] if len(sys.argv) > 6 else W
D = S + '/v/cptr'
if not os.path.exists(S + '/ck/cptr/tb_ckpt') or '--rebuild' in sys.argv:
    shutil.rmtree(D, ignore_errors=True); os.makedirs(D)
    for d in ('rtl', 'sim'): shutil.copytree(f'{SRC}/{d}', f'{D}/{d}', ignore=shutil.ignore_patterns('obj*', 'tb_k62', 'out*', '__pycache__'))
    shutil.copy(SRC + '/Makefile', D)
    p = D + '/rtl/l1d_cache.sv'; t = open(p).read(); i = t.rindex('endmodule')
    t = t[:i] + '''
  import "DPI-C" function int trc_on(input int unsigned cyc);
  int unsigned trc_c;
  always_ff @(posedge clk) begin
    trc_c <= rst ? 0 : trc_c + 1;
    if (!rst && trc_on(trc_c) != 0) $display("T %0d 1 st=%0d pf=%0d sgm=%0d nof=%0d ma=%h | sg v=%b full=%b hd=%0d tl=%0d force=%b | wb v=%b infl=%b %h | ld req=%b %h | st req=%b %h", trc_c, state, miss_is_pf_q, miss_is_sgb_q, miss_nofetch_q, miss_addr_q,
      sg_v_q, sg_full_q, sg_hd_q, sg_tl_q, sgb_force_q, wb_v_q, wb_inflight_q, {wb_addr_q, 5'd0}, ld_req, ld_addr, st_req, st_addr);
  end
''' + t[i:]; open(p, 'w').write(t)
    p = D + '/rtl/l2_uram_cache.sv'; t = open(p).read(); i = t.rindex('endmodule')
    t = t[:i] + '''
  import "DPI-C" function int trc_on(input int unsigned cyc);
  int unsigned trc_c;
  always_ff @(posedge clk) begin
    trc_c <= rst ? 0 : trc_c + 1;
    if (!rst && trc_on(trc_c) != 0) $display("T %0d 2 st=%0d bg=%0d bgv=%b bgd=%b pfv=%b hum=%b wb=%b | d req=%b wr=%b pf=%b %h ack=%b miss=%b | mem req=%b wr=%b %h ca=%b rv=%b | r pf=%b l1pf=%b %h", trc_c, state, bg_st_q, bg_v_q, bg_data_v_q, pf_v_q, hum_v_q, wb_v_q,
      d_req, d_wr, d_is_pf, {d_addr, 5'd0}, d_ack, d_pf_miss, mem_req, mem_wr, {mem_addr, 5'd0}, mem_cmd_ack, mem_rd_valid, req_is_pf_q, req_is_l1pf_q, {req_addr_q, 5'd0});
  end
''' + t[i:]; open(p, 'w').write(t)
    p = D + '/sim/tb_ckpt.cpp'; t = open(p).read(); a = 'extern "C" void perf_sys('
    assert t.count(a) == 1; t = t.replace(a, '#include <cstdlib>\nextern "C" int trc_on(unsigned int c) { static unsigned a = std::getenv("TRC0") ? std::atoi(std::getenv("TRC0")) : 0, n = std::getenv("TRCN") ? std::atoi(std::getenv("TRCN")) : 0; return c >= a && c < a + n; }\n' + a); open(p, 'w').write(t)
    print(sh(PY, '-B', S + '/t/ckb.py', D, 'cptr', '-DPERF_PROBE', timeout=900)[-300:])
o = subprocess.run([S + '/ck/cptr/tb_ckpt', '--ram', f'{S}/ck/{sc}.ram', '--regs', f'{S}/ck/{sc}.regs', '--warm', warm, '--insns', ins], env=dict(os.environ, TRC0=t0, TRCN=n), capture_output=True, text=True).stdout
L = [l for l in o.split('\n') if l.startswith('T ')]; open(S + '/ck/h/cptr.txt', 'w').write('\n'.join(L)); print(len(L), 'lines in', S + '/ck/h/cptr.txt'); print([l for l in o.split('\n') if 'CKPT' in l])
