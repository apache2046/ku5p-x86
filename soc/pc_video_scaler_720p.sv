// ============================================================================
// pc_video_scaler_720p.sv — Dual-Clock S3 Raster -> CEA-861 1280x720p60 Scaler
// Captures native S3 Trio64V+ raster (up to 800x600 RGB565, 70Hz or 60Hz) in
// dual-clock BRAM and outputs tear-free CEA-861 1280x720p60 @ 74.25 MHz with
// automatic 2x/3x integer scaling for low-res DOS modes (e.g. 320x200 -> 960x600)
// and pixel-perfect centered display for 640x480 / 720x400 / 800x600!
// Coordinates (x, y) align directly with hdmi_link.sv audio data islands.
// ============================================================================
module pc_video_scaler_720p (
  // Source S3 Trio64V+ pixel domain
  input  logic        src_clk,
  input  logic        src_rst,
  input  logic        src_ce,
  input  logic        src_de,
  input  logic        src_vs,
  input  logic [23:0] src_rgb,

  // Destination 720p60 HDMI pixel domain (74.25 MHz)
  input  logic        pix_clk,
  input  logic        pix_rst,
  // Optional hardware bring-up telemetry shown ONLY until first nonzero S3 pixel:
  // [0]=calib_done, [1]=eth_clk_alive, [2]=eth_is_1000m, [3]=net_link_seen, [4]=net_disk_busy
  input  logic [4:0]  diag_status = 5'd0,
  output logic [10:0] hdmi_x,
  output logic [9:0]  hdmi_y,
  output logic        hdmi_de,
  output logic        hdmi_hs,
  output logic        hdmi_vs,
  output logic [23:0] hdmi_rgb,
  output logic [63:0] scaler_info
);
  // 800 x 600 x 16-bit RGB565 dual-clock BRAM store (214 RAMB36E2 on XCKU5P)
  (* ram_style = "block" *) logic [15:0] frame [0:479999];

  // ---- Source Capture Domain (src_clk) ----
  logic [10:0] sx_q, sy_q, line_w_q;
  logic [18:0] src_row_q;
  logic        old_vs_q, in_line_q, bad_frame_q;
  logic [21:0] pub_dim_q;
  logic        pub_tog_q;
  logic        s3_seen_nz_q;

  always_ff @(posedge src_clk) begin
    if (src_rst) begin
      sx_q         <= 11'd0;
      sy_q         <= 11'd0;
      line_w_q     <= 11'd0;
      src_row_q    <= 19'd0;
      old_vs_q     <= 1'b0;
      in_line_q    <= 1'b0;
      bad_frame_q  <= 1'b1;
      pub_dim_q    <= 22'd0;
      pub_tog_q    <= 1'b0;
      s3_seen_nz_q <= 1'b0;
    end else if (src_ce) begin
      if (src_de && (src_rgb != 24'd0))
        s3_seen_nz_q <= 1'b1;
      old_vs_q <= src_vs;
      if (src_vs && !old_vs_q) begin
        if (!bad_frame_q && line_w_q > 11'd0 && line_w_q <= 11'd800 && sy_q > 11'd0 && sy_q <= 11'd600) begin
          pub_dim_q <= {line_w_q, sy_q};
          pub_tog_q <= ~pub_tog_q;
        end
        sx_q        <= 11'd0;
        sy_q        <= 11'd0;
        line_w_q    <= 11'd0;
        src_row_q   <= 19'd0;
        in_line_q   <= 1'b0;
        bad_frame_q <= 1'b0;
      end else if (src_de) begin
        if (sx_q < 11'd800 && sy_q < 11'd600) begin
          frame[src_row_q + {8'd0, sx_q}] <= {src_rgb[23:19], src_rgb[15:10], src_rgb[7:3]};
        end else begin
          bad_frame_q <= 1'b1;
        end
        if (sx_q != 11'h7FF) sx_q <= sx_q + 11'd1;
        in_line_q <= 1'b1;
      end else if (in_line_q) begin
        if (sy_q != 11'd0 && line_w_q != sx_q) bad_frame_q <= 1'b1;
        line_w_q  <= sx_q;
        sx_q      <= 11'd0;
        if (sy_q != 11'h7FF) sy_q <= sy_q + 11'd1;
        src_row_q <= src_row_q + 19'd800;
        in_line_q <= 1'b0;
      end
    end
  end

  // ---- Destination 1280x720p60 Output Domain (pix_clk = 74.25 MHz) ----
  // CEA-861 720p60: H total 1650 (active 0..1279, HS 1390..1429),
  //                 V total 750  (active 0..719,  VS 725..729)
  (* ASYNC_REG = "TRUE" *) logic [1:0] tog_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0] s3_nz_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [4:0] diag_s0_q, diag_s1_q;
  logic [5:0]  hb_frame_q;
  logic [23:0] splash_rgb_q;
  logic        tog_seen_q;
  logic [10:0] next_w_q, next_h_q;
  logic [1:0]  scale_x_q, scale_y_q; // 1, 2, or 3
  logic [10:0] disp_w_q, disp_h_q;
  logic [10:0] left_q, top_q;
  logic [10:0] x_q;
  logic [9:0]  y_q;

  // Counters for integer-scaled source coordinates (avoids any divider!)
  logic [10:0] rd_sx_q;
  logic [1:0]  sub_x_q, sub_y_q;
  logic [18:0] rd_row_q;
  logic        vis_q;
  logic [15:0] pix_q;

  wire         in_x = (x_q >= left_q) && (x_q < (left_q + disp_w_q));
  wire         in_y = ({1'b0, y_q} >= top_q) && ({1'b0, y_q} < (top_q + disp_h_q));
  wire         in_box = in_x && in_y && (disp_w_q != 11'd0) && (disp_h_q != 11'd0);

  always_ff @(posedge pix_clk) begin
    if (pix_rst) begin
      tog_sync_q   <= 2'd0;
      s3_nz_sync_q <= 2'd0;
      diag_s0_q    <= 5'd0;
      diag_s1_q    <= 5'd0;
      hb_frame_q   <= 6'd0;
      splash_rgb_q <= 24'd0;
      tog_seen_q   <= 1'b0;
      next_w_q   <= 11'd0;
      next_h_q   <= 11'd0;
      scale_x_q  <= 2'd1;
      scale_y_q  <= 2'd1;
      disp_w_q   <= 11'd0;
      disp_h_q   <= 11'd0;
      left_q     <= 11'd0;
      top_q      <= 11'd0;
      x_q        <= 11'd0;
      y_q        <= 10'd0;
      rd_sx_q    <= 11'd0;
      sub_x_q    <= 2'd0;
      sub_y_q    <= 2'd0;
      rd_row_q   <= 19'd0;
      vis_q      <= 1'b0;
      hdmi_x     <= 11'd0;
      hdmi_y     <= 10'd0;
      hdmi_de    <= 1'b0;
      hdmi_hs    <= 1'b0;
      hdmi_vs    <= 1'b0;
    end else begin
      tog_sync_q   <= {tog_sync_q[0], pub_tog_q};
      s3_nz_sync_q <= {s3_nz_sync_q[0], s3_seen_nz_q};
      diag_s0_q    <= diag_status;
      diag_s1_q    <= diag_s0_q;
      if (tog_sync_q[1] != tog_seen_q) begin
        {next_w_q, next_h_q} <= pub_dim_q;
        tog_seen_q           <= tog_sync_q[1];
      end

      // Pre-video hardware bring-up status card (auto-hides on first nonzero S3 pixel!)
      // 5 color-coded tiles inside centered 640x120 slate frame:
      //   [0] DDR4/HDMI  [1] PHY RXC  [2] 1000M(cyan)/100M(yellow)  [3] UDP Link  [4] Disk I/O
      begin
        logic in_card, on_border, in_tile_y;
        in_card   = (x_q >= 11'd320) && (x_q < 11'd960) && (y_q >= 10'd300) && (y_q < 10'd420);
        on_border = in_card &&
                    ((x_q < 11'd324) || (x_q >= 11'd956) || (y_q < 10'd304) || (y_q >= 10'd416));
        in_tile_y = (y_q >= 10'd330) && (y_q < 10'd390);
        if (on_border) begin
          splash_rgb_q <= 24'h38BDF8;
        end else if (in_tile_y && (x_q >= 11'd360) && (x_q < 11'd440)) begin
          splash_rgb_q <= diag_s1_q[0] ? 24'h22C55E : 24'hEF4444;
        end else if (in_tile_y && (x_q >= 11'd470) && (x_q < 11'd550)) begin
          splash_rgb_q <= diag_s1_q[1] ? 24'h22C55E : 24'hEF4444;
        end else if (in_tile_y && (x_q >= 11'd580) && (x_q < 11'd660)) begin
          splash_rgb_q <= !diag_s1_q[1] ? 24'h334155 :
                          diag_s1_q[2]  ? 24'h06B6D4 : 24'hEAB308;
        end else if (in_tile_y && (x_q >= 11'd690) && (x_q < 11'd770)) begin
          splash_rgb_q <= diag_s1_q[3] ? 24'h22C55E :
                          (hb_frame_q[4] ? 24'hF59E0B : 24'h451A03);
        end else if (in_tile_y && (x_q >= 11'd800) && (x_q < 11'd880)) begin
          splash_rgb_q <= diag_s1_q[4] ? 24'h3B82F6 : 24'h334155;
        end else if (in_card) begin
          splash_rgb_q <= 24'h0F172A;
        end else begin
          splash_rgb_q <= 24'h040812;
        end
      end

      // Output pipeline aligned 1 cycle with synchronous BRAM read pix_q
      hdmi_x  <= x_q;
      hdmi_y  <= y_q;
      hdmi_de <= (x_q < 11'd1280) && (y_q < 10'd720);
      hdmi_hs <= (x_q >= 11'd1390) && (x_q < 11'd1430);
      hdmi_vs <= (y_q >= 10'd725)  && (y_q < 10'd730);
      vis_q   <= in_box;

      // Advance horizontal source coordinate inside box
      if (in_box) begin
        if (sub_x_q + 2'd1 >= scale_x_q) begin
          sub_x_q <= 2'd0;
          rd_sx_q <= rd_sx_q + 11'd1;
        end else begin
          sub_x_q <= sub_x_q + 2'd1;
        end
      end else begin
        rd_sx_q <= 11'd0;
        sub_x_q <= 2'd0;
      end

      // Raster timing counters
      if (x_q == 11'd1649) begin
        x_q     <= 11'd0;
        rd_sx_q <= 11'd0;
        sub_x_q <= 2'd0;
        if (y_q == 10'd749) begin
          logic [1:0]  sx_n, sy_n;
          logic [10:0] dw_n, dh_n;
          y_q        <= 10'd0;
          hb_frame_q <= hb_frame_q + 6'd1;
          // Automatic clean integer scaling:
          //   <=426x240 (e.g. 320x200) -> 3x3 (960x600)
          //   <=640x360                -> 2x2
          //   otherwise (640x480, 720x400, 800x600) -> 1x1 pixel-perfect centered
          if (next_w_q > 11'd0 && next_w_q <= 11'd426 && next_h_q > 11'd0 && next_h_q <= 11'd240) begin
            sx_n = 2'd3; sy_n = 2'd3;
            dw_n = next_w_q + {next_w_q[9:0], 1'b0};
            dh_n = next_h_q + {next_h_q[9:0], 1'b0};
          end else if (next_w_q > 11'd0 && next_w_q <= 11'd640 && next_h_q > 11'd0 && next_h_q <= 11'd360) begin
            sx_n = 2'd2; sy_n = 2'd2;
            dw_n = {next_w_q[9:0], 1'b0};
            dh_n = {next_h_q[9:0], 1'b0};
          end else begin
            sx_n = 2'd1; sy_n = 2'd1;
            dw_n = next_w_q;
            dh_n = next_h_q;
          end
          scale_x_q <= sx_n;
          scale_y_q <= sy_n;
          disp_w_q  <= dw_n;
          disp_h_q  <= dh_n;
          left_q    <= (dw_n <= 11'd1280) ? ((11'd1280 - dw_n) >> 1) : 11'd0;
          top_q     <= (dh_n <= 11'd720)  ? ((11'd720  - dh_n) >> 1) : 11'd0;
          rd_row_q  <= 19'd0;
          sub_y_q   <= 2'd0;
        end else begin
          y_q <= y_q + 10'd1;
          if (in_y) begin
            if (sub_y_q + 2'd1 >= scale_y_q) begin
              sub_y_q  <= 2'd0;
              rd_row_q <= rd_row_q + 19'd800;
            end else begin
              sub_y_q <= sub_y_q + 2'd1;
            end
          end else if ({1'b0, y_q} < top_q) begin
            rd_row_q <= 19'd0;
            sub_y_q  <= 2'd0;
          end
        end
      end else begin
        x_q <= x_q + 11'd1;
      end
    end
  end

  // Separate synchronous BRAM read port (no reset so Vivado infers RAMB36E2 cleanly)
  always_ff @(posedge pix_clk) begin
    if (in_box)
      pix_q <= frame[rd_row_q + {8'd0, rd_sx_q}];
  end

  wire [23:0] s3_rgb_w = vis_q ?
                         {pix_q[15:11], pix_q[15:13],
                          pix_q[10:5],  pix_q[10:9],
                          pix_q[4:0],   pix_q[4:2]} : 24'd0;
  assign hdmi_rgb = (!hdmi_de)        ? 24'd0 :
                    s3_nz_sync_q[1]   ? s3_rgb_w :
                                        splash_rgb_q;
  assign scaler_info = {next_w_q[10:0], next_h_q[9:0], scale_x_q[1:0], top_q[8:0],
                        disp_w_q[10:0], disp_h_q[9:0], left_q[10:0]};
endmodule
