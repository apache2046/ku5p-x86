// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================
// voodoo_card.sv — 3dfx Voodoo Graphics (SST-1) as a PCI card next to the S3
//
// After rtl/video/voodoo/voodoo_card.sv of kr260-pc (GPL-3.0-or-later): PCI function, host queue, raster. The chip is zSST (soc/vendor/zsst, Apache-2.0,
// with the patches of kr260-pc). Changed here: the memory goes through voodoo_mem to our DDR4 instead of two AXI ports, our own clock crossings.
//
//   PCI       121A:0001 revision 2, class 040000h, BAR0 16 MB prefetchable, 40h initEnable (bit 0 the init registers may be written, bit 2 their remap)
//   Memory    12 MB from voodoo_mem's BASE on: 4 MB frame buffer, 8 MB kept for textures (the chip can address 4 MB of them)
//   Raster    while video_active this picture takes the place of the S3's (the cable through the card): 50 million dots a second (DOT_HALVES), size from
//             videoDimensions, fixed blanking (640 x 480: 119 pictures a second); each line is read from the front buffer one ahead
//   Clocks    clk: bus and configuration; gclk: the chip (125 MHz; the real one had 50); ui_clk: memory controller
// ============================================================================
module voodoo_card #(
  parameter int DOT_HALVES = 5                           // half clocks of gclk from dot to dot, at least 4; 5: after two clocks and three clocks in turns (125 MHz -> 50 MHz)
) (
  input  logic         clk, rst, gclk,
  input  logic         cfg_wr,
  input  logic [7:0]   cfg_a, cfg_wdata,
  output logic [7:0]   cfg_q,
  input  logic [31:0]  mem_addr,
  output logic         mem_hit,
  input  logic         req, we,                          // until done: a doubleword
  input  logic [3:0]   be,
  input  logic [31:0]  wdata,
  output logic         done,
  // Posted writes of the CPU (from its store queue, no answer): while post_en, into the 16 MB at post_tag; post_rdy = at most 22 of the 32 entries of the queue are taken
  output logic         post_en, post_rdy,
  output logic [7:0]   post_tag,
  input  logic         post_v,
  input  logic [23:2]  post_addr,
  input  logic [31:0]  post_wdata,
  input  logic [3:0]   post_be,
  output logic [31:0]  rdata,

  output logic         video_active, ce, hs, vs, blank,
  output logic [23:0]  rgb,

  input  logic         ui_clk, ui_rst,
  output logic         g_valid, g_wr,
  output logic [25:0]  g_addr,
  output logic [255:0] g_data,
  output logic [31:0]  g_be,
  input  logic         g_ready, gd_valid,
  input  logic [255:0] gd_data
);
  import sst1_pkg::*;
  localparam logic [39:0] TMU_BASE = 40'h40_0000;
  localparam logic [23:0] FBI_SIZE = 24'h40_0000, TMU_SIZE = 24'h80_0000;

  // ---- configuration space ----
  logic [7:0]  cmd, bar, int_line;
  logic [31:0] init_enable;
  always_comb
    case (cfg_a)
      8'h00: cfg_q = 8'h1A;  8'h01: cfg_q = 8'h12;  8'h02: cfg_q = 8'h01;  8'h03: cfg_q = 8'h00;
      8'h04: cfg_q = cmd;
      8'h07: cfg_q = 8'h02;
      8'h08: cfg_q = 8'h02;
      8'h0B: cfg_q = 8'h04;
      8'h10: cfg_q = 8'h08;
      8'h13: cfg_q = bar;
      8'h3C: cfg_q = int_line;
      8'h40, 8'h41, 8'h42, 8'h43: cfg_q = init_enable[8*cfg_a[1:0] +: 8];
      default: cfg_q = 8'h00;
    endcase
  always_ff @(posedge clk)
    // Switched on at E4000000h: the CPU knows devices by their address (C0000000h and up), Windows 98 would put the card behind the memory at 09000000h
    if (rst) begin cmd <= 8'h02; bar <= 8'hE4; int_line <= '0; init_enable <= '0; end
    else if (cfg_wr)
      case (cfg_a)
        8'h04: cmd <= cfg_wdata & 8'h06;
        8'h13: bar <= cfg_wdata;
        8'h3C: int_line <= cfg_wdata;
        8'h40, 8'h41, 8'h42, 8'h43: init_enable[8*cfg_a[1:0] +: 8] <= cfg_wdata;
        default: ;
      endcase
  assign mem_hit = cmd[1] && bar != 8'd0 && mem_addr[31:24] == bar;

  // ---- resets and what crosses to gclk (all of it is set long before it matters) ----
  logic [3:0] por = '0, por_m = '0;
  wire        grst = !(&por), mrst = !(&por_m);
  // (ui_rst: after configuration, and when the reset key of the board starts the memory controller again. It stops both clocks, too, so it has to act without them;
  //  all five queues below then begin at zero on both sides)
  always_ff @(posedge gclk or posedge ui_rst) if (ui_rst) por <= '0; else if (grst) por <= por + 4'd1;
  always_ff @(posedge clk or posedge ui_rst) if (ui_rst) por_m <= '0; else if (mrst) por_m <= por_m + 4'd1;
  (* ASYNC_REG = "TRUE" *) logic [1:0] s_rst = 2'b11, s_mem, s_i0, s_i2;
  always_ff @(posedge gclk) begin s_rst <= {s_rst[0], rst}; s_mem <= {s_mem[0], cmd[1]}; s_i0 <= {s_i0[0], init_enable[0]}; s_i2 <= {s_i2[0], init_enable[2]}; end
  wire        g_rst = s_rst[1];
  logic       dev_rst_n, held, mem_idle, writes_idle;    // the chip is held until all old answers have come
  always_ff @(posedge gclk) if (grst || g_rst) held <= 1'b1; else if (mem_idle) held <= 1'b0;
  assign dev_rst_n = !grst && !g_rst && !held;

  // ---- the bus: a write is done once it is in the queue, a read when its answer has come ----
  logic         m_read, h_full, h_empty, h_pop, a_full, a_empty, a_push;
  logic [58:0]  h_q;
  logic [31:0]  a_q, a_d;
  logic [5:0]   h_cnt;
  wire          m_take = !m_read && req && !done && be != 4'd0 && !h_full && !post_v;
  always_ff @(posedge clk) begin post_en <= cmd[1] && bar != 8'd0 && !rst; post_tag <= bar; post_rdy <= h_cnt <= 6'd22 && !mrst; end
  vid_afifo #(.W(59), .LD(5)) u_hq (.wclk(clk), .wrst(mrst), .we(m_take || post_v), .wd(post_v ? {post_addr, post_wdata, post_be, 1'b1} : {mem_addr[23:2], wdata, be, we}), .full(h_full), .wcnt(h_cnt), .rclk(gclk), .rrst(grst), .re(h_pop), .rd(h_q), .empty(h_empty));
  vid_afifo #(.W(32), .LD(2)) u_ans (.wclk(gclk), .wrst(grst), .we(a_push), .wd(a_d), .full(a_full), .wcnt(), .rclk(clk), .rrst(mrst), .re(!a_empty), .rd(a_q), .empty(a_empty));
  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rst) m_read <= 1'b0;
    else if (!m_read) begin
      if (req && !done && be == 4'd0) begin rdata <= '1; done <= 1'b1; end
      else if (m_take) begin if (we) done <= 1'b1; else m_read <= 1'b1; end
    end else if (!a_empty) begin rdata <= a_q; done <= 1'b1; m_read <= 1'b0; end
  end
  sst1_host_req_t h_req;
  sst1_host_rsp_t h_rsp;
  logic           h_wait, h_rdy, h_rv;
  wire            h_v = !h_empty && !h_wait && dev_rst_n;
  assign h_req.addr = {h_q[58:37], 2'b00}; assign h_req.wdata = h_q[36:5]; assign h_req.be = h_q[4:1]; assign h_req.write = h_q[0];
  assign h_pop  = !h_empty && !h_wait && (!dev_rst_n || h_rdy);
  assign a_push = h_wait ? h_rv : (!h_empty && !dev_rst_n && !h_q[0]);
  assign a_d    = h_wait ? h_rsp.rdata : 32'hFFFF_FFFF;
  always_ff @(posedge gclk)
    if (grst || g_rst) h_wait <= 1'b0;
    else if (h_v && h_rdy && !h_q[0]) h_wait <= 1'b1;
    else if (h_rv) h_wait <= 1'b0;

  // ---- the chip ----
  sst1_mem_req_t  mq;
  sst1_mem_rsp_t  mr;
  logic           mq_v, mq_r, mr_v, mr_r, v_retrace, g_active;
  logic [11:0]    v_count;
  logic [15:0]    s565;
  logic [23:0]    s888;
  logic [1:0]     shown;
  logic [31:0]    dim;
  sst1_device #(.PERF_COUNTER_BITS(32), .PERF_SNAPSHOT_WHILE_BUSY(1)) u_sst1 (
    .clk(gclk), .reset_n(dev_rst_n), .init_write_enable(s_i0[1]), .init_remap_enable(s_i2[1]), .exact_lod(1'b1),
    .memory_enable(s_mem[1]), .memory_writes_idle(writes_idle),
    .fbi_memory_base(40'd0), .fbi_memory_size(FBI_SIZE), .texture_memory_base(TMU_BASE), .texture_memory_size(TMU_SIZE),
    .v_retrace, .v_retrace_count(v_count), .scanout_rgb565(s565), .scanout_rgb888(s888), .displayed_buffer(shown), .swaps_pending(), .swap_event(),
    .video_frame_count(), .video_hsync_register(), .video_vsync_register(), .video_backporch_register(), .video_dimensions_register(dim), .video_active(g_active), .perf_fbi_active(),
    .host_req_valid(h_v), .host_req_ready(h_rdy), .host_req(h_req), .host_rsp_valid(h_rv), .host_rsp_ready(1'b1), .host_rsp(h_rsp),
    .mem_req_valid(mq_v), .mem_req_ready(mq_r), .mem_req(mq), .mem_rsp_valid(mr_v && dev_rst_n), .mem_rsp_ready(mr_r), .mem_rsp(mr),
    .debug_host_event_valid(), .debug_host_event(), .fifo_free(), .busy(), .pixels_in(), .chroma_fail(), .zfunc_fail(), .afunc_fail(), .pixels_out(), .last_alpha(), .last_w(),
    .perf_snapshot(1'b0), .perf_clear(1'b0), .perf_read_index(7'd0), .perf_read_data(), .perf_pending());

  logic           f_go, f_ack, f_v, f_last;
  logic [23:4]    f_addr;
  logic [127:0]   f_d;
  voodoo_mem u_mem (.gclk, .grst, .req_valid(mq_v && dev_rst_n), .req_ready(mq_r), .req(mq), .rsp_valid(mr_v), .rsp_ready(mr_r || !dev_rst_n), .rsp(mr), .writes_idle, .idle(mem_idle),
    .scan_go(f_go), .scan_addr(f_addr), .scan_ack(f_ack), .scan_v(f_v), .scan_last(f_last), .scan_d(f_d),
    .ui_clk, .ui_rst, .g_valid, .g_wr, .g_addr, .g_data, .g_be, .g_ready, .gd_valid, .gd_data);

  // ---- layout of the frame buffer, as the guest programs it: fbiInit1 (tiles in a row), fbiInit2 (distance of the buffers) ----
  logic [15:0]    stride;
  logic [23:0]    bufsize;
  always_ff @(posedge gclk)
    if (!dev_rst_n) begin stride <= 16'd1280; bufsize <= 24'h10_0000; end
    else if (h_v && h_rdy && h_q[0] && s_i0[1]) begin
      if (h_req.addr == 24'h000214) stride  <= {5'd0, h_req.wdata[7:4], 7'd0};
      if (h_req.addr == 24'h000218) bufsize <= {3'd0, h_req.wdata[19:11], 12'd0};
    end

  // ---- raster ----
  localparam logic [10:0] H_BLANK = 11'd160, V_BLANK = 11'd45;
  logic [10:0]    width, height, h_last, v_last, hc, vc;
  always_ff @(posedge gclk) begin
    width  <= dim[21:0] == 0 ? 11'd640 : 11'(dim[9:0]) + 11'd1;
    height <= dim[25:16] == 0 ? 11'd480 : 11'(dim[25:16]);
    h_last <= width + H_BLANK - 11'd1; v_last <= height + V_BLANK - 11'd1;
  end
  logic           ph_long, dot, r_ce, r_hs, r_vs, r_blank;
  logic [2:0]     ph;                                    // clocks to the next dot
  assign dot = ph == 3'd0;
  logic [7:0]     rd_a;                                  // the line's buffer, 8 dots each
  logic [2:0]     rd_dot;
  logic [127:0]   rd_q;
  logic [23:0]    r_rgb;
  (* ram_style = "block" *) logic [127:0] line_buf [0:255];
  wire [10:0]     next_h = hc == h_last ? 11'd0 : hc + 11'd1;
  wire [10:0]     next_v = hc != h_last ? vc : vc == v_last ? 11'd0 : vc + 11'd1;
  assign v_retrace = vc >= height;
  assign v_count   = 12'(vc);
  assign s565      = rd_q[16*rd_dot +: 16];
  always_ff @(posedge gclk) begin
    rd_q <= line_buf[rd_a];
    r_ce <= 1'b0;
    if (dot) begin ph <= 3'(DOT_HALVES / 2 - 1) + 3'(ph_long && DOT_HALVES % 2 != 0); ph_long <= !ph_long; end else ph <= ph - 3'd1;
    if (g_rst || grst) begin ph <= '0; ph_long <= 1'b0; hc <= '0; vc <= '0; end
    else if (dot) begin
      r_ce    <= 1'b1;
      r_blank <= hc >= width || vc >= height;
      r_hs    <= hc >= width + 11'd16 && hc < width + 11'd80;
      r_vs    <= vc >= height + 11'd10 && vc < height + 11'd12;
      r_rgb   <= s888;
      hc <= next_h; vc <= next_v; rd_a <= {next_v[0], next_h[9:3]}; rd_dot <= next_h[2:0];
    end
  end
  logic           v_full, v_empty;
  logic [26:0]    v_q;
  vid_afifo #(.W(27), .LD(4)) u_vq (.wclk(gclk), .wrst(grst), .we(r_ce && !v_full), .wd({r_hs, r_vs, r_blank, r_rgb}), .full(v_full), .wcnt(), .rclk(clk), .rrst(mrst), .re(!v_empty), .rd(v_q), .empty(v_empty));
  (* ASYNC_REG = "TRUE" *) logic [1:0] s_act;
  always_ff @(posedge clk) begin ce <= !v_empty; {hs, vs, blank, rgb} <= v_q; s_act <= {s_act[0], g_active}; end
  assign video_active = s_act[1];

  // ---- the next line into the other half of the line buffer: pieces of 128 bytes ----
  logic           f_busy, f_wait, f_buf;
  logic [3:0]     f_left;
  logic [6:0]     f_word;
  logic [23:0]    front, f_off;
  wire  [10:0]    f_line  = vc == v_last ? 11'd0 : vc + 11'd1;
  wire  [10:0]    f_words = (width + 11'd7) >> 3;
  logic           f_start;
  assign f_go = f_busy && !f_wait;
  always_ff @(posedge gclk) begin
    if (f_v) begin line_buf[{f_buf, f_word}] <= f_d; f_word <= f_word + 7'd1; end
    front   <= shown[0] ? bufsize : 24'd0;               // (an unsynchronised swap is seen at once, as on the real card)
    f_off   <= 24'(f_line * stride);
    f_start <= dot && hc == 11'd4 && f_line < height;    // (once in a line, f_off has settled)
    if (g_rst || grst) begin f_busy <= 1'b0; f_wait <= 1'b0; end
    else if (!f_busy) begin
      if (f_start) begin f_addr <= 20'((front + f_off) >> 4); f_left <= 4'((f_words - 11'd1) >> 3); f_word <= '0; f_buf <= f_line[0]; f_busy <= 1'b1; f_wait <= 1'b0; end
    end else if (f_ack) f_wait <= 1'b1;
    else if (f_v && f_last) begin
      f_wait <= 1'b0; f_addr <= f_addr + 20'd8; f_left <= f_left - 4'd1;
      if (f_left == 4'd0) f_busy <= 1'b0;
    end
  end
endmodule
