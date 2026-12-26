// the command queue of the Voodoo (sst1_pci_fifo) against a queue: random traffic, long times full and empty. The entries are made from addresses as the front end does it;
// the queue keeps only part of them and works the rest out again: what a reader of that region uses must be the same.
`timescale 1ns/1ps
module voodoo_fifo_tb;
  import sst1_pkg::*;
  logic clk = 0, reset_n = 0, push_valid = 0, push_ready, pop_valid, pop_ready = 0; always #5 clk = !clk; sst1_fifo_entry_t push_entry = '0, pop_entry; logic [6:0] occupancy;
  sst1_pci_fifo #(.DEPTH(64)) dut (.*);
  logic [23:0] addr = '0; logic remap = 0; logic [31:0] data = '0; logic [3:0] be = '0;
  sst1_bar_region_t region; logic [3:0] chips, mask; logic [11:0] register_address, target; sst1_regs_pkg::zsst1_reg_access_t acc; logic in_fifo, sync, flt; logic [5:0] fraction, width; logic [7:0] wrap;
  sst1_addr_decode dec (.address(addr), .remap_enable(remap), .region, .wrap, .chip_select(chips), .register_address, .register_access(acc), .register_fifo(in_fifo), .register_sync(sync), .register_chip_mask(mask), .float_alias(flt), .float_target(target), .float_fraction(fraction), .float_width(width));
  always_comb begin push_entry = '0; push_entry.transaction_id = data; push_entry.region = region; push_entry.region_offset = sst1_region_offset(addr); push_entry.register_address = register_address; push_entry.chip_select = chips; push_entry.data = data; push_entry.byte_enable = be;
    push_entry.sync_required = sync; push_entry.float_alias = flt; push_entry.float_target = target; push_entry.float_fraction = fraction; push_entry.float_width = width; end
  function automatic logic same(input sst1_fifo_entry_t a, b);
    if (a.region != b.region || a.data != b.data || a.byte_enable != b.byte_enable) return 0;
    if (a.region != SST1_REGION_REG) return a.region_offset == b.region_offset && !a.sync_required && !a.float_alias;            // (a: what came out)
    return a.register_address == b.register_address && a.chip_select == b.chip_select && a.sync_required == b.sync_required && a.float_alias == b.float_alias && (!b.float_alias || (a.float_target == b.float_target && a.float_fraction == b.float_fraction && a.float_width == b.float_width));
  endfunction
  sst1_fifo_entry_t q [$]; int errors = 0, n = 0, full = 0, a = 50, b = 50, wait_n = 0;
  always_ff @(posedge clk) if (reset_n) begin
    if (int'(occupancy) != q.size()) begin errors = errors + 1; if (errors < 9) $display("occupancy %0d instead of %0d", occupancy, q.size()); end
    if (occupancy == 64) full = full + 1;
    if (push_ready != (q.size() != 64 || (pop_valid && pop_ready))) begin errors = errors + 1; if (errors < 9) $display("push_ready %0d with %0d entries", push_ready, q.size()); end
    wait_n = (q.size() != 0 && !pop_valid) ? wait_n + 1 : 0; if (wait_n > 2) begin errors = errors + 1; if (errors < 9) $display("an entry waits, nothing is offered"); end
    if (pop_valid && pop_ready) begin if (q.size() == 0 || !same(pop_entry, q[0])) begin errors = errors + 1; if (errors < 9) $display("entry %0d is wrong", n); end if (q.size() != 0) void'(q.pop_front()); n = n + 1; end
    if (push_valid && push_ready) q.push_back(push_entry);
    if (!push_valid || push_ready) begin push_valid <= $urandom_range(99) < a; addr <= {($urandom & 1) != 0 ? 2'd0 : 2'($urandom), 20'($urandom), 2'b00}; remap <= 1'($urandom); data <= $urandom; be <= 4'($urandom); end
    pop_ready <= $urandom_range(99) < b;
    if ($urandom_range(199) == 0) begin a = $urandom_range(100); b = $urandom_range(100); end
  end
  initial begin repeat (5) @(posedge clk); #1 reset_n = 1; repeat (200000) @(posedge clk); if (n < 20000 || full < 1000) errors = errors + 1; $display("%s: %0d errors, %0d entries, %0d clocks full", errors == 0 ? "PASS" : "FAIL", errors, n, full); $finish; end
endmodule
