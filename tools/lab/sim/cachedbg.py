"""cachedbg.py <tree> <seed> <line address hex> <clocks> [lines] [first clock]: the module bench of the caches with a trace of every event for one line's set (L2) and line (L1D)"""
import os, re, shutil, subprocess, sys
from ku import *
R, seed, la, clk = sys.argv[1:5]; n = int(sys.argv[5]) if len(sys.argv) > 5 else 60; t0 = int(sys.argv[6]) if len(sys.argv) > 6 else 0; L = int(la, 16) >> 5
D = S + '/v/cdbg'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/rtl'); os.makedirs(D + '/sim')
for f in ('l1i_cache', 'l1d_cache', 'l2_uram_cache'): shutil.copy(f'{R}/rtl/{f}.sv', D + '/rtl/')
shutil.copytree(R + '/sim/ut', D + '/sim/ut', ignore=shutil.ignore_patterns('obj*'))
def app(f, code):
    p = f'{D}/rtl/{f}.sv'; t = open(p).read(); i = t.rindex('endmodule'); open(p, 'w').write(t[:i] + code + t[i:])
LL = f"27'h{L:x}"
app('l2_uram_cache', f'''
  int unsigned tc; always_ff @(posedge clk) begin tc <= rst ? 0 : tc + 1;
    if (!rst && tc >= {t0}) begin
      if (d_req && d_wr && !pw_v_q && d_addr[17:5] == {L & 8191}) $display("%0d L2 posted write %h data %h", tc, {{d_addr, 5'd0}}, d_wdata);
      if (s3_q.v && s3_q.a[17:5] == {L & 8191}) $display("%0d L2 S3 %h rd=%b i=%b l1pf=%b tch=%b wr=%b str=%b | hit=%b way=%0d vd=%b | alloc=%b wdo=%b evict=%b rhit=%b | fcnt=%0d wb=%b tags=%h data=%h", tc, {{s3_q.a, 5'd0}}, s3_q.rd, s3_q.i, s3_q.l1pf, s3_q.tch, s3_q.wr, s3_q.str, s3_hit_q, s3_way_q, s3_vd_q, s3_alloc, s3_wdo, s3_evict, s3_rhit, f_cnt_q, wb_v_q, s3_tags_q, dout_sel);
      if (rdv_c && f_a_q[f_hd_q[1:0]][17:5] == {L & 8191}) $display("%0d L2 fill %h way %0d data %h", tc, {{f_a_q[f_hd_q[1:0]], 5'd0}}, f_w_q[f_hd_q[1:0]], mem_rdata);
      if (|uram_we_q && uram_wa0_q == {L & 8191}) $display("%0d L2 URAM write way %b data %h", tc, uram_we_q, uram_wd_q);
      if (d_ack && d_addr == {LL}) $display("%0d L2 D ack %h wack=%b fill=%b pfm=%b data %h", tc, {{d_addr, 5'd0}}, d_wack_q, fill_dm_q, d_pf_miss, d_rdata);
      if (mem_req && cack_c && mem_addr == {LL}) $display("%0d L2 command %h wr=%b data %h", tc, {{mem_addr, 5'd0}}, mem_wr, mem_wdata);
    end end
''')
app('l1d_cache', f'''
  int unsigned tc; always_ff @(posedge clk) begin tc <= rst ? 0 : tc + 1;
    if (!rst && tc >= {t0}) begin
      if (state == DC_REFILL_WR && miss_addr_q[31:5] == {LL}) $display("%0d L1D install way %0d sgb=%b nofetch=%b wbdirty=%b pf=%b buf %h", tc, miss_way_q, miss_is_sgb_q, miss_nofetch_q, miss_wb_dirty_q, miss_is_pf_q, refill_buf);
      if (st_ack && st_eff_addr[31:5] == {LL}) $display("%0d L1D store %h %h be %b state %0d", tc, st_eff_addr, st_wdata, st_be, state);
      if (ld_resp_valid && ld_s1_addr[31:5] == {LL}) $display("%0d L1D load %h hit=%b data %h state %0d", tc, ld_s1_addr, ld_resp_hit, ld_resp_rdata64, state);
      if (wb_v_q && wb_addr_q == {LL} && !wbv1) $display("%0d L1D write-back buffer %h data %h", tc, {{wb_addr_q, 5'd0}}, wb_data_q); wbv1 <= wb_v_q && wb_addr_q == {LL};
      if (l2_req && !l2_wr && l2_addr == {LL} && !rq1) $display("%0d L1D asks for %h pf=%b", tc, {{l2_addr, 5'd0}}, l2_is_pf); rq1 <= l2_req && !l2_wr && l2_addr == {LL};
    end end
  logic wbv1, rq1;
''')
app('l1i_cache', f'''
  int unsigned tc; logic was; always_ff @(posedge clk) begin tc <= rst ? 0 : tc + 1; was <= (state == IC_MISS_REQ) && miss_line_q == {LL};
    if (!rst && tc >= {t0} && miss_line_q == {LL}) begin
      if (state == IC_MISS_REQ && !was) $display("%0d L1I miss %h", tc, {{miss_line_q, 5'd0}});
      if (state == IC_MISS_REQ && (l2_ack || dc_hit_ack || dc_wb_line || (dc_checked && l2_got_q))) $display("%0d L1I l2_ack=%b dc_hit=%b dc_checked=%b dc_wb_line=%b | l2_got=%b dc_got=%b stale=%b data %h", tc, l2_ack, dc_hit_ack, dc_checked, dc_wb_line, l2_got_q, dc_got_q, l2_stale_q, l2_rdata);
      if (state == IC_REFILL) $display("%0d L1I refill %h snooped=%b", tc, refill_buf, miss_snooped_q);
    end
    if (!rst && tc >= {t0} && snoop_valid && snoop_line_addr == {LL}) $display("%0d L1I snoop of the line", tc);
  end
''')
app('l1d_cache', f'''
  int unsigned tb; always_ff @(posedge clk) begin tb <= rst ? 0 : tb + 1;
    if (!rst && tb >= {t0}) begin
      if (dp_we && dp_wi == {L & 1023}) $display("%0d SET dp write %b (dirty %b) state %0d", tb, dp_wd, dp_wd[6:3], state);
      if (state == DC_REFILL_WR && miss_addr_q[14:5] == {L & 1023}) $display("%0d SET install %h way %0d evict=%b etag=%h dp_q=%b sgb=%b pf=%b wbdirty=%b", tb, {{miss_addr_q[31:5], 5'd0}}, miss_way_q, miss_evict_q, evict_tag_q, miss_dp_q, miss_is_sgb_q, miss_is_pf_q, miss_wb_dirty_q);
      if (state == DC_IDLE && ld_s1_miss && ld_s1_addr[14:5] == {L & 1023}) $display("%0d SET load miss %h way %0d evict=%b etag=%h dp_eff=%b col=%b", tb, ld_s1_addr, ld_s1_mway, ld_s1_evict, ld_s1_etag, ld_dp_eff, ld_s1_st_col_q);
      if (st_ack && st_eff_addr[14:5] == {L & 1023}) $display("%0d SET store %h be %b state %0d eff_hit=%b sgbhit=%b", tb, st_eff_addr, st_be, state, st_eff_hit, st_sgb_hit);
      if (sgb_s1_v_q && sgb_line_q[14:5] == {L & 1023}) $display("%0d SET sgb probe %h full=%b dp_eff=%b vic data", tb, {{sgb_line_q, 5'd0}}, sgb_full_q, st_dp_eff);
      if (pf_s1_v_q && pf_s1_addr_q[14:5] == {L & 1023}) $display("%0d SET prefetch probe %h clean=%b way %0d dp_eff=%b any=%b state=%0d", tb, {{pf_s1_addr_q, 5'd0}}, pf_clean_mask, pf_clean_way, st_dp_eff, st_s1_any_h, state);
    end end
''')
# ST+
app('l1d_cache', '''
  int unsigned ts; always_ff @(posedge clk) begin ts <= rst ? 0 : ts + 1;
    if (!rst && ts >= 1188250 && ts <= 1188269) $display("%0d STS st=%0d st_req=%b %h sys=%b | s1 v=%b %h | idx %h rep=%b sgbp=%b pfp=%b | h=%b%b%b%b eff=%b dpeff=%b fwd=%b | l2 req=%b wr=%b ack=%b miss=%b | ld req=%b %h s1v=%b miss=%b | wbv=%b infl=%b hum=%b sgbs1=%b pfs1=%b icw=%b", ts, state, st_req, st_addr, sys_use_l1d_in, st_s1_v_q, st_s1_addr_q, st_idx, st_rep_q, sgb_probe_s0, pf_probe_s0,
      st_s1_h3, st_s1_h2, st_s1_h1, st_s1_h0, st_eff_hit, st_dp_eff, dp_fwd_v_q, l2_req, l2_wr, l2_ack, l2_pf_miss, ld_req, ld_addr, ld_s1_valid, ld_s1_miss, wb_v_q, wb_inflight_q, hum_ready_q, sgb_s1_v_q, pf_s1_v_q, ic_wait);
    end
''')
# ST-
o = sh('verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--top-module', 'caches_wrap', '-Wno-fatal', '-Wno-lint', '-DSIMULATION', '-Mdir', D + '/obj', '-o', D + '/caches', 'rtl/l1i_cache.sv', 'rtl/l1d_cache.sv', 'rtl/l2_uram_cache.sv', 'sim/ut/caches_wrap.sv', 'sim/ut/caches.cpp', cwd=D, timeout=600)
if not os.path.exists(D + '/caches'): sys.exit(o[-2500:])
o = subprocess.run([D + '/caches', clk, seed], capture_output=True, text=True).stdout.split('\n'); i = next((k for k, l in enumerate(o) if 'WRONG' in l), len(o)); print('\n'.join(x[:330] for x in o[max(0, i - n):i + 3]))
