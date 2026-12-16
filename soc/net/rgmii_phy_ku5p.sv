// 正点原子 ATK-KU5（YT8531 千兆 PHY，Bank87 LVCMOS33）UltraScale+ RGMII <-> GMII 物理层包装
//   - 已核实正点原子 25_eth_arp_test：板载 YT8531 硬件电阻已配置 RGMII-ID（RX/TX 2ns 内部延时）
//   - 使用 UltraScale+ IDDRE1 (SAME_EDGE_PIPELINED) 与 ODDRE1（含 eth_txc 0° 同相时钟输出，零偏斜！）
//   - 自动兼容 1000 Mbps（125 MHz，1 字节/拍）与 100 Mbps（25 MHz，双拍半字节拼接/重复），无需额外 MMCM！
//   - 内置 20 ms 上电硬件复位脉宽（D14 eth_rst_n），每次重烧 .bit 自动干净复位 YT8531
module rgmii_phy_ku5p (
    input  logic       clk_50m,       // 稳定 50 MHz 辅助时钟（仅用于生成 20ms eth_rst_n 复位脉冲）
    input  logic       sys_rst_n,     // 外部复位按键（低有效）
    input  logic       is_gigabit,    // 1=1000Mbps (125MHz), 0=100Mbps (25MHz)
    input  logic       txc_invert,    // 0=同相 0° eth_txc（YT8531 RGMII-ID），1=180° 反相调试
    // ── 板载 YT8531 RGMII 引脚（LVCMOS33）──
    input  logic       eth_rxc,
    input  logic       eth_rx_ctl,
    input  logic [3:0] eth_rxd,
    output logic       eth_txc,
    output logic       eth_tx_ctl,
    output logic [3:0] eth_txd,
    output logic       eth_rst_n,
    // ── 内部 GMII 接口（送入 liteeth_mac）──
    output logic       gmii_clk,
    output logic       gmii_rx_dv,
    output logic       gmii_rx_valid,
    output logic       gmii_rx_er,
    output logic [7:0] gmii_rxd,
    output logic       gmii_tx_step,
    input  logic       gmii_tx_en,
    input  logic [7:0] gmii_txd
);
    // ── 1. 20 ms PHY 硬件复位脉冲（50 MHz × 0.02s = 1,000,000 拍）──
    logic [20:0] phy_rst_cnt = 21'd0;
    always_ff @(posedge clk_50m) begin
        if (!sys_rst_n)
            phy_rst_cnt <= 21'd0;
        else if (!phy_rst_cnt[20])
            phy_rst_cnt <= phy_rst_cnt + 21'd1;
    end
    assign eth_rst_n = phy_rst_cnt[20];

    // ── 2. RGMII RX 时钟全局缓冲（核实自正点原子 25_eth_arp_test：HD Bank G12 使用 BUFG）──
    wire rxc_bufg;
    BUFG u_bufg_eth_rxc (
        .I (eth_rxc),
        .O (rxc_bufg)
    );
    assign gmii_clk = rxc_bufg;

    // ── 3. RGMII 接收 DDR -> SDR（UltraScale+ IDDRE1）──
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

    // 同步 is_gigabit / txc_invert 到 gmii_clk 域，并无缝支持 1000M (125MHz 单拍) / 100M (25MHz 双拍半字节)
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

    // ── 4. RGMII 发送 SDR -> DDR（UltraScale+ ODDRE1，支持 0°/180° 在线可调 eth_txc）──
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
