// ============================================================================
// voodoo_mem.sv — the Voodoo's way to the DDR4: one queue, in order
//
//   gclk     requests of the chip (128-bit beats: writes of one beat, or of the same one for both halves of a line; reads of several) and of the scanout (8 beats, first in line)
//   ui_clk   whole lines of 32 bytes for ku5p_ddr4_bridge (client g); reads come back in order
//
// The memory controller keeps the order of accesses to one address and everything goes through one queue, so a read never passes a write before it:
// no comparison of addresses, no waiting for the end of writes (the AXI bridge of z486 XL needs both).
// ============================================================================
module voodoo_mem #(
  parameter logic [25:0] BASE = 26'h0420000              // line of the first byte: 132 MB, behind the S3's 4 MB
) (
  input  logic                     gclk, grst,           // grst: after configuration, and with ui_rst
  input  logic                     req_valid,
  output logic                     req_ready,
  input  sst1_pkg::sst1_mem_req_t  req,
  output logic                     rsp_valid,
  input  logic                     rsp_ready,
  output sst1_pkg::sst1_mem_rsp_t  rsp,
  output logic                     writes_idle, idle,    // no write in the queue; nothing under way at all
  input  logic                     scan_go,              // 128 bytes from scan_addr on, until scan_ack
  input  logic [23:4]              scan_addr,
  output logic                     scan_ack, scan_v, scan_last,
  output logic [127:0]             scan_d,

  input  logic                     ui_clk, ui_rst,
  output logic                     g_valid, g_wr,        // held until g_ready
  output logic [25:0]              g_addr,
  output logic [255:0]             g_data,
  output logic [31:0]              g_be,
  input  logic                     g_ready, gd_valid,
  input  logic [255:0]             gd_data
);
  // ---- gclk: into the queue ----
  localparam int CW = 1 + 1 + 20 + 5 + 9 + 128 + 16;
  logic [CW-1:0] c_wd, c_rd;
  logic          c_full, c_empty, c_re;
  logic [4:0]    c_cnt;
  wire           take = req_valid && req_ready;
  assign scan_ack  = scan_go && !c_full;
  assign req_ready = !scan_go && !c_full;
  assign c_wd = scan_go ? {2'b00, scan_addr, 5'd8, 9'h100, 144'd0} : {req.twice, req.write, req.addr[23:4], req.beats[4:0], 1'b0, req.tag, req.wdata, req.wstrb};
  vid_afifo #(.W(CW), .LD(4)) u_cq (.wclk(gclk), .wrst(grst), .we(take || scan_ack), .wd(c_wd), .full(c_full), .wcnt(c_cnt), .rclk(ui_clk), .rrst(ui_rst), .re(c_re), .rd(c_rd), .empty(c_empty));

  // ---- ui_clk: one line after the other ----
  logic          q_v, q_wr, q_tw;                        // the request at work; q_tw: a write of both halves
  logic [23:4]   q_a;
  logic [4:0]    q_n;
  logic [8:0]    q_tag;
  logic [127:0]  q_d;
  logic [15:0]   q_be;
  logic [4:0]    fly, a_cnt;                             // lines in the controller; in the answer queue
  wire           two   = !q_a[4] && q_n > 5'd1;          // both halves of the line
  wire [4:0]     n_nx  = q_n - (two ? 5'd2 : 5'd1);
  wire           last  = n_nx == 5'd0;
  logic          room;
  assign c_re    = !c_empty && (!q_v || (g_ready && (q_wr || last)));
  assign g_valid = q_v && (q_wr || room);
  assign g_wr    = q_wr;
  assign g_addr  = BASE + 26'(q_a[23:5]);
  assign g_data  = {2{q_d}};
  assign g_be    = {(q_a[4] || q_tw) ? q_be : 16'd0, q_a[4] ? 16'd0 : q_be};
  // what comes back: which halves, the end of the request, the tag
  logic [11:0]   i_mem [0:15];
  logic [3:0]    i_w, i_r;
  always_ff @(posedge ui_clk) begin
    if (g_ready && !q_wr) i_mem[i_w] <= {last, two, q_a[4], q_tag};
    room <= (fly + a_cnt) < 5'd13;                       // (two may be granted before this is seen)
    if (c_re) {q_tw, q_wr, q_a, q_n, q_tag, q_d, q_be} <= c_rd;
    else if (g_ready && !q_wr) begin q_a <= {q_a[23:5] + 19'd1, 1'b0}; q_n <= n_nx; end
    if (ui_rst) begin q_v <= 1'b0; q_wr <= 1'b0; fly <= '0; i_w <= '0; i_r <= '0; room <= 1'b0; end
    else begin
      if (c_re) q_v <= 1'b1; else if (g_ready && (q_wr || last)) q_v <= 1'b0;
      fly <= fly + 5'(g_ready && !q_wr) - 5'(gd_valid);
      if (g_ready && !q_wr) i_w <= i_w + 4'd1;
      if (gd_valid) i_r <= i_r + 4'd1;
    end
  end

  // ---- answers: ui_clk -> gclk, a line at a time ----
  logic [267:0]  a_rd;
  logic          a_full, a_empty, a_re, half, busy_hi;
  vid_afifo #(.W(268), .LD(4)) u_aq (.wclk(ui_clk), .wrst(ui_rst), .we(gd_valid), .wd({i_mem[i_r], gd_data}), .full(a_full), .wcnt(a_cnt), .rclk(gclk), .rrst(grst), .re(a_re), .rd(a_rd), .empty(a_empty));
  wire           a_last = a_rd[267], a_two = a_rd[266], a_hi = a_rd[265], a_scan = a_rd[264];
  assign half      = a_hi || busy_hi;                    // the upper half goes now
  wire           a_end = half || !a_two;
  wire [127:0]   a_d   = half ? a_rd[255:128] : a_rd[127:0];
  assign rsp_valid = !a_empty && !a_scan;
  assign rsp.rdata = a_d;
  assign rsp.tag   = a_rd[263:256];
  assign rsp.last  = a_last && a_end;
  assign rsp.error = 1'b0;
  wire           go = !a_empty && (a_scan || rsp_ready);
  assign a_re      = go && a_end;
  logic [5:0]    n_out;                                  // reads under way
  always_ff @(posedge gclk) begin
    scan_v <= !a_empty && a_scan; scan_last <= a_last && a_end; scan_d <= a_d;
    if (grst) begin busy_hi <= 1'b0; n_out <= '0; scan_v <= 1'b0; end
    else begin
      if (go) busy_hi <= !a_end;
      n_out <= n_out + 6'(scan_ack || (take && !req.write)) - 6'(go && a_last && a_end);
    end
  end
  assign writes_idle = c_cnt == 5'd0;
  assign idle        = c_cnt == 5'd0 && n_out == 6'd0;
endmodule
