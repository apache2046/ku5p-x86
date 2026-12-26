// top_prims.sv — models of the Xilinx primitives and of the DDR4 controller, to simulate the whole ku5p_pc_top (tb_card_top.cpp). The clocks come from the bench:
// sys_clk_p is the 250 MHz clock of the memory controller, sys_clk_n takes the place of its 50 MHz output and goes through the MMCM as the clock of the PC.
// The HDMI side stands still, the network has no clock (no cable), JTAG is silent.
/* verilator lint_off MULTITOP */
module BUFG (input logic I, output logic O); assign O = I; endmodule
module IOBUF (input logic I, T, output logic O, inout wire IO); assign IO = T ? 1'bz : I; assign O = IO; endmodule
module MMCME4_BASE #(parameter BANDWIDTH = "", parameter real CLKIN1_PERIOD = 0, parameter int DIVCLK_DIVIDE = 1, parameter real CLKFBOUT_MULT_F = 1, CLKOUT0_DIVIDE_F = 1, parameter int CLKOUT1_DIVIDE = 1, parameter int CLKOUT2_DIVIDE = 1, parameter STARTUP_WAIT = "")
  (input logic CLKIN1, RST, PWRDWN, CLKFBIN, output logic CLKFBOUT, CLKOUT0, CLKOUT1, CLKOUT2, LOCKED);
  logic [2:0] n = '0; logic a = 1'b0;
  always_ff @(posedge CLKIN1) if (n == 3'd2) begin n <= '0; a <= !a; end else n <= n + 3'd1;                       // the audio clock: a sixth
  assign CLKFBOUT = 1'b0; assign CLKOUT0 = (DIVCLK_DIVIDE == 1) ? CLKIN1 : 1'b0; assign CLKOUT1 = (DIVCLK_DIVIDE == 1) ? a : 1'b0; assign CLKOUT2 = CLKOUT0; assign LOCKED = !RST;
endmodule
module BUFGCE_DIV #(parameter BUFGCE_DIVIDE = 1, parameter SIM_DEVICE = "") (input logic I, CE, CLR, output logic O); assign O = I; endmodule
module BSCANE2 #(parameter JTAG_CHAIN = 1) (output logic CAPTURE, DRCK, RESET, RUNTEST, SEL, SHIFT, TCK, TDI, TMS, UPDATE, input logic TDO); assign {CAPTURE, DRCK, RESET, RUNTEST, SEL, SHIFT, TCK, TDI, TMS, UPDATE} = '0; endmodule
module OSERDESE3 #(parameter DATA_WIDTH = 8, parameter INIT = 1'b0, parameter IS_CLKDIV_INVERTED = 0, parameter IS_CLK_INVERTED = 0, parameter IS_RST_INVERTED = 0, parameter SIM_DEVICE = "")
  (output logic OQ, T_OUT, input logic CLK, CLKDIV, input logic [7:0] D, input logic RST, T); assign OQ = 1'b0; assign T_OUT = T; endmodule
module OBUFDS (input logic I, output logic O, OB); assign O = I; assign OB = !I; endmodule
module RAM32X1D #(parameter INIT = 32'h0, parameter IS_WCLK_INVERTED = 0) (output logic DPO, SPO, input logic A0, A1, A2, A3, A4, D, DPRA0, DPRA1, DPRA2, DPRA3, DPRA4, WCLK, WE); assign DPO = 1'b0; assign SPO = 1'b0; endmodule
module IDDRE1 #(parameter DDR_CLK_EDGE = "", parameter IS_CB_INVERTED = 1'b0, parameter IS_C_INVERTED = 1'b0) (output logic Q1, Q2, input logic C, CB, D, R); always_ff @(posedge C) begin Q1 <= D; Q2 <= D; end endmodule
module ODDRE1 #(parameter IS_C_INVERTED = 1'b0, parameter IS_D1_INVERTED = 1'b0, parameter IS_D2_INVERTED = 1'b0, parameter SIM_DEVICE = "", parameter SRVAL = 1'b0) (output logic Q, input logic C, D1, D2, SR); assign Q = C ? D1 : D2; endmodule

module ddr4_0 (
  input  logic sys_rst, c0_sys_clk_p, c0_sys_clk_n, output logic c0_ddr4_act_n, output logic [16:0] c0_ddr4_adr, output logic [1:0] c0_ddr4_ba, output logic [0:0] c0_ddr4_bg, c0_ddr4_cke, c0_ddr4_odt, c0_ddr4_cs_n, c0_ddr4_ck_t, c0_ddr4_ck_c,
  output logic c0_ddr4_reset_n, inout wire [3:0] c0_ddr4_dm_dbi_n, inout wire [31:0] c0_ddr4_dq, inout wire [3:0] c0_ddr4_dqs_c, c0_ddr4_dqs_t, output logic c0_init_calib_complete, c0_ddr4_ui_clk, c0_ddr4_ui_clk_sync_rst, addn_ui_clkout1, dbg_clk,
  output logic [511:0] dbg_bus, input logic [28:0] c0_ddr4_app_addr, input logic [2:0] c0_ddr4_app_cmd, input logic c0_ddr4_app_en, c0_ddr4_app_hi_pri, input logic [255:0] c0_ddr4_app_wdf_data, input logic c0_ddr4_app_wdf_end,
  input  logic [31:0] c0_ddr4_app_wdf_mask, input logic c0_ddr4_app_wdf_wren, output logic [255:0] c0_ddr4_app_rd_data, output logic c0_ddr4_app_rd_data_end, c0_ddr4_app_rd_data_valid, c0_ddr4_app_rdy, c0_ddr4_app_wdf_rdy);
  import "DPI-C" function void ddr_edge(input bit rst, input bit en, input bit [2:0] cmd, input bit [28:0] addr, input bit wren, input bit [255:0] wd, input bit [31:0] mask, output bit rv, output bit [255:0] rd, output bit rdy, output bit wrdy);
  assign c0_ddr4_ui_clk = c0_sys_clk_p; assign addn_ui_clkout1 = c0_sys_clk_n; assign c0_ddr4_app_rd_data_end = c0_ddr4_app_rd_data_valid;
  assign {c0_ddr4_act_n, c0_ddr4_adr, c0_ddr4_ba, c0_ddr4_bg, c0_ddr4_cke, c0_ddr4_odt, c0_ddr4_cs_n, c0_ddr4_ck_t, c0_ddr4_ck_c, c0_ddr4_reset_n, dbg_clk} = '0; assign dbg_bus = '0;
  logic [9:0] n = '0;
  bit rv, rdy, wrdy; bit [255:0] rd;
  always @(posedge c0_ddr4_ui_clk) begin
    if (sys_rst) n <= '0; else if (!(&n)) n <= n + 10'd1;
    c0_ddr4_ui_clk_sync_rst <= sys_rst || n < 10'd100; c0_init_calib_complete <= !sys_rst && (&n);
    ddr_edge(sys_rst || n < 10'd100, c0_ddr4_app_en, c0_ddr4_app_cmd, c0_ddr4_app_addr, c0_ddr4_app_wdf_wren, c0_ddr4_app_wdf_data, c0_ddr4_app_wdf_mask, rv, rd, rdy, wrdy);
    c0_ddr4_app_rd_data_valid <= rv; c0_ddr4_app_rd_data <= rd; c0_ddr4_app_rdy <= rdy; c0_ddr4_app_wdf_rdy <= wrdy;
  end
endmodule
