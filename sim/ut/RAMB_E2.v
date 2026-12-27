// RAMB_E2.v - behaviour of RAMB36E2 and RAMB18E2 for netlist simulation (sim/ut/gate.py): both ports with all widths (true and simple dual port), byte enables, write modes,
// output registers, reset values, first contents, cascades of outputs. Written from UG573. Anything else stops the simulation.
// Read and write of one place in one clock of a common clock: the old contents if the writing port is READ_FIRST; otherwise the block does not say, and here comes the inverse.
`timescale 1ps/1ps
module ramb_core #(
  parameter integer LINES = 512, AW = 15, RWA = 0, RWB = 0, WWA = 0, WWB = 0, REGA = 0, REGB = 0,
  parameter WMA = "NO_CHANGE", WMB = "NO_CHANGE", COMMON = 0, parameter [71:0] INITA = 0, INITB = 0, SRA = 0, SRB = 0,
  parameter [64*LINES-1:0] DATA = 0, parameter [8*LINES-1:0] PAR = 0
) (
  input clka, ena, rsta, cea, rstrega, input [7:0] wea, input [AW-1:0] aa, input [63:0] da, input [7:0] pa, output [63:0] qa, output [7:0] ra,
  input clkb, enb, rstb, ceb, rstregb, input [7:0] web, input [AW-1:0] ab, input [63:0] db, input [7:0] pb, output [63:0] qb, output [7:0] rb
);
  reg [63:0] d [0:LINES-1]; reg [7:0] p [0:LINES-1]; reg [71:0] la, lb, oa, ob; integer i;
  initial begin for (i = 0; i < LINES; i = i + 1) begin d[i] = DATA[64*i +: 64]; p[i] = PAR[8*i +: 8]; end la = INITA; lb = INITB; oa = INITA; ob = INITB; end
  function integer bits(input integer w); bits = w >= 9 ? w / 9 * 8 : w == 0 ? 1 : w; endfunction                     // data bits of a width
  function [71:0] pick(input [63:0] x, input [7:0] y, input [5:0] at, input integer w); integer n, s; begin           // {parity, data}
    n = bits(w); s = at & ~(n - 1); pick[63:0] = (x >> s) & (n == 64 ? {64{1'b1}} : (64'd1 << n) - 64'd1); pick[71:64] = w >= 9 ? (y >> (s / 8)) & ((9'd1 << (n / 8)) - 9'd1) : 8'd0; end
  endfunction
  function [71:0] put(input [63:0] x, input [7:0] y, input [5:0] at, input integer w, input [7:0] we, input [63:0] v, input [7:0] vp); integer n, s, k; begin
    n = bits(w); s = at & ~(n - 1); put = {y, x};
    if (w < 9) begin if (we[0]) for (k = 0; k < n; k = k + 1) put[s + k] = v[k]; end
    else for (k = 0; k < n / 8; k = k + 1) if (we[k]) begin put[s + 8*k +: 8] = v[8*k +: 8]; put[64 + s / 8 + k] = vp[k]; end end
  endfunction
  function same(input [AW-1:0] x, input integer wx, input [AW-1:0] y, input integer wy); integer m; begin m = bits(wx) > bits(wy) ? bits(wx) : bits(wy); same = (x & ~(m - 1)) == (y & ~(m - 1)); end endfunction
  wire wa = ena && |wea && WWA != 0, wb = enb && |web && WWB != 0;
  wire hita = COMMON != 0 && wb && WMB != "READ_FIRST" && same(aa, RWA, ab, WWB), hitb = COMMON != 0 && wa && WMA != "READ_FIRST" && same(ab, RWB, aa, WWA);
  wire [71:0] na = put(d[aa[AW-1:6]], p[aa[AW-1:6]], aa[5:0], WWA, wea, da, pa), nb = put(d[ab[AW-1:6]], p[ab[AW-1:6]], ab[5:0], WWB, web, db, pb);
  wire [71:0] olda = pick(d[aa[AW-1:6]], p[aa[AW-1:6]], aa[5:0], RWA), oldb = pick(d[ab[AW-1:6]], p[ab[AW-1:6]], ab[5:0], RWB), newa = pick(na[63:0], na[71:64], aa[5:0], RWA), newb = pick(nb[63:0], nb[71:64], ab[5:0], RWB);
  always @(posedge clka) begin
    if (wa) begin d[aa[AW-1:6]] <= na[63:0]; p[aa[AW-1:6]] <= na[71:64]; end
    if (ena && RWA != 0) begin if (rsta) la <= SRA; else if (hita) la <= ~olda; else if (!wa || WMA == "READ_FIRST") la <= olda; else if (WMA == "WRITE_FIRST") la <= newa; end
    if (rstrega && cea) oa <= SRA; else if (cea) oa <= la;
  end
  always @(posedge clkb) begin
    if (wb) begin d[ab[AW-1:6]] <= nb[63:0]; p[ab[AW-1:6]] <= nb[71:64]; end
    if (enb && RWB != 0) begin if (rstb) lb <= SRB; else if (hitb) lb <= ~oldb; else if (!wb || WMB == "READ_FIRST") lb <= oldb; else if (WMB == "WRITE_FIRST") lb <= newb; end
    if (rstregb && ceb) ob <= SRB; else if (ceb) ob <= lb;
  end
  assign {ra, qa} = REGA != 0 ? oa : la; assign {rb, qb} = REGB != 0 ? ob : lb;
endmodule

module RAMB36E2 #(
  parameter CASCADE_ORDER_A = "NONE", CASCADE_ORDER_B = "NONE", CLOCK_DOMAINS = "INDEPENDENT", parameter integer DOA_REG = 1, DOB_REG = 1, parameter ENADDRENA = "FALSE", ENADDRENB = "FALSE", EN_ECC_PIPE = "FALSE", EN_ECC_READ = "FALSE", EN_ECC_WRITE = "FALSE",
  parameter INIT_FILE = "NONE", RDADDRCHANGEA = "FALSE", RDADDRCHANGEB = "FALSE", RSTREG_PRIORITY_A = "RSTREG", RSTREG_PRIORITY_B = "RSTREG", SIM_COLLISION_CHECK = "ALL", SLEEP_ASYNC = "FALSE", WRITE_MODE_A = "NO_CHANGE", WRITE_MODE_B = "NO_CHANGE",
  parameter integer READ_WIDTH_A = 0, READ_WIDTH_B = 0, WRITE_WIDTH_A = 0, WRITE_WIDTH_B = 0, parameter [35:0] INIT_A = 0, INIT_B = 0, SRVAL_A = 0, SRVAL_B = 0,
  parameter [0:0] IS_CLKARDCLK_INVERTED = 0, IS_CLKBWRCLK_INVERTED = 0, IS_ENARDEN_INVERTED = 0, IS_ENBWREN_INVERTED = 0, IS_RSTRAMARSTRAM_INVERTED = 0, IS_RSTRAMB_INVERTED = 0, IS_RSTREGARSTREG_INVERTED = 0, IS_RSTREGB_INVERTED = 0,
  parameter [255:0] @P36@,
  parameter [255:0] @I36@
) (
  output [31:0] CASDOUTA, CASDOUTB, output [3:0] CASDOUTPA, CASDOUTPB, output CASOUTDBITERR, CASOUTSBITERR, DBITERR, SBITERR, output [31:0] DOUTADOUT, DOUTBDOUT, output [3:0] DOUTPADOUTP, DOUTPBDOUTP, output [7:0] ECCPARITY, output [8:0] RDADDRECC,
  input [14:0] ADDRARDADDR, ADDRBWRADDR, input ADDRENA, ADDRENB, CASDIMUXA, CASDIMUXB, input [31:0] CASDINA, CASDINB, input [3:0] CASDINPA, CASDINPB, input CASDOMUXA, CASDOMUXB, CASDOMUXEN_A, CASDOMUXEN_B, CASINDBITERR, CASINSBITERR,
  input CASOREGIMUXA, CASOREGIMUXB, CASOREGIMUXEN_A, CASOREGIMUXEN_B, CLKARDCLK, CLKBWRCLK, input [31:0] DINADIN, DINBDIN, input [3:0] DINPADINP, DINPBDINP, input ECCPIPECE, ENARDEN, ENBWREN, INJECTDBITERR, INJECTSBITERR,
  input REGCEAREGCE, REGCEB, RSTRAMARSTRAM, RSTRAMB, RSTREGARSTREG, RSTREGB, SLEEP, input [3:0] WEA, input [7:0] WEBWE
);
  localparam wide_r = READ_WIDTH_A == 72, wide_w = WRITE_WIDTH_B == 72;
  initial if (EN_ECC_READ != "FALSE" || EN_ECC_WRITE != "FALSE" || IS_CLKARDCLK_INVERTED || IS_CLKBWRCLK_INVERTED || (CASCADE_ORDER_A != "NONE" && DOA_REG != 0) || (CASCADE_ORDER_B != "NONE" && DOB_REG != 0) || INIT_FILE != "NONE") begin $display("RAMB36E2 model: configuration not supported in %m"); $stop; end
  wire [63:0] qa, qb; wire [7:0] ra, rb; reg ma = 0, mb = 0;
  ramb_core #(.LINES(512), .AW(15), .RWA(READ_WIDTH_A), .RWB(wide_r ? 0 : READ_WIDTH_B), .WWA(wide_w ? 0 : WRITE_WIDTH_A), .WWB(WRITE_WIDTH_B), .REGA(DOA_REG), .REGB(DOB_REG), .WMA(WRITE_MODE_A), .WMB(WRITE_MODE_B), .COMMON(CLOCK_DOMAINS == "COMMON"),
    .INITA({4'd0, INIT_A[35:32], 32'd0, INIT_A[31:0]}), .INITB({4'd0, INIT_B[35:32], 32'd0, INIT_B[31:0]}), .SRA({4'd0, SRVAL_A[35:32], 32'd0, SRVAL_A[31:0]}), .SRB({4'd0, SRVAL_B[35:32], 32'd0, SRVAL_B[31:0]}),
    .DATA({@D36@}), .PAR({@Q36@})) core (
    .clka(CLKARDCLK), .ena(ENARDEN ^ IS_ENARDEN_INVERTED), .rsta(RSTRAMARSTRAM ^ IS_RSTRAMARSTRAM_INVERTED), .cea(REGCEAREGCE), .rstrega(RSTREGARSTREG ^ IS_RSTREGARSTREG_INVERTED), .wea({4'd0, WEA}), .aa(ADDRARDADDR), .da({32'd0, DINADIN}), .pa({4'd0, DINPADINP}), .qa(qa), .ra(ra),
    .clkb(CLKBWRCLK), .enb(ENBWREN ^ IS_ENBWREN_INVERTED), .rstb(RSTRAMB ^ IS_RSTRAMB_INVERTED), .ceb(REGCEB), .rstregb(RSTREGB ^ IS_RSTREGB_INVERTED), .web(WEBWE), .ab(ADDRBWRADDR), .db(wide_w ? {DINBDIN, DINADIN} : {32'd0, DINBDIN}), .pb(wide_w ? {DINPBDINP, DINPADINP} : {4'd0, DINPBDINP}), .qb(qb), .rb(rb));
  always @(posedge CLKARDCLK) begin if (CASDOMUXEN_A) ma <= CASDOMUXA;
    if ((CASCADE_ORDER_A != "NONE" && CASDIMUXA) || (CASCADE_ORDER_B != "NONE" && CASDIMUXB) || SLEEP) begin $display("RAMB36E2 model: cascaded input or sleep in %m"); $stop; end end
  always @(posedge CLKBWRCLK) if (CASDOMUXEN_B) mb <= CASDOMUXB;
  wire ca = (CASCADE_ORDER_A == "LAST" || CASCADE_ORDER_A == "MIDDLE") && ma, cb = (CASCADE_ORDER_B == "LAST" || CASCADE_ORDER_B == "MIDDLE") && (wide_r ? ma : mb);
  assign DOUTADOUT = ca ? CASDINA : qa[31:0]; assign DOUTPADOUTP = ca ? CASDINPA : ra[3:0]; assign DOUTBDOUT = cb ? CASDINB : wide_r ? qa[63:32] : qb[31:0]; assign DOUTPBDOUTP = cb ? CASDINPB : wide_r ? ra[7:4] : rb[3:0];
  assign CASDOUTA = DOUTADOUT; assign CASDOUTB = DOUTBDOUT; assign CASDOUTPA = DOUTPADOUTP; assign CASDOUTPB = DOUTPBDOUTP; assign CASOUTDBITERR = 0; assign CASOUTSBITERR = 0; assign DBITERR = 0; assign SBITERR = 0; assign ECCPARITY = 0; assign RDADDRECC = 0;
endmodule

module RAMB18E2 #(
  parameter CASCADE_ORDER_A = "NONE", CASCADE_ORDER_B = "NONE", CLOCK_DOMAINS = "INDEPENDENT", parameter integer DOA_REG = 1, DOB_REG = 1, parameter ENADDRENA = "FALSE", ENADDRENB = "FALSE",
  parameter INIT_FILE = "NONE", RDADDRCHANGEA = "FALSE", RDADDRCHANGEB = "FALSE", RSTREG_PRIORITY_A = "RSTREG", RSTREG_PRIORITY_B = "RSTREG", SIM_COLLISION_CHECK = "ALL", SLEEP_ASYNC = "FALSE", WRITE_MODE_A = "NO_CHANGE", WRITE_MODE_B = "NO_CHANGE",
  parameter integer READ_WIDTH_A = 0, READ_WIDTH_B = 0, WRITE_WIDTH_A = 0, WRITE_WIDTH_B = 0, parameter [17:0] INIT_A = 0, INIT_B = 0, SRVAL_A = 0, SRVAL_B = 0,
  parameter [0:0] IS_CLKARDCLK_INVERTED = 0, IS_CLKBWRCLK_INVERTED = 0, IS_ENARDEN_INVERTED = 0, IS_ENBWREN_INVERTED = 0, IS_RSTRAMARSTRAM_INVERTED = 0, IS_RSTRAMB_INVERTED = 0, IS_RSTREGARSTREG_INVERTED = 0, IS_RSTREGB_INVERTED = 0,
  parameter [255:0] @P18@,
  parameter [255:0] @I18@
) (
  output [15:0] CASDOUTA, CASDOUTB, output [1:0] CASDOUTPA, CASDOUTPB, output [15:0] DOUTADOUT, DOUTBDOUT, output [1:0] DOUTPADOUTP, DOUTPBDOUTP,
  input [13:0] ADDRARDADDR, ADDRBWRADDR, input ADDRENA, ADDRENB, CASDIMUXA, CASDIMUXB, input [15:0] CASDINA, CASDINB, input [1:0] CASDINPA, CASDINPB, input CASDOMUXA, CASDOMUXB, CASDOMUXEN_A, CASDOMUXEN_B,
  input CASOREGIMUXA, CASOREGIMUXB, CASOREGIMUXEN_A, CASOREGIMUXEN_B, CLKARDCLK, CLKBWRCLK, input [15:0] DINADIN, DINBDIN, input [1:0] DINPADINP, DINPBDINP, input ENARDEN, ENBWREN,
  input REGCEAREGCE, REGCEB, RSTRAMARSTRAM, RSTRAMB, RSTREGARSTREG, RSTREGB, SLEEP, input [1:0] WEA, input [3:0] WEBWE
);
  localparam wide_r = READ_WIDTH_A == 36, wide_w = WRITE_WIDTH_B == 36;
  initial if (IS_CLKARDCLK_INVERTED || IS_CLKBWRCLK_INVERTED || CASCADE_ORDER_A != "NONE" || CASCADE_ORDER_B != "NONE" || INIT_FILE != "NONE") begin $display("RAMB18E2 model: configuration not supported in %m"); $stop; end
  // (the reset and first values of a port of 36 bits: the upper half is in those of port B)
  localparam [71:0] ia = {4'd0, wide_r ? INIT_B[17:16] : 2'd0, INIT_A[17:16], 32'd0, wide_r ? INIT_B[15:0] : 16'd0, INIT_A[15:0]}, sa = {4'd0, wide_r ? SRVAL_B[17:16] : 2'd0, SRVAL_A[17:16], 32'd0, wide_r ? SRVAL_B[15:0] : 16'd0, SRVAL_A[15:0]};
  wire [63:0] qa, qb; wire [7:0] ra, rb;
  ramb_core #(.LINES(256), .AW(14), .RWA(READ_WIDTH_A), .RWB(wide_r ? 0 : READ_WIDTH_B), .WWA(wide_w ? 0 : WRITE_WIDTH_A), .WWB(WRITE_WIDTH_B), .REGA(DOA_REG), .REGB(DOB_REG), .WMA(WRITE_MODE_A), .WMB(WRITE_MODE_B), .COMMON(CLOCK_DOMAINS == "COMMON"),
    .INITA(ia), .INITB({6'd0, INIT_B[17:16], 48'd0, INIT_B[15:0]}), .SRA(sa), .SRB({6'd0, SRVAL_B[17:16], 48'd0, SRVAL_B[15:0]}), .DATA({@D18@}), .PAR({@Q18@})) core (
    .clka(CLKARDCLK), .ena(ENARDEN ^ IS_ENARDEN_INVERTED), .rsta(RSTRAMARSTRAM ^ IS_RSTRAMARSTRAM_INVERTED), .cea(REGCEAREGCE), .rstrega(RSTREGARSTREG ^ IS_RSTREGARSTREG_INVERTED), .wea({6'd0, WEA}), .aa(ADDRARDADDR), .da({48'd0, DINADIN}), .pa({6'd0, DINPADINP}), .qa(qa), .ra(ra),
    .clkb(CLKBWRCLK), .enb(ENBWREN ^ IS_ENBWREN_INVERTED), .rstb(RSTRAMB ^ IS_RSTRAMB_INVERTED), .ceb(REGCEB), .rstregb(RSTREGB ^ IS_RSTREGB_INVERTED), .web({4'd0, WEBWE}), .ab(ADDRBWRADDR), .db(wide_w ? {32'd0, DINBDIN, DINADIN} : {48'd0, DINBDIN}), .pb(wide_w ? {4'd0, DINPBDINP, DINPADINP} : {6'd0, DINPBDINP}), .qb(qb), .rb(rb));
  assign DOUTADOUT = qa[15:0]; assign DOUTPADOUTP = ra[1:0]; assign DOUTBDOUT = wide_r ? qa[31:16] : qb[15:0]; assign DOUTPBDOUTP = wide_r ? ra[3:2] : rb[1:0];
  assign CASDOUTA = DOUTADOUT; assign CASDOUTB = DOUTBDOUT; assign CASDOUTPA = DOUTPADOUTP; assign CASDOUTPB = DOUTPBDOUTP;
endmodule
