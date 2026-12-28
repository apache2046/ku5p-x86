// voodoo_mem alone: random reads (1..8 beats), writes and reads of the scanout in 128 lines (many to the same place), answers against a memory that is changed in the order of acceptance.
// Phases: everything fast; the chip takes answers rarely (the answer queue must not overflow); slow memory.
`timescale 1ns/1ps
module voodoo_mem_tb;
  import sst1_pkg::*;
  logic gclk = 0, ui_clk = 0, grst = 1, ui_rst = 1; always #4 gclk = !gclk; always #2 ui_clk = !ui_clk;
  logic req_valid = 0, req_ready, rsp_valid, rsp_ready = 0, writes_idle, idle, scan_go = 0, scan_ack, scan_v, scan_last, g_valid, g_wr, g_ready, gd_valid = 0;
  sst1_mem_req_t req = '0; sst1_mem_rsp_t rsp; logic [23:4] scan_addr = 0; logic [127:0] scan_d; logic [25:0] g_addr; logic [255:0] g_data, gd_data = 0; logic [31:0] g_be;
  voodoo_mem dut (.*);
  int errors = 0, lat = 20, p_rsp = 90, p_cmd = 60, n_r = 0, n_w = 0, n_s = 0, now = 0;
  // memory controller
  logic [255:0] mem [logic [25:0]]; typedef struct { logic [255:0] d; int t; } ans_t; ans_t q [$]; logic rdy = 0;
  function automatic logic [255:0] line(input logic [25:0] a); return mem.exists(a) ? mem[a] : 256'd0; endfunction
  assign g_ready = g_valid && rdy;
  always_ff @(posedge ui_clk) begin
    now <= now + 1; gd_valid <= 0; rdy <= $urandom_range(99) < p_cmd;
    if (g_ready) begin
      if (g_wr) begin logic [255:0] v; v = line(g_addr); for (int i = 0; i < 32; i++) if (g_be[i]) v[8*i +: 8] = g_data[8*i +: 8]; mem[g_addr] = v; end
      else begin ans_t a; a.d = line(g_addr); a.t = now + lat; q.push_back(a); end
    end
    if (q.size() != 0 && q[0].t <= now) begin gd_valid <= 1; gd_data <= q[0].d; void'(q.pop_front()); end
  end
  // reference: beats of 16 bytes
  logic [127:0] m [logic [19:0]]; typedef struct { logic [127:0] d; logic [7:0] tag; logic last; } exp_t; exp_t er [$], es [$];
  function automatic logic [127:0] beat(input logic [19:0] a); return m.exists(a) ? m[a] : 128'd0; endfunction
  logic more = 0;
  always_ff @(posedge gclk) begin
    if (scan_go && scan_ack) begin for (int i = 0; i < 8; i++) begin exp_t e; e.d = beat(scan_addr + 20'(i)); e.tag = 0; e.last = i == 7; es.push_back(e); end n_s = n_s + 1; end
    if (req_valid && req_ready) begin
      if (req.write) for (int h = 0; h <= int'(req.twice); h++) begin logic [127:0] v; v = beat(req.addr[23:4] + 20'(h)); for (int i = 0; i < 16; i++) if (req.wstrb[i]) v[8*i +: 8] = req.wdata[8*i +: 8]; m[req.addr[23:4] + 20'(h)] = v; n_w = n_w + 1; end
      else begin for (int i = 0; i < int'(req.beats); i++) begin exp_t e; e.d = beat(req.addr[23:4] + 20'(i)); e.tag = req.tag; e.last = i == int'(req.beats) - 1; er.push_back(e); end n_r = n_r + 1; end
    end
    if (rsp_valid && rsp_ready) begin
      if (er.size() == 0) begin errors = errors + 1; $display("an answer nobody asked for"); end
      else begin if (rsp.rdata != er[0].d || rsp.tag != er[0].tag || rsp.last != er[0].last || rsp.error) begin errors = errors + 1; if (errors < 9) $display("answer %h tag %h last %0d, expected %h %h %0d", rsp.rdata, rsp.tag, rsp.last, er[0].d, er[0].tag, er[0].last); end void'(er.pop_front()); end
    end
    if (scan_v) begin
      if (es.size() == 0) begin errors = errors + 1; $display("a row of the scanout nobody asked for"); end
      else begin if (scan_d != es[0].d || scan_last != es[0].last) begin errors = errors + 1; if (errors < 9) $display("scanout %h last %0d, expected %h %0d", scan_d, scan_last, es[0].d, es[0].last); end void'(es.pop_front()); end
    end
    rsp_ready <= $urandom_range(99) < p_rsp;
    if (!req_valid || req_ready) begin
      req_valid <= more && $urandom_range(9) != 0; req.write <= $urandom_range(2) == 0; req.addr <= {16'd0, 12'd0, 8'($urandom), 4'd0}; req.wdata <= {$urandom, $urandom, $urandom, $urandom}; req.wstrb <= $urandom_range(3) == 0 ? 16'($urandom) : 16'hFFFF; req.tag <= 8'($urandom);
      req.beats <= 8'd1; req.twice <= 1'b0;
    end
    if (!scan_go || scan_ack) begin scan_go <= more && $urandom_range(30) == 0; scan_addr <= {12'd0, 8'($urandom)}; end
  end
  // (reads of several beats only: the length is chosen behind the register so that writes keep one beat)
  always @(negedge gclk) if (req_valid && req.write && !seen) begin req.twice = !req.addr[4] && $urandom_range(1) == 0; seen = 1; end
    else if (req_valid && !req.write && !seen) begin case ($urandom_range(3)) 0: req.beats = 8'd1; 1: req.beats = 8'd2; 2: req.beats = 8'd4; default: req.beats = 8'($urandom_range(8, 1)); endcase seen = 1; end
  logic seen = 0; always_ff @(posedge gclk) if (!req_valid || req_ready) seen <= 0;
  task automatic phase(input string what, input int l, r, c, n); lat = l; p_rsp = r; p_cmd = c; more = 1; repeat (n) @(posedge gclk); more = 0; p_rsp = 100; repeat (6000) @(posedge gclk);
    if (er.size() != 0 || es.size() != 0 || !idle || !writes_idle) begin errors = errors + 1; $display("%s: %0d + %0d beats have not come, idle %0d %0d", what, er.size(), es.size(), idle, writes_idle); end endtask
  initial begin
    repeat (20) @(posedge gclk); grst = 0; ui_rst = 0; repeat (20) @(posedge gclk);
    phase("fast", 20, 100, 100, 30000); phase("answers taken rarely", 20, 8, 100, 60000); phase("slow memory", 150, 90, 15, 60000);
    $display("%s: %0d errors, %0d reads, %0d writes, %0d of the scanout", errors == 0 ? "PASS" : "FAIL", errors, n_r, n_w, n_s); $finish;
  end
endmodule
