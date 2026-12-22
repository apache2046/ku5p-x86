// perf_probe_fe.svh — simulation-only frontend starvation classifier (included inside fetch_decode under PERF_PROBE)
  import "DPI-C" function int  perf_on();
  import "DPI-C" function void perf_add(input int id, input int n);
  import "DPI-C" function void perf_set_fe(input int r);
  import "DPI-C" function void perf_uc_ev(input int pc, input int kind);   // 0 = UC F1 miss, 1 = line fill, 2 = non-cacheable packet, 3 = builder line dropped
  int pf_since_redir;
  logic pf_last_d2r;
  always_ff @(posedge clk) begin
    if (rst) begin pf_since_redir <= 0; pf_last_d2r <= 1'b0; end
    else begin
      int r;
      if (d2_redirect || uc_bpu_override) pf_since_redir <= 1; else if (pf_since_redir != 0 && pf_since_redir < 9) pf_since_redir <= pf_since_redir + 1; else pf_since_redir <= 0;
      if (d2_redirect) pf_last_d2r <= 1'b1; else if (uc_bpu_override) pf_last_d2r <= 1'b0;
      if (redirect_valid)                         r = 0;
      else if (!if_tlb_ok)                        r = 1;                 // I-TLB miss
      else if (l1i_miss_busy)                     r = 2;                 // L1I miss (or fetch in flight)
      else if (pf_since_redir != 0 && pf_last_d2r) r = 3;                // decode-stage redirect bubble (FTB miss/override in DEC)
      else if (pf_since_redir != 0)               r = 4;                 // UC-mode BPU override bubble
      else if (!uc_mode_q)                        r = 5;                 // legacy decode bandwidth
      else if (uc_fill_busy)                      r = 6;                 // UC lookup blocked by fill drain
      else if (!uc_f1_hit_eff)                    r = 7;                 // UC miss -> switching to DEC
      else                                        r = 8;                 // UC streaming (short lines / ramp)
      perf_set_fe(r);
      if (perf_on() != 0) begin
        perf_add(120 + r, 1);
        perf_add(130, uc_f2_valid ? 1 : 0); perf_add(131, uc_f2_valid ? int'(uc_f2_cnt) : 0);
        perf_add(132, (d3_from_dec && d3_n != 3'd0 && !d3_stall) ? int'(d3_n) : 0);
        perf_add(133, uc_f1_miss ? 1 : 0); perf_add(134, d2_redirect ? 1 : 0); perf_add(135, uc_bpu_override ? 1 : 0);
        perf_add(136, (smc_inval || uc_evict_inval) ? 1 : 0); perf_add(137, uc_wr_en ? 1 : 0);
        perf_add(138, uc_mode_q ? 0 : 1);
      end
      if (uc_f1_miss && if_tlb_ok && f1_uc_miss_req) perf_uc_ev(int'(f1_pc), 0);
      if (uc_wr_en) perf_uc_ev(int'(uc_c_start_pc), 1);
      if (d3_fire && !d3_pkt_cache) perf_uc_ev(int'(d3_start_pc), 2);
      if (uc_b_valid && (smc_inval || uc_evict_inval || uc_f2_valid || uc_bpu_override || (dec_want_uc && dec_pipe_empty) || redirect_valid)) perf_uc_ev(int'(uc_b_start_pc), 3);
      if (perf_on() != 0) begin
      end
    end
  end
