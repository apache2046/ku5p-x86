// ============================================================================
// bpu.sv — v6.4 Championship BRAM 7-Table 128-bit TAGE-SC-L + 4-Level ITTAGE + 32-Circ-RAS
// Designed for 200+ MHz Pure-BRAM Execution on Xilinx Kintex UltraScale+ XCKU5P:
//   1. F1 Stage: 256-entry 2-way Fetch Target Buffer (128x2 LUTRAM) -> 0-bubble taken!
//   2. Pre-Fetch -> D2a/UC_F2 1-Cycle Synchronous BRAM Lookup (~18.5 RAMB36E2, -1.8K LUTs vs v6.3!):
//      - T0: 8192 x 2b Bimodal (1x RAMB18E2 TDP)
//      - T1..T6: 6 x 16384 x 18b Tagged TAGE (54x RAMB36E2 16K x 2, no mux)
//        (GHR=128b, odd/prime lengths [3, 7, 15, 31, 63, 127] + 24b PHR,
//         13b dual-CSR tag, 3b signed ctr, 2b u[1:0] w/ idle-cycle periodic aging!)
//      - 3-Table Statistical Corrector (SC): 3 x 2048 x 6b (3x RAMB18E2 TDP, 0 extra BRAM!)
//        Local-5b (64x8b RAM64M LHT w/ exact 1-entry bypass) + Global-11b + PC-Bias-GHR2b
//      - 64-Entry BRAM Loop Predictor (1x RAMB18E2 TDP arch + RAM64M spec_iter w/ 64b sync bit,
//        confidence-protected eviction & mispredict demotion -> saves ~1.8K LUTs & ~2.9K FFs!)
//      - 4-Level Tagged BRAM ITTAGE (itb0 1K x 32b + itb1/2/3 512 x 45b 12b-tag w/ GHR[15/32/64]
//        and 1-bit LUTRAM usefulness hysteresis -> strictly trained on !is_ret!)
//      - 64-entry linked return stack: a wrong path never overwrites a live entry; it is aligned again after returns that bypass it
//      - Unified br_pc snapshot (fixes UC macro-fused P_alu vs DEC P_jcc split) & PHR excludes
//        unconditional direct JMP rel (fixes UC folded-JMP PHR phase desync!)
//   3. 2-Cycle TDP Port-B RMW Training FSM w/ 4-entry FIFO + idle-cycle TAGE u-aging!
// ============================================================================
module tdp_bram_bpu #(
  parameter int DEPTH     = 4096,
  parameter int ADDR_BITS = 12,
  parameter int DATA_W    = 18,
  parameter logic [DATA_W-1:0] INIT_VAL = '0
) (
  input  logic                 clk,
  input  logic                 en_a,
  input  logic [ADDR_BITS-1:0] addr_a,
  output logic [DATA_W-1:0]    dout_a,
  input  logic                 we_b,
  input  logic [ADDR_BITS-1:0] addr_b,
  input  logic [DATA_W-1:0]    din_b,
  output logic [DATA_W-1:0]    dout_b
);
  (* ram_style = "block" *) logic [DATA_W-1:0] mem [0:DEPTH-1];
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < DEPTH; i++) mem[i] = INIT_VAL;
  end
`endif
  always_ff @(posedge clk) begin
    if (en_a) dout_a <= mem[addr_a];
  end
  always_ff @(posedge clk) begin
    if (we_b) mem[addr_b] <= din_b;
    dout_b <= mem[addr_b];
  end
endmodule

module sdp_bram_bpu #(
  parameter int DEPTH     = 1024,
  parameter int ADDR_BITS = 10,
  parameter int DATA_W    = 32,
  parameter logic [DATA_W-1:0] INIT_VAL = '0
) (
  input  logic                 clk,
  input  logic                 en_a,
  input  logic [ADDR_BITS-1:0] addr_a,
  output logic [DATA_W-1:0]    dout_a,
  input  logic                 we_b,
  input  logic [ADDR_BITS-1:0] addr_b,
  input  logic [DATA_W-1:0]    din_b
);
  (* ram_style = "block" *) logic [DATA_W-1:0] mem [0:DEPTH-1];
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < DEPTH; i++) mem[i] = INIT_VAL;
  end
`endif
  always_ff @(posedge clk) begin
    if (en_a) dout_a <= mem[addr_a];
    if (we_b) mem[addr_b] <= din_b;
  end
endmodule

// The same with the width cut into slices of 2 bits: 16384 x 2 is one RAMB36E2, so a table of 16384 entries needs no multiplexer behind the block RAMs
module tdp_bram_bpu_sl #(
  parameter int DEPTH     = 16384,
  parameter int ADDR_BITS = 14,
  parameter int DATA_W    = 18
) (
  input  logic                 clk,
  input  logic                 en_a,
  input  logic [ADDR_BITS-1:0] addr_a,
  output logic [DATA_W-1:0]    dout_a,
  input  logic                 we_b,
  input  logic [ADDR_BITS-1:0] addr_b,
  input  logic [DATA_W-1:0]    din_b,
  output logic [DATA_W-1:0]    dout_b
);
  for (genvar s = 0; s < DATA_W / 2; s++) begin : g_sl
    tdp_bram_bpu #(.DEPTH(DEPTH), .ADDR_BITS(ADDR_BITS), .DATA_W(2), .INIT_VAL('0)) u (
      .clk(clk), .en_a(en_a), .addr_a(addr_a), .dout_a(dout_a[s*2 +: 2]), .we_b(we_b), .addr_b(addr_b), .din_b(din_b[s*2 +: 2]), .dout_b(dout_b[s*2 +: 2])
    );
  end
endmodule

