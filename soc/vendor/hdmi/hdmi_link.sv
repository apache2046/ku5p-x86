// The incoming coordinates, DE, sync and RGB identify the same pixel. Keep
// the board's three-stage registered video encoder and align auxiliary words.
module hdmi_link (
    input logic pix, rst,
    input logic [10:0] x, input logic [9:0] y,
    input logic [23:0] rgb, input logic de, hs, vs,
    input logic bclk, ws, sd,
    output logic [29:0] symbols,
    output logic [6:0][31:0] stats
);
    wire sample_valid;
    wire [23:0] left,right;
    i2s_monitor pcm(.pix,.rst,.bclk,.ws,.sd,.sample_valid,.left,.right);
    wire island_pre = x>=1292 && x<1300;
    wire leading = x>=1300 && x<1302;
    wire payload = x>=1302 && x<1334;
    wire trailing = x>=1334 && x<1336;
    wire video_next = y<719 || y==749;
    wire video_pre = x>=1640 && x<1648 && video_next;
    wire video_guard = x>=1648 && video_next;
    wire [8:0] bits_out;
    hdmi_packets packets(.pix,.rst,.prepare_packet(x==1301),.payload,.avi_line(y==720),
        .audio_info_line(y==721),.sample_valid,.left,.right,.data_bits(bits_out),.stats);

    function automatic logic [9:0] terc4(input logic [3:0] d);
        case(d)
            0: terc4=10'h29c; 1: terc4=10'h263; 2: terc4=10'h2e4; 3: terc4=10'h2e2;
            4: terc4=10'h171; 5: terc4=10'h11e; 6: terc4=10'h18e; 7: terc4=10'h13c;
            8: terc4=10'h2cc; 9: terc4=10'h139; 10: terc4=10'h19c; 11: terc4=10'h2c6;
            12: terc4=10'h28e; 13: terc4=10'h271; 14: terc4=10'h163; 15: terc4=10'h2c3;
        endcase
    endfunction
    wire [3:0] blue = payload ? {x!=1302,bits_out[0],vs,hs} : {2'b11,vs,hs};
    wire [29:0] island = {terc4(bits_out[8:5]),terc4(bits_out[4:1]),terc4(blue)};
    wire [29:0] guard_island = {10'h133,10'h133,terc4(blue)};
    wire [29:0] guard_video = {10'h2cc,10'h133,10'h2cc};
    logic [2:0] override_pipe;
    logic [29:0] aux0,aux1,aux2;
    always_ff @(posedge pix) begin
        override_pipe<=rst ? 0 : {override_pipe[1:0],leading || payload || trailing || video_guard};
        aux0<=payload ? island : video_guard ? guard_video : guard_island;
        aux1<=aux0;
        aux2<=aux1;
    end
    wire [29:0] video;
    wire [2:0] ctl0={island_pre,island_pre || video_pre,hs};
    wire [2:0] ctl1={2'b00,vs};
    for (genvar ch=0;ch<3;ch++) begin : channel
        dvi_encoder video_encoder(.clkin(pix),.rstin(rst),.din(rgb[ch*8+:8]),
            .c0(ctl0[ch]),.c1(ctl1[ch]),.de,.dout(video[ch*10+:10]));
    end
    assign symbols=override_pipe[2] ? aux2 : video;
endmodule
