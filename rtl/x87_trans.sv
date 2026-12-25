// ============================================================================
// x87_trans.sv — remainder and transcendental instructions of the x87 unit
//   FPREM, FPREM1, FSIN, FCOS, FPATAN, F2XM1, log2(x) (for FYL2X), log2(1 + x) (for FYL2XP1)
//
// One fully pipelined signed multiplier of 79 x 86 bits (15 DSP blocks, one operation a clock) with an adder behind it, S = Y + A * B, a register file of
// 32 x 86 bits (LUT RAM), two block ROMs with constants and tables for B and Y, and a microprogram that says for every clock what each part does. Programs,
// tables and polynomials: tools/x87_trans_gen.py -> x87_trans_rom.sv; the mathematics and the number formats are described there.
//
//   - Argument reduction for sine and cosine by Payne-Hanek with 150 bits of 2/pi at the right place; the product is formed a second time with the window moved by
//     the leading zeros of the first one, so that the result has its full relative precision for every argument below 2^63, also next to a multiple of pi/2.
//   - Every run computes sine and cosine. The instruction gets its result as soon as it is there; the other one is finished behind it and kept: the second
//     instruction of FSINCOS or FPTAN (same operand, or the negative one) only reads it.
//   - The sum before the rounding is wrong by less than 0.01 units in the last place (sine, cosine, arc tangent, logarithms: 0.003); the rounding is done by the
//     caller (x87_fpu, DS_ROUND).
//   - FPREM, FPREM1: exact, one quotient bit a clock. A step that does not finish (C2 = 1) brings the exponents nearer by 32 + D mod 32 (D: their difference), so
//     that this part of the quotient has no bits below 2^32 and the three lowest bits of the last part are those of the whole quotient.
//   - Timing: the sums behind the multiplier are built from LUTs (use_dsp = "no"; docs/WIN98-NOTES.md 2.2); no wide sum is compared and used for a decision in the
//     same clock; conditions of the microprogram are looked up one clock before their use.
// ============================================================================
module x87_trans (
  input  logic        clk,
  input  logic        rst,
  input  logic        abort,
  input  logic        start,
  input  logic [2:0]  op_sel,   // 0=FPREM, 1=FPREM1, 2=FSIN, 3=FCOS, 4=FPATAN, 5=F2XM1, 6=FLOG2, 7=FLOG2P1
  input  logic [1:0]  pc_mode,  // (not used: always 64 bits)
  input  logic [1:0]  rc_mode,  // (not used: the caller rounds)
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
  import x87_trans_pkg::*;

  // --------------------------------------------------------------------------
  // Operands. rem_q and den_q are the significands of ST(0) and ST(1); FPREM leaves its remainder in rem_q. Exponents: biased, 17 bits signed.
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] {
    S_IDLE,    // (the program of the last sine or cosine may still run)
    S_CHK,     // special operands; the program already runs its first word
    S_NORM,    // denormal operands: one bit a clock
    S_GO,      // start behind S_NORM
    S_RUN,     // until the result is out
    S_WAIT,    // second one of a pair: the first run is about to finish it
    S_REM,     // FPREM, FPREM1: one quotient bit a clock
    S_RFIN     // ... last decision
  } st_t;
  st_t                st_q;
  logic [2:0]         op_q;
  logic               sa_q, sb_q;
  logic signed [16:0] xa_q, xb_q;
  logic [64:0]        rem_q;
  logic [63:0]        den_q;

  wire op_prem = (op_q[2:1] == 2'd0), op_trig = (op_q[2:1] == 2'd1), op_atan = (op_q == 3'd4), op_exp = (op_q == 3'd5), op_log = (op_q == 3'd6), op_l1p = (op_q == 3'd7);
  wire is_cos  = op_q[0];                                                       // (of FSIN and FCOS)

  localparam logic signed [16:0] BIAS = 17'sd16383;

  // |x| against |y| for FPATAN (one clock behind the operands)
  logic               swap_q;
  logic [15:0]        ed_q;
  wire signed [16:0]  dab_c  = xa_q - xb_q;
  wire signed [16:0]  dba_c  = xb_q - xa_q;
  wire                mgt_c  = (den_q > rem_q[63:0]);
  always_ff @(posedge clk) begin
    swap_q <= dab_c[16] || ((dab_c == 17'sd0) && mgt_c);
    ed_q   <= dab_c[16] ? dba_c[15:0] : dab_c[15:0];
  end
  wire sneg = swap_q ^ sa_q;                                                    // FPATAN: constant - atan(quotient)

  // --------------------------------------------------------------------------
  // Microprogram
  // --------------------------------------------------------------------------
  logic [8:0]     pc_q, pc_c;
  logic           pc_ld_c;                                                      // another program starts
  logic [UCW-1:0] uw;
  x87_trans_ucode_rom u_uc (.clk(clk), .addr(pc_c), .q(uw));

  wire [10:0] u_kba = uw[F_KBA +: 11];
  wire [1:0]  u_kbx = uw[F_KBX +: 2];
  wire [1:0]  u_kbm = uw[F_KBM +: 2];
  wire [10:0] u_kya = uw[F_KYA +: 11];
  wire [1:0]  u_kyx = uw[F_KYX +: 2];
  wire        u_kym = uw[F_KYM];
  wire [1:0]  u_as  = uw[F_AS +: 2];
  wire [4:0]  u_ra  = uw[F_RA +: 5];
  wire [1:0]  u_bs  = uw[F_BS +: 2];
  wire [4:0]  u_rb  = uw[F_RB +: 5];
  wire [4:0]  u_rbb = uw[F_RBB +: 5];
  wire [1:0]  u_ys  = uw[F_YS +: 2];
  wire [4:0]  u_rc  = uw[F_RC +: 5];
  wire        u_yj  = uw[F_YJ];
  wire        u_yl  = uw[F_YL];
  wire        u_we  = uw[F_WE];
  wire [4:0]  u_wa  = uw[F_WA +: 5];
  wire        u_wp  = uw[F_WP];
  wire        u_cz  = uw[F_CZ];
  wire [3:0]  u_ixa = uw[F_IXA +: 4];
  wire [3:0]  u_ixb = uw[F_IXB +: 4];
  wire [2:0]  u_flg = uw[F_FLG +: 3];
  wire        u_fl  = uw[F_FL];
  wire        u_fp  = uw[F_FP];
  wire [3:0]  u_fe  = uw[F_FE +: 4];
  wire [3:0]  u_fk  = uw[F_FK +: 4];
  wire        u_en  = uw[F_EN];
  wire        u_pv  = uw[F_PV];
  wire        run_c = (pc_q != 9'd0);

  // Flags of the programs, and the conditions made of them. (A flag is written with the sum it comes from; the word of the next clock can look it up and the word
  // behind that can use it.)
  logic [1:0]         quad_q;         // quadrant of the argument, rounded to the nearest
  logic               fsgn_q;         // the rest is below 0
  logic               cpart_q;        // the result is the cosine of the rest
  logic               ft_q;           // 2^a - 1: no table value; atan: small quotient, no constant
  logic               zf_q;           // log2: the argument is a power of two, the result is exact
  logic [6:0]         sh_q;           // leading zeros
  logic signed [16:0] ex_q;           // log2: exponent of the argument
  logic               n1_q;           // log2: argument near 1
  logic [9:0]         ixa_q, ixb_q;
  logic [15:0]        cnd;
  always_comb begin
    cnd     = 16'd0;
    cnd[1]  = 1'b1;
    cnd[2]  = sa_q;
    cnd[3]  = ft_q;
    cnd[4]  = cpart_q;
    cnd[5]  = fsgn_q;
    cnd[6]  = sneg;
    cnd[7]  = swap_q;
    cnd[8]  = n1_q;
    cnd[9]  = op_log ? ex_q[16] : sa_q;
    cnd[10] = sneg || ft_q;
  end
  // (These fields stand in the word before the one that they belong to. The first word of a program needs none of them: they are 0 there.)
  logic       kbc_q, kyc_q, axc_q, rbc_q, bnc_q, yn_q, sc_q, wc_q, fc_q;
  logic [1:0] ss_q;             // part of the product
  logic [2:0] fm_q;             // format of the sum
  always_ff @(posedge clk)
    if (pc_ld_c)
      {kbc_q, kyc_q, axc_q, rbc_q, bnc_q, yn_q, sc_q, wc_q, fc_q, ss_q, fm_q} <= 14'd0;
    else begin
      kbc_q <= cnd[uw[F_KBC +: 4]];
      kyc_q <= cnd[uw[F_KYC +: 4]];
      axc_q <= cnd[uw[F_AXC +: 4]];
      rbc_q <= cnd[uw[F_RBC +: 4]];
      bnc_q <= cnd[uw[F_BNC +: 4]];
      yn_q  <= cnd[uw[F_YN +: 4]];
      sc_q  <= cnd[uw[F_SC +: 4]];
      wc_q  <= cnd[uw[F_WC +: 4]];
      fc_q  <= cnd[uw[F_FC +: 4]];
      ss_q  <= uw[F_SS +: 2];
      fm_q  <= uw[F_FM +: 3];
    end

  // --------------------------------------------------------------------------
  // Table indexes
  // --------------------------------------------------------------------------
  logic [99:0] s_c;                                                             // the sum
  logic [85:0] clzi_q;
  function automatic logic [6:0] lead(input logic [85:0] v);                    // number of leading bits that are equal to the sign
    logic [95:0] t;
    logic [15:0] h;
    logic [3:0]  z, b;
    logic [1:0]  k;
    logic [6:0]  c;
    t = {v ^ {86{v[85]}}, 10'h3ff};
    c = 7'd0;
    for (int g = 5; g >= 0; g--) begin                                          // (the first group with a one wins; the last one always has some)
      h = t[95 - 16*g -: 16];
      z = {h[15:12] == 4'd0, h[11:8] == 4'd0, h[7:4] == 4'd0, h[3:0] == 4'd0};
      k = !z[3] ? 2'd0 : !z[2] ? 2'd1 : !z[1] ? 2'd2 : 2'd3;
      b = (k == 2'd0) ? h[15:12] : (k == 2'd1) ? h[11:8] : (k == 2'd2) ? h[7:4] : h[3:0];
      if (z != 4'hf) c = {3'(g), k, b[3] ? 2'd0 : b[2] ? 2'd1 : b[1] ? 2'd2 : 2'd3};
    end
    return c;
  endfunction
  wire [6:0]  lead_c  = lead(clzi_q);
  // (The shift is lead_c - 2; the -2 stands with the other operand of each sum, so that there is only one adder behind the counter.)
  wire [6:0]  shift_c = lead_c - 7'd2;
  wire [7:0]  x_e40   = xa_q[7:0] - 8'd215;                                     // e + 40
  wire [7:0]  x_e38   = xa_q[7:0] - 8'd217;
  wire [16:0] x_e3    = xa_q - 17'd16380;                                       // e + 3
  wire [16:0] x_na    = 17'd16382 - xa_q;                                       // -(e + 1)
  wire [16:0] x_e2    = xa_q - 17'd16381;                                       // e + 2
  wire [6:0]  x_p2a   = ((x_na[16:7] != 10'd0) || (x_na[6:0] > 7'd85)) ? 7'd85 : x_na[6:0];
  wire [6:0]  x_p2b   = ((x_e2[16:7] != 10'd0) || (x_e2[6:0] > 7'd85)) ? 7'd85 : x_e2[6:0];
  wire [6:0]  x_ped   = ((ed_q[15:7] != 9'd0)  || (ed_q[6:0] > 7'd85)) ? 7'd85 : ed_q[6:0];
  wire [7:0]  x_p2h   = {sa_q, ~xa_q[6:0]};                                     // -e, and the sign
  wire [8:0]  x_jm    = {1'b0, rem_q[62:55]} + {8'd0, rem_q[54]};
  wire [8:0]  x_js    = {1'b0, s_c[82:75]} + {8'd0, s_c[74]};
  wire [8:0]  x_ri    = swap_q ? den_q[62:54] : rem_q[62:54];
  wire [9:0]  x_ie    = {1'b0, s_c[84:76]} + {9'd0, s_c[75]} + (sa_q ? 10'd257 : 10'd0);
  wire [7:0]  x_it    = s_c[84:77] + {7'd0, s_c[76]};

  // (from registers only: these can go to the address of ROM B in the same clock)
  logic [9:0] ixf_c;
  always_comb
    case (u_ixa)
      4'd1:    ixf_c = {2'd0, x_e40};
      4'd3:    ixf_c = {3'd0, x_p2a};
      4'd4:    ixf_c = {2'd0, x_p2h};
      4'd6:    ixf_c = {1'b0, x_jm};
      default: ixf_c = {1'b0, x_ri};
    endcase
  always_ff @(posedge clk) begin
    case (u_ixa)
      4'd0:    ;
      4'd2:    ixa_q <= {2'd0, x_e38 + {1'b0, lead_c}};                         // e + 40 + shift
      4'd5:    ixa_q <= {3'd0, 7'd66 - lead_c};                                 // 64 - shift
      4'd7:    ixa_q <= {1'b0, x_js};
      4'd9:    ixa_q <= {2'd0, x_it};
      default: ixa_q <= ixf_c;
    endcase
    case (u_ixb)
      4'd0:    ;
      4'd6:    ixb_q <= {1'b0, x_jm};
      4'd7:    ixb_q <= {1'b0, x_js};
      4'd8:    ixb_q <= x_ie;
      4'd9:    ixb_q <= {2'd0, x_it};
      4'd11:   ixb_q <= {3'd0, x_ped};
      default: ixb_q <= {3'd0, x_p2b};
    endcase
  end

  // --------------------------------------------------------------------------
  // ROMs, register file, operands of S = Y + A * B
  // --------------------------------------------------------------------------
  logic [85:0] kbq, kyq;
  wire [10:0]  kb_ad = (u_kba ^ {3'd0, u_kbm[1] && kbc_q, 3'd0, u_kbm[0] && kbc_q, 3'd0}) + {1'b0, (u_kbx == 2'd1) ? ixa_q : (u_kbx == 2'd2) ? ixf_c : 10'd0};
  wire [10:0]  ky_ad = (u_kya ^ {7'd0, u_kym && kyc_q, 3'd0}) + ((u_kyx == 2'd1) ? {1'b0, ixb_q} : (u_kyx == 2'd2) ? {ixb_q[8:0], swap_q, sa_q} : 11'd0);
  x87_trans_kb_rom u_kb (.clk(clk), .addr(kb_ad), .q(kbq));
  x87_trans_ky_rom u_ky (.clk(clk), .addr(ky_ad), .q(kyq));

  // the sum in the format of the word: all of it, or only its fraction with sign (below 1/2, 1/512, 1/256, 1)
  logic [85:0] sf_c;
  logic        fsx_c;
  always_comb begin
    case (fm_q)
      3'd1:    fsx_c = s_c[83];
      3'd2:    fsx_c = s_c[75];
      3'd3:    fsx_c = s_c[76];
      default: fsx_c = s_c[84];
    endcase
    sf_c[75:0]  = s_c[75:0];
    sf_c[76]    = (fm_q == 3'd2) ? fsx_c : s_c[76];
    sf_c[83:77] = ((fm_q == 3'd2) || (fm_q == 3'd3)) ? {7{fsx_c}} : s_c[83:77];
    sf_c[84]    = ((fm_q == 3'd0) || (fm_q == 3'd4)) ? s_c[84] : fsx_c;
    sf_c[85]    = (fm_q == 3'd0) ? s_c[85] : fsx_c;
  end

  (* ram_style = "distributed" *) logic [85:0] rfa [0:31];
  (* ram_style = "distributed" *) logic [85:0] rfb [0:31];
  (* ram_style = "distributed" *) logic [85:0] rfc [0:31];
  wire rf_we = u_we && (wc_q == u_wp);
  always_ff @(posedge clk)
    if (rf_we) begin
      rfa[u_wa] <= sf_c;
      rfb[u_wa] <= sf_c;
      rfc[u_wa] <= sf_c;
    end
  wire [85:0] ra_v = rfa[u_ra];
  wire [85:0] rb_v = rfb[rbc_q ? u_rbb : u_rb] ^ {86{bnc_q}};
  wire [85:0] rc_v = rfc[u_rc ^ {4'd0, cnd[uw[F_RCC +: 4]]}];

  logic signed [78:0] opa_q;
  logic signed [85:0] opb_q;
  always_ff @(posedge clk) begin
    case (u_as ^ {1'b0, axc_q})
      2'd0:    opa_q <= ra_v[84:6];
      2'd1:    opa_q <= sf_c[84:6];
      2'd2:    opa_q <= {1'b0, rem_q[63:0], 14'd0};
      default: opa_q <= {1'b0, den_q, 14'd0};
    endcase
    case (u_bs)
      2'd0:    opb_q <= rb_v;
      2'd1:    opb_q <= sf_c;
      default: opb_q <= kbq;
    endcase
  end

  // Y: a table value (as it is; minus 1/4 for 2^a - 1; behind the integer part for a logarithm; negative: inverted, the 1 comes with the sum), a register, the last sum
  logic [99:0] y_q;
  logic [16:0] ey_q;
  wire  [3:0]  kyj_c = kyq[85:82] - {3'd0, u_yj};
  wire  [99:0] yk_c  = (u_yl ? {ey_q, kyq[82:0]} : {{14{kyj_c[3]}}, kyj_c, kyq[81:0]}) ^ {100{yn_q}};
  always_ff @(posedge clk) begin
    ey_q <= ex_q + {16'd0, ixb_q[8]};                                           // (index 256: the logarithm in the table is 1 too small)
    n1_q <= ((ixb_q[8:0] == 9'd0) && (ex_q == 17'sd0)) || (ixb_q[8] && (ex_q == -17'sd1));
    case (u_ys)
      2'd0:    y_q <= 100'd0;
      2'd1:    y_q <= yk_c;
      2'd2:    y_q <= {{14{rc_v[85]}}, rc_v};
      default: y_q <= s_c;
    endcase
  end

  // --------------------------------------------------------------------------
  // Multiplier: 3 x 5 DSP blocks (26 x 17 bits, the upper ones 27 x 18 signed), their 15 products in 7 rows, two levels of sums
  // --------------------------------------------------------------------------
  logic signed [26:0] ax [0:2];
  logic signed [17:0] bx [0:4];
  assign ax[0] = $signed({1'b0, opa_q[25:0]});
  assign ax[1] = $signed({1'b0, opa_q[51:26]});
  assign ax[2] = $signed(opa_q[78:52]);
  assign bx[0] = $signed({1'b0, opb_q[16:0]});
  assign bx[1] = $signed({1'b0, opb_q[33:17]});
  assign bx[2] = $signed({1'b0, opb_q[50:34]});
  assign bx[3] = $signed({1'b0, opb_q[67:51]});
  assign bx[4] = $signed(opb_q[85:68]);

  (* use_dsp = "yes" *) logic signed [44:0] pm_q [0:2][0:4];
  logic signed [44:0] pp [0:2][0:4];
  always_ff @(posedge clk)
    for (int i = 0; i < 3; i++)
      for (int j = 0; j < 5; j++) pm_q[i][j] <= ax[i] * bx[j];
  if (MLAT == 5) begin : g_preg                                                 // the output registers of the DSP blocks
    logic signed [44:0] pq_q [0:2][0:4];
    always_ff @(posedge clk) pq_q <= pm_q;
    assign pp = pq_q;
  end else begin : g_nopreg
    assign pp = pm_q;
  end

  // Rows without overlap. The sign bit of a signed product stands inverted at its place, the constant that belongs to this (-2^k for each) fills gaps; the sign of
  // pp[2][0] is extended up to bit 111, because there is no gap at its own place. (Checked: sum = A * B modulo 2^165.)
  wire [164:0] row0 = {35'h3fffeff7f, ~pp[2][2][43], pp[2][2][42:0], pp[1][1][42:0], pp[0][0][42:0]};
  wire [164:0] row1 = {18'h0, ~pp[2][3][43], pp[2][3][42:0], pp[1][2][42:0], pp[0][1][42:0], 17'h0};
  wire [164:0] row2 = {~pp[2][4][44], pp[2][4][43:0], 7'h7f, ~pp[2][1][43], pp[2][1][42:0], pp[1][0][42:0], 26'h0};
  wire [164:0] row3 = {45'h1ff, pp[1][3][42:0], pp[0][2][42:0], 34'h0};
  wire [164:0] row4 = {27'h0, ~pp[1][4][43], pp[1][4][42:0], pp[0][3][42:0], 51'h0};
  wire [164:0] row5 = {53'h0, ~pp[2][0][43], {16{pp[2][0][43]}}, pp[2][0][42:0], 52'h0};
  wire [164:0] row6 = {53'h0, ~pp[0][4][43], pp[0][4][42:0], 68'h0};
  (* use_dsp = "no" *) wire [164:0] t0_c, t1_c, pr_c;
  logic [164:0] t0_q, t1_q, t2_q, pr_q;
  assign t0_c = row0 + row1 + row2;
  assign t1_c = row3 + row4 + row5;
  assign pr_c = t0_q + t1_q + t2_q;
  always_ff @(posedge clk) begin
    t0_q <= t0_c;
    t1_q <= t1_c;
    t2_q <= row6;
    pr_q <= pr_c;
  end

  wire [85:0] x_c = ((ss_q == 2'd1) ? pr_q[163:78] : 86'd0) | ((ss_q == 2'd2) ? pr_q[99:14] : 86'd0);
  (* use_dsp = "no" *) wire [99:0] sum_c;
  assign sum_c = y_q + {{14{x_c[85]}}, x_c} + {99'd0, sc_q};
  assign s_c   = sum_c;

  always_ff @(posedge clk) begin
    if (u_cz) clzi_q <= sf_c;
    case (u_flg)
      3'd1: begin
        quad_q <= s_c[85:84] + {1'b0, s_c[83]};
        fsgn_q <= s_c[83];
      end
      3'd2:    ft_q <= (s_c[85:75] == 11'd0);
      3'd3:    ft_q <= (s_c[85:76] == 10'd0) && !swap_q && !sa_q;
      default: ;
    endcase
    if ((u_flg == 3'd4) || (u_flg == 3'd5) || (u_flg == 3'd6)) sh_q <= shift_c;
    if (st_q == S_CHK) zf_q <= 1'b0;
    else if (u_flg[2]) zf_q <= (lead_c == 7'd86);
  end

  // --------------------------------------------------------------------------
  // Special operands
  // --------------------------------------------------------------------------
  wire a_f0   = (rem_q[62:0] == 63'd0),        b_f0   = (den_q[62:0] == 63'd0);
  wire a_e0   = (xa_q[14:0] == 15'd0),         b_e0   = (xb_q[14:0] == 15'd0);
  wire a_max  = (&xa_q[14:0]),                 b_max  = (&xb_q[14:0]);
  wire a_bad  = !a_e0 && !rem_q[63],           b_bad  = !b_e0 && !den_q[63];    // an exponent, but no leading one: not a number since the 387, invalid operation
  wire a_nan  = a_max && !a_f0,                b_nan  = b_max && !b_f0;         // (these: if it is not one of those)
  wire a_inf  = a_max && a_f0,                 b_inf  = b_max && b_f0;
  wire a_zero = a_f0 && !rem_q[63],            b_zero = b_f0 && !den_q[63];
  wire a_one  = (xa_q == BIAS) && a_f0;
  wire a_ge1  = (xa_q >= BIAS);
  wire two_op = op_prem || op_atan;
  wire b_sel_nan = !a_nan || (b_nan && (rem_q[62:0] < den_q[62:0]));              // two NaNs: the larger significand, ST(0) if they are equal

  // constants of the results: 0 zero, 1 one, 2 1/2, 3 infinity, 4 quiet NaN, 5 pi, 6 pi/2, 7 pi/4, 8 3 pi/4
  logic        spec_c, sp_a, sp_b, sp_s, sp_c2;
  logic [3:0]  sp_k;
  always_comb begin
    spec_c = 1'b1;
    sp_a   = 1'b0;            // ST(0) (a NaN becomes quiet)
    sp_b   = 1'b0;            // ST(1), a NaN
    sp_s   = 1'b0;            // sign of a constant
    sp_k   = 4'd0;
    sp_c2  = 1'b0;
    if (a_bad || (two_op && b_bad)) begin
      sp_k = 4'd4;
      sp_s = 1'b1;
    end else if (a_nan || (two_op && b_nan)) begin
      sp_a = !(two_op && b_sel_nan);
      sp_b = two_op && b_sel_nan;
    end else if (op_prem) begin
      if (a_inf || b_zero)        begin sp_k = 4'd4; sp_s = 1'b1; end
      else                        begin sp_a = 1'b1; spec_c = a_zero || b_inf; end   // (also the result when |ST(0)| is the smaller one)
    end else if (op_trig) begin
      if (a_inf)                  begin sp_k = 4'd4; sp_s = 1'b1; end
      else if (a_zero || (xa_q <= BIAS - 17'sd40)) begin sp_a = !is_cos; sp_k = 4'd1; end
      else if (xa_q >= BIAS + 17'sd63) begin sp_a = 1'b1; sp_c2 = 1'b1; end
      else                        spec_c = 1'b0;
    end else if (op_atan) begin
      sp_s = sb_q;
      if (b_zero)                 sp_k = sa_q ? 4'd5 : 4'd0;
      else if (a_zero)            sp_k = 4'd6;
      else if (b_inf)             sp_k = !a_inf ? 4'd6 : sa_q ? 4'd8 : 4'd7;
      else if (a_inf)             sp_k = sa_q ? 4'd5 : 4'd0;
      else                        spec_c = 1'b0;
    end else if (op_exp) begin
      sp_s = sa_q;
      if (a_zero)                 sp_a = 1'b1;
      else if (a_inf)             begin sp_a = !sa_q; sp_k = 4'd1; end
      else if (a_one)             sp_k = sa_q ? 4'd2 : 4'd1;
      else if (a_ge1)             sp_a = 1'b1;                                  // (outside -1 .. 1 the result is undefined)
      else                        spec_c = 1'b0;
    end else if (op_log) begin
      if (a_zero)                 begin sp_k = 4'd3; sp_s = 1'b1; end
      else if (sa_q)              begin sp_k = 4'd4; sp_s = 1'b1; end
      else if (a_inf)             sp_a = 1'b1;
      else if (a_one)             sp_k = 4'd0;
      else                        spec_c = 1'b0;
    end else begin
      if (a_zero)                 sp_a = 1'b1;
      else if (sa_q && a_one)     begin sp_k = 4'd3; sp_s = 1'b1; end
      else if (sa_q && a_ge1)     begin sp_k = 4'd4; sp_s = 1'b1; end
      else if (a_inf)             sp_a = 1'b1;
      else                        spec_c = 1'b0;
    end
  end
  logic [79:0] sp_res;
  always_comb begin
    case (sp_k)
      4'd0:    sp_res = 80'h0000_0000_0000_0000_0000;
      4'd1:    sp_res = 80'h3FFF_8000_0000_0000_0000;
      4'd2:    sp_res = 80'h3FFE_8000_0000_0000_0000;
      4'd3:    sp_res = 80'h7FFF_8000_0000_0000_0000;
      4'd4:    sp_res = 80'h7FFF_C000_0000_0000_0000;
      4'd5:    sp_res = 80'h4000_C90F_DAA2_2168_C235;
      4'd6:    sp_res = 80'h3FFF_C90F_DAA2_2168_C235;
      4'd7:    sp_res = 80'h3FFE_C90F_DAA2_2168_C235;
      default: sp_res = 80'h4000_96CB_E3F9_990E_91A8;
    endcase
    sp_res[79] = sp_s;
    if (sp_a) sp_res = {sa_q, xa_q[14:0], rem_q[63], rem_q[62] || a_nan, rem_q[61:0]};
    if (sp_b) sp_res = {sb_q, xb_q[14:0], den_q[63], 1'b1, den_q[61:0]};
  end
  wire norm_c = !op_trig && (a_e0 || (two_op && b_e0));                          // (if it is nothing special: denormal numbers)

  // --------------------------------------------------------------------------
  // FPREM, FPREM1
  // --------------------------------------------------------------------------
  logic               rfst_q, part_q, na_q;
  logic [6:0]         rcnt_q;
  logic [2:0]         rq_q;
  logic signed [16:0] rx_q;                                                     // exponent of the remainder
  logic [3:0]         cc_q;
  wire [64:0]         rt_c   = rfst_q ? rem_q : {rem_q[63:0], 1'b0};
  wire [65:0]         rd_c   = {1'b0, rt_c} - {2'b00, den_q};
  wire [6:0]          rn_c   = (dab_c[15:6] != 10'd0) ? {2'b01, dab_c[4:0]} : {1'b0, dab_c[5:0]};  // the exponents come nearer by this number
  wire                rz_c   = (rem_q[64:0] == 65'd0);
  wire [64:0]         r2_c   = {rem_q[63:0], 1'b0};
  wire                rup_c  = op_q[0] && ((r2_c > {1'b0, den_q}) || ((r2_c == {1'b0, den_q}) && rq_q[0]));
  wire [2:0]          rqf_c  = rup_c ? (rq_q + 3'd1) : rq_q;
  wire                prem_h_c = op_q[0] && (dab_c == -17'sd1) && (rem_q[63:0] > den_q);           // FPREM1, 1/2 < |ST0 / ST1| < 1: 2 * divisor - dividend

  // --------------------------------------------------------------------------
  // The second one of a sine and cosine pair
  // --------------------------------------------------------------------------
  logic        pair_v_q;                                                        // registers 30 and 31 hold sine and cosine of the operand pair_q (without sign)
  logic        pair_r_q;                                                        // ... will hold them at the end of the program that runs
  logic [78:0] pair_q;
  logic        bg_q;                                                            // (S_CHK: that program was running when this instruction started)
  wire         pair_m_c = (pair_q == {xa_q[14:0], rem_q[63:0]});
  logic        kill_q;                                                          // the program that was started in advance is not needed

  // --------------------------------------------------------------------------
  // Address of the next word
  // --------------------------------------------------------------------------
  wire [8:0] pc_adv = (!run_c || u_en) ? 9'd0 : (pc_q + 9'd1);
  wire [8:0] pc_l1p = (xa_q <= BIAS - 17'sd10) ? U_L1TINY : (xa_q >= BIAS) ? U_L1BIG : sa_q ? U_L1GEN : U_L1POS;
  logic [8:0] pc_new;
  always_comb begin
    pc_ld_c = 1'b1;
    pc_new  = 9'd0;
    case (st_q)
      S_IDLE:
        case (op_sel)
          3'd2, 3'd3: begin pc_ld_c = start && !run_c; pc_new = U_TRIG; end
          3'd4:       begin pc_ld_c = start; pc_new = U_ATAN; end
          3'd5:       begin pc_ld_c = start; pc_new = U_EXP; end
          3'd6:       begin pc_ld_c = start; pc_new = U_LOG; end
          default:    pc_ld_c = start;
        endcase
      S_CHK:                                                                    // (special operands: stopped a clock later, by kill_q)
        if (op_trig) begin
          pc_ld_c = (pair_m_c && pair_v_q) || (bg_q && !(pair_m_c && pair_r_q));
          pc_new  = (pair_m_c && pair_v_q) ? U_PAIR : U_TRIG;
        end else begin
          pc_ld_c = op_l1p || (op_prem && prem_h_c);
          pc_new  = op_l1p ? pc_l1p : U_REMH;
        end
      S_GO:
        if (op_prem)      begin pc_ld_c = prem_h_c; pc_new = U_REMH; end
        else if (op_atan) pc_new = U_ATAN;
        else if (op_exp)  pc_new = U_EXP;
        else if (op_log)  pc_new = U_LOG;
        else              pc_new = pc_l1p;
      S_WAIT: begin pc_ld_c = pair_v_q; pc_new = U_PAIR; end
      S_RFIN: begin pc_ld_c = !part_q && !rz_c && rup_c; pc_new = U_REMD; end
      default: pc_ld_c = 1'b0;
    endcase
    pc_c = pc_ld_c ? pc_new : kill_q ? 9'd0 : pc_adv;
    if (rst || abort) begin
      pc_ld_c = 1'b1;
      pc_c    = 9'd0;
    end
  end
  always_ff @(posedge clk) begin
    pc_q   <= pc_c;
    kill_q <= (st_q == S_CHK) && (spec_c || norm_c);
  end

  // --------------------------------------------------------------------------
  // Result: normalised in two steps (0, 8 or 16 bits, then 0 to 7 bits; 24 bits a clock before that if there are more leading zeros). Exponents near the lower end
  // take a third step, where denormal results go back to the right, one bit a clock.
  // --------------------------------------------------------------------------
  logic               fr1_q, fr2_q, fr3_q;                                      // the steps
  logic [99:0]        fr_q, fn_q;                                               // bit 84: 2^(fx - bias)
  logic signed [16:0] fx_q, fnx_q;
  logic               fsg_q;
  logic               fty_q;                                                    // may be denormal
  logic signed [16:0] fe_q;
  wire                fr_ld = u_fl && (fc_q == u_fp) && (st_q == S_RUN);

  logic signed [16:0] fxb_c, fxs_c, fxk_c;
  always_comb begin
    fxb_c = BIAS;
    fxs_c = 17'sd0;
    fxk_c = {{13{u_fk[3]}}, u_fk};
    case (u_fe)
      4'd1:    fxb_c = xa_q;
      4'd2:    fxs_c = {1'b0, ed_q};
      4'd3:    fxs_c = {10'd0, sh_q};
      4'd4:    fxb_c = ft_q ? xa_q : (BIAS - 17'sd1);
      4'd5:    if (ft_q) fxs_c = {1'b0, ed_q};
      4'd6:    if (n1_q) fxs_c = {10'd0, sh_q};
      4'd7:    if (!cpart_q) begin fxb_c = BIAS + 17'sd1; fxs_c = {10'd0, sh_q}; end
      4'd8:    fxb_c = rx_q;
      default: ;
    endcase
  end
  logic sgn_c;
  always_comb
    case (op_q)
      3'd2:    sgn_c = sa_q ^ quad_q[1] ^ (!cpart_q && fsgn_q);
      3'd3:    sgn_c = cpart_q ? quad_q[1] : (!quad_q[1] ^ fsgn_q);
      3'd4:    sgn_c = sb_q;
      3'd6:    sgn_c = ex_q[16];
      3'd5, 3'd7: sgn_c = sa_q;
      default: sgn_c = !sa_q;                                                   // (FPREM1: divisor - dividend, divisor - remainder)
    endcase

  wire        fz0_c = (fr_q[99:92] != 8'd0), fz1_c = (fr_q[91:84] != 8'd0), fz2_c = (fr_q[83:76] != 8'd0);
  logic [2:0] fl_c;
  always_comb begin
    if      (fn_q[99]) fl_c = 3'd0;
    else if (fn_q[98]) fl_c = 3'd1;
    else if (fn_q[97]) fl_c = 3'd2;
    else if (fn_q[96]) fl_c = 3'd3;
    else if (fn_q[95]) fl_c = 3'd4;
    else if (fn_q[94]) fl_c = 3'd5;
    else if (fn_q[93]) fl_c = 3'd6;
    else               fl_c = 3'd7;
  end
  wire [99:0]        fs_c    = fn_q << fl_c;
  // All results but the logarithm of a power of two are irrational numbers. (x >= 2^64: 1 + x is no power of two, but looks like one when x is.)
  wire               finex_c = !op_prem && !(zf_q && (op_log || (op_l1p && (xa_q < BIAS + 17'sd64))));
  wire signed [16:0] fe_c    = fnx_q + 17'sd15 - $signed({14'd0, fl_c});

  // --------------------------------------------------------------------------
  // Control
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      st_q        <= S_IDLE;
      done        <= 1'b0;
      need_rnd    <= 1'b0;
      res         <= 80'd0;
      fpcc_out    <= 4'd0;
      rnd_sgn_out <= 1'b0;
      rnd_exp_out <= 16'd0;
      rnd_grs_out <= 67'd0;
      pair_v_q    <= 1'b0;
      pair_r_q    <= 1'b0;
      bg_q        <= 1'b0;
      fr1_q       <= 1'b0;
      fr2_q       <= 1'b0;
      fr3_q       <= 1'b0;
    end else begin
      done     <= 1'b0;
      need_rnd <= 1'b0;

      // ---- flags that are also written at the start
      if (u_flg == 3'd1) cpart_q <= s_c[84] ^ s_c[83] ^ is_cos;
      if (u_flg == 3'd5) ex_q    <= 17'sd2 - $signed({10'd0, lead_c});           // -shift
      if (u_flg == 3'd6) ex_q    <= $signed(x_e3) - $signed({10'd0, lead_c});    // e + 1 - shift
      if (u_pv) begin
        pair_v_q <= pair_r_q;
        pair_r_q <= 1'b0;
      end

      // ---- result
      fr1_q <= 1'b0;
      fr2_q <= 1'b0;
      if (fr_ld) begin
        fr_q  <= s_c;
        fx_q  <= fxb_c - fxs_c + fxk_c;
        fsg_q <= sgn_c;
        fr1_q <= 1'b1;
      end
      if (fr1_q) begin
        if (fz0_c || fz1_c || fz2_c) begin
          fn_q  <= fz0_c ? fr_q : fz1_c ? {fr_q[91:0], 8'd0} : {fr_q[83:0], 16'd0};
          fnx_q <= fx_q - (fz0_c ? 17'sd0 : fz1_c ? 17'sd8 : 17'sd16);
          fty_q <= (fx_q < 17'sd16);
          fr2_q <= 1'b1;
        end else begin
          fr_q  <= {fr_q[75:0], 24'd0};
          fx_q  <= fx_q - 17'sd24;
          fr1_q <= 1'b1;
        end
      end
      if (fr2_q) begin
        rnd_grs_out <= {fs_c[99:34], (fs_c[33:0] != 34'd0) || finex_c};
        rnd_exp_out <= fe_c[15:0];
        rnd_sgn_out <= fsg_q;
        fe_q        <= fe_c;
        if (op_prem) fpcc_out <= cc_q;
        if (fty_q)
          fr3_q <= 1'b1;
        else begin
          done     <= 1'b1;
          need_rnd <= 1'b1;
          st_q     <= S_IDLE;
        end
      end
      if (fr3_q) begin                                                          // (denormal: exponent 1 without leading one, x87_fpu writes 0 for it)
        rnd_exp_out <= fe_q[15:0];
        if (fe_q > 17'sd0) begin
          fr3_q    <= 1'b0;
          done     <= 1'b1;
          need_rnd <= 1'b1;
          st_q     <= S_IDLE;
        end else if (fe_q < -17'sd66) begin                                     // (nothing left of it)
          rnd_grs_out <= 67'd1;
          fe_q        <= 17'sd1;
        end else begin
          rnd_grs_out <= {1'b0, rnd_grs_out[66:2], rnd_grs_out[1] || rnd_grs_out[0]};
          fe_q        <= fe_q + 17'sd1;
        end
      end

      // ---- instruction. The wide registers are loaded by the state alone (what is not needed is not looked at): the decisions about special operands only go to
      // the few control bits.
      if (st_q == S_CHK)  res <= sp_res;
      if (st_q == S_GO)   res <= {sa_q, xa_q[14:0], rem_q[63:0]};
      if (st_q == S_RFIN) res <= {sa_q, 79'd0};
      if ((st_q == S_GO) || (st_q == S_RFIN)) begin
        fr_q  <= {16'd0, rem_q[63:0], 20'd0};
        fx_q  <= ((st_q == S_GO) ? xa_q : rx_q) + 17'sd1;
        fsg_q <= sa_q;
      end
      if ((st_q == S_CHK) || (st_q == S_GO)) begin
        ex_q   <= xa_q - BIAS;
        part_q <= (dab_c[15:6] != 10'd0);
        rcnt_q <= rn_c;
        rx_q   <= xa_q - $signed({10'd0, rn_c});
        rq_q   <= 3'd0;
      end
      if ((st_q == S_CHK) && op_trig && !(pair_m_c && (pair_v_q || pair_r_q))) begin
        pair_q   <= {xa_q[14:0], rem_q[63:0]};                                  // (a special operand, too: it never gets as far as the comparison)
        pair_v_q <= 1'b0;
      end

      if ((st_q == S_IDLE) && start) begin
        op_q     <= op_sel;
        sa_q     <= fa[79];
        sb_q     <= fb[79];
        xa_q     <= {2'b00, fa[78:64]};
        xb_q     <= {2'b00, fb[78:64]};
        rem_q    <= {1'b0, fa[63:0]};
        den_q    <= fb[63:0];
        fpcc_out <= 4'd0;
        cc_q     <= 4'd0;
        na_q     <= 1'b0;
        bg_q     <= run_c;
        st_q     <= S_CHK;
      end

      if (st_q == S_CHK) begin
        rfst_q   <= 1'b1;
        fpcc_out <= {1'b0, sp_c2, 2'b00};
        if (!op_trig) begin                                                     // (its program overwrites the shift count)
          pair_v_q <= 1'b0;
          pair_r_q <= 1'b0;
        end
        if (spec_c) begin
          done     <= 1'b1;
          st_q     <= S_IDLE;
          pair_r_q <= 1'b0;                                                     // (the program that ran has been stopped)
        end else if (norm_c) begin
          if (xa_q == 17'sd0) xa_q <= 17'sd1;
          if (xb_q == 17'sd0) xb_q <= 17'sd1;
          na_q   <= !rem_q[63];
          rfst_q <= 1'b0;
          st_q   <= S_NORM;
        end else if (op_trig) begin
          if (pair_m_c && pair_v_q) begin
            cpart_q <= quad_q[0] ^ is_cos;
            st_q    <= S_RUN;
          end else if (pair_m_c && pair_r_q) begin
            st_q <= S_WAIT;
          end else begin
            pair_r_q <= 1'b1;
            st_q     <= S_RUN;
          end
        end else if (!op_prem) begin
          st_q <= S_RUN;
        end
      end

      if ((st_q == S_WAIT) && pair_v_q) begin
        cpart_q <= quad_q[0] ^ is_cos;
        st_q    <= S_RUN;
      end

      if (st_q == S_NORM) begin
        if (!rem_q[63]) begin
          rem_q <= rt_c;
          xa_q  <= xa_q - 17'sd1;
        end else if (two_op && !den_q[63]) begin
          den_q <= {den_q[62:0], 1'b0};
          xb_q  <= xb_q - 17'sd1;
        end else begin
          st_q  <= S_GO;
        end
      end

      if (st_q == S_GO) begin
        rfst_q <= 1'b1;
        if (!op_prem) st_q <= S_RUN;
      end

      if (op_prem && (((st_q == S_CHK) && !spec_c && !norm_c) || (st_q == S_GO))) begin
        if (dab_c[16]) begin
          if (prem_h_c) begin                                                   // the quotient rounds to 1
            cc_q <= 4'b0010;
            st_q <= S_RUN;
          end else if (na_q) begin                                              // ST(0) itself, but its significand has been shifted
            fr1_q <= 1'b1;
            st_q  <= S_RUN;
          end else begin                                                        // ST(0) itself
            done <= 1'b1;
            st_q <= S_IDLE;
          end
        end else begin
          st_q <= S_REM;
        end
      end

      if (st_q == S_REM) begin
        rem_q  <= rd_c[65] ? rt_c : rd_c[64:0];
        rq_q   <= {rq_q[1:0], !rd_c[65]};
        rfst_q <= 1'b0;
        rcnt_q <= rcnt_q - 7'd1;
        if (rcnt_q == 7'd0) st_q <= S_RFIN;
      end

      if (st_q == S_RFIN) begin
        st_q  <= S_RUN;
        cc_q  <= part_q ? 4'b0100 : {rqf_c[1], 1'b0, rqf_c[0], rqf_c[2]};
        if (rz_c) begin                                                         // (a partial step without remainder: the quotient is a multiple of 2^32)
          fpcc_out <= part_q ? 4'd0 : {rq_q[1], 1'b0, rq_q[0], rq_q[2]};
          done     <= 1'b1;
          st_q     <= S_IDLE;
        end else if (part_q || !rup_c) begin
          fr1_q <= 1'b1;
        end
      end

      if (abort) begin
        st_q     <= S_IDLE;
        done     <= 1'b0;
        need_rnd <= 1'b0;
        fr1_q    <= 1'b0;
        fr2_q    <= 1'b0;
        fr3_q    <= 1'b0;
        pair_r_q <= 1'b0;
      end
    end
  end

`ifdef SIMULATION
  always_ff @(posedge clk)
    if (!rst) begin
      if ((st_q == S_WAIT) && !run_c && !pair_v_q) $fatal(1, "x87_trans: the second one of a pair waits for nothing");
      if (fr1_q && (fr_q == 100'd0)) $fatal(1, "x87_trans: operation %0d without result, %h %h", op_q, {sa_q, xa_q[14:0], rem_q[63:0]}, {sb_q, xb_q[14:0], den_q});
      if (start && (st_q != S_IDLE)) $fatal(1, "x87_trans: started twice");
    end
`endif

endmodule
