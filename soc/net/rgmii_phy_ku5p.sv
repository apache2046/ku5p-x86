// rgmii_phy_ku5p.sv — RGMII of the YT8531 on the ATK-KU5 board (bank 87, LVCMOS33) to GMII. Used by ku5p_pc_top.sv and soc/cardtool
//   - the board straps the PHY to RGMII-ID: it delays its clocks by 2 ns itself, so nothing is delayed here
//   - 1000 Mbit/s: 125 MHz, a byte per clock; 100 Mbit/s: 25 MHz, a byte in two clocks (gmii_rx_valid, gmii_tx_step)
//   - everything runs with the receive clock of the PHY (gmii_clk); eth_txc is made of it with an ODDRE1
//   - reset of the PHY for 21 ms after the configuration of the FPGA (eth_rst_n)
module rgmii_phy_ku5p (
    input  logic       clk_50m,       // 50 MHz, only for the reset of the PHY
    input  logic       sys_rst_n,     // reset key (low)
    input  logic       is_gigabit,    // 1: 1000 Mbit/s, 0: 100 Mbit/s
    input  logic       txc_invert,    // 0: eth_txc in phase with the data (RGMII-ID), 1: 180 degrees, for tests
    // ---- Pins of the YT8531 ----
    input  logic       eth_rxc,
    input  logic       eth_rx_ctl,
    input  logic [3:0] eth_rxd,
    output logic       eth_txc,
    output logic       eth_tx_ctl,
    output logic [3:0] eth_txd,
    output logic       eth_rst_n,
    // ---- GMII, to ku5_link.sv ----
    output logic       gmii_clk,
    output logic       gmii_rx_dv,
    output logic       gmii_rx_valid,
    output logic       gmii_rx_er,
    output logic [7:0] gmii_rxd,
    output logic       gmii_tx_step,
    input  logic       gmii_tx_en,
    input  logic [7:0] gmii_txd
);
    // ---- 1. Reset of the PHY: 2^20 clocks of 50 MHz ----
    logic [20:0] phy_rst_cnt = 21'd0;
    always_ff @(posedge clk_50m) begin
        if (!sys_rst_n)
            phy_rst_cnt <= 21'd0;
        else if (!phy_rst_cnt[20])
            phy_rst_cnt <= phy_rst_cnt + 21'd1;
    end
    assign eth_rst_n = phy_rst_cnt[20];

    // ---- 2. Receive clock (pin G12 in an HD bank: a BUFG) ----
    wire rxc_bufg;
    BUFG u_bufg_eth_rxc (
        .I (eth_rxc),
        .O (rxc_bufg)
    );
    assign gmii_clk = rxc_bufg;

    // ---- 3. Receive: two edges -> one clock ----
    wire [1:0] rx_ctl_ddr;
    wire [3:0] rx_d_lo, rx_d_hi;

    IDDRE1 #(
        .DDR_CLK_EDGE   ("SAME_EDGE_PIPELINED"),
        .IS_CB_INVERTED (1'b1),
        .IS_C_INVERTED  (1'b0)
    ) u_iddr_rx_ctl (
        .Q1 (rx_ctl_ddr[0]),
        .Q2 (rx_ctl_ddr[1]),
        .C  (rxc_bufg),
        .CB (rxc_bufg),
        .D  (eth_rx_ctl),
        .R  (1'b0)
    );

    genvar i;
    generate
        for (i = 0; i < 4; i++) begin : gen_rx_iddr
            IDDRE1 #(
                .DDR_CLK_EDGE   ("SAME_EDGE_PIPELINED"),
                .IS_CB_INVERTED (1'b1),
                .IS_C_INVERTED  (1'b0)
            ) u_iddr_rxd (
                .Q1 (rx_d_lo[i]),
                .Q2 (rx_d_hi[i]),
                .C  (rxc_bufg),
                .CB (rxc_bufg),
                .D  (eth_rxd[i]),
                .R  (1'b0)
            );
        end
    endgenerate

    // The two speeds: at 100 Mbit/s both edges have the same half byte, and two clocks make a byte
    (* ASYNC_REG = "TRUE" *) logic [1:0] gig_sync     = 2'b11;
    (* ASYNC_REG = "TRUE" *) logic [1:0] txc_inv_sync = 2'b00;
    logic       rx_hi_phase = 1'b0;
    logic [3:0] rx_lo_hold  = 4'd0;
    logic       tx_hi_phase = 1'b0;

    always_ff @(posedge rxc_bufg) begin
        gig_sync     <= {gig_sync[0], is_gigabit};
        txc_inv_sync <= {txc_inv_sync[0], txc_invert};

        if (gig_sync[1] || !rx_ctl_ddr[0]) begin
            rx_hi_phase <= 1'b0;
        end else begin
            if (!rx_hi_phase) rx_lo_hold <= rx_d_lo;
            rx_hi_phase <= ~rx_hi_phase;
        end

        if (gig_sync[1] || !gmii_tx_en)
            tx_hi_phase <= 1'b0;
        else
            tx_hi_phase <= ~tx_hi_phase;
    end

    assign gmii_rx_dv    = rx_ctl_ddr[0];
    assign gmii_rx_valid = gig_sync[1] ? 1'b1 : rx_hi_phase;
    assign gmii_rx_er    = rx_ctl_ddr[0] ^ rx_ctl_ddr[1];
    assign gmii_rxd      = gig_sync[1] ? {rx_d_hi, rx_d_lo} : {rx_d_lo, rx_lo_hold};
    assign gmii_tx_step  = gig_sync[1] ? 1'b1 : tx_hi_phase;

    wire [3:0] tx_d1 = gig_sync[1] ? gmii_txd[3:0] : (tx_hi_phase ? gmii_txd[7:4] : gmii_txd[3:0]);
    wire [3:0] tx_d2 = gig_sync[1] ? gmii_txd[7:4] : (tx_hi_phase ? gmii_txd[7:4] : gmii_txd[3:0]);

    // ---- 4. Send: one clock -> two edges ----
    ODDRE1 #(
        .IS_C_INVERTED  (1'b0),
        .IS_D1_INVERTED (1'b0),
        .IS_D2_INVERTED (1'b0),
        .SIM_DEVICE     ("ULTRASCALE_PLUS"),
        .SRVAL          (1'b0)
    ) u_oddr_txc (
        .Q  (eth_txc),
        .C  (rxc_bufg),
        .D1 (~txc_inv_sync[1]),
        .D2 ( txc_inv_sync[1]),
        .SR (1'b0)
    );

    ODDRE1 #(
        .IS_C_INVERTED  (1'b0),
        .IS_D1_INVERTED (1'b0),
        .IS_D2_INVERTED (1'b0),
        .SIM_DEVICE     ("ULTRASCALE_PLUS"),
        .SRVAL          (1'b0)
    ) u_oddr_tx_ctl (
        .Q  (eth_tx_ctl),
        .C  (rxc_bufg),
        .D1 (gmii_tx_en),
        .D2 (gmii_tx_en),
        .SR (1'b0)
    );

    generate
        for (i = 0; i < 4; i++) begin : gen_tx_oddr
            ODDRE1 #(
                .IS_C_INVERTED  (1'b0),
                .IS_D1_INVERTED (1'b0),
                .IS_D2_INVERTED (1'b0),
                .SIM_DEVICE     ("ULTRASCALE_PLUS"),
                .SRVAL          (1'b0)
            ) u_oddr_txd (
                .Q  (eth_txd[i]),
                .C  (rxc_bufg),
                .D1 (tx_d1[i]),
                .D2 (tx_d2[i]),
                .SR (1'b0)
            );
        end
    endgenerate
endmodule
