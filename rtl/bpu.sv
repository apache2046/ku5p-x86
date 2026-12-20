// ============================================================================
// bpu.sv — Championship BRAM 7-Table 128-bit TAGE-SC-L + 3-Level ITTAGE + 32-LL-RAS
// Designed for 230+ MHz Pure-BRAM Execution on Xilinx Kintex UltraScale+ XCKU5P:
//   1. F1 Stage: 256-entry 2-way Fetch Target Buffer (128x2 LUTRAM) -> 0-bubble taken!
//   2. Pre-Fetch -> D2a/UC_F2 1-Cycle Synchronous BRAM Lookup (~8 RAMB36E2, 0 TAGE LUTRAMs!):
//      - T0: 4096 x 2b Bimodal + T1..T6: 6 x 2048 x 16b Tagged TAGE
//        (GHR=128b, geometric lengths [4, 8, 16, 32, 64, 128] + 24b PHR,
//         11b tag, 3b signed ctr, 2b usefulness u[1:0] -> 16,384 total entries!)
//      - 3-Table Statistical Corrector (SC): Local-3b + Folded-Local-8b + PC-Global2b
//        with dynamic auto-tuned threshold (targets data-dependent sort8111/huff5000!)
//      - 64-Entry Direct-Mapped Speculative Loop Predictor (0-CAM -> 1 single tag compare!)
//      - 3-Level Tagged ITTAGE (itb0/1/2 trained strictly on true UOP_JMP_IND!)
//      - 32-Entry Linked-List RAS (100% immune to wrong-path CALL corruption!)
//   3. 2-Cycle TDP Port-B RMW Training FSM w/ 4-entry FIFO (0 timing impact on predict!)
// ============================================================================
module tdp_bram_bpu #(
  parameter int DEPTH     = 2048,
  parameter int ADDR_BITS = 11,
  parameter int DATA_W    = 16,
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

