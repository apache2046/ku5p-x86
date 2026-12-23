"""cachehang.py <tree> <seed> <clocks> <first clock> <n>: the module bench of the caches, state of the L2 clock by clock"""
import os, shutil, sys
from ku import *
R, seed, clk, t0, n = sys.argv[1:6]
D = S + '/v/cdbg2'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/rtl'); os.makedirs(D + '/sim')
for f in ('l1i_cache', 'l1d_cache', 'l2_uram_cache'): shutil.copy(f'{R}/rtl/{f}.sv', D + '/rtl/')
shutil.copytree(R + '/sim/ut', D + '/sim/ut', ignore=shutil.ignore_patterns('obj*'))
p = f'{D}/rtl/l2_uram_cache.sv'; t = open(p).read(); i = t.rindex('endmodule'); open(p, 'w').write(t[:i] + f'''
  int unsigned tc; always_ff @(posedge clk) begin tc <= rst ? 0 : tc + 1;
    if (!rst && tc >= {t0} && tc < {int(t0) + int(n)}) $display("%0d D rq=%b wr=%b pf=%b %h ack=%b bsy=%b lk=%b/%b fl=%b tr=%b | I rq=%b %h ack=%b bsy=%b lk=%b/%b age=%0d | W v=%b %h bsy=%b lk=%b/%b go=%b | P v=%b %h | s1 %b%b%b%b %h s2 %b%b%b%b s3 %b%b%b%b %h hit=%b vd=%b ref=%b al=%b wdo=%b rs=%0d | F v=%b cnt=%0d hd=%0d sn=%0d tl=%0d | WB v=%b sn=%b %h | mc v=%b wr=%b %h ack=%b rdv=%b",
      tc, d_req, d_wr, d_is_pf, {{d_addr,5'd0}}, d_ack, d_bsy_q, d_lk, d_lk_q, d_fl_q, d_tr_q, i_req, {{i_addr,5'd0}}, i_ack, i_bsy_q, i_lk, i_lk_q, i_age_q, pw_v_q, {{pw_a_q,5'd0}}, w_bsy_q, w_lk, w_lk_q, pw_go_q, p_v_q, {{p_a_q,5'd0}},
      s1_q.v, s1_q.rd, s1_q.tch, s1_q.wr, {{s1_q.a,5'd0}}, s2_q.v, s2_q.rd, s2_q.tch, s2_q.wr, s3_q.v, s3_q.rd, s3_q.tch, s3_q.wr, {{s3_q.a,5'd0}}, s3_hit_q, s3_vd_q, s3_ref, s3_alloc, s3_wdo, rs_q, f_v_q, f_cnt_q, f_hd_q, f_sn_q, f_tl_q, wb_v_q, wb_sn_q, {{wb_a_q,5'd0}}, mc_v_q, mc_wr_q, {{mc_a_q,5'd0}}, cack_c, rdv_c);
  end
''' + t[i:])
o = sh('verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--top-module', 'caches_wrap', '-Wno-fatal', '-Wno-lint', '-DSIMULATION', '-Mdir', D + '/obj', '-o', D + '/caches', 'rtl/l1i_cache.sv', 'rtl/l1d_cache.sv', 'rtl/l2_uram_cache.sv', 'sim/ut/caches_wrap.sv', 'sim/ut/caches.cpp', cwd=D, timeout=600)
if not os.path.exists(D + '/caches'): sys.exit(o[-2500:])
o = subprocess.run([D + '/caches', clk, seed], capture_output=True, text=True).stdout.split('\n'); print('\n'.join(o))