module bpu #(
  parameter bit LOOP_PRED = 1'b0,             // the loop predictor. 0: gone, because it was wrong more often than TAGE in programs with many branches; what it is good for
                                              // (loops with a fixed count of more than about 100) costs one misprediction for each of these loops
  parameter bit ALLOC_TWO = 1'b1,             // a misprediction takes entries in two longer tables, not in one of them
  parameter bit ITB_TWO   = 1'b1              // a wrongly predicted indirect jump or call takes entries in two longer tables of targets, not in one of them
) (
  input  logic                               clk,
  input  logic                               rst,
  input  logic                               bpu_flush,
  input  logic                               bpu_ftb_flush,
  input  logic [6:0]                         ctx_gen,        // code-context generation (FTB survives CS switches)
  input  logic                               bpu_arch_restore,
  input  logic                               sys_redir,      // with bpu_arch_restore: the system unit went to redirect_pc (RETF, IRET, ...)
  input  logic                               redirect_valid, // fetch goes on at redirect_pc (a branch may be wrong without that: when a flush of everything will follow)
  input  logic [31:0]                        redirect_pc,
  input  logic                               ret_br_valid,
  input  logic [x86_k62_pkg::BR_TAG_BITS-1:0] ret_br_tag,

  // F1 Fetch-Time Prediction (combinational, drives next-cycle F1 PC)
  input  logic [31:0]                        f1_pc,
  output logic [7:0]                         f1_hist,        // last conditional branches ([0] = newest)
  output logic [31:0]                        f1_ras_top,     // return stack after the branch in the decode stage
  output logic                               f1_ftb_hit,
  output logic                               f1_pred_taken,
  output logic [31:0]                        f1_pred_target,
  output logic [3:0]                         f1_pred_end_off,

  // 1-Cycle-Ahead Pre-Fetch BRAM TAGE/SC/Loop Launch (from UC_F1 or D1)
  input  logic                               pre_en,
  input  logic [31:0]                        pre_pc,         // (tags, tables without a history; without a micro-op cache hit any address)
  input  x86_k62_pkg::bpu_x_t                pre_xa,         // bpu_x(pre_pc) = pre_xa | pre_xb: what the indices need of it, ready with the hit of the micro-op cache
  input  x86_k62_pkg::bpu_x_t                pre_xb,

  // D2a / UC_F2 Decode-Time Exact Prediction & FTB Training
  input  logic                               d_br_valid,
  input  logic                               d_snap_req,
  input  logic                               d_uc_br,        // the branch comes from the micro-op cache (early: from flip-flops)
  input  logic                               d_ftb_ok,
  input  logic                               d_ftb_clear,
  input  logic [31:0]                        d_br_pc,
  input  logic [31:0]                        d_fetch_pc,
  input  logic [3:0]                         d_br_end_off,
  input  logic                               d_is_cond,
  input  logic                               d_is_call,
  input  logic                               d_is_ret,
  input  logic                               d_is_ind,
  input  logic [31:0]                        d_direct_target,
  input  logic [31:0]                        d_next_pc,
  input  logic                               d_f1_pred_taken,
  input  logic [31:0]                        d_f1_pred_target,

  output logic                               d_pred_taken,
  output logic [31:0]                        d_pred_target,
  output logic [31:0]                        d_tgt_taken,    // the target if it is taken (does not wait for the direction)
  // The direction in two parts: d_pred_taken = d_dir_known ? d_dir_val : d_dir_cnt. d_dir_cnt (counters of the tables) comes last, so fetch makes everything for both
  // directions and chooses with by_dir. The branch changes the way of the fetch: d_ovr_tkn if it is taken, d_ovr_not if it is not
  output logic                               d_dir_known,
  output logic                               d_dir_val,
  output logic                               d_dir_cnt,
  output logic                               d_ovr_tkn,
  output logic                               d_ovr_not,
  output logic [x86_k62_pkg::BR_TAG_BITS-1:0] d_br_tag,

  // EX Branch Resolution & Training (from Port 0 ALU0 registered br_res_q)
  input  x86_k62_pkg::br_res_t               ex_br
);
  import x86_k62_pkg::*;

  localparam int PHR_BITS  = 24;
  localparam int TAGE_BITS = 14; // 16384 entries x 18b per tagged table (9x RAMB36E2 16K x 2 TDP, no mux)
  localparam int TAGE_SZ   = (1 << TAGE_BITS);
  localparam int TAG_W     = 13; // 13-bit dual-CSR tag
  localparam int TAGE_W    = TAG_W + 5; // {tag[12:0], ctr[2:0], u[1:0]} = 18 bits
  localparam int SC_BITS   = 11; // 2048 x 6-bit signed weights (fits in same 1x RAMB18E2 TDP!)
  localparam int SC_SZ     = (1 << SC_BITS);
  localparam int LOOP_BITS = 6;  // 64-entry direct-mapped BRAM loop predictor (1x RAMB18E2 TDP!)
  localparam int LOOP_SZ   = (1 << LOOP_BITS);

  // --------------------------------------------------------------------------
  // 1. F1 Fetch Target Buffer (128 sets x 2 ways = 256 entries, pure LUTRAM)
  // --------------------------------------------------------------------------
  localparam int FTB_SETS = 128;
  localparam int FTB_BITS = 7;

  (* ram_style = "distributed" *) logic [61:0] ftb_mem0 [0:FTB_SETS-1];
  (* ram_style = "distributed" *) logic [61:0] ftb_mem1 [0:FTB_SETS-1];
  logic [FTB_SETS-1:0] ftb_val0, ftb_val1, ftb_lru;

  wire [FTB_BITS-1:0] f1_fidx = f1_pc[FTB_BITS-1:0] ^ f1_pc[FTB_BITS+6:7];
  wire [24:0]         f1_ftag = f1_pc[31:7] ^ {ctx_gen, 18'd0};
  wire [61:0]         fe0 = ftb_mem0[f1_fidx];
  wire [61:0]         fe1 = ftb_mem1[f1_fidx];
  wire                fh0 = ftb_val0[f1_fidx] && (fe0[61:37] == f1_ftag);
  wire                fh1 = ftb_val1[f1_fidx] && (fe1[61:37] == f1_ftag);

  assign f1_ftb_hit      = fh0 || fh1;
  assign f1_pred_taken   = f1_ftb_hit && (fh0 ? fe0[0]     : fe1[0]);
  assign f1_pred_target  = fh0 ? fe0[36:5] : fe1[36:5];
  assign f1_pred_end_off = fh0 ? fe0[4:1]  : fe1[4:1];

  // 1-cycle pipelined FTB training
  logic                ftb_tr_v_q, ftb_tr_clr_q, ftb_tr_tkn_q;
  logic [FTB_BITS-1:0] ftb_tr_fidx_q;
  logic [24:0]         ftb_tr_ftag_q;
  logic [31:0]         ftb_tr_tgt_q;
  logic [3:0]          ftb_tr_end_q;

  wire [FTB_BITS-1:0] dw_fidx_c = d_fetch_pc[FTB_BITS-1:0] ^ d_fetch_pc[FTB_BITS+6:7];
  wire [24:0]         dw_ftag_c = d_fetch_pc[31:7] ^ {ctx_gen, 18'd0};
  wire                ftb_train_c = d_br_valid && d_ftb_ok && !d_ftb_clear && !(ex_br.valid && ex_br.mispredict);

  wire [61:0]         dc0 = ftb_mem0[ftb_tr_fidx_q];
  wire [61:0]         dc1 = ftb_mem1[ftb_tr_fidx_q];
  wire                dh0 = ftb_val0[ftb_tr_fidx_q] && (dc0[61:37] == ftb_tr_ftag_q);
  wire                dh1 = ftb_val1[ftb_tr_fidx_q] && (dc1[61:37] == ftb_tr_ftag_q);

  wire ftb_we0   = ftb_tr_v_q && !ftb_tr_clr_q && (dh0 || (!dh1 && ftb_tr_tkn_q && !ftb_lru[ftb_tr_fidx_q]));
  wire ftb_we1   = ftb_tr_v_q && !ftb_tr_clr_q && (!dh0 && (dh1 || (ftb_tr_tkn_q && ftb_lru[ftb_tr_fidx_q])));
  wire [61:0] ftb_wdata = {ftb_tr_ftag_q, ftb_tr_tgt_q, ftb_tr_end_q, ftb_tr_tkn_q};

  always_ff @(posedge clk) begin
    if (ftb_we0) ftb_mem0[ftb_tr_fidx_q] <= ftb_wdata;
    if (ftb_we1) ftb_mem1[ftb_tr_fidx_q] <= ftb_wdata;
  end

  // --------------------------------------------------------------------------
  // 2. Speculative Global/Path/Local Histories & Hash Functions
  // --------------------------------------------------------------------------
  logic [GHR_BITS-1:0] ghr;
  logic [PHR_BITS-1:0] phr;
  // 64 x 8-bit distributed RAM64M LHT (still 1 LUT6 depth, 4x less aliasing than 16x8!)
  (* ram_style = "distributed" *) logic [7:0] lht_mem [0:63];
  logic [3:0]          use_alt_ctr;
  logic [2:0]          alloc_lfsr;
  logic [5:0]          sc_thresh;      // dynamic SC override threshold [10..36], init 18
  logic [4:0]          sc_th_ctr;      // saturating hysteresis counter for sc_thresh

  // Periodic background TAGE u-bit aging (runs strictly on idle Port-B cycles!)
  logic [16:0]          u_age_cnt;     // wraps every 131,072 cond branches
  logic                 u_age_active;
  logic                 u_age_phase;   // 0=RD, 1=WR
  logic [TAGE_BITS-1:0] u_age_idx;

  // Folded 12-bit index & 13-bit dual-CSR tag hashes for T0..T6 (odd/prime lengths: 3,7,15,31,63,128)
  function automatic logic [PHT_BITS-1:0] bim_hash(input logic [31:0] pc);
    return pc[PHT_BITS-1:0] ^ {5'd0, pc[20:13]};
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx1(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] lo;
    lo = pc[11:0] ^ pc[23:12] ^ {9'd0, h[2:0]} ^ {4'd0, p[7:0]};
    return {pc[13:12] ^ pc[1:0], lo};          // (two more bits: not the sums that are folded into the other twelve)
  endfunction
  function automatic logic [TAG_W-1:0] fold_tag1(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[13:1] ^ {h[2:0], h[2:0], h[2:0], h[2:0], h[0]} ^ {5'd0, p[7:0]} ^ 13'h1555;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx2(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] lo;
    lo = pc[11:0] ^ pc[23:12] ^ {5'd0, h[6:0]} ^ p[11:0];
    return {pc[13:12] ^ pc[1:0] ^ h[4:3], lo};          // (two more bits: not the sums that are folded into the other twelve)
  endfunction
  function automatic logic [TAG_W-1:0] fold_tag2(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[14:2] ^ {h[6:0], h[5:0]} ^ {1'b0, p[11:0]} ^ 13'h16A3;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx3(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] lo;
    lo = pc[11:0] ^ pc[23:12] ^ h[11:0] ^ {9'd0, h[14:12]} ^ p[11:0] ^ {8'd0, p[15:12]};
    return {pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[13:12], lo};          // (two more bits: not the sums that are folded into the other twelve)
  endfunction
  function automatic logic [TAG_W-1:0] fold_tag3(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] f12;
    f12 = h[11:0] ^ {9'd0, h[14:12]};
    return pc[15:3] ^ h[12:0] ^ {11'd0, h[14:13]} ^ {f12[10:0], f12[11], 1'b0} ^ p[15:3] ^ 13'h13E7;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx4(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] lo;
    lo = pc[11:0] ^ pc[23:12] ^ h[11:0] ^ h[23:12] ^ {5'd0, h[30:24]} ^ p[11:0] ^ {4'd0, p[19:12]};
    return {pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[21:20] ^ h[27:26], lo};          // (two more bits: not the sums that are folded into the other twelve)
  endfunction
  function automatic logic [TAG_W-1:0] fold_tag4(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] f12;
    f12 = h[11:0] ^ h[23:12] ^ {5'd0, h[30:24]};
    return pc[16:4] ^ h[12:0] ^ h[25:13] ^ {8'd0, h[30:26]} ^ {f12, 1'b0} ^ p[19:7] ^ 13'h153B;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx5(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] lo;
    lo = pc[11:0] ^ pc[23:12] ^ h[11:0] ^ h[23:12] ^ h[35:24] ^ h[47:36] ^ h[59:48] ^ {9'd0, h[62:60]} ^ p[11:0] ^ p[23:12];
    return {pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[21:20] ^ h[41:40] ^ h[61:60], lo};          // (two more bits: not the sums that are folded into the other twelve)
  endfunction
  function automatic logic [TAG_W-1:0] fold_tag5(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] f12;
    f12 = h[11:0] ^ h[23:12] ^ h[35:24] ^ h[47:36] ^ h[59:48] ^ {9'd0, h[62:60]};
    return pc[17:5] ^ h[12:0] ^ h[25:13] ^ h[38:26] ^ h[51:39] ^ {2'd0, h[62:52]} ^
           {f12, 1'b0} ^ p[23:11] ^ 13'h12D9;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx6(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] lo;
    lo = pc[11:0] ^ pc[23:12] ^ h[11:0] ^ h[23:12] ^ h[35:24] ^ h[47:36] ^ h[59:48] ^ h[71:60] ^ h[83:72] ^ h[95:84] ^ h[107:96] ^ h[119:108] ^ {4'd0, h[127:120]} ^ p[11:0] ^ p[23:12];
    return {pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[41:40] ^ h[79:78] ^ h[121:120], lo};          // (two more bits: not the sums that are folded into the other twelve)
  endfunction
  function automatic logic [TAG_W-1:0] fold_tag6(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    logic [11:0] f12;
    f12 = h[11:0] ^ h[23:12] ^ h[35:24] ^ h[47:36] ^ h[59:48] ^ h[71:60] ^
          h[83:72] ^ h[95:84] ^ h[107:96] ^ h[119:108] ^ {4'd0, h[127:120]};
    return pc[18:6] ^ h[12:0] ^ h[25:13] ^ h[38:26] ^ h[51:39] ^ h[64:52] ^ h[77:65] ^
           h[90:78] ^ h[103:91] ^ h[116:104] ^ {2'd0, h[127:117]} ^
           {f12, 1'b0} ^ p[14:2] ^ 13'h1745;
  endfunction

  // 2048 x 6b SC indices (same 3x RAMB18E2!): Local-5b + Global-11b + PC-Bias-GHR2b
  function automatic logic [SC_BITS-1:0] sc_loc1_idx(input logic [31:0] pc, input logic [7:0] lh);
    return {pc[5:0] ^ pc[11:6] ^ pc[17:12], lh[4:0]};
  endfunction
  function automatic logic [SC_BITS-1:0] sc_glo_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h);
    return (pc[10:0] ^ pc[21:11]) ^ {h[7:0], h[10:8]};
  endfunction
  function automatic logic [SC_BITS-1:0] sc_bias_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h);
    return {pc[8:0] ^ pc[17:9], h[1:0]};
  endfunction

  // --------------------------------------------------------------------------
  // 3. 4-Level Tagged BRAM ITTAGE Indirect Branch Predictor (4x RAMB36E2 SDP!)
  //    - itb0: 1024 x 32b base target table (monomorphic Win32 IAT calls)
  //    - itb1:  512 x 45b {1'b1, tag12, tgt32} (short history: GHR15 + PHR15)
  //    - itb2:  512 x 45b {1'b1, tag12, tgt32} (medium history: GHR32 + PHR24)
  //    - itb3:  512 x 45b {1'b1, tag12, tgt32} (deep history: GHR64 + PHR24)
  //    - 1-bit distributed LUTRAM usefulness hysteresis per slot (only 6 LUTRAMs!)
  // --------------------------------------------------------------------------
  function automatic logic [9:0] itb0_idx(input logic [31:0] pc);
    return pc[9:0] ^ {2'd0, pc[17:10]};
  endfunction
  function automatic logic [8:0] itb1_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[8:0] ^ pc[17:9] ^ h[8:0] ^ p[8:0];
  endfunction
  function automatic logic [12:0] itb1_tag(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return {1'b1, (pc[17:6] ^ h[14:3] ^ p[14:3] ^ 12'h5A5)};
  endfunction
  function automatic logic [8:0] itb2_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[8:0] ^ pc[17:9] ^ h[8:0] ^ h[17:9] ^ h[26:18] ^ {4'd0, h[31:27]} ^ p[8:0] ^ p[17:9];
  endfunction
  function automatic logic [12:0] itb2_tag(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return {1'b1, (pc[18:7] ^ h[19:8] ^ h[31:20] ^ p[23:12] ^ 12'hAD3)};
  endfunction
  function automatic logic [8:0] itb3_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[8:0] ^ pc[17:9] ^ h[8:0] ^ h[17:9] ^ h[26:18] ^ h[35:27] ^ h[44:36] ^ h[53:45] ^ h[62:54] ^
           p[8:0] ^ p[17:9] ^ {3'd0, p[23:18]};
  endfunction
  function automatic logic [12:0] itb3_tag(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return {1'b1, (pc[19:8] ^ h[11:0] ^ h[23:12] ^ h[35:24] ^ h[47:36] ^ h[59:48] ^ {8'd0, h[63:60]} ^ p[23:12] ^ 12'h739)};
  endfunction

  // --------------------------------------------------------------------------
  // 4. 64-Entry BRAM Direct-Mapped Speculative Loop Predictor (1x RAMB18E2 TDP!)
  //    Arch state in BRAM (36b = {valid, loop_dir, conf[2:0], tag[10:0], past[9:0], arch[9:0]});
  //    spec_iter in 64x10b RAM64M + 64-FF loop_spec_valid (instant resync on bpu_arch_restore!)
  // --------------------------------------------------------------------------
  function automatic logic [LOOP_BITS-1:0] loop_idx(input logic [31:0] pc);
    return pc[LOOP_BITS-1:0] ^ pc[2*LOOP_BITS-1:LOOP_BITS];
  endfunction
  function automatic logic [10:0] loop_tag(input logic [31:0] pc);
    return pc[16:6];
  endfunction

  (* ram_style = "distributed" *) logic [9:0] loop_spec_ram [0:LOOP_SZ-1];
  logic [LOOP_SZ-1:0] loop_spec_valid;

  // --------------------------------------------------------------------------
  // 5. Return stack (64 entries, linked) + 32-Entry Snapshot Buffer
  //    A call always takes a new entry, and every entry knows the one below it: a wrong path that returns twice and calls again never overwrites
  //    an entry that is still needed, and a snapshot of three entry numbers and the address on top brings the stack back. The addresses of the two upper
  //    entries are kept in flip-flops: fetch uses the top in the same clock. (64 calls later an entry is used again, whoever still needs it.)
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [31:0]         ras_mem   [0:RAS_SIZE-1];   // (not reset: a wrong prediction at most)
  (* ram_style = "distributed" *) logic [RAS_BITS-1:0] ras_below [0:RAS_SIZE-1];
`ifdef SIMULATION
  initial for (int i = 0; i < RAS_SIZE; i++) begin ras_mem[i] = 32'h0001_0000; ras_below[i] = RAS_BITS'(i - 1); end
`endif
  typedef struct packed {
    logic [RAS_BITS-1:0]  top;          // top entry
    logic [RAS_BITS-1:0]  nos;          // the entry below
    logic [RAS_BITS-1:0]  nxt;          // entry for the next call
    logic [31:0]          adr;          // address in the top entry
  } ras_t;
  ras_t                   ras_q;
  logic [31:0]            ras_nos_adr_q;                           // address in the entry below
  // Alignment. 16-bit Windows code leaves near calls with RETF (PUSH CS; CALL ... RETF), thunks leave with JMP: then the stack holds an entry too many, and
  // every return further up would be predicted wrongly. In the clock after a wrongly predicted return or a redirect of the system unit (al_v_q) the
  // true address is compared with the two upper entries: found there, that entry and those above are popped (the second one a clock later, al_more_q);
  // not found after a return that has popped, the return was a jump (PUSH; RET) and its pop is undone. Then (al2_q) the stack goes to
  // the snapshot of that branch and to the committed state.
  logic [31:0]            ras_rd;                                  // read port of ras_mem
  logic                   al_v_q, al_undo_q, al_sys_q, al_more_q, al2_q, al2_sys_q;
  logic [31:0]            al_tgt_q;
  logic [RAS_BITS-1:0]    al_prv_q;                                // top entry before that return
  logic [BR_TAG_BITS-1:0] al_tag_q;
  wire                    al_m0 = (ras_q.adr     == al_tgt_q);
  wire                    al_m1 = (ras_nos_adr_q == al_tgt_q);

  // Architectural Committed BPU State (restored on ALL non-branch flushes -> zero RAS/GHR/PHR drift!)
  logic [GHR_BITS-1:0]    arch_ghr;
  logic [PHR_BITS-1:0]    arch_phr;
  ras_t                   arch_ras_q;
  logic [BR_TAG_BITS-1:0] arch_br_alloc_ptr;

  typedef struct packed {
    logic is_internal;
    logic is_cond;
    logic taken;
    logic phr_en;
    logic pbit;
  } br_post_t;
  (* ram_style = "distributed" *) logic [4:0] br_post_mem [0:(1<<BR_TAG_BITS)-1];

  typedef struct packed {
    logic [31:0]          br_pc;        // unified Jcc/branch PC (matches UC & DEC!)
    logic [GHR_BITS-1:0]  ghr;
    logic [PHR_BITS-1:0]  phr;
    logic [7:0]           lhist;
    logic [2:0]           prov;
    logic                 tage_pred;    // provider prediction (for prov_ok & u update)
    logic                 tage_final;   // post use_alt prediction (for allocation gate!)
    logic                 alt_pred;
    logic                 weak_na;
    logic                 sc_pred;
    logic [6:0]           sc_abs;
    logic [1:0]           itb_prov;
    logic                 loop_hit;
    logic                 loop_used;
    logic                 loop_dir;
    logic [LOOP_BITS-1:0] loop_slot;
    logic [9:0]           loop_iter;
  } br_snap_t;

  localparam int SNAP_W = $bits(br_snap_t);
  (* ram_style = "distributed" *) logic [SNAP_W-1:0] br_snap_mem [0:(1<<BR_TAG_BITS)-1];
  typedef struct packed {
    ras_t                 s;            // return stack after this branch
    logic [RAS_BITS-1:0]  prv;          // top entry before it
  } br_ras_t;
  (* ram_style = "distributed" *) logic [$bits(br_ras_t)-1:0] br_ras_mem [0:(1<<BR_TAG_BITS)-1];
  logic [BR_TAG_BITS-1:0] br_alloc_ptr;

  // 1-cycle registered EX stage for ITTAGE/use_alt/SC-thresh + 4-entry FIFO for BRAM RMW training
  br_res_t  ex_br_q;
  br_snap_t ex_snap_q;

  wire br_snap_t       ex_snap      = br_snap_t'(br_snap_mem[ex_br.br_tag]);
  wire br_ras_t        ex_ras       = br_ras_t'(br_ras_mem[ex_br.br_tag]);
  wire [31:0]          ex_br_pc     = ex_snap.br_pc;
  wire [31:0]          ex_br_pc_q   = ex_snap_q.br_pc;
  wire [GHR_BITS-1:0]  ex_ghr       = ex_snap.ghr;
  wire [PHR_BITS-1:0]  ex_phr       = ex_snap.phr;
  wire                 ex_phr_elig  = !ex_br.is_internal && (ex_br.is_cond || ex_br.is_call || ex_br.is_ret || ex_br.is_ind);
  wire                 ex_pbit      = ex_br_pc[2] ^ ex_br_pc[4] ^ ex_br.target[2] ^ ex_br.target[4];
  wire [GHR_BITS-1:0]  ex_ghr_next  = (ex_br.is_cond && !ex_br.is_internal)
                                      ? {ex_ghr[GHR_BITS-2:0], ex_br.taken} : ex_ghr;
  wire [PHR_BITS-1:0]  ex_phr_next  = (ex_phr_elig && ex_br.taken)
                                      ? {ex_phr[PHR_BITS-2:0], ex_pbit} : ex_phr;

  // --------------------------------------------------------------------------
  // 6. 1-Cycle-Ahead Pre-Fetch BRAM TAGE + SC + Loop + ITTAGE Launch (Port A)
  //    Uses pure-FF F1 prediction to mirror exact next-cycle ghr/phr/lhist!
  // --------------------------------------------------------------------------
  wire ex_misp_now = ex_br.valid && ex_br.mispredict;
  wire d_phr_elig  = d_is_cond || d_is_call || d_is_ret || d_is_ind;
  wire d_f1_pbit   = d_br_pc[2] ^ d_br_pc[4] ^ d_f1_pred_target[2] ^ d_f1_pred_target[4];

  wire [GHR_BITS-1:0] pre_ghr = bpu_arch_restore ? arch_ghr :
                                ex_misp_now      ? ex_ghr_next :
                                (d_br_valid && d_is_cond) ? {ghr[GHR_BITS-2:0], d_f1_pred_taken} : ghr;
  wire [PHR_BITS-1:0] pre_phr = bpu_arch_restore ? arch_phr :
                                ex_misp_now      ? ex_phr_next :
                                (d_br_valid && d_phr_elig && d_f1_pred_taken)
                                  ? {phr[PHR_BITS-2:0], d_f1_pbit} : phr;

  // 64-entry RAM64M LHT read w/ exact 1-entry forwarding bypass (fixes tight-loop SC train/predict mismatch!)
  wire bpu_x_t pre_x       = pre_xa | pre_xb;
  wire [5:0] pre_lh_idx    = pre_x.l;                             // pre_pc[5:0] ^ pre_pc[11:6]
  wire [5:0] d_lh_idx      = d_br_pc[5:0]  ^ d_br_pc[11:6];
  wire [5:0] ex_lh_idx     = ex_br_pc[5:0] ^ ex_br_pc[11:6];
  wire [7:0] pre_lhist_raw = lht_mem[pre_lh_idx];
  wire [7:0] d_lhist_raw   = lht_mem[d_lh_idx];
  wire [7:0] pre_lhist     = (ex_misp_now && !ex_br.is_internal && ex_br.is_cond && (pre_lh_idx == ex_lh_idx))
                               ? {ex_snap.lhist[6:0], ex_br.taken}
                             : (!bpu_arch_restore && !ex_misp_now && d_br_valid && d_is_cond && (pre_lh_idx == d_lh_idx))
                               ? {d_lhist_raw[6:0], d_f1_pred_taken}
                               : pre_lhist_raw;

  // Indices: XOR sum of the address (bpu_x) ^ index of address 0 with the histories. The parts of the histories are nets of their own (keep): in one long XOR synthesis puts
  // the late address anywhere, two LUTs before the end for table 6.
  (* keep = "true" *) wire [TAGE_BITS-1:0] ph_idx1 = fold_idx1(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [TAGE_BITS-1:0] ph_idx2 = fold_idx2(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [TAGE_BITS-1:0] ph_idx3 = fold_idx3(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [TAGE_BITS-1:0] ph_idx4 = fold_idx4(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [TAGE_BITS-1:0] ph_idx5 = fold_idx5(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [TAGE_BITS-1:0] ph_idx6 = fold_idx6(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [8:0] ph_i1_idx = itb1_idx(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [8:0] ph_i2_idx = itb2_idx(32'd0, pre_ghr, pre_phr);
  (* keep = "true" *) wire [8:0] ph_i3_idx = itb3_idx(32'd0, pre_ghr, pre_phr);
  wire [PHT_BITS-1:0]  pa_idx0   = bim_hash(pre_pc);
  wire [TAGE_BITS-1:0] pa_idx1   = pre_x.t ^ ph_idx1;
  wire [TAG_W-1:0]     pa_tag1   = fold_tag1(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx2   = pre_x.t ^ ph_idx2;
  wire [TAG_W-1:0]     pa_tag2   = fold_tag2(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx3   = pre_x.t ^ ph_idx3;
  wire [TAG_W-1:0]     pa_tag3   = fold_tag3(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx4   = pre_x.t ^ ph_idx4;
  wire [TAG_W-1:0]     pa_tag4   = fold_tag4(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx5   = pre_x.t ^ ph_idx5;
  wire [TAG_W-1:0]     pa_tag5   = fold_tag5(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx6   = pre_x.t ^ ph_idx6;
  wire [TAG_W-1:0]     pa_tag6   = fold_tag6(pre_pc, pre_ghr, pre_phr);
  wire [SC_BITS-1:0]   pa_scl1   = {pre_x.s, 5'd0} ^ sc_loc1_idx(32'd0, pre_lhist);
  wire [SC_BITS-1:0]   pa_scl2   = pre_x.g         ^ sc_glo_idx(32'd0, pre_ghr);
  wire [SC_BITS-1:0]   pa_scb    = {pre_x.b, 2'd0} ^ sc_bias_idx(32'd0, pre_ghr);
  wire [LOOP_BITS-1:0] pa_lidx   = pre_x.l;                       // loop_idx(pre_pc)
  wire [9:0]           pa_i0_idx = itb0_idx(pre_pc);
  wire [8:0]           pa_i1_idx = pre_x.b ^ ph_i1_idx;
  wire [12:0]          pa_i1_tag = itb1_tag(pre_pc, pre_ghr, pre_phr);
  wire [8:0]           pa_i2_idx = pre_x.b ^ ph_i2_idx;
  wire [12:0]          pa_i2_tag = itb2_tag(pre_pc, pre_ghr, pre_phr);
  wire [8:0]           pa_i3_idx = pre_x.b ^ ph_i3_idx;
  wire [12:0]          pa_i3_tag = itb3_tag(pre_pc, pre_ghr, pre_phr);

  // Registered tags aligned with 1-cycle BRAM Port-A read outputs!
  logic [TAG_W-1:0]     d_tag1_q, d_tag2_q, d_tag3_q, d_tag4_q, d_tag5_q, d_tag6_q;
  logic [12:0]          d_i1_tag_q, d_i2_tag_q, d_i3_tag_q;
  logic [LOOP_BITS-1:0] d_lidx_q;
`ifdef SIMULATION
  logic [31:0]         dbg_pre_pc_q;
  logic [GHR_BITS-1:0] dbg_pre_ghr_q;
  logic [PHR_BITS-1:0] dbg_pre_phr_q;
`endif

  // Port-A BRAM outputs (pure BRAM OREGs!)
  logic [1:0]        d_e0_q;
  logic [TAGE_W-1:0] d_e1_q, d_e2_q, d_e3_q, d_e4_q, d_e5_q, d_e6_q;
  logic [5:0]        d_scl1_q, d_scl2_q, d_scb_q;
  logic [35:0]       d_larch_q;
  logic [31:0]       d_i0_tgt_q;
  logic [44:0]       d_i1_e_q, d_i2_e_q, d_i3_e_q;

  // --------------------------------------------------------------------------
  // 7. 2-Cycle TDP Port-B Training FSM + 4-Entry Training FIFO + Idle u-Aging
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [31:0]         pc;
    logic                taken;
    logic                mispredict;
    logic                target_lt_pc;
    logic                loop_used;
    logic [GHR_BITS-1:0] ghr;
    logic [PHR_BITS-1:0] phr;
    logic [7:0]          lhist;
    logic [2:0]          prov;
    logic                tage_pred;
    logic                tage_final;
    logic                alt_pred;
    logic                sc_pred;
    logic [6:0]          sc_abs;
  } tr_item_t;

  localparam int TR_W = $bits(tr_item_t);
  (* ram_style = "distributed" *) logic [TR_W-1:0] tr_fifo [0:3];
`ifdef SIMULATION
  initial for (int i = 0; i < 4; i++) tr_fifo[i] = '0;
`endif
  logic [1:0] tr_head, tr_tail;
  logic [2:0] tr_cnt;
  logic       tr_wr_phase; // 0=TR_RD (read Port B), 1=TR_WR (modify & write Port B)
  tr_item_t   tr_cur;

  // Port-B addresses (from tr_fifo[tr_head] in RD phase, held in tr_cur for WR phase; u_age_idx when aging!)
  tr_item_t   tr_addr_src;
  wire  [TR_W-1:0] tr_rd = tr_fifo[tr_head];
  assign tr_addr_src = tr_wr_phase ? tr_cur : tr_item_t'(tr_rd);
  wire u_age_rd_now  = u_age_active && !tr_wr_phase && !u_age_phase && (tr_cnt == 3'd0);
  wire u_age_bus     = u_age_phase || u_age_rd_now;

  wire [PHT_BITS-1:0]  pb_idx0 = bim_hash(tr_addr_src.pc);
  wire [TAGE_BITS-1:0] pb_idx1 = u_age_bus ? u_age_idx : fold_idx1(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAG_W-1:0]     pb_tag1 = fold_tag1(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx2 = u_age_bus ? u_age_idx : fold_idx2(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAG_W-1:0]     pb_tag2 = fold_tag2(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx3 = u_age_bus ? u_age_idx : fold_idx3(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAG_W-1:0]     pb_tag3 = fold_tag3(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx4 = u_age_bus ? u_age_idx : fold_idx4(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAG_W-1:0]     pb_tag4 = fold_tag4(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx5 = u_age_bus ? u_age_idx : fold_idx5(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAG_W-1:0]     pb_tag5 = fold_tag5(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx6 = u_age_bus ? u_age_idx : fold_idx6(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAG_W-1:0]     pb_tag6 = fold_tag6(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [SC_BITS-1:0]   pb_scl1 = sc_loc1_idx(tr_addr_src.pc, tr_addr_src.lhist);
  wire [SC_BITS-1:0]   pb_scl2 = sc_glo_idx(tr_addr_src.pc, tr_addr_src.ghr);
  wire [SC_BITS-1:0]   pb_scb  = sc_bias_idx(tr_addr_src.pc, tr_addr_src.ghr);
  wire [LOOP_BITS-1:0] pb_lidx = loop_idx(tr_addr_src.pc);
  wire [10:0]          pb_ltag = loop_tag(tr_addr_src.pc);

  logic [1:0]        pb_e0_q;
  logic [TAGE_W-1:0] pb_e1_q, pb_e2_q, pb_e3_q, pb_e4_q, pb_e5_q, pb_e6_q;
  logic [5:0]        pb_scl1_q, pb_scl2_q, pb_scb_q;
  logic [35:0]       pb_larch_q;

  logic              we_t0, we_t1, we_t2, we_t3, we_t4, we_t5, we_t6, we_sc, we_lp, lp_alloc_now;
  logic [1:0]        wd_t0;
  logic [TAGE_W-1:0] wd_t1, wd_t2, wd_t3, wd_t4, wd_t5, wd_t6;
  logic [5:0]        wd_scl1, wd_scl2, wd_scb;
  logic [35:0]       wd_lp;

  // Canonical TDP BRAM Instances (12 RAMB36E2 + 5 RAMB18E2 = 14.5 RAMB36E2!)
  tdp_bram_bpu #(.DEPTH(1<<PHT_BITS), .ADDR_BITS(PHT_BITS),  .DATA_W(2),      .INIT_VAL(2'b10)) u_t0 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx0), .dout_a(d_e0_q),
    .we_b(we_t0), .addr_b(pb_idx0), .din_b(wd_t0), .dout_b(pb_e0_q)
  );
  tdp_bram_bpu_sl #(.DEPTH(TAGE_SZ), .ADDR_BITS(TAGE_BITS), .DATA_W(TAGE_W)) u_t1 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx1), .dout_a(d_e1_q),
    .we_b(we_t1), .addr_b(pb_idx1), .din_b(wd_t1), .dout_b(pb_e1_q)
  );
  tdp_bram_bpu_sl #(.DEPTH(TAGE_SZ), .ADDR_BITS(TAGE_BITS), .DATA_W(TAGE_W)) u_t2 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx2), .dout_a(d_e2_q),
    .we_b(we_t2), .addr_b(pb_idx2), .din_b(wd_t2), .dout_b(pb_e2_q)
  );
  tdp_bram_bpu_sl #(.DEPTH(TAGE_SZ), .ADDR_BITS(TAGE_BITS), .DATA_W(TAGE_W)) u_t3 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx3), .dout_a(d_e3_q),
    .we_b(we_t3), .addr_b(pb_idx3), .din_b(wd_t3), .dout_b(pb_e3_q)
  );
  tdp_bram_bpu_sl #(.DEPTH(TAGE_SZ), .ADDR_BITS(TAGE_BITS), .DATA_W(TAGE_W)) u_t4 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx4), .dout_a(d_e4_q),
    .we_b(we_t4), .addr_b(pb_idx4), .din_b(wd_t4), .dout_b(pb_e4_q)
  );
  tdp_bram_bpu_sl #(.DEPTH(TAGE_SZ), .ADDR_BITS(TAGE_BITS), .DATA_W(TAGE_W)) u_t5 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx5), .dout_a(d_e5_q),
    .we_b(we_t5), .addr_b(pb_idx5), .din_b(wd_t5), .dout_b(pb_e5_q)
  );
  tdp_bram_bpu_sl #(.DEPTH(TAGE_SZ), .ADDR_BITS(TAGE_BITS), .DATA_W(TAGE_W)) u_t6 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx6), .dout_a(d_e6_q),
    .we_b(we_t6), .addr_b(pb_idx6), .din_b(wd_t6), .dout_b(pb_e6_q)
  );
  tdp_bram_bpu #(.DEPTH(SC_SZ),       .ADDR_BITS(SC_BITS),   .DATA_W(6),      .INIT_VAL(6'd0)) u_scl1 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_scl1), .dout_a(d_scl1_q),
    .we_b(we_sc), .addr_b(pb_scl1), .din_b(wd_scl1), .dout_b(pb_scl1_q)
  );
  tdp_bram_bpu #(.DEPTH(SC_SZ),       .ADDR_BITS(SC_BITS),   .DATA_W(6),      .INIT_VAL(6'd0)) u_scl2 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_scl2), .dout_a(d_scl2_q),
    .we_b(we_sc), .addr_b(pb_scl2), .din_b(wd_scl2), .dout_b(pb_scl2_q)
  );
  tdp_bram_bpu #(.DEPTH(SC_SZ),       .ADDR_BITS(SC_BITS),   .DATA_W(6),      .INIT_VAL(6'd0)) u_scb (
    .clk(clk), .en_a(pre_en), .addr_a(pa_scb),  .dout_a(d_scb_q),
    .we_b(we_sc), .addr_b(pb_scb),  .din_b(wd_scb),  .dout_b(pb_scb_q)
  );
  if (LOOP_PRED) begin : g_loop
    tdp_bram_bpu #(.DEPTH(LOOP_SZ),   .ADDR_BITS(LOOP_BITS), .DATA_W(36),     .INIT_VAL(36'd0)) u_loop_arch (
      .clk(clk), .en_a(pre_en), .addr_a(pa_lidx), .dout_a(d_larch_q),
      .we_b(we_lp), .addr_b(pb_lidx), .din_b(wd_lp), .dout_b(pb_larch_q)
    );
  end else begin : g_no_loop
    assign d_larch_q  = '0;                   // never a hit: everything of the loop predictor disappears
    assign pb_larch_q = '0;
  end

  // 4-Level SDP BRAM ITTAGE (4 RAMB36E2 + 6 LUTRAMs for 1-bit usefulness!)
  (* ram_style = "distributed" *) logic itb1_u [0:511];
  (* ram_style = "distributed" *) logic itb2_u [0:511];
  (* ram_style = "distributed" *) logic itb3_u [0:511];

  logic        we_itb0, we_itb1, we_itb2, we_itb3;
  logic        itb1_u_we, itb2_u_we, itb3_u_we;
  logic        itb1_u_wd, itb2_u_wd, itb3_u_wd;
  logic [9:0]  ex_i0_idx;
  logic [8:0]  ex_i1_idx, ex_i2_idx, ex_i3_idx;
  logic [12:0] ex_i1_tag, ex_i2_tag, ex_i3_tag;

  sdp_bram_bpu #(.DEPTH(1024), .ADDR_BITS(10), .DATA_W(32), .INIT_VAL(32'h0001_0000)) u_itb0 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i0_idx), .dout_a(d_i0_tgt_q),
    .we_b(we_itb0), .addr_b(ex_i0_idx), .din_b(ex_br_q.target)
  );
  sdp_bram_bpu #(.DEPTH(512),  .ADDR_BITS(9),  .DATA_W(45), .INIT_VAL(45'd0)) u_itb1 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i1_idx), .dout_a(d_i1_e_q),
    .we_b(we_itb1), .addr_b(ex_i1_idx), .din_b({ex_i1_tag ^ {13{ex_itb_kill}}, ex_br_q.target})
  );
  sdp_bram_bpu #(.DEPTH(512),  .ADDR_BITS(9),  .DATA_W(45), .INIT_VAL(45'd0)) u_itb2 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i2_idx), .dout_a(d_i2_e_q),
    .we_b(we_itb2), .addr_b(ex_i2_idx), .din_b({ex_i2_tag ^ {13{ex_itb_kill}}, ex_br_q.target})
  );
  sdp_bram_bpu #(.DEPTH(512),  .ADDR_BITS(9),  .DATA_W(45), .INIT_VAL(45'd0)) u_itb3 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i3_idx), .dout_a(d_i3_e_q),
    .we_b(we_itb3), .addr_b(ex_i3_idx), .din_b({ex_i3_tag ^ {13{ex_itb_kill}}, ex_br_q.target})
  );

  // --------------------------------------------------------------------------
  // 8. D2a / UC_F2 Fast Prediction Evaluation (from PURE BRAM OREGs!)
  // --------------------------------------------------------------------------
  wire d_h1 = (d_e1_q[TAGE_W-1:5] == d_tag1_q);
  wire d_h2 = (d_e2_q[TAGE_W-1:5] == d_tag2_q);
  wire d_h3 = (d_e3_q[TAGE_W-1:5] == d_tag3_q);
  wire d_h4 = (d_e4_q[TAGE_W-1:5] == d_tag4_q);
  wire d_h5 = (d_e5_q[TAGE_W-1:5] == d_tag5_q);
  wire d_h6 = (d_e6_q[TAGE_W-1:5] == d_tag6_q);

  logic [2:0] d_prov;
  logic       d_prov_pred, d_alt_pred, d_weak_na, d_tage_final;
  logic       d_sc_pred, d_tage_sc_final;
  logic [6:0] d_sc_abs;

  logic signed [7:0] sc_hi_q [0:7];
  logic signed [7:0] sc_lo_q [0:7];
  wire  [7:0] sc_a8     = {{2{d_scl1_q[5]}}, d_scl1_q};
  wire  [7:0] sc_b8     = {{2{d_scl2_q[5]}}, d_scl2_q};
  wire  [7:0] sc_c8     = {{2{d_scb_q[5]}},  d_scb_q};
  wire  [7:0] sc_csa_s  = sc_a8 ^ sc_b8 ^ sc_c8;
  wire  [7:0] sc_csa_c  = {((sc_a8[6:0] & sc_b8[6:0]) | (sc_b8[6:0] & sc_c8[6:0]) | (sc_a8[6:0] & sc_c8[6:0])), 1'b0};
  wire  signed [7:0] sc_w3_par = $signed(sc_csa_s) + $signed(sc_csa_c);
  logic [7:0] sc_gt_k, sc_lt_k;
  always_comb begin
    for (int k = 0; k < 8; k++) begin
      sc_gt_k[k] = (sc_w3_par > sc_hi_q[k]);
      sc_lt_k[k] = (sc_w3_par < sc_lo_q[k]);
    end
  end

  always_comb begin
    logic [2:0]        p_ctr, eff_ctr;
    logic [1:0]        p_u;
    logic signed [7:0] tage_w, sc_s;
    p_ctr = 3'd0;
    p_u   = 2'd0;

    if (d_h6) begin
      d_prov     = 3'd6; p_ctr = d_e6_q[4:2]; p_u = d_e6_q[1:0];
      d_alt_pred = d_h5 ? d_e5_q[4] : d_h4 ? d_e4_q[4] : d_h3 ? d_e3_q[4] :
                   d_h2 ? d_e2_q[4] : d_h1 ? d_e1_q[4] : d_e0_q[1];
    end else if (d_h5) begin
      d_prov     = 3'd5; p_ctr = d_e5_q[4:2]; p_u = d_e5_q[1:0];
      d_alt_pred = d_h4 ? d_e4_q[4] : d_h3 ? d_e3_q[4] :
                   d_h2 ? d_e2_q[4] : d_h1 ? d_e1_q[4] : d_e0_q[1];
    end else if (d_h4) begin
      d_prov     = 3'd4; p_ctr = d_e4_q[4:2]; p_u = d_e4_q[1:0];
      d_alt_pred = d_h3 ? d_e3_q[4] : d_h2 ? d_e2_q[4] : d_h1 ? d_e1_q[4] : d_e0_q[1];
    end else if (d_h3) begin
      d_prov     = 3'd3; p_ctr = d_e3_q[4:2]; p_u = d_e3_q[1:0];
      d_alt_pred = d_h2 ? d_e2_q[4] : d_h1 ? d_e1_q[4] : d_e0_q[1];
    end else if (d_h2) begin
      d_prov     = 3'd2; p_ctr = d_e2_q[4:2]; p_u = d_e2_q[1:0];
      d_alt_pred = d_h1 ? d_e1_q[4] : d_e0_q[1];
    end else if (d_h1) begin
      d_prov     = 3'd1; p_ctr = d_e1_q[4:2]; p_u = d_e1_q[1:0];
      d_alt_pred = d_e0_q[1];
    end else begin
      d_prov     = 3'd0; p_ctr = {d_e0_q[1], ~d_e0_q[1], d_e0_q[0]}; p_u = 2'd3;
      d_alt_pred = d_e0_q[1];
    end

    eff_ctr      = p_ctr;
    d_prov_pred  = (d_prov == 3'd0) ? d_e0_q[1] : p_ctr[2];
    d_weak_na    = (d_prov != 3'd0) && (p_u == 2'd0) && (p_ctr == 3'b100 || p_ctr == 3'b011);
    d_tage_final = (d_weak_na && use_alt_ctr[3]) ? d_alt_pred : d_prov_pred;

    d_tage_sc_final = d_tage_final ? !sc_lt_k[eff_ctr] : sc_gt_k[eff_ctr];

    case (eff_ctr)
      3'd0:    tage_w = -8'sd21;
      3'd1:    tage_w = -8'sd15;
      3'd2:    tage_w = -8'sd9;
      3'd3:    tage_w = -8'sd3;
      3'd4:    tage_w =  8'sd3;
      3'd5:    tage_w =  8'sd9;
      3'd6:    tage_w =  8'sd15;
      default: tage_w =  8'sd21;
    endcase
    sc_s      = tage_w + sc_w3_par;
    d_sc_pred = !sc_s[7];
    d_sc_abs  = sc_s[7] ? 7'(-sc_s) : sc_s[6:0];
  end

  // 64-Entry Direct-Mapped BRAM Loop Predictor lookup (pure BRAM OREG + 1-LUT6 spec_iter!)
  wire [LOOP_BITS-1:0] d_lidx      = loop_idx(d_br_pc);
  wire [10:0]          d_ltag      = loop_tag(d_br_pc);
  wire                 d_l_valid   = d_larch_q[35];
  wire                 d_l_dir     = d_larch_q[34];
  wire [2:0]           d_l_conf    = d_larch_q[33:31];
  wire [10:0]          d_l_tag     = d_larch_q[30:20];
  wire [9:0]           d_l_past    = d_larch_q[19:10];
  wire [9:0]           d_l_arch    = d_larch_q[9:0];
  wire [9:0]           d_l_spec    = loop_spec_valid[d_lidx] ? loop_spec_ram[d_lidx] : d_l_arch;
  wire                 d_loop_hit  = d_l_valid && (d_l_tag == d_ltag) && (d_lidx_q == d_lidx);
  wire                 d_loop_use  = d_loop_hit && (d_l_conf >= 3'd3) && (d_l_past >= 10'd2);
  wire                 d_loop_pred = (d_l_spec == d_l_past) ? !d_l_dir : d_l_dir;

  wire d_uncond      = d_is_ret || d_is_ind || !d_is_cond;
  assign d_dir_known = d_uncond || d_loop_use;
  assign d_dir_val   = !LOOP_PRED || d_uncond || d_loop_pred;      // (looked at only if d_dir_known)
  assign d_dir_cnt   = d_tage_sc_final;

  // 4-Level Tagged BRAM ITTAGE lookup (pure BRAM OREGs -> 13-bit tag compare!)
  wire        d_i3_hit   = (d_i3_e_q[44:32] == d_i3_tag_q);
  wire        d_i2_hit   = (d_i2_e_q[44:32] == d_i2_tag_q);
  wire        d_i1_hit   = (d_i1_e_q[44:32] == d_i1_tag_q);
  wire [1:0]  d_itb_prov = d_i3_hit ? 2'd3 : d_i2_hit ? 2'd2 : d_i1_hit ? 2'd1 : 2'd0;
  // A return whose address is not in the return stack is a jump (PUSH / RET, or PUSH / JMP to a function): the tagged tables learn it, and a hit there
  // wins over the return stack, which then keeps its top. The base table is only for the other indirect branches.
  wire        d_ret_pop  = d_is_ret && !d_i1_hit && !d_i2_hit && !d_i3_hit;
  wire [31:0] d_ras_top  = ras_q.adr;
  wire [31:0] d_ind_tgt  = d_i3_hit ? d_i3_e_q[31:0] :
                           d_i2_hit ? d_i2_e_q[31:0] :
                           d_i1_hit ? d_i1_e_q[31:0] : d_is_ret ? d_ras_top : d_i0_tgt_q;

  // Return stack after the branch in the decode stage
  wire [RAS_BITS-1:0] ras_dn = ras_below[ras_q.nos];              // the entry two below the top
  ras_t               d_ras_next;
  always_comb begin
    d_ras_next = ras_q;
    if (d_br_valid && d_is_call)      d_ras_next = '{top: ras_q.nxt, nos: ras_q.top, nxt: ras_q.nxt + 1'b1, adr: d_next_pc};
    else if (d_br_valid && d_ret_pop) d_ras_next = '{top: ras_q.nos, nos: ras_dn,    nxt: ras_q.nxt,        adr: ras_nos_adr_q};
  end

  assign d_br_tag = br_alloc_ptr;
  assign f1_hist    = ghr[7:0];
  // (without the late tag compare: fetch has followed the stack)
  assign f1_ras_top = (d_br_valid && d_is_call) ? d_next_pc : (d_br_valid && d_is_ret) ? ras_nos_adr_q : ras_q.adr;

  wire [31:0] d_tgt_if_taken = (d_is_ret || d_is_ind) ? d_ind_tgt : d_direct_target;
  assign d_tgt_taken = d_tgt_if_taken;
  // Parallel target comparisons IN PARALLEL with ITTAGE tag compare & 32b mux
  wire        d_dir_match    = (d_f1_pred_target == d_direct_target);
  wire        d_ras_match    = (d_f1_pred_target == d_ras_top);
  wire        d_i0_match     = (d_f1_pred_target == d_i0_tgt_q);
  wire        d_i1_match     = (d_f1_pred_target == d_i1_e_q[31:0]);
  wire        d_i2_match     = (d_f1_pred_target == d_i2_e_q[31:0]);
  wire        d_i3_match     = (d_f1_pred_target == d_i3_e_q[31:0]);
  wire        d_ind_match    = d_i3_hit ? d_i3_match : d_i2_hit ? d_i2_match : d_i1_hit ? d_i1_match : d_is_ret ? d_ras_match : d_i0_match;
  wire        d_tgt_match    = (d_is_ret || d_is_ind) ? d_ind_match : d_dir_match;

  assign d_pred_taken  = d_dir_known ? d_dir_val : d_dir_cnt;
  assign d_pred_target = d_pred_taken ? d_tgt_if_taken : d_next_pc;
  assign d_ovr_tkn     = d_br_valid && !(d_f1_pred_taken && d_tgt_match);
  assign d_ovr_not     = d_br_valid && d_f1_pred_taken;

  // --------------------------------------------------------------------------
  // 9. Port-B TAGE + SC + Loop Combinational Update Logic (tr_wr_phase / u_age_phase)
  // --------------------------------------------------------------------------
  function automatic logic [2:0] sat3(input logic [2:0] c, input logic inc);
    if (inc) return (c == 3'b111) ? 3'b111 : (c + 3'd1);
    else     return (c == 3'b000) ? 3'b000 : (c - 3'd1);
  endfunction

  function automatic logic [1:0] sat2(input logic [1:0] c, input logic inc);
    if (inc) return (c == 2'b11) ? 2'b11 : (c + 2'd1);
    else     return (c == 2'b00) ? 2'b00 : (c - 2'd1);
  endfunction

  function automatic logic [5:0] sat_s6(input logic [5:0] v, input logic inc);
    logic signed [5:0] sv;
    sv = $signed(v);
    if (inc) return (sv == 6'sd31)  ? 6'sd31  : (sv + 6'sd1);
    else     return (sv == -6'sd32) ? -6'sd32 : (sv - 6'sd1);
  endfunction

  always_comb begin
    logic        tage_wrong, diff_alt, prov_ok;
    logic [2:0]  pv, c1, c2, alloc_t, new_ctr;
    logic [6:1]  alloc_w;
    logic [5:0]  cand_u0;
    logic [6:0]  sc_train_lim;
    logic        lp_v, lp_dir;
    logic [2:0]  lp_conf, lp_conf_n;
    logic [10:0] lp_tag;
    logic [9:0]  lp_past, lp_aiter, lp_past_n, lp_aiter_n;

    we_t0 = 1'b0; we_t1 = 1'b0; we_t2 = 1'b0; we_t3 = 1'b0;
    we_t4 = 1'b0; we_t5 = 1'b0; we_t6 = 1'b0; we_sc = 1'b0;
    we_lp = 1'b0; lp_alloc_now = 1'b0;
    wd_t0 = pb_e0_q; wd_t1 = pb_e1_q; wd_t2 = pb_e2_q; wd_t3 = pb_e3_q;
    wd_t4 = pb_e4_q; wd_t5 = pb_e5_q; wd_t6 = pb_e6_q;
    wd_scl1 = pb_scl1_q; wd_scl2 = pb_scl2_q; wd_scb = pb_scb_q;
    wd_lp   = pb_larch_q;

    pv           = tr_cur.prov;
    prov_ok      = (tr_cur.tage_pred == tr_cur.taken);
    // Gate allocation on true post-use_alt TAGE misprediction (stops weak_na ping-pong!)
    tage_wrong   = (tr_cur.tage_final != tr_cur.taken);
    diff_alt     = (tr_cur.tage_pred != tr_cur.alt_pred);
    new_ctr      = tr_cur.taken ? 3'b100 : 3'b011;
    sc_train_lim = {1'b0, sc_thresh} + 7'd8;

    cand_u0[0] = (pv < 3'd1) && (pb_e1_q[1:0] == 2'd0);
    cand_u0[1] = (pv < 3'd2) && (pb_e2_q[1:0] == 2'd0);
    cand_u0[2] = (pv < 3'd3) && (pb_e3_q[1:0] == 2'd0);
    cand_u0[3] = (pv < 3'd4) && (pb_e4_q[1:0] == 2'd0);
    cand_u0[4] = (pv < 3'd5) && (pb_e5_q[1:0] == 2'd0);
    cand_u0[5] = (pv < 3'd6) && (pb_e6_q[1:0] == 2'd0);

    // Relative Seznec skip works uniformly for ALL pv = 0..5 (fixes pv>=3 never skipping T4!)
    c1 = 3'd0;
    c2 = 3'd0;
    for (int k = 0; k < 6; k++) begin
      if (cand_u0[k]) begin
        if (c1 == 3'd0)      c1 = 3'(k + 1);
        else if (c2 == 3'd0) c2 = 3'(k + 1);
      end
    end
    alloc_t = (!ALLOC_TWO && (alloc_lfsr[1:0] == 2'b00) && (c2 != 3'd0)) ? c2 : c1;
    for (int k = 1; k <= 6; k++) alloc_w[k] = (alloc_t == 3'(k)) || (ALLOC_TWO && (c2 == 3'(k)));

    // Loop predictor BRAM RMW payload prep
    lp_v       = pb_larch_q[35];
    lp_dir     = pb_larch_q[34];
    lp_conf    = pb_larch_q[33:31];
    lp_tag     = pb_larch_q[30:20];
    lp_past    = pb_larch_q[19:10];
    lp_aiter   = pb_larch_q[9:0];
    lp_conf_n  = lp_conf;
    lp_past_n  = lp_past;
    lp_aiter_n = lp_aiter;

    if (u_age_phase) begin
      // Background idle-cycle TAGE u-aging: gently halve u[1:0] -> {1'b0, u[1]} across T1..T6
      we_t1 = 1'b1; wd_t1 = {pb_e1_q[TAGE_W-1:2], 1'b0, pb_e1_q[1]};
      we_t2 = 1'b1; wd_t2 = {pb_e2_q[TAGE_W-1:2], 1'b0, pb_e2_q[1]};
      we_t3 = 1'b1; wd_t3 = {pb_e3_q[TAGE_W-1:2], 1'b0, pb_e3_q[1]};
      we_t4 = 1'b1; wd_t4 = {pb_e4_q[TAGE_W-1:2], 1'b0, pb_e4_q[1]};
      we_t5 = 1'b1; wd_t5 = {pb_e5_q[TAGE_W-1:2], 1'b0, pb_e5_q[1]};
      we_t6 = 1'b1; wd_t6 = {pb_e6_q[TAGE_W-1:2], 1'b0, pb_e6_q[1]};
    end else if (tr_wr_phase) begin
      // 1. Update TAGE provider counter & 2-bit usefulness
      case (pv)
        3'd0: begin we_t0 = 1'b1; wd_t0 = sat2(pb_e0_q, tr_cur.taken); end
        3'd1: begin we_t1 = 1'b1; wd_t1 = {pb_e1_q[TAGE_W-1:5], sat3(pb_e1_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e1_q[1:0], prov_ok) : pb_e1_q[1:0]}; end
        3'd2: begin we_t2 = 1'b1; wd_t2 = {pb_e2_q[TAGE_W-1:5], sat3(pb_e2_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e2_q[1:0], prov_ok) : pb_e2_q[1:0]}; end
        3'd3: begin we_t3 = 1'b1; wd_t3 = {pb_e3_q[TAGE_W-1:5], sat3(pb_e3_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e3_q[1:0], prov_ok) : pb_e3_q[1:0]}; end
        3'd4: begin we_t4 = 1'b1; wd_t4 = {pb_e4_q[TAGE_W-1:5], sat3(pb_e4_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e4_q[1:0], prov_ok) : pb_e4_q[1:0]}; end
        3'd5: begin we_t5 = 1'b1; wd_t5 = {pb_e5_q[TAGE_W-1:5], sat3(pb_e5_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e5_q[1:0], prov_ok) : pb_e5_q[1:0]}; end
        default: begin we_t6 = 1'b1; wd_t6 = {pb_e6_q[TAGE_W-1:5], sat3(pb_e6_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e6_q[1:0], prov_ok) : pb_e6_q[1:0]}; end
      endcase

      // 2. On TAGE mispredict with pv < 6: take the first (ALLOC_TWO: the first two) of the longer tables with u==0, else gently decrement u!
      if (tage_wrong && (pv < 3'd6)) begin
        if (alloc_t != 3'd0) begin
          if (alloc_w[1]) begin we_t1 = 1'b1; wd_t1 = {pb_tag1, new_ctr, 2'd0}; end
          if (alloc_w[2]) begin we_t2 = 1'b1; wd_t2 = {pb_tag2, new_ctr, 2'd0}; end
          if (alloc_w[3]) begin we_t3 = 1'b1; wd_t3 = {pb_tag3, new_ctr, 2'd0}; end
          if (alloc_w[4]) begin we_t4 = 1'b1; wd_t4 = {pb_tag4, new_ctr, 2'd0}; end
          if (alloc_w[5]) begin we_t5 = 1'b1; wd_t5 = {pb_tag5, new_ctr, 2'd0}; end
          if (alloc_w[6]) begin we_t6 = 1'b1; wd_t6 = {pb_tag6, new_ctr, 2'd0}; end
        end else begin
          if (pv < 3'd1) begin we_t1 = 1'b1; wd_t1 = {pb_e1_q[TAGE_W-1:2], sat2(pb_e1_q[1:0], 1'b0)}; end
          if (pv < 3'd2) begin we_t2 = 1'b1; wd_t2 = {pb_e2_q[TAGE_W-1:2], sat2(pb_e2_q[1:0], 1'b0)}; end
          if (pv < 3'd3) begin we_t3 = 1'b1; wd_t3 = {pb_e3_q[TAGE_W-1:2], sat2(pb_e3_q[1:0], 1'b0)}; end
          if (pv < 3'd4) begin we_t4 = 1'b1; wd_t4 = {pb_e4_q[TAGE_W-1:2], sat2(pb_e4_q[1:0], 1'b0)}; end
          if (pv < 3'd5) begin we_t5 = 1'b1; wd_t5 = {pb_e5_q[TAGE_W-1:2], sat2(pb_e5_q[1:0], 1'b0)}; end
          if (pv < 3'd6) begin we_t6 = 1'b1; wd_t6 = {pb_e6_q[TAGE_W-1:2], sat2(pb_e6_q[1:0], 1'b0)}; end
        end
      end

      // 3. Statistical Corrector perceptron-style weight update
      if ((tr_cur.sc_pred != tr_cur.taken) || (tr_cur.sc_abs < sc_train_lim)) begin
        we_sc   = 1'b1;
        wd_scl1 = sat_s6(pb_scl1_q, tr_cur.taken);
        wd_scl2 = sat_s6(pb_scl2_q, tr_cur.taken);
        wd_scb  = sat_s6(pb_scb_q,  tr_cur.taken);
      end

      // 4. BRAM Loop Predictor RMW update (w/ loop_used demotion & conf-protected eviction!)
      if (lp_v && (lp_tag == pb_ltag)) begin
        we_lp = 1'b1;
        if (tr_cur.taken == lp_dir) begin
          if (lp_aiter != 10'h3FF) lp_aiter_n = lp_aiter + 10'd1;
          else                     lp_conf_n  = 3'd0;
        end else begin
          if ((lp_aiter == lp_past) && (lp_past >= 10'd2)) begin
            if (lp_conf != 3'd7) lp_conf_n = lp_conf + 3'd1;
          end else begin
            lp_past_n = lp_aiter;
            lp_conf_n = (lp_aiter >= 10'd2) ? 3'd1 : 3'd0;
          end
          lp_aiter_n = 10'd0;
        end
        // Immediately demote any loop entry that actually overrode TAGE and mispredicted!
        if (tr_cur.loop_used && tr_cur.mispredict) lp_conf_n = 3'd0;
        wd_lp = {1'b1, lp_dir, lp_conf_n, lp_tag, lp_past_n, lp_aiter_n};
      end else if (tr_cur.mispredict) begin
        we_lp = 1'b1;
        if (!lp_v || (lp_conf == 3'd0)) begin
          lp_alloc_now = 1'b1;
          wd_lp        = {1'b1, (tr_cur.target_lt_pc ? 1'b1 : !tr_cur.taken), 3'd0, pb_ltag, 10'd0, 10'd0};
        end else begin
          // Confidence-protected eviction: decrement hot loop conf instead of clobbering it!
          wd_lp        = {1'b1, lp_dir, (lp_conf - 3'd1), lp_tag, lp_past, lp_aiter};
        end
      end
    end
  end

  // 4-Level ITTAGE Training w/ 1-Bit Usefulness Hysteresis (from 1-cycle registered ex_br_q!)
  wire [GHR_BITS-1:0] tr_ghr        = ex_snap_q.ghr;
  wire [PHR_BITS-1:0] tr_phr        = ex_snap_q.phr;
  wire                ex_train_cond = ex_br_q.valid && !ex_br_q.is_internal && ex_br_q.is_cond;
  // Returns take part when an entry has predicted them, or when they were wrong and the address was not in the return stack. An entry that was wrong
  // although the stack knew the address is removed. (al_m0, al_m1 belong to the return in ex_br_q.)
  wire                ex_ret_known  = ex_br_q.is_ret && (al_m0 || al_m1);
  wire                ex_itb_kill   = ex_ret_known && ex_br_q.mispredict;
  wire                ex_train_itb  = ex_br_q.valid && !ex_br_q.is_internal &&
                                      (ex_br_q.is_ret ? ((ex_snap_q.itb_prov != 2'd0) || (ex_br_q.mispredict && !ex_ret_known)) : ex_br_q.is_ind);

  assign ex_i0_idx = itb0_idx(ex_br_pc_q);
  assign ex_i1_idx = itb1_idx(ex_br_pc_q, tr_ghr, tr_phr);
  assign ex_i1_tag = itb1_tag(ex_br_pc_q, tr_ghr, tr_phr);
  assign ex_i2_idx = itb2_idx(ex_br_pc_q, tr_ghr, tr_phr);
  assign ex_i2_tag = itb2_tag(ex_br_pc_q, tr_ghr, tr_phr);
  assign ex_i3_idx = itb3_idx(ex_br_pc_q, tr_ghr, tr_phr);
  assign ex_i3_tag = itb3_tag(ex_br_pc_q, tr_ghr, tr_phr);

  wire ex_i1_u = itb1_u[ex_i1_idx];
  wire ex_i2_u = itb2_u[ex_i2_idx];
  wire ex_i3_u = itb3_u[ex_i3_idx];

  always_comb begin
    logic [1:0] ip;
    logic       c1_u0, c2_u0, c3_u0, two;
    we_itb0   = 1'b0; we_itb1   = 1'b0; we_itb2   = 1'b0; we_itb3   = 1'b0;
    itb1_u_we = 1'b0; itb2_u_we = 1'b0; itb3_u_we = 1'b0;
    itb1_u_wd = 1'b0; itb2_u_wd = 1'b0; itb3_u_wd = 1'b0;
    ip        = ex_snap_q.itb_prov;
    c1_u0     = (ip < 2'd1) && !ex_i1_u;
    c2_u0     = (ip < 2'd2) && !ex_i2_u;
    c3_u0     = (ip < 2'd3) && !ex_i3_u;
    two       = ITB_TWO && !ex_br_q.is_ret;       // (returns: one as before, because ex_itb_kill removes one)

    if (ex_train_itb) begin
      if (!ex_br_q.mispredict) begin
        // Reinforce usefulness of winning tagged provider!
        if      (ip == 2'd1) begin itb1_u_we = 1'b1; itb1_u_wd = 1'b1; end
        else if (ip == 2'd2) begin itb2_u_we = 1'b1; itb2_u_wd = 1'b1; end
        else if (ip == 2'd3) begin itb3_u_we = 1'b1; itb3_u_wd = 1'b1; end
      end else if (ex_itb_kill) begin
        case (ip)
          2'd1:    begin we_itb1 = 1'b1; itb1_u_we = 1'b1; end
          2'd2:    begin we_itb2 = 1'b1; itb2_u_we = 1'b1; end
          2'd3:    begin we_itb3 = 1'b1; itb3_u_we = 1'b1; end
          default: ;
        endcase
      end else begin
        // Provider update w/ 1-hit hysteresis (cold miss clears u first; 2nd miss overwrites target!)
        case (ip)
          2'd0: we_itb0 = !ex_br_q.is_ret;
          2'd1: begin itb1_u_we = 1'b1; itb1_u_wd = 1'b0; if (!ex_i1_u) we_itb1 = 1'b1; end
          2'd2: begin itb2_u_we = 1'b1; itb2_u_wd = 1'b0; if (!ex_i2_u) we_itb2 = 1'b1; end
          default: begin itb3_u_we = 1'b1; itb3_u_wd = 1'b0; if (!ex_i3_u) we_itb3 = 1'b1; end
        endcase
        // Take an entry in the first longer table with u==0 (two: in the first two of them); if all busy, age longer tables!
        // (With one entry two contexts that meet in a table replace each other for ever: neither is right there once, so u stays 0 and the next table is never asked.
        // The dispatch jumps of m88ksim and perl were wrong up to 3.5 and 2.2 times per 1000 instructions for that reason. Probe: u_ind_ctx)
        if (ip < 2'd3) begin
          if (c1_u0 || c2_u0 || c3_u0) begin
            if (c1_u0)                                                 begin we_itb1 = 1'b1; itb1_u_we = 1'b1; itb1_u_wd = 1'b0; end
            if (c2_u0 && (two || !c1_u0))                              begin we_itb2 = 1'b1; itb2_u_we = 1'b1; itb2_u_wd = 1'b0; end
            if (c3_u0 && !(two ? (c1_u0 && c2_u0) : (c1_u0 || c2_u0))) begin we_itb3 = 1'b1; itb3_u_we = 1'b1; itb3_u_wd = 1'b0; end
          end else begin
            if (ip < 2'd1) begin itb1_u_we = 1'b1; itb1_u_wd = 1'b0; end
            if (ip < 2'd2) begin itb2_u_we = 1'b1; itb2_u_wd = 1'b0; end
            itb3_u_we = 1'b1; itb3_u_wd = 1'b0;
          end
        end
      end
    end
  end

  wire br_snap_t ret_snap = br_snap_t'(br_snap_mem[ret_br_tag]);
  wire br_ras_t  ret_ras  = br_ras_t'(br_ras_mem[ret_br_tag]);
  wire br_post_t ret_post = br_post_t'(br_post_mem[ret_br_tag]);

`ifdef SIMULATION
  integer i_init;
  initial begin
    for (i_init = 0; i_init < (1<<BR_TAG_BITS); i_init++) begin
      br_snap_mem[i_init] = '0;
      br_ras_mem[i_init]  = '0;
      br_post_mem[i_init] = 5'd0;
    end
    for (i_init = 0; i_init < 64; i_init++) begin
      lht_mem[i_init]       = 8'd0;
      loop_spec_ram[i_init] = 10'd0;
    end
    for (i_init = 0; i_init < 512; i_init++) begin
      itb1_u[i_init] = 1'b0;
      itb2_u[i_init] = 1'b0;
      itb3_u[i_init] = 1'b0;
    end
  end
`endif

  // Pure LUTRAM write block (ZERO reset -> 100% distributed RAM inference!)
  always_ff @(posedge clk) begin
    if (ex_br.valid) begin
      br_post_mem[ex_br.br_tag] <= {ex_br.is_internal, ex_br.is_cond, ex_br.taken, (ex_phr_elig && ex_br.taken), ex_pbit};
    end

    if (d_snap_req && !ex_misp_now && !bpu_arch_restore) begin
      br_snap_t ns;
      ns = '{
        br_pc:       d_br_pc,
        ghr:         ghr,
        phr:         phr,
        lhist:       d_lhist_raw,
        prov:        d_prov,
        tage_pred:   d_prov_pred,
        tage_final:  d_tage_final,
        alt_pred:    d_alt_pred,
        weak_na:     d_weak_na,
        sc_pred:     d_sc_pred,
        sc_abs:      d_sc_abs,
        itb_prov:    d_itb_prov,
        loop_hit:    d_br_valid && d_is_cond && d_loop_hit,
        loop_used:   d_br_valid && d_is_cond && d_loop_use,
        loop_dir:    d_l_dir,
        loop_slot:   d_lidx,
        loop_iter:   d_l_spec
      };
      br_snap_mem[br_alloc_ptr] <= ns;
    end

    // LHT RAM64M write
    if (ex_misp_now && !ex_br.is_internal && ex_br.is_cond) begin
      lht_mem[ex_lh_idx] <= {ex_snap.lhist[6:0], ex_br.taken};
    end else if (!bpu_arch_restore && !ex_misp_now && d_br_valid && d_is_cond) begin
      lht_mem[d_lh_idx] <= {d_lhist_raw[6:0], d_pred_taken};
    end

    // Loop spec_iter RAM64M write
    if (ex_misp_now && !ex_br.is_internal && ex_br.is_cond && ex_snap.loop_hit && !ex_snap.loop_used) begin
      loop_spec_ram[ex_snap.loop_slot] <= (ex_br.taken == ex_snap.loop_dir)
                                          ? (ex_snap.loop_iter + 10'd1) : 10'd0;
    end else if (!bpu_arch_restore && !ex_misp_now && d_br_valid && d_is_cond && d_loop_hit) begin
      loop_spec_ram[d_lidx] <= (d_pred_taken == d_l_dir) ? (d_l_spec + 10'd1) : 10'd0;
    end

    // ITTAGE 1-bit usefulness RAM256X1S writes
    if (itb1_u_we) itb1_u[ex_i1_idx] <= itb1_u_wd;
    if (itb2_u_we) itb2_u[ex_i2_idx] <= itb2_u_wd;
    if (itb3_u_we) itb3_u[ex_i3_idx] <= itb3_u_wd;
  end

  // Control FFs, BRAM-Tag Alignment, Training FIFO, Idle u-Aging & Circular Stack RAS
  wire d_pbit = d_br_pc[2] ^ d_br_pc[4] ^ d_tgt_if_taken[2] ^ d_tgt_if_taken[4];   // (looked at only if the branch is taken)

  always_ff @(posedge clk) begin
    if (rst) begin
      ex_br_q           <= '0;
      ex_snap_q         <= '0;
      ghr               <= '0;
      phr               <= '0;
      ras_q             <= '{top: '0, nos: '0, nxt: RAS_BITS'(1), adr: 32'h0001_0000};
      ras_nos_adr_q     <= 32'h0001_0000;
      al_v_q            <= 1'b0;
      al_more_q         <= 1'b0;
      al2_q             <= 1'b0;
      arch_ghr          <= '0;
      arch_phr          <= '0;
      arch_ras_q        <= '{top: '0, nos: '0, nxt: RAS_BITS'(1), adr: 32'h0001_0000};
      arch_br_alloc_ptr <= '0;
      ftb_val0          <= '0;
      ftb_val1          <= '0;
      ftb_lru           <= '0;
      ftb_tr_v_q        <= 1'b0;
      ftb_tr_clr_q      <= 1'b0;
      ftb_tr_tkn_q      <= 1'b0;
      ftb_tr_fidx_q     <= '0;
      ftb_tr_ftag_q     <= '0;
      ftb_tr_tgt_q      <= 32'd0;
      ftb_tr_end_q      <= 4'd0;
      use_alt_ctr       <= 4'd8;
      alloc_lfsr        <= 3'd1;
      sc_thresh         <= 6'd18;
      sc_th_ctr         <= 5'd16;
      sc_hi_q[0]        <=  8'sd39; sc_lo_q[0] <=  8'sd3;
      sc_hi_q[1]        <=  8'sd33; sc_lo_q[1] <= -8'sd3;
      sc_hi_q[2]        <=  8'sd27; sc_lo_q[2] <= -8'sd9;
      sc_hi_q[3]        <=  8'sd21; sc_lo_q[3] <= -8'sd15;
      sc_hi_q[4]        <=  8'sd15; sc_lo_q[4] <= -8'sd21;
      sc_hi_q[5]        <=  8'sd9;  sc_lo_q[5] <= -8'sd27;
      sc_hi_q[6]        <=  8'sd3;  sc_lo_q[6] <= -8'sd33;
      sc_hi_q[7]        <= -8'sd3;  sc_lo_q[7] <= -8'sd39;
      u_age_cnt         <= 17'd0;
      u_age_active      <= 1'b0;
      u_age_phase       <= 1'b0;
      u_age_idx         <= '0;
      br_alloc_ptr      <= '0;
      tr_head           <= 2'd0;
      tr_tail           <= 2'd0;
      tr_cnt            <= 3'd0;
      tr_wr_phase       <= 1'b0;
      tr_cur            <= '0;
      d_tag1_q          <= '0; d_tag2_q <= '0; d_tag3_q <= '0;
      d_tag4_q          <= '0; d_tag5_q <= '0; d_tag6_q <= '0;
      d_i1_tag_q        <= '0; d_i2_tag_q <= '0; d_i3_tag_q <= '0;
      d_lidx_q          <= '0;
      loop_spec_valid   <= '0;
`ifdef SIMULATION
      dbg_pre_pc_q      <= 32'd0;
      dbg_pre_ghr_q     <= '0;
      dbg_pre_phr_q     <= '0;
`endif
    end else begin
      ex_br_q    <= ex_br;
      ex_snap_q  <= ex_snap;
      alloc_lfsr <= alloc_lfsr + 3'd1;

      // Capture 1-cycle-aligned TAGE, ITTAGE & Loop tags alongside BRAM Port-A read!
      if (pre_en) begin
        d_tag1_q   <= pa_tag1;   d_tag2_q <= pa_tag2; d_tag3_q <= pa_tag3;
        d_tag4_q   <= pa_tag4;   d_tag5_q <= pa_tag5; d_tag6_q <= pa_tag6;
        d_i1_tag_q <= pa_i1_tag; d_i2_tag_q <= pa_i2_tag; d_i3_tag_q <= pa_i3_tag;
        d_lidx_q   <= pa_lidx;
`ifdef SIMULATION
        dbg_pre_pc_q  <= pre_pc;
        dbg_pre_ghr_q <= pre_ghr;
        dbg_pre_phr_q <= pre_phr;
`endif
      end

`ifdef SIMULATION
      if (d_br_valid && d_is_cond && !ex_misp_now && !bpu_arch_restore) begin
        if (dbg_pre_pc_q !== d_br_pc || dbg_pre_ghr_q !== ghr || dbg_pre_phr_q !== phr) begin
          $display("BPU PRE-FETCH SYNC MISMATCH: pre_pc=%08x d_br_pc=%08x ghr_eq=%0d phr_eq=%0d",
                   dbg_pre_pc_q, d_br_pc, (dbg_pre_ghr_q === ghr), (dbg_pre_phr_q === phr));
          $fatal(1);
        end
      end
`endif

      // Periodic background TAGE u-aging trigger (every 131,072 cond branches, 0 predict impact!)
      if (ex_train_cond) begin
        u_age_cnt <= u_age_cnt + 17'd1;
        if (u_age_cnt == 17'h1_FFFF) begin
          u_age_active <= 1'b1;
          u_age_idx    <= '0;
        end
      end
      if (u_age_phase) begin
        u_age_phase <= 1'b0;
        if (u_age_idx == {TAGE_BITS{1'b1}}) begin
          u_age_active <= 1'b0;
          u_age_idx    <= '0;
        end else begin
          u_age_idx <= u_age_idx + {{(TAGE_BITS-1){1'b0}}, 1'b1};
        end
      end else if (u_age_rd_now) begin
        u_age_phase <= 1'b1;
      end

      // 2-Cycle TDP Port-B RMW Training FIFO (priority over idle u-aging!)
      begin
        logic push_tr, pop_tr;
        push_tr = ex_train_cond && (tr_cnt < 3'd4);
        pop_tr  = !tr_wr_phase && !u_age_phase && (tr_cnt != 3'd0);
        if (push_tr) begin
          tr_tail <= tr_tail + 2'd1;
        end
        if (tr_wr_phase) begin
          tr_wr_phase <= 1'b0;
        end else if (pop_tr) begin
          tr_cur      <= tr_item_t'(tr_rd);
          tr_head     <= tr_head + 2'd1;
          tr_wr_phase <= 1'b1;
        end
        tr_cnt <= tr_cnt + {2'b0, push_tr} - {2'b0, pop_tr};
      end

      // 1-Cycle Pipelined FTB Training Capture & Valid/LRU Commit
      ftb_tr_v_q    <= (ftb_train_c || (d_ftb_clear && !ex_misp_now)) && !bpu_flush && !bpu_ftb_flush && !bpu_arch_restore;
      ftb_tr_clr_q  <= d_ftb_clear && !ex_misp_now;
      ftb_tr_fidx_q <= dw_fidx_c;
      ftb_tr_ftag_q <= dw_ftag_c;
      ftb_tr_tgt_q  <= d_pred_target;
      ftb_tr_end_q  <= d_br_end_off;
      ftb_tr_tkn_q  <= d_pred_taken;

      if (ftb_tr_v_q && ftb_tr_clr_q) begin
        if (dh0) ftb_val0[ftb_tr_fidx_q] <= 1'b0;
        if (dh1) ftb_val1[ftb_tr_fidx_q] <= 1'b0;
      end else if (ftb_we0) begin
        ftb_val0[ftb_tr_fidx_q] <= 1'b1;
        ftb_lru[ftb_tr_fidx_q]  <= 1'b1;
      end else if (ftb_we1) begin
        ftb_val1[ftb_tr_fidx_q] <= 1'b1;
        ftb_lru[ftb_tr_fidx_q]  <= 1'b0;
      end

      // use_alt_ctr & SC near-threshold dynamic auto-tuning
      if (ex_train_cond && ex_snap_q.weak_na && (ex_snap_q.tage_pred != ex_snap_q.alt_pred)) begin
        if (ex_snap_q.alt_pred == ex_br_q.taken) begin
          if (use_alt_ctr != 4'hF) use_alt_ctr <= use_alt_ctr + 4'd1;
        end else begin
          if (use_alt_ctr != 4'h0) use_alt_ctr <= use_alt_ctr - 4'd1;
        end
      end
      if (ex_train_cond && (ex_snap_q.sc_pred != ex_snap_q.tage_final) &&
          (ex_snap_q.sc_abs < ({1'b0, sc_thresh} + 7'd8))) begin
        if (ex_snap_q.sc_pred == ex_br_q.taken) begin
          if (sc_th_ctr == 5'd0) begin
            sc_th_ctr <= 5'd16;
            if (sc_thresh > 6'd10) begin
              sc_thresh <= sc_thresh - 6'd2;
              for (int k = 0; k < 8; k++) begin
                sc_hi_q[k] <= sc_hi_q[k] - 8'sd2;
                sc_lo_q[k] <= sc_lo_q[k] + 8'sd2;
              end
            end
          end else begin
            sc_th_ctr <= sc_th_ctr - 5'd1;
          end
        end else begin
          if (sc_th_ctr == 5'd31) begin
            sc_th_ctr <= 5'd16;
            if (sc_thresh < 6'd36) begin
              sc_thresh <= sc_thresh + 6'd2;
              for (int k = 0; k < 8; k++) begin
                sc_hi_q[k] <= sc_hi_q[k] + 8'sd2;
                sc_lo_q[k] <= sc_lo_q[k] - 8'sd2;
              end
            end
          end else begin
            sc_th_ctr <= sc_th_ctr + 5'd1;
          end
        end
      end

      // Architectural Committed BPU State Update (ret_q -> 100% immune to speculative drift!)
      if (ret_br_valid) begin
        arch_ghr          <= (ret_post.is_cond && !ret_post.is_internal) ? {ret_snap.ghr[GHR_BITS-2:0], ret_post.taken} : ret_snap.ghr;
        arch_phr          <= (ret_post.phr_en  && !ret_post.is_internal) ? {ret_snap.phr[PHR_BITS-2:0], ret_post.pbit}  : ret_snap.phr;
        arch_ras_q        <= ret_ras.s;
        arch_br_alloc_ptr <= ret_br_tag + 5'd1;
      end

      // Alignment of the return stack
      al_v_q    <= redirect_valid && (bpu_arch_restore ? sys_redir : (ex_misp_now && ex_br.is_ret && !ex_br.is_internal));
      al_sys_q  <= bpu_arch_restore;
      al_undo_q <= !bpu_arch_restore && (ex_snap.itb_prov == 2'd0);
      al_tgt_q  <= redirect_pc;
      al_prv_q  <= ex_ras.prv;
      if (ex_misp_now) al_tag_q <= ex_br.br_tag;
      al_more_q <= al_v_q && !al_m0 && al_m1 && !ex_misp_now && !bpu_arch_restore;
      al2_q     <= ((al_v_q && (al_m0 || !al_m1)) || al_more_q) && !ex_misp_now && !bpu_arch_restore;
      al2_sys_q <= al_v_q ? al_sys_q : al2_sys_q;
      // (that return may have been retired already, or is retired in this very clock)
      if (al2_q && (al2_sys_q || (arch_br_alloc_ptr == (al_tag_q + 5'd1)) || (ret_br_valid && (ret_br_tag == al_tag_q)))) arch_ras_q <= ras_q;

      // Invalidate loop_spec_valid on brand-new BRAM loop allocation
      if (lp_alloc_now) loop_spec_valid[pb_lidx] <= 1'b0;

      // Speculative GHR, PHR, Circular Stack RAS (Skadron TOS repair), Loop spec_valid & Snapshot Pointer
      if (bpu_arch_restore) begin
        ghr                               <= arch_ghr;
        phr                               <= arch_phr;
        ras_q                             <= arch_ras_q;
        ras_nos_adr_q                     <= ras_rd;
        br_alloc_ptr                      <= arch_br_alloc_ptr;
        loop_spec_valid                   <= '0; // instant exact resync to BRAM arch_iter!
      end else if (ex_misp_now) begin
        ghr                               <= ex_ghr_next;
        phr                               <= ex_phr_next;
        ras_q                             <= ex_ras.s;
        ras_nos_adr_q                     <= ras_rd;
        br_alloc_ptr                      <= ex_br.br_tag + 5'd1;
        if (!ex_br.is_internal && ex_br.is_cond && ex_snap.loop_hit) begin
          loop_spec_valid[ex_snap.loop_slot] <= !ex_snap.loop_used;
        end
      end else begin
        if (d_snap_req) br_alloc_ptr <= br_alloc_ptr + 5'd1;
        if (d_br_valid) begin
          if (d_phr_elig && d_pred_taken)
            phr <= {phr[PHR_BITS-2:0], d_pbit};
          if (d_is_cond) begin
            ghr <= {ghr[GHR_BITS-2:0], d_pred_taken};
            if (d_loop_hit) loop_spec_valid[d_lidx] <= 1'b1;
          end
        end
        if (d_br_valid && d_is_call) begin
          ras_q             <= d_ras_next;
          ras_nos_adr_q     <= ras_q.adr;
        end else if ((d_br_valid && d_is_ret) ? d_ret_pop : ((al_v_q && (al_m0 || al_m1)) || al_more_q)) begin
          ras_q             <= '{top: ras_q.nos, nos: ras_dn, nxt: ras_q.nxt, adr: ras_nos_adr_q};
          ras_nos_adr_q     <= ras_rd;
        end else if (al_v_q && al_undo_q) begin
          ras_q             <= '{top: al_prv_q, nos: ras_q.top, nxt: ras_q.nxt, adr: ras_rd};
          ras_nos_adr_q     <= ras_q.adr;
        end
      end

      // Flush the FTB on a CR0/CR4 write and after changes of code (the return stack stays)
      if (bpu_flush) begin
        ftb_val0     <= '0;
        ftb_val1     <= '0;
        ftb_tr_v_q   <= 1'b0;
      end else if (bpu_ftb_flush) begin
        ftb_val0     <= '0;
        ftb_val1     <= '0;
        ftb_tr_v_q   <= 1'b0;
      end
    end
  end

  // Return stack: read port (the entry below the new second entry; after a return that was a jump, its old top), one entry written per call
  logic [RAS_BITS-1:0] ras_ra;
  always_comb begin
    ras_ra = ras_dn;
    if      (bpu_arch_restore)                                 ras_ra = arch_ras_q.nos;
    else if (ex_misp_now)                                      ras_ra = ex_ras.s.nos;
    else if (al_v_q && al_undo_q && !al_m0 && !al_m1)          ras_ra = al_prv_q;
  end
  assign ras_rd = ras_mem[ras_ra];

  // Training queue
  tr_item_t            tr_new;
  always_comb begin
    tr_new = '{
      pc:           ex_br_pc_q,
      taken:        ex_br_q.taken,
      mispredict:   ex_br_q.mispredict,
      target_lt_pc: (ex_br_q.target < ex_br_pc_q),
      loop_used:    ex_snap_q.loop_used,
      ghr:          ex_snap_q.ghr,
      phr:          ex_snap_q.phr,
      lhist:        ex_snap_q.lhist,
      prov:         ex_snap_q.prov,
      tage_pred:    ex_snap_q.tage_pred,
      tage_final:   ex_snap_q.tage_final,
      alt_pred:     ex_snap_q.alt_pred,
      sc_pred:      ex_snap_q.sc_pred,
      sc_abs:       ex_snap_q.sc_abs
    };
  end
  always_ff @(posedge clk) begin
    if (d_br_valid && d_is_call) begin
      ras_mem[ras_q.nxt]   <= d_next_pc;
      ras_below[ras_q.nxt] <= ras_q.top;
    end
    // Snapshot of the return stack after a branch in the decode stage, or the aligned stack for the return that was wrong. (When a branch is there
    // already, the return keeps its old snapshot: the committed state comes from the younger branch soon.)
    if ((d_snap_req && !ex_misp_now && !bpu_arch_restore) || (al2_q && !d_uc_br))
      br_ras_mem[(al2_q && !d_uc_br) ? al_tag_q : br_alloc_ptr] <= {d_ras_next, ras_q.top};
    if (ex_train_cond && (tr_cnt < 3'd4)) tr_fifo[tr_tail] <= TR_W'(tr_new);
  end

`ifdef PERF_PROBE
  `include "perf_probe_bpu.svh"
`endif


`ifdef SIMULATION
  // The alignment changes the return stack in a clock in which no branch can be in the decode stage, and shares the write port of the snapshots
  always_ff @(posedge clk) if (!rst) begin
    if (al_v_q && d_br_valid) $fatal(1, "bpu: a branch in the decode stage one clock after a redirect");
    if (al2_q && d_snap_req && !d_uc_br) $fatal(1, "bpu: a branch of the decoder right after a redirect");
  end
`endif
endmodule
