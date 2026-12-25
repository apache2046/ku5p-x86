// ============================================================================
// card_core.sv — the card tool without its pins and clocks: card_net (network clock), sd_remote (clk, 250 MHz), the two memories between them
// ============================================================================
module card_core #(parameter logic [31:0] FPGA_IP = 32'h0A_0A_17_F6, parameter int SLOW = 640) (
  input  logic       clk, rst, gmii_clk, gmii_rst,
  input  logic       gmii_rx_dv, gmii_rx_valid, gmii_rx_er, input logic [7:0] gmii_rxd,
  input  logic       gmii_tx_step, output logic gmii_tx_en, output logic [7:0] gmii_txd,
  output logic       sd_clk, sd_cmd_o, sd_cmd_t, output logic [3:0] sd_dat_o, sd_dat_t,
  input  logic       sd_cmd_i, input logic [3:0] sd_dat_i, input logic sd_cd_n,
  output logic       link, busy, output logic [7:0] n_ok
);
  logic         go_tog, lim_tog, st_req, st_ack, rw_we, m_we; logic [223:0] rq; logic [31:0] lim_d; logic [319:0] st, st_q;
  logic [14:0]  rw_a, rr_a, m_a; logic [63:0] rw_d, rr_q, m_d, m_q;
  card_net #(.FPGA_IP(FPGA_IP)) u_card_net (.gmii_clk, .gmii_rst, .gmii_rx_dv, .gmii_rx_valid, .gmii_rx_er, .gmii_rxd, .gmii_tx_step, .gmii_tx_en, .gmii_txd,
    .rw_we, .rw_a, .rw_d, .rr_a, .rr_q, .go_tog, .lim_tog, .rq, .lim_d, .st_req, .st_ack_a(st_ack), .st_d(st_q), .link, .n_ok);
  sd_remote #(.SLOW(SLOW)) u_sd_remote (.clk, .rst, .sd_dat_o, .sd_dat_t, .sd_clk, .sd_cmd_o, .sd_cmd_t, .sd_cmd_i, .sd_dat_i, .sd_cd_n, .go_tog, .lim_tog, .rq, .lim_d, .st, .m_a, .m_we, .m_d, .m_q);
  assign busy = st[8];

  (* ram_style = "block" *) logic [63:0] to_card [0:32767];
  (* ram_style = "block" *) logic [63:0] from_card [0:32767];
  logic [63:0]  m_q0, rr_q0;
  always_ff @(posedge gmii_clk) begin if (rw_we) to_card[rw_a] <= rw_d; end
  always_ff @(posedge clk)      begin m_q0 <= to_card[m_a]; m_q <= m_q0; end
  always_ff @(posedge clk)      begin if (m_we) from_card[m_a] <= m_d; end
  always_ff @(posedge gmii_clk) begin rr_q0 <= from_card[rr_a]; rr_q <= rr_q0; end

  // the state is copied when it is asked for and stands until the question is gone
  (* ASYNC_REG = "TRUE" *) logic [2:0] sq;
  always_ff @(posedge clk) begin sq <= {sq[1:0], st_req}; st_ack <= sq[2]; if (sq[1] && !sq[2]) st_q <= st; if (rst) begin sq <= '0; st_ack <= 1'b0; end end
endmodule
