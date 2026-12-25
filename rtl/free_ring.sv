// ============================================================================
// free_ring.sv — ring of free physical registers in distributed RAM
//   Up to NW registers come back in one clock. They go to consecutive places from the tail on, so each of the four banks gets at most one; NR are read
//   from the head on. After a reset the start values are written in 2^(BITS-2) clocks: place i holds the register 2^BITS-1-i, so the registers up from
//   the number of architectural ones are the first in the ring. Nothing may be taken out while busy.
// ============================================================================
module free_ring #(
  parameter int BITS = 6,
  parameter int NW   = 3,
  parameter int NR   = 3
) (
  input  logic            clk,
  input  logic            rst,
  output logic            busy,
  input  logic [BITS-1:0] head,
  output logic [BITS-1:0] rd [0:NR-1],
  input  logic [BITS-1:0] head1,         // one more place, anywhere
  output logic [BITS-1:0] rd1,
  input  logic [BITS-1:0] tail,
  input  logic [NW-1:0]   we,            // these registers come back, in this order
  input  logic [BITS-1:0] wd [0:NW-1]
);
  localparam int AW = BITS - 2;
  /* verilator lint_off PROCASSINIT */
  logic            rst_q = 1'b0, init_q = 1'b0;     // (the first reset is found because rst_q starts as 0)
  logic [AW-1:0]   cnt_q = '0;
  /* verilator lint_on PROCASSINIT */
  always_ff @(posedge clk) begin
    rst_q <= rst;
    if (rst && !rst_q) begin
      init_q <= 1'b1;
      cnt_q  <= '0;
    end else if (init_q) begin
      init_q <= !(&cnt_q);
      cnt_q  <= cnt_q + 1'b1;
    end
  end
  assign busy = init_q;

  logic [BITS-1:0] b_rd [0:3], b_rd1 [0:3];
  for (genvar b = 0; b < 4; b++) begin : g_bank
    (* ram_style = "distributed" *) logic [BITS-1:0] m [0:(1<<AW)-1];
`ifdef SIMULATION
    initial for (int i = 0; i < (1 << AW); i++) m[i] = ~{AW'(i), 2'(b)};
`endif
    logic            w_en;
    logic [1:0]      w_src;              // which of the returning registers goes into this bank
    logic [BITS-1:0] w_d;
    logic [AW-1:0]   w_a;
    always_comb begin
      logic [2:0] n;
      n     = 3'd0;
      w_en  = init_q;
      w_src = 2'd0;
      for (int k = 0; k < NW; k++) begin
        if (we[k]) begin
          if (2'(tail[1:0] + n[1:0]) == 2'(b)) begin
            w_en  = 1'b1;
            w_src = 2'(k);
          end
          n = n + 3'd1;
        end
      end
      w_d = wd[0];
      for (int k = 1; k < NW; k++) if (w_src == 2'(k)) w_d = wd[k];
      if (init_q) w_d = ~{cnt_q, 2'(b)};
      w_a = init_q ? cnt_q : (tail[BITS-1:2] + AW'({1'b0, tail[1:0]} > 3'(b)));
    end
    always_ff @(posedge clk) if (w_en) m[w_a] <= w_d;
    assign b_rd[b]  = m[head[BITS-1:2] + AW'({1'b0, head[1:0]} > 3'(b))];
    assign b_rd1[b] = m[head1[BITS-1:2]];
  end
  assign rd1 = b_rd1[head1[1:0]];
  for (genvar r = 0; r < NR; r++) begin : g_rd
    assign rd[r] = b_rd[2'(head[1:0] + 2'(r))];
  end
endmodule
