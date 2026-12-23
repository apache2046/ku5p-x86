"""cptr2.py <tree> <scene> <first clock> <clocks> [warm] [insns]: trace of L1D and the pipelined L2, one line per clock (compact): v/cptr2"""
import os, shutil, subprocess, sys
from ku import *
SRC, sc, t0, n = sys.argv[1:5]; warm = sys.argv[5] if len(sys.argv) > 5 else '200000'; ins = sys.argv[6] if len(sys.argv) > 6 else '150000'
D = S + '/v/cptr2'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D)
for d in ('rtl', 'sim'): shutil.copytree(f'{SRC}/{d}', f'{D}/{d}', ignore=shutil.ignore_patterns('obj*', 'tb_k62', 'out*', '__pycache__'))
shutil.copy(SRC + '/Makefile', D)
def app(f, code):
    p = f'{D}/rtl/{f}.sv'; t = open(p).read(); i = t.rindex('endmodule'); open(p, 'w').write(t[:i] + code + t[i:])
app('l1d_cache', '''
  import "DPI-C" function int trc_on(input int unsigned cyc);
  int unsigned trc_c;
  always_ff @(posedge clk) begin
    trc_c <= rst ? 0 : trc_c + 1;
    if (!rst && trc_on(trc_c) != 0) $display("T %0d 1 st=%0d pf=%0d sgm=%0d nof=%0d ma=%h | sg v=%b full=%b hd=%0d tl=%0d force=%b | wb v=%b infl=%b %h | ld req=%b %h | st req=%b %h", trc_c, state, miss_is_pf_q, miss_is_sgb_q, miss_nofetch_q, miss_addr_q,
      sg_v_q, sg_full_q, sg_hd_q, sg_tl_q, sgb_force_q, wb_v_q, wb_inflight_q, {wb_addr_q, 5'd0}, ld_req, ld_addr, st_req, st_addr);
  end
''')
app('l2_uram_cache', '''
  import "DPI-C" function int trc_on(input int unsigned cyc);
  int unsigned trc_c;
  always_ff @(posedge clk) begin
    trc_c <= rst ? 0 : trc_c + 1;
    if (!rst && trc_on(trc_c) != 0) $display("T %0d 2 d req=%b wr=%b pf=%b %h ack=%b miss=%b | i req=%b %h ack=%b | go=%b%b%b%b | s3 v=%b k=%b%b%b%b %h hit=%b al=%b wdo=%b ref=%b | F=%b n=%0d rdv=%b | pw=%b go=%b wb=%b p=%b pfq=%b hum=%b | mem req=%b wr=%b %h ca=%b", trc_c,
      d_req, d_wr, d_is_pf, {d_addr, 5'd0}, d_ack, d_pf_miss, i_req, {i_addr, 5'd0}, i_ack, go_d, go_i, go_w, go_p, s3_q.v, s3_q.rd, s3_q.tch, s3_q.wr, s3_q.str, {s3_q.a, 5'd0}, s3_hit_q, s3_alloc, s3_wdo, s3_ref, f_v_q, f_cnt_q, rdv_c,
      pw_v_q, pw_go_q, wb_v_q, p_v_q, pf_v_q, hum_v_q, mem_req, mem_wr, {mem_addr, 5'd0}, cack_c);
  end
''')
p = D + '/sim/tb_ckpt.cpp'; t = open(p).read(); a = 'extern "C" void perf_sys('; assert t.count(a) == 1
open(p, 'w').write(t.replace(a, '#include <cstdlib>\nextern "C" int trc_on(unsigned int c) { static unsigned a = std::getenv("TRC0") ? std::atoi(std::getenv("TRC0")) : 0, n = std::getenv("TRCN") ? std::atoi(std::getenv("TRCN")) : 0; return c >= a && c < a + n; }\n' + a))
o = sh(PY, '-B', S + '/t/ckb.py', D, 'cptr2', '-DPERF_PROBE', '-Isim', '-Irtl', timeout=900); print(o[-200:])
o = subprocess.run([S + '/ck/cptr2/tb_ckpt', '--ram', f'{S}/ck/{sc}.ram', '--regs', f'{S}/ck/{sc}.regs', '--warm', warm, '--insns', ins], env=dict(os.environ, TRC0=t0, TRCN=n), capture_output=True, text=True).stdout
L = [l for l in o.split('\n') if l.startswith('T ')]; open(S + '/ck/h/cptr2.txt', 'w').write('\n'.join(L)); print(len(L), 'lines'); print([l for l in o.split('\n') if 'CKPT' in l])
