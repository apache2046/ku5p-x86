// ============================================================================
// lfb_rbuf.sv — read buffer of the linear frame buffer: 4 lines of 32 bytes, always equal to the video memory
// - a read that hits is answered in the same clock; a miss is reported in the same clock and fetches the line, the wanted 8 bytes first
//   (the load unit tries again when "wait" is over, other loads go on meanwhile)
// - posted writes are entered here and sent to the card (the load unit holds them back while a line is coming in: "busy")
// - every other access to a device (I/O port, register, banked window) can change the video memory: it empties the buffer
// ============================================================================
module lfb_rbuf (
  input  logic         clk,
  input  logic         rst,
  // Read (load unit), one clock
  input  logic         rd_req,
  input  logic [21:2]  rd_addr,
  output logic         rd_hit,
  output logic [31:0]  rd_data,
  output logic         busy,        // a line is coming in: no posted writes
  output logic         wait_first,  // its first 8 bytes are not here yet
  // Posted writes, as they go to the card
  input  logic         wr_v,
  input  logic [21:2]  wr_addr,
  input  logic [31:0]  wr_data,
  input  logic [3:0]   wr_be,
  input  logic         inval,
  // Line reads (the card): a pulse, then 4 rows of 8 bytes, beginning with ln_row, in ascending order modulo 4
  output logic         ln_req,
  output logic [21:5]  ln_line,
  output logic [1:0]   ln_row,
  input  logic         ln_v,
  input  logic [63:0]  ln_d
);
  logic [21:5] tag_q [0:3];         // (never two alike)
  logic [3:0]  val_q [0:3];         // by row
  (* ram_style = "distributed" *) logic [63:0] ram [0:15];
  logic [1:0]  vict_q;
  logic        fill_q, first_q, drop_q;
  logic        st_q, st_tm_q;       // a line was asked for in the last clock: now its tag is entered (the comparison is too late for the enables of 80 registers)
  logic [1:0]  st_way_q;
  logic [1:0]  f_way_q, f_row_q, f_cnt_q;

  assign busy       = fill_q;
  assign wait_first = first_q;

  // Lookup
  logic [3:0] tm, wm;
  logic [1:0] r_way, w_way;
  always_comb begin
    for (int w = 0; w < 4; w++) begin
      tm[w] = (tag_q[w] == rd_addr[21:5]);
      wm[w] = (tag_q[w] == wr_addr[21:5]);
    end
    r_way = {tm[3] | tm[2], tm[3] | tm[1]};
    w_way = {wm[3] | wm[2], wm[3] | wm[1]};
  end
  wire [63:0] r_row = ram[{r_way, rd_addr[4:3]}];
  assign rd_data = rd_addr[2] ? r_row[63:32] : r_row[31:0];
  assign rd_hit  = rd_req && (|tm) && val_q[r_way][rd_addr[4:3]];
  wire   start   = rd_req && !rd_hit && !fill_q;
  wire [1:0] n_way = st_tm_q ? st_way_q : vict_q;

  // One write port: a row coming in, or a posted write
  wire        we_f = ln_v;
  wire        we_p = wr_v && (|wm);
  wire [3:0]  wa   = we_f ? {f_way_q, f_row_q} : {w_way, wr_addr[4:3]};
  wire [63:0] wd   = we_f ? ln_d : {wr_data, wr_data};
  wire [7:0]  wbe  = we_f ? 8'hFF : !we_p ? 8'h00 : wr_addr[2] ? {wr_be, 4'h0} : {4'h0, wr_be};
  always_ff @(posedge clk)
    for (int b = 0; b < 8; b++)
      if (wbe[b]) ram[wa][8*b +: 8] <= wd[8*b +: 8];

  always_ff @(posedge clk) begin
    ln_req   <= 1'b0;
    st_q     <= start && !rst;
    st_tm_q  <= |tm;
    st_way_q <= r_way;
    if (rst) begin
      for (int w = 0; w < 4; w++) begin
        tag_q[w] <= 17'(w);
        val_q[w] <= 4'd0;
      end
      vict_q  <= 2'd0;
      fill_q  <= 1'b0;
      first_q <= 1'b0;
      drop_q  <= 1'b0;
      f_way_q <= 2'd0;
      f_row_q <= 2'd0;
      f_cnt_q <= 2'd0;
      ln_line <= 17'd0;
      ln_row  <= 2'd0;
    end else begin
      if (start) begin
        ln_req       <= 1'b1;
        ln_line      <= rd_addr[21:5];
        ln_row       <= rd_addr[4:3];
        f_row_q      <= rd_addr[4:3];
        f_cnt_q      <= 2'd0;
        fill_q       <= 1'b1;
        first_q      <= 1'b1;
        drop_q       <= 1'b0;
      end
      if (st_q) begin                 // (until now a read could still hit the line that goes; the first row comes later)
        tag_q[n_way] <= ln_line;
        val_q[n_way] <= 4'd0;
        f_way_q      <= n_way;
        if (!st_tm_q) vict_q <= vict_q + 2'd1;
      end
      if (ln_v) begin
        if (!drop_q) val_q[f_way_q][f_row_q] <= 1'b1;
        f_row_q <= f_row_q + 2'd1;
        f_cnt_q <= f_cnt_q + 2'd1;
        first_q <= 1'b0;
        if (f_cnt_q == 2'd3) fill_q <= 1'b0;
      end
      if (inval) begin
        for (int w = 0; w < 4; w++) val_q[w] <= 4'd0;
        drop_q <= 1'b1;             // (what is still coming in was read before)
      end
    end
  end

`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst) begin
    if (ln_v && wr_v) $fatal(1, "lfb_rbuf: a posted write while a line comes in");
    if (ln_v && (!fill_q || st_q)) $fatal(1, "lfb_rbuf: a row without a request, or too early");
    if ((tag_q[0] == tag_q[1]) || (tag_q[0] == tag_q[2]) || (tag_q[0] == tag_q[3]) || (tag_q[1] == tag_q[2]) || (tag_q[1] == tag_q[3]) || (tag_q[2] == tag_q[3])) $fatal(1, "lfb_rbuf: two lines alike");
  end
`endif
endmodule