module bpu (
  input  logic                               clk,
  input  logic                               rst,
  input  logic                               bpu_flush,
  input  logic                               bpu_ftb_flush,
  input  logic                               bpu_arch_restore,
  input  logic                               ret_br_valid,
  input  logic [x86_k62_pkg::BR_TAG_BITS-1:0] ret_br_tag,

  // F1 Fetch-Time Prediction (combinational, drives next-cycle F1 PC)
  input  logic [31:0]                        f1_pc,
  output logic                               f1_ftb_hit,
  output logic                               f1_pred_taken,
  output logic [31:0]                        f1_pred_target,
  output logic [3:0]                         f1_pred_end_off,

  // 1-Cycle-Ahead Pre-Fetch BRAM TAGE/SC Launch (from UC_F1 or D1)
  input  logic                               pre_en,
  input  logic [31:0]                        pre_pc,

  // D2a / UC_F2 Decode-Time Exact Prediction & FTB Training
  input  logic                               d_br_valid,
  input  logic                               d_snap_req,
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
  output logic                               d_override,
  output logic [x86_k62_pkg::BR_TAG_BITS-1:0] d_br_tag,

  // EX Branch Resolution & Training (from Port 0 ALU0 registered br_res_q)
  input  x86_k62_pkg::br_res_t               ex_br
);
  import x86_k62_pkg::*;

  localparam int PHR_BITS  = 24;
  localparam int TAGE_BITS = 11; // 2048 entries per tagged table (RAMB36E2 TDP)
  localparam int TAGE_SZ   = (1 << TAGE_BITS);
  localparam int SC_BITS   = 9;  // 512 x 6-bit signed weights (RAMB18E2 TDP)
  localparam int SC_SZ     = (1 << SC_BITS);
  localparam int LOOP_BITS = 6;  // 64-entry direct-mapped loop predictor (0-CAM!)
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
  wire [24:0]         f1_ftag = f1_pc[31:7];
  wire [61:0]         fe0 = ftb_mem0[f1_fidx];
  wire [61:0]         fe1 = ftb_mem1[f1_fidx];
  wire                fh0 = ftb_val0[f1_fidx] && (fe0[61:37] == f1_ftag);
  wire                fh1 = ftb_val1[f1_fidx] && (fe1[61:37] == f1_ftag);

  assign f1_ftb_hit      = fh0 || fh1;
  assign f1_pred_taken   = f1_ftb_hit && (fh0 ? fe0[0]     : fe1[0]);
  assign f1_pred_target  = fh0 ? fe0[36:5] : fe1[36:5];
  assign f1_pred_end_off = fh0 ? fe0[4:1]  : fe1[4:1];

  // 1-cycle pipelined FTB training (C7: cuts +3.0 ns off d2_br -> ftb_mem/val/lru!)
  logic                ftb_tr_v_q, ftb_tr_clr_q, ftb_tr_tkn_q;
  logic [FTB_BITS-1:0] ftb_tr_fidx_q;
  logic [24:0]         ftb_tr_ftag_q;
  logic [31:0]         ftb_tr_tgt_q;
  logic [3:0]          ftb_tr_end_q;

  wire [FTB_BITS-1:0] dw_fidx_c = d_fetch_pc[FTB_BITS-1:0] ^ d_fetch_pc[FTB_BITS+6:7];
  wire [24:0]         dw_ftag_c = d_fetch_pc[31:7];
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
  logic [7:0]          lht_mem [0:15]; // 16 x 8-bit per-PC local history (1-LUT6, ZERO MUXF7/F8!)
  logic [3:0]          use_alt_ctr;
  logic [2:0]          alloc_lfsr;
  logic [5:0]          sc_thresh;      // dynamic SC override threshold [10..36], init 18
  logic [4:0]          sc_th_ctr;      // saturating hysteresis counter for sc_thresh

  // Folded index & 11-bit non-zero tag hashes for T0..T6 (geometric: 4, 8, 16, 32, 64, 128)
  function automatic logic [PHT_BITS-1:0] bim_hash(input logic [31:0] pc);
    return pc[PHT_BITS-1:0] ^ {4'd0, pc[19:12]};
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx1(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[10:0] ^ pc[21:11] ^ {7'd0, h[3:0]} ^ {3'd0, p[7:0]};
  endfunction
  function automatic logic [10:0] fold_tag1(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[11:1] ^ {h[3:0], h[3:0], h[2:0]} ^ {3'd0, p[7:0]} ^ 11'h555;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx2(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[10:0] ^ pc[21:11] ^ {3'd0, h[7:0]} ^ p[10:0] ^ {10'd0, p[11]};
  endfunction
  function automatic logic [10:0] fold_tag2(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[12:2] ^ {h[7:0], h[2:0]} ^ p[11:1] ^ 11'h6A3;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx3(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[10:0] ^ pc[21:11] ^ h[10:0] ^ {6'd0, h[15:11]} ^ p[10:0] ^ {6'd0, p[15:11]};
  endfunction
  function automatic logic [10:0] fold_tag3(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[13:3] ^ {1'b0, h[9:0]} ^ {5'd0, h[15:10]} ^ p[15:5] ^ 11'h3E7;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx4(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[10:0] ^ pc[21:11] ^ h[10:0] ^ h[21:11] ^ {1'b0, h[31:22]} ^ p[10:0] ^ {2'd0, p[19:11]};
  endfunction
  function automatic logic [10:0] fold_tag4(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[14:4] ^ {1'b0, h[9:0]} ^ {1'b0, h[19:10]} ^ {1'b0, h[29:20]} ^ {9'd0, h[31:30]} ^ p[19:9] ^ 11'h53B;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx5(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[10:0] ^ pc[21:11] ^ h[10:0] ^ h[21:11] ^ h[32:22] ^ h[43:33] ^ h[54:44] ^
           {2'd0, h[63:55]} ^ p[10:0] ^ p[21:11] ^ {9'd0, p[23:22]};
  endfunction
  function automatic logic [10:0] fold_tag5(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[15:5] ^ {1'b0, h[9:0]} ^ {1'b0, h[19:10]} ^ {1'b0, h[29:20]} ^ {1'b0, h[39:30]} ^
           {1'b0, h[49:40]} ^ {1'b0, h[59:50]} ^ {7'd0, h[63:60]} ^ p[23:13] ^ 11'h2D9;
  endfunction

  function automatic logic [TAGE_BITS-1:0] fold_idx6(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[10:0] ^ pc[21:11] ^ h[10:0] ^ h[21:11] ^ h[32:22] ^ h[43:33] ^ h[54:44] ^ h[65:55] ^
           h[76:66] ^ h[87:77] ^ h[98:88] ^ h[109:99] ^ h[120:110] ^ {4'd0, h[127:121]} ^
           p[10:0] ^ p[21:11] ^ {9'd0, p[23:22]};
  endfunction
  function automatic logic [10:0] fold_tag6(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[16:6] ^ {1'b0, h[9:0]} ^ {1'b0, h[19:10]} ^ {1'b0, h[29:20]} ^ {1'b0, h[39:30]} ^
           {1'b0, h[49:40]} ^ {1'b0, h[59:50]} ^ {1'b0, h[69:60]} ^ {1'b0, h[79:70]} ^
           {1'b0, h[89:80]} ^ {1'b0, h[99:90]} ^ {1'b0, h[109:100]} ^ {1'b0, h[119:110]} ^
           {3'd0, h[127:120]} ^ p[12:2] ^ 11'h745;
  endfunction

  function automatic logic [SC_BITS-1:0] sc_loc1_idx(input logic [31:0] pc, input logic [7:0] lh);
    return {pc[5:0], lh[2:0]};
  endfunction
  function automatic logic [SC_BITS-1:0] sc_loc2_idx(input logic [31:0] pc, input logic [7:0] lh);
    return {pc[4:0], lh[7:4] ^ lh[3:0]};
  endfunction
  function automatic logic [SC_BITS-1:0] sc_bias_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h);
    return {pc[6:0], h[1:0]};
  endfunction

  // --------------------------------------------------------------------------
  // 3. 3-Level Tagged BRAM ITTAGE Indirect Branch Predictor (3x RAMB36E2 SDP!)
  //    - itb0: 1024 x 32b base target table (monomorphic Win32 IAT calls)
  //    - itb1:  512 x 42b {1'b1, tag9, tgt32} (short-history polymorphic vtables)
  //    - itb2:  512 x 42b {1'b1, tag9, tgt32} (deep-history switch/unit tables)
  //    - Strictly trained on true indirect branches (!is_ret!) w/ hierarchical alloc!
  // --------------------------------------------------------------------------
  function automatic logic [9:0] itb0_idx(input logic [31:0] pc);
    return pc[9:0] ^ {2'd0, pc[17:10]};
  endfunction
  function automatic logic [8:0] itb1_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[8:0] ^ pc[17:9] ^ h[8:0] ^ p[8:0];
  endfunction
  function automatic logic [9:0] itb1_tag(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return {1'b1, (pc[16:8] ^ h[14:6] ^ p[14:6] ^ 9'h1A5)};
  endfunction
  function automatic logic [8:0] itb2_idx(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return pc[8:0] ^ pc[17:9] ^ h[8:0] ^ h[17:9] ^ h[26:18] ^ p[8:0] ^ p[17:9];
  endfunction
  function automatic logic [9:0] itb2_tag(input logic [31:0] pc, input logic [GHR_BITS-1:0] h, input logic [PHR_BITS-1:0] p);
    return {1'b1, (pc[17:9] ^ h[19:11] ^ h[28:20] ^ p[23:15] ^ 9'h0D3)};
  endfunction

  // --------------------------------------------------------------------------
  // 4. 64-Entry Direct-Mapped Speculative Loop Predictor (0-CAM!)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic        valid;
    logic [11:0] tag;
    logic [9:0]  past_iter;
    logic [9:0]  spec_iter;
    logic [9:0]  arch_iter;
    logic [2:0]  conf;
    logic        loop_dir;
  } loop_ent_t;

  loop_ent_t loop_tbl [0:LOOP_SZ-1];

  // --------------------------------------------------------------------------
  // 5. 32-Entry Linked-List RAS + 32-Entry Snapshot Buffer (`br_snap_mem`)
  // --------------------------------------------------------------------------
  logic [31:0]         ras_data [0:RAS_SIZE-1];
  logic [RAS_BITS-1:0] ras_prev [0:RAS_SIZE-1];
  logic [RAS_BITS-1:0] ras_tos;
  logic [RAS_BITS-1:0] ras_alloc;

  // Architectural Committed BPU State (restored on ALL non-branch flushes -> zero RAS/GHR drift!)
  logic [GHR_BITS-1:0]    arch_ghr;
  logic [PHR_BITS-1:0]    arch_phr;
  logic [RAS_BITS-1:0]    arch_ras_tos;
  logic [BR_TAG_BITS-1:0] arch_br_alloc_ptr;

  typedef struct packed {
    logic is_internal;
    logic is_cond;
    logic taken;
    logic pbit;
  } br_post_t;
  (* ram_style = "distributed" *) logic [3:0] br_post_mem [0:(1<<BR_TAG_BITS)-1];

  typedef struct packed {
    logic [GHR_BITS-1:0]  ghr;
    logic [PHR_BITS-1:0]  phr;
    logic [7:0]           lhist;
    logic [RAS_BITS-1:0]  ras_tos;
    logic [2:0]           prov;
    logic                 tage_pred;
    logic                 alt_pred;
    logic                 weak_na;
    logic                 sc_pred;
    logic [6:0]           sc_abs;
    logic [1:0]           itb_prov;
    logic                 loop_hit;
    logic [LOOP_BITS-1:0] loop_slot;
    logic [9:0]           loop_iter;
  } br_snap_t;

  localparam int SNAP_W = $bits(br_snap_t);
  (* ram_style = "distributed" *) logic [SNAP_W-1:0] br_snap_mem [0:(1<<BR_TAG_BITS)-1];
  logic [BR_TAG_BITS-1:0] br_alloc_ptr;

  // 1-cycle registered EX stage for ITTAGE/Loop/use_alt + 4-entry FIFO for BRAM RMW training
  br_res_t  ex_br_q;
  br_snap_t ex_snap_q;

  wire br_snap_t       ex_snap      = br_snap_t'(br_snap_mem[ex_br.br_tag]);
  wire [GHR_BITS-1:0]  ex_ghr       = ex_snap.ghr;
  wire [PHR_BITS-1:0]  ex_phr       = ex_snap.phr;
  wire [GHR_BITS-1:0]  ex_ghr_next  = (ex_br.is_cond && !ex_br.is_internal)
                                      ? {ex_ghr[GHR_BITS-2:0], ex_br.taken} : ex_ghr;
  wire [PHR_BITS-1:0]  ex_phr_next  = (!ex_br.is_internal && ex_br.taken)
                                      ? {ex_phr[PHR_BITS-2:0], ex_br.pc[2] ^ ex_br.target[2]} : ex_phr;

  // --------------------------------------------------------------------------
  // 6. 1-Cycle-Ahead Pre-Fetch BRAM TAGE + SC Launch (Port A)
  //    Uses pure-FF F1 prediction to mirror exact next-cycle ghr/phr/lhist!
  //    (If D2a/UC_F2 overrides, the pre-fetched branch is squashed anyway!)
  // --------------------------------------------------------------------------
  wire ex_misp_now = ex_br.valid && ex_br.mispredict;

  wire [GHR_BITS-1:0] pre_ghr = bpu_arch_restore ? arch_ghr :
                                ex_misp_now      ? ex_ghr_next :
                                (d_br_valid && d_is_cond) ? {ghr[GHR_BITS-2:0], d_f1_pred_taken} : ghr;
  wire [PHR_BITS-1:0] pre_phr = bpu_arch_restore ? arch_phr :
                                ex_misp_now      ? ex_phr_next :
                                (d_br_valid && d_f1_pred_taken)
                                  ? {phr[PHR_BITS-2:0], d_br_pc[2] ^ d_f1_pred_target[2]} : phr;

  // 16-entry direct lht_mem read (1 single LUT6, ZERO MUXF7/F8 -> cuts -0.45 ns off u_scl1/u_scl2!)
  wire [3:0] pre_lh_idx = pre_pc[3:0];
  wire [7:0] pre_lhist  = lht_mem[pre_lh_idx];

  wire [PHT_BITS-1:0]  pa_idx0 = bim_hash(pre_pc);
  wire [TAGE_BITS-1:0] pa_idx1 = fold_idx1(pre_pc, pre_ghr, pre_phr);
  wire [10:0]          pa_tag1 = fold_tag1(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx2 = fold_idx2(pre_pc, pre_ghr, pre_phr);
  wire [10:0]          pa_tag2 = fold_tag2(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx3 = fold_idx3(pre_pc, pre_ghr, pre_phr);
  wire [10:0]          pa_tag3 = fold_tag3(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx4 = fold_idx4(pre_pc, pre_ghr, pre_phr);
  wire [10:0]          pa_tag4 = fold_tag4(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx5 = fold_idx5(pre_pc, pre_ghr, pre_phr);
  wire [10:0]          pa_tag5 = fold_tag5(pre_pc, pre_ghr, pre_phr);
  wire [TAGE_BITS-1:0] pa_idx6 = fold_idx6(pre_pc, pre_ghr, pre_phr);
  wire [10:0]          pa_tag6 = fold_tag6(pre_pc, pre_ghr, pre_phr);
  wire [SC_BITS-1:0]   pa_scl1 = sc_loc1_idx(pre_pc, pre_lhist);
  wire [SC_BITS-1:0]   pa_scl2 = sc_loc2_idx(pre_pc, pre_lhist);
  wire [SC_BITS-1:0]   pa_scb  = sc_bias_idx(pre_pc, pre_ghr);
  wire [9:0]           pa_i0_idx = itb0_idx(pre_pc);
  wire [8:0]           pa_i1_idx = itb1_idx(pre_pc, pre_ghr, pre_phr);
  wire [9:0]           pa_i1_tag = itb1_tag(pre_pc, pre_ghr, pre_phr);
  wire [8:0]           pa_i2_idx = itb2_idx(pre_pc, pre_ghr, pre_phr);
  wire [9:0]           pa_i2_tag = itb2_tag(pre_pc, pre_ghr, pre_phr);

  // Registered tags aligned with 1-cycle BRAM Port-A read outputs!
  logic [10:0] d_tag1_q, d_tag2_q, d_tag3_q, d_tag4_q, d_tag5_q, d_tag6_q;
  logic [9:0]  d_i1_tag_q, d_i2_tag_q;
`ifdef SIMULATION
  logic [31:0]         dbg_pre_pc_q;
  logic [GHR_BITS-1:0] dbg_pre_ghr_q;
`endif

  // Port-A BRAM outputs (pure BRAM OREGs!)
  logic [1:0]  d_e0_q;
  logic [15:0] d_e1_q, d_e2_q, d_e3_q, d_e4_q, d_e5_q, d_e6_q;
  logic [5:0]  d_scl1_q, d_scl2_q, d_scb_q;
  logic [31:0] d_i0_tgt_q;
  logic [41:0] d_i1_e_q, d_i2_e_q;

  // --------------------------------------------------------------------------
  // 7. 2-Cycle TDP Port-B Training FSM + 4-Entry Training FIFO
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [31:0]         pc;
    logic                taken;
    logic                mispredict;
    logic [GHR_BITS-1:0] ghr;
    logic [PHR_BITS-1:0] phr;
    logic [7:0]          lhist;
    logic [2:0]          prov;
    logic                tage_pred;
    logic                alt_pred;
    logic                sc_pred;
    logic [6:0]          sc_abs;
  } tr_item_t;

  tr_item_t   tr_fifo [0:3];
  logic [1:0] tr_head, tr_tail;
  logic [2:0] tr_cnt;
  logic       tr_wr_phase; // 0=TR_RD (read Port B), 1=TR_WR (modify & write Port B)
  tr_item_t   tr_cur;

  // Port-B addresses (from tr_fifo[tr_head] in RD phase, held in tr_cur for WR phase!)
  tr_item_t   tr_addr_src;
  assign tr_addr_src = tr_wr_phase ? tr_cur : tr_fifo[tr_head];

  wire [PHT_BITS-1:0]  pb_idx0 = bim_hash(tr_addr_src.pc);
  wire [TAGE_BITS-1:0] pb_idx1 = fold_idx1(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [10:0]          pb_tag1 = fold_tag1(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx2 = fold_idx2(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [10:0]          pb_tag2 = fold_tag2(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx3 = fold_idx3(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [10:0]          pb_tag3 = fold_tag3(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx4 = fold_idx4(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [10:0]          pb_tag4 = fold_tag4(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx5 = fold_idx5(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [10:0]          pb_tag5 = fold_tag5(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [TAGE_BITS-1:0] pb_idx6 = fold_idx6(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [10:0]          pb_tag6 = fold_tag6(tr_addr_src.pc, tr_addr_src.ghr, tr_addr_src.phr);
  wire [SC_BITS-1:0]   pb_scl1 = sc_loc1_idx(tr_addr_src.pc, tr_addr_src.lhist);
  wire [SC_BITS-1:0]   pb_scl2 = sc_loc2_idx(tr_addr_src.pc, tr_addr_src.lhist);
  wire [SC_BITS-1:0]   pb_scb  = sc_bias_idx(tr_addr_src.pc, tr_addr_src.ghr);

  logic [1:0]  pb_e0_q;
  logic [15:0] pb_e1_q, pb_e2_q, pb_e3_q, pb_e4_q, pb_e5_q, pb_e6_q;
  logic [5:0]  pb_scl1_q, pb_scl2_q, pb_scb_q;

  logic        we_t0, we_t1, we_t2, we_t3, we_t4, we_t5, we_t6, we_sc;
  logic [1:0]  wd_t0;
  logic [15:0] wd_t1, wd_t2, wd_t3, wd_t4, wd_t5, wd_t6;
  logic [5:0]  wd_scl1, wd_scl2, wd_scb;

  // Canonical TDP BRAM Instances (Total: 6 RAMB36E2 + 4 RAMB18E2 = 8 RAMB36E2!)
  tdp_bram_bpu #(.DEPTH(1<<PHT_BITS), .ADDR_BITS(PHT_BITS),  .DATA_W(2),  .INIT_VAL(2'b10)) u_t0 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx0), .dout_a(d_e0_q),
    .we_b(we_t0), .addr_b(pb_idx0), .din_b(wd_t0), .dout_b(pb_e0_q)
  );
  tdp_bram_bpu #(.DEPTH(TAGE_SZ),     .ADDR_BITS(TAGE_BITS), .DATA_W(16), .INIT_VAL(16'd0)) u_t1 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx1), .dout_a(d_e1_q),
    .we_b(we_t1), .addr_b(pb_idx1), .din_b(wd_t1), .dout_b(pb_e1_q)
  );
  tdp_bram_bpu #(.DEPTH(TAGE_SZ),     .ADDR_BITS(TAGE_BITS), .DATA_W(16), .INIT_VAL(16'd0)) u_t2 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx2), .dout_a(d_e2_q),
    .we_b(we_t2), .addr_b(pb_idx2), .din_b(wd_t2), .dout_b(pb_e2_q)
  );
  tdp_bram_bpu #(.DEPTH(TAGE_SZ),     .ADDR_BITS(TAGE_BITS), .DATA_W(16), .INIT_VAL(16'd0)) u_t3 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx3), .dout_a(d_e3_q),
    .we_b(we_t3), .addr_b(pb_idx3), .din_b(wd_t3), .dout_b(pb_e3_q)
  );
  tdp_bram_bpu #(.DEPTH(TAGE_SZ),     .ADDR_BITS(TAGE_BITS), .DATA_W(16), .INIT_VAL(16'd0)) u_t4 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx4), .dout_a(d_e4_q),
    .we_b(we_t4), .addr_b(pb_idx4), .din_b(wd_t4), .dout_b(pb_e4_q)
  );
  tdp_bram_bpu #(.DEPTH(TAGE_SZ),     .ADDR_BITS(TAGE_BITS), .DATA_W(16), .INIT_VAL(16'd0)) u_t5 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx5), .dout_a(d_e5_q),
    .we_b(we_t5), .addr_b(pb_idx5), .din_b(wd_t5), .dout_b(pb_e5_q)
  );
  tdp_bram_bpu #(.DEPTH(TAGE_SZ),     .ADDR_BITS(TAGE_BITS), .DATA_W(16), .INIT_VAL(16'd0)) u_t6 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_idx6), .dout_a(d_e6_q),
    .we_b(we_t6), .addr_b(pb_idx6), .din_b(wd_t6), .dout_b(pb_e6_q)
  );
  tdp_bram_bpu #(.DEPTH(SC_SZ),       .ADDR_BITS(SC_BITS),   .DATA_W(6),  .INIT_VAL(6'd0)) u_scl1 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_scl1), .dout_a(d_scl1_q),
    .we_b(we_sc), .addr_b(pb_scl1), .din_b(wd_scl1), .dout_b(pb_scl1_q)
  );
  tdp_bram_bpu #(.DEPTH(SC_SZ),       .ADDR_BITS(SC_BITS),   .DATA_W(6),  .INIT_VAL(6'd0)) u_scl2 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_scl2), .dout_a(d_scl2_q),
    .we_b(we_sc), .addr_b(pb_scl2), .din_b(wd_scl2), .dout_b(pb_scl2_q)
  );
  tdp_bram_bpu #(.DEPTH(SC_SZ),       .ADDR_BITS(SC_BITS),   .DATA_W(6),  .INIT_VAL(6'd0)) u_scb (
    .clk(clk), .en_a(pre_en), .addr_a(pa_scb),  .dout_a(d_scb_q),
    .we_b(we_sc), .addr_b(pb_scb),  .din_b(wd_scb),  .dout_b(pb_scb_q)
  );

  // 3-Level SDP BRAM ITTAGE (3 RAMB36E2, 0 LUTRAMs, 1024+512+512 entries!)
  logic       we_itb0, we_itb1, we_itb2;
  logic [9:0] ex_i0_idx;
  logic [8:0] ex_i1_idx, ex_i2_idx;
  logic [9:0] ex_i1_tag, ex_i2_tag;
  sdp_bram_bpu #(.DEPTH(1024), .ADDR_BITS(10), .DATA_W(32), .INIT_VAL(32'h0001_0000)) u_itb0 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i0_idx), .dout_a(d_i0_tgt_q),
    .we_b(we_itb0), .addr_b(ex_i0_idx), .din_b(ex_br_q.target)
  );
  sdp_bram_bpu #(.DEPTH(512),  .ADDR_BITS(9),  .DATA_W(42), .INIT_VAL(42'd0)) u_itb1 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i1_idx), .dout_a(d_i1_e_q),
    .we_b(we_itb1), .addr_b(ex_i1_idx), .din_b({ex_i1_tag, ex_br_q.target})
  );
  sdp_bram_bpu #(.DEPTH(512),  .ADDR_BITS(9),  .DATA_W(42), .INIT_VAL(42'd0)) u_itb2 (
    .clk(clk), .en_a(pre_en), .addr_a(pa_i2_idx), .dout_a(d_i2_e_q),
    .we_b(we_itb2), .addr_b(ex_i2_idx), .din_b({ex_i2_tag, ex_br_q.target})
  );

  // --------------------------------------------------------------------------
  // 8. D2a / UC_F2 Fast Prediction Evaluation (from PURE BRAM OREGs!)
  // --------------------------------------------------------------------------
  wire d_h1 = (d_e1_q[15:5] == d_tag1_q);
  wire d_h2 = (d_e2_q[15:5] == d_tag2_q);
  wire d_h3 = (d_e3_q[15:5] == d_tag3_q);
  wire d_h4 = (d_e4_q[15:5] == d_tag4_q);
  wire d_h5 = (d_e5_q[15:5] == d_tag5_q);
  wire d_h6 = (d_e6_q[15:5] == d_tag6_q);

  logic [2:0] d_prov;
  logic       d_prov_pred, d_alt_pred, d_weak_na, d_tage_final;
  logic       d_sc_pred, d_tage_sc_final;
  logic [6:0] d_sc_abs;

  // Pre-registered SC threshold offsets for all 8 discrete TAGE weights {-21,-15,-9,-3,+3,+9,+15,+21}:
  //   sc_hi_q[k] = +sc_thresh - W[k],  sc_lo_q[k] = -sc_thresh - W[k]
  // Uses 1-LUT 3:2 CSA -> single 8-bit CARRY8 adder IN PARALLEL with d_h1..d_h6!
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

    eff_ctr      = p_ctr; // d_prov==0 maps d_e0_q 0..3 -> 2..5 (W = -9,-3,+3,+9)!
    d_prov_pred  = (d_prov == 3'd0) ? d_e0_q[1] : p_ctr[2];
    d_weak_na    = (d_prov != 3'd0) && (p_u == 2'd0) && (p_ctr == 3'b100 || p_ctr == 3'b011);
    d_tage_final = (d_weak_na && use_alt_ctr[3]) ? d_alt_pred : d_prov_pred;

    // 1-LUT8 mux for SC inversion decision (ZERO adder/negator/compare after d_h1..d_h6!)
    d_tage_sc_final = d_tage_final ? !sc_lt_k[eff_ctr] : sc_gt_k[eff_ctr];

    // Snapshot-only exact SC score (feeds br_snap_mem LUTRAM write, NOT d_override/ibuf_pc!)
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

  // 64-Entry Direct-Mapped Loop Predictor lookup (0-CAM: 1 single index & tag compare!)
  wire [LOOP_BITS-1:0] d_lidx = d_br_pc[LOOP_BITS-1:0];
  wire [11:0]          d_ltag = d_br_pc[17:6];
  wire loop_ent_t      d_le   = loop_tbl[d_lidx];
  wire                 d_loop_hit  = d_le.valid && (d_le.tag == d_ltag);
  wire                 d_loop_use  = d_loop_hit && (d_le.conf >= 3'd3) && (d_le.past_iter >= 10'd2);
  wire                 d_loop_pred = (d_le.spec_iter == d_le.past_iter) ? !d_le.loop_dir : d_le.loop_dir;

  wire d_cond_taken = d_loop_use ? d_loop_pred : d_tage_sc_final;

  // 3-Level Tagged BRAM ITTAGE lookup (pure BRAM OREGs -> 10-bit tag compare, ZERO ghr->LUTRAM path!)
  wire        d_i2_hit  = (d_i2_e_q[41:32] == d_i2_tag_q);
  wire        d_i1_hit  = (d_i1_e_q[41:32] == d_i1_tag_q);
  wire [1:0]  d_itb_prov = d_i2_hit ? 2'd2 : d_i1_hit ? 2'd1 : 2'd0;
  wire [31:0] d_ind_tgt = d_i2_hit ? d_i2_e_q[31:0] :
                          d_i1_hit ? d_i1_e_q[31:0] : d_i0_tgt_q;

  // 32-Entry Linked-List RAS prediction & next-TOS
  wire [RAS_BITS-1:0] d_ras_next = d_is_call ? ras_alloc :
                                   d_is_ret  ? ras_prev[ras_tos] : ras_tos;

  assign d_br_tag = br_alloc_ptr;

  wire [31:0] d_tgt_if_taken = d_is_ret ? ras_data[ras_tos] :
                               d_is_ind ? d_ind_tgt         : d_direct_target;
  // Parallel target comparisons IN PARALLEL with ITTAGE tag compare & 32b mux (saves 2+ LUTs!)
  wire        d_dir_match    = (d_f1_pred_target == d_direct_target);
  wire        d_ras_match    = (d_f1_pred_target == ras_data[ras_tos]);
  wire        d_i0_match     = (d_f1_pred_target == d_i0_tgt_q);
  wire        d_i1_match     = (d_f1_pred_target == d_i1_e_q[31:0]);
  wire        d_i2_match     = (d_f1_pred_target == d_i2_e_q[31:0]);
  wire        d_ind_match    = d_i2_hit ? d_i2_match : d_i1_hit ? d_i1_match : d_i0_match;
  wire        d_tgt_match    = d_is_ret ? d_ras_match :
                               d_is_ind ? d_ind_match : d_dir_match;

  always_comb begin
    d_pred_taken  = (d_is_ret || d_is_ind || !d_is_cond) ? 1'b1 : d_cond_taken;
    d_pred_target = d_pred_taken ? d_tgt_if_taken : d_next_pc;

    if (!d_br_valid) begin
      d_override = 1'b0;
    end else if (d_pred_taken) begin
      d_override = !(d_f1_pred_taken && d_tgt_match);
    end else begin
      d_override = d_f1_pred_taken;
    end
  end

  // --------------------------------------------------------------------------
  // 9. Port-B TAGE + SC Combinational Update Logic (runs strictly in tr_wr_phase!)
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
    logic [2:0]  pv;
    logic [5:0]  cand_u0;
    logic [2:0]  alloc_t;
    logic [2:0]  new_ctr;
    logic [6:0]  sc_train_lim;

    we_t0 = 1'b0; we_t1 = 1'b0; we_t2 = 1'b0; we_t3 = 1'b0;
    we_t4 = 1'b0; we_t5 = 1'b0; we_t6 = 1'b0; we_sc = 1'b0;
    wd_t0 = pb_e0_q; wd_t1 = pb_e1_q; wd_t2 = pb_e2_q; wd_t3 = pb_e3_q;
    wd_t4 = pb_e4_q; wd_t5 = pb_e5_q; wd_t6 = pb_e6_q;
    wd_scl1 = pb_scl1_q; wd_scl2 = pb_scl2_q; wd_scb = pb_scb_q;

    pv           = tr_cur.prov;
    prov_ok      = (tr_cur.tage_pred == tr_cur.taken);
    tage_wrong   = !prov_ok;
    diff_alt     = (tr_cur.tage_pred != tr_cur.alt_pred);
    new_ctr      = tr_cur.taken ? 3'b100 : 3'b011;
    sc_train_lim = {1'b0, sc_thresh} + 7'd8;

    cand_u0[0] = (pv < 3'd1) && (pb_e1_q[1:0] == 2'd0);
    cand_u0[1] = (pv < 3'd2) && (pb_e2_q[1:0] == 2'd0);
    cand_u0[2] = (pv < 3'd3) && (pb_e3_q[1:0] == 2'd0);
    cand_u0[3] = (pv < 3'd4) && (pb_e4_q[1:0] == 2'd0);
    cand_u0[4] = (pv < 3'd5) && (pb_e5_q[1:0] == 2'd0);
    cand_u0[5] = (pv < 3'd6) && (pb_e6_q[1:0] == 2'd0);

    // Classic Seznec TAGE: probabilistic skip of shortest candidate spreads allocations across T1..T6!
    alloc_t = 3'd0;
    if (alloc_lfsr[1:0] == 2'b00) begin
      if      (cand_u0[1]) alloc_t = 3'd2;
      else if (cand_u0[2]) alloc_t = 3'd3;
      else if (cand_u0[3]) alloc_t = 3'd4;
      else if (cand_u0[4]) alloc_t = 3'd5;
      else if (cand_u0[5]) alloc_t = 3'd6;
      else if (cand_u0[0]) alloc_t = 3'd1;
    end else if (alloc_lfsr[2:0] == 3'b101) begin
      if      (cand_u0[2]) alloc_t = 3'd3;
      else if (cand_u0[3]) alloc_t = 3'd4;
      else if (cand_u0[4]) alloc_t = 3'd5;
      else if (cand_u0[5]) alloc_t = 3'd6;
      else if (cand_u0[0]) alloc_t = 3'd1;
      else if (cand_u0[1]) alloc_t = 3'd2;
    end else begin
      if      (cand_u0[0]) alloc_t = 3'd1;
      else if (cand_u0[1]) alloc_t = 3'd2;
      else if (cand_u0[2]) alloc_t = 3'd3;
      else if (cand_u0[3]) alloc_t = 3'd4;
      else if (cand_u0[4]) alloc_t = 3'd5;
      else if (cand_u0[5]) alloc_t = 3'd6;
    end

    if (tr_wr_phase) begin
      // 1. Update TAGE provider counter & 2-bit usefulness
      case (pv)
        3'd0: begin we_t0 = 1'b1; wd_t0 = sat2(pb_e0_q, tr_cur.taken); end
        3'd1: begin we_t1 = 1'b1; wd_t1 = {pb_e1_q[15:5], sat3(pb_e1_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e1_q[1:0], prov_ok) : pb_e1_q[1:0]}; end
        3'd2: begin we_t2 = 1'b1; wd_t2 = {pb_e2_q[15:5], sat3(pb_e2_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e2_q[1:0], prov_ok) : pb_e2_q[1:0]}; end
        3'd3: begin we_t3 = 1'b1; wd_t3 = {pb_e3_q[15:5], sat3(pb_e3_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e3_q[1:0], prov_ok) : pb_e3_q[1:0]}; end
        3'd4: begin we_t4 = 1'b1; wd_t4 = {pb_e4_q[15:5], sat3(pb_e4_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e4_q[1:0], prov_ok) : pb_e4_q[1:0]}; end
        3'd5: begin we_t5 = 1'b1; wd_t5 = {pb_e5_q[15:5], sat3(pb_e5_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e5_q[1:0], prov_ok) : pb_e5_q[1:0]}; end
        default: begin we_t6 = 1'b1; wd_t6 = {pb_e6_q[15:5], sat3(pb_e6_q[4:2], tr_cur.taken), diff_alt ? sat2(pb_e6_q[1:0], prov_ok) : pb_e6_q[1:0]}; end
      endcase

      // 2. On TAGE mispredict with pv < 6: allocate in one longer u==0 table, else gently decrement u!
      if (tage_wrong && (pv < 3'd6)) begin
        case (alloc_t)
          3'd1: begin we_t1 = 1'b1; wd_t1 = {pb_tag1, new_ctr, 2'd0}; end
          3'd2: begin we_t2 = 1'b1; wd_t2 = {pb_tag2, new_ctr, 2'd0}; end
          3'd3: begin we_t3 = 1'b1; wd_t3 = {pb_tag3, new_ctr, 2'd0}; end
          3'd4: begin we_t4 = 1'b1; wd_t4 = {pb_tag4, new_ctr, 2'd0}; end
          3'd5: begin we_t5 = 1'b1; wd_t5 = {pb_tag5, new_ctr, 2'd0}; end
          3'd6: begin we_t6 = 1'b1; wd_t6 = {pb_tag6, new_ctr, 2'd0}; end
          default: begin
            if (pv < 3'd1) begin we_t1 = 1'b1; wd_t1 = {pb_e1_q[15:2], sat2(pb_e1_q[1:0], 1'b0)}; end
            if (pv < 3'd2) begin we_t2 = 1'b1; wd_t2 = {pb_e2_q[15:2], sat2(pb_e2_q[1:0], 1'b0)}; end
            if (pv < 3'd3) begin we_t3 = 1'b1; wd_t3 = {pb_e3_q[15:2], sat2(pb_e3_q[1:0], 1'b0)}; end
            if (pv < 3'd4) begin we_t4 = 1'b1; wd_t4 = {pb_e4_q[15:2], sat2(pb_e4_q[1:0], 1'b0)}; end
            if (pv < 3'd5) begin we_t5 = 1'b1; wd_t5 = {pb_e5_q[15:2], sat2(pb_e5_q[1:0], 1'b0)}; end
            if (pv < 3'd6) begin we_t6 = 1'b1; wd_t6 = {pb_e6_q[15:2], sat2(pb_e6_q[1:0], 1'b0)}; end
          end
        endcase
      end

      // 3. Statistical Corrector perceptron-style weight update
      if ((tr_cur.sc_pred != tr_cur.taken) || (tr_cur.sc_abs < sc_train_lim)) begin
        we_sc   = 1'b1;
        wd_scl1 = sat_s6(pb_scl1_q, tr_cur.taken);
        wd_scl2 = sat_s6(pb_scl2_q, tr_cur.taken);
        wd_scb  = sat_s6(pb_scb_q,  tr_cur.taken);
      end
    end
  end

  // ITTAGE & Direct-Mapped Loop training indices (from 1-cycle registered ex_br_q!)
  // CRITICAL FIX (v6.3): Exclude RET (!ex_br_q.is_ret) from ITTAGE training & use hierarchical allocation!
  wire [GHR_BITS-1:0]  tr_ghr        = ex_snap_q.ghr;
  wire [PHR_BITS-1:0]  tr_phr        = ex_snap_q.phr;
  wire                 ex_train_cond = ex_br_q.valid && !ex_br_q.is_internal && ex_br_q.is_cond;
  wire                 ex_train_itb  = ex_br_q.valid && !ex_br_q.is_internal && ex_br_q.is_ind && !ex_br_q.is_ret;

  assign ex_i0_idx = itb0_idx(ex_br_q.pc);
  assign ex_i1_idx = itb1_idx(ex_br_q.pc, tr_ghr, tr_phr);
  assign ex_i1_tag = itb1_tag(ex_br_q.pc, tr_ghr, tr_phr);
  assign ex_i2_idx = itb2_idx(ex_br_q.pc, tr_ghr, tr_phr);
  assign ex_i2_tag = itb2_tag(ex_br_q.pc, tr_ghr, tr_phr);

  assign we_itb0   = ex_train_itb && (ex_br_q.mispredict || (ex_snap_q.itb_prov == 2'd0));
  assign we_itb1   = ex_train_itb && ex_br_q.mispredict && (ex_snap_q.itb_prov <= 2'd1);
  assign we_itb2   = ex_train_itb && ex_br_q.mispredict && (ex_snap_q.itb_prov >= 2'd1);

  wire br_snap_t ret_snap = br_snap_t'(br_snap_mem[ret_br_tag]);
  wire br_post_t ret_post = br_post_t'(br_post_mem[ret_br_tag]);

`ifdef SIMULATION
  integer i_init;
  initial begin
    for (i_init = 0; i_init < (1<<BR_TAG_BITS); i_init++) begin
      br_snap_mem[i_init] = '0;
      br_post_mem[i_init] = 4'd0;
    end
  end
`endif

  // Pure LUTRAM write block (ZERO reset -> 100% distributed RAM inference!)
  always_ff @(posedge clk) begin
    if (ex_br.valid) begin
      br_post_mem[ex_br.br_tag] <= {ex_br.is_internal, ex_br.is_cond, ex_br.taken, ex_br.pc[2] ^ ex_br.target[2]};
    end

    if (d_snap_req && !ex_misp_now && !bpu_arch_restore) begin
      br_snap_t ns;
      ns = '{
        ghr:       ghr,
        phr:       phr,
        lhist:     lht_mem[d_br_pc[3:0]],
        ras_tos:   d_br_valid ? d_ras_next : ras_tos,
        prov:      d_prov,
        tage_pred: d_prov_pred,
        alt_pred:  d_alt_pred,
        weak_na:   d_weak_na,
        sc_pred:   d_sc_pred,
        sc_abs:    d_sc_abs,
        itb_prov:  d_itb_prov,
        loop_hit:  d_br_valid && d_is_cond && d_loop_hit,
        loop_slot: d_lidx,
        loop_iter: d_le.spec_iter
      };
      br_snap_mem[br_alloc_ptr] <= ns;
    end
  end

  // Control FFs, BRAM-Tag Alignment, Training FIFO, Loop Predictor & Linked-List RAS
  wire [LOOP_BITS-1:0] ex_lidx = ex_br_q.pc[LOOP_BITS-1:0];
  wire [11:0]          ex_ltag = ex_br_q.pc[17:6];

  always_ff @(posedge clk) begin
    if (rst) begin
      ex_br_q      <= '0;
      ex_snap_q    <= '0;
      ghr          <= '0;
      phr          <= '0;
      ras_tos      <= '0;
      ras_alloc    <= RAS_BITS'(1);
      arch_ghr          <= '0;
      arch_phr          <= '0;
      arch_ras_tos      <= '0;
      arch_br_alloc_ptr <= '0;
      ftb_val0     <= '0;
      ftb_val1     <= '0;
      ftb_lru      <= '0;
      ftb_tr_v_q   <= 1'b0;
      ftb_tr_clr_q <= 1'b0;
      ftb_tr_tkn_q <= 1'b0;
      ftb_tr_fidx_q<= '0;
      ftb_tr_ftag_q<= '0;
      ftb_tr_tgt_q <= 32'd0;
      ftb_tr_end_q <= 4'd0;
      use_alt_ctr  <= 4'd8;
      alloc_lfsr   <= 3'd1;
      sc_thresh    <= 6'd18;
      sc_th_ctr    <= 5'd16;
      sc_hi_q[0]   <=  8'sd39; sc_lo_q[0] <=  8'sd3;
      sc_hi_q[1]   <=  8'sd33; sc_lo_q[1] <= -8'sd3;
      sc_hi_q[2]   <=  8'sd27; sc_lo_q[2] <= -8'sd9;
      sc_hi_q[3]   <=  8'sd21; sc_lo_q[3] <= -8'sd15;
      sc_hi_q[4]   <=  8'sd15; sc_lo_q[4] <= -8'sd21;
      sc_hi_q[5]   <=  8'sd9;  sc_lo_q[5] <= -8'sd27;
      sc_hi_q[6]   <=  8'sd3;  sc_lo_q[6] <= -8'sd33;
      sc_hi_q[7]   <= -8'sd3;  sc_lo_q[7] <= -8'sd39;
      br_alloc_ptr <= '0;
      tr_head      <= 2'd0;
      tr_tail      <= 2'd0;
      tr_cnt       <= 3'd0;
      tr_wr_phase  <= 1'b0;
      tr_cur       <= '0;
      d_tag1_q     <= 11'd0; d_tag2_q <= 11'd0; d_tag3_q <= 11'd0;
      d_tag4_q     <= 11'd0; d_tag5_q <= 11'd0; d_tag6_q <= 11'd0;
      d_i1_tag_q   <= 10'd0; d_i2_tag_q <= 10'd0;
`ifdef SIMULATION
      dbg_pre_pc_q  <= 32'd0;
      dbg_pre_ghr_q <= '0;
`endif
      for (int i = 0; i < 16; i++) lht_mem[i] <= 8'd0;
      for (int i = 0; i < RAS_SIZE; i++) begin
        ras_data[i] <= 32'h0001_0000;
        ras_prev[i] <= '0;
      end
      for (int i = 0; i < LOOP_SZ; i++) loop_tbl[i] <= '0;
    end else begin
      ex_br_q    <= ex_br;
      ex_snap_q  <= ex_snap;
      alloc_lfsr <= alloc_lfsr + 3'd1;

      // Capture 1-cycle-aligned TAGE & ITTAGE tags alongside BRAM Port-A read!
      if (pre_en) begin
        d_tag1_q   <= pa_tag1;   d_tag2_q <= pa_tag2; d_tag3_q <= pa_tag3;
        d_tag4_q   <= pa_tag4;   d_tag5_q <= pa_tag5; d_tag6_q <= pa_tag6;
        d_i1_tag_q <= pa_i1_tag; d_i2_tag_q <= pa_i2_tag;
`ifdef SIMULATION
        dbg_pre_pc_q  <= pre_pc;
        dbg_pre_ghr_q <= pre_ghr;
`endif
      end

`ifdef SIMULATION
      if (d_br_valid && d_is_cond && !ex_misp_now && !bpu_arch_restore) begin
        if (dbg_pre_pc_q !== d_br_pc || dbg_pre_ghr_q !== ghr) begin
          $display("BPU PRE-FETCH SYNC MISMATCH: pre_pc=%08x d_br_pc=%08x ghr_eq=%0d",
                   dbg_pre_pc_q, d_br_pc, (dbg_pre_ghr_q === ghr));
          $fatal(1);
        end
      end
`endif

      // 2-Cycle TDP Port-B RMW Training FIFO
      begin
        logic push_tr, pop_tr;
        push_tr = ex_train_cond && (tr_cnt < 3'd4);
        pop_tr  = !tr_wr_phase && (tr_cnt != 3'd0);
        if (push_tr) begin
          tr_fifo[tr_tail] <= '{
            pc:         ex_br_q.pc,
            taken:      ex_br_q.taken,
            mispredict: ex_br_q.mispredict,
            ghr:        ex_snap_q.ghr,
            phr:        ex_snap_q.phr,
            lhist:      ex_snap_q.lhist,
            prov:       ex_snap_q.prov,
            tage_pred:  ex_snap_q.tage_pred,
            alt_pred:   ex_snap_q.alt_pred,
            sc_pred:    ex_snap_q.sc_pred,
            sc_abs:     ex_snap_q.sc_abs
          };
          tr_tail <= tr_tail + 2'd1;
        end
        if (tr_wr_phase) begin
          tr_wr_phase <= 1'b0;
        end else if (pop_tr) begin
          tr_cur      <= tr_fifo[tr_head];
          tr_head     <= tr_head + 2'd1;
          tr_wr_phase <= 1'b1;
        end
        tr_cnt <= tr_cnt + {2'b0, push_tr} - {2'b0, pop_tr};
      end

      // 1-Cycle Pipelined FTB Training Capture & Valid/LRU Commit (C7: cuts +3.0 ns!)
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

      // use_alt_ctr & SC dynamic threshold auto-tuning
      if (ex_train_cond && ex_snap_q.weak_na && (ex_snap_q.tage_pred != ex_snap_q.alt_pred)) begin
        if (ex_snap_q.alt_pred == ex_br_q.taken) begin
          if (use_alt_ctr != 4'hF) use_alt_ctr <= use_alt_ctr + 4'd1;
        end else begin
          if (use_alt_ctr != 4'h0) use_alt_ctr <= use_alt_ctr - 4'd1;
        end
      end
      if (ex_train_cond && (ex_snap_q.sc_pred != ex_snap_q.tage_pred)) begin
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

      // 64-Entry Direct-Mapped Loop Predictor training (0-CAM!)
      if (ex_train_cond) begin
        if (loop_tbl[ex_lidx].valid && (loop_tbl[ex_lidx].tag == ex_ltag)) begin
          if (ex_br_q.taken == loop_tbl[ex_lidx].loop_dir) begin
            if (loop_tbl[ex_lidx].arch_iter != 10'h3FF)
              loop_tbl[ex_lidx].arch_iter <= loop_tbl[ex_lidx].arch_iter + 10'd1;
            else
              loop_tbl[ex_lidx].conf <= 3'd0;
          end else begin
            if ((loop_tbl[ex_lidx].arch_iter == loop_tbl[ex_lidx].past_iter) &&
                (loop_tbl[ex_lidx].past_iter >= 10'd2)) begin
              if (loop_tbl[ex_lidx].conf != 3'd7) loop_tbl[ex_lidx].conf <= loop_tbl[ex_lidx].conf + 3'd1;
            end else begin
              loop_tbl[ex_lidx].past_iter <= loop_tbl[ex_lidx].arch_iter;
              loop_tbl[ex_lidx].conf      <= (loop_tbl[ex_lidx].arch_iter >= 10'd2) ? 3'd1 : 3'd0;
            end
            loop_tbl[ex_lidx].arch_iter <= 10'd0;
          end
        end else if (ex_br_q.mispredict) begin
          loop_tbl[ex_lidx].valid     <= 1'b1;
          loop_tbl[ex_lidx].tag       <= ex_ltag;
          loop_tbl[ex_lidx].past_iter <= 10'd0;
          loop_tbl[ex_lidx].spec_iter <= 10'd0;
          loop_tbl[ex_lidx].arch_iter <= 10'd0;
          loop_tbl[ex_lidx].conf      <= 3'd0;
          loop_tbl[ex_lidx].loop_dir  <= (ex_br_q.target < ex_br_q.pc) ? 1'b1 : !ex_br_q.taken;
        end
      end

      // Architectural Committed BPU State Update (ret_q -> 100% immune to speculative drift!)
      if (ret_br_valid) begin
        arch_ghr          <= (ret_post.is_cond && !ret_post.is_internal) ? {ret_snap.ghr[GHR_BITS-2:0], ret_post.taken} : ret_snap.ghr;
        arch_phr          <= (ret_post.taken   && !ret_post.is_internal) ? {ret_snap.phr[PHR_BITS-2:0], ret_post.pbit}  : ret_snap.phr;
        arch_ras_tos      <= ret_snap.ras_tos;
        arch_br_alloc_ptr <= ret_br_tag + 5'd1;
      end

      // Speculative GHR, PHR, LHT, Linked-List RAS, Loop spec_iter & Snapshot Pointer
      if (bpu_arch_restore) begin
        ghr          <= arch_ghr;
        phr          <= arch_phr;
        ras_tos      <= arch_ras_tos;
        br_alloc_ptr <= arch_br_alloc_ptr;
      end else if (ex_misp_now) begin
        ghr          <= ex_ghr_next;
        phr          <= ex_phr_next;
        ras_tos      <= ex_snap.ras_tos;
        br_alloc_ptr <= ex_br.br_tag + 5'd1;
        if (!ex_br.is_internal && ex_br.is_cond) begin
          lht_mem[ex_br.pc[3:0]] <= {ex_snap.lhist[6:0], ex_br.taken};
          if (ex_snap.loop_hit) begin
            if (ex_br.taken == loop_tbl[ex_snap.loop_slot].loop_dir)
              loop_tbl[ex_snap.loop_slot].spec_iter <= ex_snap.loop_iter + 10'd1;
            else
              loop_tbl[ex_snap.loop_slot].spec_iter <= 10'd0;
          end
        end
      end else begin
        if (d_snap_req) br_alloc_ptr <= br_alloc_ptr + 5'd1;
        if (d_br_valid) begin
          if (d_pred_taken)
            phr <= {phr[PHR_BITS-2:0], d_br_pc[2] ^ d_pred_target[2]};
          if (d_is_cond) begin
            ghr <= {ghr[GHR_BITS-2:0], d_pred_taken};
            lht_mem[d_br_pc[3:0]] <= {lht_mem[d_br_pc[3:0]][6:0], d_pred_taken};
            if (d_loop_hit) begin
              if (d_pred_taken == d_le.loop_dir)
                loop_tbl[d_lidx].spec_iter <= d_le.spec_iter + 10'd1;
              else
                loop_tbl[d_lidx].spec_iter <= 10'd0;
            end
          end
          if (d_is_call) begin
            ras_data[ras_alloc] <= d_next_pc;
            ras_prev[ras_alloc] <= ras_tos;
            ras_tos             <= ras_alloc;
            ras_alloc           <= ras_alloc + 5'd1;
          end else if (d_is_ret) begin
            ras_tos <= ras_prev[ras_tos];
          end
        end
      end

      // Flush FTB & RAS ONLY on true CS/CR3/mode switch; SMC wipes FTB only (preserves RAS!)
      if (bpu_flush) begin
        ftb_val0     <= '0;
        ftb_val1     <= '0;
        ftb_tr_v_q   <= 1'b0;
        ras_tos      <= '0;
        arch_ras_tos <= '0;
      end else if (bpu_ftb_flush) begin
        ftb_val0     <= '0;
        ftb_val1     <= '0;
        ftb_tr_v_q   <= 1'b0;
      end
    end
  end

endmodule
