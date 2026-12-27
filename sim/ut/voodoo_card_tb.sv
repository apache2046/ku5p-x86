// The Voodoo card on its three clocks (soc/voodoo): bus 164.4 MHz, chip 125 MHz, memory controller 250 MHz with lines of 32 bytes, random waits, answers in order.
// After sim/voodoo/tb_voodoo_card.sv of kr260-pc (GPL-3.0-or-later). 1 configuration, a register; 2 a burst of writes, then a read; 3 a reset with a read outstanding; 4 linear frame buffer: random dots written, read back,
// also as they lie in the memory; 5 a reset with slow answers of the memory under way: the next read gets its own; 6 a fast fill, the picture: number and colour of the dots of a frame; 7 48 lines with a pattern. Mistakes of the interface (request changed before g_ready) are errors, too.
// Half of the writes take the way of the CPU's store queue (post_*: no answer, one a clock while there is room), in any mixture with the others. After a reset the card is on at E4000000h.
`timescale 1ns/1ps
module voodoo_card_tb;
  logic clk = 0, gclk = 0, ui_clk = 0, rst = 1, ui_rst = 1;
  always #3.042 clk = !clk; always #4 gclk = !gclk; always #2 ui_clk = !ui_clk;
  logic cfg_wr = 0; logic [7:0] cfg_a = 0, cfg_wdata = 0, cfg_q;
  logic [31:0] mem_addr = 0, wdata = 0, rdata; logic mem_hit, req = 0, we = 0, done; logic [3:0] be = 4'hf;
  logic video_active, ce, hs, vs, blank; logic [23:0] rgb;
  logic g_valid, g_wr, g_ready, gd_valid = 0; logic [25:0] g_addr; logic [255:0] g_data, gd_data = 0; logic [31:0] g_be;
  logic post_en, post_rdy, post_v = 0; logic [7:0] post_tag; logic [23:2] post_addr = 0; logic [31:0] post_wdata = 0; logic [3:0] post_be = 0; int n_post = 0, n_ack = 0;
  voodoo_card dut (.*);

  // the memory controller: a command after some clocks, data of reads 20 clocks later, in order
  logic [255:0] mem [logic [25:0]]; logic [2:0] w = 0; int errors = 0, n_rd = 0, n_wr = 0;
  typedef struct { logic [255:0] d; int t; } ans_t; ans_t q [$]; int now = 0, lat = 20;
  logic p_v = 0, p_wr; logic [25:0] p_a; logic [255:0] p_d; logic [31:0] p_be;
  function automatic logic [255:0] line(input logic [25:0] a); return mem.exists(a) ? mem[a] : 256'd0; endfunction
  assign g_ready = g_valid && w == 0;
  always_ff @(posedge ui_clk) begin
    now <= now + 1; gd_valid <= 0;
    if (w != 0) w <= w - 1; else if (g_ready) w <= 3'($urandom_range(5));
    if (p_v && g_valid && (g_addr != p_a || g_wr != p_wr || (g_wr && (g_data != p_d || g_be != p_be)))) begin errors = errors + 1; $display("a request changed before it was taken"); end
    p_v <= g_valid && !g_ready; p_wr <= g_wr; p_a <= g_addr; p_d <= g_data; p_be <= g_be;
    if (g_ready) begin
      if (g_addr < 26'h0420000 || g_addr >= 26'h0480000) begin errors = errors + 1; $display("outside of the card's 12 MB: %h", g_addr); end
      if (g_wr) begin logic [255:0] v; v = line(g_addr); for (int i = 0; i < 32; i++) if (g_be[i]) v[8*i +: 8] = g_data[8*i +: 8]; mem[g_addr] = v; n_wr = n_wr + 1; end
      else begin ans_t a; a.d = line(g_addr); a.t = now + lat; q.push_back(a); n_rd = n_rd + 1; end
    end
    if (q.size() != 0 && q[0].t <= now && $urandom_range(3) != 0) begin gd_valid <= 1; gd_data <= q[0].d; void'(q.pop_front()); end
  end

  task automatic check(input string what, input logic [31:0] got, input logic [31:0] want); if (got != want) begin errors = errors + 1; $display("%s: %h instead of %h", what, got, want); end endtask
  task automatic cfg(input logic [7:0] a, input logic [7:0] d); @(posedge clk); #1 cfg_a = a; cfg_wdata = d; cfg_wr = 1; @(posedge clk); #1 cfg_wr = 0; endtask
  task automatic cycle(input logic wr, input logic [31:0] a, input logic [31:0] d, input logic [3:0] b = 4'hf);
    if (wr && $urandom_range(1) == 0) begin while (!(post_en && post_rdy)) @(posedge clk) #1; if (post_tag != a[31:24]) begin errors = errors + 1; $display("the card says it is at %h", post_tag); end
      #1 post_v = 1; post_addr = a[23:2]; post_wdata = d; post_be = b; @(posedge clk); #1 post_v = 0; n_post = n_post + 1; return; end
    if (wr) n_ack = n_ack + 1;
    #1 mem_addr = a; wdata = d; be = b; we = wr; req = 1; do @(posedge clk); while (!done); #1 req = 0; @(posedge clk); endtask
  task automatic setup(); cfg(8'h13, 8'hfd); cfg(8'h04, 8'h02); cfg(8'h40, 8'h01); repeat (30) @(posedge clk); endtask
  localparam logic [31:0] BAR = 32'hfd00_0000;
  int gn = 0, frame_at = 0; always_ff @(posedge gclk) gn <= gn + 1;
  int dots = 0, bad = 0; always_ff @(posedge clk) if (ce && !blank) begin dots <= dots + 1; if (rgb[7:0] < 8'hf0 || rgb[23:8] != 0) bad <= bad + 1; end
  // the pattern: every dot of the lines 100..147 has its own colour; what comes out, by place
  function automatic logic [15:0] pat(input int x, input int y); return 16'(x * 40503 + y * 9973) ^ 16'(x >> 3); endfunction
  int sx = 0, sy = 0, bad_p = 0, n_p = 0; logic p_blank = 1, p_vs = 0, chk = 0;
  always_ff @(posedge clk) if (ce) begin
    p_blank <= blank; p_vs <= vs;
    if (!blank) begin
      sx <= sx + 1;
      if (chk && sy >= 100 && sy < 148) begin logic [15:0] w; w = pat(sx, sy); n_p <= n_p + 1; if ({rgb[23:19], rgb[15:10], rgb[7:3]} != w) begin bad_p <= bad_p + 1; if (bad_p < 4) $display("dot %0d,%0d: %h, expected %h (565)", sx, sy, rgb, w); end end
    end else begin sx <= 0; if (!p_blank) sy <= sy + 1; end
    if (vs && !p_vs) sy <= 0;
  end
  logic [31:0] pix [0:255]; int px [0:255], py [0:255];
  initial begin
    repeat (40) @(posedge clk); ui_rst = 0; repeat (40) @(posedge clk); #1 rst = 0; repeat (60) @(posedge clk); mem_addr = 32'hE400_0214; #1 check("on after the reset, at E4000000h", 32'(mem_hit), 1); setup();
    cfg_a = 0; #1 check("vendor", 32'(cfg_q), 32'h1a); #1 mem_addr = BAR + 32'h214; #1 check("decode", 32'(mem_hit), 1); mem_addr = 32'hfc00_0214; #1 check("decode of another", 32'(mem_hit), 0);
    cycle(1, BAR + 32'h214, 32'h0a0); cycle(0, BAR + 32'h214, 0); check("fbiInit1", rdata, 32'h0a0);
    for (int i = 0; i < 600; i++) cycle(1, BAR + 32'h148, 32'(i));
    cycle(0, BAR + 32'h148, 0); check("the last of a burst", rdata, 32'd599);
    #1 mem_addr = BAR + 32'h214; we = 0; req = 1; repeat (2) @(posedge clk); #1 rst = 1; req = 0; repeat (40) @(posedge clk); #1 rst = 0; repeat (300) @(posedge clk); setup();
    cycle(1, BAR + 32'h214, 32'h0a0); cycle(0, BAR + 32'h214, 0); check("after a reset", rdata, 32'h0a0);
    // size, distance of the buffers (150 x 4 KB), 640 x 480
    cycle(1, BAR + 32'h20c, (32'd480 << 16) + 32'd639); cycle(1, BAR + 32'h218, 32'd150 << 11); cycle(1, BAR + 32'h118, 32'd640); cycle(1, BAR + 32'h11c, 32'd480);
    // linear frame buffer, 565, front buffer: two dots each time
    cycle(1, BAR + 32'h114, 32'h0); cycle(1, BAR + 32'h110, 32'h0);
    for (int i = 0; i < 256; i++) begin px[i] = 2 * $urandom_range(319); py[i] = i; pix[i] = $urandom; cycle(1, BAR + 32'h400000 + 32'(py[i] * 2048 + px[i] * 2), pix[i]); end
    for (int i = 0; i < 256; i++) begin cycle(0, BAR + 32'h400000 + 32'(py[i] * 2048 + px[i] * 2), 0); check($sformatf("frame buffer %0d,%0d", px[i], py[i]), rdata, pix[i]); end
    repeat (400) @(posedge gclk);
    for (int i = 0; i < 256; i++) begin int a; logic [255:0] l; a = py[i] * 1280 + px[i] * 2; l = line(26'h0420000 + 26'(a >> 5)); check("in the memory", l[8 * (a & 28) +: 32], pix[i]); end
    // a reset with slow answers under way: the chip has to wait for them (host reads give FFFFFFFF until then), the next read gets its own answer
    lat = 500; #1 mem_addr = BAR + 32'h400000 + 32'(py[7] * 2048 + px[7] * 2); we = 0; req = 1; repeat (40) @(posedge clk); #1 rst = 1; req = 0; repeat (6) @(posedge clk); #1 rst = 0; setup();
    do begin cycle(1, BAR + 32'h214, 32'h0a0); cycle(0, BAR + 32'h214, 0); end while (rdata != 32'h0a0);
    cycle(1, BAR + 32'h20c, (32'd480 << 16) + 32'd639); cycle(1, BAR + 32'h218, 32'd150 << 11); cycle(1, BAR + 32'h118, 32'd640); cycle(1, BAR + 32'h11c, 32'd480); cycle(1, BAR + 32'h114, 32'h0); cycle(1, BAR + 32'h110, 32'h0);
    cycle(0, BAR + 32'h400000 + 32'(py[90] * 2048 + px[90] * 2), 0); check("after a reset with answers under way", rdata, pix[90]); lat = 20;
    // the reset key of the board: the memory controller starts again, too; the queues have to begin anew on both sides
    repeat (600) @(posedge clk); #1 rst = 1; ui_rst = 1; repeat (10) @(posedge clk); #1 ui_rst = 0; repeat (60) @(posedge clk); #1 rst = 0; repeat (60) @(posedge clk); setup();
    cycle(1, BAR + 32'h214, 32'h0a0); cycle(1, BAR + 32'h20c, (32'd480 << 16) + 32'd639); cycle(1, BAR + 32'h218, 32'd150 << 11); cycle(1, BAR + 32'h118, 32'd640); cycle(1, BAR + 32'h11c, 32'd480); cycle(1, BAR + 32'h114, 32'h0); cycle(1, BAR + 32'h110, 32'h0);
    for (int i = 91; i < 99; i++) begin cycle(0, BAR + 32'h400000 + 32'(py[i] * 2048 + px[i] * 2), 0); check("after the reset key", rdata, pix[i]); end
    // picture
    cycle(1, BAR + 32'h110, 32'h201); cycle(1, BAR + 32'h148, 32'h0000_00ff); cycle(1, BAR + 32'h124, 0); cycle(1, BAR + 32'h210, 32'd1); repeat (3000) @(posedge gclk);
    check("video on", 32'(video_active), 1); do cycle(0, BAR, 0); while (rdata[7]);
    @(posedge vs); @(negedge vs); @(posedge vs); dots = 0; bad = 0; frame_at = gn; @(negedge vs); @(posedge vs); frame_at = gn - frame_at; if (frame_at < 1049990 || frame_at > 1050010) begin errors = errors + 1; $display("a frame takes %0d clocks instead of 800 x 525 x 2.5", frame_at); end check("dots of a frame", 32'(dots), 32'(640 * 480)); check("dots not blue", 32'(bad), 0);
    cycle(1, BAR + 32'h110, 32'h0); for (int y = 100; y < 148; y++) for (int x = 0; x < 640; x += 2) cycle(1, BAR + 32'h400000 + 32'(y * 2048 + x * 2), {pat(x + 1, y), pat(x, y)});
    repeat (3000) @(posedge gclk); @(posedge vs); #1 chk = 1; @(negedge vs); @(posedge vs); chk = 0; check("dots of the pattern", 32'(n_p), 32'(640 * 48)); check("wrong dots of the pattern", 32'(bad_p), 0);
    if (n_post < 1000 || n_ack < 1000) errors = errors + 1; $display("%s: %0d errors, %0d lines read, %0d writes; %0d writes of the host posted, %0d answered", errors == 0 ? "PASS" : "FAIL", errors, n_rd, n_wr, n_post, n_ack); $finish;
  end
  initial begin #60ms; $display("FAIL: timed out"); $finish; end
endmodule
