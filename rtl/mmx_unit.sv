// ============================================================================
// mmx_unit.sv — MMX execution (57 instructions of the Pentium MMX / Pentium II / K6)
//   mmx_simple : combinational unit for everything except multiplies: add, subtract, saturating forms, compare, logic, moves,
//                shifts, pack, unpack. One copy in each FP pipe (result register = the 1-cycle write-back path of the pipe).
//   mmx_mul    : four 16x16 DSP products, rides in the 3-cycle FMUL pipeline of FP pipe 1.
// MMX registers are the significands of the x87 registers R0..R7, so rename, bypass, FP register file, issue queues,
// FNSAVE/FRSTOR and the 64-bit load path are shared with the x87.
// ============================================================================
module mmx_simple (
  input  logic [4:0]  fn,        // {1, MXM_*} shift/pack/unpack or {0, MXA_*}
  input  logic [1:0]  w,         // element size: 0 = byte, 1 = word, 2 = dword, 3 = qword
  input  logic        use_imm,   // shift count comes from imm8
  input  logic [7:0]  imm8,
  input  logic [63:0] a,
  input  logic [63:0] b,
  input  logic [31:0] i32,       // integer register (MOVD mm, r32; pipe 0 only)
  output logic [63:0] y
);
  import x86_k62_pkg::*;

  // ---- One 73-bit adder for all element sizes: a guard bit in front of every byte kills (0,0), generates (1,1) or propagates (1,0)
  // the carry. At the start of an element it is {sub,sub} (carry-in 1 for a subtraction), inside an element it propagates.
  // The sum bit of the guard position above an element is the carry out of that element.
  wire         sub = fn[2] | fn[3];          // PSUB*, PSUBS*, PSUBUS*, PCMPEQ, PCMPGT (a - b)
  wire  [63:0] bx  = sub ? ~b : b;
  logic [72:0] ga, gb, gs;
  logic [7:0]  first;                        // byte i is the lowest byte of its element
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      first[i]        = (w == 2'd0) || ((w == 2'd1) && !i[0]) || ((w == 2'd2) && (i[1:0] == 2'd0));
      ga[9*i]         = first[i] ? sub : 1'b1;
      gb[9*i]         = first[i] ? sub : 1'b0;
      ga[9*i+1 +: 8]  = a[8*i +: 8];
      gb[9*i+1 +: 8]  = bx[8*i +: 8];
    end
    ga[72] = 1'b0; gb[72] = 1'b0;
    gs = ga + gb;
  end

  logic [7:0] am, bm, sm, co, ov, lt, beq;   // per byte: operand / sum sign, carry out, signed overflow, signed a < b, equal
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      am[i]  = a[8*i+7];
      bm[i]  = bx[8*i+7];
      sm[i]  = gs[9*i+8];
      co[i]  = gs[9*(i+1)];
      ov[i]  = (am[i] == bm[i]) && (sm[i] != am[i]);
      lt[i]  = (am[i] == bm[i]) ? am[i] : sm[i];     // bm is the inverted sign: equal means the signs of a and b differ
      beq[i] = (a[8*i +: 8] == b[8*i +: 8]);
    end
  end

  logic [63:0] y_alu;
  always_comb begin
    logic [2:0] t;                                   // top byte of the element that byte i belongs to
    logic       is_top, eq, f_en, f_msb, f_lo;
    logic [7:0] s, ar, lo;
    y_alu = 64'd0;
    for (int i = 0; i < 8; i++) begin
      t      = (w == 2'd0) ? 3'(i) : (w == 2'd1) ? {i[2:1], 1'b1} : {i[2], 2'b11};
      is_top = (t == 3'(i));
      eq     = (w == 2'd0) ? beq[i] : (w == 2'd1) ? (&beq[{i[2:1], 1'b0} +: 2]) : (&beq[{i[2], 2'b00} +: 4]);
      s      = gs[9*i+1 +: 8];
      case (fn[3:0])
        MXA_ADDS, MXA_SUBS: begin f_en = ov[t];  f_msb = is_top ? am[t] : !am[t]; f_lo = !am[t]; end  // 7F.. / 80..
        MXA_ADDUS:          begin f_en = co[t];  f_msb = 1'b1;  f_lo = 1'b1;  end
        MXA_SUBUS:          begin f_en = !co[t]; f_msb = 1'b0;  f_lo = 1'b0;  end
        MXA_CMPEQ:          begin f_en = 1'b1;   f_msb = eq;    f_lo = eq;    end
        MXA_CMPGT:          begin f_en = 1'b1;   f_msb = lt[t]; f_lo = lt[t]; end                     // operands swapped by the decoder
        MXA_ZERO:           begin f_en = 1'b1;   f_msb = 1'b0;  f_lo = 1'b0;  end
        MXA_ONES:           begin f_en = 1'b1;   f_msb = 1'b1;  f_lo = 1'b1;  end
        default:            begin f_en = 1'b0;   f_msb = 1'b0;  f_lo = 1'b0;  end
      endcase
      ar = f_en ? {f_msb, {7{f_lo}}} : s;
      case (fn[2:0])
        MXA_AND[2:0]:  lo = a[8*i +: 8] & b[8*i +: 8];
        MXA_ANDN[2:0]: lo = ~a[8*i +: 8] & b[8*i +: 8];
        MXA_OR[2:0]:   lo = a[8*i +: 8] | b[8*i +: 8];
        MXA_XOR[2:0]:  lo = a[8*i +: 8] ^ b[8*i +: 8];
        MXA_MOV[2:0]:  lo = b[8*i +: 8];
        default:       lo = (i < 4) ? i32[8*(i & 3) +: 8] : 8'd0;   // MXA_MOVD
      endcase
      y_alu[8*i +: 8] = (fn[3:0] >= MXA_AND) ? lo : ar;
    end
  end

  // ---- shifts: one 64-bit rotator for both directions; bits that crossed an element boundary are replaced by 0 or the sign.
  // A count of at least the element size clears every "keep" bit of a word or dword by itself, so only counts above 63 need a check.
  wire         left = (fn[1:0] == MXM_SLL[1:0]);
  wire         arit = (fn[1:0] == MXM_SRA[1:0]);
  wire  [5:0]  n    = use_imm ? imm8[5:0] : b[5:0];
  wire         big  = use_imm ? (|imm8[7:6]) : (|b[63:6]);
  wire  [5:0]  rot  = left ? (6'd0 - n) : n;
  logic [63:0] r1, r2, ge, sh;
  always_comb begin
    logic keep, sgn;
    for (int j = 0; j < 64; j++) r1[j] = a[6'(j + {rot[5:4], 4'd0})];
    for (int j = 0; j < 64; j++) r2[j] = r1[6'(j + {2'd0, rot[3:2], 2'd0})];
    for (int j = 0; j < 64; j++) ge[j] = (6'(j) >= n);
    for (int j = 0; j < 64; j++) begin
      case (w)
        2'd1:    begin keep = left ? ge[j & 15] : ge[15 - (j & 15)]; sgn = a[j | 15]; end
        2'd2:    begin keep = left ? ge[j & 31] : ge[31 - (j & 31)]; sgn = a[j | 31]; end
        default: begin keep = left ? ge[j]      : ge[63 - j];        sgn = a[63];     end
      endcase
      sh[j] = (keep && !big) ? r2[6'(j + {4'd0, rot[1:0]})] : (arit && sgn);
    end
  end

  // ---- pack / unpack ----
  wire [127:0] x = {b, a};
  logic [63:0] pk, un;
  always_comb begin
    logic [15:0] v;
    logic [31:0] d;
    pk = 64'd0; v = 16'd0; d = 32'd0;
    if (fn[1:0] == MXM_PKSSDW[1:0]) begin
      for (int k = 0; k < 4; k++) begin
        d = x[32*k +: 32];
        pk[16*k +: 16] = ((&d[31:15]) || !(|d[31:15])) ? d[15:0] : {d[31], {15{!d[31]}}};
      end
    end else begin
      for (int k = 0; k < 8; k++) begin
        v = x[16*k +: 16];
        if (fn[1:0] == MXM_PKUSWB[1:0]) pk[8*k +: 8] = v[15] ? 8'h00 : (|v[14:8]) ? 8'hFF : v[7:0];
        else                            pk[8*k +: 8] = ((&v[15:7]) || !(|v[15:7])) ? v[7:0] : {v[15], {7{!v[15]}}};
      end
    end
  end
  wire [31:0] ua = fn[0] ? a[63:32] : a[31:0];       // MXM_UNPH / MXM_UNPL
  wire [31:0] ub = fn[0] ? b[63:32] : b[31:0];
  assign un = (w == 2'd0) ? {ub[31:24], ua[31:24], ub[23:16], ua[23:16], ub[15:8], ua[15:8], ub[7:0], ua[7:0]} :
              (w == 2'd1) ? {ub[31:16], ua[31:16], ub[15:0], ua[15:0]} : {ub, ua};

  assign y = !fn[4] ? y_alu : !fn[3] ? sh : fn[2] ? un : pk;
endmodule

module mmx_mul (
  input  logic        clk,
  input  logic [1:0]  fn,        // stage 1: MXM_MULL / MXM_MULH / MXM_MADD
  input  logic [63:0] a,         // operands after the bypass
  input  logic [63:0] b,
  output logic [63:0] y          // stage 2, combinational from the product registers
);
  import x86_k62_pkg::*;
  (* use_dsp = "yes" *) logic signed [31:0] p0, p1, p2, p3;
  logic [1:0] fn_q;
  always_ff @(posedge clk) begin
    p0   <= $signed(a[15:0])  * $signed(b[15:0]);
    p1   <= $signed(a[31:16]) * $signed(b[31:16]);
    p2   <= $signed(a[47:32]) * $signed(b[47:32]);
    p3   <= $signed(a[63:48]) * $signed(b[63:48]);
    fn_q <= fn;
  end
  assign y = (fn_q == MXM_MULL[1:0]) ? {p3[15:0],  p2[15:0],  p1[15:0],  p0[15:0]} :
             (fn_q == MXM_MULH[1:0]) ? {p3[31:16], p2[31:16], p1[31:16], p0[31:16]} : {p2 + p3, p0 + p1};
endmodule
