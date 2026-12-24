// link_phy_wrap.sv — unit test top: ku5_net behind the real rgmii_phy_ku5p (tb_link_phy.cpp), with simple models of the three primitives
module BUFG (input logic I, output logic O); assign O = I; endmodule
module IDDRE1 #(parameter DDR_CLK_EDGE = "SAME_EDGE_PIPELINED", parameter IS_CB_INVERTED = 1'b0, parameter IS_C_INVERTED = 1'b0) (output logic Q1, Q2, input logic C, CB, D, R);
  logic p, n, n1; always_ff @(posedge C) begin p <= D; Q1 <= p; Q2 <= n; end always_ff @(negedge C) n <= D;
endmodule
module ODDRE1 #(parameter IS_C_INVERTED = 1'b0, parameter IS_D1_INVERTED = 1'b0, parameter IS_D2_INVERTED = 1'b0, parameter SIM_DEVICE = "", parameter SRVAL = 1'b0) (output logic Q, input logic C, D1, D2, SR);
  logic a, b; always_ff @(posedge C) begin a <= D1; b <= D2; end assign Q = C ? a : b;
endmodule
module link_phy_wrap (
  input  logic clk_50m, sys_rst_n, is_gigabit, rst, eth_rxc, eth_rx_ctl, input logic [3:0] eth_rxd, output logic eth_txc, eth_tx_ctl, output logic [3:0] eth_txd, output logic [7:0] n_ok, n_tx, output logic [15:0] n_crc, output logic [2:0] ts
);
  logic gmii_clk, gmii_rx_dv, gmii_rx_valid, gmii_rx_er, gmii_tx_step, gmii_tx_en, rx_v, eth_rst_n, link; logic [7:0] gmii_rxd, gmii_txd;
  rgmii_phy_ku5p u_phy (.*, .txc_invert(1'b0));
  ku5_net u_net (.*, .gmii_rst(rst), .ui_clk(gmii_clk), .ui_rst(rst), .rx_v, .rx_kind(), .rx_rep(), .rx_lba(), .rx_seq(), .rx_fl(), .rx_pop(rx_v), .rx_ln(5'd0), .rx_q(), .tx_full(), .tx_push(1'b0), .tx_kind(2'd0), .tx_lba(28'd0), .tx_seq(16'd0),
    .tx_fl(32'd0), .tx_we(1'b0), .tx_ln(4'd0), .tx_d(256'd0), .in_req(), .in_d(), .in_ack_a(1'b0), .st_req(), .st_ack_a('0), .st_d(480'd0),
    .cd_req_a(1'b0), .cd_c('0), .cd_busy(), .cd_ans(), .cd_a(), .cd_med(), .con_v(1'b0), .con_d(8'd0), .con_pop(), .n_full());
  assign ts = 3'(u_net.ts);
endmodule
