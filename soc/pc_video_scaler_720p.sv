// ============================================================================
// pc_video_scaler_720p.sv — S3 raster -> CEA-861 1280x720p60, frame store in DDR4
// The capture side packs the raster (up to 1024x768, 8 bits a colour) into lines of 8 pixels and writes them to one of four picture buffers; the output
// side always shows the newest complete picture, so nothing tears whatever the refresh rate of the source is. Interlaced modes: both fields go
// into one buffer. Scaling: 3x3 up to 426x240, 2x2 up to 640x360, else 1:1 and centred; more than 720 rows: one row in 16 is left out.
// More rows than columns: the S3's 320x200, 320x240 and 400x300 modes send every row twice but every dot once; the dots are doubled, too.
// The output reads one source row ahead into a two-row buffer (two RAMB36).
// Coordinates (x, y) align directly with hdmi_link.sv audio data islands.
// ============================================================================
module pc_video_scaler_720p (
  // Source S3 Trio64V+ pixel domain
  input  logic         src_clk,
  input  logic         src_rst,
  input  logic         src_ce,
  input  logic         src_de,
  input  logic         src_vs,
  input  logic [23:0]  src_rgb,
  input  logic         src_ilace = 1'b0,  // interlaced: this field has the rows 2n + src_field
  input  logic         src_field = 1'b0,

  // Frame store (vid_mem_port, src_clk): lines of 8 pixels (32 bits each, the upper 8 unused) at {buffer, row, column / 8}
  output logic         fw_v,
  output logic [18:0]  fw_line,
  output logic [255:0] fw_d,
  input  logic         fw_rdy,
  output logic         fr_go,
  output logic [18:0]  fr_line,
  output logic [7:0]   fr_n,
  input  logic         fr_v,
  input  logic [6:0]   fr_i,
  input  logic [255:0] fr_d,
  output logic         fr_rdy,

  // Destination 720p60 HDMI pixel domain (74.25 MHz)
  input  logic         pix_clk,
  input  logic         pix_rst,
  // Optional hardware bring-up telemetry shown ONLY until first nonzero S3 pixel:
  // [0]=calib_done, [1]=eth_clk_alive, [2]=eth_is_1000m, [3]=net_link_seen, [4]=net_disk_busy
  input  logic [4:0]   diag_status = 5'd0,
  output logic [10:0]  hdmi_x,
  output logic [9:0]   hdmi_y,
  output logic         hdmi_de,
  output logic         hdmi_hs,
  output logic         hdmi_vs,
  output logic [23:0]  hdmi_rgb,
  output logic [63:0]  scaler_info,
  output logic [31:0]  frame_crc          // CRC-32 of the source pixels sent in the last frame (RGB565, 16 bits a pixel, in output order)
);
  localparam logic [10:0] MAXW = 11'd1024, MAXH = 11'd768;

  // ---- Source Capture Domain (src_clk) ----
  logic [10:0]  sx_q, sy_q, line_w_q;
  logic         old_vs_q, in_line_q, bad_frame_q;
  logic [23:0]  pub_q;                    // {buffer, width, height}
  logic         pub_tog_q;
  logic         s3_seen_nz_q;
  logic [1:0]   w_buf_q, c_buf_q;         // written now / last complete picture
  logic [1:0]   r_buf_s;                  // shown now (from the output side)
  logic [255:0] pk_q;
