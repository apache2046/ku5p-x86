// perf_probe_be.svh — simulation-only top-down slot accounting (included inside ooo_backend under PERF_PROBE)
  import "DPI-C" function int  perf_on();
  import "DPI-C" function void perf_add(input int id, input int n);
  import "DPI-C" function int  perf_fe_reason();
  import "DPI-C" function void perf_flush_kind(input int k);
  import "DPI-C" function void perf_sys(input int subop, input int evec, input int cycles, input int inval, input int pc);
  int pp_sys_t0, pp_sys_op, pp_sys_ev, pp_t; logic pp_sys_act;
  always_ff @(posedge clk) begin
    if (rst) begin pp_sys_act <= 1'b0; pp_t <= 0; end
    else begin
      pp_t <= pp_t + 1;
      if (sys_u_req_v_q && !pp_sys_act) begin
        pp_sys_act <= 1'b1; pp_sys_t0 <= pp_t; pp_sys_op <= int'(sys_u_req_subop_q); pp_sys_ev <= int'(sys_u_req_evec_q);
      end else if (sys_unit_done && pp_sys_act) begin
        pp_sys_act <= 1'b0;
        if (perf_on() != 0) perf_sys(pp_sys_op, pp_sys_ev, pp_t - pp_sys_t0, int'(sys_done_inval_uc), int'(sys_u_req_pc_q));
      end
    end
  end
  int pp_rec_kind;       // 0=none, else 1+flush kind while waiting for first dispatch after a flush
  logic [ROB_BITS:0] pp_disp_uops;
  always_ff @(posedge clk) begin
    if (rst) begin
      pp_rec_kind <= 0;
    end else begin
      int lost, r, k, hd;
      logic [ROB_BITS-1:0] h;
      h    = rob_head[ROB_BITS-1:0];
      lost = 3 - int'(disp_cnt);
      k    = int'(disp_cnt);
      r    = 0;
      // remember what kind of flush we are recovering from
      if (do_flush_q) begin
        pp_rec_kind <= pmu_mmu_fl_q ? 5 : pmu_vs_fl_q ? 6 : (smc_flush_q || sys_flush_q) ? 7 :
                       br_res_q.is_internal ? 4 : br_res_q.is_cond ? 1 : br_res_q.is_ret ? 2 : 3;
        perf_flush_kind(pmu_mmu_fl_q ? 5 : pmu_vs_fl_q ? 6 : (smc_flush_q || sys_flush_q) ? 7 :
                        br_res_q.is_internal ? 4 : br_res_q.is_cond ? 1 : br_res_q.is_ret ? 2 : 3);
      end else if (disp_cnt != 2'd0) pp_rec_kind <= 0;
      if (perf_on() != 0) begin
        perf_add(0, 1);                                  // cycles
        perf_add(1, int'(disp_cnt));                     // dispatched uops
        perf_add(2, int'(ret_cnt));                      // retired uops
        if (lost != 0) begin
          if (do_flush_q)                      r = 10 + (pmu_mmu_fl_q ? 5 : pmu_vs_fl_q ? 6 : (smc_flush_q || sys_flush_q) ? 7 : br_res_q.is_internal ? 4 : br_res_q.is_cond ? 1 : br_res_q.is_ret ? 2 : 3);
          else if (pp_rec_kind != 0 && !uq_in[k].valid) r = 10 + pp_rec_kind;   // refill after flush
          else if (halted)                     r = 20;
          else if (mmu_dw_req_q || mmu_dw_busy || mmu_dw_done) r = 22;          // ROB-head page walk freeze
          else if (sys_quiesce_q && !sys_u_in_flight) r = (rob_h0_exc || scan_exc_q) ? 23 : 24; // draining for walk/exc vs sys op
          else if (pipe_freeze_sys)            r = 21;                          // sys_unit running
          else if (smc_st != SMC_IDLE)         r = 25;
          else if (!uq_in[k].valid)            r = 30 + perf_fe_reason();       // true frontend starvation
          else if (3'(k) >= rob_cap)           r = 50;
          else if (cum_prd[k] > ifl_cap)       r = 51;
          else if (cum_flg[k] > ffl_cap)       r = 52;
          else if (cum_cf[k] > cffl_cap)       r = 53;
          else if (cum_fprd[k] > fpfl_cap || cum_fpcc[k] > fpccfl_cap || cum_fpcw[k] > fpcwfl_cap) r = 54;
          else if (p_ckpt[k] && !ckpt_free_found) r = 55;
          else if (cum_ld[k] > lq_cap)         r = 56;
          else if (cum_st[k] > sq_cap)         r = 57;
          else if (cum_iq0[k] > iq0_cap)       r = 58;
          else if (cum_iq1[k] > iq1_cap)       r = 59;
          else if (cum_iq2[k] > iq2_cap)       r = 60;
          else if (cum_iql[k] > iql_cap)       r = 61;
          else if (cum_iqs[k] > iqs_cap)       r = 62;
          else if (cum_iqf0[k] > iqf0_cap || cum_iqf1[k] > iqf1_cap) r = 63;
          else                                 r = 64;                          // ckpt pairing / prd2 rules
          perf_add(r, lost);
        end
        // why is the ROB head not retiring?
        if (ret_cnt == 2'd0) begin
          if (rob_cnt == '0)                   hd = 70;
          else if (rob_h0_exc || (sys_mode && scan_exc_q)) hd = 71;
          else if (rob_h0.is_sys)              hd = 72;
          else if (rob_done_v[h])              hd = 73;                         // done but blocked (atomic group/smc/...)
          else if (rob_h0.is_ld)               hd = 74;
          else if (rob_h0.is_st)               hd = 75;
          else if (rob_h0.is_branch)           hd = 76;
          else if (rob_h0.fprd_en)             hd = 77;
          else                                 hd = 78;
          perf_add(hd, 1);
        end
        perf_add(80 + (int'(rob_cnt) >> 3), 1);          // ROB occupancy histogram (8 bins)
        // issue-stage pressure
        begin
          int n0, n1, n2, nl, ns;
          n0 = 0; n1 = 0; n2 = 0; nl = 0; ns = 0;
          for (int i = 0; i < 8; i++) begin
            if (iq_alu0[i].valid && iq_alu0[i].rdy1 && iq_alu0[i].rdy2 && iq_alu0[i].rdy_flg && iq_alu0[i].rdy_cf) n0++;
            if (iq_alu1[i].valid && iq_alu1[i].rdy1 && iq_alu1[i].rdy2 && iq_alu1[i].rdy_flg && iq_alu1[i].rdy_cf) n1++;
            if (iq_alu2[i].valid && iq_alu2[i].rdy1 && iq_alu2[i].rdy2 && iq_alu2[i].rdy_flg && iq_alu2[i].rdy_cf) n2++;
            if (iq_ld[i].valid && iq_ld[i].rdy1 && iq_ld[i].rdy2) nl++;
            if (iq_st[i].valid && iq_st[i].rdy1 && iq_st[i].rdy2) ns++;
          end
          perf_add(90, n0 > 1 ? n0 - 1 : 0); perf_add(91, n1 > 1 ? n1 - 1 : 0); perf_add(92, n2 > 1 ? n2 - 1 : 0);
          perf_add(93, nl > 1 ? nl - 1 : 0); perf_add(94, ns > 1 ? ns - 1 : 0);
          perf_add(95, (spec_any_active && nl > 0) ? 1 : 0);        // load issue blocked by D-TLB refill
          perf_add(96, (sel0_v ? 1 : 0)); perf_add(97, (sel1_v ? 1 : 0)); perf_add(98, (sel2_v ? 1 : 0)); perf_add(99, (sel_ld_v ? 1 : 0)); perf_add(100, (sel_st_v ? 1 : 0));
          // load-balance loss: some ALU queue has >=2 ready while another ALU port idles
          perf_add(101, ((n0 > 1 || n1 > 1 || n2 > 1) && (n0 == 0 || n1 == 0 || n2 == 0)) ? 1 : 0);
        end
        // D-TLB events
        perf_add(102, (agu_ld_tlb_miss && !exm_ld_flushed) ? 1 : 0);
        perf_add(103, (agu_ld_tlb_miss && !exm_ld_flushed && !ld_spec_take) ? 1 : 0);
        perf_add(104, (agu_st_tlb_miss && !exm_st_flushed) ? 1 : 0);
        perf_add(105, (agu_st_tlb_miss && !exm_st_flushed && !st_spec_take) ? 1 : 0);
        perf_add(106, (exm_ld_q.valid && !exm_ld_flushed) ? 1 : 0);
        perf_add(107, (exm_st_q.valid && !exm_st_flushed) ? 1 : 0);
        perf_add(108, (spec_ld_v_q && spec_ld_miss_q) ? 1 : 0);
        perf_add(109, (spec_st_v_q && spec_st_miss_q) ? 1 : 0);
        perf_add(110, (agu_ld_tlb_miss && !exm_ld_flushed && agu_ld_cross) ? 1 : 0);
        perf_add(111, (agu_st_tlb_miss && !exm_st_flushed && agu_st_cross) ? 1 : 0);
        perf_add(112, spec_any_active ? 1 : 0);
        perf_add(113, mmu_retry_flush ? 1 : 0);
      end
    end
  end
