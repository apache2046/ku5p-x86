// DSP48E2.v - behaviour of the DSP block for netlist simulation (sim/ut/gate.py): multiplier with pre-adder, X/Y/Z/W multiplexers, the four adder modes,
// all registers, cascades of P. Written from UG579. Anything else stops the simulation.
`timescale 1ps/1ps
module DSP48E2 #(
  parameter integer ACASCREG = 1, ADREG = 1, ALUMODEREG = 1, AREG = 1, BCASCREG = 1, BREG = 1, CARRYINREG = 1, CARRYINSELREG = 1, CREG = 1, DREG = 1, INMODEREG = 1, MREG = 1, OPMODEREG = 1, PREG = 1,
  parameter AMULTSEL = "A", AUTORESET_PATDET = "NO_RESET", AUTORESET_PRIORITY = "RESET", A_INPUT = "DIRECT", BMULTSEL = "B", B_INPUT = "DIRECT", PREADDINSEL = "A", SEL_MASK = "MASK", SEL_PATTERN = "PATTERN",
  parameter USE_MULT = "MULTIPLY", USE_PATTERN_DETECT = "NO_PATDET", USE_SIMD = "ONE48", USE_WIDEXOR = "FALSE", XORSIMD = "XOR24_48_96",
  parameter [47:0] MASK = 48'h3FFFFFFFFFFF, PATTERN = 48'h0, RND = 48'h0, parameter [3:0] IS_ALUMODE_INVERTED = 0, parameter [0:0] IS_CARRYIN_INVERTED = 0, IS_CLK_INVERTED = 0, parameter [4:0] IS_INMODE_INVERTED = 0,
  parameter [8:0] IS_OPMODE_INVERTED = 0, parameter [0:0] IS_RSTALLCARRYIN_INVERTED = 0, IS_RSTALUMODE_INVERTED = 0, IS_RSTA_INVERTED = 0, IS_RSTB_INVERTED = 0, IS_RSTCTRL_INVERTED = 0, IS_RSTC_INVERTED = 0, IS_RSTD_INVERTED = 0,
  IS_RSTINMODE_INVERTED = 0, IS_RSTM_INVERTED = 0, IS_RSTP_INVERTED = 0
) (
  output [29:0] ACOUT, output [17:0] BCOUT, output CARRYCASCOUT, output [3:0] CARRYOUT, output MULTSIGNOUT, OVERFLOW, output [47:0] P, output PATTERNBDETECT, PATTERNDETECT, output [47:0] PCOUT, output UNDERFLOW, output [7:0] XOROUT,
  input [29:0] A, ACIN, input [3:0] ALUMODE, input [17:0] B, BCIN, input [47:0] C, input CARRYCASCIN, CARRYIN, input [2:0] CARRYINSEL, input CEA1, CEA2, CEAD, CEALUMODE, CEB1, CEB2, CEC, CECARRYIN, CECTRL, CED, CEINMODE, CEM, CEP, CLK,
  input [26:0] D, input [4:0] INMODE, input MULTSIGNIN, input [8:0] OPMODE, input [47:0] PCIN, input RSTA, RSTALLCARRYIN, RSTALUMODE, RSTB, RSTC, RSTCTRL, RSTD, RSTINMODE, RSTM, RSTP
);
  initial if ((ACASCREG != AREG && ACASCREG != 1) || (BCASCREG != BREG && BCASCREG != 1) || USE_SIMD != "ONE48" || USE_WIDEXOR != "FALSE" || USE_PATTERN_DETECT != "NO_PATDET") begin $display("DSP48E2 model: configuration not supported in %m: %s %s %s", AMULTSEL, BMULTSEL, USE_SIMD); $stop; end
  wire [29:0] a_in = (A_INPUT == "CASCADE") ? ACIN : A; wire [17:0] b_in = (B_INPUT == "CASCADE") ? BCIN : B;
  reg [29:0] a1 = 0, a2 = 0; reg [17:0] b1 = 0, b2 = 0; reg [47:0] c1 = 0, p1 = 0; reg signed [44:0] m1 = 0; reg [8:0] op1 = 0; reg [3:0] al1 = 0; reg ci1 = 0; reg [2:0] cs1 = 0;
  wire [29:0] a_q = (AREG == 0) ? a_in : a2; wire [17:0] b_q = (BREG == 0) ? b_in : b2; wire [47:0] c_q = (CREG == 0) ? C : c1; wire [8:0] op = (OPMODEREG == 0) ? OPMODE ^ IS_OPMODE_INVERTED : op1; wire [3:0] al = (ALUMODEREG == 0) ? ALUMODE ^ IS_ALUMODE_INVERTED : al1;
  wire ci = (CARRYINREG == 0) ? CARRYIN ^ IS_CARRYIN_INVERTED : ci1; wire [2:0] cs = (CARRYINSELREG == 0) ? CARRYINSEL : cs1;
  // pre-adder: D +- A (or B), each of them can be switched off
  reg [26:0] d1 = 0, ad1 = 0; reg [4:0] im1 = 0; wire [4:0] im = (INMODEREG == 0) ? INMODE ^ IS_INMODE_INVERTED : im1; wire [26:0] d_q = (DREG == 0) ? D : d1;
  wire [26:0] a_m = (PREADDINSEL == "A" && im[1]) ? 27'd0 : im[0] ? a1[26:0] : a_q[26:0]; wire [17:0] b_m = (PREADDINSEL == "B" && im[1]) ? 18'd0 : im[4] ? b1 : b_q;
  wire [26:0] pre = (PREADDINSEL == "B") ? {{9{b_m[17]}}, b_m} : a_m, dg = im[2] ? d_q : 27'd0, ad = im[3] ? dg - pre : dg + pre, ad_q = (ADREG == 0) ? ad : ad1;
  wire signed [26:0] ma = (AMULTSEL == "AD") ? ad_q : a_m; wire signed [17:0] mb = (BMULTSEL == "AD") ? ad_q[17:0] : b_m;
  wire signed [44:0] m = (USE_MULT == "NONE") ? 45'sd0 : ma * mb; wire signed [44:0] m_q = (MREG == 0) ? m : m1; wire [47:0] me = {{3{m_q[44]}}, m_q};
  wire [47:0] w = (op[8:7] == 2'd0) ? 48'd0 : (op[8:7] == 2'd1) ? p1 : (op[8:7] == 2'd2) ? RND : c_q;
  wire [47:0] x = (op[1:0] == 2'd0) ? 48'd0 : (op[1:0] == 2'd1) ? me : (op[1:0] == 2'd2) ? p1 : {a_q, b_q};
  wire [47:0] y = (op[3:2] == 2'd0 || op[3:2] == 2'd1) ? 48'd0 : (op[3:2] == 2'd2) ? 48'hFFFFFFFFFFFF : c_q;       // (X = Y = 01: the product, counted once in X)
  wire [47:0] z = (op[6:4] == 3'd0) ? 48'd0 : (op[6:4] == 3'd1) ? PCIN : (op[6:4] == 3'd2 || op[6:4] == 3'd4) ? p1 : (op[6:4] == 3'd3) ? c_q : (op[6:4] == 3'd5) ? {{17{PCIN[47]}}, PCIN[47:17]} : {{17{p1[47]}}, p1[47:17]};
  wire cin = (cs == 3'd0) ? ci : (cs == 3'd2) ? CARRYCASCIN : 1'b0; wire [47:0] s = w + x + y + {47'd0, cin};
  wire [47:0] r = (al == 4'd0) ? z + s : (al == 4'd1) ? ~z + s : (al == 4'd2) ? ~(z + s) : z - s;
  always @(posedge CLK) begin
    if (RSTA ^ IS_RSTA_INVERTED) begin a1 <= 0; a2 <= 0; end else begin if (CEA1) a1 <= a_in; if (CEA2) a2 <= (AREG == 2) ? a1 : a_in; end
    if (RSTB ^ IS_RSTB_INVERTED) begin b1 <= 0; b2 <= 0; end else begin if (CEB1) b1 <= b_in; if (CEB2) b2 <= (BREG == 2) ? b1 : b_in; end
    if (RSTD ^ IS_RSTD_INVERTED) begin d1 <= 0; ad1 <= 0; end else begin if (CED) d1 <= D; if (CEAD) ad1 <= ad; end
    if (RSTINMODE ^ IS_RSTINMODE_INVERTED) im1 <= 0; else if (CEINMODE) im1 <= INMODE ^ IS_INMODE_INVERTED;
    if (RSTC ^ IS_RSTC_INVERTED) c1 <= 0; else if (CEC) c1 <= C;
    if (RSTM ^ IS_RSTM_INVERTED) m1 <= 0; else if (CEM) m1 <= m;
    if (RSTP ^ IS_RSTP_INVERTED) p1 <= 0; else if (CEP) p1 <= r;
    if (RSTCTRL ^ IS_RSTCTRL_INVERTED) begin op1 <= 0; cs1 <= 0; end else if (CECTRL) begin op1 <= OPMODE ^ IS_OPMODE_INVERTED; cs1 <= CARRYINSEL; end
    if (RSTALUMODE ^ IS_RSTALUMODE_INVERTED) al1 <= 0; else if (CEALUMODE) al1 <= ALUMODE ^ IS_ALUMODE_INVERTED;
    if (RSTALLCARRYIN ^ IS_RSTALLCARRYIN_INVERTED) ci1 <= 0; else if (CECARRYIN) ci1 <= CARRYIN ^ IS_CARRYIN_INVERTED;
    if (al[3:2] != 2'd0 || (cs != 3'd0 && cs != 3'd2)) begin $display("DSP48E2 model: mode not supported in %m: ALUMODE %b CARRYINSEL %b", al, cs); $stop; end
  end
  assign P = (PREG == 0) ? r : p1; assign PCOUT = P; assign ACOUT = (ACASCREG == AREG) ? a_q : a1; assign BCOUT = (BCASCREG == BREG) ? b_q : b1; assign CARRYCASCOUT = 0; assign CARRYOUT = 0; assign MULTSIGNOUT = m_q[44]; assign OVERFLOW = 0; assign UNDERFLOW = 0; assign PATTERNDETECT = 0; assign PATTERNBDETECT = 0; assign XOROUT = 0;
endmodule