`ifdef SIMULATION
  int unsigned  lost_q = 0;
`endif
  wire  [9:0]   row  = src_ilace ? {sy_q[8:0], src_field} : sy_q[9:0];
  logic [255:0] pk_c;
  always_comb begin
    pk_c = pk_q;
    if (src_de) pk_c[{sx_q[2:0], 5'd0} +: 32] = {8'd0, src_rgb};
  end
  wire  [10:0]  rows_max = src_ilace ? (MAXH >> 1) : MAXH;
  wire          in_pic = (sx_q < MAXW) && (sy_q < rows_max);      // of a larger picture the upper left part is shown: the counters stop
  wire          put    = src_ce && !(src_vs && !old_vs_q) && (src_de ? (in_pic && (sx_q[2:0] == 3'd7)) : (in_line_q && (sx_q[2:0] != 3'd0) && in_pic));
  // The next buffer: not the one just completed, not the one before (the output may be about to take it), not the one shown
  logic [1:0]   n_buf;
  always_comb begin
    n_buf = 2'd0;
    for (int i = 3; i >= 0; i--) if ((2'(i) != w_buf_q) && (2'(i) != c_buf_q) && (2'(i) != r_buf_s)) n_buf = 2'(i);
  end
  always_ff @(posedge src_clk) begin
    if (put) begin fw_d <= pk_c; fw_line <= {w_buf_q, row, sx_q[9:3]}; end
    if (src_ce) pk_q <= pk_c;
    if (src_rst) begin
      sx_q <= 11'd0; sy_q <= 11'd0; line_w_q <= 11'd0;
      old_vs_q     <= 1'b0;
      in_line_q    <= 1'b0;
      bad_frame_q  <= 1'b1;
      pub_q        <= 24'd0;
      pub_tog_q    <= 1'b0;
      s3_seen_nz_q <= 1'b0;
      w_buf_q      <= 2'd0;
      c_buf_q      <= 2'd1;
      fw_v         <= 1'b0;
    end else begin
      if (put) fw_v <= 1'b1;
      else if (fw_rdy) fw_v <= 1'b0;
`ifdef SIMULATION
      if (put && fw_v && !fw_rdy) begin lost_q <= lost_q + 1; end
`endif
      if (src_ce) begin
        if (src_de && (src_rgb != 24'd0)) s3_seen_nz_q <= 1'b1;
        old_vs_q <= src_vs;
        if (src_vs && !old_vs_q) begin
          if (!bad_frame_q && (line_w_q != 11'd0) && (line_w_q <= MAXW) && (sy_q != 11'd0) && (sy_q <= MAXH)) begin
            pub_q     <= {w_buf_q, line_w_q, src_ilace ? {sy_q[9:0], 1'b0} : sy_q};
            pub_tog_q <= ~pub_tog_q;
            if (!src_ilace) begin c_buf_q <= w_buf_q; w_buf_q <= n_buf; end
          end
          sx_q <= 11'd0; sy_q <= 11'd0; line_w_q <= 11'd0;
          in_line_q   <= 1'b0;
          bad_frame_q <= 1'b0;
        end else if (put && fw_v && !fw_rdy) begin
          bad_frame_q <= 1'b1;                                 // dots are lost (the memory was too busy): this picture is not shown
          if (src_de) sx_q <= sx_q + 11'd1;
          else begin line_w_q <= sx_q; sx_q <= 11'd0; if (sy_q != rows_max) sy_q <= sy_q + 11'd1; in_line_q <= 1'b0; end
        end else if (src_de) begin
          if (sx_q != MAXW) sx_q <= sx_q + 11'd1;
          in_line_q <= 1'b1;
        end else if (in_line_q) begin
          if ((sy_q != 11'd0) && (line_w_q != sx_q)) bad_frame_q <= 1'b1;
          line_w_q  <= sx_q;
          sx_q      <= 11'd0;
          if (sy_q != rows_max) sy_q <= sy_q + 11'd1;
          in_line_q <= 1'b0;
        end
      end
    end
  end

  // ---- Rows for the output: requests from the pixel domain, data into the two-row buffer ----
  logic [19:0] rq_q;                      // (pix_clk, stable while the toggle crosses) {words, bank, buffer, row}
  logic        rq_tog_q, rb_tog_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rq_sync_q, rb_sync_q;
  logic        ls_bank_q;
  logic [1:0]  sub_q;
  logic [1:0]  r_buf_q;                   // (pix_clk) the buffer shown
  (* ram_style = "block" *) logic [47:0] lb [0:1023];     // two pixels a word
  assign fr_rdy = (sub_q == 2'd3);
  always_ff @(posedge src_clk) begin
    if (fr_v) lb[{ls_bank_q, fr_i, sub_q}] <= {fr_d[{sub_q, 6'd32} +: 24], fr_d[{sub_q, 6'd0} +: 24]};
    fr_go <= 1'b0;
    if (src_rst) begin
      rq_sync_q <= 3'd0; rb_sync_q <= 3'd0; sub_q <= 2'd0; r_buf_s <= 2'd0; ls_bank_q <= 1'b0; fr_line <= 19'd0; fr_n <= 8'd0;
    end else begin
      rq_sync_q <= {rq_sync_q[1:0], rq_tog_q};
      rb_sync_q <= {rb_sync_q[1:0], rb_tog_q};
      if (rb_sync_q[2] != rb_sync_q[1]) r_buf_s <= r_buf_q;
      if (rq_sync_q[2] != rq_sync_q[1]) begin
        fr_go     <= 1'b1;
        fr_line   <= {rq_q[11:0], 7'd0};
        fr_n      <= {1'b0, rq_q[19:13]} + 8'd1;
        ls_bank_q <= rq_q[12];
        sub_q     <= 2'd0;
      end else if (fr_go) sub_q <= 2'd0;
      else if (fr_v) sub_q <= sub_q + 2'd1;
    end
  end

  // ---- Destination 1280x720p60 Output Domain (pix_clk = 74.25 MHz) ----
  // CEA-861 720p60: H total 1650 (active 0..1279, HS 1390..1429),
  //                 V total 750  (active 0..719,  VS five lines, from the HS after line 724 on: it changes with the leading edge of HS)
  (* ASYNC_REG = "TRUE" *) logic [1:0] tog_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0] s3_nz_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [4:0] diag_s0_q, diag_s1_q;
  logic [5:0]  hb_frame_q;
  logic [23:0] splash_rgb_q;
  logic        tog_seen_q;
  logic [1:0]  next_b_q;
  logic [10:0] next_w_q, next_h_q;
  logic [1:0]  scale_x_q, scale_y_q;      // 1, 2, or 3
  logic        dec_y_q;                   // more than 720 rows: one in 16 is left out
  logic [10:0] disp_w_q, disp_h_q;
  logic [10:0] left_q, top_q;
  logic [10:0] x_q;
  logic [9:0]  y_q;
  logic        have_q;                    // a picture has been taken

  logic [10:0] rd_sx_q;                   // source column
  logic [1:0]  sub_x_q, sub_y_q;
  logic [9:0]  rd_row_q;                  // source row shown, in bank bk_q; the next one is in the other bank
  logic [3:0]  sk_q;                      // rows since the last one left out
  logic        bk_q;
  logic        vis_q;
  logic [47:0] lb_q;
  logic        sel_q;
  logic [31:0] crc_q;

  wire         in_x   = (x_q >= left_q) && (x_q < (left_q + disp_w_q));
  wire         in_y   = ({1'b0, y_q} >= top_q) && ({1'b0, y_q} < (top_q + disp_h_q)) && (y_q < 10'd720);     // (not below the picture, where a new geometry is taken in two steps)
  wire         in_box = in_x && in_y && have_q;
  // Rows after the current one: next, and the one after it (to be fetched when the next one becomes the current one)
  function automatic logic [13:0] row_next(input logic [9:0] r, input logic [3:0] k, input logic dec);   // {row, count}
    return (dec && (k == 4'd14)) ? {r + 10'd2, 4'd0} : {r + 10'd1, k + 4'd1};
  endfunction
  wire [13:0]  rn1 = row_next(rd_row_q, sk_q, dec_y_q);
  wire [13:0]  rn2 = row_next(rn1[13:4], rn1[3:0], dec_y_q);
  wire [6:0]   words_c = 7'((next_w_q - 11'd1) >> 3);
  logic [6:0]  words_q;

  function automatic logic [31:0] crc16(input logic [31:0] c, input logic [15:0] d);
    logic [31:0] r;
    r = c;
    for (int i = 0; i < 16; i++) r = (r >> 1) ^ ((r[0] ^ d[i]) ? 32'hEDB88320 : 32'd0);
    return r;
  endfunction
  wire [23:0] pix_c = sel_q ? lb_q[47:24] : lb_q[23:0];

  always_ff @(posedge pix_clk) begin
    lb_q  <= lb[{bk_q, rd_sx_q[9:1]}];
    sel_q <= rd_sx_q[0];
    if (pix_rst) begin
      tog_sync_q   <= 2'd0;
      s3_nz_sync_q <= 2'd0;
      diag_s0_q    <= 5'd0;
      diag_s1_q    <= 5'd0;
      hb_frame_q   <= 6'd0;
      splash_rgb_q <= 24'd0;
      tog_seen_q   <= 1'b0;
      next_b_q     <= 2'd0;
      next_w_q     <= 11'd0;
      next_h_q     <= 11'd0;
      scale_x_q    <= 2'd1;
      scale_y_q    <= 2'd1;
      dec_y_q      <= 1'b0;
      disp_w_q     <= 11'd0;
      disp_h_q     <= 11'd0;
      left_q       <= 11'd0;
      top_q        <= 11'd0;
      have_q       <= 1'b0;
      x_q          <= 11'd0;
      y_q          <= 10'd0;
      rd_sx_q      <= 11'd0;
      sub_x_q      <= 2'd0;
      sub_y_q      <= 2'd0;
      rd_row_q     <= 10'd0;
      sk_q         <= 4'd0;
      bk_q         <= 1'b0;
      words_q      <= 7'd0;
      rq_q         <= 20'd0;
      rq_tog_q     <= 1'b0;
      rb_tog_q     <= 1'b0;
      r_buf_q      <= 2'd0;
      vis_q        <= 1'b0;
      hdmi_x       <= 11'd0;
      hdmi_y       <= 10'd0;
      hdmi_de      <= 1'b0;
      hdmi_hs      <= 1'b0;
      hdmi_vs      <= 1'b0;
      crc_q        <= '1;
      frame_crc    <= 32'd0;
    end else begin
      tog_sync_q   <= {tog_sync_q[0], pub_tog_q};
      s3_nz_sync_q <= {s3_nz_sync_q[0], s3_seen_nz_q};
      diag_s0_q    <= diag_status;
      diag_s1_q    <= diag_s0_q;
      if (tog_sync_q[1] != tog_seen_q) begin
        {next_b_q, next_w_q, next_h_q} <= pub_q;
        tog_seen_q                     <= tog_sync_q[1];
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

      // Output pipeline aligned 1 cycle with the row buffer's read
      hdmi_x  <= x_q;
      hdmi_y  <= y_q;
      hdmi_de <= (x_q < 11'd1280) && (y_q < 10'd720);
      hdmi_hs <= (x_q >= 11'd1390) && (x_q < 11'd1430);
      hdmi_vs <= ((y_q == 10'd724) && (x_q >= 11'd1390)) || ((y_q >= 10'd725) && (y_q < 10'd729)) || ((y_q == 10'd729) && (x_q < 11'd1390));
      vis_q   <= in_box;
      if (vis_q) crc_q <= crc16(crc_q, {pix_c[23:19], pix_c[15:10], pix_c[7:3]});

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

      // Below the picture area: take the newest picture, then have its first two rows read
      if (y_q == 10'd721) begin
        if (x_q == 11'd0) begin
          frame_crc <= ~crc_q;
          crc_q     <= '1;
          if ((next_w_q != 11'd0) && (next_h_q != 11'd0)) begin
            have_q   <= 1'b1;
            r_buf_q  <= next_b_q;
            rb_tog_q <= ~rb_tog_q;
            words_q  <= words_c;
            dec_y_q  <= (next_h_q > 11'd720);
            // Clean integer scaling: <= 426x240 (e.g. 320x200) 3x3, <= 640x360 2x2, otherwise 1:1
            if ((next_w_q <= 11'd426) && (next_h_q <= 11'd240)) begin
              scale_x_q <= 2'd3; scale_y_q <= 2'd3;
              disp_w_q  <= next_w_q + {next_w_q[9:0], 1'b0};
              disp_h_q  <= next_h_q + {next_h_q[9:0], 1'b0};
            end else if ((next_w_q <= 11'd640) && (next_h_q <= 11'd360)) begin
              scale_x_q <= 2'd2; scale_y_q <= 2'd2;
              disp_w_q  <= {next_w_q[9:0], 1'b0};
              disp_h_q  <= {next_h_q[9:0], 1'b0};
            end else if ((next_h_q > next_w_q) && (next_w_q <= 11'd640)) begin
              scale_x_q <= 2'd2; scale_y_q <= 2'd1;
              disp_w_q  <= {next_w_q[9:0], 1'b0};
              disp_h_q  <= (next_h_q > 11'd720) ? (next_h_q - {4'd0, next_h_q[10:4]}) : next_h_q;
            end else begin
              scale_x_q <= 2'd1; scale_y_q <= 2'd1;
              disp_w_q  <= next_w_q;
              disp_h_q  <= (next_h_q > 11'd720) ? (next_h_q - {4'd0, next_h_q[10:4]}) : next_h_q;
            end
          end
          rd_row_q <= 10'd0;
          sk_q     <= 4'd0;
          sub_y_q  <= 2'd0;
          bk_q     <= 1'b0;
        end else if (x_q == 11'd1) begin
          left_q   <= (11'd1280 - disp_w_q) >> 1;
          top_q    <= (disp_h_q <= 11'd720) ? ((11'd720 - disp_h_q) >> 1) : 11'd0;
          rq_q     <= {words_q, 1'b0, r_buf_q, 10'd0};
          rq_tog_q <= rq_tog_q ^ have_q;
        end
      end else if ((y_q == 10'd730) && (x_q == 11'd0)) begin
        rq_q     <= {words_q, 1'b1, r_buf_q, rn1[13:4]};
        rq_tog_q <= rq_tog_q ^ have_q;
      end

      // Raster timing counters
      if (x_q == 11'd1649) begin
        x_q     <= 11'd0;
        rd_sx_q <= 11'd0;
        sub_x_q <= 2'd0;
        if (y_q == 10'd749) begin
          y_q        <= 10'd0;
          hb_frame_q <= hb_frame_q + 6'd1;
        end else begin
          y_q <= y_q + 10'd1;
          if (in_y && have_q) begin
            if (sub_y_q + 2'd1 >= scale_y_q) begin
              // the row that was read ahead becomes the current one, its buffer takes the one after it
              sub_y_q  <= 2'd0;
              rd_row_q <= rn1[13:4];
              sk_q     <= rn1[3:0];
              bk_q     <= ~bk_q;
              rq_q     <= {words_q, bk_q, r_buf_q, rn2[13:4]};
              rq_tog_q <= ~rq_tog_q;
            end else begin
              sub_y_q <= sub_y_q + 2'd1;
            end
          end
        end
      end else begin
        x_q <= x_q + 11'd1;
      end
    end
  end

  wire [23:0] s3_rgb_w = vis_q ? pix_c : 24'd0;
  assign hdmi_rgb = (!hdmi_de)        ? 24'd0 :
                    s3_nz_sync_q[1]   ? s3_rgb_w :
                                        splash_rgb_q;
  assign scaler_info = {next_w_q[10:0], next_h_q[9:0], scale_x_q[1:0], top_q[8:0],
                        disp_w_q[10:0], disp_h_q[9:0], left_q[10:0]};
endmodule
