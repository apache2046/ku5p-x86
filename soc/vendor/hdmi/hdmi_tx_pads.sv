module hdmi_tx_pads (
    input wire pclk,pixel_clk_5x,pixel_clk_2_5x,reset_n,
    input wire [29:0] symbols,
    output wire tmds_clk_p,tmds_clk_n,
    output wire [2:0] tmds_data_p,tmds_data_n
);
    wire reset;
    asyn_rst_syn reset_syn(.reset_n,.clk(pclk),.syn_reset(reset));
    wire [3:0] serial;
    wire [39:0] words={10'b1111100000,symbols};
    for (genvar i=0;i<4;i++) begin : lane
        serializer_10_to_1 serializer(.reset,.paralell_clk(pclk),.pixel_clk_5x,
            .pixel_clk_2_5x,.paralell_data(words[10*i+:10]),.serial_data_out(serial[i]));
        if (i<3)
            OBUFDS pad(.I(serial[i]),.O(tmds_data_p[i]),.OB(tmds_data_n[i]));
        else
            OBUFDS pad(.I(serial[i]),.O(tmds_clk_p),.OB(tmds_clk_n));
    end
endmodule
