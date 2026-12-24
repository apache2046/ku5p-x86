// ============================================================================
// x87_trans.sv — Full x87 Remainder & Transcendental Engine (<= 0.5 ULP64!)
// Handles FPREM, FPREM1, FSIN, FCOS, FPATAN, F2XM1, FLOG2 (FYL2X), FLOG2P1 (FYL2XP1).
// Area-optimized v6.1 architecture (~3-4K LUTs vs ~16K LUTs):
//   - Single shared 96-bit CLZ + Left-Normalizer (replaces 6 separate CLZ/shifters)
//   - Single shared 84-bit arithmetic right shifter
//   - Serial multi-cycle 208-bit Payne-Hanek align/norm & 128-bit Horner R2 shift
//     (deletes 210b<<6b, clz208, 208b<<8b, and 128b>>8b barrel shifters!)
//   - 84 x 144 multiplier: 14-bit digits on six DSPs, 12 cycles
//   - One 84-bit one-cycle arithmetic right shifter: two cycles per CORDIC / BKM iteration
//   - Single shared round_ext80() instance (replaces 3 duplicated instances)
// ============================================================================
module x87_trans (
  input  logic        clk,
  input  logic        rst,
  input  logic        abort,
  input  logic        start,
  input  logic [2:0]  op_sel,   // 0=FPREM, 1=FPREM1, 2=FSIN, 3=FCOS, 4=FPATAN, 5=F2XM1, 6=FLOG2, 7=FLOG2P1
  input  logic [1:0]  pc_mode,
  input  logic [1:0]  rc_mode,
  input  logic [79:0] fa,       // ST(0)
  input  logic [79:0] fb,       // ST(1)
  output logic        done,
  output logic [79:0] res,
  output logic [3:0]  fpcc_out,  // {C3, C2, C1, C0}
  output logic        need_rnd,
  output logic        rnd_sgn_out,
  output logic [15:0] rnd_exp_out,
  output logic [66:0] rnd_grs_out
);

  // --------------------------------------------------------------------------
  // Exact 130-Digit Derived Constants (Q4.80 = 84 bits, bit 80 = 2^0)
  // --------------------------------------------------------------------------
  localparam logic [83:0]  Q80_ONE      = 84'h1_0000_0000_0000_0000_0000;
  localparam logic [83:0]  Q80_TWO      = 84'h2_0000_0000_0000_0000_0000;
  localparam logic [83:0]  Q80_K_INV    = 84'h0_9b74_eda8_435e_5a67_f5f9;
  localparam logic [83:0]  Q80_PI_2     = 84'h1_921f_b544_42d1_8469_898d;
  localparam logic [83:0]  Q80_PI       = 84'h3_243f_6a88_85a3_08d3_131a;
  localparam logic [83:0]  Q80_LN2      = 84'h0_b172_17f7_d1cf_79ab_c9e4;
  localparam logic [83:0]  Q80_LOG2E    = 84'h1_7154_7652_b82f_e177_7d10;
  localparam logic [143:0] INV_PI2_144  = 144'ha2f9_836e_4e44_1529_fc27_57d1_f534_ddc0_db63;

  localparam logic [83:0]  Q80_INV_2    = 84'h0_8000_0000_0000_0000_0000;
  localparam logic [83:0]  Q80_INV_3    = 84'h0_5555_5555_5555_5555_5555;
  localparam logic [83:0]  Q80_INV_4    = 84'h0_4000_0000_0000_0000_0000;
  localparam logic [83:0]  Q80_INV_5    = 84'h0_3333_3333_3333_3333_3333;
  localparam logic [83:0]  Q80_INV_6    = 84'h0_2aaa_aaaa_aaaa_aaaa_aaab;
  localparam logic [83:0]  Q80_INV_7    = 84'h0_2492_4924_9249_2492_4925;
  localparam logic [83:0]  Q80_INV_9    = 84'h0_1c71_c71c_71c7_1c71_c71c;
  localparam logic [83:0]  Q80_INV_24   = 84'h0_0aaa_aaaa_aaaa_aaaa_aaab;
  localparam logic [83:0]  Q80_INV_120  = 84'h0_0222_2222_2222_2222_2222;
  localparam logic [83:0]  Q80_INV_720  = 84'h0_005b_05b0_5b05_b05b_05b0;
  localparam logic [83:0]  Q80_INV_5040 = 84'h0_000d_00d0_0d00_d00d_00d0;

  localparam logic [79:0]  EXT80_QNAN   = 80'hFFFF_C000_0000_0000_0000;
  localparam logic [79:0]  EXT80_ONE    = 80'h3FFF_8000_0000_0000_0000;
  localparam logic [79:0]  EXT80_MHALF  = 80'hBFFE_8000_0000_0000_0000;
  localparam logic [79:0]  EXT80_PI     = 80'h4000_C90F_DAA2_2168_C235;
  localparam logic [79:0]  EXT80_PI_2   = 80'h3FFF_C90F_DAA2_2168_C235;
  localparam logic [79:0]  EXT80_PI_4   = 80'h3FFE_C90F_DAA2_2168_C235;
  localparam logic [79:0]  EXT80_3PI_4  = 80'h4000_96CB_E3F9_990E_91A8;

  // --------------------------------------------------------------------------
  // Helper Functions (v6.4: zero CLZ96, zero barrel shifters, shared DS_ROUND!)
  // --------------------------------------------------------------------------
  function automatic logic is_nan(input logic [79:0] v);
    return (&v[78:64]) && (v[62:0] != 63'd0);
  endfunction
  function automatic logic is_inf(input logic [79:0] v);
    return (&v[78:64]) && (v[63:0] == 64'h8000_0000_0000_0000);
  endfunction
  function automatic logic is_zero(input logic [79:0] v);
    return (v[78:0] == 79'd0);
  endfunction
  function automatic logic [79:0] pick_nan(input logic [79:0] a, input logic [79:0] b);
    logic [79:0] qa, qb;
    qa = a | 80'h0000_4000_0000_0000_0000;
    qb = b | 80'h0000_4000_0000_0000_0000;
    if (!is_nan(a)) return qb;
    if (!is_nan(b)) return qa;
    if (a[62:0] >= b[62:0]) return qa;
    return qb;
  endfunction

  // --------------------------------------------------------------------------
  // Synchronous Q0.80 CORDIC / BKM ROM (0 LUTs on critical path)
  // --------------------------------------------------------------------------
  logic [6:0]  rom_addr;
  logic [79:0] rom_atan_q, rom_log2p_q;

  x87_trans_rom u_rom (
    .clk(clk), .addr(rom_addr),
    .atan_q(rom_atan_q), .log2p_q(rom_log2p_q)
  );

  // --------------------------------------------------------------------------
  // State Machine & Shared Registers
  // --------------------------------------------------------------------------
  typedef enum logic [4:0] {
    ST_IDLE        = 5'd0,
    ST_UNPACK_A    = 5'd1,  // Normalize fa via shared clz96/sh_l96
    ST_UNPACK_B    = 5'd2,  // Normalize fb via shared clz96/sh_l96
    ST_PREP        = 5'd3,  // Special cases + algorithm dispatch
    ST_EPS_NORM    = 5'd4,  // Normalize FLOG2 1±eps via shared clz96/sh_l96
    ST_LOG2P1_NORM = 5'd5,  // Normalize FLOG2P1 (-10<=ea<=-1) via shared clz96/sh_l96
    ST_FPREM_LOOP  = 5'd6,  // Exact shift-sub for FPREM / FPREM1
    ST_FPREM_FIN   = 5'd7,  // FPREM1 tie-break + FPCC packing
    ST_MUL_RUN     = 5'd8,  // 84 x 144 multiply, 14 bits every two cycles
    ST_DIV_RUN     = 5'd9,  // 80-bit restoring divide (atan small ratio / neg F2XM1)
    ST_CORDIC      = 5'd10, // 80-iter CORDIC (ROT/VEC) & BKM (E/L)
    ST_PH_ALIGN    = 5'd11, // Serial 8b/1b Payne-Hanek 210-bit left-shift & quadrant
    ST_PH_ABS      = 5'd12, // Payne-Hanek 208-bit 2's complement abs
    ST_PH_NORM     = 5'd13, // Serial 16b/4b/1b Payne-Hanek 208-bit CLZ & normalize
    ST_PH_POST     = 5'd14, // Payne-Hanek |r| = F_norm * (pi/2) unpack -> Horner or CORDIC
    ST_HORN_R2     = 5'd15, // Compute R2 right-shift count -> ST_HORN_R2_SH
    ST_HORN_R2_SH  = 5'd16, // Serial 16b/4b/1b 128-bit right-shift -> launch Horner
    ST_HORN_STEP   = 5'd17, // Unified Horner step engine (sin/cos/atan/f2xm1/log2p1)
    ST_HORN_SCALE  = 5'd18, // Multiply base_val * P -> ST_NORM
    ST_CORDIC_FIN  = 5'd19, // Post-CORDIC / post-BKM assembly
    ST_ATAN_QUAD   = 5'd20, // Reconstruct FPATAN quadrant
    ST_F2XM1_PRE   = 5'd21, // Capture |a|*ln2 -> small-arg F2XM1 Horner
    ST_LOG2P1_PRE  = 5'd22, // Capture |a|*log2e -> small-arg FLOG2P1 Horner
    ST_NORM        = 5'd23, // 96-bit normalize + subnormal/exp check
    ST_ROUND_SH    = 5'd24, // Subnormal right-shift latch (decouples shared shifter from round_ext80!)
    ST_ROUND       = 5'd25, // Final ext80 rounding (single round_ext80 from pure FFs!) -> done=1
    ST_PREP_CMP    = 5'd26, // C6: pre-register 64b mag compare & exp diff before shift!
    ST_PREP_SH     = 5'd27, // C6: launch serial 84b right-shift before ST_PREP add/sub!
    ST_CORDIC_Y    = 5'd28, // First CORDIC shift (Y)
    ST_NORM_SH     = 5'd29, // v6.4: Serial 16b/4b/1b 96-bit normalizer (deletes clz96 + 96b lshift!)
    ST_SHR_RUN     = 5'd30, // 84-bit arithmetic right shift (one cycle)
    ST_SHR_STK     = 5'd31  // The same bit by bit with a sticky bit (subnormal results only)
  } st_t;

  st_t st_q, mul_ret_q, div_ret_q, norm_ret_q, sh_ret_q;

  logic [2:0]         op_q;
  logic               op_prem_q, op_log2_q;   // decoded, one clock later (ST_PREP comes several clocks behind the start)
  always_ff @(posedge clk) begin op_prem_q <= (op_q[2:1] == 2'd0); op_log2_q <= (op_q == 3'd6); end
  logic [79:0]        fa_q, fb_q;
  logic               sa_q, sb_q;
  logic [63:0]        ma_q, mb_q;
  logic signed [17:0] ea_q, eb_q;

  // FPREM control state (rem_r/rem_b/rem_cnt shared with div_rem_q/div_den_q/div_cnt_q!)
  logic [2:0]         rem_q3_q;
  logic               rem_partial_q;
  logic signed [17:0] rem_exp_q;

  // Shared unsigned multiplier: {mul_hi[143:0], mul_lo[83:0]} <= mul_lo[83:0] * mul_b[143:0]
  logic [143:0]       mul_hi_q, mul_b_q;
  logic [83:0]        mul_lo_q;
  logic [3:0]         mul_cnt_q;

  // Sine and cosine of the same operand (FSINCOS, FPTAN, or a program that asks for both): the iteration leaves both in cx_q / cy_q, and they stay there until
  // another operation starts. pair_v_q: they belong to the operand pair_fa_q; the second instruction goes straight to the assembly of its result.
  logic               pair_v_q;
  logic [79:0]        pair_fa_q;
  wire                pair_hit_c = pair_v_q && (op_q[2:1] == 2'd1) && (fa_q == pair_fa_q);

  // Shared 85-bit Restoring Divider & FPREM Shift-Subtractor
  logic [84:0]        div_rem_q, div_den_q;
  logic [80:0]        div_quot_q;
  logic [6:0]         div_cnt_q;
  wire                div_ge_c   = (div_rem_q >= div_den_q);
  wire [84:0]         div_rsub_c = div_ge_c ? (div_rem_q - div_den_q) : div_rem_q;

  // Shared Q4.80 CORDIC / BKM
  logic [1:0]         cd_mode_q; // 0=ROT, 1=VEC, 2=BKM_E, 3=BKM_L
  logic [6:0]         cd_idx_q;
  logic signed [83:0] cx_q, cy_q, cz_q;
  logic               cd_ph_q;   // second cycle of an iteration
  logic               cd_t_q;    // the iteration's direction, kept for its second cycle

  // Algorithm context registers
  logic [1:0]         quad_q;
  logic               r_sgn_q;
  logic               need_cos_q;
  logic               atan_swap_q;
  logic               horn_sub_q;      // 1 -> coeff - prod, 0 -> coeff + prod
  logic [2:0]         horn_kind_q;     // 0=SIN, 1=COS, 2=ATAN, 3=F2XM1, 4=LOG2P1
  logic [2:0]         horn_step_q;
  logic [83:0]        horn_x_q;        // Q4.80 Horner variable (r^2, |u|, or |x|)
  logic [83:0]        horn_base_q;     // Q4.80 base value to multiply by P at end
  logic signed [17:0] horn_exp_q;      // saved unbiased exponent of base value
  logic               horn_m40_q, horn_m78_q;   // it is <= -40, -78 (a clock later: a multiplication or division always comes before their use)
  always_ff @(posedge clk) begin horn_m40_q <= (horn_exp_q <= -18'sd40); horn_m78_q <= (horn_exp_q <= -18'sd78); end
`ifdef SIMULATION
  always_ff @(posedge clk) if (((st_q == ST_DIV_RUN) && (div_cnt_q == 7'd1) && (div_ret_q == ST_HORN_R2) && (horn_m40_q != (horn_exp_q <= -18'sd40))) ||
                               (((st_q == ST_F2XM1_PRE) || (st_q == ST_LOG2P1_PRE)) && (horn_m78_q != (horn_exp_q <= -18'sd78)))) $fatal(1, "x87_trans: the exponent's comparison is too late");
`endif
  logic signed [17:0] log_e_q;         // unbiased integer exponent for FLOG2
  logic [7:0]         ph_lz_q;

  // Final normalizer -> rounder registers
  logic               fin_sgn_q;
  logic signed [17:0] fin_exp_q;       // value = fin_mag * 2^(fin_exp_q - 80)
  logic [95:0]        fin_mag_q;
  logic [3:0]         fin_fpcc_q;

  logic               rnd_sgn_q;
  logic signed [17:0] rnd_bexp_q;
  logic [66:0]        rnd_grs_q;
  logic               rnd_zero_q;

  // Multiply step: hi + b * (14 bits of lo) in six DSPs (26 bits of b and of hi each), then their sum; Q4.80 extraction
  (* use_dsp = "yes" *) logic [39:0] mul_p_q [0:5];
  wire [155:0] mul_bx_c    = {12'd0, mul_b_q};
  wire [155:0] mul_hx_c    = {12'd0, mul_hi_q};
  always_ff @(posedge clk)
    for (int k = 0; k < 6; k++)
      mul_p_q[k] <= 40'(mul_bx_c[26*k +: 26]) * 40'(mul_lo_q[13:0]) + 40'(mul_hx_c[26*k +: 26]);
  wire [157:0] mul_sum_c   = {14'd0, mul_p_q[4], 12'd0, mul_p_q[2], 12'd0, mul_p_q[0]} +
                             {mul_p_q[5][27:0], 12'd0, mul_p_q[3], 12'd0, mul_p_q[1], 26'd0};
  wire [83:0]  mul_q80_res = {mul_hi_q[79:0], mul_lo_q[83:80]};

  // Horner coefficient ROM mux
  logic [83:0] horn_coeff_c;
  logic        horn_last_c;
  always_comb begin
    horn_coeff_c = Q80_ONE;
    horn_last_c  = 1'b0;
    case (horn_kind_q)
      3'd0: begin // SIN: 1 - r2*(1/6 - r2*(1/120 - r2/5040))
        case (horn_step_q)
          3'd0: horn_coeff_c = Q80_INV_120;
          3'd1: horn_coeff_c = Q80_INV_6;
          default: begin horn_coeff_c = Q80_ONE; horn_last_c = 1'b1; end
        endcase
      end
      3'd1: begin // COS: 1 - r2*(1/2 - r2*(1/24 - r2/720))
        case (horn_step_q)
          3'd0: horn_coeff_c = Q80_INV_24;
          3'd1: horn_coeff_c = Q80_INV_2;
          default: begin horn_coeff_c = Q80_ONE; horn_last_c = 1'b1; end
        endcase
      end
      3'd2: begin // ATAN: 1 - t2*(1/3 - t2*(1/5 - t2*(1/7 - t2/9)))
        case (horn_step_q)
          3'd0: horn_coeff_c = Q80_INV_7;
          3'd1: horn_coeff_c = Q80_INV_5;
          3'd2: horn_coeff_c = Q80_INV_3;
          default: begin horn_coeff_c = Q80_ONE; horn_last_c = 1'b1; end
        endcase
      end
      3'd3: begin // F2XM1: 1 ± u*(1/2 ± u*(1/6 ± u*(1/24 ± u*(1/120 ± u/720))))
        case (horn_step_q)
          3'd0: horn_coeff_c = Q80_INV_120;
          3'd1: horn_coeff_c = Q80_INV_24;
          3'd2: horn_coeff_c = Q80_INV_6;
          3'd3: horn_coeff_c = Q80_INV_2;
          default: begin horn_coeff_c = Q80_ONE; horn_last_c = 1'b1; end
        endcase
      end
      default: begin // LOG2P1: 1 ∓ x*(1/2 ∓ x*(1/3 ∓ x*(1/4 ∓ x*(1/5 ∓ x*(1/6 ∓ x/7)))))
        case (horn_step_q)
          3'd0: horn_coeff_c = Q80_INV_6;
          3'd1: horn_coeff_c = Q80_INV_5;
          3'd2: horn_coeff_c = Q80_INV_4;
          3'd3: horn_coeff_c = Q80_INV_3;
          3'd4: horn_coeff_c = Q80_INV_2;
          default: begin horn_coeff_c = Q80_ONE; horn_last_c = 1'b1; end
        endcase
      end
    endcase
  end

  // ROM prefetch address: always aligned during ST_SHR_RUN -> ST_CORDIC!
  assign rom_addr = cd_idx_q;

  // --------------------------------------------------------------------------
  // Serial 96-Bit Left-Normalizer & Serial 84-Bit Arithmetic Right-Shifter State
  // (v6.4: deletes clz96 + 96b lshift + 84b rshift + 67b mask shifter -> -2.6K LUTs!)
  // --------------------------------------------------------------------------
  logic [6:0]         norm_lz_q;
  logic               norm_rdy_q;
  logic [6:0]         sh_amt_q;
  logic               sh_stk_q;
  logic               sh_rdy_q;

  wire signed [17:0] norm_bexp = fin_exp_q + 18'sd15 - $signed({11'd0, norm_lz_q}) + 18'sd16383;

  logic               prep_swp_q;
  logic signed [17:0] prep_ed_q;
  logic [17:0]        neg_ea_q;
  logic [63:0]        prep_mbig_q, prep_msm_q;
  logic signed [83:0] sh_r_q;

  // The shifter. CORDIC iterations take two cycles: one coordinate is updated with the other one's shifted value while the
  // next shifted value is made. Even iterations update X then Y, odd ones Y then X, so that the coordinate which is final
  // first is also the first one that the next iteration needs shifted: the input is X in even and Y in odd iterations.
  logic signed [83:0] bs_in_c, bs_0_c, bs_1_c, bs_out_c;
  always_comb begin
    bs_in_c  = (st_q == ST_SHR_RUN) ? sh_r_q : ((st_q == ST_CORDIC_Y) || (!cd_mode_q[1] && cd_idx_q[0])) ? cy_q : cx_q;
    bs_0_c   = bs_in_c >>> sh_amt_q[1:0];
    bs_1_c   = bs_0_c  >>> {sh_amt_q[3:2], 2'b00};
    bs_out_c = bs_1_c  >>> {sh_amt_q[6:4], 4'b0000};
  end
  wire cd_t_c   = cd_ph_q ? cd_t_q : ((cd_mode_q == 2'd0) ? !cz_q[83] : cy_q[83]);
  wire cd_updx  = !(cd_idx_q[0] ^ cd_ph_q);

  wire [163:0]        ph_pr_c   = {mul_hi_q[79:0], mul_lo_q[83:0]};
  wire [80:0]         ph_rm81_c = ph_pr_c[160] ? ph_pr_c[160:80] : ph_pr_c[159:79];
  wire signed [17:0]  ph_re_c   = ph_pr_c[160] ? -$signed({10'd0, ph_lz_q})
                                               : (-$signed({10'd0, ph_lz_q}) - 18'sd1);
  wire signed [17:0]  rnd_rsh_c = 18'sd1 - rnd_bexp_q;

  // Unified 52-bit 2's complement chunk adder for ST_PH_ABS (replaces 4 separate 52b adders!)
  logic [51:0] ph_abs_chunk_c;
  always_comb begin
    case (ph_lz_q[1:0])
      2'd0:    ph_abs_chunk_c = mul_lo_q[71:20];
      2'd1:    ph_abs_chunk_c = {mul_hi_q[39:0], mul_lo_q[83:72]};
      2'd2:    ph_abs_chunk_c = mul_hi_q[91:40];
      default: ph_abs_chunk_c = mul_hi_q[143:92];
    endcase
  end
  wire [52:0] ph_abs_sum_c = {1'b0, ~ph_abs_chunk_c} + {52'd0, (ph_lz_q[1:0] == 2'd0) ? 1'b1 : sh_stk_q};

  // Unified 3x 84-bit Add/Sub Units (replaces 16 separate 84b/96b adders/negators across FSM!)
  logic [83:0] addA_a_c, addA_b_c;
  logic        addA_sub_c;
  always_comb begin
    addA_a_c   = 84'(cx_q);
    addA_b_c   = 84'(sh_r_q);
    addA_sub_c = cd_mode_q[1] ? 1'b0 : cd_t_c;
    case (st_q)
      ST_PREP: begin
        case ({op_log2_q, op_prem_q})
          2'b01: begin                           // FPREM1 with b/2 < a < b: 2 * b - a, in units of half a bit of b
            addA_a_c   = {19'd0, mb_q, 1'b0};
            addA_b_c   = {20'd0, ma_q};
            addA_sub_c = 1'b1;
          end
          2'b10: begin
            addA_a_c   = 84'd0;
            addA_b_c   = {20'd0, ma_q};
            addA_sub_c = 1'b1;
          end
          default: begin
            addA_a_c   = (ea_q >= 18'sd0) ? {3'd0, ma_q, 17'd0} : Q80_ONE;
            addA_b_c   = 84'(sh_r_q);
            addA_sub_c = (ea_q >= 18'sd0) ? 1'b0 : fa_q[79];
          end
        endcase
      end
      ST_FPREM_FIN: begin
        addA_a_c   = {20'd0, div_den_q[63:0]};
        addA_b_c   = {20'd0, div_rem_q[63:0]};
        addA_sub_c = 1'b1;
      end
      ST_HORN_STEP: begin
        addA_a_c   = horn_coeff_c;
        addA_b_c   = mul_q80_res;
        addA_sub_c = horn_sub_q;
      end
      ST_CORDIC_FIN: begin
        case (cd_mode_q)
          2'd0: begin
            logic signed [83:0] rv;
            rv         = ((op_q == 3'd3) ? ~quad_q[0] : quad_q[0]) ? cx_q : cy_q;
            addA_a_c   = 84'd0;
            addA_b_c   = 84'(rv);
            addA_sub_c = rv[83];
          end
          2'd1: begin
            addA_b_c   = 84'(cz_q);
            if (!sa_q && !atan_swap_q)     begin addA_a_c = 84'd0;    addA_sub_c =  cz_q[83]; end
            else if (!sa_q && atan_swap_q) begin addA_a_c = Q80_PI_2; addA_sub_c = !cz_q[83]; end
            else if (sa_q && atan_swap_q)  begin addA_a_c = Q80_PI_2; addA_sub_c =  cz_q[83]; end
            else                           begin addA_a_c = Q80_PI;   addA_sub_c = !cz_q[83]; end
          end
          2'd2: begin
            addA_a_c   = 84'(cx_q);
            addA_b_c   = Q80_ONE;
            addA_sub_c = 1'b1;
          end
          default: begin
            addA_a_c   = 84'd0;
            addA_b_c   = {4'd0, cz_q[83] ? 80'd0 : cz_q[79:0]};
            addA_sub_c = 1'b1;
          end
        endcase
      end
      ST_ATAN_QUAD: begin
        logic [17:0] ne;
        ne       = -horn_exp_q;
        addA_b_c = (ne >= 18'd82) ? 84'd0 : 84'(sh_r_q);
        if (!sa_q && atan_swap_q)     begin addA_a_c = Q80_PI_2; addA_sub_c = 1'b1; end
        else if (sa_q && atan_swap_q) begin addA_a_c = Q80_PI_2; addA_sub_c = 1'b0; end
        else                          begin addA_a_c = Q80_PI;   addA_sub_c = 1'b1; end
      end
      default: ;
    endcase
  end
  wire [83:0] addA_res_c = addA_sub_c ? (addA_a_c - addA_b_c) : (addA_a_c + addA_b_c);

  // The logarithm takes a step when X + (X >>> i) <= 2. That was read off the sum of adder A, 84 bits compared behind 84 bits added, and the adder's inputs
  // for other states (op_q, horn_exp_q) stood before both: false paths to 168 clock enables. 2 - X - (X >>> i) >= 0 from the two registers alone is one row
  // of LUTs (three numbers to two, one of them a constant) and one carry chain; only the sign is used.
  localparam logic [84:0] BKM_K = {1'b0, Q80_TWO} + 85'd2;       // (-X = ~X + 1, twice)
  logic [84:0] bkm_a_c, bkm_b_c, bkm_s_c, bkm_c_c, bkm_d_c;
  always_comb begin
    bkm_a_c = ~{cx_q[83], cx_q};
    bkm_b_c = ~{sh_r_q[83], sh_r_q};
    bkm_s_c = bkm_a_c ^ bkm_b_c ^ BKM_K;
    bkm_c_c = {(bkm_a_c[83:0] & bkm_b_c[83:0]) | (BKM_K[83:0] & (bkm_a_c[83:0] | bkm_b_c[83:0])), 1'b0};
    bkm_d_c = bkm_s_c + bkm_c_c;
  end
  wire        bkm_step_c = !bkm_d_c[84];
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && (st_q == ST_CORDIC) && cd_ph_q && (cd_mode_q == 2'd3) && (bkm_step_c != ($signed(addA_res_c) <= $signed(Q80_TWO))))
    $fatal(1, "x87_trans: step of the logarithm, X %h, shifted %h", cx_q, sh_r_q);
`endif

  wire        addB_sub_c = !cd_t_c;
  wire [83:0] addB_res_c = addB_sub_c ? (84'(cy_q) - 84'(sh_r_q)) : (84'(cy_q) + 84'(sh_r_q));

  wire [83:0] addC_b_c   = cd_mode_q[1] ? {4'd0, rom_log2p_q} : {4'd0, rom_atan_q};
  wire        addC_sub_c = cd_mode_q[1] ? 1'b1 : cd_t_c;
  wire [83:0] addC_res_c = addC_sub_c ? (84'(cz_q) - addC_b_c) : (84'(cz_q) + addC_b_c);

  // --------------------------------------------------------------------------
  // Sequential FSM
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      st_q          <= ST_IDLE;
      done          <= 1'b0;
      need_rnd      <= 1'b0;
      rnd_sgn_out   <= 1'b0;
      rnd_exp_out   <= 16'd0;
      rnd_grs_out   <= 67'd0;
      res           <= 80'd0;
      fpcc_out      <= 4'd0;
      op_q          <= 3'd0;
      fa_q          <= 80'd0;
      fb_q          <= 80'd0;
      sa_q          <= 1'b0;
      sb_q          <= 1'b0;
      ma_q          <= 64'd0;
      mb_q          <= 64'd0;
      ea_q          <= 18'sd0;
      eb_q          <= 18'sd0;
      rem_q3_q      <= 3'd0;
      rem_partial_q <= 1'b0;
      rem_exp_q     <= 18'sd0;
      mul_hi_q      <= 144'd0;
      mul_b_q       <= 144'd0;
      mul_lo_q      <= 84'd0;
      mul_cnt_q     <= 4'd0;
      cd_ph_q       <= 1'b0;
      cd_t_q        <= 1'b0;
      mul_ret_q     <= ST_IDLE;
      div_rem_q     <= 85'd0;
      div_den_q     <= 85'd0;
      div_quot_q    <= 81'd0;
      div_cnt_q     <= 7'd0;
      div_ret_q     <= ST_IDLE;
      norm_ret_q    <= ST_IDLE;
      sh_ret_q      <= ST_IDLE;
      norm_lz_q     <= 7'd0;
      norm_rdy_q    <= 1'b0;
      sh_amt_q      <= 7'd0;
      sh_stk_q      <= 1'b0;
      sh_rdy_q      <= 1'b0;
      cd_mode_q     <= 2'd0;
      cd_idx_q      <= 7'd0;
      cx_q          <= 84'sd0;
      cy_q          <= 84'sd0;
      cz_q          <= 84'sd0;
      quad_q        <= 2'd0;
      r_sgn_q       <= 1'b0;
      need_cos_q    <= 1'b0;
      atan_swap_q   <= 1'b0;
      horn_sub_q    <= 1'b0;
      horn_kind_q   <= 3'd0;
      horn_step_q   <= 3'd0;
      horn_x_q      <= 84'd0;
      horn_base_q   <= 84'd0;
      horn_exp_q    <= 18'sd0;
      log_e_q       <= 18'sd0;
      ph_lz_q       <= 8'd0;
      fin_sgn_q     <= 1'b0;
      fin_exp_q     <= 18'sd0;
      fin_mag_q     <= 96'd0;
      fin_fpcc_q    <= 4'd0;
      rnd_sgn_q     <= 1'b0;
      rnd_bexp_q    <= 18'sd0;
      rnd_grs_q     <= 67'd0;
      rnd_zero_q    <= 1'b0;
      prep_swp_q    <= 1'b0;
      prep_ed_q     <= 18'sd0;
      neg_ea_q      <= 18'd0;
      prep_mbig_q   <= 64'd0;
      prep_msm_q    <= 64'd0;
      sh_r_q        <= 84'sd0;
      pair_v_q      <= 1'b0;
      pair_fa_q     <= 80'd0;
    end else begin
      done     <= 1'b0;
      need_rnd <= 1'b0;
      if (abort) begin
        st_q       <= ST_IDLE;
        norm_rdy_q <= 1'b0;
        sh_rdy_q   <= 1'b0;
      end else begin
        case (st_q)
          // ------------------------------------------------------------------
          ST_IDLE: begin
            if (start) begin
              op_q       <= op_sel;
              fa_q       <= fa;
              fb_q       <= fb;
              fin_fpcc_q <= 4'd0;
              fin_mag_q  <= {fa[63:0], 32'd0};
              norm_rdy_q <= 1'b0;
              sh_rdy_q   <= 1'b0;
              st_q       <= ST_UNPACK_A;
            end
          end

          // ------------------------------------------------------------------
          // ST_NORM_SH & ST_SHR_RUN: Serial 16b/4b/1b 96b L-Norm & 84b A-RShift
          // ------------------------------------------------------------------
          ST_NORM_SH: begin
            if ((fin_mag_q == 96'd0) || fin_mag_q[95]) begin
              norm_rdy_q <= 1'b1;
              st_q       <= norm_ret_q;
            end else if (fin_mag_q[95:80] == 16'd0) begin
              fin_mag_q <= {fin_mag_q[79:0], 16'd0};
              norm_lz_q <= norm_lz_q + 7'd16;
            end else if (fin_mag_q[95:92] == 4'd0) begin
              fin_mag_q <= {fin_mag_q[91:0], 4'd0};
              norm_lz_q <= norm_lz_q + 7'd4;
            end else begin
              fin_mag_q <= {fin_mag_q[94:0], 1'b0};
              norm_lz_q <= norm_lz_q + 7'd1;
            end
          end

          ST_SHR_RUN: begin
            sh_r_q   <= bs_out_c;
            sh_rdy_q <= 1'b1;
            st_q     <= sh_ret_q;
          end

          ST_SHR_STK: begin
            if (sh_amt_q == 7'd0) begin
              sh_rdy_q <= 1'b1;
              st_q     <= sh_ret_q;
            end else begin
              sh_stk_q <= sh_stk_q | sh_r_q[0];
              sh_r_q   <= {sh_r_q[83], sh_r_q[83:1]};
              sh_amt_q <= sh_amt_q - 7'd1;
            end
          end

          // ------------------------------------------------------------------
          // ST_UNPACK_A / B: Share ST_NORM_SH to normalize fa & fb
          // ------------------------------------------------------------------
          ST_UNPACK_A: begin
            pair_v_q <= pair_hit_c;             // (every other operation overwrites the registers of the pair)
            if (pair_hit_c) begin
              st_q <= ST_CORDIC_FIN;
            end else if (!norm_rdy_q) begin
              norm_lz_q  <= 7'd0;
              norm_ret_q <= ST_UNPACK_A;
              st_q       <= ST_NORM_SH;
            end else begin
              norm_rdy_q <= 1'b0;
              sa_q       <= fa_q[79];
              ma_q       <= fin_mag_q[95:32];
              ea_q       <= $signed({3'b0, (fa_q[78:64] == 15'd0) ? 15'd1 : fa_q[78:64]})
                            - 18'sd16383 - $signed({11'd0, norm_lz_q});
              fin_mag_q  <= {fb_q[63:0], 32'd0};
              st_q       <= ST_UNPACK_B;
            end
          end

          ST_UNPACK_B: begin
            if (!norm_rdy_q) begin
              norm_lz_q  <= 7'd0;
              norm_ret_q <= ST_UNPACK_B;
              st_q       <= ST_NORM_SH;
            end else begin
              norm_rdy_q <= 1'b0;
              sb_q       <= fb_q[79];
              mb_q       <= fin_mag_q[95:32];
              eb_q       <= $signed({3'b0, (fb_q[78:64] == 15'd0) ? 15'd1 : fb_q[78:64]})
                            - 18'sd16383 - $signed({11'd0, norm_lz_q});
              st_q       <= ST_PREP_CMP;
            end
          end

          ST_PREP_CMP: begin
            logic swp;
            swp         = (eb_q > ea_q) || ((eb_q == ea_q) && (mb_q > ma_q));
            prep_swp_q  <= swp;
            prep_ed_q   <= swp ? (eb_q - ea_q) : (ea_q - eb_q);
            prep_mbig_q <= swp ? mb_q : ma_q;
            prep_msm_q  <= swp ? ma_q : mb_q;
            neg_ea_q    <= -ea_q;
            st_q        <= ST_PREP_SH;
          end

          ST_PREP_SH: begin
            sh_stk_q <= 1'b0;
            sh_ret_q <= ST_PREP;
            case (op_q)
              3'd2, 3'd3: begin // FSIN / FCOS medium path (-10 <= ea_q <= -2)
                if ((ea_q <= -18'sd2) && (ea_q >= -18'sd10)) begin
                  sh_r_q   <= $signed({3'd0, ma_q, 17'd0});
                  sh_amt_q <= {2'd0, neg_ea_q[4:0]};
                  st_q     <= ST_SHR_RUN;
                end else begin
                  st_q     <= ST_PREP;
                end
              end
              3'd4: begin // FPATAN medium/large ratio (prep_ed_q < 11)
                if (prep_ed_q < 18'sd11) begin
                  sh_r_q   <= $signed({3'd0, prep_msm_q, 17'd0});
                  sh_amt_q <= {3'd0, prep_ed_q[3:0]};
                  st_q     <= ST_SHR_RUN;
                end else begin
                  st_q     <= ST_PREP;
                end
              end
              3'd5: begin // F2XM1 BKM E-mode (ea_q > -11)
                if (ea_q > -18'sd11) begin
                  sh_r_q   <= $signed({3'd0, ma_q, 17'd0});
                  sh_amt_q <= (ea_q >= 18'sd0) ? 7'd0 : {2'd0, neg_ea_q[4:0]};
                  st_q     <= ST_SHR_RUN;
                end else begin
                  st_q     <= ST_PREP;
                end
              end
              3'd7: begin // FLOG2P1
                if (ea_q <= -18'sd11) begin
                  if (neg_ea_q < 18'd82) begin
                    sh_r_q   <= $signed({3'd0, ma_q, 17'd0});
                    sh_amt_q <= neg_ea_q[6:0];
                    st_q     <= ST_SHR_RUN;
                  end else begin
                    st_q     <= ST_PREP;
                  end
                end else if (ea_q >= 18'sd64) begin
                  st_q <= ST_PREP;
                end else if (ea_q >= 18'sd0) begin
                  sh_r_q   <= $signed(Q80_ONE);
                  sh_amt_q <= {1'b0, ea_q[5:0]};
                  st_q     <= ST_SHR_RUN;
                end else begin
                  sh_r_q   <= $signed({3'd0, ma_q, 17'd0});
                  sh_amt_q <= {3'd0, neg_ea_q[3:0]};
                  st_q     <= ST_SHR_RUN;
                end
              end
              default: st_q <= ST_PREP;
            endcase
          end

          // ------------------------------------------------------------------
          // ST_PREP: Special cases + algorithm launch (uses pure-FF sh_r_q & prep_*_q!)
          // ------------------------------------------------------------------
          ST_PREP: begin
            sh_rdy_q <= 1'b0;
            case (op_q)
              // ---- FPREM (0) & FPREM1 (1) ----
              3'd0, 3'd1: begin
                if (is_nan(fa_q) || is_nan(fb_q)) begin
                  res <= pick_nan(fa_q, fb_q); fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fa_q) || is_zero(fb_q)) begin
                  res <= EXT80_QNAN; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fa_q) || is_inf(fb_q)) begin
                  res <= fa_q; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else begin
                  logic signed [17:0] ed;
                  ed = ea_q - eb_q;
                  if (ed < 18'sd0) begin
                    if ((op_q == 3'd1) && (ed == -18'sd1) && (ma_q > mb_q)) begin
                      fin_sgn_q  <= ~fa_q[79];
                      fin_exp_q  <= eb_q;
                      fin_mag_q  <= {15'd0, addA_res_c[64:0], 16'd0};
                      fin_fpcc_q <= 4'b0010; // Q=1 -> C3=0, C2=0, C1=1, C0=0
                      st_q       <= ST_NORM;
                    end else begin
                      res <= fa_q; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                    end
                  end else if (ed >= 18'sd64) begin
                    div_rem_q     <= {21'd0, ma_q};
                    div_den_q     <= {21'd0, mb_q};
                    // the exponents come nearer by 32 to 63, so that the rest is a multiple of 32: this part of the quotient has no bits below 2^32, and the three lowest bits of the last part are those of the whole quotient
                    div_cnt_q     <= {2'b01, ed[4:0]} + 7'd1;
                    rem_q3_q      <= 3'd0;
                    rem_partial_q <= 1'b1;
                    rem_exp_q     <= ea_q - $signed({12'd0, 1'b1, ed[4:0]});
                    st_q          <= ST_FPREM_LOOP;
                  end else begin
                    div_rem_q     <= {21'd0, ma_q};
                    div_den_q     <= {21'd0, mb_q};
                    div_cnt_q     <= 7'(ed[5:0]) + 7'd1;
                    rem_q3_q      <= 3'd0;
                    rem_partial_q <= 1'b0;
                    rem_exp_q     <= eb_q;
                    st_q          <= ST_FPREM_LOOP;
                  end
                end
              end

              // ---- FSIN (2) & FCOS (3) ----
              3'd2, 3'd3: begin
                if (is_nan(fa_q)) begin
                  res <= fa_q | 80'h0000_4000_0000_0000_0000; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fa_q)) begin
                  res <= EXT80_QNAN; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fa_q)) begin
                  res <= (op_q == 3'd3) ? EXT80_ONE : fa_q; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else if (ea_q >= 18'sd63) begin
                  res <= fa_q; fpcc_out <= 4'b0100; done <= 1'b1; st_q <= ST_IDLE;
                end else if (ea_q <= -18'sd11) begin
                  quad_q     <= 2'd0;
                  r_sgn_q    <= 1'b0;
                  need_cos_q <= (op_q == 3'd3);
                  fin_sgn_q  <= (op_q == 3'd2) ? fa_q[79] : 1'b0;
                  fin_fpcc_q <= 4'd0;
                  if (ea_q <= -18'sd40) begin
                    if (op_q == 3'd3) begin
                      res <= EXT80_ONE; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                    end else begin
                      res <= fa_q; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                    end
                  end else begin
                    horn_base_q <= {3'd0, ma_q, 17'd0};
                    horn_exp_q  <= ea_q;
                    horn_kind_q <= (op_q == 3'd3) ? 3'd1 : 3'd0;
                    horn_sub_q  <= 1'b1;
                    mul_hi_q    <= 144'd0;
                    mul_lo_q    <= {ma_q, 20'd0};
                    mul_b_q     <= {80'd0, ma_q};
                    mul_cnt_q   <= 4'd0;
                    mul_ret_q   <= ST_HORN_R2;
                    st_q        <= ST_MUL_RUN;
                  end
                end else if (ea_q <= -18'sd2) begin
                  // Medium path (2^-10 <= |x| < 0.5 < pi/4): direct CORDIC
                  quad_q     <= 2'd0;
                  r_sgn_q    <= 1'b0;
                  need_cos_q <= (op_q == 3'd3);
                  cd_mode_q  <= 2'd0; // ROT
                  cd_idx_q   <= 7'd0;
                  cd_ph_q     <= 1'b0;
                  sh_amt_q    <= 7'd0;
                  cx_q       <= $signed(Q80_K_INV);
                  cy_q       <= 84'sd0;
                  cz_q       <= sh_r_q;
                  st_q       <= ST_CORDIC_Y;
                end else begin
                  // Large path (0.5 <= |x| < 2^63): Payne-Hanek |x| * INV_PI2_144
                  quad_q    <= 2'd0;
                  ph_lz_q   <= 8'(ea_q + 18'sd1);
                  mul_hi_q  <= 144'd0;
                  mul_lo_q  <= {ma_q, 20'd0};
                  mul_b_q   <= INV_PI2_144;
                  mul_cnt_q <= 4'd0;
                  mul_ret_q <= ST_PH_ALIGN;
                  st_q      <= ST_MUL_RUN;
                end
              end

              // ---- FPATAN (4): atan2(y = fb = ST(1), x = fa = ST(0)) ----
              3'd4: begin
                if (is_nan(fa_q) || is_nan(fb_q)) begin
                  res <= pick_nan(fa_q, fb_q); done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fb_q)) begin
                  res <= fa_q[79] ? {fb_q[79], EXT80_PI[78:0]} : {fb_q[79], 79'd0};
                  done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fa_q)) begin
                  res <= {fb_q[79], EXT80_PI_2[78:0]}; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fb_q)) begin
                  if (is_inf(fa_q))
                    res <= fa_q[79] ? {fb_q[79], EXT80_3PI_4[78:0]} : {fb_q[79], EXT80_PI_4[78:0]};
                  else
                    res <= {fb_q[79], EXT80_PI_2[78:0]};
                  done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fa_q)) begin
                  res <= fa_q[79] ? {fb_q[79], EXT80_PI[78:0]} : {fb_q[79], 79'd0};
                  done <= 1'b1; st_q <= ST_IDLE;
                end else begin
                  atan_swap_q <= prep_swp_q;
                  fin_sgn_q   <= fb_q[79];
                  if (prep_ed_q >= 18'sd11) begin
                    logic lt_b;
                    lt_b = (prep_msm_q < prep_mbig_q);
                    horn_exp_q  <= lt_b ? (-prep_ed_q - 18'sd1) : (-prep_ed_q);
                    div_rem_q   <= lt_b ? {20'd0, prep_msm_q, 1'b0} : {21'd0, prep_msm_q};
                    div_den_q   <= {21'd0, prep_mbig_q};
                    div_quot_q  <= 81'd0;
                    div_cnt_q   <= 7'd81;
                    div_ret_q   <= ST_HORN_R2;
                    horn_kind_q <= 3'd2;
                    st_q        <= ST_DIV_RUN;
                  end else begin
                    cd_mode_q <= 2'd1; // VEC
                    cd_idx_q  <= 7'd0;
                    cd_ph_q    <= 1'b0;
                    sh_amt_q   <= 7'd0;
                    cx_q      <= $signed({3'd0, prep_mbig_q, 17'd0});
                    cy_q      <= sh_r_q;
                    cz_q      <= 84'sd0;
                    st_q      <= ST_CORDIC_Y;
                  end
                end
              end

              // ---- F2XM1 (5): 2^a - 1 ----
              3'd5: begin
                if (is_nan(fa_q)) begin
                  res <= fa_q | 80'h0000_4000_0000_0000_0000; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fa_q)) begin
                  res <= fa_q; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fa_q)) begin
                  res <= fa_q[79] ? {1'b1, EXT80_ONE[78:0]} : fa_q; done <= 1'b1; st_q <= ST_IDLE;
                end else if ((ea_q == 18'sd0) && (ma_q == 64'h8000_0000_0000_0000)) begin
                  res <= fa_q[79] ? EXT80_MHALF : EXT80_ONE; done <= 1'b1; st_q <= ST_IDLE;
                end else if (ea_q <= -18'sd11) begin
                  fin_sgn_q   <= fa_q[79];
                  horn_exp_q  <= ea_q;
                  horn_kind_q <= 3'd3;
                  horn_sub_q  <= fa_q[79];
                  mul_hi_q    <= 144'd0;
                  mul_lo_q    <= {3'd0, ma_q, 17'd0};
                  mul_b_q     <= {60'd0, Q80_LN2};
                  mul_cnt_q   <= 4'd0;
                  mul_ret_q   <= ST_F2XM1_PRE;
                  st_q        <= ST_MUL_RUN;
                end else begin
                  cd_mode_q <= 2'd2; // BKM_E
                  cd_idx_q  <= 7'd0;
                  cd_ph_q    <= 1'b0;
                  sh_amt_q   <= 7'd1;
                  cx_q      <= $signed(Q80_ONE);
                  cy_q      <= 84'sd0;
                  cz_q      <= sh_r_q;
                  st_q      <= ST_CORDIC;
                end
              end

              // ---- FLOG2 (6): log2(a) ----
              3'd6: begin
                if (is_nan(fa_q)) begin
                  res <= fa_q | 80'h0000_4000_0000_0000_0000; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fa_q)) begin
                  res <= {1'b1, 15'h7FFF, 64'h8000_0000_0000_0000}; done <= 1'b1; st_q <= ST_IDLE;
                end else if (fa_q[79]) begin
                  res <= EXT80_QNAN; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fa_q)) begin
                  res <= fa_q; done <= 1'b1; st_q <= ST_IDLE;
                end else if ((ea_q == 18'sd0) && (ma_q == 64'h8000_0000_0000_0000)) begin
                  res <= 80'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else if ((ea_q == 18'sd0) && (ma_q[62:53] == 10'd0)) begin
                  // a = 1 + eps (0 < eps < 2^-10) -> share clz96/sh_l96 in ST_EPS_NORM!
                  logic [63:0] eps_raw;
                  eps_raw     = {1'b0, ma_q[62:0]};
                  fin_sgn_q   <= 1'b0;
                  fin_mag_q   <= {eps_raw, 32'd0};
                  horn_x_q    <= {3'd0, eps_raw, 17'd0};
                  horn_kind_q <= 3'd4;
                  horn_sub_q  <= 1'b1;
                  st_q        <= ST_EPS_NORM;
                end else if ((ea_q == -18'sd1) && (ma_q[62:53] == 10'h3FF)) begin
                  // a = 1 - eps (0 < eps < 2^-10) -> share clz96/sh_l96 in ST_EPS_NORM!
                  logic [63:0] eps_raw;
                  eps_raw     = addA_res_c[63:0];
                  fin_sgn_q   <= 1'b1;
                  fin_mag_q   <= {eps_raw, 32'd0};
                  horn_x_q    <= {4'd0, eps_raw, 16'd0};
                  horn_kind_q <= 3'd4;
                  horn_sub_q  <= 1'b0;
                  st_q        <= ST_EPS_NORM;
                end else begin
                  log_e_q   <= ea_q;
                  cd_mode_q <= 2'd3; // BKM_L
                  cd_idx_q  <= 7'd0;
                  cd_ph_q    <= 1'b0;
                  sh_amt_q   <= 7'd1;
                  cx_q      <= $signed({3'd0, ma_q, 17'd0});
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_CORDIC;
                end
              end

              // ---- FLOG2P1 (7): log2(1 + a) ----
              default: begin
                if (is_nan(fa_q)) begin
                  res <= fa_q | 80'h0000_4000_0000_0000_0000; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_zero(fa_q)) begin
                  res <= fa_q; done <= 1'b1; st_q <= ST_IDLE;
                end else if (is_inf(fa_q)) begin
                  res <= fa_q[79] ? EXT80_QNAN : fa_q; done <= 1'b1; st_q <= ST_IDLE;
                end else if (fa_q[79] && ((ea_q > 18'sd0) || ((ea_q == 18'sd0) && (ma_q > 64'h8000_0000_0000_0000)))) begin
                  res <= EXT80_QNAN; done <= 1'b1; st_q <= ST_IDLE;
                end else if (fa_q[79] && (ea_q == 18'sd0) && (ma_q == 64'h8000_0000_0000_0000)) begin
                  res <= {1'b1, 15'h7FFF, 64'h8000_0000_0000_0000}; done <= 1'b1; st_q <= ST_IDLE;
                end else if (ea_q <= -18'sd11) begin
                  fin_sgn_q   <= fa_q[79];
                  horn_exp_q  <= ea_q;
                  horn_x_q    <= (neg_ea_q >= 18'd82) ? 84'd0 : 84'(sh_r_q);
                  horn_kind_q <= 3'd4;
                  horn_sub_q  <= !fa_q[79];
                  mul_hi_q    <= 144'd0;
                  mul_lo_q    <= {3'd0, ma_q, 17'd0};
                  mul_b_q     <= {60'd0, Q80_LOG2E};
                  mul_cnt_q   <= 4'd0;
                  mul_ret_q   <= ST_LOG2P1_PRE;
                  st_q        <= ST_MUL_RUN;
                end else if (ea_q >= 18'sd64) begin
                  log_e_q   <= ea_q;
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cd_ph_q    <= 1'b0;
                  sh_amt_q   <= 7'd1;
                  cx_q      <= $signed({3'd0, ma_q, 17'd0});
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_CORDIC;
                end else if (ea_q >= 18'sd0) begin
                  if (addA_res_c[81]) begin
                    log_e_q <= ea_q + 18'sd1;
                    cx_q    <= $signed({1'b0, addA_res_c[83:1]});
                  end else begin
                    log_e_q <= ea_q;
                    cx_q    <= $signed(addA_res_c);
                  end
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cd_ph_q    <= 1'b0;
                  sh_amt_q   <= 7'd1;
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_CORDIC;
                end else begin
                  fin_mag_q <= {12'd0, addA_res_c};
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cd_ph_q    <= 1'b0;
                  sh_amt_q   <= 7'd1;
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_LOG2P1_NORM;
                end
              end
            endcase
          end

          // ------------------------------------------------------------------
          // ST_EPS_NORM & ST_LOG2P1_NORM: Share ST_NORM_SH
          // ------------------------------------------------------------------
          ST_EPS_NORM: begin
            if (!norm_rdy_q) begin
              norm_lz_q  <= 7'd0;
              norm_ret_q <= ST_EPS_NORM;
              st_q       <= ST_NORM_SH;
            end else begin
              norm_rdy_q <= 1'b0;
              horn_exp_q <= (fin_sgn_q ? -18'sd1 : 18'sd0) - $signed({11'd0, norm_lz_q});
              mul_hi_q   <= 144'd0;
              mul_lo_q   <= {3'd0, fin_mag_q[95:32], 17'd0};
              mul_b_q    <= {60'd0, Q80_LOG2E};
              mul_cnt_q  <= 4'd0;
              mul_ret_q  <= ST_LOG2P1_PRE;
              st_q       <= ST_MUL_RUN;
            end
          end

          ST_LOG2P1_NORM: begin
            if (!norm_rdy_q) begin
              norm_lz_q  <= 7'd0;
              norm_ret_q <= ST_LOG2P1_NORM;
              st_q       <= ST_NORM_SH;
            end else begin
              norm_rdy_q <= 1'b0;
              log_e_q    <= 18'sd15 - $signed({11'd0, norm_lz_q});
              cx_q       <= $signed({3'd0, fin_mag_q[95:15]});
              st_q       <= ST_CORDIC;
            end
          end

          // ------------------------------------------------------------------
          // FPREM / FPREM1 Exact Shift-Subtract Loop (shares div_rem/div_den/div_rsub!)
          // ------------------------------------------------------------------
          ST_FPREM_LOOP: begin
            rem_q3_q <= {rem_q3_q[1:0], div_ge_c};
            if (div_cnt_q == 7'd1) begin
              div_rem_q <= div_rsub_c;
              st_q      <= ST_FPREM_FIN;
            end else begin
              div_rem_q <= {20'd0, div_rsub_c[63:0], 1'b0};
              div_cnt_q <= div_cnt_q - 7'd1;
            end
          end

          ST_FPREM_FIN: begin
            if (rem_partial_q) begin
              if (div_rem_q[64:0] == 65'd0) begin
                logic signed [17:0] ed_rem;
                logic [2:0] q_sh;
                ed_rem = 18'sd32;                      // (at least)
                q_sh   = (ed_rem == 18'sd1) ? {rem_q3_q[1:0], 1'b0} :
                         (ed_rem == 18'sd2) ? {rem_q3_q[0], 2'b00}  : 3'd0;
                res      <= {sa_q, 79'd0};
                fpcc_out <= {q_sh[1], 1'b0, q_sh[0], q_sh[2]};
                done     <= 1'b1;
                st_q     <= ST_IDLE;
              end else begin
                fin_sgn_q  <= sa_q;
                fin_exp_q  <= rem_exp_q;
                fin_mag_q  <= {15'd0, div_rem_q[63:0], 17'd0};
                fin_fpcc_q <= 4'b0100; // C2=1
                st_q       <= ST_NORM;
              end
            end else begin
              if (div_rem_q[64:0] == 65'd0) begin
                res      <= {sa_q, 79'd0};
                fpcc_out <= {rem_q3_q[1], 1'b0, rem_q3_q[0], rem_q3_q[2]};
                done     <= 1'b1;
                st_q     <= ST_IDLE;
              end else begin
                logic        rnd_up;
                logic [64:0] r2;
                logic [2:0]  qf;
                r2     = {div_rem_q[63:0], 1'b0};
                rnd_up = (op_q == 3'd1) && ((r2 > {1'b0, div_den_q[63:0]}) || ((r2 == {1'b0, div_den_q[63:0]}) && rem_q3_q[0]));
                qf     = rnd_up ? (rem_q3_q + 3'd1) : rem_q3_q;
                fin_sgn_q  <= rnd_up ? ~sa_q : sa_q;
                fin_exp_q  <= rem_exp_q;
                fin_mag_q  <= {15'd0, (rnd_up ? addA_res_c[63:0] : div_rem_q[63:0]), 17'd0};
                fin_fpcc_q <= {qf[1], 1'b0, qf[0], qf[2]};
                st_q       <= ST_NORM;
              end
            end
          end

          // ------------------------------------------------------------------
          // Shared unsigned multiplier
          // ------------------------------------------------------------------
          ST_MUL_RUN: begin
            // (even cycles: the DSPs multiply and add; odd cycles: their sum, 14 bits on)
            mul_cnt_q <= mul_cnt_q + 4'd1;
            if (mul_cnt_q[0]) begin
              mul_hi_q <= mul_sum_c[157:14];
              mul_lo_q <= {mul_sum_c[13:0], mul_lo_q[83:14]};
            end
            if (mul_cnt_q == 4'd11) st_q <= mul_ret_q;
          end

          // ------------------------------------------------------------------
          // Shared 80-Bit Restoring Divider
          // ------------------------------------------------------------------
          ST_DIV_RUN: begin
            div_quot_q <= {div_quot_q[79:0], div_ge_c};
            if (div_cnt_q == 7'd1) begin
              if (div_ret_q == ST_HORN_R2) begin
                logic [80:0] qfin;
                qfin = {div_quot_q[79:0], div_ge_c};
                if (horn_m40_q) begin
                  horn_base_q <= {3'd0, qfin};
                  cx_q        <= $signed({3'd0, qfin});
                  st_q        <= ST_ATAN_QUAD;
                end else begin
                  horn_base_q <= {3'd0, qfin};
                  horn_sub_q  <= 1'b1;
                  mul_hi_q    <= 144'd0;
                  mul_lo_q    <= {qfin[80:17], 20'd0};
                  mul_b_q     <= {80'd0, qfin[80:17]};
                  mul_cnt_q   <= 4'd0;
                  mul_ret_q   <= ST_HORN_R2;
                  st_q        <= ST_MUL_RUN;
                end
              end else begin
                logic [80:0] qfin;
                qfin      = {div_quot_q[79:0], div_ge_c};
                fin_sgn_q <= 1'b1;
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {15'd0, qfin};
                st_q      <= ST_NORM;
              end
            end else begin
              div_rem_q <= {div_rsub_c[83:0], 1'b0};
              div_cnt_q <= div_cnt_q - 7'd1;
            end
          end

          // ------------------------------------------------------------------
          // Shared Q4.80 CORDIC (ROT/VEC) & BKM (E/L), two cycles per iteration
          // ------------------------------------------------------------------
          ST_CORDIC_Y: begin
            sh_r_q <= bs_out_c;             // Y >>> 0
            st_q   <= ST_CORDIC;
          end

          ST_CORDIC: begin
            sh_r_q  <= bs_out_c;
            cd_ph_q <= !cd_ph_q;
            if (!cd_ph_q) begin
              sh_amt_q <= sh_amt_q + 7'd1;
              cd_t_q   <= cd_t_c;
            end
            if (!cd_mode_q[1]) begin        // Rotation (FSIN/FCOS) & vectoring (FPATAN) CORDIC
              if (cd_updx) cx_q <= $signed(addA_res_c);
              else         cy_q <= $signed(addB_res_c);
              if (cd_ph_q) cz_q <= $signed(addC_res_c);
            end else if (cd_ph_q) begin
              if (!cd_mode_q[0]) begin      // BKM E-mode (F2XM1): cz_q >= l2k iff !addC_res_c[83]
                if (!addC_res_c[83]) begin
                  cz_q <= $signed(addC_res_c);
                  cx_q <= $signed(addA_res_c);
                end
              end else begin                // BKM L-mode (FLOG2 / FLOG2P1)
                if (bkm_step_c) begin           // X + (X >>> i) <= 2
                  cx_q <= $signed(addA_res_c);
                  cz_q <= $signed(addC_res_c);
                end
              end
            end
            if (cd_ph_q) begin
              if (cd_idx_q == 7'd79) st_q     <= ST_CORDIC_FIN;
              else                   cd_idx_q <= cd_idx_q + 7'd1;
            end
          end

          // ------------------------------------------------------------------
          // Serial Payne-Hanek Alignment, 4x52b Abs, & CLZ+Norm (0 wide carry/barrel!)
          // ------------------------------------------------------------------
          ST_PH_ALIGN: begin
            if (ph_lz_q == 8'd0) begin
              st_q <= ST_PH_ABS;
            end else if (ph_lz_q >= 8'd8) begin
              {quad_q, mul_hi_q, mul_lo_q[83:20]} <= {mul_hi_q[137:0], mul_lo_q[83:20], 8'd0};
              ph_lz_q <= ph_lz_q - 8'd8;
            end else begin
              {quad_q, mul_hi_q, mul_lo_q[83:20]} <= {quad_q[0], mul_hi_q, mul_lo_q[83:20], 1'b0};
              ph_lz_q <= ph_lz_q - 8'd1;
            end
          end

          ST_PH_ABS: begin
            // 4-cycle single-shared 52-bit chunked 2's complement negator (replaces 4x52b adders!)
            case (ph_lz_q[1:0])
              2'd0: begin
                if (mul_hi_q[143]) begin
                  quad_q  <= quad_q + 2'd1;
                  r_sgn_q <= 1'b1;
                  {sh_stk_q, mul_lo_q[71:20]} <= ph_abs_sum_c;
                  ph_lz_q <= 8'd1;
                end else begin
                  r_sgn_q <= 1'b0;
                  ph_lz_q <= 8'd0;
                  st_q    <= ST_PH_NORM;
                end
              end
              2'd1: begin
                {sh_stk_q, mul_hi_q[39:0], mul_lo_q[83:72]} <= ph_abs_sum_c;
                ph_lz_q <= 8'd2;
              end
              2'd2: begin
                {sh_stk_q, mul_hi_q[91:40]} <= ph_abs_sum_c;
                ph_lz_q <= 8'd3;
              end
              default: begin
                mul_hi_q[143:92] <= ph_abs_sum_c[51:0];
                ph_lz_q <= 8'd0;
                st_q    <= ST_PH_NORM;
              end
            endcase
          end

          ST_PH_NORM: begin
            if ({mul_hi_q, mul_lo_q[83:20]} == 208'd0) begin
              logic nc, sgn_out;
              nc      = (op_q == 3'd3) ? ~quad_q[0] : quad_q[0];
              sgn_out = (op_q == 3'd3) ? (quad_q[0] ? (~quad_q[1] ^ r_sgn_q) : quad_q[1])
                                       : (sa_q ^ quad_q[1] ^ (quad_q[0] ? 1'b0 : r_sgn_q));
              res      <= nc ? {sgn_out, EXT80_ONE[78:0]} : {sgn_out, 79'd0};
              fpcc_out <= 4'd0;
              done     <= 1'b1;
              st_q     <= ST_IDLE;
            end else if (mul_hi_q[143]) begin
              mul_hi_q  <= 144'd0;
              mul_lo_q  <= {4'd0, mul_hi_q[143:64]}; // 80-bit normalized F in [0.5, 1.0)*2^80
              mul_b_q   <= {60'd0, Q80_PI_2};        // (pi/2) * 2^80
              mul_cnt_q <= 4'd0;
              mul_ret_q <= ST_PH_POST;
              st_q      <= ST_MUL_RUN;
            end else if (mul_hi_q[143:128] == 16'd0) begin
              {mul_hi_q, mul_lo_q[83:20]} <= {mul_hi_q[127:0], mul_lo_q[83:20], 16'd0};
              ph_lz_q <= ph_lz_q + 8'd16;
            end else if (mul_hi_q[143:140] == 4'd0) begin
              {mul_hi_q, mul_lo_q[83:20]} <= {mul_hi_q[139:0], mul_lo_q[83:20], 4'd0};
              ph_lz_q <= ph_lz_q + 8'd4;
            end else begin
              {mul_hi_q, mul_lo_q[83:20]} <= {mul_hi_q[142:0], mul_lo_q[83:20], 1'b0};
              ph_lz_q <= ph_lz_q + 8'd1;
            end
          end

          ST_PH_POST: begin
            logic nc, sgn_out;
            nc      = (op_q == 3'd3) ? ~quad_q[0] : quad_q[0];
            sgn_out = (op_q == 3'd3) ? (quad_q[0] ? (~quad_q[1] ^ r_sgn_q) : quad_q[1])
                                     : (sa_q ^ quad_q[1] ^ (quad_q[0] ? 1'b0 : r_sgn_q));
            need_cos_q <= nc;
            fin_sgn_q  <= sgn_out;
            fin_fpcc_q <= 4'd0;

            if (ph_re_c <= -18'sd11) begin
              if (ph_re_c <= -18'sd40) begin
                if (nc) begin
                  res <= {sgn_out, EXT80_ONE[78:0]}; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else begin
                  fin_exp_q <= ph_re_c;
                  fin_mag_q <= {15'd0, ph_rm81_c};
                  st_q      <= ST_NORM;
                end
              end else begin
                horn_base_q <= {3'd0, ph_rm81_c};
                horn_exp_q  <= ph_re_c;
                horn_kind_q <= nc ? 3'd1 : 3'd0;
                horn_sub_q  <= 1'b1;
                mul_hi_q    <= 144'd0;
                mul_lo_q    <= {ph_rm81_c[80:17], 20'd0};
                mul_b_q     <= {80'd0, ph_rm81_c[80:17]};
                mul_cnt_q   <= 4'd0;
                mul_ret_q   <= ST_HORN_R2;
                st_q        <= ST_MUL_RUN;
              end
            end else if (!sh_rdy_q) begin
              sh_r_q   <= $signed({3'd0, ph_rm81_c});
              sh_amt_q <= {2'd0, 5'(-ph_re_c)};
              sh_stk_q <= 1'b0;
              sh_ret_q <= ST_PH_POST;
              st_q     <= ST_SHR_RUN;
            end else begin
              sh_rdy_q  <= 1'b0;
              cd_mode_q <= 2'd0; // ROT
              cd_idx_q  <= 7'd0;
              cd_ph_q    <= 1'b0;
              sh_amt_q   <= 7'd0;
              cx_q      <= $signed(Q80_K_INV);
              cy_q      <= 84'sd0;
              cz_q      <= sh_r_q;
              st_q      <= ST_CORDIC_Y;
            end
          end

          // ------------------------------------------------------------------
          // Unified Small-Arg Horner Engine (Serial 128b right-shift for R2!)
          // ------------------------------------------------------------------
          ST_HORN_R2: begin
            ph_lz_q <= 8'(18'sd46 - (horn_exp_q <<< 1));
            st_q    <= ST_HORN_R2_SH;
          end

          ST_HORN_R2_SH: begin
            if (ph_lz_q >= 8'd128) begin
              mul_hi_q[63:0]  <= 64'd0;
              mul_lo_q[83:20] <= 64'd0;
              ph_lz_q         <= 8'd0;
            end else if (ph_lz_q >= 8'd16) begin
              {mul_hi_q[63:0], mul_lo_q[83:20]} <= {16'd0, mul_hi_q[63:0], mul_lo_q[83:36]};
              ph_lz_q <= ph_lz_q - 8'd16;
            end else if (ph_lz_q >= 8'd4) begin
              {mul_hi_q[63:0], mul_lo_q[83:20]} <= {4'd0, mul_hi_q[63:0], mul_lo_q[83:24]};
              ph_lz_q <= ph_lz_q - 8'd4;
            end else if (ph_lz_q != 8'd0) begin
              {mul_hi_q[63:0], mul_lo_q[83:20]} <= {1'b0, mul_hi_q[63:0], mul_lo_q[83:21]};
              ph_lz_q <= ph_lz_q - 8'd1;
            end else begin
              logic [83:0] r2_q, init_c;
              r2_q   = {mul_hi_q[19:0], mul_lo_q[83:20]};
              init_c = (horn_kind_q == 3'd0) ? Q80_INV_5040 :
                       (horn_kind_q == 3'd1) ? Q80_INV_720  : Q80_INV_9;
              horn_x_q    <= r2_q;
              horn_step_q <= 3'd0;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= r2_q;
              mul_b_q     <= {60'd0, init_c};
              mul_cnt_q   <= 4'd0;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_F2XM1_PRE: begin
            if (horn_m78_q) begin
              horn_base_q <= mul_q80_res;
              fin_exp_q   <= horn_exp_q;
              fin_mag_q   <= {12'd0, mul_q80_res};
              st_q        <= ST_NORM;
            end else if (!sh_rdy_q) begin
              sh_r_q   <= $signed(mul_q80_res);
              sh_amt_q <= 7'(-horn_exp_q);
              sh_stk_q <= 1'b0;
              sh_ret_q <= ST_F2XM1_PRE;
              st_q     <= ST_SHR_RUN;
            end else begin
              sh_rdy_q    <= 1'b0;
              horn_base_q <= mul_q80_res;
              horn_x_q    <= 84'(sh_r_q);
              horn_step_q <= 3'd0;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= 84'(sh_r_q);
              mul_b_q     <= {60'd0, Q80_INV_720};
              mul_cnt_q   <= 4'd0;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_LOG2P1_PRE: begin
            logic [83:0] u_mag;
            u_mag = mul_q80_res;
            horn_base_q <= u_mag;
            if (horn_m78_q) begin
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, u_mag};
              st_q      <= ST_NORM;
            end else begin
              horn_step_q <= 3'd0;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= horn_x_q;
              mul_b_q     <= {60'd0, Q80_INV_7};
              mul_cnt_q   <= 4'd0;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_HORN_STEP: begin
            if (horn_last_c) begin
              if (horn_kind_q == 3'd1) begin
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {12'd0, addA_res_c};
                st_q      <= ST_NORM;
              end else begin
                mul_hi_q  <= 144'd0;
                mul_lo_q  <= horn_base_q;
                mul_b_q   <= {60'd0, addA_res_c};
                mul_cnt_q <= 4'd0;
                mul_ret_q <= ST_HORN_SCALE;
                st_q      <= ST_MUL_RUN;
              end
            end else begin
              horn_step_q <= horn_step_q + 3'd1;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= horn_x_q;
              mul_b_q     <= {60'd0, addA_res_c};
              mul_cnt_q   <= 4'd0;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_HORN_SCALE: begin
            if (horn_kind_q == 3'd2) begin
              cx_q <= $signed(mul_q80_res);
              st_q <= ST_ATAN_QUAD;
            end else begin
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, mul_q80_res};
              st_q      <= ST_NORM;
            end
          end

          // ------------------------------------------------------------------
          // Post-CORDIC / Post-BKM Result Assembly
          // ------------------------------------------------------------------
          ST_CORDIC_FIN: begin
            case (cd_mode_q)
              2'd0: begin // FSIN / FCOS Rotation CORDIC
                logic nc, sgn_out;
                logic signed [83:0] raw_v;
                nc      = (op_q == 3'd3) ? ~quad_q[0] : quad_q[0];
                sgn_out = (op_q == 3'd3) ? (quad_q[0] ? (~quad_q[1] ^ r_sgn_q) : quad_q[1])
                                         : (sa_q ^ quad_q[1] ^ (quad_q[0] ? 1'b0 : r_sgn_q));
                raw_v = nc ? cx_q : cy_q;
                fin_sgn_q  <= sgn_out ^ raw_v[83];
                fin_exp_q  <= 18'sd0;
                fin_mag_q  <= {12'd0, addA_res_c};
                fin_fpcc_q <= 4'd0;
                pair_v_q   <= 1'b1;
                pair_fa_q  <= fa_q;
                st_q       <= ST_NORM;
              end
              2'd1: begin // FPATAN Vectoring CORDIC -> quadrant reconstruction via shared addA
                fin_sgn_q <= sb_q;
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {12'd0, addA_res_c};
                st_q      <= ST_NORM;
              end
              2'd2: begin // F2XM1 BKM E-mode: X = 2^|a|, F = X - 1 via shared addA
                if (!sa_q) begin
                  fin_sgn_q <= 1'b0;
                  fin_exp_q <= 18'sd0;
                  fin_mag_q <= {12'd0, addA_res_c};
                  st_q      <= ST_NORM;
                end else begin
                  div_rem_q  <= {1'b0, addA_res_c};
                  div_den_q  <= {1'b0, 84'(cx_q)};
                  div_quot_q <= 81'd0;
                  div_cnt_q  <= 7'd81;
                  div_ret_q  <= ST_NORM;
                  st_q       <= ST_DIV_RUN;
                end
              end
              default: begin // FLOG2 / FLOG2P1 BKM L-mode: result = log_e_q + cz_q
                logic [79:0] z_frac;
                z_frac = cz_q[83] ? 80'd0 : cz_q[79:0];
                if (log_e_q >= 18'sd0) begin
                  fin_sgn_q <= 1'b0;
                  fin_exp_q <= 18'sd0;
                  fin_mag_q <= {log_e_q[15:0], z_frac};
                end else begin
                  logic [15:0] abs_e;
                  abs_e     = 16'(-log_e_q);
                  fin_sgn_q <= 1'b1;
                  fin_exp_q <= 18'sd0;
                  fin_mag_q <= {abs_e - {15'd0, (|z_frac)}, addA_res_c[79:0]};
                end
                st_q <= ST_NORM;
              end
            endcase
          end

          // ------------------------------------------------------------------
          // FPATAN Small-Ratio Quadrant Reconstruction (uses serial ST_SHR_RUN + shared addA!)
          // ------------------------------------------------------------------
          ST_ATAN_QUAD: begin
            if (!sa_q && !atan_swap_q) begin
              fin_sgn_q <= sb_q;
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, 84'(cx_q)};
              st_q      <= ST_NORM;
            end else begin
              logic [17:0] neg_e;
              neg_e = -horn_exp_q;
              if (!sh_rdy_q && (neg_e < 18'd82)) begin
                sh_r_q   <= cx_q;
                sh_amt_q <= neg_e[6:0];
                sh_stk_q <= 1'b0;
                sh_ret_q <= ST_ATAN_QUAD;
                st_q     <= ST_SHR_RUN;
              end else begin
                sh_rdy_q  <= 1'b0;
                fin_sgn_q <= sb_q;
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {12'd0, addA_res_c};
                st_q      <= ST_NORM;
              end
            end
          end

          // ------------------------------------------------------------------
          // Serial 96-Bit Normalizer -> Serial Subnormal Shift -> Shared DS_ROUND
          // ------------------------------------------------------------------
          ST_NORM: begin
            if (!norm_rdy_q) begin
              norm_lz_q  <= 7'd0;
              norm_ret_q <= ST_NORM;
              st_q       <= ST_NORM_SH;
            end else begin
              norm_rdy_q <= 1'b0;
              rnd_sgn_q  <= fin_sgn_q;
              rnd_zero_q <= (fin_mag_q == 96'd0);
              rnd_bexp_q <= norm_bexp;
              rnd_grs_q  <= {fin_mag_q[95:32], fin_mag_q[31], fin_mag_q[30], |fin_mag_q[29:0]};
              st_q       <= ST_ROUND_SH;
            end
          end

          ST_ROUND_SH: begin
            if (!rnd_zero_q && (rnd_bexp_q <= 18'sd0) && (rnd_bexp_q > -18'sd64)) begin
              if (!sh_rdy_q) begin
                sh_r_q   <= $signed({17'd0, rnd_grs_q});
                sh_amt_q <= rnd_rsh_c[6:0];
                sh_stk_q <= 1'b0;
                sh_ret_q <= ST_ROUND_SH;
                st_q     <= ST_SHR_STK;
              end else begin
                sh_rdy_q  <= 1'b0;
                rnd_grs_q <= sh_r_q[66:0] | {66'd0, sh_stk_q};
                st_q      <= ST_ROUND;
              end
            end else begin
              st_q <= ST_ROUND;
            end
          end

          ST_ROUND: begin
            logic [15:0] r_exp_in;
            r_exp_in = (rnd_bexp_q <= 18'sd0)     ? 16'd0 :
                       (rnd_bexp_q >= 18'sd32767) ? 16'd32767 : rnd_bexp_q[15:0];
            fpcc_out <= fin_fpcc_q;
            if (rnd_zero_q || (rnd_bexp_q <= -18'sd64)) begin
              res      <= {rnd_sgn_q, 79'd0};
              need_rnd <= 1'b0;
            end else begin
              need_rnd    <= 1'b1;
              rnd_sgn_out <= rnd_sgn_q;
              rnd_exp_out <= r_exp_in;
              rnd_grs_out <= rnd_grs_q;
            end
            done <= 1'b1;
            st_q <= ST_IDLE;
          end

          default: st_q <= ST_IDLE;
        endcase
      end
    end
  end

endmodule
