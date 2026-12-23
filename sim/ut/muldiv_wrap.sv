// muldiv_wrap.sv - int_muldiv with plain ports for sim/ut/muldiv.cpp
module muldiv_wrap (
  input  logic        clk, rst, req_valid,
  input  logic [6:0]  req_op,
  input  logic [1:0]  req_width,
  input  logic [31:0] req_src1, req_src2,
  input  logic [5:0]  req_prd,
  output logic        div_busy, prep_busy, wb_v, wb_exc,
  output logic [5:0]  wb_rob,
  output logic [31:0] wb_data
);
  import x86_k62_pkg::*;
  cdb_t w;
  int_muldiv dut (.clk, .rst, .flush(1'b0), .flush_rng('0), .req_valid, .req_op(uop_op_t'(req_op)), .req_width(width_t'(req_width)), .req_rob_idx(ROB_BITS'(req_prd)), .req_prd(PRF_BITS'(req_prd)), .req_prd_en(1'b1),
    .req_pflg_dst('0), .req_writes_flags(1'b0), .req_pcf_dst('0), .req_writes_cf(1'b0), .req_src1, .req_src2, .req_old_flags('0), .div_busy, .prep_busy, .wb_out(w));
  assign wb_v = w.valid; assign wb_exc = w.exc_valid; assign wb_rob = 6'(w.rob_idx); assign wb_data = w.data;
  initial if (UOP_DIV_Q != 7'd32 || UOP_DIV_R != 7'd33 || UOP_IDIV_Q != 7'd34 || UOP_IDIV_R != 7'd35 || UOP_DIV_PREP != 7'd36 || W8 != 2'd0 || W16 != 2'd1 || W32 != 2'd2) $fatal(1, "muldiv.cpp: other operation numbers");
endmodule
