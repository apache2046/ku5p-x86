// perf_probe_bpu.svh — simulation-only trace of correct-path (retired) branches (included inside bpu under PERF_PROBE)
  import "DPI-C" function void perf_branch(input int pc, input int flags, input int info);
  logic [(1<<BR_TAG_BITS)-1:0] pb_misp, pb_wpath;
  int pb_wp_train;
  always_ff @(posedge clk) begin
    if (ex_br.valid) pb_misp[ex_br.br_tag] <= ex_br.mispredict;
    // (REP micro-loop iterations retire repeatedly with one tag -> distance wraps, skip those)
    if (!rst && ret_br_valid && (BR_TAG_BITS'(ret_br_tag - arch_br_alloc_ptr) < BR_TAG_BITS'(24))) begin
      logic [BR_TAG_BITS-1:0] t;
      t = arch_br_alloc_ptr;
      for (int k = 0; k < (1<<BR_TAG_BITS); k++) begin
        br_snap_t sn; br_post_t po;
        sn = br_snap_t'(br_snap_mem[t]); po = br_post_t'(br_post_mem[t]);
        perf_branch(int'(sn.br_pc), {26'd0, pb_misp[t], po.pbit, po.phr_en, po.taken, po.is_cond, po.is_internal},
                    {14'd0, sn.loop_used, sn.weak_na, sn.sc_pred, sn.tage_final, sn.tage_pred, sn.alt_pred, sn.prov, 1'b0, sn.sc_abs});
        if (t == ret_br_tag) break;
        t = t + 1'b1;
      end
    end
  end
