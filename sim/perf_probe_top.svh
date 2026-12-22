// perf_probe_top.svh — simulation-only log of uop-cache wipes by cause (included inside x86_k62_top under PERF_PROBE)
  import "DPI-C" function void perf_wipe(input int kind, input int addr);
  logic [31:0] pt_sn_a [0:3], pt_ln_a [0:3];
  always_ff @(posedge clk) begin
    pt_sn_a[0] <= {smc_snoop_line_addr, 5'd0}; pt_ln_a[0] <= {l1i_miss_line, 5'd0};
    for (int k = 1; k < 4; k++) begin pt_sn_a[k] <= pt_sn_a[k-1]; pt_ln_a[k] <= pt_ln_a[k-1]; end
    if (!rst && smc_inval_pulse) perf_wipe(0, int'(pt_sn_a[3]));
    if (!rst && ev_snoop_hit)    perf_wipe(1, {u_lsu.ev_clr_pg_q, 12'd0} + 0);
    if (!rst && smc_uc_inval)    perf_wipe(2, int'(dbg_rob_head_pc));
  end
