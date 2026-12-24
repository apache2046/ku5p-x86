// caches_wrap.sv - L1I + L1D + L2 wired as in x86_k62_top, with one master on the system / page walk / DMA bridge.
// Driven by sim/ut/caches.cpp (random loads, stores, fetches, DMA against a reference memory).
module caches_wrap (
  input  logic         clk, rst,
  input  logic         ld_req,  input  logic [31:0] ld_addr,
  output logic         ld_v, ld_hit, output logic [63:0] ld_data,
  output logic         lsu_busy, hum_ready, output logic [9:0] hum_set, output logic refill_done, quiet_busy,
  input  logic         st_req,  input  logic [31:0] st_addr, st_lo, st_hi, input logic [3:0] st_be, st_hbe, output logic st_ack,
  input  logic         f1_req,  input  logic [31:0] f1_addr,
  output logic         f2_v, f2_hit, output logic [255:0] f2_line, output logic [95:0] f2_pd, output logic [31:0] f2_addr, output logic miss_busy, miss_act,
  output logic [31:5]  miss_line, input logic sq_hits_ic,
  input  logic         b_req, b_wr, input logic [31:0] b_addr, b_wdata, input logic [3:0] b_be, output logic b_ack, output logic [31:0] b_rdata, output logic b_use,
  output logic         mem_req, mem_wr, output logic [31:5] mem_addr, output logic [255:0] mem_wdata,
  input  logic         mem_ack, input logic [255:0] mem_rdata, input logic mem_pipe_en, mem_cmd_ack, mem_rd_valid,
  output logic         smc_pulse, output logic [31:0] n_ic_miss, n_ld_miss, n_l2_miss
);
  logic l1d_ld_req, l1d_st_req, l1d_st_ack, rv, rh; logic [31:0] l1d_ld_addr, l1d_st_addr, l1d_st_lo, l1d_st_hi, r32; logic [3:0] l1d_st_be, l1d_st_hbe; logic [63:0] r64;
  logic sn_v; logic [31:5] sn_a; logic ic_req, ic_chk, ic_hit; logic [255:0] ic_data;
  logic d_req, d_wr, d_pf, d_ack, d_may, d_pfm; logic [31:5] d_addr; logic [255:0] d_wd, d_rd;
  logic i_req, i_ack; logic [31:5] i_addr; logic [255:0] i_rd; logic hpv; logic [31:5] hpa; logic wb_line_q;

  // the bridge of x86_k62_top (SM_*)
  typedef enum logic [2:0] { SM_IDLE, SM_LD_S1, SM_LD_MISS, SM_ST_WAIT, SM_ST_DONE, SM_LD_DONE } sm_t;
  sm_t sm; logic s_ld, s_st;
  assign b_use = (b_req && !hum_ready) || (sm != SM_IDLE);
  assign s_ld  = !quiet_busy && ((sm == SM_LD_MISS) || ((sm == SM_IDLE) && b_req && !b_wr));
  assign s_st  = !quiet_busy && (sm == SM_IDLE) && b_req && b_wr;
  assign b_ack = (sm == SM_ST_DONE) || (sm == SM_LD_DONE);
  always_ff @(posedge clk) begin
    if (rst) begin sm <= SM_IDLE; b_rdata <= '0; end
    else case (sm)
      SM_IDLE:    if (b_req && !quiet_busy) sm <= !b_wr ? SM_LD_S1 : l1d_st_ack ? SM_ST_DONE : SM_ST_WAIT;
      SM_ST_WAIT: if (l1d_st_ack) sm <= SM_ST_DONE;
      SM_LD_S1:   if (rv && rh) begin b_rdata <= r32; sm <= SM_LD_DONE; end else sm <= SM_LD_MISS;
      SM_LD_MISS: if (!quiet_busy) sm <= SM_LD_S1;
      default:    sm <= SM_IDLE;
    endcase
  end
  assign l1d_ld_req = b_use ? s_ld : ld_req;     assign l1d_ld_addr = b_use ? b_addr : ld_addr;
  assign l1d_st_req = b_use ? s_st : st_req;     assign l1d_st_addr = b_use ? b_addr : st_addr;
  assign l1d_st_lo  = b_use ? b_wdata : st_lo;   assign l1d_st_hi   = b_use ? 32'd0 : st_hi;
  assign l1d_st_be  = b_use ? b_be : st_be;      assign l1d_st_hbe  = b_use ? 4'd0 : st_hbe;
  assign st_ack = l1d_st_ack && !b_use; assign ld_v = rv && (sm == SM_IDLE); assign ld_hit = rh; assign ld_data = r64;

  always_ff @(posedge clk) wb_line_q <= ic_req && d_req && d_wr && (d_addr == i_addr);

  l1i_cache u_l1i (.clk, .rst, .f1_req, .f1_addr, .f2_valid(f2_v), .f2_hit, .f2_line, .f2_addr, .miss_busy, .snoop_valid(sn_v), .snoop_line_addr(sn_a),
    .f2_pd,
    .smc_inval_pulse(smc_pulse), .evict_inval_pulse(), .meta_we_out(), .meta_wi_out(), .meta_wd_out(), .miss_active_out(miss_act), .miss_line_out(miss_line), .evict_line_out(),
    .l2_req(i_req), .l2_addr(i_addr), .l2_ack(i_ack), .l2_rdata(i_rd), .dc_req(ic_req), .dc_checked(ic_chk), .dc_hit_ack(ic_hit), .dc_rdata(ic_data), .dc_wb_line(wb_line_q),
    .refill_busy(),
    .cnt_hits(), .cnt_misses(n_ic_miss));
  l1d_cache u_l1d (.clk, .rst, .ld_req(l1d_ld_req), .ld_addr(l1d_ld_addr), .ld_resp_valid(rv), .ld_resp_hit(rh), .ld_resp_rdata(r32), .ld_resp_rdata64(r64),
    .st_req(l1d_st_req), .st_addr(l1d_st_addr), .st_wdata(l1d_st_lo), .st_be(l1d_st_be), .st_hi_wdata(l1d_st_hi), .st_hi_be(l1d_st_hbe), .st_ack(l1d_st_ack),
    .sys_use_l1d_in(b_use), .busy(), .lsu_busy, .quiet_busy, .hum_ready, .hum_miss_set(hum_set), .refill_done, .hum_pf_valid(hpv), .hum_pf_addr(hpa),
    .snoop_valid(sn_v), .snoop_line_addr(sn_a), .sq_empty_in(!sq_hits_ic), .ic_snoop_req(ic_req), .ic_snoop_addr(i_addr), .ic_snoop_checked(ic_chk), .ic_snoop_hit_ack(ic_hit), .ic_snoop_rdata(ic_data),
    .l2_req(d_req), .l2_wr(d_wr), .l2_is_pf(d_pf), .l2_addr(d_addr), .l2_wdata(d_wd), .l2_ack(d_ack), .l2_ack_may(d_may), .l2_pf_miss(d_pfm), .l2_rdata(d_rd),
    .cnt_ld_hits(), .cnt_ld_misses(n_ld_miss), .cnt_st_hits(), .cnt_st_misses(), .pmu_l1d_miss_cyc(), .pmu_hum_hit());
  l2_uram_cache u_l2 (.clk, .rst, .d_req, .d_wr, .d_is_pf(d_pf), .d_addr, .d_wdata(d_wd), .d_ack, .d_ack_may(d_may), .d_pf_miss(d_pfm), .d_rdata(d_rd), .hum_pf_valid(hpv), .hum_pf_addr(hpa),
    .i_req, .i_addr, .i_ack, .i_rdata(i_rd), .mem_req, .mem_wr, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata, .mem_pipe_en, .mem_cmd_ack, .mem_rd_valid,
    .cnt_l2_hits(), .cnt_l2_misses(n_l2_miss), .pmu_l2_miss_cyc());
endmodule
