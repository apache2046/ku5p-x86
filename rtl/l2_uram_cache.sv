// ============================================================================
// l2_uram_cache.sv — v6.4 1 MiB 4-Way Speculative Parallel-Tag/URAM L2
// - 3-Cycle L2 Read Hit (fires all 4 URAM ways speculatively w/ l2_tags BRAM).
// - v6.4 1-Cycle Posted L1D Writeback Ack (`d_wr_ack_q` on S_TAG_WAIT -> kills L1D DC_WB_WAIT!).
// - v6.4 L1D L2-Hit-Only Prefetch Abort (`d_is_pf`/`d_pf_miss` -> immediate abort + handoff to L2 DDR4 ring!).
// - v6.4 4-In-Flight Pipelined DDR4 Reads (`rd0` + 3-slot `bg_ring` w/ exact 4-bit in-order `infl_q` FIFO!).
// - v6.4 4-Stream Signed Stride Prefetcher (`[-64..+63]` lines within 4 KiB page, degree=2) + 2-entry HUM FIFO!
// ============================================================================
module l2_uram_cache (
  input  logic         clk,
  input  logic         rst,

  // L1D port (higher priority)
  input  logic         d_req,
  input  logic         d_wr,
  input  logic         d_is_pf,       // v6.4: 1=L1D L2-hit-only prefetch (abort on L2 miss!)
  input  logic [31:5]  d_addr,
  input  logic [255:0] d_wdata,
  output logic         d_ack,
  output logic         d_pf_miss,     // v6.4: 1 w/ d_ack -> L1D prefetch missed L2 (aborted)
  output logic [255:0] d_rdata,

  // High-priority 2nd-Demand-Miss MLP Prefetch Hint from L1D Hit-Under-Miss
  input  logic         hum_pf_valid,
  input  logic [31:5]  hum_pf_addr,

  // L1I port
  input  logic         i_req,
  input  logic [31:5]  i_addr,
  output logic         i_ack,
  output logic [255:0] i_rdata,

  // External Backing Memory (DDR4 / System RAM) 256-bit Port
  output logic         mem_req,
  output logic         mem_wr,
  output logic [31:5]  mem_addr,
  output logic [255:0] mem_wdata,
  input  logic         mem_ack,
  input  logic [255:0] mem_rdata,
  input  logic         mem_pipe_en,
  input  logic         mem_cmd_ack,
  input  logic         mem_rd_valid,

  // Performance Counters & Hardware PMU
  output logic [31:0]  cnt_l2_hits,
  output logic [31:0]  cnt_l2_misses,
  output logic         pmu_l2_miss_cyc
);
  localparam int SETS     = 8192;
  localparam int IDX_BITS = 13; // addr[17:5]
  localparam int TAG_BITS = 14; // addr[31:18]

  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w0 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w1 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w2 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w3 [0:SETS-1];

  (* ram_style = "block", cascade_height = 1 *) logic [63:0]  l2_tags [0:SETS-1];
  (* ram_style = "block" *)                     logic [2:0]   l2_plru [0:SETS-1];

  typedef enum logic [3:0] {
    S_RESET_SCRUB = 4'd0,
    S_IDLE        = 4'd1,
    S_TAG_WAIT    = 4'd2,
    S_TAG_CMP     = 4'd3,
    S_URAM_WR     = 4'd4,
    S_URAM_RD2    = 4'd5,
    S_EVICT_RD2   = 4'd6,
    S_EVICT_WB    = 4'd7,
    S_WB_DRAIN    = 4'd8,
    S_MEM_RD      = 4'd9,
    S_INSTALL     = 4'd10,
    S_BG_INSTALL  = 4'd11,
    S_PF_SEND     = 4'd12
  } state_t;
  state_t state;

  typedef enum logic [2:0] {
    BG_IDLE = 3'd0,
    BG_TAG0 = 3'd1,
    BG_TAG1 = 3'd2,
    BG_CMP  = 3'd3,
    BG_SEND = 3'd4
  } bg_st_t;
  bg_st_t bg_st_q;

  function automatic logic [1:0] inc3(input logic [1:0] x);
    return (x == 2'd2) ? 2'd0 : (x + 2'd1);
  endfunction

  logic [IDX_BITS-1:0] scrub_cnt;
  logic                req_owner_d;
  logic                req_is_pf_q;   // 1=L2 internal background prefetch (no L1 ack!)
  logic                req_is_l1pf_q; // 1=L1D L2-hit-only prefetch (abort on L2 miss!)
  logic                req_wr_q;
  logic                d_wr_ack_q;    // 1-cycle registered Posted L1D WB Ack!
  logic [31:5]         req_addr_q;
  logic [255:0]        req_wdata_q;
  logic [1:0]          sel_way_q;
  logic [TAG_BITS-1:0] evict_tag_q;
  logic [255:0]        evict_line_q;
  logic [255:0]        fill_line_q;
  logic [2:0]          cur_plru_q;
  logic [63:0]         req_tags_q;

  // 1-Entry Non-Blocking L2 Victim Writeback Buffer
  logic                wb_v_q;
  logic [31:5]         wb_addr_q;
  logic [255:0]        wb_data_q;

  // v6.4: 4-In-Flight Pipelined DDR4 Read Tracking (`rd0` + 3-Slot `bg_ring` + Exact 4-Bit `infl_q` FIFO!)
  logic                rd0_sent_q, rd0_done_q;
  logic [3:0]          infl_is_bg_q;
  logic [1:0]          infl_head_q, infl_tail_q;

  logic [2:0]          bg_v_q, bg_data_v_q;
  logic [1:0]          bg_head_q, bg_rx_q, bg_tail_q;
  logic [31:5]         bg_addr_q [0:2];
  logic [1:0]          bg_way_q  [0:2];
  logic [2:0]          bg_plru_q [0:2];
  logic [63:0]         bg_tags_q [0:2];
  logic [255:0]        bg_data_q [0:2];

  // Staging registers for current BG_TAG0..BG_SEND or S_PF_SEND candidate
  logic [31:5]         bg_cand_addr_q;
  logic [1:0]          bg_cand_way_q;
  logic [2:0]          bg_cand_plru_q;
  logic [63:0]         bg_cand_tags_q;

  // High-Priority 2-Entry L1D Hit-Under-Miss 2nd-Demand-Miss FIFO
  logic [1:0]          hum_v_q;
  logic                hum_hd_q;
  logic [31:5]         hum_addr_q [0:1];
  logic                last_l2_miss_q; // gate S_IDLE hum probes on L2-cold phases (0 overhead on L2-hot!)
  wire                 hum_any_v    = |hum_v_q;
  wire                 hum_rd_slot  = hum_v_q[hum_hd_q] ? hum_hd_q : ~hum_hd_q;
  wire [31:5]          hum_rd_addr  = hum_addr_q[hum_rd_slot];

  // 4-Stream Signed Stride Prefetcher ([-64..+63] lines within 4 KiB page, degree=2) + 4-Entry PF Queue
  // v7: sequential streams (+/-1 line) keep up to 3 lines in flight: str_pf_addr_q = farthest line requested so far
  // Pipeline match in S_TAG_WAIT -> str_match_q/ms_q/st8_q + 10b page-local o1/o2 in S_TAG_CMP (24L -> 6L, -4.1 ns!)
  logic [31:5]         str_last_q   [0:3];
  logic signed [7:0]   str_stride_q [0:3];
  logic [1:0]          str_conf_q   [0:3];
  logic [3:0]          str_pf_v_q;
  logic [31:5]         str_pf_addr_q[0:3];
  logic [1:0]          str_rr_q;
  logic                str_match_q, str_dup_q;
  logic                str_win_q;       // matched stream is active and its far pointer lies in the page of this request
  logic [11:5]         str_far_q;       // far pointer of the matched stream
  logic                req_is_str_q;    // current internal prefetch came from the stride queue (not an L1D hint)
  logic [1:0]          str_ms_q;
  logic signed [7:0]   str_st8_q;

  logic [3:0]          pf_v_q;
  logic [1:0]          pf_hd_q, pf_tl_q;
  logic [31:5]         pf_addr_q [0:3];
  wire                 pf_any_v    = |pf_v_q;
  wire [1:0]           pf_rd_slot  = pf_v_q[pf_hd_q] ? pf_hd_q :
                                     pf_v_q[pf_hd_q + 2'd1] ? (pf_hd_q + 2'd1) :
                                     pf_v_q[pf_hd_q + 2'd2] ? (pf_hd_q + 2'd2) : (pf_hd_q + 2'd3);
  wire [31:5]          pf_rd_addr  = pf_addr_q[pf_rd_slot];

  function automatic logic bg_set_haz(input logic [12:0] idx);
    return (bg_v_q[0] && (bg_addr_q[0][17:5] == idx)) ||
           (bg_v_q[1] && (bg_addr_q[1][17:5] == idx)) ||
           (bg_v_q[2] && (bg_addr_q[2][17:5] == idx));
  endfunction

  wire bg_inst_now = bg_v_q[bg_head_q] && bg_data_v_q[bg_head_q];
  wire bg_has_slot = !bg_v_q[bg_tail_q];
  wire d_wb_haz    = wb_v_q && (d_addr == wb_addr_q);
  wire i_wb_haz    = wb_v_q && (i_addr == wb_addr_q);
  wire d_bg_haz    = bg_set_haz(d_addr[17:5]);
  wire i_bg_haz    = bg_set_haz(i_addr[17:5]);
  wire d_can_go    = d_req && !d_wr_ack_q && !d_wb_haz && !d_bg_haz;
  wire i_can_go    = i_req && !i_wb_haz && !i_bg_haz;
  wire hum_can_go  = last_l2_miss_q && hum_any_v && !bg_set_haz(hum_rd_addr[17:5]) && !(wb_v_q && (hum_rd_addr == wb_addr_q));
  wire pf_can_go   = pf_any_v  && !bg_set_haz(pf_rd_addr[17:5])  && !(wb_v_q && (pf_rd_addr  == wb_addr_q));
  // The L1 requests are absent or wait for a line that is already on its way: use the idle tag pipeline for prefetches
  wire l1_quiet    = (!d_req || d_bg_haz) && (!i_req || i_bg_haz);

  // Tag BRAM with 2-stage output register + Dedicated 1x RAMB36E2 SDP PLRU BRAM
  logic [63:0]         tag_rd_r1, tag_rd_r2;
  logic                tag_we;
  logic [IDX_BITS-1:0] tag_widx;
  logic [63:0]         tag_wdata;
  logic [2:0]          plru_rd_q;
  logic                plru_we;
  logic [IDX_BITS-1:0] plru_widx;
  logic [2:0]          plru_wdata;
  wire  [IDX_BITS-1:0] idle_idx = d_can_go   ? d_addr[17:5]      :
                                  i_can_go   ? i_addr[17:5]      :
                                  hum_can_go ? hum_rd_addr[17:5] : pf_rd_addr[17:5];
  wire  [IDX_BITS-1:0] tag_ridx = (state == S_IDLE) ? idle_idx :
                                  ((state == S_MEM_RD) && (bg_st_q != BG_IDLE)) ? bg_cand_addr_q[17:5] :
                                  req_addr_q[17:5];
  wire  [IDX_BITS-1:0] plru_ridx = ((state == S_MEM_RD) && (bg_st_q == BG_TAG1))
                                   ? bg_cand_addr_q[17:5] : req_addr_q[17:5];

  always_ff @(posedge clk) begin
    if (tag_we) l2_tags[tag_widx] <= tag_wdata;
    tag_rd_r1 <= l2_tags[tag_ridx];
    tag_rd_r2 <= tag_rd_r1;
    if (plru_we) l2_plru[plru_widx] <= plru_wdata;
    plru_rd_q <= l2_plru[plru_ridx];
  end

  (* max_fanout = 8 *)  logic [3:0]          uram_en_q;
  (* max_fanout = 8 *)  logic [3:0]          uram_we_q;
  (* max_fanout = 8 *)  logic [IDX_BITS-1:0] uram_addr_w0_q, uram_addr_w1_q;
  (* max_fanout = 8 *)  logic [IDX_BITS-1:0] uram_addr_w2_q, uram_addr_w3_q;
  (* max_fanout = 32 *) logic [255:0]        uram_wdata_q;

  logic [255:0] dout_w0_r1, dout_w1_r1, dout_w2_r1, dout_w3_r1;
  logic [255:0] dout_w0_r2, dout_w1_r2, dout_w2_r2, dout_w3_r2;

  always_ff @(posedge clk) begin
    if (uram_en_q[0]) begin
      if (uram_we_q[0]) l2_data_w0[uram_addr_w0_q] <= uram_wdata_q;
      else              dout_w0_r1                 <= l2_data_w0[uram_addr_w0_q];
    end
    if (uram_en_q[1]) begin
      if (uram_we_q[1]) l2_data_w1[uram_addr_w1_q] <= uram_wdata_q;
      else              dout_w1_r1                 <= l2_data_w1[uram_addr_w1_q];
    end
    if (uram_en_q[2]) begin
      if (uram_we_q[2]) l2_data_w2[uram_addr_w2_q] <= uram_wdata_q;
      else              dout_w2_r1                 <= l2_data_w2[uram_addr_w2_q];
    end
    if (uram_en_q[3]) begin
      if (uram_we_q[3]) l2_data_w3[uram_addr_w3_q] <= uram_wdata_q;
      else              dout_w3_r1                 <= l2_data_w3[uram_addr_w3_q];
    end
    dout_w0_r2 <= dout_w0_r1;
    dout_w1_r2 <= dout_w1_r1;
    dout_w2_r2 <= dout_w2_r1;
    dout_w3_r2 <= dout_w3_r1;
  end

  logic [255:0] uram_dout_sel;
  always_comb begin
    case (sel_way_q)
      2'd0:    uram_dout_sel = dout_w0_r2;
      2'd1:    uram_dout_sel = dout_w1_r2;
      2'd2:    uram_dout_sel = dout_w2_r2;
      default: uram_dout_sel = dout_w3_r2;
    endcase
  end

  logic [3:0]          w_val, w_dir, w_hit;
  logic [TAG_BITS-1:0] w_tag [0:3];
  logic                any_hit;
  logic [1:0]          hit_way, victim_way;
  wire  [TAG_BITS-1:0] cmp_tag_w  = ((state == S_MEM_RD) && (bg_st_q == BG_CMP)) ? bg_cand_addr_q[31:18] : req_addr_q[31:18];
  wire  [2:0]          cmp_plru_w = plru_rd_q;

  always_comb begin
    for (int w = 0; w < 4; w++) begin
      w_tag[w] = tag_rd_r2[w*16 +: TAG_BITS];
      w_dir[w] = tag_rd_r2[w*16 + 14];
      w_val[w] = tag_rd_r2[w*16 + 15];
      w_hit[w] = w_val[w] && (w_tag[w] == cmp_tag_w);
    end
    any_hit  = |w_hit;
    hit_way  = w_hit[0] ? 2'd0 : w_hit[1] ? 2'd1 : w_hit[2] ? 2'd2 : 2'd3;
    if (!w_val[0])      victim_way = 2'd0;
    else if (!w_val[1]) victim_way = 2'd1;
    else if (!w_val[2]) victim_way = 2'd2;
    else if (!w_val[3]) victim_way = 2'd3;
    else                victim_way = cmp_plru_w[0] ? {1'b1, cmp_plru_w[2]} : {1'b0, cmp_plru_w[1]};
  end
  wire [3:0] w_clean_c    = ~(w_val & w_dir);
  wire       bg_clean_ok  = |w_clean_c;
  wire [1:0] bg_clean_way = w_clean_c[victim_way] ? victim_way :
                            w_clean_c[0] ? 2'd0 : w_clean_c[1] ? 2'd1 : w_clean_c[2] ? 2'd2 : 2'd3;

  function automatic logic [2:0] next_plru(input logic [2:0] old_p, input logic [1:0] used_w);
    logic [2:0] n;
    n = old_p;
    n[0] = ~used_w[1];
    if (!used_w[1]) n[1] = ~used_w[0];
    else            n[2] = ~used_w[0];
    return n;
  endfunction

  always_comb begin
    tag_we     = 1'b0;
    tag_widx   = req_addr_q[17:5];
    tag_wdata  = tag_rd_r2;
    plru_we    = 1'b0;
    plru_widx  = req_addr_q[17:5];
    plru_wdata = 3'd0;
    case (state)
      S_RESET_SCRUB: begin
        tag_we     = 1'b1;
        tag_widx   = scrub_cnt;
        tag_wdata  = 64'd0;
        plru_we    = 1'b1;
        plru_widx  = scrub_cnt;
        plru_wdata = 3'd0;
      end
      S_TAG_CMP: begin
        if (any_hit && !req_is_pf_q) begin
          plru_we    = 1'b1;
          plru_widx  = req_addr_q[17:5];
          plru_wdata = next_plru(plru_rd_q, hit_way);
        end
      end
      S_URAM_WR: begin
        tag_we    = 1'b1;
        tag_wdata[sel_way_q*16 + 14] = 1'b1;
      end
      S_INSTALL: begin
        tag_we     = 1'b1;
        tag_widx   = req_addr_q[17:5];
        tag_wdata  = req_tags_q;
        tag_wdata[sel_way_q*16 +: 16] = {1'b1, req_wr_q, req_addr_q[31:18]};
        plru_we    = 1'b1;
        plru_widx  = req_addr_q[17:5];
        plru_wdata = next_plru(cur_plru_q, sel_way_q);
      end
      S_BG_INSTALL: begin
        tag_we     = 1'b1;
        tag_widx   = bg_addr_q[bg_head_q][17:5];
        tag_wdata  = bg_tags_q[bg_head_q];
        tag_wdata[bg_way_q[bg_head_q]*16 +: 16] = {1'b1, 1'b0, bg_addr_q[bg_head_q][31:18]};
        plru_we    = 1'b1;
        plru_widx  = bg_addr_q[bg_head_q][17:5];
        plru_wdata = next_plru(bg_plru_q[bg_head_q], bg_way_q[bg_head_q]);
      end
      default: ;
    endcase
  end

  wire is_wb_st       = (state == S_EVICT_WB) || (state == S_WB_DRAIN);
  wire is_rd0_cmd     = (state == S_MEM_RD) && !rd0_sent_q;
  wire is_bg_cmd      = ((state == S_MEM_RD) && (bg_st_q == BG_SEND)) || (state == S_PF_SEND);
  wire wr_done_w      = mem_pipe_en ? mem_cmd_ack : mem_ack;
  assign mem_req      = is_wb_st || is_rd0_cmd || is_bg_cmd;
  assign mem_wr       = is_wb_st;
  assign mem_addr     = is_wb_st ? wb_addr_q : is_bg_cmd ? bg_cand_addr_q : req_addr_q;
  assign mem_wdata    = wb_data_q;
  assign pmu_l2_miss_cyc = (state == S_MEM_RD);

  assign d_rdata   = (state == S_URAM_RD2) ? uram_dout_sel : fill_line_q;
  assign i_rdata   = (state == S_URAM_RD2) ? uram_dout_sel : fill_line_q;

  wire l1pf_abort_now = (state == S_TAG_CMP) && req_is_l1pf_q && !any_hit;

  always_comb begin
    d_ack     = 1'b0;
    d_pf_miss = 1'b0;
    i_ack     = 1'b0;
    if (d_wr_ack_q) begin
      // 1-cycle Posted L1D Writeback Ack (data/addr already latched in req_*_q!)
      d_ack = 1'b1;
    end else if (l1pf_abort_now) begin
      // Immediate abort of L1D L2-hit-only prefetch on L2 miss (0 DDR4 stall for L1D!)
      d_ack     = 1'b1;
      d_pf_miss = 1'b1;
    end else if (!req_is_pf_q && !req_wr_q && ((state == S_URAM_RD2) || (state == S_INSTALL))) begin
      d_ack =  req_owner_d;
      i_ack = !req_owner_d;
    end
  end

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < SETS; i++) begin
      l2_tags[i] = 64'd0;
      l2_plru[i] = 3'd0;
    end
  end
`endif

  always_ff @(posedge clk) begin
    if (rst) begin
`ifdef SIMULATION
      state         <= S_IDLE;
`else
      state         <= S_RESET_SCRUB;
`endif
      scrub_cnt      <= '0;
      bg_st_q        <= BG_IDLE;
      req_owner_d    <= 1'b0;
      req_is_pf_q    <= 1'b0;
      req_is_l1pf_q  <= 1'b0;
      req_wr_q       <= 1'b0;
      d_wr_ack_q     <= 1'b0;
      req_tags_q     <= 64'd0;
      wb_v_q         <= 1'b0;
      wb_addr_q      <= '0;
      wb_data_q      <= '0;
      rd0_sent_q     <= 1'b0;
      rd0_done_q     <= 1'b0;
      infl_is_bg_q   <= 4'd0;
      infl_head_q    <= 2'd0;
      infl_tail_q    <= 2'd0;
      bg_v_q         <= 3'd0;
      bg_data_v_q    <= 3'd0;
      bg_head_q      <= 2'd0;
      bg_rx_q        <= 2'd0;
      bg_tail_q      <= 2'd0;
      for (int k = 0; k < 3; k++) begin
        bg_addr_q[k] <= '0;
        bg_way_q[k]  <= 2'd0;
        bg_plru_q[k] <= 3'd0;
        bg_tags_q[k] <= 64'd0;
        bg_data_q[k] <= '0;
      end
      bg_cand_addr_q <= '0;
      bg_cand_way_q  <= 2'd0;
      bg_cand_plru_q <= 3'd0;
      bg_cand_tags_q <= 64'd0;
      hum_v_q        <= 2'd0;
      hum_hd_q       <= 1'b0;
      hum_addr_q[0]  <= '0;
      hum_addr_q[1]  <= '0;
      last_l2_miss_q <= 1'b0;
      for (int s = 0; s < 4; s++) begin
        str_last_q[s]    <= '0;
        str_stride_q[s]  <= 8'sd1;
        str_conf_q[s]    <= 2'd0;
        str_pf_addr_q[s] <= '0;
        pf_addr_q[s]     <= '0;
      end
      str_pf_v_q     <= 4'd0;
      str_rr_q       <= 2'd0;
      str_match_q    <= 1'b0;
      str_dup_q      <= 1'b0;
      str_win_q      <= 1'b0;
      str_far_q      <= 7'd0;
      req_is_str_q   <= 1'b0;
      str_ms_q       <= 2'd0;
      str_st8_q      <= 8'sd0;
      pf_v_q         <= 4'd0;
      pf_hd_q        <= 2'd0;
      pf_tl_q        <= 2'd0;
      uram_en_q      <= 4'b0;
      uram_we_q      <= 4'b0;
      uram_addr_w0_q <= '0;
      uram_addr_w1_q <= '0;
      uram_addr_w2_q <= '0;
      uram_addr_w3_q <= '0;
      uram_wdata_q   <= '0;
      cnt_l2_hits    <= 32'd0;
      cnt_l2_misses  <= 32'd0;
    end else begin
      d_wr_ack_q   <= 1'b0;
      uram_en_q    <= 4'b0;
      uram_we_q    <= 4'b0;
      uram_wdata_q <= (state == S_IDLE && bg_inst_now) ? bg_data_q[bg_head_q] :
                      (state == S_MEM_RD) ? (rd0_done_q ? fill_line_q : mem_rdata) : req_wdata_q;

      // Latch high-priority 2-entry HUM 2nd-Demand-Miss FIFO in ANY state!
      if (hum_pf_valid) begin
        logic dup;
        dup = (hum_v_q[0] && (hum_addr_q[0] == hum_pf_addr)) ||
              (hum_v_q[1] && (hum_addr_q[1] == hum_pf_addr));
        if (!dup) begin
          if (!hum_v_q[0])      begin hum_v_q[0] <= 1'b1; hum_addr_q[0] <= hum_pf_addr; end
          else if (!hum_v_q[1]) begin hum_v_q[1] <= 1'b1; hum_addr_q[1] <= hum_pf_addr; end
          else begin
            hum_addr_q[hum_hd_q] <= hum_pf_addr;
            hum_hd_q             <= ~hum_hd_q;
          end
        end
      end

      // Strict in-order 4-entry DDR4 read return router (100% exact under 4 concurrent reads!)
      if (mem_pipe_en && mem_rd_valid) begin
        infl_head_q <= infl_head_q + 2'd1;
        if (infl_is_bg_q[infl_head_q]) begin
          bg_data_v_q[bg_rx_q] <= 1'b1;
          bg_data_q[bg_rx_q]   <= mem_rdata;
          bg_rx_q              <= inc3(bg_rx_q);
        end
      end

      case (state)
        S_RESET_SCRUB: begin
          if (scrub_cnt == IDX_BITS'(SETS - 1)) state <= S_IDLE;
          else scrub_cnt <= scrub_cnt + 1'b1;
        end

        S_IDLE: begin
          // Priority 0: 1-cycle install of oldest completed pipelined DDR4 read!
          if (bg_inst_now) begin
            uram_en_q      <= (4'b0001 << bg_way_q[bg_head_q]);
            uram_we_q      <= (4'b0001 << bg_way_q[bg_head_q]);
            uram_addr_w0_q <= bg_addr_q[bg_head_q][17:5];
            uram_addr_w1_q <= bg_addr_q[bg_head_q][17:5];
            uram_addr_w2_q <= bg_addr_q[bg_head_q][17:5];
            uram_addr_w3_q <= bg_addr_q[bg_head_q][17:5];
            state          <= S_BG_INSTALL;
          end else if (d_can_go) begin
            req_owner_d    <= 1'b1;
            req_is_pf_q    <= 1'b0;
            req_is_l1pf_q  <= !d_wr && d_is_pf;
            req_wr_q       <= d_wr;
            d_wr_ack_q     <= d_wr; // 1-cycle posted WB ack!
            req_addr_q     <= d_addr;
            req_wdata_q    <= d_wdata;
            uram_en_q      <= 4'b1111;
            uram_we_q      <= 4'b0000;
            uram_addr_w0_q <= d_addr[17:5];
            uram_addr_w1_q <= d_addr[17:5];
            uram_addr_w2_q <= d_addr[17:5];
            uram_addr_w3_q <= d_addr[17:5];
            state          <= S_TAG_WAIT;
          end else if (i_can_go) begin
            req_owner_d    <= 1'b0;
            req_is_pf_q    <= 1'b0;
            req_is_l1pf_q  <= 1'b0;
            req_wr_q       <= 1'b0;
            req_addr_q     <= i_addr;
            uram_en_q      <= 4'b1111;
            uram_we_q      <= 4'b0000;
            uram_addr_w0_q <= i_addr[17:5];
            uram_addr_w1_q <= i_addr[17:5];
            uram_addr_w2_q <= i_addr[17:5];
            uram_addr_w3_q <= i_addr[17:5];
            state          <= S_TAG_WAIT;
          end else if (wb_v_q) begin
            state          <= S_WB_DRAIN;
          end else if (l1_quiet && (!mem_pipe_en || bg_has_slot) && hum_can_go) begin
            req_is_str_q      <= 1'b0;
            req_owner_d       <= 1'b0;
            req_is_pf_q       <= 1'b1;
            req_is_l1pf_q     <= 1'b0;
            req_wr_q          <= 1'b0;
            req_addr_q        <= hum_rd_addr;
            hum_v_q[hum_rd_slot] <= 1'b0;
            hum_hd_q          <= ~hum_rd_slot;
            uram_en_q         <= 4'b1111;
            uram_we_q         <= 4'b0000;
            uram_addr_w0_q    <= hum_rd_addr[17:5];
            uram_addr_w1_q    <= hum_rd_addr[17:5];
            uram_addr_w2_q    <= hum_rd_addr[17:5];
            uram_addr_w3_q    <= hum_rd_addr[17:5];
            state             <= S_TAG_WAIT;
          end else if (l1_quiet && (!mem_pipe_en || bg_has_slot) && pf_can_go) begin
            req_is_str_q      <= 1'b1;
            req_owner_d       <= 1'b0;
            req_is_pf_q       <= 1'b1;
            req_is_l1pf_q     <= 1'b0;
            req_wr_q          <= 1'b0;
            req_addr_q        <= pf_rd_addr;
            pf_v_q[pf_rd_slot]<= 1'b0;
            pf_hd_q           <= pf_rd_slot + 2'd1;
            uram_en_q         <= 4'b1111;
            uram_we_q         <= 4'b0000;
            uram_addr_w0_q    <= pf_rd_addr[17:5];
            uram_addr_w1_q    <= pf_rd_addr[17:5];
            uram_addr_w2_q    <= pf_rd_addr[17:5];
            uram_addr_w3_q    <= pf_rd_addr[17:5];
            state             <= S_TAG_WAIT;
          end else if (pf_any_v && bg_set_haz(pf_rd_addr[17:5])) begin
            // Already in flight (or its set is busy): drop the candidate instead of blocking the queue
            pf_v_q[pf_rd_slot] <= 1'b0;
            pf_hd_q            <= pf_rd_slot + 2'd1;
          end
        end

        S_TAG_WAIT: begin
          // Pre-match 4-stream signed stride during idle S_TAG_WAIT cycle (cuts 3x serial 28b adders in S_TAG_CMP!)
          begin
            logic               matched;
            logic [1:0]         m_s;
            logic signed [27:0] diff_s;
            matched = 1'b0;
            m_s     = 2'd0;
            diff_s  = 28'sd0;
            for (int s = 0; s < 4; s++) begin
              logic signed [27:0] d_try;
              d_try = $signed({1'b0, req_addr_q}) - $signed({1'b0, str_last_q[s]});
              if (!matched && (d_try >= -28'sd64) && (d_try <= 28'sd63) && (d_try != 28'sd0)) begin
                matched = 1'b1;
                m_s     = 2'(s);
                diff_s  = d_try;
              end
            end
            str_match_q <= matched;
            str_ms_q    <= m_s;
            str_st8_q   <= diff_s[7:0];
            str_win_q   <= matched && str_pf_v_q[m_s] && (str_pf_addr_q[m_s][31:12] == req_addr_q[31:12]);
            str_far_q   <= str_pf_addr_q[m_s][11:5];
            str_dup_q   <= (req_addr_q == str_last_q[0]) || (req_addr_q == str_last_q[1]) ||
                           (req_addr_q == str_last_q[2]) || (req_addr_q == str_last_q[3]);
          end
          state <= S_TAG_CMP;
        end

        S_TAG_CMP: begin
          uram_addr_w0_q <= req_addr_q[17:5];
          uram_addr_w1_q <= req_addr_q[17:5];
          uram_addr_w2_q <= req_addr_q[17:5];
          uram_addr_w3_q <= req_addr_q[17:5];

          // Train 4-Stream Signed Stride Prefetcher from S_TAG_WAIT pre-matched FFs (parallel 10b page-local o1/o2!)
          if (!req_is_pf_q && !req_wr_q) begin
            if (str_match_q) begin
              logic [1:0]         nconf;
              logic signed [9:0]  o1, o2;
              logic [26:0]        c1, c2;
              logic               c1_ok, c2_ok, trig;
              str_last_q[str_ms_q] <= req_addr_q;
              if (str_st8_q == str_stride_q[str_ms_q]) begin
                nconf = (str_conf_q[str_ms_q] == 2'd3) ? 2'd3 : (str_conf_q[str_ms_q] + 2'd1);
              end else begin
                str_stride_q[str_ms_q] <= str_st8_q;
                nconf = ((str_st8_q == 8'sd1) || (str_st8_q == -8'sd1)) ? 2'd1 : 2'd0;
              end
              str_conf_q[str_ms_q] <= nconf;
              trig  = (!any_hit || (str_pf_v_q[str_ms_q] && (req_addr_q == str_pf_addr_q[str_ms_q]))) && (nconf >= 2'd1);
              o1    = $signed({3'b0, req_addr_q[11:5]}) + $signed({{2{str_st8_q[7]}}, str_st8_q});
              o2    = $signed({3'b0, req_addr_q[11:5]}) + $signed({str_st8_q[7], str_st8_q, 1'b0});
              c1    = {req_addr_q[31:12], o1[6:0]};
              c2    = {req_addr_q[31:12], o2[6:0]};
              c1_ok = (o1[9:7] == 3'b000); // exact 0..127 same-4KiB-page check (0 20-bit cmp!)
              c2_ok = mem_pipe_en && (o2[9:7] == 3'b000) && (nconf >= 2'd2);
              if (mem_pipe_en && (nconf >= 2'd2) && ((str_st8_q == 8'sd1) || (str_st8_q == -8'sd1))) begin
                // Sequential stream: continue from the far pointer, never more than 3 lines ahead of this request
                logic              win, p1, p2;
                logic signed [8:0] fd;          // how far the pointer is ahead of the request
                logic signed [8:0] n1, n2;
                fd  = str_st8_q[7] ? ($signed({2'b0, req_addr_q[11:5]}) - $signed({2'b0, str_far_q}))
                                   : ($signed({2'b0, str_far_q}) - $signed({2'b0, req_addr_q[11:5]}));
                win = str_win_q && !fd[8] && (fd <= 9'sd3);
                n1  = $signed({2'b0, win ? str_far_q : req_addr_q[11:5]}) + (str_st8_q[7] ? -9'sd1 : 9'sd1);
                n2  = $signed({2'b0, win ? str_far_q : req_addr_q[11:5]}) + (str_st8_q[7] ? -9'sd2 : 9'sd2);
                p1  = (n1[8:7] == 2'b00) && (!win || (fd <= 9'sd2));
                p2  = (n2[8:7] == 2'b00) && (!win || (fd <= 9'sd1));
                if (!any_hit || str_win_q) begin
                  str_pf_v_q[str_ms_q] <= 1'b1;
                  str_pf_addr_q[str_ms_q] <= {req_addr_q[31:12], p2 ? n2[6:0] : p1 ? n1[6:0] :
                                                                 win ? str_far_q : req_addr_q[11:5]};
                  if (p1) begin
                    pf_v_q[pf_tl_q]    <= 1'b1;
                    pf_addr_q[pf_tl_q] <= {req_addr_q[31:12], n1[6:0]};
                  end
                  if (p2) begin
                    pf_v_q[pf_tl_q + 2'd1]    <= 1'b1;
                    pf_addr_q[pf_tl_q + 2'd1] <= {req_addr_q[31:12], n2[6:0]};
                  end
                  pf_tl_q <= pf_tl_q + (p2 ? 2'd2 : p1 ? 2'd1 : 2'd0);
                end else begin
                  str_pf_v_q[str_ms_q] <= 1'b0;
                end
              end else if (trig && c1_ok) begin
                str_pf_v_q[str_ms_q]    <= 1'b1;
                str_pf_addr_q[str_ms_q] <= c1;
                pf_v_q[pf_tl_q]         <= 1'b1;
                pf_addr_q[pf_tl_q]      <= c1;
                if (c2_ok) begin
                  pf_v_q[pf_tl_q + 2'd1]    <= 1'b1;
                  pf_addr_q[pf_tl_q + 2'd1] <= c2;
                  pf_tl_q                   <= pf_tl_q + 2'd2;
                end else begin
                  pf_tl_q <= pf_tl_q + 2'd1;
                end
              end else begin
                str_pf_v_q[str_ms_q] <= 1'b0;
              end
            end else if (!str_dup_q) begin
              str_last_q[str_rr_q]   <= req_addr_q;
              str_stride_q[str_rr_q] <= 8'sd1;
              str_conf_q[str_rr_q]   <= 2'd0;
              str_pf_v_q[str_rr_q]   <= 1'b0;
              str_rr_q               <= str_rr_q + 2'd1;
            end
          end

          if (any_hit) begin
            if (req_is_pf_q) begin
              // A stride candidate that is already in L2: the stream runs through cached lines, stop until the next miss
              if (req_is_str_q) for (int s = 0; s < 4; s++) begin
                if (str_pf_v_q[s] && (req_addr_q == str_pf_addr_q[s])) str_pf_v_q[s] <= 1'b0;
              end
              state <= S_IDLE;
            end else begin
              cnt_l2_hits    <= cnt_l2_hits + 32'd1;
              last_l2_miss_q <= 1'b0;
              sel_way_q      <= hit_way;
              if (req_wr_q) begin
                uram_en_q <= (4'b0001 << hit_way);
                uram_we_q <= (4'b0001 << hit_way);
                state     <= S_URAM_WR;
              end else begin
                state     <= S_URAM_RD2;
              end
            end
          end else if (req_is_l1pf_q) begin
            // L1D L2-hit-only prefetch missed L2 -> abort L1D immediately (d_ack=1,d_pf_miss=1)
            // AND opportunistically hand off to L2's non-blocking DDR4 background ring!
            if (mem_pipe_en && bg_has_slot && bg_clean_ok &&
                !(wb_v_q && (req_addr_q == wb_addr_q)) && !bg_set_haz(req_addr_q[17:5])) begin
              bg_cand_addr_q <= req_addr_q;
              bg_cand_tags_q <= tag_rd_r2;
              bg_cand_way_q  <= bg_clean_way;
              bg_cand_plru_q <= plru_rd_q;
              state          <= S_PF_SEND;
            end else begin
              state <= S_IDLE;
            end
          end else if (req_is_pf_q && mem_pipe_en) begin
            if (bg_has_slot && bg_clean_ok &&
                !(wb_v_q && (req_addr_q == wb_addr_q)) && !bg_set_haz(req_addr_q[17:5])) begin
              bg_cand_addr_q <= req_addr_q;
              bg_cand_tags_q <= tag_rd_r2;
              bg_cand_way_q  <= bg_clean_way;
              bg_cand_plru_q <= plru_rd_q;
              state          <= S_PF_SEND;
            end else begin
              state <= S_IDLE;
            end
          end else begin
            if (!req_is_pf_q) begin
              cnt_l2_misses  <= cnt_l2_misses + 32'd1;
              last_l2_miss_q <= 1'b1;
            end
            req_tags_q  <= tag_rd_r2;
            cur_plru_q  <= plru_rd_q;
            sel_way_q   <= victim_way;
            evict_tag_q <= w_tag[victim_way];
            if (w_val[victim_way] && w_dir[victim_way]) begin
              state <= S_EVICT_RD2;
            end else if (req_wr_q) begin
              uram_en_q <= (4'b0001 << victim_way);
              uram_we_q <= (4'b0001 << victim_way);
              state     <= S_INSTALL;
            end else begin
              rd0_sent_q <= 1'b0;
              rd0_done_q <= 1'b0;
              bg_st_q    <= BG_IDLE;
              state      <= S_MEM_RD;
            end
          end
        end

        S_URAM_WR:  state <= S_IDLE;
        S_URAM_RD2: state <= S_IDLE;

        S_EVICT_RD2: begin
          evict_line_q <= uram_dout_sel;
          if (!wb_v_q) begin
            wb_v_q    <= 1'b1;
            wb_addr_q <= {evict_tag_q, req_addr_q[17:5]};
            wb_data_q <= uram_dout_sel;
            if (req_wr_q) begin
              uram_en_q      <= (4'b0001 << sel_way_q);
              uram_we_q      <= (4'b0001 << sel_way_q);
              uram_addr_w0_q <= req_addr_q[17:5];
              uram_addr_w1_q <= req_addr_q[17:5];
              uram_addr_w2_q <= req_addr_q[17:5];
              uram_addr_w3_q <= req_addr_q[17:5];
              state          <= S_INSTALL;
            end else begin
              rd0_sent_q <= 1'b0;
              rd0_done_q <= 1'b0;
              bg_st_q    <= BG_IDLE;
              state      <= S_MEM_RD;
            end
          end else begin
            state <= S_EVICT_WB;
          end
        end

        S_EVICT_WB: begin
          if (wr_done_w) begin
            wb_v_q    <= 1'b1;
            wb_addr_q <= {evict_tag_q, req_addr_q[17:5]};
            wb_data_q <= evict_line_q;
            if (req_wr_q) begin
              uram_en_q      <= (4'b0001 << sel_way_q);
              uram_we_q      <= (4'b0001 << sel_way_q);
              uram_addr_w0_q <= req_addr_q[17:5];
              uram_addr_w1_q <= req_addr_q[17:5];
              uram_addr_w2_q <= req_addr_q[17:5];
              uram_addr_w3_q <= req_addr_q[17:5];
              state          <= S_INSTALL;
            end else begin
              rd0_sent_q <= 1'b0;
              rd0_done_q <= 1'b0;
              bg_st_q    <= BG_IDLE;
              state      <= S_MEM_RD;
            end
          end
        end

        S_WB_DRAIN: begin
          if (wr_done_w) begin
            wb_v_q <= 1'b0;
            state  <= S_IDLE;
          end
        end

        S_MEM_RD: begin
          if (!mem_pipe_en) begin
            if (mem_ack) begin
              fill_line_q    <= mem_rdata;
              uram_en_q      <= (4'b0001 << sel_way_q);
              uram_we_q      <= (4'b0001 << sel_way_q);
              uram_addr_w0_q <= req_addr_q[17:5];
              uram_addr_w1_q <= req_addr_q[17:5];
              uram_addr_w2_q <= req_addr_q[17:5];
              uram_addr_w3_q <= req_addr_q[17:5];
              state          <= S_INSTALL;
            end
          end else begin
            logic rd0_arrives_now;
            logic bg_sending_now;
            rd0_arrives_now = mem_rd_valid && !infl_is_bg_q[infl_head_q] && rd0_sent_q && !rd0_done_q;
            bg_sending_now  = (bg_st_q == BG_SEND) && !mem_cmd_ack;

            // Step 1: Launch primary demand read command into DDR4 bridge (1 cycle!)
            if (!rd0_sent_q) begin
              if (mem_cmd_ack) begin
                rd0_sent_q               <= 1'b1;
                infl_is_bg_q[infl_tail_q] <= 1'b0;
                infl_tail_q              <= infl_tail_q + 2'd1;
              end
            end else begin
              // Step 2: While waiting on DDR4, launch up to 3 concurrent background reads (HUM > stride PF)!
              case (bg_st_q)
                BG_IDLE: begin
                  if (bg_has_slot && !rd0_done_q && !rd0_arrives_now && (hum_any_v || pf_any_v)) begin
                    logic [31:5] cand;
                    cand = hum_any_v ? hum_rd_addr : pf_rd_addr;
                    if (hum_any_v) begin
                      hum_v_q[hum_rd_slot] <= 1'b0;
                      hum_hd_q             <= ~hum_rd_slot;
                    end else begin
                      pf_v_q[pf_rd_slot]   <= 1'b0;
                      pf_hd_q              <= pf_rd_slot + 2'd1;
                    end
                    if ((cand[17:5] != req_addr_q[17:5]) &&
                        !(wb_v_q && (cand == wb_addr_q)) &&
                        !bg_set_haz(cand[17:5])) begin
                      bg_cand_addr_q <= cand;
                      bg_st_q        <= BG_TAG0;
                    end
                  end
                end
                BG_TAG0: bg_st_q <= BG_TAG1;
                BG_TAG1: bg_st_q <= BG_CMP;
                BG_CMP: begin
                  if (!any_hit && bg_clean_ok && bg_has_slot && !rd0_done_q && !rd0_arrives_now &&
                      !bg_set_haz(bg_cand_addr_q[17:5])) begin
                    bg_cand_tags_q <= tag_rd_r2;
                    bg_cand_plru_q <= plru_rd_q;
                    bg_cand_way_q  <= bg_clean_way;
                    bg_st_q        <= BG_SEND;
                  end else begin
                    bg_st_q <= BG_IDLE;
                  end
                end
                BG_SEND: begin
                  if (mem_cmd_ack) begin
                    infl_is_bg_q[infl_tail_q] <= 1'b1;
                    infl_tail_q               <= infl_tail_q + 2'd1;
                    bg_v_q[bg_tail_q]         <= 1'b1;
                    bg_data_v_q[bg_tail_q]    <= 1'b0;
                    bg_addr_q[bg_tail_q]      <= bg_cand_addr_q;
                    bg_way_q[bg_tail_q]       <= bg_cand_way_q;
                    bg_plru_q[bg_tail_q]      <= bg_cand_plru_q;
                    bg_tags_q[bg_tail_q]      <= bg_cand_tags_q;
                    bg_tail_q                 <= inc3(bg_tail_q);
                    bg_st_q                   <= BG_IDLE;
                  end
                end
                default: bg_st_q <= BG_IDLE;
              endcase
            end

            // Step 3: Capture primary demand read data & install once any active BG_SEND handshake completes
            if (rd0_arrives_now) begin
              fill_line_q <= mem_rdata;
              if (bg_sending_now) begin
                rd0_done_q <= 1'b1;
              end else begin
                bg_st_q        <= BG_IDLE;
                uram_en_q      <= (4'b0001 << sel_way_q);
                uram_we_q      <= (4'b0001 << sel_way_q);
                uram_addr_w0_q <= req_addr_q[17:5];
                uram_addr_w1_q <= req_addr_q[17:5];
                uram_addr_w2_q <= req_addr_q[17:5];
                uram_addr_w3_q <= req_addr_q[17:5];
                state          <= S_INSTALL;
              end
            end else if (rd0_done_q && !bg_sending_now) begin
              bg_st_q        <= BG_IDLE;
              uram_en_q      <= (4'b0001 << sel_way_q);
              uram_we_q      <= (4'b0001 << sel_way_q);
              uram_addr_w0_q <= req_addr_q[17:5];
              uram_addr_w1_q <= req_addr_q[17:5];
              uram_addr_w2_q <= req_addr_q[17:5];
              uram_addr_w3_q <= req_addr_q[17:5];
              state          <= S_INSTALL;
            end
          end
        end

        S_PF_SEND: begin
          if (mem_cmd_ack) begin
            infl_is_bg_q[infl_tail_q] <= 1'b1;
            infl_tail_q               <= infl_tail_q + 2'd1;
            bg_v_q[bg_tail_q]         <= 1'b1;
            bg_data_v_q[bg_tail_q]    <= 1'b0;
            bg_addr_q[bg_tail_q]      <= bg_cand_addr_q;
            bg_way_q[bg_tail_q]       <= bg_cand_way_q;
            bg_plru_q[bg_tail_q]      <= bg_cand_plru_q;
            bg_tags_q[bg_tail_q]      <= bg_cand_tags_q;
            bg_tail_q                 <= inc3(bg_tail_q);
            state                     <= S_IDLE;
          end
        end

        S_INSTALL: begin
          state <= S_IDLE;
        end

        S_BG_INSTALL: begin
          bg_v_q[bg_head_q]      <= 1'b0;
          bg_data_v_q[bg_head_q] <= 1'b0;
          bg_head_q              <= inc3(bg_head_q);
          state                  <= S_IDLE;
        end

        default: state <= S_IDLE;
      endcase
    end
  end

endmodule
