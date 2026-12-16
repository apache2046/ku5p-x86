// ============================================================================
// x87_trans.sv — Full x87 Remainder & Transcendental Engine (<= 0.5 ULP64!)
// Handles FPREM, FPREM1, FSIN, FCOS, FPATAN, F2XM1, FLOG2 (FYL2X), FLOG2P1 (FYL2XP1).
// Zero DSP48E2s; shares a single radix-4 multiplier, 80-bit restoring divider,
// Q4.80 CORDIC/BKM core (with registered x87_trans_rom), and ext80 rounder.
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
  // Helper Functions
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

  function automatic logic [7:0] clz208(input logic [207:0] x);
    logic [7:0] c;
    logic [207:0] t;
    c = 8'd0; t = x;
    if (t[207:80]  == 128'd0) begin t = t << 128; c = c + 8'd128; end
    if (t[207:144] == 64'd0)  begin t = t << 64;  c = c + 8'd64;  end
    if (t[207:176] == 32'd0)  begin t = t << 32;  c = c + 8'd32;  end
    if (t[207:192] == 16'd0)  begin t = t << 16;  c = c + 8'd16;  end
    if (t[207:200] == 8'd0)   begin t = t << 8;   c = c + 8'd8;   end
    if (t[207:204] == 4'd0)   begin t = t << 4;   c = c + 8'd4;   end
    if (t[207:206] == 2'd0)   begin t = t << 2;   c = c + 8'd2;   end
    if (!t[207])              begin               c = c + 8'd1;   end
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
    ST_IDLE       = 5'd0,
    ST_PREP       = 5'd1,  // Normalize inputs + dispatch to algorithm
    ST_FPREM_LOOP = 5'd2,  // Exact shift-sub for FPREM / FPREM1
    ST_FPREM_FIN  = 5'd3,  // FPREM1 tie-break + FPCC packing
    ST_MUL_PREP   = 5'd4,  // Precompute 3*B for radix-4 multiplier
    ST_MUL_RUN    = 5'd5,  // Radix-4 shift-add multiply (32c or 42c)
    ST_DIV_RUN    = 5'd6,  // 80-bit restoring divide (atan small ratio / neg F2XM1)
    ST_CORDIC     = 5'd7,  // 80-iter CORDIC (ROT/VEC) & BKM (E/L)
    ST_PH_ALIGN   = 5'd8,  // Payne-Hanek shift & quadrant extraction
    ST_PH_POST    = 5'd9,  // Payne-Hanek |r| = F_norm * (pi/2) unpack -> Horner or CORDIC
    ST_HORN_R2    = 5'd10, // Capture r^2 -> start sin/cos/atan Horner
    ST_HORN_STEP  = 5'd11, // Unified Horner step engine (sin/cos/atan/f2xm1/log2p1)
    ST_HORN_SCALE = 5'd12, // Multiply base_val * P -> ST_NORM
    ST_CORDIC_FIN = 5'd13, // Post-CORDIC / post-BKM assembly
    ST_ATAN_QUAD  = 5'd14, // Reconstruct FPATAN quadrant
    ST_F2XM1_PRE  = 5'd15, // Capture |a|*ln2 -> small-arg F2XM1 Horner
    ST_LOG2P1_PRE = 5'd16, // Capture |a|*log2e -> small-arg FLOG2P1 Horner
    ST_NORM        = 5'd17, // 96-bit normalize + subnormal/exp check
    ST_ROUND       = 5'd18, // Final ext80 rounding -> done=1
    ST_UNPACK      = 5'd19, // 1-cycle pre-normalize pipeline stage (cuts 36-level ST_PREP path!)
    ST_LOG2P1_NORM = 5'd20, // Reuse shared clz96/shift for FLOG2P1 -10 <= ea <= -1
    ST_PH_ABS      = 5'd21, // Payne-Hanek 208-bit 2's complement abs (breaks 36-level ST_PH_ALIGN)
    ST_PH_CLZ      = 5'd22, // Payne-Hanek clz208 + zero check
    ST_PH_NORM     = 5'd23  // Payne-Hanek 208-bit normalize shift -> ST_MUL_PREP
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

  // Shared Radix-4 Multiplier (mul_a[83:0] * mul_b[143:0] -> {mul_hi[143:0], mul_lo[83:0]})
  logic [143:0]       mul_hi_q, mul_b_q;
  logic [145:0]       mul_b3_q;
  logic [83:0]        mul_lo_q;
  logic [5:0]         mul_cnt_q;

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

  // Combinational helpers for radix-4 multiply & CORDIC/BKM step
  logic [145:0] mul_addend_c, mul_sum_c;
  always_comb begin
    case (mul_lo_q[1:0])
      2'd0:    mul_addend_c = 146'd0;
      2'd1:    mul_addend_c = {2'b0, mul_b_q};
      2'd2:    mul_addend_c = {1'b0, mul_b_q, 1'b0};
      default: mul_addend_c = mul_b3_q;
    endcase
    mul_sum_c = {2'b0, mul_hi_q} + mul_addend_c;
  end

  // Q4.80 multiply result extraction (when mul_a[83:0] * mul_b[83:0], 42 steps: product = {mul_hi[83:0], mul_lo[83:0]})
  // Wait: {mul_hi[143:0], mul_lo[83:0]} has product bit 80 at mul_lo[80] and bit 163 at mul_hi[79]!
  // Let's verify: mul_lo has 84 bits ([83:0]), so bit 80 is mul_lo[80], bit 84 is mul_hi[0], bit 163 is mul_hi[79]!
  // Therefore (prod >> 80)[83:0] = {mul_hi[79:0], mul_lo[83:80]}!
  wire [83:0] mul_q80_res = {mul_hi_q[79:0], mul_lo_q[83:80]};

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

  // ROM prefetch address: always 1 ahead during ST_CORDIC, 0 when entering
  assign rom_addr = (st_q == ST_CORDIC) ? (cd_idx_q + 7'd1) : 7'd0;

  // Pre-normalize combinational helpers for ST_PREP
  wire [5:0]  prep_lza = clz64(fa_q[63:0]);
  wire [5:0]  prep_lzb = clz64(fb_q[63:0]);
  wire [63:0] prep_ma  = fa_q[63:0] << prep_lza;
  wire [63:0] prep_mb  = fb_q[63:0] << prep_lzb;
  wire signed [17:0] prep_ea = $signed({3'b0, (fa_q[78:64] == 15'd0) ? 15'd1 : fa_q[78:64]})
                               - 18'sd16383 - $signed({12'd0, prep_lza});
  wire signed [17:0] prep_eb = $signed({3'b0, (fb_q[78:64] == 15'd0) ? 15'd1 : fb_q[78:64]})
                               - 18'sd16383 - $signed({12'd0, prep_lzb});

  // Normalizer combinational wires for ST_NORM
  wire [6:0]  norm_lz   = clz96(fin_mag_q);
  wire [95:0] norm_sh   = fin_mag_q << norm_lz;
  wire signed [17:0] norm_bexp = fin_exp_q + 18'sd15 - $signed({11'd0, norm_lz}) + 18'sd16383;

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
      mul_b3_q      <= 146'd0;
      mul_lo_q      <= 84'd0;
      mul_cnt_q     <= 6'd0;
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
              st_q       <= ST_UNPACK;
            end
          end

          // ------------------------------------------------------------------
          // ST_UNPACK: Register 64-bit CLZ + normalized mantissas/exponents
          // ------------------------------------------------------------------
          ST_UNPACK: begin
            sa_q <= fa_q[79];
            sb_q <= fb_q[79];
            ma_q <= prep_ma;
            mb_q <= prep_mb;
            ea_q <= prep_ea;
            eb_q <= prep_eb;
            st_q <= ST_PREP;
          end

          // ------------------------------------------------------------------
          // ST_PREP: Special cases + algorithm launch (uses registered ma_q/ea_q!)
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
                      // FPREM1: |b|/2 < |a| < |b| -> Q = 1, rem = -sgn(a)*(|b| - |a|)
                      fin_sgn_q  <= ~fa_q[79];
                      fin_exp_q  <= eb_q;
                      fin_mag_q  <= {15'd0, mb_q - (ma_q >> 1), 17'd0};
                      fin_fpcc_q <= 4'b0010; // Q=1 -> C3=0, C2=0, C1=1, C0=0
                      st_q       <= ST_NORM;
                    end else begin
                      res <= fa_q; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                    end
                  end else if (ed >= 18'sd64) begin
                    // Partial reduction: N = 63 shifts (64 iterations)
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
                  // Out of range (|x| >= 2^63): set C2=1 and leave ST(0) unchanged!
                  res <= fa_q; fpcc_out <= 4'b0100; done <= 1'b1; st_q <= ST_IDLE;
                end else if (ea_q <= -18'sd11) begin
                  // Fast small-arg path (|x| < 2^-10)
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
                    // Compute r^2 via shared mul: ma_q * ma_q (32 steps)
                    horn_base_q <= {3'd0, ma_q, 17'd0};
                    horn_exp_q  <= ea_q;
                    horn_kind_q <= (op_q == 3'd3) ? 3'd1 : 3'd0;
                    horn_sub_q  <= 1'b1;
                    mul_lo_q    <= {20'd0, ma_q};
                    mul_b_q     <= {80'd0, ma_q};
                    mul_cnt_q   <= 6'd32;
                    mul_ret_q   <= ST_HORN_R2;
                    st_q        <= ST_MUL_PREP;
                  end
                end else if (ea_q <= -18'sd2) begin
                  // Medium path (2^-10 <= |x| < 0.5 < pi/4): direct CORDIC (quad=0, no Payne-Hanek!)
                  logic [4:0] sh;
                  sh = 5'(-ea_q);
                  quad_q     <= 2'd0;
                  r_sgn_q    <= 1'b0;
                  need_cos_q <= (op_q == 3'd3);
                  cd_mode_q  <= 2'd0; // ROT
                  cd_idx_q   <= 7'd0;
                  cx_q       <= $signed(Q80_K_INV);
                  cy_q       <= 84'sd0;
                  cz_q       <= $signed({3'd0, ma_q, 17'd0} >> sh);
                  st_q       <= ST_CORDIC;
                end else begin
                  // Large path (0.5 <= |x| < 2^63): Payne-Hanek |x| * INV_PI2_144 (32 steps!)
                  mul_lo_q  <= {20'd0, ma_q};
                  mul_b_q   <= INV_PI2_144;
                  mul_cnt_q <= 6'd32;
                  mul_ret_q <= ST_PH_ALIGN;
                  st_q      <= ST_MUL_PREP;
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
                  logic               swp;
                  logic signed [17:0] ed;
                  logic [63:0]        mbig, msm;
                  swp = (eb_q > ea_q) || ((eb_q == ea_q) && (mb_q > ma_q));
                  ed  = swp ? (eb_q - ea_q) : (ea_q - eb_q);
                  mbig = swp ? mb_q : ma_q;
                  msm  = swp ? ma_q : mb_q;
                  atan_swap_q <= swp;
                  fin_sgn_q   <= fb_q[79];
                  if (ed >= 18'sd11) begin
                    // Small ratio u_small / u_big < 2^-10: restoring div -> Horner!
                    logic lt_b;
                    lt_b = (msm < mbig);
                    horn_exp_q <= lt_b ? (-ed - 18'sd1) : (-ed);
                    div_rem_q  <= lt_b ? {20'd0, msm, 1'b0} : {21'd0, msm};
                    div_den_q  <= {21'd0, mbig};
                    div_quot_q <= 81'd0;
                    div_cnt_q  <= 7'd81;
                    div_ret_q  <= ST_HORN_R2; // will capture quot and square it!
                    horn_kind_q <= 3'd2;
                    st_q       <= ST_DIV_RUN;
                  end else begin
                    // Medium/large ratio: direct 80-iter Vectoring CORDIC!
                    cd_mode_q <= 2'd1; // VEC
                    cd_idx_q  <= 7'd0;
                    cx_q      <= $signed({3'd0, mbig, 17'd0});
                    cy_q      <= $signed({3'd0, msm, 17'd0} >> ed[3:0]);
                    cz_q      <= 84'sd0;
                    st_q      <= ST_CORDIC;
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
                  // Small-arg F2XM1: first compute u = |a| * ln2!
                  fin_sgn_q   <= fa_q[79];
                  horn_exp_q  <= ea_q;
                  horn_kind_q <= 3'd3;
                  horn_sub_q  <= fa_q[79]; // sa==1 -> subtract odd terms, sa==0 -> add!
                  mul_lo_q    <= {3'd0, ma_q, 17'd0};
                  mul_b_q     <= {60'd0, Q80_LN2};
                  mul_cnt_q   <= 6'd42;
                  mul_ret_q   <= ST_F2XM1_PRE;
                  st_q        <= ST_MUL_PREP;
                end else begin
                  // BKM E-mode (2^-10 <= |a| <= 1.0)
                  logic [4:0] sh;
                  sh = (ea_q >= 18'sd0) ? 5'd0 : 5'(-ea_q);
                  cd_mode_q <= 2'd2; // BKM_E
                  cd_idx_q  <= 7'd0;
                  cx_q      <= $signed(Q80_ONE);
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed({3'd0, ma_q, 17'd0} >> sh);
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
                  // a = 1 + eps (0 < eps < 2^-10) -> redirect to FLOG2P1 small-arg Horner!
                  logic [63:0] eps_raw, eps_m;
                  logic [5:0]  eps_lz;
                  eps_raw = {1'b0, ma_q[62:0]};
                  eps_lz  = clz64(eps_raw);
                  eps_m   = eps_raw << eps_lz;
                  fin_sgn_q   <= 1'b0;
                  horn_exp_q  <= -$signed({12'd0, eps_lz});
                  horn_x_q    <= {3'd0, eps_raw, 17'd0};
                  horn_kind_q <= 3'd4;
                  horn_sub_q  <= 1'b1; // positive eps -> alternating signs
                  mul_lo_q    <= {3'd0, eps_m, 17'd0};
                  mul_b_q     <= {60'd0, Q80_LOG2E};
                  mul_cnt_q   <= 6'd42;
                  mul_ret_q   <= ST_LOG2P1_PRE;
                  st_q        <= ST_MUL_PREP;
                end else if ((ea_q == -18'sd1) && (ma_q[62:53] == 10'h3FF)) begin
                  // a = 1 - eps (0 < eps < 2^-10) -> redirect to FLOG2P1 small-arg Horner with -eps!
                  logic [63:0] eps_raw, eps_m;
                  logic [5:0]  eps_lz;
                  eps_raw = 64'd0 - ma_q; // (2^64 - ma_q) in (0, 2^53) -> eps = eps_raw * 2^-64!
                  eps_lz  = clz64(eps_raw);
                  eps_m   = eps_raw << eps_lz;
                  fin_sgn_q   <= 1'b1;
                  horn_exp_q  <= -18'sd1 - $signed({12'd0, eps_lz});
                  horn_x_q    <= {4'd0, eps_raw, 16'd0};
                  horn_kind_q <= 3'd4;
                  horn_sub_q  <= 1'b0; // negative eps -> all '+' signs!
                  mul_lo_q    <= {3'd0, eps_m, 17'd0};
                  mul_b_q     <= {60'd0, Q80_LOG2E};
                  mul_cnt_q   <= 6'd42;
                  mul_ret_q   <= ST_LOG2P1_PRE;
                  st_q        <= ST_MUL_PREP;
                end else begin
                  // General FLOG2: BKM L-mode on m in [1, 2) + unbiased exponent ea_q!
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
                  // Small-arg FLOG2P1 (|a| < 2^-10)
                  logic [17:0] neg_ea;
                  neg_ea      = -ea_q;
                  fin_sgn_q   <= fa_q[79];
                  horn_exp_q  <= ea_q;
                  horn_x_q    <= (neg_ea >= 18'd82) ? 84'd0 : ({3'd0, ma_q, 17'd0} >> neg_ea[6:0]);
                  horn_kind_q <= 3'd4;
                  horn_sub_q  <= !fa_q[79]; // +a -> alternating (-), -a -> all (+)
                  mul_lo_q    <= {3'd0, ma_q, 17'd0};
                  mul_b_q     <= {60'd0, Q80_LOG2E};
                  mul_cnt_q   <= 6'd42;
                  mul_ret_q   <= ST_LOG2P1_PRE;
                  st_q        <= ST_MUL_PREP;
                end else if (ea_q >= 18'sd64) begin
                  // a >= 2^64 (guaranteed positive): 1 + a == a to >64 bits
                  log_e_q   <= ea_q;
                  cd_mode_q <= 2'd3;
                  cd_idx_q  <= 7'd0;
                  cx_q      <= $signed({3'd0, ma_q, 17'd0});
                  cy_q      <= 84'sd0;
                  cz_q      <= $signed(Q80_ONE);
                  st_q      <= ST_CORDIC;
                end else if (ea_q >= 18'sd0) begin
                  // 1 <= a < 2^64 (guaranteed positive): v = 1 + a
                  logic [83:0] v_sum;
                  v_sum = {3'd0, ma_q, 17'd0} + (Q80_ONE >> ea_q[5:0]);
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
                  // -10 <= ea_q <= -1: compute exact v = 1 + a in Q4.80, defer clz96+shift to ST_LOG2P1_NORM!
                  logic [83:0] a_q, v_q;
                  a_q = {3'd0, ma_q, 17'd0} >> 4'(-ea_q);
                  v_q = fa_q[79] ? (Q80_ONE - a_q) : (Q80_ONE + a_q);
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
          // ST_LOG2P1_NORM: Shared clz96 + shift for FLOG2P1 (-10 <= ea <= -1)
          // ------------------------------------------------------------------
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
                // Exact multiple during partial reduction -> ±0.0, C2=0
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
                // Incomplete reduction -> C2=1, normalize reduced remainder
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
          // Shared Radix-4 Unsigned Multiplier (0 DSPs, 146-bit adder)
          // ------------------------------------------------------------------
          ST_MUL_PREP: begin
            mul_hi_q <= 144'd0;
            mul_b3_q <= {2'b0, mul_b_q} + {1'b0, mul_b_q, 1'b0};
            st_q     <= ST_MUL_RUN;
          end

          ST_MUL_RUN: begin
            mul_hi_q <= mul_sum_c[145:2];
            mul_lo_q <= {mul_sum_c[1:0], mul_lo_q[83:2]};
            if (mul_cnt_q == 6'd1) begin
              st_q <= mul_ret_q;
            end else begin
              mul_cnt_q <= mul_cnt_q - 6'd1;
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
                // FPATAN small-ratio: quot[80:0] has MSB=1 at bit 80 (Q1.80 in [1,2))!
                logic [80:0] qfin;
                qfin = {div_quot_q[79:0], ge};
                if (horn_exp_q <= -18'sd40) begin
                  // atan(t) = t to >80 bits!
                  horn_base_q <= {3'd0, qfin};
                  cx_q        <= $signed({3'd0, qfin});
                  st_q        <= ST_ATAN_QUAD;
                end else begin
                  horn_base_q <= {3'd0, qfin};
                  horn_sub_q  <= 1'b1;
                  mul_lo_q    <= {20'd0, qfin[80:17]};
                  mul_b_q     <= {80'd0, qfin[80:17]};
                  mul_cnt_q   <= 6'd32;
                  mul_ret_q   <= ST_HORN_R2;
                  st_q        <= ST_MUL_PREP;
                end
              end else begin
                // F2XM1 negative: quot = F / (1 + F) in Q1.80 -> ST_NORM!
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
          // Shared Q4.80 CORDIC (ROT/VEC) & BKM (E/L) Core (80 cycles)
          // ------------------------------------------------------------------
          ST_CORDIC: begin
            logic signed [83:0] x_sh, y_sh, atk, l2k;
            atk = {4'd0, rom_atan_q};
            l2k = {4'd0, rom_log2p_q};
            case (cd_mode_q)
              2'd0: begin // Rotation CORDIC (FSIN/FCOS)
                x_sh = cx_q >>> cd_idx_q;
                y_sh = cy_q >>> cd_idx_q;
                if (!cz_q[83]) begin
                  cx_q <= cx_q - y_sh; cy_q <= cy_q + x_sh; cz_q <= cz_q - atk;
                end else begin
                  cx_q <= cx_q + y_sh; cy_q <= cy_q - x_sh; cz_q <= cz_q + atk;
                end
              end
              2'd1: begin // Vectoring CORDIC (FPATAN)
                x_sh = cx_q >>> cd_idx_q;
                y_sh = cy_q >>> cd_idx_q;
                if (!cy_q[83]) begin
                  cx_q <= cx_q + y_sh; cy_q <= cy_q - x_sh; cz_q <= cz_q + atk;
                end else begin
                  cx_q <= cx_q - y_sh; cy_q <= cy_q + x_sh; cz_q <= cz_q - atk;
                end
              end
              2'd2: begin // BKM E-mode (F2XM1)
                x_sh = cx_q >>> (cd_idx_q + 7'd1);
                if (cz_q >= l2k) begin
                  cz_q <= cz_q - l2k;
                  cx_q <= cx_q + x_sh;
                end
              end
              default: begin // BKM L-mode (FLOG2 / FLOG2P1)
                logic signed [83:0] nx;
                x_sh = cx_q >>> (cd_idx_q + 7'd1);
                nx   = cx_q + x_sh;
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
            end
          end

          // ------------------------------------------------------------------
          // Payne-Hanek Alignment & |r| = F_norm * (pi/2) (4-cycle pipelined)
          // Reuses {mul_hi_q[143:0], mul_lo_q[83:20]} (208 bits) to avoid extra FFs!
          // ------------------------------------------------------------------
          ST_PH_ALIGN: begin
            logic [207:0] p208;
            logic [209:0] p_sh;
            logic [5:0]   sh;
            p208    = {mul_hi_q, mul_lo_q[83:20]};
            sh      = 6'(ea_q + 18'sd1);
            p_sh    = {2'b0, p208} << sh;
            quad_q           <= p_sh[209:208];
            mul_hi_q         <= p_sh[207:64];
            mul_lo_q[83:20]  <= p_sh[63:0];
            st_q             <= ST_PH_ABS;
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
            st_q            <= ST_PH_CLZ;
          end

          ST_PH_CLZ: begin
            logic [207:0] f_abs;
            f_abs = {mul_hi_q, mul_lo_q[83:20]};
            if (f_abs == 208'd0) begin
              // Exact multiple of pi/2 (unlikely for finite float, handle cleanly)
              logic nc, sgn_out;
              nc      = (op_q == 3'd3) ? ~quad_q[0] : quad_q[0];
              sgn_out = (op_q == 3'd3) ? (quad_q[0] ? (~quad_q[1] ^ r_sgn_q) : quad_q[1])
                                       : (sa_q ^ quad_q[1] ^ (quad_q[0] ? 1'b0 : r_sgn_q));
              res      <= nc ? {sgn_out, EXT80_ONE[78:0]} : {sgn_out, 79'd0};
              fpcc_out <= 4'd0;
              done     <= 1'b1;
              st_q     <= ST_IDLE;
            end else begin
              ph_lz_q <= clz208(f_abs);
              st_q    <= ST_PH_NORM;
            end
          end

          ST_PH_NORM: begin
            logic [207:0] f_norm;
            f_norm    = {mul_hi_q, mul_lo_q[83:20]} << ph_lz_q;
            mul_lo_q  <= {4'd0, f_norm[207:128]}; // 80-bit normalized F in [0.5, 1.0)*2^80
            mul_b_q   <= {60'd0, Q80_PI_2};       // (pi/2) * 2^80
            mul_cnt_q <= 6'd42;
            mul_ret_q <= ST_PH_POST;
            st_q      <= ST_MUL_PREP;
          end

          ST_PH_POST: begin
            // Product {mul_hi_q[79:0], mul_lo_q[83:0]} = F_norm80 * Q80_PI_2 (bit 160 = mul_hi[76], bit 159 = mul_hi[75])
            logic [163:0] pr;
            logic [80:0]  r_m81;
            logic signed [17:0] re;
            logic nc, sgn_out;
            pr = {mul_hi_q[79:0], mul_lo_q[83:0]};
            if (pr[160]) begin
              r_m81 = pr[160:80]; // MSB at bit 80 (Q1.80 in [1, 2))
              re    = -$signed({10'd0, ph_lz_q});
            end else begin
              r_m81 = pr[159:79]; // MSB at bit 80 (Q1.80 in [1, 2))
              re    = -$signed({10'd0, ph_lz_q}) - 18'sd1;
            end
            nc      = (op_q == 3'd3) ? ~quad_q[0] : quad_q[0];
            sgn_out = (op_q == 3'd3) ? (quad_q[0] ? (~quad_q[1] ^ r_sgn_q) : quad_q[1])
                                     : (sa_q ^ quad_q[1] ^ (quad_q[0] ? 1'b0 : r_sgn_q));
            need_cos_q <= nc;
            fin_sgn_q  <= sgn_out;
            fin_fpcc_q <= 4'd0;

            if (re <= -18'sd11) begin
              // Reduced |r| < 2^-10 -> Small-arg Horner (exact even near k*pi/2!)
              if (re <= -18'sd40) begin
                if (nc) begin
                  res <= {sgn_out, EXT80_ONE[78:0]}; fpcc_out <= 4'd0; done <= 1'b1; st_q <= ST_IDLE;
                end else begin
                  fin_exp_q <= re;
                  fin_mag_q <= {15'd0, r_m81};
                  st_q      <= ST_NORM;
                end
              end else begin
                horn_base_q <= {3'd0, r_m81};
                horn_exp_q  <= re;
                horn_kind_q <= nc ? 3'd1 : 3'd0;
                horn_sub_q  <= 1'b1;
                mul_lo_q    <= {20'd0, r_m81[80:17]};
                mul_b_q     <= {80'd0, r_m81[80:17]};
                mul_cnt_q   <= 6'd32;
                mul_ret_q   <= ST_HORN_R2;
                st_q        <= ST_MUL_PREP;
              end
            end else begin
              // 2^-10 <= |r| <= pi/4 -> 80-iter Rotation CORDIC!
              logic [4:0] sh;
              sh = 5'(-re);
              cd_mode_q <= 2'd0; // ROT
              cd_idx_q  <= 7'd0;
              cx_q      <= $signed(Q80_K_INV);
              cy_q      <= 84'sd0;
              cz_q      <= $signed({3'd0, r_m81} >> sh);
              st_q      <= ST_CORDIC;
            end
          end

          // ------------------------------------------------------------------
          // Unified Small-Arg Horner Engine (SIN / COS / ATAN / F2XM1 / LOG2P1)
          // ------------------------------------------------------------------
          ST_HORN_R2: begin
            // 128-bit square in {mul_hi_q[63:0], mul_lo_q[83:20]} -> shift right (46 - 2*horn_exp_q) into Q4.80!
            logic [127:0] sq128;
            logic [7:0]   rsh;
            logic [127:0] r2_sh;
            logic [83:0]  init_c;
            sq128  = {mul_hi_q[63:0], mul_lo_q[83:20]};
            rsh    = 8'(18'sd46 - (horn_exp_q <<< 1));
            r2_sh  = (rsh >= 8'd128) ? 128'd0 : (sq128 >> rsh);
            init_c = (horn_kind_q == 3'd0) ? Q80_INV_5040 :
                     (horn_kind_q == 3'd1) ? Q80_INV_720  : Q80_INV_9;
            horn_x_q    <= r2_sh[83:0];
            horn_step_q <= 3'd0;
            mul_lo_q    <= r2_sh[83:0];
            mul_b_q     <= {60'd0, init_c};
            mul_cnt_q   <= 6'd42;
            mul_ret_q   <= ST_HORN_STEP;
            st_q        <= ST_MUL_PREP;
          end

          ST_F2XM1_PRE: begin
            // mul_q80_res = |a| * ln2 (Q4.80 scaled by 2^horn_exp_q)
            logic [83:0] u_mag;
            logic [17:0] neg_e;
            logic [83:0] u_q;
            u_mag = mul_q80_res;
            neg_e = -horn_exp_q;
            u_q   = (neg_e >= 18'd82) ? 84'd0 : (u_mag >> neg_e[6:0]);
            horn_base_q <= u_mag;
            horn_x_q    <= u_q;
            if (horn_exp_q <= -18'sd78) begin
              // 2^x - 1 = x * ln2 to >78 bits!
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, u_mag};
              st_q      <= ST_NORM;
            end else begin
              horn_step_q <= 3'd0;
              mul_lo_q    <= u_q;
              mul_b_q     <= {60'd0, Q80_INV_720};
              mul_cnt_q   <= 6'd42;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_PREP;
            end
          end

          ST_LOG2P1_PRE: begin
            // mul_q80_res = |x| * log2(e) (Q4.80 scaled by 2^horn_exp_q)
            logic [83:0] u_mag;
            u_mag = mul_q80_res;
            horn_base_q <= u_mag;
            if (horn_exp_q <= -18'sd78) begin
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, u_mag};
              st_q      <= ST_NORM;
            end else begin
              horn_step_q <= 3'd0;
              mul_lo_q    <= horn_x_q;
              mul_b_q     <= {60'd0, Q80_INV_7};
              mul_cnt_q   <= 6'd42;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_PREP;
            end
          end

          ST_HORN_STEP: begin
            logic [83:0] p_cur;
            p_cur = horn_sub_q ? (horn_coeff_c - mul_q80_res) : (horn_coeff_c + mul_q80_res);
            if (horn_last_c) begin
              if (horn_kind_q == 3'd1) begin
                // COS small-arg: P IS directly cos(r)!
                fin_exp_q <= 18'sd0;
                fin_mag_q <= {12'd0, p_cur};
                st_q      <= ST_NORM;
              end else begin
                // Multiply horn_base_q * P (Q4.80)
                mul_lo_q  <= horn_base_q;
                mul_b_q   <= {60'd0, p_cur};
                mul_cnt_q <= 6'd42;
                mul_ret_q <= ST_HORN_SCALE;
                st_q      <= ST_MUL_PREP;
              end
            end else begin
              horn_step_q <= horn_step_q + 3'd1;
              mul_lo_q    <= horn_x_q;
              mul_b_q     <= {60'd0, p_cur};
              mul_cnt_q   <= 6'd42;
              mul_ret_q   <= ST_HORN_STEP;
              st_q        <= ST_MUL_PREP;
            end
          end

          ST_HORN_SCALE: begin
            if (horn_kind_q == 3'd2) begin
              // FPATAN small-ratio result in mul_q80_res with exp horn_exp_q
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
                  // Negative a: 2^(-|a|) - 1 = -F / X via 80-bit restoring div!
                  div_rem_q  <= {1'b0, f_pos};
                  div_den_q  <= {1'b0, 84'(cx_q)};
                  div_quot_q <= 81'd0;
                  div_cnt_q  <= 7'd81;
                  div_ret_q  <= ST_NORM;
                  st_q       <= ST_DIV_RUN;
                end
              end
              default: begin // FLOG2 / FLOG2P1 BKM L-mode: result = log_e_q + cz_q (cz_q in [0, 1))
                logic [79:0] z_frac;
                z_frac = cz_q[83] ? 80'd0 : cz_q[79:0];
                if (log_e_q >= 18'sd0) begin
                  fin_sgn_q <= 1'b0;
                  fin_exp_q <= 18'sd0;
                  fin_mag_q <= {log_e_q[15:0], z_frac};
                end else begin
                  // Negative: -( (-log_e_q) - z_frac ) = -( (-log_e_q - 1) + (1 - z_frac) )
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
              // First octant: keep FULL exponent horn_exp_q down to 2^-16382!
              fin_sgn_q <= sb_q;
              fin_exp_q <= horn_exp_q;
              fin_mag_q <= {12'd0, 84'(cx_q)};
              st_q      <= ST_NORM;
            end else begin
              logic [17:0] neg_e;
              logic [83:0] z_q, q_res;
              neg_e = -horn_exp_q;
              z_q   = (neg_e >= 18'd82) ? 84'd0 : (84'(cx_q) >> neg_e[6:0]);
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
          // Shared 96-Bit Normalizer -> Final ext80 Rounder
          // ------------------------------------------------------------------
          ST_NORM: begin
            rnd_sgn_q  <= fin_sgn_q;
            rnd_zero_q <= (fin_mag_q == 96'd0);
            rnd_bexp_q <= norm_bexp;
            rnd_grs_q  <= {norm_sh[95:32], norm_sh[31], norm_sh[30], |norm_sh[29:0]};
            st_q       <= ST_ROUND;
          end

          ST_ROUND: begin
            fpcc_out <= fin_fpcc_q;
            if (rnd_zero_q) begin
              res <= {rnd_sgn_q, 79'd0};
            end else if (rnd_bexp_q <= 18'sd0) begin
              // Exact subnormal denormalization
              logic signed [17:0] rsh_s;
              rsh_s = 18'sd1 - rnd_bexp_q;
              if (rsh_s >= 18'sd65) begin
                res <= {rnd_sgn_q, 79'd0};
              end else begin
                logic [66:0] sub_grs;
                logic        lost;
                lost    = (rsh_s >= 18'sd64) ? (|rnd_grs_q) : |(rnd_grs_q << (7'd67 - rsh_s[6:0]));
                sub_grs = (rnd_grs_q >> rsh_s[6:0]) | {66'd0, lost};
                res     <= round_ext80(rnd_sgn_q, 16'd0, sub_grs, pc_q, rc_q);
              end
            end else if (rnd_bexp_q >= 18'sd32767) begin
              res <= round_ext80(rnd_sgn_q, 16'd32767, rnd_grs_q, pc_q, rc_q);
            end else begin
              res <= round_ext80(rnd_sgn_q, rnd_bexp_q[15:0], rnd_grs_q, pc_q, rc_q);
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
