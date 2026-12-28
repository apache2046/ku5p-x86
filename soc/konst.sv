// ============================================================================
// konst.sv — a number in flip-flops that nothing in the design changes. The value of the finished design (the INIT of the flip-flops) can be changed after routing:
// fpga/soc_clock.tcl gives the SoC clock another divider when the timing of the result is known, and puts the matching numbers into every instance:
//   u_k_rate  clock rate in Hz (timers, sound, link)      u_k_mhz  the same in 0.1 MHz (JTAG)
//   u_k_uart  clocks for a bit of the serial line (115200 baud)
//   u_k_et0, u_k_et1  2^32 x 25.175 MHz / clock and 28.322 MHz / clock      u_k_ref  2^32 x 14.31818 MHz / clock (dot clocks of the S3)
// ============================================================================
`default_nettype none
(* keep_hierarchy = "yes" *)
module konst #(parameter int W = 32, parameter logic [W-1:0] V = '0) (
  input  wire          clk,
  output wire  [W-1:0] q
);
  (* dont_touch = "true" *) logic [W-1:0] r = V;
  always_ff @(posedge clk) r <= r;
  assign q = r;
endmodule
`default_nettype wire
