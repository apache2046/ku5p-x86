// the command queue of the Voodoo (sst1_pci_fifo) against a queue: random traffic, long times full and empty
`timescale 1ns/1ps
module voodoo_fifo_tb;
  import sst1_pkg::*;
  logic clk = 0, reset_n = 0, push_valid = 0, push_ready, pop_valid, pop_ready = 0; always #5 clk = !clk; sst1_fifo_entry_t push_entry = '0, pop_entry; logic [6:0] occupancy;
  sst1_pci_fifo #(.DEPTH(64)) dut (.*);
  sst1_fifo_entry_t q [$]; int errors = 0, n = 0, full = 0, a = 50, b = 50, wait_n = 0;
  always_ff @(posedge clk) if (reset_n) begin
    if (int'(occupancy) != q.size()) begin errors = errors + 1; if (errors < 9) $display("occupancy %0d instead of %0d", occupancy, q.size()); end
    if (occupancy == 64) full = full + 1;
    if (push_ready != (q.size() != 64 || (pop_valid && pop_ready))) begin errors = errors + 1; if (errors < 9) $display("push_ready %0d with %0d entries", push_ready, q.size()); end
    wait_n = (q.size() != 0 && !pop_valid) ? wait_n + 1 : 0; if (wait_n > 2) begin errors = errors + 1; if (errors < 9) $display("an entry waits, nothing is offered"); end
    if (pop_valid && pop_ready) begin if (q.size() == 0 || pop_entry != q[0]) begin errors = errors + 1; if (errors < 9) $display("entry %0d is wrong", n); end if (q.size() != 0) void'(q.pop_front()); n = n + 1; end
    if (push_valid && push_ready) q.push_back(push_entry);
    if (!push_valid || push_ready) begin push_valid <= $urandom_range(99) < a; push_entry <= {$urandom, $urandom, $urandom, $urandom, $urandom}; end
    pop_ready <= $urandom_range(99) < b;
    if ($urandom_range(199) == 0) begin a = $urandom_range(100); b = $urandom_range(100); end
  end
  initial begin repeat (5) @(posedge clk); #1 reset_n = 1; repeat (200000) @(posedge clk); if (n < 20000 || full < 1000) errors = errors + 1; $display("%s: %0d errors, %0d entries, %0d clocks full", errors == 0 ? "PASS" : "FAIL", errors, n, full); $finish; end
endmodule
