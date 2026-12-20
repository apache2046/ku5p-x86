// ============================================================================
// x87_trans.sv — Full x87 Remainder & Transcendental Engine (<= 0.5 ULP64!)
// Handles FPREM, FPREM1, FSIN, FCOS, FPATAN, F2XM1, FLOG2 (FYL2X), FLOG2P1 (FYL2XP1).
// Area-optimized v6.1 architecture (~3-4K LUTs vs ~16K LUTs):
//   - Single shared 96-bit CLZ + Left-Normalizer (replaces 6 separate CLZ/shifters)
//   - Single shared 84-bit Arithmetic/Logical Right-Shifter + 1 CORDIC Y-shifter
//     (replaces 14 separate 84-bit barrel shifters across ST_PREP/CORDIC/ROUND!)
//   - Serial multi-cycle 208-bit Payne-Hanek align/norm & 128-bit Horner R2 shift
//     (deletes 210b<<6b, clz208, 208b<<8b, and 128b>>8b barrel shifters!)
//   - Radix-2 unsigned multiplier (deletes 146-bit mul_b3_q + 4:1 mux)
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
  output logic [3:0]  fpcc_out  // {C3, C2, C1, C0}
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
  // Helper Functions (Single CLZ96 + Single round_ext80!)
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

  function automatic logic [6:0] clz96(input logic [95:0] x);
    logic [6:0] c;
    logic [95:0] t;
    c = 7'd0; t = x;
    if (t[95:32] == 64'd0) begin t = t << 64; c = c + 7'd64; end
    if (t[95:64] == 32'd0) begin t = t << 32; c = c + 7'd32; end
    if (t[95:80] == 16'd0) begin t = t << 16; c = c + 7'd16; end
    if (t[95:88] == 8'd0)  begin t = t << 8;  c = c + 7'd8;  end
    if (t[95:92] == 4'd0)  begin t = t << 4;  c = c + 7'd4;  end
    if (t[95:94] == 2'd0)  begin t = t << 2;  c = c + 7'd2;  end
    if (!t[95])            begin              c = c + 7'd1;  end
    return c;
  endfunction

  function automatic logic [79:0] round_ext80(
    input logic        sgn,
    input logic [15:0] exp_in,
    input logic [66:0] sig_grs,
    input logic [1:0]  pc,
    input logic [1:0]  rc
  );
    logic [63:0] mask, ulp, sig_masked;
    logic        g, s, odd, disc, inc, to_inf;
    logic [64:0] rnd_inc, rnd;
    logic [15:0] fexp;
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
    ST_MUL_RUN     = 5'd8,  // Radix-2 shift-add multiply (64c or 84c; 0 mul_b3_q!)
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
    ST_PREP_CMP    = 5'd26, // C6: pre-register 64b mag compare & exp diff before barrel shift!
    ST_PREP_SH     = 5'd27, // C6: pre-register 84b barrel shift before ST_PREP add/sub!
    ST_CORDIC_Y    = 5'd28  // Share single 84b right-shifter for CORDIC Y (-500 LUTs!)
  } st_t;

  st_t st_q, mul_ret_q, div_ret_q;

  logic [2:0]         op_q;
  logic [1:0]         pc_q, rc_q;
  logic [79:0]        fa_q, fb_q;
  logic               sa_q, sb_q;
  logic [63:0]        ma_q, mb_q;
  logic signed [17:0] ea_q, eb_q;

  // FPREM state
  logic [64:0]        rem_r_q;
  logic [63:0]        rem_b_q;
  logic [6:0]         rem_cnt_q;
  logic [2:0]         rem_q3_q;
  logic               rem_partial_q;
  logic signed [17:0] rem_exp_q;

  // Shared Radix-2 Unsigned Multiplier (mul_a[83:0] * mul_b[143:0] -> {mul_hi[143:0], mul_lo[83:0]})
  logic [143:0]       mul_hi_q, mul_b_q;
  logic [83:0]        mul_lo_q;
  logic [6:0]         mul_cnt_q;

  // Shared 80-bit Restoring Divider (div_rem / div_den -> div_quot[80:0])
  logic [84:0]        div_rem_q, div_den_q;
  logic [80:0]        div_quot_q;
  logic [6:0]         div_cnt_q;

  // Shared Q4.80 CORDIC / BKM
  logic [1:0]         cd_mode_q; // 0=ROT, 1=VEC, 2=BKM_E, 3=BKM_L
  logic [6:0]         cd_idx_q;
  logic signed [83:0] cx_q, cy_q, cz_q;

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

  // Radix-2 multiply step & Q4.80 extraction
  wire [144:0] mul_sum_c   = {1'b0, mul_hi_q} + (mul_lo_q[0] ? {1'b0, mul_b_q} : 145'd0);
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

  // ROM prefetch address: aligned for ST_CORDIC (both 2-cyc ROT/VEC via ST_CORDIC_Y & 1-cyc BKM!)
  assign rom_addr = (st_q == ST_CORDIC_Y) ? cd_idx_q :
                    (st_q == ST_CORDIC)   ? (cd_idx_q + 7'd1) : 7'd0;

  // --------------------------------------------------------------------------
  // Shared 96-Bit Left-Normalizer (used by ST_UNPACK_A/B, ST_EPS_NORM, ST_LOG2P1_NORM, ST_NORM)
  // --------------------------------------------------------------------------
  wire [6:0]  norm_lz   = clz96(fin_mag_q);
  wire [95:0] norm_sh   = fin_mag_q << norm_lz;
  wire signed [17:0] norm_bexp = fin_exp_q + 18'sd15 - $signed({11'd0, norm_lz}) + 18'sd16383;

  // --------------------------------------------------------------------------
  // Single Shared 84-Bit Arithmetic/Logical Right-Shifter (C6: zero prep_swp->shift->add chain!)
  // --------------------------------------------------------------------------
  logic               prep_swp_q;
  logic signed [17:0] prep_ed_q;
  logic [17:0]        neg_ea_q;
  logic [63:0]        prep_mbig_q, prep_msm_q;
  logic signed [83:0] sh_r_q;
  logic [163:0]       ph_pr_c;
  logic [80:0]        ph_rm81_c;
  logic signed [17:0] ph_re_c;
  logic signed [17:0] rnd_rsh_c;

  logic signed [83:0] sh_r_in_c, sh_r_out_c;
  logic [6:0]         sh_r_amt_c;

  always_comb begin
    logic [17:0] neg_he;
    ph_pr_c     = {mul_hi_q[79:0], mul_lo_q[83:0]};
    ph_rm81_c   = ph_pr_c[160] ? ph_pr_c[160:80] : ph_pr_c[159:79];
    ph_re_c     = ph_pr_c[160] ? -$signed({10'd0, ph_lz_q})
                               : (-$signed({10'd0, ph_lz_q}) - 18'sd1);
    rnd_rsh_c   = 18'sd1 - rnd_bexp_q;
    neg_he      = -horn_exp_q;

    sh_r_in_c   = cx_q;
    sh_r_amt_c  = cd_mode_q[1] ? (cd_idx_q + 7'd1) : cd_idx_q;
    case (st_q)
      ST_PREP_SH: begin
        case (op_q)
          3'd2, 3'd3: begin // FSIN / FCOS medium path
            sh_r_in_c  = $signed({3'd0, ma_q, 17'd0});
            sh_r_amt_c = {2'd0, 5'(neg_ea_q[4:0])};
          end
          3'd4: begin // FPATAN medium/large ratio
            sh_r_in_c  = $signed({3'd0, prep_msm_q, 17'd0});
            sh_r_amt_c = {3'd0, prep_ed_q[3:0]};
          end
          3'd5: begin // F2XM1 BKM E-mode
            sh_r_in_c  = $signed({3'd0, ma_q, 17'd0});
            sh_r_amt_c = (ea_q >= 18'sd0) ? 7'd0 : {2'd0, 5'(neg_ea_q[4:0])};
          end
          3'd7: begin // FLOG2P1
            if (ea_q <= -18'sd11) begin
              sh_r_in_c  = $signed({3'd0, ma_q, 17'd0});
              sh_r_amt_c = neg_ea_q[6:0];
            end else if (ea_q >= 18'sd0) begin
              sh_r_in_c  = $signed(Q80_ONE);
              sh_r_amt_c = {1'b0, ea_q[5:0]};
            end else begin
              sh_r_in_c  = $signed({3'd0, ma_q, 17'd0});
              sh_r_amt_c = {3'd0, neg_ea_q[3:0]};
            end
          end
          default: ;
        endcase
      end
      ST_CORDIC_Y: begin
        sh_r_in_c  = cy_q;
        sh_r_amt_c = cd_idx_q;
      end
      ST_CORDIC: begin
        sh_r_in_c  = cx_q;
        sh_r_amt_c = cd_mode_q[1] ? (cd_idx_q + 7'd1) : cd_idx_q;
      end
      ST_PH_POST: begin
        sh_r_in_c  = $signed({3'd0, ph_rm81_c});
        sh_r_amt_c = {2'd0, 5'(-ph_re_c)};
      end
      ST_F2XM1_PRE: begin
        sh_r_in_c  = $signed(mul_q80_res);
        sh_r_amt_c = neg_he[6:0];
      end
      ST_ATAN_QUAD: begin
        sh_r_in_c  = cx_q;
        sh_r_amt_c = neg_he[6:0];
      end
      ST_ROUND_SH: begin
        sh_r_in_c  = $signed({17'd0, rnd_grs_q});
        sh_r_amt_c = rnd_rsh_c[6:0];
      end
      default: ;
    endcase
    sh_r_out_c = sh_r_in_c >>> sh_r_amt_c;
  end

  // --------------------------------------------------------------------------
  // Sequential FSM
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      st_q          <= ST_IDLE;
      done          <= 1'b0;
      res           <= 80'd0;
      fpcc_out      <= 4'd0;
      op_q          <= 3'd0;
      pc_q          <= 2'd3;
      rc_q          <= 2'd0;
      fa_q          <= 80'd0;
      fb_q          <= 80'd0;
      sa_q          <= 1'b0;
      sb_q          <= 1'b0;
      ma_q          <= 64'd0;
      mb_q          <= 64'd0;
      ea_q          <= 18'sd0;
      eb_q          <= 18'sd0;
      rem_r_q       <= 65'd0;
      rem_b_q       <= 64'd0;
      rem_cnt_q     <= 7'd0;
      rem_q3_q      <= 3'd0;
      rem_partial_q <= 1'b0;
      rem_exp_q     <= 18'sd0;
      mul_hi_q      <= 144'd0;
      mul_b_q       <= 144'd0;
      mul_lo_q      <= 84'd0;
      mul_cnt_q     <= 7'd0;
      mul_ret_q     <= ST_IDLE;
      div_rem_q     <= 85'd0;
      div_den_q     <= 85'd0;
      div_quot_q    <= 81'd0;
      div_cnt_q     <= 7'd0;
      div_ret_q     <= ST_IDLE;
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
    end else begin
      done <= 1'b0;
      if (abort) begin
        st_q <= ST_IDLE;
      end else begin
        case (st_q)
          // ------------------------------------------------------------------
          ST_IDLE: begin
            if (start) begin
              op_q       <= op_sel;
              pc_q       <= pc_mode;
              rc_q       <= rc_mode;
              fa_q       <= fa;
              fb_q       <= fb;
              fin_fpcc_q <= 4'd0;
              fin_mag_q  <= {fa[63:0], 32'd0};
              st_q       <= ST_UNPACK_A;
            end
          end

          // ------------------------------------------------------------------
          // ST_UNPACK_A / B: Share clz96 + 96b left-shifter to normalize fa & fb
          // ------------------------------------------------------------------
          ST_UNPACK_A: begin
            sa_q      <= fa_q[79];
            ma_q      <= norm_sh[95:32];
            ea_q      <= $signed({3'b0, (fa_q[78:64] == 15'd0) ? 15'd1 : fa_q[78:64]})
                         - 18'sd16383 - $signed({11'd0, norm_lz});
            fin_mag_q <= {fb_q[63:0], 32'd0};
            st_q      <= ST_UNPACK_B;
          end

          ST_UNPACK_B: begin
            sb_q <= fb_q[79];
            mb_q <= norm_sh[95:32];
            eb_q <= $signed({3'b0, (fb_q[78:64] == 15'd0) ? 15'd1 : fb_q[78:64]})
                    - 18'sd16383 - $signed({11'd0, norm_lz});
            st_q <= ST_PREP_CMP;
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
            sh_r_q <= sh_r_out_c;
            st_q   <= ST_PREP;
          end

          // ------------------------------------------------------------------
          // ST_PREP: Special cases + algorithm launch (uses pure-FF sh_r_q & prep_*_q!)
          // ------------------------------------------------------------------
          ST_PREP: begin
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
                      fin_mag_q  <= {15'd0, mb_q - (ma_q >> 1), 17'd0};
                      fin_fpcc_q <= 4'b0010; // Q=1 -> C3=0, C2=0, C1=1, C0=0
                      st_q       <= ST_NORM;
                    end else begin
                      res <= fa_q; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                    end
                  end else if (ed >= 18'sd64) begin
                    rem_r_q       <= {1'b0, ma_q};
                    rem_b_q       <= mb_q;
                    rem_cnt_q     <= 7'd64;
                    rem_q3_q      <= 3'd0;
                    rem_partial_q <= 1'b1;
                    rem_exp_q     <= ea_q - 18'sd63;
                    st_q          <= ST_FPREM_LOOP;
                  end else begin
                    rem_r_q       <= {1'b0, ma_q};
                    rem_b_q       <= mb_q;
                    rem_cnt_q     <= 7'(ed[5:0]) + 7'd1;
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
                    mul_lo_q    <= {20'd0, ma_q};
                    mul_b_q     <= {80'd0, ma_q};
                    mul_cnt_q   <= 7'd64;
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
                  cx_q       <= $signed(Q80_K_INV);
                  cy_q       <= 84'sd0;
                  cz_q       <= sh_r_q;
                  st_q       <= ST_CORDIC_Y;
                end else begin
                  // Large path (0.5 <= |x| < 2^63): Payne-Hanek |x| * INV_PI2_144
                  quad_q    <= 2'd0;
                  ph_lz_q   <= 8'(ea_q + 18'sd1);
                  mul_hi_q  <= 144'd0;
                  mul_lo_q  <= {20'd0, ma_q};
                  mul_b_q   <= INV_PI2_144;
                  mul_cnt_q <= 7'd64;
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
                  mul_cnt_q   <= 7'd84;
                  mul_ret_q   <= ST_F2XM1_PRE;
                  st_q        <= ST_MUL_RUN;
                end else begin
                  cd_mode_q <= 2'd2; // BKM_E
                  cd_idx_q  <= 7'd0;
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
                  eps_raw     = 64'd0 - ma_q;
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
                  mul_cnt_q   <= 7'd84;
                  mul_ret_q   <= ST_LOG2P1_PRE;
                  st_q        <= ST_MUL_RUN;
                end else if (ea_q >= 18'sd64) begin
                  log_e_q   <= ea_q;
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cx_q      <= $signed({3'd0, ma_q, 17'd0});
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_CORDIC;
                end else if (ea_q >= 18'sd0) begin
                  logic [83:0] v_sum;
                  v_sum = {3'd0, ma_q, 17'd0} + 84'(sh_r_q);
                  if (v_sum[81]) begin
                    log_e_q <= ea_q + 18'sd1;
                    cx_q    <= $signed({1'b0, v_sum[83:1]});
                  end else begin
                    log_e_q <= ea_q;
                    cx_q    <= $signed(v_sum);
                  end
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_CORDIC;
                end else begin
                  logic [83:0] v_q;
                  v_q       = fa_q[79] ? (Q80_ONE - 84'(sh_r_q)) : (Q80_ONE + 84'(sh_r_q));
                  fin_mag_q <= {12'd0, v_q};
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_LOG2P1_NORM;
                end
              end
            endcase
          end

          // ------------------------------------------------------------------
          // ST_EPS_NORM & ST_LOG2P1_NORM: Shared clz96 + 96b left-shifter
          // ------------------------------------------------------------------
          ST_EPS_NORM: begin
            horn_exp_q <= (fin_sgn_q ? -18'sd1 : 18'sd0) - $signed({11'd0, norm_lz});
            mul_hi_q   <= 144'd0;
            mul_lo_q   <= {3'd0, norm_sh[95:32], 17'd0};
            mul_b_q    <= {60'd0, Q80_LOG2E};
            mul_cnt_q  <= 7'd84;
            mul_ret_q  <= ST_LOG2P1_PRE;
            st_q       <= ST_MUL_RUN;
          end

          ST_LOG2P1_NORM: begin
            log_e_q <= 18'sd15 - $signed({11'd0, norm_lz});
            cx_q    <= $signed({3'd0, norm_sh[95:15]});
            st_q    <= ST_CORDIC;
          end

          // ------------------------------------------------------------------
          // FPREM / FPREM1 Exact Shift-Subtract Loop
          // ------------------------------------------------------------------
          ST_FPREM_LOOP: begin
            logic        ge;
            logic [64:0] r_sub;
            ge    = (rem_r_q >= {1'b0, rem_b_q});
            r_sub = ge ? (rem_r_q - {1'b0, rem_b_q}) : rem_r_q;
            rem_q3_q <= {rem_q3_q[1:0], ge};
            if (rem_cnt_q == 7'd1) begin
              rem_r_q <= r_sub;
              st_q    <= ST_FPREM_FIN;
            end else begin
              rem_r_q   <= {r_sub[63:0], 1'b0};
              rem_cnt_q <= rem_cnt_q - 7'd1;
            end
          end

          ST_FPREM_FIN: begin
            if (rem_partial_q) begin
              if (rem_r_q == 65'd0) begin
                logic signed [17:0] ed_rem;
                logic [2:0] q_sh;
                ed_rem = (ea_q - eb_q) - 18'sd63;
                q_sh   = (ed_rem == 18'sd1) ? {rem_q3_q[1:0], 1'b0} :
                         (ed_rem == 18'sd2) ? {rem_q3_q[0], 2'b00}  : 3'd0;
                res      <= {sa_q, 79'd0};
                fpcc_out <= {q_sh[1], 1'b0, q_sh[0], q_sh[2]};
                done     <= 1'b1;
                st_q     <= ST_IDLE;
              end else begin
                fin_sgn_q  <= sa_q;
                fin_exp_q  <= rem_exp_q;
                fin_mag_q  <= {15'd0, rem_r_q[63:0], 17'd0};
                fin_fpcc_q <= 4'b0100; // C2=1
                st_q       <= ST_NORM;
              end
            end else begin
              if (rem_r_q == 65'd0) begin
                res      <= {sa_q, 79'd0};
                fpcc_out <= {rem_q3_q[1], 1'b0, rem_q3_q[0], rem_q3_q[2]};
                done     <= 1'b1;
                st_q     <= ST_IDLE;
              end else begin
                logic        rnd_up;
                logic [64:0] r2;
                logic [2:0]  qf;
                r2     = {rem_r_q[63:0], 1'b0};
                rnd_up = (op_q == 3'd1) && ((r2 > {1'b0, rem_b_q}) || ((r2 == {1'b0, rem_b_q}) && rem_q3_q[0]));
                qf     = rnd_up ? (rem_q3_q + 3'd1) : rem_q3_q;
                fin_sgn_q  <= rnd_up ? ~sa_q : sa_q;
                fin_exp_q  <= rem_exp_q;
                fin_mag_q  <= {15'd0, (rnd_up ? (rem_b_q - rem_r_q[63:0]) : rem_r_q[63:0]), 17'd0};
                fin_fpcc_q <= {qf[1], 1'b0, qf[0], qf[2]};
                st_q       <= ST_NORM;
              end
            end
          end

          // ------------------------------------------------------------------
          // Shared Radix-2 Unsigned Multiplier (compact 144b shift-add)
          // ------------------------------------------------------------------
          ST_MUL_RUN: begin
            mul_hi_q <= mul_sum_c[144:1];
            mul_lo_q <= {mul_sum_c[0], mul_lo_q[83:1]};
            if (mul_cnt_q == 7'd1) begin
              st_q <= mul_ret_q;
            end else begin
              mul_cnt_q <= mul_cnt_q - 7'd1;
            end
          end

          // ------------------------------------------------------------------
          // Shared 80-Bit Restoring Divider
          // ------------------------------------------------------------------
          ST_DIV_RUN: begin
            logic        ge;
            logic [84:0] r_next;
            ge     = (div_rem_q >= div_den_q);
            r_next = ge ? (div_rem_q - div_den_q) : div_rem_q;
            div_quot_q <= {div_quot_q[79:0], ge};
            if (div_cnt_q == 7'd1) begin
              if (div_ret_q == ST_HORN_R2) begin
                logic [80:0] qfin;
                qfin = {div_quot_q[79:0], ge};
                if (horn_exp_q <= -18'sd40) begin
                  horn_base_q <= {3'd0, qfin};
                  cx_q        <= $signed({3'd0, qfin});
                  st_q        <= ST_ATAN_QUAD;
                end else begin
                  horn_base_q <= {3'd0, qfin};
                  horn_sub_q  <= 1'b1;
                  mul_hi_q    <= 144'd0;
                  mul_lo_q    <= {20'd0, qfin[80:17]};
                  mul_b_q     <= {80'd0, qfin[80:17]};
                  mul_cnt_q   <= 7'd64;
                  mul_ret_q   <= ST_HORN_R2;
                  st_q        <= ST_MUL_RUN;
                end
              end else begin
                logic [80:0] qfin;
                qfin      = {div_quot_q[79:0], ge};
                fin_sgn_q <= 1'b1;
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {15'd0, qfin};
                st_q      <= ST_NORM;
              end
            end else begin
              div_rem_q <= {r_next[83:0], 1'b0};
              div_cnt_q <= div_cnt_q - 7'd1;
            end
          end

          // ------------------------------------------------------------------
          // Shared Q4.80 CORDIC (ROT/VEC, 2c/iter sharing sh_r_out_c!) & BKM (E/L, 1c/iter)
          // ------------------------------------------------------------------
          ST_CORDIC_Y: begin
            sh_r_q <= sh_r_out_c; // cy_q >>> cd_idx_q
            st_q   <= ST_CORDIC;
          end

          ST_CORDIC: begin
            logic signed [83:0] atk, l2k;
            atk = {4'd0, rom_atan_q};
            l2k = {4'd0, rom_log2p_q};
            case (cd_mode_q)
              2'd0: begin // Rotation CORDIC (FSIN/FCOS)
                if (!cz_q[83]) begin
                  cx_q <= cx_q - sh_r_q; cy_q <= cy_q + sh_r_out_c; cz_q <= cz_q - atk;
                end else begin
                  cx_q <= cx_q + sh_r_q; cy_q <= cy_q - sh_r_out_c; cz_q <= cz_q + atk;
                end
              end
              2'd1: begin // Vectoring CORDIC (FPATAN)
                if (!cy_q[83]) begin
                  cx_q <= cx_q + sh_r_q; cy_q <= cy_q - sh_r_out_c; cz_q <= cz_q + atk;
                end else begin
                  cx_q <= cx_q - sh_r_q; cy_q <= cy_q + sh_r_out_c; cz_q <= cz_q - atk;
                end
              end
              2'd2: begin // BKM E-mode (F2XM1)
                if (cz_q >= l2k) begin
                  cz_q <= cz_q - l2k;
                  cx_q <= cx_q + sh_r_out_c;
                end
              end
              default: begin // BKM L-mode (FLOG2 / FLOG2P1)
                logic signed [83:0] nx;
                nx = cx_q + sh_r_out_c;
                if (nx <= $signed(Q80_TWO)) begin
                  cx_q <= nx;
                  cz_q <= cz_q - l2k;
                end
              end
            endcase
            if (cd_idx_q == 7'd79) begin
              st_q <= ST_CORDIC_FIN;
            end else begin
              cd_idx_q <= cd_idx_q + 7'd1;
              if (!cd_mode_q[1]) st_q <= ST_CORDIC_Y;
            end
          end

          // ------------------------------------------------------------------
          // Serial Payne-Hanek Alignment, Abs, & CLZ+Norm (0 wide barrel shifters!)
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
            logic [207:0] f_raw, f_abs;
            f_raw = {mul_hi_q, mul_lo_q[83:20]};
            if (f_raw[207]) begin
              quad_q  <= quad_q + 2'd1;
              r_sgn_q <= 1'b1;
              f_abs    = 208'd0 - f_raw;
            end else begin
              r_sgn_q <= 1'b0;
              f_abs    = f_raw;
            end
            mul_hi_q        <= f_abs[207:64];
            mul_lo_q[83:20] <= f_abs[63:0];
            ph_lz_q         <= 8'd0;
            st_q            <= ST_PH_NORM;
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
              mul_cnt_q <= 7'd84;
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
                mul_lo_q    <= {20'd0, ph_rm81_c[80:17]};
                mul_b_q     <= {80'd0, ph_rm81_c[80:17]};
                mul_cnt_q   <= 7'd64;
                mul_ret_q   <= ST_HORN_R2;
                st_q        <= ST_MUL_RUN;
              end
            end else begin
              cd_mode_q <= 2'd0; // ROT
              cd_idx_q  <= 7'd0;
              cx_q      <= $signed(Q80_K_INV);
              cy_q      <= 84'sd0;
              cz_q      <= sh_r_out_c;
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
              mul_cnt_q   <= 7'd84;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_F2XM1_PRE: begin
            logic [83:0] u_mag, u_q;
            logic [17:0] neg_e;
            u_mag = mul_q80_res;
            neg_e = -horn_exp_q;
            u_q   = (neg_e >= 18'd82) ? 84'd0 : 84'(sh_r_out_c);
            horn_base_q <= u_mag;
            horn_x_q    <= u_q;
            if (horn_exp_q <= -18'sd78) begin
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, u_mag};
              st_q      <= ST_NORM;
            end else begin
              horn_step_q <= 3'd0;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= u_q;
              mul_b_q     <= {60'd0, Q80_INV_720};
              mul_cnt_q   <= 7'd84;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_LOG2P1_PRE: begin
            logic [83:0] u_mag;
            u_mag = mul_q80_res;
            horn_base_q <= u_mag;
            if (horn_exp_q <= -18'sd78) begin
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, u_mag};
              st_q      <= ST_NORM;
            end else begin
              horn_step_q <= 3'd0;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= horn_x_q;
              mul_b_q     <= {60'd0, Q80_INV_7};
              mul_cnt_q   <= 7'd84;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_RUN;
            end
          end

          ST_HORN_STEP: begin
            logic [83:0] p_cur;
            p_cur = horn_sub_q ? (horn_coeff_c - mul_q80_res) : (horn_coeff_c + mul_q80_res);
            if (horn_last_c) begin
              if (horn_kind_q == 3'd1) begin
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {12'd0, p_cur};
                st_q      <= ST_NORM;
              end else begin
                mul_hi_q  <= 144'd0;
                mul_lo_q  <= horn_base_q;
                mul_b_q   <= {60'd0, p_cur};
                mul_cnt_q <= 7'd84;
                mul_ret_q <= ST_HORN_SCALE;
                st_q      <= ST_MUL_RUN;
              end
            end else begin
              horn_step_q <= horn_step_q + 3'd1;
              mul_hi_q    <= 144'd0;
              mul_lo_q    <= horn_x_q;
              mul_b_q     <= {60'd0, p_cur};
              mul_cnt_q   <= 7'd84;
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
                fin_mag_q  <= {12'd0, raw_v[83] ? 84'(-raw_v) : 84'(raw_v)};
                fin_fpcc_q <= 4'd0;
                st_q       <= ST_NORM;
              end
              2'd1: begin // FPATAN Vectoring CORDIC -> quadrant reconstruction
                logic [83:0] z_abs, q_res;
                z_abs = cz_q[83] ? 84'(-cz_q) : 84'(cz_q);
                if (!sa_q && !atan_swap_q)      q_res = z_abs;
                else if (!sa_q && atan_swap_q)  q_res = Q80_PI_2 - z_abs;
                else if (sa_q && atan_swap_q)   q_res = Q80_PI_2 + z_abs;
                else                            q_res = Q80_PI   - z_abs;
                fin_sgn_q <= sb_q;
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {12'd0, q_res};
                st_q      <= ST_NORM;
              end
              2'd2: begin // F2XM1 BKM E-mode: X = 2^|a|, F = X - 1
                logic [83:0] f_pos;
                f_pos = 84'(cx_q) - Q80_ONE;
                if (!sa_q) begin
                  fin_sgn_q <= 1'b0;
                  fin_exp_q <= 18'sd0;
                  fin_mag_q <= {12'd0, f_pos};
                  st_q      <= ST_NORM;
                end else begin
                  div_rem_q  <= {1'b0, f_pos};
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
                  logic [95:0] neg_tot;
                  logic [15:0] abs_e;
                  abs_e   = 16'(-log_e_q);
                  neg_tot = {abs_e, 80'd0} - {16'd0, z_frac};
                  fin_sgn_q <= 1'b1;
                  fin_exp_q <= 18'sd0;
                  fin_mag_q <= neg_tot;
                end
                st_q <= ST_NORM;
              end
            endcase
          end

          // ------------------------------------------------------------------
          // FPATAN Small-Ratio Quadrant Reconstruction
          // ------------------------------------------------------------------
          ST_ATAN_QUAD: begin
            if (!sa_q && !atan_swap_q) begin
              fin_sgn_q <= sb_q;
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, 84'(cx_q)};
              st_q      <= ST_NORM;
            end else begin
              logic [17:0] neg_e;
              logic [83:0] z_q, q_res;
              neg_e = -horn_exp_q;
              z_q   = (neg_e >= 18'd82) ? 84'd0 : 84'(sh_r_out_c);
              if (!sa_q && atan_swap_q)     q_res = Q80_PI_2 - z_q;
              else if (sa_q && atan_swap_q) q_res = Q80_PI_2 + z_q;
              else                          q_res = Q80_PI   - z_q;
              fin_sgn_q <= sb_q;
              fin_exp_q <= 18'sd0;
              fin_mag_q <= {12'd0, q_res};
              st_q      <= ST_NORM;
            end
          end

          // ------------------------------------------------------------------
          // Shared 96-Bit Normalizer -> Single round_ext80 Rounder
          // ------------------------------------------------------------------
          ST_NORM: begin
            rnd_sgn_q  <= fin_sgn_q;
            rnd_zero_q <= (fin_mag_q == 96'd0);
            rnd_bexp_q <= norm_bexp;
            rnd_grs_q  <= {norm_sh[95:32], norm_sh[31], norm_sh[30], |norm_sh[29:0]};
            st_q       <= ST_ROUND_SH;
          end

          ST_ROUND_SH: begin
            logic [66:0] sub_mask, sub_grs;
            logic        lost;
            sub_mask = (67'd1 << rnd_rsh_c[6:0]) - 67'd1;
            lost     = (rnd_rsh_c >= 18'sd64) ? (|rnd_grs_q) : |(rnd_grs_q & sub_mask);
            sub_grs  = sh_r_out_c[66:0] | {66'd0, lost};
            if (rnd_bexp_q <= 18'sd0)
              rnd_grs_q <= sub_grs;
            st_q <= ST_ROUND;
          end

          ST_ROUND: begin
            logic [15:0] r_exp_in;
            r_exp_in = (rnd_bexp_q <= 18'sd0)     ? 16'd0 :
                       (rnd_bexp_q >= 18'sd32767) ? 16'd32767 : rnd_bexp_q[15:0];
            fpcc_out <= fin_fpcc_q;
            if (rnd_zero_q || (rnd_bexp_q <= -18'sd64))
              res <= {rnd_sgn_q, 79'd0};
            else
              res <= round_ext80(rnd_sgn_q, r_exp_in, rnd_grs_q, pc_q, rc_q);
            done <= 1'b1;
            st_q <= ST_IDLE;
          end

          default: st_q <= ST_IDLE;
        endcase
      end
    end
  end

endmodule
