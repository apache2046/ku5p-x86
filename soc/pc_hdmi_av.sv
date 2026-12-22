// ============================================================================
// pc_hdmi_av.sv — Direct-PCM HDMI 1.4b 1280x720p60 Video + 48 kHz Stereo Audio
//
// Bridges pc_soc_top native S3 Trio64V+ video + pc_audio_mixer 24-bit 48 kHz
// stereo PCM straight into CEA-861 720p60 HDMI TMDS with AVI InfoFrame, Audio
// InfoFrame, adaptive ACR (N=6144), and Audio Sample Packets (ZERO I2S pins!).
// ============================================================================
module pc_hdmi_av_core (
  // Source SoC Clock Domain (S3 Trio64V+ raster + 48 kHz stereo PCM)
  input  logic               src_clk,
  input  logic               src_rst,
  input  logic               src_ce,
  input  logic               src_de,
  input  logic               src_vs,
  input  logic [23:0]        src_rgb,
  input  logic               src_ilace = 1'b0,
  input  logic               src_field = 1'b0,
  // Frame store (vid_mem_port, src_clk)
  output logic               fw_v,
  output logic [17:0]        fw_line,
  output logic [255:0]       fw_d,
  input  logic               fw_rdy,
  output logic               fr_go,
  output logic [17:0]        fr_line,
  output logic [6:0]         fr_n,
  input  logic               fr_v,
  input  logic [6:0]         fr_i,
  input  logic [255:0]       fr_d,
  output logic               fr_rdy,
  input  logic               aud_sample_valid,
  input  logic signed [23:0] aud_sample_l,
  input  logic signed [23:0] aud_sample_r,

  // Destination 720p60 Pixel Clock Domain (74.21875 MHz)
  input  logic               pix_clk,
  input  logic               pix_rst,
  input  logic [4:0]         diag_status = 5'd0,
  output logic [29:0]        symbols,
  output logic [6:0][31:0]   hdmi_stats,
  output logic [63:0]        scaler_info,
  output logic [31:0]        frame_crc
);
  // ---- 1. Dual-Clock S3 -> CEA-861 1280x720p60 Framebuffer Scaler ----
  logic [10:0] hdmi_x;
  logic [9:0]  hdmi_y;
  logic        hdmi_de, hdmi_hs, hdmi_vs;
  logic [23:0] hdmi_rgb;

  pc_video_scaler_720p u_scaler (
    .src_clk     (src_clk),
    .src_rst     (src_rst),
    .src_ce      (src_ce),
    .src_de      (src_de),
    .src_vs      (src_vs),
    .src_rgb     (src_rgb),
    .src_ilace(src_ilace), .src_field(src_field), .fw_v(fw_v), .fw_line(fw_line), .fw_d(fw_d), .fw_rdy(fw_rdy), .fr_go(fr_go), .fr_line(fr_line), .fr_n(fr_n),
    .fr_v(fr_v), .fr_i(fr_i), .fr_d(fr_d), .fr_rdy(fr_rdy), .frame_crc(frame_crc),
    .pix_clk     (pix_clk),
    .pix_rst     (pix_rst),
    .diag_status (diag_status),
    .hdmi_x      (hdmi_x),
    .hdmi_y      (hdmi_y),
    .hdmi_de     (hdmi_de),
    .hdmi_hs     (hdmi_hs),
    .hdmi_vs     (hdmi_vs),
    .hdmi_rgb    (hdmi_rgb),
    .scaler_info (scaler_info)
  );

  // ---- 2. 48 kHz Stereo PCM CDC (src_clk -> pix_clk via 3-FF Toggle) ----
  // 48 kHz period is ~20.8 us (>1500 pix_clk cycles!), so held-register +
  // 3-FF toggle sync guarantees 100% glitch-free sample transfer.
  logic        aud_tog_src_q;
  logic [23:0] aud_l_hold_q, aud_r_hold_q;

  always_ff @(posedge src_clk) begin
    if (src_rst) begin
      aud_tog_src_q <= 1'b0;
      aud_l_hold_q  <= 24'd0;
      aud_r_hold_q  <= 24'd0;
    end else if (aud_sample_valid) begin
      aud_l_hold_q  <= aud_sample_l;
      aud_r_hold_q  <= aud_sample_r;
      aud_tog_src_q <= ~aud_tog_src_q;
    end
  end

  (* ASYNC_REG = "TRUE" *) logic [2:0] aud_tog_pix_q;
  logic        pix_aud_valid_q;
  logic [23:0] pix_aud_l_q, pix_aud_r_q;

  always_ff @(posedge pix_clk) begin
    if (pix_rst) begin
      aud_tog_pix_q   <= 3'b000;
      pix_aud_valid_q <= 1'b0;
      pix_aud_l_q     <= 24'd0;
      pix_aud_r_q     <= 24'd0;
    end else begin
      aud_tog_pix_q   <= {aud_tog_pix_q[1:0], aud_tog_src_q};
      pix_aud_valid_q <= (aud_tog_pix_q[2] ^ aud_tog_pix_q[1]);
      if (aud_tog_pix_q[2] ^ aud_tog_pix_q[1]) begin
        pix_aud_l_q <= aud_l_hold_q;
        pix_aud_r_q <= aud_r_hold_q;
      end
    end
  end

  // ---- 3. HDMI 1.4b Data Island + Audio Packet + 3-Channel TMDS Encoder ----
  wire island_pre  = (hdmi_x >= 11'd1292) && (hdmi_x < 11'd1300);
  wire leading     = (hdmi_x >= 11'd1300) && (hdmi_x < 11'd1302);
  wire payload     = (hdmi_x >= 11'd1302) && (hdmi_x < 11'd1334);
  wire trailing    = (hdmi_x >= 11'd1334) && (hdmi_x < 11'd1336);
  wire video_next  = (hdmi_y < 10'd719) || (hdmi_y == 10'd749);
  wire video_pre   = (hdmi_x >= 11'd1640) && (hdmi_x < 11'd1648) && video_next;
  wire video_guard = (hdmi_x >= 11'd1648) && video_next;

  wire [8:0] bits_out;
  hdmi_packets u_packets (
    .pix             (pix_clk),
    .rst             (pix_rst),
    .prepare_packet  (hdmi_x == 11'd1301),
    .payload         (payload),
    .avi_line        (hdmi_y == 10'd720),
    .audio_info_line (hdmi_y == 10'd721),
    .sample_valid    (pix_aud_valid_q),
    .left            (pix_aud_l_q),
    .right           (pix_aud_r_q),
    .data_bits       (bits_out),
    .stats           (hdmi_stats)
  );

  function automatic logic [9:0] terc4(input logic [3:0] d);
    case (d)
      4'd0:  terc4 = 10'h29c; 4'd1:  terc4 = 10'h263;
      4'd2:  terc4 = 10'h2e4; 4'd3:  terc4 = 10'h2e2;
      4'd4:  terc4 = 10'h171; 4'd5:  terc4 = 10'h11e;
      4'd6:  terc4 = 10'h18e; 4'd7:  terc4 = 10'h13c;
      4'd8:  terc4 = 10'h2cc; 4'd9:  terc4 = 10'h139;
      4'd10: terc4 = 10'h19c; 4'd11: terc4 = 10'h2c6;
      4'd12: terc4 = 10'h28e; 4'd13: terc4 = 10'h271;
      4'd14: terc4 = 10'h163; default: terc4 = 10'h2c3;
    endcase
  endfunction

  wire [3:0]  blue         = payload ? {(hdmi_x != 11'd1302), bits_out[0], hdmi_vs, hdmi_hs}
                                     : {2'b11, hdmi_vs, hdmi_hs};
  wire [29:0] island       = {terc4(bits_out[8:5]), terc4(bits_out[4:1]), terc4(blue)};
  wire [29:0] guard_island = {10'h133, 10'h133, terc4(blue)};
  wire [29:0] guard_video  = {10'h2cc, 10'h133, 10'h2cc};

  logic [2:0]  override_pipe;
  logic [29:0] aux0, aux1, aux2;
  always_ff @(posedge pix_clk) begin
    override_pipe <= pix_rst ? 3'd0 : {override_pipe[1:0], leading || payload || trailing || video_guard};
    aux0          <= payload ? island : (video_guard ? guard_video : guard_island);
    aux1          <= aux0;
    aux2          <= aux1;
  end

  wire [29:0] video_sym;
  wire [2:0]  ctl0 = {island_pre, island_pre || video_pre, hdmi_hs};
  wire [2:0]  ctl1 = {2'b00, hdmi_vs};
  for (genvar ch = 0; ch < 3; ch++) begin : gen_tmds
    dvi_encoder u_enc (
      .clkin (pix_clk),
      .rstin (pix_rst),
      .din   (hdmi_rgb[ch*8 +: 8]),
      .c0    (ctl0[ch]),
      .c1    (ctl1[ch]),
      .de    (hdmi_de),
      .dout  (video_sym[ch*10 +: 10])
    );
  end

  assign symbols = override_pipe[2] ? aux2 : video_sym;
endmodule

module pc_hdmi_av (
  input  logic               src_clk,
  input  logic               src_rst,
  input  logic               src_ce,
  input  logic               src_de,
  input  logic               src_vs,
  input  logic [23:0]        src_rgb,
  input  logic               src_ilace = 1'b0,
  input  logic               src_field = 1'b0,
  // Frame store (vid_mem_port, src_clk)
  output logic               fw_v,
  output logic [17:0]        fw_line,
  output logic [255:0]       fw_d,
  input  logic               fw_rdy,
  output logic               fr_go,
  output logic [17:0]        fr_line,
  output logic [6:0]         fr_n,
  input  logic               fr_v,
  input  logic [6:0]         fr_i,
  input  logic [255:0]       fr_d,
  output logic               fr_rdy,
  input  logic               aud_sample_valid,
  input  logic signed [23:0] aud_sample_l,
  input  logic signed [23:0] aud_sample_r,

  input  logic               pix_clk,
  input  logic               pixel_clk_5x,
  input  logic               pixel_clk_2_5x,
  input  logic               pix_rst,
  input  logic [4:0]         diag_status = 5'd0,
  output logic               tmds_clk_p,
  output logic               tmds_clk_n,
  output logic [2:0]         tmds_data_p,
  output logic [2:0]         tmds_data_n,
  output logic [6:0][31:0]   hdmi_stats,
  output logic [63:0]        scaler_info,
  output logic [31:0]        frame_crc
);
  logic [29:0] symbols;

  pc_hdmi_av_core u_core (
    .src_clk          (src_clk),
    .src_rst          (src_rst),
    .src_ce           (src_ce),
    .src_de           (src_de),
    .src_vs           (src_vs),
    .src_rgb          (src_rgb),
    .src_ilace(src_ilace), .src_field(src_field), .fw_v(fw_v), .fw_line(fw_line), .fw_d(fw_d), .fw_rdy(fw_rdy), .fr_go(fr_go), .fr_line(fr_line), .fr_n(fr_n),
    .fr_v(fr_v), .fr_i(fr_i), .fr_d(fr_d), .fr_rdy(fr_rdy), .frame_crc(frame_crc),
    .aud_sample_valid (aud_sample_valid),
    .aud_sample_l     (aud_sample_l),
    .aud_sample_r     (aud_sample_r),
    .pix_clk          (pix_clk),
    .pix_rst          (pix_rst),
    .diag_status      (diag_status),
    .symbols          (symbols),
    .hdmi_stats       (hdmi_stats),
    .scaler_info      (scaler_info)
  );

  hdmi_tx_pads u_pads (
    .pclk           (pix_clk),
    .pixel_clk_5x   (pixel_clk_5x),
    .pixel_clk_2_5x (pixel_clk_2_5x),
    .reset_n        (~pix_rst),
    .symbols        (symbols),
    .tmds_clk_p     (tmds_clk_p),
    .tmds_clk_n     (tmds_clk_n),
    .tmds_data_p    (tmds_data_p),
    .tmds_data_n    (tmds_data_n)
  );
endmodule
