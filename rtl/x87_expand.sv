// ============================================================================
// x87_expand.sv — Ultra-Fast 1-Cycle Normal FP Fast-Path + Single Shared Slow-Path
// - Fast Path (1 cycle, 1-LUT algebraic bias transform, ZERO 52b OR / ZERO /R):
//   normal fp32 & fp64:
//     fp64: e + 15360 (0x3C00) == {e[10], {4{~e[10]}}, e[9:0]}
//     fp32: e + 16256 (0x3F80) == {e[7],  {7{~e[7]}},  e[6:0]}
// - Slow Path (2 cycles, 1 shared negator + 1 shared clz64 + 1 shared shifter):
//   zero, Inf, NaN, subnormal fp32/fp64, and int16/int32/int64!
// - Pure-FF `busy` backpressures LSU S0 only during rare slow-path ops.
// ============================================================================
module x87_expand (
  input  logic        clk,
  input  logic        rst,
  input  logic        flush,
  input  x86_k62_pkg::flush_rng_t flush_rng,
  input  logic        in_valid,
  input  logic        in_aligned0, // 1 when aligned single-beat -> fast path bypasses 96->64 shifter!
  input  logic [2:0]  in_fmt,      // 0=fp32, 1=fp64, 2=int32, 3=int16, 4=int64, 5=MMX raw 64, 6=MMX raw 32 (zero-extended)
  input  logic [63:0] in_fast_data,// pre-shift s1_merged64 (zero s1_final_raw / s1_byte_off delay!)
  input  logic [63:0] in_data,     // full shifted s1_extracted64 (for rare unaligned / int / subnorm)
  input  logic [x86_k62_pkg::ROB_BITS-1:0]  in_rob,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0] in_fprd,
  output logic        busy,      // pure FF: 1 while slow path occupied
  output logic        out_valid,
  output logic [79:0] out_ext80,
  output logic [x86_k62_pkg::ROB_BITS-1:0]  out_rob,
  output logic [x86_k62_pkg::FPRF_BITS-1:0] out_fprd
);
  import x86_k62_pkg::*;

  function automatic logic [5:0] clz64(input logic [63:0] x);
    logic [5:0] c;
    logic [63:0] t;
    c = 6'd0;
    t = x;
    if (t[63:32] == 32'd0) begin t = t << 32; c[5] = 1'b1; end
    if (t[63:48] == 16'd0) begin t = t << 16; c[4] = 1'b1; end
    if (t[63:56] == 8'd0)  begin t = t << 8;  c[3] = 1'b1; end
    if (t[63:60] == 4'd0)  begin t = t << 4;  c[2] = 1'b1; end
    if (t[63:62] == 2'd0)  begin t = t << 2;  c[1] = 1'b1; end
    c[0] = ~t[63];
    return c;
  endfunction

  // --------------------------------------------------------------------------
  // 1. 1-LUT Combinational Fast Path (aligned normal fp32/fp64 -> bypasses 96->64 shifter!)
  // --------------------------------------------------------------------------
  wire [10:0] e64_in     = in_fast_data[62:52];
  wire [7:0]  e32_in     = in_fast_data[30:23];
  wire        is_norm64  = (in_fmt == 3'd1) && (e64_in != 11'd0) && (e64_in != 11'h7FF);
  wire        is_norm32  = (in_fmt == 3'd0) && (e32_in != 8'd0)  && (e32_in != 8'hFF);
  wire        is_raw     = in_fmt[2] && (in_fmt[1:0] != 2'd0);
  wire        in_is_fast = in_aligned0 && (is_norm64 || is_norm32 || is_raw);
  wire [79:0] fast_ext80 = is_raw ? {16'hFFFF, in_fast_data[63:32] & {32{in_fmt[0]}}, in_fast_data[31:0]} : (in_fmt == 3'd1)
                           ? {in_fast_data[63], e64_in[10], {4{~e64_in[10]}}, e64_in[9:0], 1'b1, in_fast_data[51:0], 11'd0}
                           : {in_fast_data[31], e32_in[7],  {7{~e32_in[7]}},  e32_in[6:0], 1'b1, in_fast_data[22:0], 40'd0};

  wire in_ok    = in_valid && !(flush && rob_fl(flush_rng, in_rob));
  wire fast_go  = in_ok && in_is_fast;
  wire slow_go  = in_ok && !in_is_fast;

  // --------------------------------------------------------------------------
  // 2. 2-Stage Pipelined Slow Path (C10: Stage s0 decodes+negates; Stage s1 runs clz64+shl64!)
  // --------------------------------------------------------------------------
  logic                 s0_v, s1_v;
  logic [2:0]           s0_fmt;
  logic [63:0]          s0_data;
  logic [ROB_BITS-1:0]  s0_rob, s1_rob;
  logic [FPRF_BITS-1:0] s0_fprd, s1_fprd;

  // Stage s0 outputs latched into s1 (cuts 64-bit CARRY8 negator off clz64+shl64 -> +1.5 ns!)
  logic                 s1_sgn_q, s1_spec_v_q;
  logic [14:0]          s1_base_exp_q;
  logic [63:0]          s1_mag_q;
  logic [79:0]          s1_spec_res_q;

  logic                 s0_sgn_c, s0_spec_v_c;
  logic [14:0]          s0_base_exp_c;
  logic [63:0]          s0_mag_c;
  logic [79:0]          s0_spec_res_c;

  always_comb begin
    logic        sgn, is_inf_nan, frac_nz;
    logic [63:0] raw_in, mag64;
    logic [14:0] base_exp;
    sgn        = 1'b0;
    is_inf_nan = 1'b0;
    frac_nz    = 1'b0;
    raw_in     = 64'd0;
    base_exp   = 15'd0;
    case (s0_fmt)
      3'd0: begin // zero, Inf, NaN, or subnormal fp32
        sgn        = s0_data[31];
        is_inf_nan = (s0_data[30:23] == 8'hFF);
        frac_nz    = (s0_data[22:0] != 23'd0);
        raw_in     = {1'b0, s0_data[22:0], 40'd0};
        base_exp   = 15'd16257;
      end
      3'd1: begin // zero, Inf, NaN, or subnormal fp64
        sgn        = s0_data[63];
        is_inf_nan = (s0_data[62:52] == 11'h7FF);
        frac_nz    = (s0_data[51:0] != 52'd0);
        raw_in     = {1'b0, s0_data[51:0], 11'd0};
        base_exp   = 15'd15361;
      end
      3'd2: begin // signed int32
        sgn      = s0_data[31];
        raw_in   = {{32{s0_data[31]}}, s0_data[31:0]};
        base_exp = 15'd16446;
      end
      3'd4: begin // signed int64
        sgn      = s0_data[63];
        raw_in   = s0_data;
        base_exp = 15'd16446;
      end
      default: begin // signed int16
        sgn      = s0_data[15];
        raw_in   = {{48{s0_data[15]}}, s0_data[15:0]};
        base_exp = 15'd16446;
      end
    endcase

    mag64         = ((s0_fmt >= 3'd2) && sgn) ? (-raw_in) : raw_in;
    s0_sgn_c      = sgn;
    s0_base_exp_c = base_exp;
    s0_mag_c      = mag64;
    s0_spec_v_c   = 1'b0;
    s0_spec_res_c = 80'd0;
    if (s0_fmt[2] && (s0_fmt[1:0] != 2'd0)) begin // MMX raw 64 / 32 bits
      s0_spec_v_c   = 1'b1;
      s0_spec_res_c = {16'hFFFF, s0_data[63:32] & {32{s0_fmt[0]}}, s0_data[31:0]};
    end else if ((s0_fmt == 3'd1) && (s0_data[62:52] != 11'd0) && (s0_data[62:52] != 11'h7FF)) begin
      s0_spec_v_c   = 1'b1;
      s0_spec_res_c = {s0_data[63], s0_data[62], {4{~s0_data[62]}}, s0_data[61:52], 1'b1, s0_data[51:0], 11'd0};
    end else if ((s0_fmt == 3'd0) && (s0_data[30:23] != 8'd0) && (s0_data[30:23] != 8'hFF)) begin
      s0_spec_v_c   = 1'b1;
      s0_spec_res_c = {s0_data[31], s0_data[30], {7{~s0_data[30]}}, s0_data[29:23], 1'b1, s0_data[22:0], 40'd0};
    end else if (is_inf_nan) begin
      s0_spec_v_c   = 1'b1;
      if (s0_fmt == 3'd1)
        s0_spec_res_c = {sgn, 15'h7FFF, 1'b1, (frac_nz ? (s0_data[51] | 1'b1) : 1'b0), s0_data[50:0], 11'd0};
      else
        s0_spec_res_c = {sgn, 15'h7FFF, 1'b1, (frac_nz ? (s0_data[22] | 1'b1) : 1'b0), s0_data[21:0], 40'd0};
    end else if (mag64 == 64'd0) begin
      s0_spec_v_c   = 1'b1;
      s0_spec_res_c = {(s0_fmt <= 3'd1) ? sgn : 1'b0, 79'd0};
    end
  end

  // Stage s1: pure FF s1_mag_q -> clz64 + shl64 -> out_ext80_q!
  logic [79:0] s1_res_c;
  always_comb begin
    logic [5:0]  lz;
    logic [63:0] norm_m;
    lz       = clz64(s1_mag_q);
    norm_m   = s1_mag_q << lz;
    s1_res_c = s1_spec_v_q ? s1_spec_res_q : {s1_sgn_q, s1_base_exp_q - {9'd0, lz}, norm_m};
  end

  // Pure-FF output registers (ZERO synchronous reset on out_ext80_q -> kills /R path!)
  logic                 out_v_q;
  logic [79:0]          out_ext80_q;
  logic [ROB_BITS-1:0]  out_rob_q;
  logic [FPRF_BITS-1:0] out_fprd_q;

  assign busy      = s0_v || s1_v;
  assign out_valid = out_v_q;
  assign out_ext80 = out_ext80_q;
  assign out_rob   = out_rob_q;
  assign out_fprd  = out_fprd_q;

  always_ff @(posedge clk) begin
    if (rst) begin
      s0_v    <= 1'b0;
      s1_v    <= 1'b0;
      out_v_q <= 1'b0;
    end else begin
      logic s0_alive, s1_alive;
      s0_alive = s0_v && !(flush && rob_fl(flush_rng, s0_rob));
      s1_alive = s1_v && !(flush && rob_fl(flush_rng, s1_rob));

      // Pure-FF s1_alive priority + 0-CE unconditional s0_*/s1_* capture!
      out_v_q       <= s1_alive || fast_go;
      out_ext80_q   <= s1_alive ? s1_res_c : fast_ext80;
      out_rob_q     <= s1_alive ? s1_rob   : in_rob;
      out_fprd_q    <= s1_alive ? s1_fprd  : in_fprd;

      s1_v          <= s0_alive;
      s1_sgn_q      <= s0_sgn_c;
      s1_base_exp_q <= s0_base_exp_c;
      s1_mag_q      <= s0_mag_c;
      s1_spec_v_q   <= s0_spec_v_c;
      s1_spec_res_q <= s0_spec_res_c;
      s1_rob        <= s0_rob;
      s1_fprd       <= s0_fprd;

      s0_v          <= s1_alive ? in_ok : slow_go;
      s0_fmt        <= in_fmt;
      s0_data       <= in_data;
      s0_rob        <= in_rob;
      s0_fprd       <= in_fprd;
    end
  end

endmodule
