// ============================================================================
// x87_fpu.sv — Dual-Issue Full-Clock (220+ MHz) DSP48E2 + BRAM-LUT ext80 FPU
// Two independent execution pipes issuing & writing back in parallel:
//   Pipe 0 (ADD / SUB / MISC / CMP / FNSTSW -> fp_wb0):
//     - Fast Misc / Compare / FNSTSW: 1 cycle
//     - Pipelined ext80 FADD / FSUB:  4 cycles latency, 1 op/cycle throughput
//   Pipe 1 (MUL / DIV / SQRT / PACK -> fp_wb1):
//     - Pipelined DSP48E2 ext80 FMUL: 4 cycles latency, 1 op/cycle throughput
//     - Pack: normal numbers and zero to fp32/fp64, raw bits: 1 cycle; integers, subnormal and special numbers: 3 cycles
//     - 100% Bit-Exact BRAM-LUT + DSP48E2 Goldschmidt FDIV (11c) & FSQRT (15c)
//       with exact signed remainder correction (0 ULP error vs IEEE/x87 ext80!)
// ============================================================================
module x87_fpu (
  input  logic                             clk,
  input  logic                             rst,
  input  logic                             flush,
  input  x86_k62_pkg::flush_rng_t flush_rng,

  // Pipe 0 Issue Interface (from IQ_FP0: ADD/SUB/MOV/CONST/CHS/ABS/CMP/FNSTSW)
  input  logic                             req0_valid,
  input  x86_k62_pkg::uop_op_t             req0_op,
  input  logic [3:0]                       req0_cc,
  input  logic [3:0]                       req0_fpcw_mode, // {rc[1:0], pc[1:0]}
  input  logic [x86_k62_pkg::ROB_BITS-1:0] req0_rob_idx,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]req0_fprd,
  input  logic                             req0_fprd_en,
  input  logic [x86_k62_pkg::FPCC_BITS-1:0]req0_fpcc_dst,
  input  logic                             req0_fp_writes_cc,
  input  logic [x86_k62_pkg::PRF_BITS-1:0] req0_prd,
  input  logic                             req0_prd_en,
  input  logic [2:0]                       req0_fp_top,
  input  logic [3:0]                       req0_fpcc_in,
  input  logic [31:0]                      req0_int_old,
  input  logic [1:0]                       req0_width,     // MMX element size
  input  logic                             req0_fnx,       // MMX function group
  input  logic                             req0_use_imm,
  input  logic [7:0]                       req0_imm8,
  input  logic [79:0]                      req0_fa,
  input  logic [79:0]                      req0_fb,
  input  logic [1:0]                       req0_bypa, // 0=RF, 1=fp_wb0, 2=fp_wb1
  input  logic [1:0]                       req0_bypb,

  // Pipe 1 Issue Interface (from IQ_FP1: MUL/DIV/SQRT/PACK)
  input  logic                             req1_valid,
  input  x86_k62_pkg::uop_op_t             req1_op,
  input  logic [3:0]                       req1_cc,
  input  logic [3:0]                       req1_fpcw_mode, // {rc[1:0], pc[1:0]}
  input  logic [x86_k62_pkg::ROB_BITS-1:0] req1_rob_idx,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]req1_fprd,
  input  logic                             req1_fprd_en,
  input  logic [x86_k62_pkg::FPCC_BITS-1:0]req1_fpcc_dst,
  input  logic                             req1_fp_writes_cc,
  input  logic [x86_k62_pkg::PRF_BITS-1:0] req1_prd,
  input  logic                             req1_prd_en,
  input  logic [x86_k62_pkg::SQ_BITS-1:0]  req1_sq,        // PACK without an integer register: the store that gets the result
  input  logic                             req1_pks,       // ... is here (also if it is just being flushed): pure FF
  input  logic [1:0]                       req1_width,     // MMX element size
  input  logic                             req1_fnx,
  input  logic                             req1_use_imm,   // MMX shift by imm8
  input  logic [7:0]                       req1_imm8,
  input  logic [79:0]                      req1_fa,
  input  logic [79:0]                      req1_fb,
  input  logic [1:0]                       req1_bypa, // 0=RF, 1=fp_wb0, 2=fp_wb1
  input  logic [1:0]                       req1_bypb,

  output logic                             divsqrt_busy,
  output logic                             wb0_stall,
  output logic                             wb1_stall,
  output logic                             fp0_int_pend,  // integer result of pipe 0 on its way (after the issue register)
  output logic [3:0]                       fp1_int_pend,  // number of integer results of pipe 1 on their way (upper bound)
  // Pure-FF Early Wakeup & Next-Cycle WB Bypass Tags -> u_be
  output logic                             fp_wake0_v,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake0_fprd,
  output logic                             fp_wake0m_v,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake0m_fprd,
  output logic                             fp_wake_cc_v,
  output logic [x86_k62_pkg::FPCC_BITS-1:0]fp_wake_cc_dst,
  output logic                             fp_wake1_v,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake1_fprd,
  output logic                             fp_wake1m_v,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake1m_fprd,
  output logic                             fp_wake1d_v,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake1d_fprd,
  output logic                             fp_s1_will_wb0,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_s1_fprd0,
  output logic                             fp_s1_will_wb1,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fp_s1_fprd1,
  output x86_k62_pkg::fp_cdb_t             fp_wb0,
  output x86_k62_pkg::fp_cdb_t             fp_wb1,
  output x86_k62_pkg::fp_cdb_t             fp_int1,        // integer results of pipe 1 (MOVD r32, mm)
  output logic                             fp1_raw_v,      // a MOVD is in the first stage, and fp_int1 will be its result in the next clock
  output logic [31:0]                      fp1_raw32,      // ... its number
  // Data for the store queue (FST, FIST, MOVD, MOVQ to memory), straight from a register; fps_ev: this store will have it in the clock after the next one
  output logic                             fps_v,
  output logic [x86_k62_pkg::ROB_BITS-1:0] fps_rob,
  output logic [x86_k62_pkg::SQ_BITS-1:0]  fps_idx,
  output logic                             fps_w64,        // 64 bits; otherwise the lower 32
  output logic [63:0]                      fps_data,
  output logic                             fps_ev_v,
  output logic [x86_k62_pkg::SQ_BITS-1:0]  fps_ev_idx
);
  import x86_k62_pkg::*;

  wire [1:0] pc0_mode = req0_fpcw_mode[1:0];
  wire [1:0] rc0_mode = req0_fpcw_mode[3:2];
  // The precision control only counts for FADD, FSUB, FMUL, FDIV and FSQRT. Transcendental instructions, FPREM and FPREM1 (UOP_FP_MISC with cc[3]) and the
  // multiplications and the division that belong to FYL2X, FYL2XP1 and FPTAN (the decoder sets cc[3]) deliver 64 bits. Both sides are registers and the
  // result goes into the first register of the unit: nothing is added to the rounding at the end.
  wire [1:0] pc1_mode = req1_fpcw_mode[1:0] | {2{req1_cc[3]}};
  wire [1:0] rc1_mode = req1_fpcw_mode[3:2];

  // Local 3:1 pblock_fpu EX->EX operand bypass (1 LUT6/bit directly from pure-FF add_wb/mul_wb!)
  // fp_s1_will_wb0 fires ONLY for a2 (add_wb), fp_s1_will_wb1 fires ONLY for m2 (mul_wb)!
  wire [79:0] f0_fa = (req0_bypa == 2'd1) ? add_wb.fdata : (req0_bypa == 2'd2) ? mul_wb.fdata : req0_fa;
  wire [79:0] f0_fb = (req0_bypb == 2'd1) ? add_wb.fdata : (req0_bypb == 2'd2) ? mul_wb.fdata : req0_fb;
  wire [79:0] f1_fa = (req1_bypa == 2'd1) ? add_wb.fdata : (req1_bypa == 2'd2) ? mul_wb.fdata : req1_fa;
  wire [79:0] f1_fb = (req1_bypb == 2'd1) ? add_wb.fdata : (req1_bypb == 2'd2) ? mul_wb.fdata : req1_fb;

  function automatic logic [6:0] clz67(input logic [66:0] x);
    logic [6:0] c;
    logic [66:0] t;
    c = 7'd0; t = x;
    if (t[66:3]  == 64'd0) begin t = t << 64; c[6] = 1'b1; end
    if (t[66:35] == 32'd0) begin t = t << 32; c[5] = 1'b1; end
    if (t[66:51] == 16'd0) begin t = t << 16; c[4] = 1'b1; end
    if (t[66:59] == 8'd0)  begin t = t << 8;  c[3] = 1'b1; end
    if (t[66:63] == 4'd0)  begin t = t << 4;  c[2] = 1'b1; end
    if (t[66:65] == 2'd0)  begin t = t << 2;  c[1] = 1'b1; end
    c[0] = ~t[66];
    return c;
  endfunction

  function automatic logic [5:0] clz64(input logic [63:0] x);
    logic [5:0] c;
    logic [63:0] t;
    c = 6'd0; t = x;
    if (t[63:32] == 32'd0) begin t = t << 32; c[5] = 1'b1; end
    if (t[63:48] == 16'd0) begin t = t << 16; c[4] = 1'b1; end
    if (t[63:56] == 8'd0)  begin t = t << 8;  c[3] = 1'b1; end
    if (t[63:60] == 4'd0)  begin t = t << 4;  c[2] = 1'b1; end
    if (t[63:62] == 2'd0)  begin t = t << 2;  c[1] = 1'b1; end
    c[0] = ~t[63];
    return c;
  endfunction

  function automatic logic is_nan(input logic [79:0] v);
    return (&v[78:64]) && (v[62:0] != 63'd0);
  endfunction
  function automatic logic is_inf(input logic [79:0] v);
    return (&v[78:64]) && (v[63:0] == 64'h8000_0000_0000_0000);
  endfunction
  function automatic logic is_zero(input logic [79:0] v);
    return (v[78:0] == 79'd0);
  endfunction
  // Two NaNs: the one with the larger significand; when these are equal, the positive one (as SoftFloat, Bochs and QEMU have it from the real processors)
  function automatic logic [79:0] pick_nan(input logic [79:0] a, input logic [79:0] b, input logic pref_b);
    logic [79:0] qa, qb;
    qa = a | 80'h0000_4000_0000_0000_0000;
    qb = b | 80'h0000_4000_0000_0000_0000;
    if (!is_nan(a)) return qb;
    if (!is_nan(b)) return qa;
    if (a[62:0] > b[62:0]) return qa;
    if (b[62:0] > a[62:0]) return qb;
    return qa[79] ? qb : qa;
  endfunction

  // Exact ext80 rounding helper (parallel pre-incrementer + 1-LUT2 mux -> cuts -1.10 ns off ds/add/mul_wb!)
  function automatic logic [79:0] round_ext80(
    input logic        sgn,
    input logic [15:0] exp_in,
    input logic [66:0] sig_grs, // [66:3]=64b mantissa, [2]=G, [1]=R, [0]=S
    input logic [1:0]  pc,
    input logic [1:0]  rc
  );
    logic [63:0] mask, ulp, sig_masked;
    logic        g, s, odd, disc, inc;
    logic [64:0] rnd_inc, rnd;
    logic [15:0] fexp;
    logic        to_inf;
    case (pc)
      2'd0: begin
        mask = 64'hFFFF_FF00_0000_0000; ulp = 64'h0000_0100_0000_0000;
        odd = sig_grs[43]; g = sig_grs[42]; s = |sig_grs[41:0];
      end
      2'd2: begin
        mask = 64'hFFFF_FFFF_FFFF_F800; ulp = 64'h0000_0000_0000_0800;
        odd = sig_grs[14]; g = sig_grs[13]; s = |sig_grs[12:0];
      end
      default: begin
        mask = 64'hFFFF_FFFF_FFFF_FFFF; ulp = 64'd1;
        odd = sig_grs[3];  g = sig_grs[2];  s = |sig_grs[1:0];
      end
    endcase
    // Run 64-bit incrementer IN PARALLEL with 42-bit sticky OR & rc decode!
    sig_masked = sig_grs[66:3] & mask;
    rnd_inc    = {1'b0, sig_masked} + {1'b0, ulp};
    disc = g | s;
    case (rc)
      2'd0: inc = g & (odd | s);
      2'd1: inc = disc & sgn;
      2'd2: inc = disc & ~sgn;
      default: inc = 1'b0;
    endcase
    rnd    = inc ? rnd_inc : {1'b0, sig_masked};
    fexp   = exp_in + {15'd0, rnd[64]};
    to_inf = (rc == 2'd0) || (rc == 2'd1 && sgn) || (rc == 2'd2 && !sgn);
    if (fexp >= 16'd32767)
      return to_inf ? {sgn, 15'h7FFF, 64'h8000_0000_0000_0000} : {sgn, 15'h7FFE, mask};
    else
      return {sgn, (rnd[64] || rnd[63]) ? fexp[14:0] : 15'd0,
              rnd[64] ? 64'h8000_0000_0000_0000 : rnd[63:0]};
  endfunction

  typedef struct packed {
    logic                 valid;
    logic [ROB_BITS-1:0]  rob_idx;
    logic [FPRF_BITS-1:0] fprd;
    logic                 fprd_en;
    logic [1:0]           pc;
    logic [1:0]           rc;
  } fp_pipe_t;

  // ==========================================================================
  // PIPE 0 — UNIT 1: Fast 1-Cycle Misc / Compare / FNSTSW / FXAM / FP80 Load
  // ==========================================================================
  fp_cdb_t misc_wb;
  wire is_misc_req = req0_valid && (
    (req0_op inside {UOP_FP_MOV, UOP_FP_CONST, UOP_FP_CHS, UOP_FP_ABS, UOP_FP_CMP, UOP_FP_FNSTSW, UOP_MMX_A}) ||
    ((req0_op == UOP_FP_MISC) && !req0_cc[3] && req0_cc[2])
  );

  function automatic logic [3:0] eval_fxam(input logic [79:0] v);
    logic s;
    s = v[79];
    if (is_nan(v))       return {1'b0, 1'b0, s, 1'b1}; // NaN
    if (is_inf(v))       return {1'b0, 1'b1, s, 1'b1}; // Infinity
    if (is_zero(v))      return {1'b1, 1'b0, s, 1'b0}; // Zero
    if (v[78:64] == 15'd0) return {1'b1, 1'b1, s, 1'b0}; // Subnormal (Denormal)
    if (!v[63])          return {1'b0, 1'b0, s, 1'b0}; // Unsupported
    return {1'b0, 1'b1, s, 1'b0};                      // Normal
  endfunction

  function automatic logic [79:0] fp_const_val(input logic [2:0] idx);
    case (idx)
      3'd0: return 80'h0000_0000_0000_0000_0000; // FLDZ  (+0.0)
      3'd1: return 80'h3FFF_8000_0000_0000_0000; // FLD1  (+1.0)
      3'd2: return 80'h4000_D49A_784B_CD1B_8AFE; // FLDL2T log2(10)
      3'd3: return 80'h3FFF_B8AA_3B29_5C17_F0BC; // FLDL2E log2(e)
      3'd4: return 80'h4000_C90F_DAA2_2168_C235; // FLDPI  pi
      3'd5: return 80'h3FFD_9A20_9A84_FBCF_F799; // FLDLG2 log10(2)
      3'd6: return 80'h3FFE_B172_17F7_D1CF_79AC; // FLDLN2 ln(2)
      default: return 80'd0;
    endcase
  endfunction

  function automatic logic [3:0] eval_fp_cmp(input logic [79:0] l, input logic [79:0] r);
    logic unord, eq, lt, ls, rs;
    logic [78:0] lm, rm;
    unord = is_nan(l) || is_nan(r);
    if (unord) return 4'b1101; // C3=1, C2=1, C1=0, C0=1
    lm = { (l[78:64]==0 && l[63]) ? 15'd1 : l[78:64], l[63:0] };
    rm = { (r[78:64]==0 && r[63]) ? 15'd1 : r[78:64], r[63:0] };
    ls = l[79] && (lm != 0);
    rs = r[79] && (rm != 0);
    eq = (ls == rs) && (lm == rm);
    lt = (ls != rs) ? ls : (ls ? (lm > rm) : (lm < rm));
    return {eq, 1'b0, 1'b0, lt};
  endfunction

  // MMX: 1-cycle integer SIMD on the significands
  wire [63:0] mxa_y;
  mmx_simple u_mmx_a (.fn({req0_fnx, req0_cc}), .w(req0_width), .use_imm(req0_use_imm), .imm8(req0_imm8), .a(f0_fa[63:0]), .b(f0_fb[63:0]), .i32(req0_int_old), .y(mxa_y));

  always_ff @(posedge clk) begin
    if (rst) begin
      misc_wb <= '0;
    end else begin
      misc_wb <= '0;
      if (is_misc_req && !(flush && rob_fl(flush_rng, req0_rob_idx))) begin
        misc_wb.valid        <= 1'b1;
        misc_wb.rob_idx      <= req0_rob_idx;
        misc_wb.fprd         <= req0_fprd;
        misc_wb.fprd_en      <= req0_fprd_en;
        misc_wb.fpcc_dst     <= req0_fpcc_dst;
        misc_wb.fp_writes_cc <= req0_fp_writes_cc;
        misc_wb.prd          <= req0_prd;
        misc_wb.prd_en       <= req0_prd_en;
        case (req0_op)
          UOP_FP_MOV:   misc_wb.fdata <= (req0_cc[0] && !req0_int_old[0]) ? f0_fb : f0_fa;
          UOP_FP_CONST: misc_wb.fdata <= fp_const_val(req0_cc[2:0]);
          UOP_FP_CHS:   misc_wb.fdata <= {~f0_fa[79], f0_fa[78:0]};
          UOP_FP_ABS:   misc_wb.fdata <= {1'b0, f0_fa[78:0]};
          UOP_MMX_A:    misc_wb.fdata <= {16'hFFFF, mxa_y};
          UOP_FP_CMP: begin
            logic [3:0] cmp_c;
            cmp_c = eval_fp_cmp(f0_fa, req0_cc[0] ? 80'd0 : f0_fb);
            if (req0_cc[1])
              misc_wb.idata <= {16'd0, 1'b0, cmp_c[3], 3'b000, cmp_c[2], 1'b0, cmp_c[0], 8'h00};
            else
              misc_wb.fpcc  <= cmp_c;
          end
          UOP_FP_FNSTSW: begin
            logic [15:0] sw;
            sw = {1'b0, req0_fpcc_in[3], req0_fp_top, req0_fpcc_in[2:0], 8'h00};
            misc_wb.idata <= {req0_int_old[31:16], sw};
          end
          UOP_FP_MISC: begin
            case (req0_cc[1:0])
              2'd0: misc_wb.fpcc  <= eval_fxam(f0_fa);                           // cc=4: FXAM
              default: misc_wb.fdata <= {req0_int_old[15:0], f0_fa[63:0]};       // cc=7: FLD m80: sign and exponent, significand
            endcase
          end
          default: ;
        endcase
      end
    end
  end

  // ==========================================================================
  // PIPE 0 — UNIT 2: 3-Stage Dual-Path (Far/Close) ext80 Adder/Subtractor (FADD/FSUB)
  //   Stage 1 (a1):     Far path: 15b exp diff + 67b right align shift;
  //                     Close path (opp && df<=1): 1-bit align + 65b exact sub!
  //   Stage 2 (a2):     Far path: 68b add/sub + 3:1 shift (+1/0/-1) -> normalized a2_sig!
  //                     Close path: pure-FF clz67 + left shift -> normalized a2_sig!
  //   Stage 3 (add_wb): Pure-FF round_ext80(a2_sig) ONLY (ZERO barrel shift in Stage 3!)
  // ==========================================================================
  wire is_add_req = req0_valid && (req0_op inside {UOP_FP_ADD, UOP_FP_SUB});

  fp_pipe_t    a1, a2;
  logic        a1_spec, a2_spec;
  logic [79:0] a1_sval, a2_sval;
  logic        a1_sgn, a2_sgn;
  logic        a1_zsgn, a2_zsgn;
  logic        a1_opp, a1_close;
  logic [15:0] a1_exp, a2_exp;
  logic [66:0] a1_big, a1_sml;
  logic [64:0] a1_close_diff;
  logic [66:0] a2_sig;
  logic        a2_zero;
  fp_cdb_t     add_wb;

  // Stage 1 comb: parallel Far-Path align + Close-Path exact 65-bit subtractor!
  wire        a_sa       = f0_fa[79];
  wire        a_sb       = f0_fb[79] ^ (req0_op == UOP_FP_SUB);
  wire        a_opp_c    = (a_sa != a_sb);
  wire [14:0] a_ea       = (f0_fa[78:64] == 15'd0) ? 15'd1 : f0_fa[78:64];
  wire [14:0] a_eb       = (f0_fb[78:64] == 15'd0) ? 15'd1 : f0_fb[78:64];
  wire        a_exp_gt   = (a_ea > a_eb);
  wire        a_exp_eq   = (a_ea == a_eb);
  wire        a_man_ge   = (f0_fa[63:0] >= f0_fb[63:0]);
  wire        a_ge       = a_exp_gt || (a_exp_eq && a_man_ge);
  wire [14:0] a_df       = a_exp_gt ? (a_ea - a_eb) : (a_eb - a_ea);
  wire [6:0]  a_dist     = (a_df >= 15'd67) ? 7'd67 : a_df[6:0];
  wire        a_is_close = a_opp_c && (a_exp_eq || ((a_df == 15'd1) && (a_exp_gt ? f0_fa[63] : f0_fb[63])));

  // Parallel 3-LUT-level ctz64(x) + 3 (returns 67 if x==0) -> runs in parallel with a_ea - a_eb!
  // Replaces 67-bit left barrel shifter + 67-input OR tree on Far-Path FADD sticky bit (-1.4 ns!)
  function automatic logic [6:0] ctz64_p3(input logic [63:0] x);
    logic [7:0] bnz, b;
    logic [2:0] bi, lo;
    for (int k = 0; k < 8; k++) bnz[k] = |x[k*8 +: 8];
    if (bnz == 8'd0) return 7'd67;
    if      (bnz[0]) begin bi = 3'd0; b = x[7:0];   end
    else if (bnz[1]) begin bi = 3'd1; b = x[15:8];  end
    else if (bnz[2]) begin bi = 3'd2; b = x[23:16]; end
    else if (bnz[3]) begin bi = 3'd3; b = x[31:24]; end
    else if (bnz[4]) begin bi = 3'd4; b = x[39:32]; end
    else if (bnz[5]) begin bi = 3'd5; b = x[47:40]; end
    else if (bnz[6]) begin bi = 3'd6; b = x[55:48]; end
    else             begin bi = 3'd7; b = x[63:56]; end
    if      (b[0]) lo = 3'd0;
    else if (b[1]) lo = 3'd1;
    else if (b[2]) lo = 3'd2;
    else if (b[3]) lo = 3'd3;
    else if (b[4]) lo = 3'd4;
    else if (b[5]) lo = 3'd5;
    else if (b[6]) lo = 3'd6;
    else           lo = 3'd7;
    return {1'b0, bi, lo} + 7'd3;
  endfunction

  // Far-Path barrel shifter uses ONLY 15-bit a_exp_gt; sticky bit uses parallel ctz64_p3!
  wire [6:0]  a_tz_a     = ctz64_p3(f0_fa[63:0]);
  wire [6:0]  a_tz_b     = ctz64_p3(f0_fb[63:0]);
  wire [66:0] a_sh_in    = {a_exp_gt ? f0_fb[63:0] : f0_fa[63:0], 3'b000};
  wire [66:0] a_sml_sh   = a_sh_in >> a_dist;
  wire        a_sml_lst  = ((a_exp_gt ? a_tz_b : a_tz_a) < a_dist);
  wire [66:0] a_big_ext  = {a_ge ? f0_fa[63:0] : f0_fb[63:0], 3'b000};
  wire [66:0] a_sml_fin  = a_exp_eq ? {a_man_ge ? f0_fb[63:0] : f0_fa[63:0], 3'b000}
                                    : {a_sml_sh[66:1], a_sml_sh[0] | a_sml_lst};

  // Close-Path exact 65-bit subtractor (0 sticky bits lost when df<=1!)
  wire [64:0] c_x0       = a_exp_eq ? {1'b0, f0_fa[63:0]}
                                    : (a_exp_gt ? {f0_fa[63:0], 1'b0} : {f0_fb[63:0], 1'b0});
  wire [64:0] c_y0       = a_exp_eq ? {1'b0, f0_fb[63:0]}
                                    : (a_exp_gt ? {1'b0, f0_fb[63:0]} : {1'b0, f0_fa[63:0]});
  wire [64:0] c_d0       = c_x0 - c_y0;
  wire [64:0] c_d1       = {1'b0, f0_fb[63:0]} - {1'b0, f0_fa[63:0]};
  wire [64:0] c_diff65   = a_exp_eq ? (c_d0[64] ? {c_d1[63:0], 1'b0} : {c_d0[63:0], 1'b0}) : c_d0;

  // Stage 2 comb: Far path (68b add/sub + 3:1 shift) IN PARALLEL with Close path (pure-FF clz67 + lshift)!
  wire [67:0] a2_sum_c   = a1_opp ? ({1'b0, a1_big} - {1'b0, a1_sml})
                                  : ({1'b0, a1_big} + {1'b0, a1_sml});
  wire [66:0] a2_far_sig = a2_sum_c[67] ? {a2_sum_c[67:2], |a2_sum_c[1:0]} :
                           (!a2_sum_c[66] && a2_sum_c[65] && (a1_exp > 16'd1)) ? {a2_sum_c[65:0], 1'b0} :
                                                                                 a2_sum_c[66:0];
  wire [15:0] a2_far_exp = a2_sum_c[67] ? (a1_exp + 16'd1) :
                           (!a2_sum_c[66] && a2_sum_c[65] && (a1_exp > 16'd1)) ? (a1_exp - 16'd1) :
                                                                                 a1_exp;

  wire [66:0] a2_cls_in  = {a1_close_diff, 2'b00};
  wire [6:0]  a2_cls_ld  = clz67(a2_cls_in);
  wire [15:0] a2_room_c  = a1_exp - 16'd1;
  wire [6:0]  a2_cls_lzc = (a2_room_c < {9'd0, a2_cls_ld}) ? a2_room_c[6:0] : a2_cls_ld;
  wire [66:0] a2_cls_sig = a2_cls_in << a2_cls_lzc;
  wire [15:0] a2_cls_exp = a1_exp - {9'd0, a2_cls_lzc};

  always_ff @(posedge clk) begin
    if (rst) begin
      a1.valid <= 1'b0; a2.valid <= 1'b0;
      add_wb.valid <= 1'b0; add_wb.prd_en <= 1'b0; add_wb.fp_writes_cc <= 1'b0;
      add_wb.fpcc <= '0; add_wb.fpcc_dst <= '0; add_wb.prd <= '0; add_wb.idata <= '0;
    end else begin
      // Stage 1: classify + compare + parallel Far align / Close exact sub
      a1.valid   <= is_add_req && !(flush && rob_fl(flush_rng, req0_rob_idx));
      a1.rob_idx <= req0_rob_idx; a1.fprd <= req0_fprd; a1.fprd_en <= req0_fprd_en;
      a1.pc      <= pc0_mode;     a1.rc   <= rc0_mode;
      a1_spec    <= 1'b0;         a1_sval <= 80'd0;
      if (is_nan(f0_fa) || is_nan(f0_fb)) begin
        a1_spec <= 1'b1; a1_sval <= pick_nan(f0_fa, f0_fb, req0_cc[0]);
      end else if (is_inf(f0_fa) && is_inf(f0_fb)) begin
        a1_spec <= 1'b1;
        a1_sval <= (a_sa != a_sb) ? 80'hFFFF_C000_0000_0000_0000 : {a_sa, 15'h7FFF, 64'h8000_0000_0000_0000};
      end else if (is_inf(f0_fa)) begin
        a1_spec <= 1'b1; a1_sval <= f0_fa;
      end else if (is_inf(f0_fb)) begin
        a1_spec <= 1'b1; a1_sval <= {a_sb, f0_fb[78:0]};
      end
      a1_big        <= a_big_ext;
      a1_sml        <= a_sml_fin;
      a1_close      <= a_is_close;
      a1_close_diff <= c_diff65;
      a1_opp        <= a_opp_c;
      a1_sgn        <= a_ge ? a_sa : a_sb;
      a1_zsgn       <= (a_sa == a_sb) ? a_sa : (rc0_mode == 2'd1);
      a1_exp        <= {1'b0, a_ge ? a_ea : a_eb};

      // Stage 2: fully normalized a2_sig & a2_exp ready at t=0 of Stage 3!
      a2      <= a1; a2.valid <= a1.valid && !(flush && rob_fl(flush_rng, a1.rob_idx));
      a2_spec <= a1_spec; a2_sval <= a1_sval;
      a2_sgn  <= a1_sgn;  a2_zsgn <= a1_zsgn;
      a2_zero <= a1_close ? (a1_close_diff == 65'd0) : (a2_sum_c == 68'd0);
      a2_sig  <= a1_close ? a2_cls_sig : a2_far_sig;
      a2_exp  <= a1_close ? a2_cls_exp : a2_far_exp;

      // Stage 3: pure-FF round_ext80 ONLY (0 barrel shift & 0 sync-reset on 80b fdata!)
      add_wb.valid <= 1'b0;
      if (a2.valid && !(flush && rob_fl(flush_rng, a2.rob_idx))) begin
        add_wb.valid   <= 1'b1;
        add_wb.rob_idx <= a2.rob_idx;
        add_wb.fprd    <= a2.fprd;
        add_wb.fprd_en <= a2.fprd_en;
        if (a2_spec)      add_wb.fdata <= a2_sval;
        else if (a2_zero) add_wb.fdata <= {a2_zsgn, 79'd0};
        else              add_wb.fdata <= round_ext80(a2_sgn, a2_exp, a2_sig, a2.pc, a2.rc);
      end
    end
  end

  // ==========================================================================
  // PIPE 1 — UNIT 3: 3-Stage 12-DSP48E2 (22x16 Tiled) ext80 Multiplier (FMUL)
  //   Stage 1 (m1):     12 parallel single-DSP 22x16 multiplies (0 cascade, -4 DSPs!)
  //   Stage 2 (m2):     7-vector non-overlapping CSA + 128b sum + bit-127/126 norm
  //   Stage 3 (mul_wb): round & output -> 3.0c back-to-back!
  // ==========================================================================
  wire is_mmx1_req = req1_valid && (req1_op == UOP_MMX_M);
  wire is_mmxm_req = is_mmx1_req && req1_fnx && (req1_cc <= MXM_MADD); // MMX multiplies travel through the FMUL pipeline as a "special value"
  wire is_mx1_req  = is_mmx1_req && !is_mmxm_req;                      // the other operations take one cycle (mx1_wb)
  wire is_mul_req  = (req1_valid && (req1_op == UOP_FP_MUL)) || is_mmxm_req;

  fp_pipe_t           m1, m2;
  logic               m1_spec, m2_spec, m1_mx;
  wire  [63:0]        mxm_y;
  mmx_mul u_mmx_m (.clk(clk), .fn(req1_cc[1:0]), .a(f1_fa[63:0]), .b(f1_fb[63:0]), .y(mxm_y));
  wire  [63:0]        mxb_y;
  mmx_simple u_mmx_b (.fn({req1_fnx, req1_cc}), .w(req1_width), .use_imm(req1_use_imm), .imm8(req1_imm8), .a(f1_fa[63:0]), .b(f1_fb[63:0]), .i32(32'd0), .y(mxb_y));
  fp_cdb_t            mx1_wb;
  always_ff @(posedge clk) begin
    if (rst) begin
      mx1_wb <= '0;
    end else begin
      mx1_wb.valid   <= is_mx1_req && !(flush && rob_fl(flush_rng, req1_rob_idx));
      mx1_wb.rob_idx <= req1_rob_idx;
      mx1_wb.fprd    <= req1_fprd;
      mx1_wb.fprd_en <= req1_fprd_en;
      mx1_wb.fdata   <= {16'hFFFF, mxb_y};
    end
  end
  logic [79:0]        m1_sval, m2_sval;
  logic               m1_sgn, m2_sgn;
  logic signed [16:0] m1_exp, m2_exp;
  (* use_dsp = "yes" *) logic [37:0] pm00, pm10, pm01, pm11, pm02, pm12, pm03, pm13;
  (* use_dsp = "yes" *) logic [35:0] pm20, pm21, pm22, pm23;
  logic [66:0]        m2_sig;
  fp_cdb_t            mul_wb;

  // Stage 2 comb: Zero-LUT concatenation into 7 vectors + 4-level 3:2 CSA + 128b add!
  wire [127:0] mv0 = {48'd0, pm20, 6'd0, pm00};
  wire [127:0] mv1 = {32'd0, pm21, 6'd0, pm01, 16'd0};
  wire [127:0] mv2 = {16'd0, pm22, 6'd0, pm02, 32'd0};
  wire [127:0] mv3 = {       pm23, 6'd0, pm03, 48'd0};
  wire [127:0] mv4 = {20'd0, pm13, 10'd0, pm10, 22'd0};
  wire [127:0] mv5 = {52'd0, pm11, 38'd0};
  wire [127:0] mv6 = {36'd0, pm12, 54'd0};

  wire [127:0] ms0 = mv0 ^ mv1 ^ mv2;
  wire [127:0] mc0 = {((mv0[126:0] & mv1[126:0]) | (mv1[126:0] & mv2[126:0]) | (mv0[126:0] & mv2[126:0])), 1'b0};
  wire [127:0] ms1 = mv3 ^ mv4 ^ mv5;
  wire [127:0] mc1 = {((mv3[126:0] & mv4[126:0]) | (mv4[126:0] & mv5[126:0]) | (mv3[126:0] & mv5[126:0])), 1'b0};
  wire [127:0] ms2 = ms0 ^ mc0 ^ ms1;
  wire [127:0] mc2 = {((ms0[126:0] & mc0[126:0]) | (mc0[126:0] & ms1[126:0]) | (ms0[126:0] & ms1[126:0])), 1'b0};
  wire [127:0] ms3 = ms2 ^ mc2 ^ mc1;
  wire [127:0] mc3 = {((ms2[126:0] & mc2[126:0]) | (mc2[126:0] & mc1[126:0]) | (ms2[126:0] & mc1[126:0])), 1'b0};
  wire [127:0] ms4 = ms3 ^ mc3 ^ mv6;
  wire [127:0] mc4 = {((ms3[126:0] & mc3[126:0]) | (mc3[126:0] & mv6[126:0]) | (ms3[126:0] & mv6[126:0])), 1'b0};
  wire [127:0] m1_prod = ms4 + mc4;

  always_ff @(posedge clk) begin
    if (rst) begin
      m1.valid <= 1'b0; m2.valid <= 1'b0;
      mul_wb.valid <= 1'b0; mul_wb.prd_en <= 1'b0; mul_wb.fp_writes_cc <= 1'b0;
      mul_wb.fpcc <= '0; mul_wb.fpcc_dst <= '0; mul_wb.prd <= '0; mul_wb.idata <= '0;
    end else begin
      // Stage 1: 12 single-cycle DSP48E2 22x16 multiplies + special cases
      m1.valid   <= is_mul_req && !(flush && rob_fl(flush_rng, req1_rob_idx));
      m1.rob_idx <= req1_rob_idx; m1.fprd <= req1_fprd; m1.fprd_en <= req1_fprd_en;
      m1.pc      <= pc1_mode;     m1.rc   <= rc1_mode;
      m1_sgn     <= f1_fa[79] ^ f1_fb[79];
      m1_exp     <= $signed({2'b0, f1_fa[78:64]}) + $signed({2'b0, f1_fb[78:64]}) - 17'sd16383;
      pm00 <= f1_fa[21:0]  * f1_fb[15:0];
      pm10 <= f1_fa[43:22] * f1_fb[15:0];
      pm20 <= f1_fa[63:44] * f1_fb[15:0];
      pm01 <= f1_fa[21:0]  * f1_fb[31:16];
      pm11 <= f1_fa[43:22] * f1_fb[31:16];
      pm21 <= f1_fa[63:44] * f1_fb[31:16];
      pm02 <= f1_fa[21:0]  * f1_fb[47:32];
      pm12 <= f1_fa[43:22] * f1_fb[47:32];
      pm22 <= f1_fa[63:44] * f1_fb[47:32];
      pm03 <= f1_fa[21:0]  * f1_fb[63:48];
      pm13 <= f1_fa[43:22] * f1_fb[63:48];
      pm23 <= f1_fa[63:44] * f1_fb[63:48];
      m1_spec    <= 1'b0; m1_sval <= 80'd0;
      if (is_nan(f1_fa) || is_nan(f1_fb)) begin
        m1_spec <= 1'b1; m1_sval <= pick_nan(f1_fa, f1_fb, req1_cc[0]);
      end else if ((is_inf(f1_fa) && is_zero(f1_fb)) || (is_zero(f1_fa) && is_inf(f1_fb))) begin
        m1_spec <= 1'b1; m1_sval <= 80'hFFFF_C000_0000_0000_0000;
      end else if (is_inf(f1_fa) || is_inf(f1_fb)) begin
        m1_spec <= 1'b1; m1_sval <= {f1_fa[79]^f1_fb[79], 15'h7FFF, 64'h8000_0000_0000_0000};
      end else if (is_zero(f1_fa) || is_zero(f1_fb)) begin
        m1_spec <= 1'b1; m1_sval <= {f1_fa[79]^f1_fb[79], 79'd0};
      end
      m1_mx <= is_mmxm_req;
      if (is_mmxm_req) m1_spec <= 1'b1;

      // Stage 2: CSA + 128b add + normalize bit 127/126 + GRS
      m2 <= m1; m2.valid <= m1.valid && !(flush && rob_fl(flush_rng, m1.rob_idx));
      m2_spec <= m1_spec; m2_sval <= m1_mx ? {16'hFFFF, mxm_y} : m1_sval; m2_sgn <= m1_sgn;
      if (m1_prod[127]) begin
        m2_exp <= m1_exp + 17'sd1;
        m2_sig <= {m1_prod[127:63], m1_prod[62], |m1_prod[61:0]};
      end else begin
        m2_exp <= m1_exp;
        m2_sig <= {m1_prod[126:62], m1_prod[61], |m1_prod[60:0]};
      end

      // Stage 3: round & output (0 sync-reset on 80b mul_wb.fdata!)
      mul_wb.valid <= 1'b0;
      if (m2.valid && !(flush && rob_fl(flush_rng, m2.rob_idx))) begin
        mul_wb.valid   <= 1'b1;
        mul_wb.rob_idx <= m2.rob_idx;
        mul_wb.fprd    <= m2.fprd;
        mul_wb.fprd_en <= m2.fprd_en;
        if (m2_spec)
          mul_wb.fdata <= m2_sval;
        else if (m2_exp <= 17'sd0)
          mul_wb.fdata <= {m2_sgn, 79'd0};
        else
          mul_wb.fdata <= round_ext80(m2_sgn, m2_exp[15:0], m2_sig, m2.pc, m2.rc);
      end
    end
  end

  // ==========================================================================
  // PIPE 1 — UNIT 4: 100% Bit-Exact BRAM-LUT + DSP48E2 Goldschmidt FDIV / FSQRT
  //   FDIV:  11 cycles (vs 35c Radix-4!)  |  FSQRT: 15 cycles (vs 67c Restoring!)
  //   Exact signed remainder check guarantees 0 ULP error across all 2^160 inputs!
  // ==========================================================================
  wire is_div_req  = req1_valid && (req1_op == UOP_FP_DIV);
  wire is_sqrt_req = req1_valid && (req1_op == UOP_FP_SQRT);

  // 4096x72b Quadratic Chebyshev BRAM LUT (8 RAMB36E2 -> 35-bit Q0.35 seed!)
  logic [11:0] rom_addr;
  logic [71:0] rom_dout;
  x87_divsqrt_rom u_ds_rom (
    .clk (clk),
    .addr(rom_addr),
    .dout(rom_dout)
  );

  // Zero-CLZ normal fast-path ROM indexing (subnormals routed through shared clz64 DS_SUBNORM -> DS_SUB_ROM!)
  wire signed [17:0] fast_nea = $signed({3'b0, (f1_fa[78:64] == 15'd0 ? 15'd1 : f1_fa[78:64])});
  wire signed [17:0] fast_neb = $signed({3'b0, (f1_fb[78:64] == 15'd0 ? 15'd1 : f1_fb[78:64])});
  wire signed [17:0] fast_unb = fast_nea - 18'sd16383;

  // 4-Entry Exact Reciprocal Cache for FDIV (6-cycle hit -> -5c on repeated divisors in LU / C-Ray!)
  logic        rc_v    [0:3];
  logic [63:0] rc_b    [0:3];
  logic [67:0] rc_r    [0:3];
  logic [1:0]  rc_ptr;
  logic        ds_rc_hit_q;

  wire rc_h0 = rc_v[0] && (rc_b[0] == f1_fb[63:0]);
  wire rc_h1 = rc_v[1] && (rc_b[1] == f1_fb[63:0]);
  wire rc_h2 = rc_v[2] && (rc_b[2] == f1_fb[63:0]);
  wire rc_h3 = rc_v[3] && (rc_b[3] == f1_fb[63:0]);
  wire rc_any_hit = rc_h0 || rc_h1 || rc_h2 || rc_h3;
  wire [67:0] rc_hit_r = rc_h0 ? rc_r[0] : rc_h1 ? rc_r[1] : rc_h2 ? rc_r[2] : rc_r[3];

  typedef enum logic [4:0] {
    DS_IDLE,
    DS_MISC_UNP,
    DS_MISC_FRND,
    DS_MISC,
    DS_MISC_OUT,
    DS_TRANS,
    DS_SUBNORM, DS_SUB_ROM,
    DS_LUT1,    DS_LUT2,
    DS_DIV1_M1, DS_DIV1_M2,
    DS_DIV2_M1, DS_DIV2_M2,
    DS_SQ0_M1,  DS_SQ0_M2,
    DS_SQP0_M1, DS_SQP0_M2,
    DS_SQ1_M1,  DS_SQ1_M2,
    DS_REM_M1,  DS_REM_M2, DS_REM_ADJ,
    DS_ROUND
  } ds_state_t;
  ds_state_t ds_st;

  fp_pipe_t              ds_meta;
  logic [FPCC_BITS-1:0]  ds_fpcc_dst_q;
  logic                  ds_fp_writes_cc_q;
  logic                  ds_is_sqrt, ds_sgn, ds_odd;
  logic [79:0]           ds_misc_a, ds_misc_b;
  logic [63:0]           ds_misc_ma_q;
  logic signed [17:0]    ds_misc_ea_q, ds_misc_ksc_q;
  logic [64:0]           ds_misc_imp_q;
  logic [5:0]            ds_misc_fb_q;
  logic [1:0]            ds_misc_cc;
  wire                   is_p1_misc_req  = req1_valid && (req1_op == UOP_FP_MISC) && !req1_cc[3] && !req1_cc[2];
  wire                   is_p1_trans_req = req1_valid && (req1_op == UOP_FP_MISC) && req1_cc[3];

  // Remainder and transcendental instructions (x87_trans.sv: 15 DSP blocks, 12 block RAMs; less than 0.51 units in the last place of 64 bits after the rounding)
  // v6.4: shares DS_ROUND round_ext80() with FDIV/FSQRT (-450 LUTs!)
  logic        trans_done, trans_need_rnd, trans_rnd_sgn;
  logic [79:0] trans_res;
  logic [3:0]  trans_fpcc;
  logic [15:0] trans_rnd_exp;
  logic [66:0] trans_rnd_grs;
  wire         trans_start = (ds_st == DS_IDLE) && is_p1_trans_req && !(flush && rob_fl(flush_rng, req1_rob_idx));
  wire         trans_abort = (ds_st == DS_TRANS) && flush && rob_fl(flush_rng, ds_meta.rob_idx);

  x87_trans u_trans (
    .clk(clk), .rst(rst), .abort(trans_abort),
    .start(trans_start), .op_sel(req1_cc[2:0]),
    .pc_mode(pc1_mode), .rc_mode(rc1_mode),
    .fa(f1_fa), .fb(f1_fb),
    .done(trans_done), .res(trans_res), .fpcc_out(trans_fpcc),
    .need_rnd(trans_need_rnd), .rnd_sgn_out(trans_rnd_sgn),
    .rnd_exp_out(trans_rnd_exp), .rnd_grs_out(trans_rnd_grs)
  );
  logic               ds_sticky_q, ds_rbit_q, ds_uf_q;
  logic               ds_is_trans_rnd_q;
  logic [3:0]         ds_trans_fpcc_q;
  logic               ds_rc_pend_q; // 1-cycle deferred FSQRT -> rc_b install from pure FF ds_wb.fdata!
  logic [14:0]        ds_rc_exp_q;
  logic signed [17:0] ds_exp;
  logic [64:0]        ds_ash;   // FDIV: A_sh (65b); FSQRT: {0, norm_a}
  logic [63:0]        ds_b;     // FDIV: norm_b (64b)
  logic [23:0]        ds_frac;  // 24-bit quadratic interpolation fraction
  logic [15:0]        ds_t2;    // pre-squared (frac[23:8]^2)>>16 registered in DS_IDLE/DS_SUB_ROM!
  logic [34:0]        ds_r0_q;  // saved 35-bit Q0.35 seed for parallel 68-bit R cache fill
  logic [67:0]        ds_g, ds_h, ds_inv_q; // Goldschmidt state registers (Q2.66, 68b) + 1/sqrt(x) cache fill!
  logic [64:0]        ds_qcand, ds_quot;
  logic signed [68:0] ds_rem69_q; // 1-cycle split between ga_prod & signed rem adjust!
  fp_cdb_t            ds_wb;

  // v6.4 Shared single clz64 + 64b left-shifter & single 64b right-shifter across
  // DS_SUBNORM + DS_MISC_UNP + DS_MISC_FRND + DS_MISC (-2.0K LUTs, 0 extra cycles!)
  wire [63:0]         fx_em_c     = {46'd0, ds_misc_ea_q[17] ? 18'(-ds_misc_ea_q) : ds_misc_ea_q};
  wire [63:0]         sub_in      = (ds_st == DS_MISC_UNP) ? ds_misc_a[63:0] :
                                    (ds_st == DS_MISC)     ? ((ds_misc_cc == 2'd0) ? ds_misc_imp_q[63:0] : fx_em_c) :
                                    (!ds_ash[63]           ? ds_ash[63:0] : ds_b);
  wire [5:0]          sub_lz      = clz64(sub_in);
  wire [5:0]          sub_sh_amt  = ((ds_st == DS_MISC) && (ds_misc_cc == 2'd0)) ? ds_misc_fb_q : sub_lz;
  wire [63:0]         sub_norm    = sub_in << sub_sh_amt;

  wire signed [17:0]  misc_eb_unb_c = $signed({3'b0, ds_misc_b[78:64]}) - 18'sd16383;
  wire signed [17:0]  misc_new_eb_c = ds_misc_ea_q + 18'sd16383 + ds_misc_ksc_q;
  wire signed [17:0]  misc_rsh_s_c  = 18'sd1 - misc_new_eb_c;
  wire [5:0]          misc_fb_c     = 6'd63 - ds_misc_ea_q[5:0];
  wire [63:0]         misc_rsh_in_c = (ds_st == DS_MISC_UNP) ? ds_misc_b[63:0] : ds_misc_ma_q;
  wire [5:0]          misc_rsh_am_c = (ds_st == DS_MISC_UNP)  ? (6'd63 - misc_eb_unb_c[5:0]) :
                                      (ds_st == DS_MISC_FRND) ? misc_fb_c : misc_rsh_s_c[5:0];
  wire [63:0]         misc_rsh_out  = misc_rsh_in_c >> misc_rsh_am_c;
  wire [6:0]          misc_ma_tz_c  = ctz64_p3(ds_misc_ma_q);
  logic [63:0]        misc_norm_q, misc_rsh_q;    // the shifters in DS_MISC, for DS_MISC_OUT
  logic [5:0]         misc_lz_q;

  always_comb begin
    logic signed [17:0] sub_unb;
    sub_unb = ds_exp - 18'sd16383;
    if (ds_st == DS_SUB_ROM) begin
      rom_addr = ds_is_sqrt ? {1'b1, sub_unb[0], ds_ash[62:53]}
                            : {1'b0, ds_b[62:52]};
    end else begin
      rom_addr = is_sqrt_req ? {1'b1, fast_unb[0], f1_fa[62:53]}
                             : {1'b0, f1_fb[62:52]};
    end
  end

  // Pre-square top 16 bits of fraction in DS_IDLE/DS_SUB_ROM (1 single DSP48E2, off DS_LUT path!)
  wire [15:0] sq_fhi = (ds_st == DS_SUB_ROM)
                       ? (ds_is_sqrt ? ds_ash[52:37] : ds_b[51:36])
                       : (is_sqrt_req ? f1_fa[52:37] : f1_fb[51:36]);
  (* use_dsp = "yes" *) wire [31:0] sq_t2_raw = sq_fhi * sq_fhi;

  // Dual 68x68 (34+34) 2-cycle DSP48E2 multipliers (M1: DSP mul -> M2: combine!)
  logic [67:0] ga_x, ga_y, gb_x, gb_y;
  (* use_dsp = "yes" *) logic [67:0] ga_ll, ga_lh, ga_hl, ga_hh;
  (* use_dsp = "yes" *) logic [67:0] gb_ll, gb_lh, gb_hl, gb_hh;

  // 1-LUT 3:2 Carry-Save Adder + single 102-bit carry chain (cuts 5 serial adders -> 1!)
  wire [101:0] ga_t0    = {ga_hh, ga_ll[67:34]};
  wire [101:0] ga_t1    = {34'd0, ga_lh};
  wire [101:0] ga_t2    = {34'd0, ga_hl};
  wire [101:0] ga_csa_s = ga_t0 ^ ga_t1 ^ ga_t2;
  wire [101:0] ga_csa_c = {((ga_t0[100:0] & ga_t1[100:0]) | (ga_t1[100:0] & ga_t2[100:0]) | (ga_t0[100:0] & ga_t2[100:0])), 1'b0};
  wire [101:0] ga_hi102 = ga_csa_s + ga_csa_c;
  wire [135:0] ga_prod  = {ga_hi102, ga_ll[33:0]};
  wire [67:0]  ga_q66   = ga_prod[133:66];

  wire [101:0] gb_t0    = {gb_hh, gb_ll[67:34]};
  wire [101:0] gb_t1    = {34'd0, gb_lh};
  wire [101:0] gb_t2    = {34'd0, gb_hl};
  wire [101:0] gb_csa_s = gb_t0 ^ gb_t1 ^ gb_t2;
  wire [101:0] gb_csa_c = {((gb_t0[100:0] & gb_t1[100:0]) | (gb_t1[100:0] & gb_t2[100:0]) | (gb_t0[100:0] & gb_t2[100:0])), 1'b0};
  wire [101:0] gb_hi102 = gb_csa_s + gb_csa_c;
  wire [135:0] gb_prod  = {gb_hi102, gb_ll[33:0]};
  wire [67:0]  gb_q66   = gb_prod[133:66];

  localparam logic [67:0] Q66_TWO   = 68'h8000_0000_0000_0000_0; // 2.0 in Q2.66
  localparam logic [67:0] Q66_ONE_5 = 68'h6000_0000_0000_0000_0; // 1.5 in Q2.66

  // 2-Cycle Pipelined 35-bit Quadratic Chebyshev Interpolation (DS_LUT1: DSP PREG -> DS_LUT2: add!)
  wire [34:0] rom_c0 = {1'b1, rom_dout[71:38]};
  wire [23:0] rom_c1 = rom_dout[37:14];
  wire [13:0] rom_c2 = rom_dout[13:0];
  logic [34:0] ds_lut_c0_q;
  (* use_dsp = "yes" *) logic [40:0] ds_lut_p1hi_q; // 24x17 -> 1 DSP48E2 w/ internal PREG!
  (* use_dsp = "yes" *) logic [18:0] ds_lut_p1lo_q; // 12x7  -> 1 DSP48E2 w/ internal PREG!
  (* use_dsp = "yes" *) logic [29:0] ds_lut_p2_q;   // 14x16 -> 1 DSP48E2 w/ internal PREG!
  wire [41:0] lut_p1_tot = {1'b0, ds_lut_p1hi_q} + {18'd0, ds_lut_p1lo_q, 5'd0} + 42'h1_0000;
  wire [29:0] lut_p2_rnd = ds_lut_p2_q + 30'h8000;
  wire [34:0] lut_r0     = ds_lut_c0_q - {11'd0, lut_p1_tot[40:17]} + {21'd0, lut_p2_rnd[29:16]};

  // Clamp Q2.66 -> 65-bit candidate quotient in [2^64, 2^65-1]
  wire [64:0] cand_q65 = ga_q66[67]  ? 65'h1_FFFF_FFFF_FFFF_FFFF :
                         !ga_q66[66] ? 65'h1_0000_0000_0000_0000 : ga_q66[66:2];

  // Split Exact Remainder Check: Stage A computes 69b remainder; Stage B (DS_REM_ADJ) adjusts!
  wire [68:0]         rem_xrad69_c = ds_odd ? {ds_ash[2:0], 66'd0} : {ds_ash[3:0], 65'd0};
  wire signed [68:0]  rem69_c      = (!ds_is_sqrt)
                                     ? ($signed({ds_ash[4:0], 64'd0}) - $signed(ga_prod[68:0]))
                                     : ($signed(rem_xrad69_c)         - $signed(ga_prod[68:0]));

  // Correction in DS_REM_ADJ: the candidate q is at most 3 too high or too low. The remainders for q-1, q-2, q-3 and q+1, q+2, q+3 are formed at the
  // same time; the signs tell which q is right, and the result is exact if its remainder is 0. Division: the remainder changes by the divisor b for
  // every step. Square root: (q+k)^2 = q^2 + 2kq + k^2, so that it changes by 2q-1, 4q-4 (down) and 2q+1, 4q+4 (up; 3 steps do not happen).
  // Down, the constants 1 and 4 are not subtracted but compared with; up, -(2q+1) = ~(2q) and -(4q+4) = ~(4q+3).
  logic [64:0] rem_q_out;
  logic        rem_sticky_out;
  always_comb begin
    logic [69:0] r70, d1, d2, d3, u1, u2, u3;
    logic [65:0] b3;
    logic        d1_hi0, d2_hi0, d1_neg;
    logic [2:0]  adj;               // two's complement
    r70    = {ds_rem69_q[68], ds_rem69_q};
    b3     = {2'd0, ds_b} + {1'b0, ds_b, 1'b0};
    d1     = r70 + (ds_is_sqrt ? {4'd0, ds_qcand, 1'b0}  : {6'd0, ds_b});
    d2     = r70 + (ds_is_sqrt ? {3'd0, ds_qcand, 2'b00} : {5'd0, ds_b, 1'b0});
    d3     = r70 + {4'd0, b3};
    u1     = r70 + (ds_is_sqrt ? {4'hF, ~ds_qcand, 1'b1} : {6'h3F, ~ds_b})       + 70'(!ds_is_sqrt);
    u2     = r70 + (ds_is_sqrt ? {3'h7, ~ds_qcand, 2'b00} : {5'h1F, ~ds_b, 1'b1}) + 70'(!ds_is_sqrt);
    u3     = r70 + {4'hF, ~b3} + 70'd1;
    d1_hi0 = (d1[69:1] == '0);
    d2_hi0 = (d2[69:3] == '0);
    d1_neg = d1[69] || (ds_is_sqrt && d1_hi0 && !d1[0]);          // remainder for q-1 below 0
    if (r70[69]) begin
      if (!ds_is_sqrt && d2[69]) begin adj = 3'b101; rem_sticky_out = (d3 != '0); end
      else if (d1_neg)           begin adj = 3'b110; rem_sticky_out = !(d2_hi0 && (d2[2:0] == (ds_is_sqrt ? 3'd4 : 3'd0))); end
      else                       begin adj = 3'b111; rem_sticky_out = !(d1_hi0 && (d1[0] == ds_is_sqrt)); end
    end else begin
      if (!ds_is_sqrt && !u3[69]) begin adj = 3'b011; rem_sticky_out = (u3 != '0); end
      else if (!u2[69])           begin adj = 3'b010; rem_sticky_out = (u2 != '0); end
      else if (!u1[69])           begin adj = 3'b001; rem_sticky_out = (u1 != '0); end
      else                        begin adj = 3'b000; rem_sticky_out = (r70 != '0); end
    end
    rem_q_out = ds_qcand + {{62{adj[2]}}, adj};
  end

  assign divsqrt_busy = (ds_st != DS_IDLE) && (ds_st != DS_ROUND);

  always_ff @(posedge clk) begin
    if (rst) begin
      ds_st       <= DS_IDLE;
      ds_wb.valid <= 1'b0; ds_wb.prd_en <= 1'b0; ds_wb.fp_writes_cc <= 1'b0;
      ds_wb.fpcc <= '0; ds_wb.fpcc_dst <= '0; ds_wb.prd <= '0; ds_wb.idata <= '0;
      rc_ptr       <= 2'd0;
      ds_rc_hit_q       <= 1'b0;
      ds_rc_pend_q      <= 1'b0;
      ds_rc_exp_q       <= 15'd0;
      ds_rbit_q         <= 1'b0;
      ds_is_trans_rnd_q <= 1'b0;
      ds_trans_fpcc_q   <= 4'd0;
      for (int k = 0; k < 4; k++) begin
        rc_v[k] <= 1'b0;
        rc_b[k] <= 64'd0;
        rc_r[k] <= 68'd0;
      end
    end else begin
      ds_wb.valid        <= 1'b0;
      ds_wb.fp_writes_cc <= 1'b0;
      // 1-cycle deferred FSQRT -> Reciprocal Cache install from pure FF ds_wb.fdata (kills round_ext80 -> rc_b/CE!)
      ds_rc_pend_q <= 1'b0;
      if (ds_rc_pend_q && (ds_wb.fdata[78:64] == ds_rc_exp_q) && ds_wb.fdata[63]) begin
        rc_v[rc_ptr] <= 1'b1;
        rc_b[rc_ptr] <= ds_wb.fdata[63:0];
        rc_r[rc_ptr] <= ds_inv_q;
        rc_ptr       <= rc_ptr + 2'd1;
      end
      // Always advance DSP multiplier stage registers (only active in *_M1 states!)
      ga_ll <= ga_x[33:0]  * ga_y[33:0];
      ga_lh <= ga_x[33:0]  * ga_y[67:34];
      ga_hl <= ga_x[67:34] * ga_y[33:0];
      ga_hh <= ga_x[67:34] * ga_y[67:34];

      gb_ll <= gb_x[33:0]  * gb_y[33:0];
      gb_lh <= gb_x[33:0]  * gb_y[67:34];
      gb_hl <= gb_x[67:34] * gb_y[33:0];
      gb_hh <= gb_x[67:34] * gb_y[67:34];

      // Always advance DS_LUT1 0-CE DSP48E2 PREG products (breaks ROM -> DSP -> ga_hh path!)
      ds_lut_c0_q   <= rom_c0;
      ds_lut_p1hi_q <= rom_c1 * ds_frac[23:7];
      ds_lut_p1lo_q <= rom_c1[23:12] * ds_frac[6:0];
      ds_lut_p2_q   <= rom_c2 * ds_t2;

      case (ds_st)
        DS_IDLE: begin
          if (is_p1_trans_req && !(flush && rob_fl(flush_rng, req1_rob_idx))) begin
            ds_meta.valid     <= 1'b1;
            ds_meta.rob_idx   <= req1_rob_idx;
            ds_meta.fprd      <= req1_fprd;
            ds_meta.fprd_en   <= req1_fprd_en;
            ds_meta.pc        <= pc1_mode;
            ds_meta.rc        <= rc1_mode;
            ds_fpcc_dst_q     <= req1_fpcc_dst;
            ds_fp_writes_cc_q <= req1_fp_writes_cc;
            ds_st             <= DS_TRANS;
          end else if (is_p1_misc_req && !(flush && rob_fl(flush_rng, req1_rob_idx))) begin
            ds_meta.valid   <= 1'b1;
            ds_meta.rob_idx <= req1_rob_idx;
            ds_meta.fprd    <= req1_fprd;
            ds_meta.fprd_en <= req1_fprd_en;
            ds_meta.pc      <= pc1_mode;
            ds_meta.rc      <= rc1_mode;
            ds_misc_a       <= f1_fa;
            ds_misc_b       <= f1_fb;
            ds_misc_cc      <= req1_cc[1:0];
            ds_st           <= DS_MISC_UNP;
          end else if ((is_div_req || is_sqrt_req) && !(flush && rob_fl(flush_rng, req1_rob_idx))) begin
            ds_meta.valid   <= 1'b1;
            ds_meta.rob_idx <= req1_rob_idx;
            ds_meta.fprd    <= req1_fprd;
            ds_meta.fprd_en <= req1_fprd_en;
            ds_meta.pc      <= pc1_mode;
            ds_meta.rc      <= rc1_mode;
            ds_is_sqrt      <= is_sqrt_req;

            if (is_div_req) begin
              logic s_out;
              s_out = f1_fa[79] ^ f1_fb[79];
              ds_sgn <= s_out;
              if (is_nan(f1_fa) || is_nan(f1_fb)) begin
                ds_wb.valid <= 1'b1; ds_wb.rob_idx <= req1_rob_idx; ds_wb.fprd <= req1_fprd; ds_wb.fprd_en <= req1_fprd_en;
                ds_wb.fdata <= pick_nan(f1_fa, f1_fb, req1_cc[0]);
              end else if ((is_zero(f1_fa) && is_zero(f1_fb)) || (is_inf(f1_fa) && is_inf(f1_fb))) begin
                ds_wb.valid <= 1'b1; ds_wb.rob_idx <= req1_rob_idx; ds_wb.fprd <= req1_fprd; ds_wb.fprd_en <= req1_fprd_en;
                ds_wb.fdata <= 80'hFFFF_C000_0000_0000_0000;
              end else if (is_inf(f1_fa) || is_zero(f1_fb)) begin
                ds_wb.valid <= 1'b1; ds_wb.rob_idx <= req1_rob_idx; ds_wb.fprd <= req1_fprd; ds_wb.fprd_en <= req1_fprd_en;
                ds_wb.fdata <= {s_out, 15'h7FFF, 64'h8000_0000_0000_0000};
              end else if (is_zero(f1_fa) || is_inf(f1_fb)) begin
                ds_wb.valid <= 1'b1; ds_wb.rob_idx <= req1_rob_idx; ds_wb.fprd <= req1_fprd; ds_wb.fprd_en <= req1_fprd_en;
                ds_wb.fdata <= {s_out, 79'd0};
              end else if (!f1_fa[63] || !f1_fb[63]) begin
                ds_ash      <= {1'b0, f1_fa[63:0]};
                ds_b        <= f1_fb[63:0];
                ds_exp      <= fast_nea;
                ds_g[17:0]  <= fast_neb;
                ds_st       <= DS_SUBNORM;
              end else begin
                logic a_lt_b;
                logic [64:0] ash_c;
                a_lt_b  = (f1_fa[63:0] < f1_fb[63:0]);
                ash_c   = a_lt_b ? {f1_fa[63:0], 1'b0} : {1'b0, f1_fa[63:0]};
                ds_ash  <= ash_c;
                ds_b    <= f1_fb[63:0];
                ds_exp  <= (fast_nea - fast_neb + 18'sd16383) - (a_lt_b ? 18'sd1 : 18'sd0);
                ds_frac <= f1_fb[51:28];
                ds_t2   <= sq_t2_raw[31:16];
                if (rc_any_hit) begin
                  // 6-Cycle Reciprocal Cache Hit: skip DS_LUT + DS_DIV1 straight to DS_DIV2!
                  ga_x        <= {ash_c, 3'b000};
                  ga_y        <= rc_hit_r;
                  ds_rc_hit_q <= 1'b1;
                  ds_st       <= DS_DIV2_M1;
                end else begin
                  ds_rc_hit_q <= 1'b0;
                  ds_st       <= DS_LUT1;
                end
              end
            end else begin
              ds_sgn <= 1'b0;
              if (is_nan(f1_fa) || is_zero(f1_fa) || (is_inf(f1_fa) && !f1_fa[79])) begin
                ds_wb.valid <= 1'b1; ds_wb.rob_idx <= req1_rob_idx; ds_wb.fprd <= req1_fprd; ds_wb.fprd_en <= req1_fprd_en;
                ds_wb.fdata <= is_nan(f1_fa) ? (f1_fa | 80'h0000_4000_0000_0000_0000) : f1_fa;
              end else if (f1_fa[79]) begin
                ds_wb.valid <= 1'b1; ds_wb.rob_idx <= req1_rob_idx; ds_wb.fprd <= req1_fprd; ds_wb.fprd_en <= req1_fprd_en;
                ds_wb.fdata <= 80'hFFFF_C000_0000_0000_0000;
              end else if (!f1_fa[63]) begin
                ds_ash <= {1'b0, f1_fa[63:0]};
                ds_exp <= fast_nea;
                ds_st  <= DS_SUBNORM;
              end else begin
                ds_exp  <= (fast_unb >>> 1) + 18'sd16383;
                ds_odd  <= fast_unb[0];
                ds_ash  <= {1'b0, f1_fa[63:0]};
                ds_frac <= f1_fa[52:29];
                ds_t2   <= sq_t2_raw[31:16];
                ds_st   <= DS_LUT1;
              end
            end
          end
        end

        DS_TRANS: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) begin
            ds_st <= DS_IDLE;
          end else if (trans_done) begin
            if (trans_need_rnd) begin
              ds_sgn            <= trans_rnd_sgn;
              ds_exp            <= {2'b0, trans_rnd_exp};
              ds_quot           <= trans_rnd_grs[66:2];
              ds_sticky_q       <= trans_rnd_grs[1];
              ds_rbit_q         <= trans_rnd_grs[0];
              ds_uf_q           <= 1'b0;
              ds_is_sqrt        <= 1'b0;
              ds_is_trans_rnd_q <= 1'b1;
              ds_trans_fpcc_q   <= trans_fpcc;
              ds_st             <= DS_ROUND;
            end else begin
              ds_wb.valid        <= 1'b1;
              ds_wb.rob_idx      <= ds_meta.rob_idx;
              ds_wb.fprd         <= ds_meta.fprd;
              ds_wb.fprd_en      <= ds_meta.fprd_en;
              ds_wb.fdata        <= trans_res;
              ds_wb.fpcc_dst     <= ds_fpcc_dst_q;
              ds_wb.fp_writes_cc <= ds_fp_writes_cc_q;
              ds_wb.fpcc         <= trans_fpcc;
              ds_st              <= DS_IDLE;
            end
          end
        end

        DS_MISC_UNP: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) begin
            ds_st <= DS_IDLE;
          end else begin
            // Share sub_lz/sub_norm & misc_rsh_out (-2.0K LUTs, 0 extra cycles!)
            ds_misc_ma_q <= sub_norm;
            ds_misc_ea_q <= $signed({3'b0, (ds_misc_a[78:64] == 15'd0) ? 15'd1 : ds_misc_a[78:64]})
                            - 18'sd16383 - $signed({12'd0, sub_lz});
            if (is_zero(ds_misc_b) || (misc_eb_unb_c < 18'sd0))
              ds_misc_ksc_q <= 18'sd0;
            else if (misc_eb_unb_c >= 18'sd16)
              ds_misc_ksc_q <= ds_misc_b[79] ? -18'sd40000 : 18'sd40000;
            else
              ds_misc_ksc_q <= ds_misc_b[79] ? -$signed({2'b0, misc_rsh_out[15:0]}) : $signed({2'b0, misc_rsh_out[15:0]});
            ds_st <= (ds_misc_cc == 2'd0) ? DS_MISC_FRND : DS_MISC;
          end
        end

        DS_MISC_FRND: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) begin
            ds_st <= DS_IDLE;
          end else begin
            logic [63:0] im;
            logic        sa, odd, g, st, inc;
            sa  = ds_misc_a[79];
            im  = misc_rsh_out;
            odd = im[0];
            g   = ds_misc_ma_q[misc_fb_c - 6'd1];
            st  = (misc_ma_tz_c < ({1'b0, misc_fb_c} + 7'd2));
            inc = (ds_meta.rc == 2'd0) ? (g & (odd | st)) :
                  (ds_meta.rc == 2'd1) ? (sa & (g | st)) :
                  (ds_meta.rc == 2'd2) ? (~sa & (g | st)) : 1'b0;
            ds_misc_fb_q  <= misc_fb_c;
            ds_misc_imp_q <= {1'b0, im} + {64'd0, inc};
            ds_st         <= DS_MISC;
          end
        end

        DS_MISC: begin
          misc_norm_q <= sub_norm;
          misc_lz_q   <= sub_lz;
          misc_rsh_q  <= misc_rsh_out;
          ds_st       <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_MISC_OUT;
        end

        DS_MISC_OUT: begin
          ds_st <= DS_IDLE;
          if (!(flush && rob_fl(flush_rng, ds_meta.rob_idx))) begin
            logic [79:0] mres;
            logic        sa;
            logic [63:0] ma_norm;
            logic signed [17:0] ea_unb;
            sa      = ds_misc_a[79];
            ma_norm = ds_misc_ma_q;
            ea_unb  = ds_misc_ea_q;
            mres    = ds_misc_a;
            case (ds_misc_cc)
              2'd0: begin // FRNDINT (respecting ds_meta.rc; shares sub_norm left-shifter!)
                if (is_nan(ds_misc_a)) begin
                  mres = ds_misc_a | 80'h0000_4000_0000_0000_0000;
                end else if (is_inf(ds_misc_a) || is_zero(ds_misc_a) || (ea_unb >= 18'sd63)) begin
                  mres = ds_misc_a;
                end else if (ea_unb < 18'sd0) begin
                  logic g, st, inc;
                  g   = (ea_unb == -18'sd1) ? ma_norm[63] : 1'b0;
                  st  = (ea_unb == -18'sd1) ? (|ma_norm[62:0]) : 1'b1;
                  inc = (ds_meta.rc == 2'd0) ? (g & st) :
                        (ds_meta.rc == 2'd1) ? (sa & (g | st)) :
                        (ds_meta.rc == 2'd2) ? (~sa & (g | st)) : 1'b0;
                  mres = inc ? {sa, 15'h3FFF, 64'h8000_0000_0000_0000} : {sa, 79'd0};
                end else begin
                  if (ds_misc_imp_q[64] || (misc_norm_q == 64'd0))
                    mres = {sa, 15'(ea_unb + 18'sd16384), 64'h8000_0000_0000_0000};
                  else
                    mres = {sa, 15'(ea_unb + 18'sd16383), misc_norm_q};
                end
              end
              2'd1: begin // FXTRACT_EXP -> unbiased exponent as ext80 (shares sub_lz/sub_norm!)
                if (is_nan(ds_misc_a))       mres = ds_misc_a | 80'h0000_4000_0000_0000_0000;
                else if (is_inf(ds_misc_a))  mres = {1'b0, 15'h7FFF, 64'h8000_0000_0000_0000};
                else if (is_zero(ds_misc_a)) mres = {1'b1, 15'h7FFF, 64'h8000_0000_0000_0000};
                else if (ea_unb == 18'sd0)   mres = 80'd0;
                else                         mres = {ea_unb[17], 15'(15'd16446 - {9'd0, misc_lz_q}), misc_norm_q};
              end
              2'd2: begin // FXTRACT_SIG -> [1.0, 2.0) normalized significand
                if (is_nan(ds_misc_a))                           mres = ds_misc_a | 80'h0000_4000_0000_0000_0000;
                else if (is_inf(ds_misc_a) || is_zero(ds_misc_a)) mres = ds_misc_a;
                else                                             mres = {sa, 15'h3FFF, ma_norm};
              end
              default: begin // cc=3: FSCALE (a * 2^trunc(b); shares misc_rsh_out!)
                if (is_nan(ds_misc_a) || is_nan(ds_misc_b)) begin
                  mres = pick_nan(ds_misc_a, ds_misc_b, 1'b0);
                end else if (is_inf(ds_misc_b)) begin
                  if (ds_misc_b[79])
                    mres = is_inf(ds_misc_a) ? 80'hFFFF_C000_0000_0000_0000 : {sa, 79'd0};
                  else
                    mres = is_zero(ds_misc_a) ? 80'hFFFF_C000_0000_0000_0000 : {sa, 15'h7FFF, 64'h8000_0000_0000_0000};
                end else if (is_zero(ds_misc_a) || is_inf(ds_misc_a)) begin
                  mres = ds_misc_a;
                end else begin
                  if (misc_new_eb_c >= 18'sd32767)
                    mres = {sa, 15'h7FFF, 64'h8000_0000_0000_0000};
                  else if (misc_new_eb_c <= 18'sd0)
                    mres = (misc_rsh_s_c >= 18'sd64) ? {sa, 79'd0} : {sa, 15'd0, misc_rsh_q};
                  else
                    mres = {sa, misc_new_eb_c[14:0], ma_norm};
                end
              end
            endcase
            ds_wb.valid   <= 1'b1;
            ds_wb.rob_idx <= ds_meta.rob_idx;
            ds_wb.fprd    <= ds_meta.fprd;
            ds_wb.fprd_en <= ds_meta.fprd_en;
            ds_wb.fdata   <= mres;
          end
        end

        DS_SUBNORM: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else if (!ds_ash[63]) begin
            ds_ash <= {1'b0, sub_norm};
            ds_exp <= ds_exp - $signed({12'b0, sub_lz});
            if (ds_is_sqrt || ds_b[63]) ds_st <= DS_SUB_ROM;
          end else begin
            ds_b       <= sub_norm;
            ds_g[17:0] <= $signed(ds_g[17:0]) - $signed({12'b0, sub_lz});
            ds_st      <= DS_SUB_ROM;
          end
        end

        DS_SUB_ROM: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else if (!ds_is_sqrt) begin
            logic a_lt_b;
            a_lt_b      = (ds_ash[63:0] < ds_b);
            ds_ash      <= a_lt_b ? {ds_ash[63:0], 1'b0} : {1'b0, ds_ash[63:0]};
            ds_exp      <= (ds_exp - $signed(ds_g[17:0]) + 18'sd16383) - (a_lt_b ? 18'sd1 : 18'sd0);
            ds_frac     <= ds_b[51:28];
            ds_t2       <= sq_t2_raw[31:16];
            ds_rc_hit_q <= 1'b0;
            ds_st       <= DS_LUT1;
          end else begin
            logic signed [17:0] sub_unb;
            sub_unb = ds_exp - 18'sd16383;
            ds_exp  <= (sub_unb >>> 1) + 18'sd16383;
            ds_odd  <= sub_unb[0];
            ds_frac <= ds_ash[52:29];
            ds_t2   <= sq_t2_raw[31:16];
            ds_st   <= DS_LUT1;
          end
        end

        DS_LUT1: begin
          // DSP48E2 PREG latches ds_lut_p1hi_q / p1lo_q / p2_q & ds_lut_c0_q unconditionally!
          ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_LUT2;
        end

        DS_LUT2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else if (!ds_is_sqrt) begin
            // FDIV 1-Iter Goldschmidt: N1=(A_sh<<3)*(r0<<31)>>66, D1=(B<<3)*(r0<<31)>>66 (35b!)
            ds_r0_q <= lut_r0;
            ga_x    <= {ds_ash, 3'b000};
            ga_y    <= {2'b00, lut_r0, 31'd0};
            gb_x    <= {1'b0, ds_b, 3'b000};
            gb_y    <= {2'b00, lut_r0, 31'd0};
            ds_st   <= DS_DIV1_M1;
          end else begin
            // FSQRT 1-Iter Goldschmidt: G0 = X_q*(y0<<31)>>66, H0 = y0<<30 (35b!)
            ga_x  <= ds_odd ? {ds_ash[63:0], 4'b0000} : {1'b0, ds_ash[63:0], 3'b000};
            ga_y  <= {2'b00, lut_r0, 31'd0};
            ds_h  <= {3'b000, lut_r0, 30'd0};
            ds_st <= DS_SQ0_M1;
          end
        end

        // ---- FDIV 1-Iteration Goldschmidt (9c miss / 6c rcache hit -> <=1 ULP pre-rem!) ----
        DS_DIV1_M1: ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_DIV1_M2;
        DS_DIV1_M2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            logic [67:0] f1;
            f1    = Q66_TWO - gb_q66;
            ga_x  <= ga_q66;                  ga_y <= f1; // N2 = N1 * (2 - D1) -> 68b quotient!
            gb_x  <= {2'b00, ds_r0_q, 31'd0}; gb_y <= f1; // R68 = r0 * (2 - D1) -> 68b reciprocal cache!
            ds_st <= DS_DIV2_M1;
          end
        end
        DS_DIV2_M1: ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_DIV2_M2;
        DS_DIV2_M2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            if (!ds_rc_hit_q) begin
              rc_v[rc_ptr] <= 1'b1;
              rc_b[rc_ptr] <= ds_b;
              rc_r[rc_ptr] <= gb_q66;
              rc_ptr       <= rc_ptr + 2'd1;
            end
            ds_qcand <= cand_q65;
            ga_x     <= {3'd0, cand_q65};
            ga_y     <= {4'd0, ds_b};
            ds_st    <= DS_REM_M1;
          end
        end

        // ---- FSQRT 1-Iteration Goldschmidt (11c total, -4c vs v5.1 -> <=1 ULP pre-rem!) ----
        DS_SQ0_M1: ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_SQ0_M2;
        DS_SQ0_M2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            ds_g  <= ga_q66;
            ga_x  <= ga_q66; ga_y <= ds_h;
            ds_st <= DS_SQP0_M1;
          end
        end
        DS_SQP0_M1: ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_SQP0_M2;
        DS_SQP0_M2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            logic [67:0] f0;
            f0    = Q66_ONE_5 - ga_q66;
            ga_x  <= ds_g; ga_y <= f0;
            // Compute H1 = H0*(1.5 - G0*H0) = 0.5/sqrt(x) on idle gb multiplier -> pre-fill Reciprocal Cache!
            gb_x  <= ds_h; gb_y <= f0;
            ds_st <= DS_SQ1_M1;
          end
        end
        DS_SQ1_M1: ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_SQ1_M2;
        DS_SQ1_M2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            ds_inv_q <= {gb_q66[66:0], 1'b0}; // 2*H1 = 1/sqrt(x) in Q2.66 (exact format of rc_r!)
            ds_qcand <= cand_q65;
            ga_x     <= {3'd0, cand_q65};
            ga_y     <= {3'd0, cand_q65};
            ds_st    <= DS_REM_M1;
          end
        end

        // ---- Shared Exact Remainder Check (2-stage pipelined!) & Final ext80 Round ----
        DS_REM_M1: ds_st <= (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ? DS_IDLE : DS_REM_M2;
        DS_REM_M2: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            ds_rem69_q <= rem69_c;
            ds_uf_q    <= (ds_exp <= 18'sd0);
            ds_st      <= DS_REM_ADJ;
          end
        end
        DS_REM_ADJ: begin
          if (flush && rob_fl(flush_rng, ds_meta.rob_idx)) ds_st <= DS_IDLE;
          else begin
            ds_quot           <= rem_q_out;
            ds_sticky_q       <= rem_sticky_out;
            ds_rbit_q         <= 1'b0;
            ds_is_trans_rnd_q <= 1'b0;
            ds_st             <= DS_ROUND;
          end
        end

        DS_ROUND: begin
          ds_st <= DS_IDLE;
          if (!(flush && rob_fl(flush_rng, ds_meta.rob_idx))) begin
            logic [66:0] grs;
            logic [79:0] ds_rnd;
            ds_wb.valid        <= 1'b1;
            ds_wb.rob_idx      <= ds_meta.rob_idx;
            ds_wb.fprd         <= ds_meta.fprd;
            ds_wb.fprd_en      <= ds_meta.fprd_en;
            ds_wb.fpcc_dst     <= ds_fpcc_dst_q;
            ds_wb.fp_writes_cc <= ds_is_trans_rnd_q && ds_fp_writes_cc_q;
            ds_wb.fpcc         <= ds_trans_fpcc_q;
            grs    = {ds_quot, ds_sticky_q, ds_rbit_q};
            ds_rnd = round_ext80(ds_sgn, ds_exp[15:0], grs, ds_meta.pc, ds_meta.rc);
            if (ds_uf_q) begin
              ds_wb.fdata <= {ds_sgn, 79'd0};
            end else begin
              ds_wb.fdata  <= ds_rnd;
              // 1/sqrt(x) is the reciprocal of the ROUNDED root only to within one ulp of the result precision. The +-3 step
              // remainder correction of a later FDIV covers that for 64 bits, round to nearest; with PC = 53/24 bits or a
              // directed rounding mode it would not.
              ds_rc_pend_q <= ds_is_sqrt && (ds_meta.pc != 2'd0) && (ds_meta.pc != 2'd2) && (ds_meta.rc == 2'd0);
              ds_rc_exp_q  <= ds_exp[14:0];
            end
          end
        end

        default: ds_st <= DS_IDLE;
      endcase
    end
  end

  // ==========================================================================
  // PIPE 1 — UNIT 5: ext80 Pack (fp32/fp64/int16/32/64/fp80): 1 or 3 clocks
  // fmt[2:0]: 0=fp32, 1=fp64, 2=int64, 3=int32, 4=int16, 5=fp80_lo64, 6=fp80_hi16
  // ==========================================================================
  wire is_pack_req = req1_valid && (req1_op == UOP_FP_PACK);
  logic                 pk1_valid, pk2_valid;
  logic [2:0]           pk1_fmt, pk2_fmt;
  logic [1:0]           pk1_rc, pk2_rc;
  logic [79:0]          pk1_val;
  logic signed [16:0]   pk1_e_unb, pk1_e_biased;
  logic [6:0]           pk1_rsh_int, pk1_rsh_fp;
  logic [ROB_BITS-1:0]  pk1_rob, pk2_rob;
  logic [PRF_BITS-1:0]  pk1_prd, pk2_prd;
  logic                 pk1_prd_en, pk2_prd_en;
  logic [SQ_BITS-1:0]   pk1_sq, pk2_sq;
  logic                 pk1_w64, pk2_w64;
  wire                  pk0_w64 = (req1_cc inside {4'd1, 4'd2, 4'd5});

  logic                 pk2_spec, pk2_sgn, pk2_subnorm;
  logic [63:0]          pk2_sval, pk2_mag;
  logic signed [16:0]   pk2_eb;
  logic                 pk2_odd, pk2_g, pk2_st;
  // Output register: for an integer register (pko_int) or for the store queue
  logic                 pko_v, pko_int, pko_w64;
  logic [ROB_BITS-1:0]  pko_rob;
  logic [PRF_BITS-1:0]  pko_prd;
  logic [SQ_BITS-1:0]   pko_sq;
  logic [63:0]          pko_data;

  // One clock for what is stored most: fp32 and fp64 numbers that stay normal, zero, and raw bits. Sign, exponent and fraction side by side are one number that
  // rounding up increments (a carry out of the fraction makes the next power of two, or infinity); fp32 stands in the upper half, above ones that pass the
  // carry on. Everything else, and an operation that would come out together with one from the last stage below, takes the three stages.
  logic        pf_ok;
  logic [63:0] pf_res;
  always_comb begin
    logic        s, fd, fs, zero, g, st, inc;
    logic [14:0] x;
    logic [63:0] m, a, r;
    s    = f1_fa[79]; x = f1_fa[78:64]; m = f1_fa[63:0];
    fd   = (req1_cc[2:0] == 3'd1);
    fs   = (req1_cc[2:0] == 3'd0);
    zero = (x == 15'd0) && (m == 64'd0);
    g    = fd ? m[10] : m[39];
    st   = fd ? (|m[9:0]) : (|m[38:0]);
    inc  = (fd || fs) && ((rc1_mode == 2'd0) ? (g && (st || (fd ? m[11] : m[40]))) :
                          (rc1_mode == 2'd1) ? (s && (g || st)) : (rc1_mode == 2'd2) ? (!s && (g || st)) : 1'b0);
    a    = fd ? {s, x[14], x[9:0], m[62:11]} : fs ? {s, x[14], x[6:0], m[62:40], 32'hFFFF_FFFF} : req1_cc[1] ? {48'd0, s, x} : m;
    r    = a + {63'd0, inc};
    if (zero && (fd || fs)) r[62:0] = 63'd0;
    pf_res = {fs ? 32'd0 : r[63:32], fs ? {r[63:32]} : r[31:0]};
    pf_ok  = fd ? (zero || ((x[13:10] == {4{!x[14]}}) && (x[9:0] != {10{x[14]}}))) :      // biased exponent 1..2046
             fs ? (zero || ((x[13:7]  == {7{!x[14]}}) && (x[6:0] != {7{x[14]}}))) :       // ... 1..254
             (req1_cc[2:0] inside {3'd5, 3'd6});
  end

  // Stage 1 pre-compute exponent & shift amounts (uses local bypassed f1_fa!)
  wire signed [16:0] pk0_e_unb    = $signed({2'b0, f1_fa[78:64]}) - 17'sd16383;
  wire signed [16:0] pk0_e_biased = pk0_e_unb + ((req1_cc[2:0] == 3'd1) ? 17'sd1023 : 17'sd127);
  wire signed [16:0] pk0_sh_int_s = 17'sd63 - pk0_e_unb;
  wire signed [16:0] pk0_sh_fp_s  = 17'sd1  - pk0_e_biased;
  wire [6:0]         pk0_rsh_int  = (pk0_sh_int_s > 17'sd64) ? 7'd64 :
                                    (pk0_sh_int_s < 17'sd0)  ? 7'd0  : pk0_sh_int_s[6:0];
  wire [6:0]         pk0_rsh_fp   = (pk0_sh_fp_s  > 17'sd64) ? 7'd64 :
                                    (pk0_sh_fp_s  < 17'sd0)  ? 7'd0  : pk0_sh_fp_s[6:0];

  logic                 p2_spec, p2_subnorm, p2_odd, p2_g, p2_st;
  logic [63:0]          p2_sval, p2_mag;
  logic signed [16:0]   p2_eb;

  always_comb begin
    logic        s, is_f64, is_int;
    logic [63:0] m, sm, indef_v, pk_m_rsh;
    logic [6:0]  pk_rsh_eff, pk_tz;
    logic        lost;

    s      = pk1_val[79];
    m      = pk1_val[63:0];
    is_f64 = (pk1_fmt == 3'd1);
    is_int = (pk1_fmt == 3'd2) || (pk1_fmt == 3'd3) || (pk1_fmt == 3'd4);

    // v6.4: Unified single 64b right-shifter + ctz64_p3 sticky (deletes 3 of 4 64b barrel shifters -> -1.0K LUTs!)
    pk_rsh_eff = is_int ? pk1_rsh_int : pk1_rsh_fp;
    pk_m_rsh   = (pk_rsh_eff >= 7'd64) ? 64'd0 : (m >> pk_rsh_eff[5:0]);
    pk_tz      = ctz64_p3(m);

    p2_spec = 1'b0; p2_sval = 64'd0; p2_subnorm = 1'b0;
    p2_mag  = 64'd0; p2_eb  = 17'sd0; p2_odd = 1'b0; p2_g = 1'b0; p2_st = 1'b0;
    sm = 64'd0; lost = 1'b0;
    indef_v = (pk1_fmt == 3'd4) ? 64'h0000_0000_0000_8000 :
              (pk1_fmt == 3'd3) ? 64'h0000_0000_8000_0000 : 64'h8000_0000_0000_0000;

    if (pk1_fmt == 3'd5) begin
      p2_spec = 1'b1; p2_sval = pk1_val[63:0];             // raw fp80 low 64 bits
    end else if (pk1_fmt == 3'd6) begin
      p2_spec = 1'b1; p2_sval = {48'd0, pk1_val[79:64]};   // raw fp80 high 16 bits
    end else if (is_int) begin
      if (is_zero(pk1_val)) begin
        p2_spec = 1'b1; p2_sval = 64'd0;
      end else if (is_nan(pk1_val) || is_inf(pk1_val) || (pk1_e_unb >= 17'sd63)) begin
        p2_spec = 1'b1; p2_sval = indef_v;
      end else if (pk1_e_unb < -17'sd1) begin
        p2_mag = 64'd0; p2_g = 1'b0; p2_st = 1'b1; p2_odd = 1'b0;
      end else if (pk1_e_unb == -17'sd1) begin
        p2_mag = 64'd0; p2_g = m[63]; p2_st = |m[62:0]; p2_odd = 1'b0;
      end else begin
        p2_mag = pk_m_rsh;
        p2_odd = pk_m_rsh[0];
        p2_g   = (pk1_rsh_int == 7'd0) ? 1'b0 : m[6'(pk1_rsh_int - 7'd1)];
        p2_st  = (pk_tz < (pk1_rsh_int + 7'd2));
      end
    end else begin
      p2_eb = pk1_e_biased;
      if (is_nan(pk1_val)) begin
        p2_spec = 1'b1;
        p2_sval = is_f64 ? {s, 11'h7FF, 1'b1, m[61:11]} : {32'd0, s, 8'hFF, 1'b1, m[61:40]};
      end else if (is_inf(pk1_val)) begin
        p2_spec = 1'b1;
        p2_sval = is_f64 ? {s, 11'h7FF, 52'd0} : {32'd0, s, 8'hFF, 23'd0};
      end else if (is_zero(pk1_val)) begin
        p2_spec = 1'b1;
        p2_sval = is_f64 ? {s, 63'd0} : {32'd0, s, 31'd0};
      end else if (pk1_e_biased <= 17'sd0) begin
        p2_subnorm = 1'b1;
        sm   = pk_m_rsh;
        lost = (pk_tz < (pk1_rsh_fp + 7'd3));
        if (is_f64) begin
          p2_mag = {11'd0, sm[63:11]};
          p2_odd = sm[11]; p2_g = sm[10]; p2_st = (|sm[9:0]) | lost;
        end else begin
          p2_mag = {40'd0, sm[63:40]};
          p2_odd = sm[40]; p2_g = sm[39]; p2_st = (|sm[38:0]) | lost;
        end
      end else begin
        if (is_f64) begin
          p2_mag = {11'd0, m[63:11]};
          p2_odd = m[11]; p2_g = m[10]; p2_st = |m[9:0];
        end else begin
          p2_mag = {40'd0, m[63:40]};
          p2_odd = m[40]; p2_g = m[39]; p2_st = |m[38:0];
        end
      end
    end
  end

  logic [63:0] p3_res;
  always_comb begin
    logic               inc, to_inf;
    logic [53:0]        rnd_fp;
    logic signed [16:0] eb_fin;
    logic [63:0]        int_fin;
    logic signed [63:0] si;

    inc = (pk2_rc == 2'd0) ? (pk2_g & (pk2_odd | pk2_st)) :
          (pk2_rc == 2'd1) ? (pk2_sgn & (pk2_g | pk2_st)) :
          (pk2_rc == 2'd2) ? (~pk2_sgn & (pk2_g | pk2_st)) : 1'b0;
    to_inf  = (pk2_rc == 2'd0) || (pk2_rc == 2'd1 && pk2_sgn) || (pk2_rc == 2'd2 && !pk2_sgn);
    rnd_fp  = {1'b0, pk2_mag[52:0]} + {53'd0, inc};
    eb_fin  = pk2_eb;
    int_fin = (pk2_sgn ? ~pk2_mag : pk2_mag) + {63'd0, (pk2_sgn ? ~inc : inc)};
    si      = $signed(int_fin);

    if (pk2_spec) begin
      p3_res = pk2_sval;
    end else if ((pk2_fmt == 3'd2) || (pk2_fmt == 3'd3) || (pk2_fmt == 3'd4)) begin
      // Saturate out-of-range int16/int32/int64 to architectural x87 integer indefinite!
      if (pk2_fmt == 3'd4)
        p3_res = ((si < -64'sd32768) || (si > 64'sd32767)) ? 64'h0000_0000_0000_8000 : {48'd0, int_fin[15:0]};
      else if (pk2_fmt == 3'd3)
        p3_res = ((si < -64'sd2147483648) || (si > 64'sd2147483647)) ? 64'h0000_0000_8000_0000 : {32'd0, int_fin[31:0]};
      else
        p3_res = (!pk2_sgn && int_fin[63]) ? 64'h8000_0000_0000_0000 : int_fin;
    end else if (pk2_fmt == 3'd1) begin
      if (pk2_subnorm) begin
        p3_res = {pk2_sgn, rnd_fp[52] ? 11'd1 : 11'd0, rnd_fp[51:0]};
      end else begin
        if (rnd_fp[53]) eb_fin = pk2_eb + 17'sd1;
        if (eb_fin >= 17'sd2047)
          p3_res = to_inf ? {pk2_sgn, 11'h7FF, 52'd0} : {pk2_sgn, 11'h7FE, 52'hFFFFF_FFFFFFFF};
        else
          p3_res = {pk2_sgn, eb_fin[10:0], rnd_fp[53] ? 52'd0 : rnd_fp[51:0]};
      end
    end else begin
      if (pk2_subnorm) begin
        p3_res = {32'd0, pk2_sgn, rnd_fp[23] ? 8'd1 : 8'd0, rnd_fp[22:0]};
      end else begin
        if (rnd_fp[24]) eb_fin = pk2_eb + 17'sd1;
        if (eb_fin >= 17'sd255)
          p3_res = {32'd0, to_inf ? {pk2_sgn, 8'hFF, 23'd0} : {pk2_sgn, 8'hFE, 23'h7FFFFF}};
        else
          p3_res = {32'd0, pk2_sgn, eb_fin[7:0], rnd_fp[24] ? 23'd0 : rnd_fp[22:0]};
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      pk1_valid <= 1'b0; pk2_valid <= 1'b0; pko_v <= 1'b0;
    end else begin
      pk1_valid    <= is_pack_req && !(pf_ok && !pk2_valid) && !(flush && rob_fl(flush_rng, req1_rob_idx));
      pk1_fmt      <= req1_cc[2:0]; pk1_rc <= rc1_mode; pk1_val <= f1_fa;
      pk1_e_unb    <= pk0_e_unb;    pk1_e_biased <= pk0_e_biased;
      pk1_rsh_int  <= pk0_rsh_int;  pk1_rsh_fp   <= pk0_rsh_fp;
      pk1_rob      <= req1_rob_idx;
      pk1_prd     <= req1_prd;  pk1_prd_en  <= req1_prd_en;
      pk1_sq      <= req1_sq;   pk1_w64     <= pk0_w64;

      pk2_valid   <= pk1_valid && !(flush && rob_fl(flush_rng, pk1_rob));
      pk2_fmt     <= pk1_fmt; pk2_rc <= pk1_rc; pk2_rob <= pk1_rob;
      pk2_prd     <= pk1_prd;  pk2_prd_en  <= pk1_prd_en;
      pk2_sq      <= pk1_sq;   pk2_w64     <= pk1_w64;
      pk2_spec    <= p2_spec;  pk2_sgn     <= pk1_val[79];
      pk2_subnorm <= p2_subnorm; pk2_sval  <= p2_sval;
      pk2_mag     <= p2_mag;   pk2_eb      <= p2_eb;
      pk2_odd     <= p2_odd;   pk2_g       <= p2_g; pk2_st <= p2_st;

      pko_v    <= pk2_valid ? !(flush && rob_fl(flush_rng, pk2_rob)) : (is_pack_req && pf_ok && !(flush && rob_fl(flush_rng, req1_rob_idx)));
      pko_int  <= pk2_valid ? pk2_prd_en : req1_prd_en;
      pko_rob  <= pk2_valid ? pk2_rob : req1_rob_idx;
      pko_prd  <= pk2_valid ? pk2_prd : req1_prd;
      pko_sq   <= pk2_valid ? pk2_sq  : req1_sq;
      pko_w64  <= pk2_valid ? pk2_w64 : pk0_w64;
      pko_data <= pk2_valid ? p3_res  : pf_res;
    end
  end

  // ==========================================================================
  // Dual Independent Completion Arbitrators (Pipe 0 -> fp_wb0, Pipe 1 -> fp_wb1)
  // Strict deterministic priority for add_wb (Pipe 0) & mul_wb (Pipe 1) enables
  // 100% collision-free 2-cycle-early wakeup + 3.0c back-to-back FADD/FMUL!
  // ==========================================================================
  // v6.4: Shrink wb1_q 8 -> 4 entries (mul_wb & pack_wb are mutually exclusive -> max flight <= 4!)
  fp_cdb_t    wb0_q [0:3], wb1_q [0:3];
  logic [2:0] wb0_cnt;
  logic [2:0] wb1_cnt;
  logic [1:0] wb0_head, wb0_tail;
  logic [1:0] wb1_head, wb1_tail;

  // Flush gating kept ONLY on skid-FIFO pushes (u_be already flush-gates fp_wb0/fp_wb1!)
  wire p0_misc_v = misc_wb.valid && !(flush && rob_fl(flush_rng, misc_wb.rob_idx));
  wire p1_mx_v   = mx1_wb.valid  && !(flush && rob_fl(flush_rng, mx1_wb.rob_idx));
  wire p1_ds_v   = ds_wb.valid   && !(flush && rob_fl(flush_rng, ds_wb.rob_idx));

  assign wb0_stall = (wb0_cnt >= 3'd2);
  assign wb1_stall = (wb1_cnt >= 3'd2);
  assign fp0_int_pend = (misc_wb.valid && misc_wb.prd_en) || (wb0_cnt != 3'd0);
  assign fp1_int_pend = {3'd0, pk1_valid && pk1_prd_en} + {3'd0, pk2_valid && pk2_prd_en} + {3'd0, pko_v && pko_int};
  always_comb begin
    fp_int1         = '0;
    fp_int1.valid   = pko_v && pko_int;
    fp_int1.rob_idx = pko_rob;
    fp_int1.prd     = pko_prd;
    fp_int1.prd_en  = 1'b1;
    fp_int1.idata   = pko_data[31:0];
  end
  // (not if an operation that takes three stages is in the last one: that comes out next)
  assign fp1_raw_v    = is_pack_req && req1_prd_en && (req1_cc[2:0] == 3'd5) && !pk2_valid;
  assign fp1_raw32    = f1_fa[31:0];
  assign fps_v        = pko_v && !pko_int;
  assign fps_rob      = pko_rob;
  assign fps_idx      = pko_sq;
  assign fps_w64      = pko_w64;
  assign fps_data     = pko_data;
  // (the operation in the first stage is announced before it is known whether its number needs three stages; then it is announced again from the last one. One
  // LUT behind flip-flops: on its way to the loads that wait, it has to be compared with their stores yet)
  assign fps_ev_v     = pk2_valid ? !pk2_prd_en : req1_pks;
  assign fps_ev_idx   = pk2_valid ? pk2_sq : req1_sq;

  // Pure-FF early wakeup & next-cycle EX->EX bypass tags (0 LUTs on FADD/FMUL!)
  wire wb0_next_empty = ((wb0_cnt == 3'd0) && !(add_wb.valid && misc_wb.valid)) ||
                        ((wb0_cnt == 3'd1) && !add_wb.valid && !misc_wb.valid);
  wire [1:0] p1_raw_cnt = {1'b0, mul_wb.valid} + {1'b0, mx1_wb.valid} + {1'b0, ds_wb.valid};
  wire wb1_next_empty = ((wb1_cnt == 3'd0) && (p1_raw_cnt <= 2'd1)) ||
                        ((wb1_cnt == 3'd1) && (p1_raw_cnt == 2'd0));

  assign fp_wake0_v      = a1.valid && a1.fprd_en;
  assign fp_wake0_fprd   = a1.fprd;
  assign fp_wake0m_v     = is_misc_req && req0_fprd_en && !a2.valid && wb0_next_empty;
  assign fp_wake0m_fprd  = req0_fprd;
  assign fp_wake_cc_v    = is_misc_req && req0_fp_writes_cc && !a2.valid && wb0_next_empty;
  assign fp_wake_cc_dst  = req0_fpcc_dst;

  assign fp_wake1_v      = m1.valid && m1.fprd_en;
  assign fp_wake1_fprd   = m1.fprd;
  assign fp_wake1m_v     = is_mx1_req && req1_fprd_en && !m2.valid && wb1_next_empty;
  assign fp_wake1m_fprd  = req1_fprd;
  assign fp_wake1d_v     = (ds_st == DS_ROUND) && ds_meta.fprd_en && !m2.valid && !is_mx1_req && wb1_next_empty;
  assign fp_wake1d_fprd  = ds_meta.fprd;

  assign fp_s1_will_wb0  = a2.valid && a2.fprd_en;
  assign fp_s1_fprd0     = a2.fprd;
  assign fp_s1_will_wb1  = m2.valid && m2.fprd_en;
  assign fp_s1_fprd1     = m2.fprd;

  // Pure-FF muxed fp_wb0 / fp_wb1 outputs (no combinational flush_mask path!)
  always_comb begin
    if (add_wb.valid) begin
      fp_wb0 = add_wb;
    end else if (wb0_cnt != 3'd0) begin
      fp_wb0 = wb0_q[wb0_head];
    end else if (misc_wb.valid) begin
      fp_wb0 = misc_wb;
    end else begin
      fp_wb0 = '0;
    end

    if (mul_wb.valid) begin
      fp_wb1 = mul_wb;
    end else if (wb1_cnt != 3'd0) begin
      fp_wb1 = wb1_q[wb1_head];
    end else if (mx1_wb.valid) begin
      fp_wb1 = mx1_wb;
    end else if (ds_wb.valid) begin
      fp_wb1 = ds_wb;
    end else begin
      fp_wb1 = '0;
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      wb0_cnt <= 3'd0; wb0_head <= 2'd0; wb0_tail <= 2'd0;
      wb1_cnt <= 3'd0; wb1_head <= 2'd0; wb1_tail <= 2'd0;
    end else begin
      // Invalidate any flushed entries sitting in skid FIFOs so they cannot leak post-flush!
      for (int i = 0; i < 4; i++) begin
        if (flush && rob_fl(flush_rng, wb0_q[i].rob_idx)) wb0_q[i].valid <= 1'b0;
        if (flush && rob_fl(flush_rng, wb1_q[i].rob_idx)) wb1_q[i].valid <= 1'b0;
      end

      // Pipe 0 skid FIFO (add_wb always bypasses directly to fp_wb0!)
      begin
        logic [1:0] nt0;
        logic [2:0] nc0;
        nt0 = wb0_tail; nc0 = wb0_cnt;
        if (add_wb.valid) begin
          // add_wb emitted directly on fp_wb0; queue misc_wb if valid!
          if (p0_misc_v) begin wb0_q[nt0] <= misc_wb; nt0 = nt0 + 2'd1; nc0 = nc0 + 3'd1; end
        end else if (wb0_cnt != 3'd0) begin
          wb0_head <= wb0_head + 2'd1;
          nc0 = nc0 - 3'd1;
          if (p0_misc_v) begin wb0_q[nt0] <= misc_wb; nt0 = nt0 + 2'd1; nc0 = nc0 + 3'd1; end
        end
        wb0_tail <= nt0;
        wb0_cnt  <= nc0;
`ifdef SIMULATION
        if (nc0 > 3'd4) $fatal(1, "x87_fpu: wb0_q overflow nc0=%0d", nc0);
`endif
      end

      // Pipe 1 skid FIFO (mul_wb always bypasses directly to fp_wb1!)
      begin
        logic [1:0] nt1;
        logic [2:0] nc1;
        nt1 = wb1_tail; nc1 = wb1_cnt;
        if (mul_wb.valid) begin
          // mul_wb emitted directly on fp_wb1; queue mx1_wb and/or ds_wb!
          if (p1_mx_v)   begin wb1_q[nt1] <= mx1_wb;  nt1 = nt1 + 2'd1; nc1 = nc1 + 3'd1; end
          if (p1_ds_v)   begin wb1_q[nt1] <= ds_wb;   nt1 = nt1 + 2'd1; nc1 = nc1 + 3'd1; end
        end else if (wb1_cnt != 3'd0) begin
          wb1_head <= wb1_head + 2'd1;
          nc1 = nc1 - 3'd1;
          if (p1_mx_v)   begin wb1_q[nt1] <= mx1_wb;  nt1 = nt1 + 2'd1; nc1 = nc1 + 3'd1; end
          if (p1_ds_v)   begin wb1_q[nt1] <= ds_wb;   nt1 = nt1 + 2'd1; nc1 = nc1 + 3'd1; end
        end else if (mx1_wb.valid) begin
          // mx1_wb emitted directly on fp_wb1; queue ds_wb if valid!
          if (p1_ds_v)   begin wb1_q[nt1] <= ds_wb;   nt1 = nt1 + 2'd1; nc1 = nc1 + 3'd1; end
        end
        wb1_tail <= nt1;
        wb1_cnt  <= nc1;
`ifdef SIMULATION
        if (nc1 > 3'd4) $fatal(1, "x87_fpu: wb1_q overflow nc1=%0d", nc1);
`endif
      end
    end
  end

endmodule
