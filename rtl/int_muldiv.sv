// ============================================================================
// int_muldiv.sv — Pipelined DSP48E2 Integer Multiply + Fast Radix-4 Divide
// - MUL/IMUL: 3-cycle fully pipelined (1 op/cycle throughput), DSP48E2 mapped
// - DIV/IDIV: Radix-4 restoring, leading zeros of the quotient are skipped: 1 (sizes) + ceil((quotient bits + 1) / 2) cycles for all widths
// - DIV_PREP only latches the high half and never occupies the divider; DIV_R queues behind a running DIV_Q
// ============================================================================
module int_muldiv (
  input  logic                          clk,
  input  logic                          rst,
  input  logic                          flush,
  input  x86_k62_pkg::flush_rng_t flush_rng,

  // Issue interface (from Port 1)
  input  logic                          req_valid,
  input  x86_k62_pkg::uop_op_t          req_op,
  input  x86_k62_pkg::width_t           req_width,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] req_rob_idx,
  input  logic [x86_k62_pkg::PRF_BITS-1:0] req_prd,
  input  logic                          req_prd_en,
  input  logic [x86_k62_pkg::FLG_BITS-1:0] req_pflg_dst,
  input  logic                          req_writes_flags,
  input  logic [x86_k62_pkg::CF_BITS-1:0]  req_pcf_dst,
  input  logic                          req_writes_cf,
  input  logic [31:0]                   req_src1,   // operand A / dividend lo / old dst
  input  logic [31:0]                   req_src2,   // operand B / divisor
  input  logic [5:0]                    req_old_flags,
  output logic                          div_busy,    // a quotient / remainder / double shift is in progress
  output logic                          prep_busy,   // completion of the last DIV_PREP not written back yet

  // Completion output (arbitrated onto CDB Port 1)
  output x86_k62_pkg::cdb_t             wb_out
);
  import x86_k62_pkg::*;

  // --------------------------------------------------------------------------
  // Part A: 3-stage Pipelined DSP48E2 32x32 Signed/Unsigned Multiplier
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic                valid;
    uop_op_t             op;
    width_t              width;
    logic [ROB_BITS-1:0] rob_idx;
    logic [PRF_BITS-1:0] prd;
    logic                prd_en;
    logic [FLG_BITS-1:0] pflg_dst;
    logic                writes_flags;
    logic [CF_BITS-1:0]  pcf_dst;
    logic                writes_cf;
    logic [31:0]         old_dst;
    logic [5:0]          old_flags;
  } mul_meta_t;

  mul_meta_t m1, m2;
  logic signed [32:0] ma1, mb1;
  (* use_dsp = "yes" *) logic signed [65:0] mprod2;
  logic [31:0] mul_res_val;
  logic        mul_ovf;
  cdb_t mul_wb_q; // Stage 3 pure-FF output register (isolates mprod2->mul_ovf from u_be/ex0_q!)

  wire is_mul_req = req_valid && (req_op inside {UOP_IMUL, UOP_IMUL_HI, UOP_MUL_LO, UOP_MUL_HI});
  wire is_signed_m = (req_op inside {UOP_IMUL, UOP_IMUL_HI});

  logic signed [32:0] op_a_ext, op_b_ext;
  always_comb begin
    if (req_width == W8) begin
      op_a_ext = is_signed_m ? {{25{req_src1[7]}}, req_src1[7:0]} : {25'd0, req_src1[7:0]};
      op_b_ext = is_signed_m ? {{25{req_src2[7]}}, req_src2[7:0]} : {25'd0, req_src2[7:0]};
    end else if (req_width == W16) begin
      op_a_ext = is_signed_m ? {{17{req_src1[15]}}, req_src1[15:0]} : {17'd0, req_src1[15:0]};
      op_b_ext = is_signed_m ? {{17{req_src2[15]}}, req_src2[15:0]} : {17'd0, req_src2[15:0]};
    end else begin
      op_a_ext = is_signed_m ? {req_src1[31], req_src1} : {1'b0, req_src1};
      op_b_ext = is_signed_m ? {req_src2[31], req_src2} : {1'b0, req_src2};
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      m1.valid <= 1'b0;
      m2.valid <= 1'b0;
      mul_wb_q <= '0;
    end else begin
      // Stage 1: input registers (maps into DSP AREG/BREG)
      m1.valid        <= is_mul_req && !(flush && rob_fl(flush_rng, req_rob_idx));
      m1.op           <= req_op;
      m1.width        <= req_width;
      m1.rob_idx      <= req_rob_idx;
      m1.prd          <= req_prd;
      m1.prd_en       <= req_prd_en;
      m1.pflg_dst     <= req_pflg_dst;
      m1.writes_flags <= req_writes_flags;
      m1.pcf_dst      <= req_pcf_dst;
      m1.writes_cf    <= req_writes_cf;
      m1.old_dst      <= req_src1;
      m1.old_flags    <= req_old_flags;
      ma1             <= op_a_ext;
      mb1             <= op_b_ext;

      // Stage 2: multiply + output register (maps into DSP PREG)
      m2              <= m1;
      m2.valid        <= m1.valid && !(flush && rob_fl(flush_rng, m1.rob_idx));
      mprod2          <= ma1 * mb1;

      // Stage 3: pure-FF result + overflow flag register (3-cycle pipelined 1/cyc IMUL -> +1.5 ns!)
      mul_wb_q              <= '0;
      if (m2.valid && !(flush && rob_fl(flush_rng, m2.rob_idx))) begin
        mul_wb_q.valid        <= 1'b1;
        mul_wb_q.rob_idx      <= m2.rob_idx;
        mul_wb_q.prd          <= m2.prd;
        mul_wb_q.prd_en       <= m2.prd_en;
        mul_wb_q.data         <= mul_res_val;
        mul_wb_q.pflg_dst     <= m2.pflg_dst;
        mul_wb_q.writes_flags <= m2.writes_flags;
        mul_wb_q.pcf_dst      <= m2.pcf_dst;
        mul_wb_q.writes_cf    <= m2.writes_cf;
        mul_wb_q.flags        <= {mul_ovf, m2.old_flags[4:1], mul_ovf};
      end
    end
  end

  always_comb begin
    if (m2.width == W8) begin
      mul_res_val = {m2.old_dst[31:16], mprod2[15:0]};
      if (m2.op inside {UOP_IMUL, UOP_IMUL_HI})
        mul_ovf = (mprod2[15:8] != {8{mprod2[7]}});
      else
        mul_ovf = (mprod2[15:8] != 8'd0);
    end else if (m2.width == W16) begin
      if (m2.op inside {UOP_IMUL_HI, UOP_MUL_HI})
        mul_res_val = {m2.old_dst[31:16], mprod2[31:16]};
      else
        mul_res_val = {m2.old_dst[31:16], mprod2[15:0]};
      if (m2.op inside {UOP_IMUL, UOP_IMUL_HI})
        mul_ovf = (mprod2[31:16] != {16{mprod2[15]}});
      else
        mul_ovf = (mprod2[31:16] != 16'd0);
    end else begin
      if (m2.op inside {UOP_IMUL_HI, UOP_MUL_HI})
        mul_res_val = mprod2[63:32];
      else
        mul_res_val = mprod2[31:0];
      if (m2.op inside {UOP_IMUL, UOP_IMUL_HI})
        mul_ovf = (mprod2[63:32] != {32{mprod2[31]}});
      else
        mul_ovf = (mprod2[63:32] != 32'd0);
    end
  end

  // --------------------------------------------------------------------------
  // Part B: Fast Radix-4 Restoring Divider (DIV / IDIV, 16-bit & 32-bit)
  // UOP_DIV_PREP captures EDX (dividend high) in 1 cycle; then UOP_DIV_Q /
  // UOP_IDIV_Q computes both Q and R in 8 (W16) or 16 (W32) cycles and caches
  // R so the paired UOP_DIV_R / UOP_IDIV_R returns in 1 cycle!
  // --------------------------------------------------------------------------
  typedef enum logic [1:0] { D_IDLE, D_NORM, D_RUN, D_DONE } dstate_t;
  dstate_t dstate;

  function automatic logic [4:0] clz32(input logic [31:0] x);
    logic [4:0]  c;
    logic [31:0] t;
    c = 5'd0; t = x;
    if (t[31:16] == 16'd0) begin t = t << 16; c[4] = 1'b1; end
    if (t[31:24] == 8'd0)  begin t = t << 8;  c[3] = 1'b1; end
    if (t[31:28] == 4'd0)  begin t = t << 4;  c[2] = 1'b1; end
    if (t[31:30] == 2'd0)  begin t = t << 2;  c[1] = 1'b1; end
    c[0] = ~t[31];
    return c;
  endfunction

  logic [31:0] div_hi_latch;
  logic [31:0] div_rem_cache;
  logic        div_is_signed, div_neg_q, div_neg_r;
  width_t      div_w;
  logic [ROB_BITS-1:0] div_rob_idx;
  logic [PRF_BITS-1:0] div_prd;
  logic        div_prd_en;
  logic [31:0] div_old_dst;
  logic [31:0] d_divisor, d_quot, d_rem;
  logic [33:0] d_twice, d_thrice;
  logic [4:0]  d_steps;
  logic        div_big_q;                // dividend of more than 32 bits
  logic        div_ovf_q;                // #DE: divisor 0 or a quotient that does not fit

  // Response register of the divider (Q, R, SHLD/SHRD CL)
  cdb_t fast_div_wb;
  // DIV_PREP completion (ROB index only) and a DIV_R waiting for its quotient
  logic                prep_v_q, rp_v_q, rp_prd_en_q, rp_w16_q;
  logic [ROB_BITS-1:0] prep_rob_q, rp_rob_q;
  logic [PRF_BITS-1:0] rp_prd_q;
  logic [15:0]         rp_hi_q;
  wire                 fd_free = !fast_div_wb.valid || !mul_wb_q.valid;

  // Radix-4 step: shift 2 bits from d_quot[31:30] into d_rem, compare against 1x/2x/3x divisor
  logic [33:0] trial_rem, next_rem;
  logic [1:0]  q_dig;
  always_comb begin
    trial_rem = {d_rem, d_quot[31:30]};
    if (trial_rem >= d_thrice) begin
      q_dig    = 2'd3;
      next_rem = trial_rem - d_thrice;
    end else if (trial_rem >= d_twice) begin
      q_dig    = 2'd2;
      next_rem = trial_rem - d_twice;
    end else if (trial_rem >= {2'b0, d_divisor}) begin
      q_dig    = 2'd1;
      next_rem = trial_rem - {2'b0, d_divisor};
    end else begin
      q_dig    = 2'd0;
      next_rem = trial_rem;
    end
  end

  // The part of the dividend above the quotient's width is not smaller than the divisor: #DE. Looked at in D_NORM, from registers, and reported in D_DONE,
  // two clocks later than it could be: it waited for the bypass, the 64-bit negation and this compare and led to the enables of the write-back register.
  wire [31:0] div_hi_c  = (div_w == W8) ? {24'd0, d_quot[15:8]} : (div_w == W16) ? {16'd0, d_quot[31:16]} : d_rem;
  wire        div_ovf_c = (d_divisor == 32'd0) || (div_hi_c >= d_divisor);

  assign div_busy  = (dstate != D_IDLE) || fast_div_wb.valid || rp_v_q;
  // Also busy in the cycle in which a DIV_PREP arrives: the next one is selected before prep_v_q shows, and its completion would
  // overwrite prep_rob_q while the write-back port is taken (IMUL, SHLD CL, SHLD CL: the ROB entry of the first PREP never finished)
  assign prep_busy = (req_valid && (req_op == UOP_DIV_PREP)) || (prep_v_q && (mul_wb_q.valid || fast_div_wb.valid));

  always_ff @(posedge clk) begin
    if (rst) begin
      dstate       <= D_IDLE;
      div_hi_latch <= 32'd0;
      div_rem_cache<= 32'd0;
      fast_div_wb  <= '0;
      prep_v_q     <= 1'b0;
      rp_v_q       <= 1'b0;
    end else begin
      if (prep_v_q && ((!mul_wb_q.valid && !fast_div_wb.valid) || (flush && rob_fl(flush_rng, prep_rob_q))))
        prep_v_q <= 1'b0;
      if (fast_div_wb.valid && !mul_wb_q.valid)
        fast_div_wb <= '0;
      else if (fast_div_wb.valid && flush && rob_fl(flush_rng, fast_div_wb.rob_idx))
        fast_div_wb <= '0;

      // Remainder: follows its quotient on the write-back port
      if (rp_v_q && flush && rob_fl(flush_rng, rp_rob_q)) begin
        rp_v_q <= 1'b0;
      end else if (rp_v_q && (dstate == D_IDLE) && fd_free) begin
        rp_v_q              <= 1'b0;
        fast_div_wb         <= '0;
        fast_div_wb.valid   <= 1'b1;
        fast_div_wb.rob_idx <= rp_rob_q;
        fast_div_wb.prd     <= rp_prd_q;
        fast_div_wb.prd_en  <= rp_prd_en_q;
        fast_div_wb.data    <= rp_w16_q ? {rp_hi_q, div_rem_cache[15:0]} : div_rem_cache;
      end

      if (req_valid && !(flush && rob_fl(flush_rng, req_rob_idx))) begin
        if (req_op == UOP_DIV_PREP) begin
          div_hi_latch <= req_src1;
          prep_v_q     <= 1'b1;
          prep_rob_q   <= req_rob_idx;
        end else if (req_op inside {UOP_SHLD_CL, UOP_SHRD_CL}) begin
          logic [4:0]  sc;
          logic [31:0] sr, a32, b32;
          logic        scf, sof, szf, ssf, spf;
          sc  = div_hi_latch[4:0];
          a32 = (req_width == W16) ? {16'd0, req_src1[15:0]} : req_src1;
          b32 = (req_width == W16) ? {16'd0, req_src2[15:0]} : req_src2;
          sr  = a32;
          scf = req_old_flags[0];
          sof = req_old_flags[5];
          if (sc != 5'd0) begin
            if (req_op == UOP_SHLD_CL) begin
              if (req_width == W16) begin
                if (sc <= 5'd16) begin
                  sr  = {16'd0, (a32[15:0] << sc) | ((sc == 5'd16) ? b32[15:0] : (b32[15:0] >> (5'd16 - sc)))};
                  scf = a32[5'd16 - sc];
                  sof = sr[15] ^ a32[15];
                end else begin
                  logic [4:0] c2;
                  c2  = sc - 5'd16;
                  sr  = {16'd0, (b32[15:0] << c2) | (a32[15:0] >> (5'd16 - c2))};
                  scf = b32[5'd16 - c2];
                  sof = sr[15] ^ a32[15];
                end
              end else begin
                sr  = (a32 << sc) | (b32 >> (6'd32 - {1'b0, sc}));
                scf = a32[5'(6'd32 - {1'b0, sc})];
                sof = sr[31] ^ a32[31];
              end
            end else begin // UOP_SHRD_CL
              if (req_width == W16) begin
                if (sc <= 5'd16) begin
                  sr  = {16'd0, (a32[15:0] >> sc) | ((sc == 5'd16) ? b32[15:0] : (b32[15:0] << (5'd16 - sc)))};
                  scf = a32[sc - 5'd1];
                  sof = sr[15] ^ a32[15];
                end else begin
                  logic [4:0] c2;
                  c2  = sc - 5'd16;
                  sr  = {16'd0, (b32[15:0] >> c2) | (a32[15:0] << (5'd16 - c2))};
                  scf = b32[c2 - 5'd1];
                  sof = sr[15] ^ a32[15];
                end
              end else begin
                sr  = (a32 >> sc) | (b32 << (6'd32 - {1'b0, sc}));
                scf = a32[sc - 5'd1];
                sof = sr[31] ^ a32[31];
              end
            end
          end
          szf = (req_width == W16) ? (sr[15:0] == 16'd0) : (sr == 32'd0);
          ssf = (req_width == W16) ? sr[15] : sr[31];
          spf = ~^sr[7:0];
          fast_div_wb              <= '0;
          fast_div_wb.valid        <= 1'b1;
          fast_div_wb.rob_idx      <= req_rob_idx;
          fast_div_wb.prd          <= req_prd;
          fast_div_wb.prd_en       <= req_prd_en;
          fast_div_wb.data         <= (req_width == W16) ? {req_src1[31:16], sr[15:0]} : sr;
          fast_div_wb.pflg_dst     <= req_pflg_dst;
          fast_div_wb.writes_flags <= req_writes_flags;
          fast_div_wb.pcf_dst      <= req_pcf_dst;
          fast_div_wb.writes_cf    <= req_writes_cf;
          fast_div_wb.flags        <= (sc == 5'd0) ? req_old_flags : {sof, ssf, szf, 1'b0, spf, scf};
        end else if (req_op inside {UOP_DIV_R, UOP_IDIV_R}) begin
          rp_v_q      <= 1'b1;
          rp_rob_q    <= req_rob_idx;
          rp_prd_q    <= req_prd;
          rp_prd_en_q <= req_prd_en;
          rp_w16_q    <= (req_width == W16);
          rp_hi_q     <= req_src1[31:16];
        end else if (req_op inside {UOP_DIV_Q, UOP_IDIV_Q}) begin
          logic is_s;
          logic num_neg, den_neg;
          logic [63:0] num_mag;
          logic [31:0] den_mag;
          is_s = (req_op == UOP_IDIV_Q);
          if (req_width == W8) begin
            logic [15:0] n16;
            logic [7:0]  d8;
            n16      = req_src1[15:0];
            d8       = req_src2[7:0];
            num_neg  = is_s && n16[15];
            den_neg  = is_s && d8[7];
            num_mag  = {48'd0, num_neg ? (-n16) : n16};
            den_mag  = {24'd0, den_neg ? (-d8) : d8};
          end else if (req_width == W16) begin
            logic [31:0] n32;
            logic [15:0] d16;
            n32      = {div_hi_latch[15:0], req_src1[15:0]};
            d16      = req_src2[15:0];
            num_neg  = is_s && n32[31];
            den_neg  = is_s && d16[15];
            num_mag  = {32'd0, num_neg ? (-n32) : n32};
            den_mag  = {16'd0, den_neg ? (-d16) : d16};
          end else begin
            logic [63:0] n64;
            n64      = {div_hi_latch, req_src1};
            num_neg  = is_s && n64[63];
            den_neg  = is_s && req_src2[31];
            num_mag  = num_neg ? (-n64) : n64;
            den_mag  = den_neg ? (-req_src2) : req_src2;
          end
          d_rem    <= num_mag[63:32];
          d_quot   <= num_mag[31:0];
          d_steps  <= 5'd16;
          div_is_signed <= is_s;
          div_neg_q     <= num_neg ^ den_neg;
          div_neg_r     <= num_neg;
          div_w         <= req_width;
          div_rob_idx   <= req_rob_idx;
          div_prd       <= req_prd;
          div_prd_en    <= req_prd_en;
          div_old_dst   <= req_src1;
          d_divisor     <= den_mag;
          d_twice       <= {1'b0, den_mag, 1'b0};
          d_thrice      <= {1'b0, den_mag, 1'b0} + {2'b0, den_mag};
          div_big_q     <= (num_mag[63:32] != 32'd0);
          dstate        <= D_NORM;                       // skip the leading zero digits of the quotient
        end
      end

      case (dstate)
        D_NORM: begin
          div_ovf_q <= div_ovf_c;                          // (then the dividend is not smaller than the divisor: never the short way below)
          if (flush && rob_fl(flush_rng, div_rob_idx)) begin
            dstate <= D_IDLE;
          end else if (!div_big_q && (d_quot < d_divisor)) begin
            d_rem  <= d_quot;
            d_quot <= 32'd0;
            dstate <= D_DONE;
          end else begin
            // N < 2^(64 - clz(N)) and D >= 2^(31 - clz(D)): at least clz(N) - clz(D) - 1 of the 32 quotient bits are zero
            logic [5:0]  clz_n, s_bits;
            logic [4:0]  clz_h, clz_d;
            logic [3:0]  s_pairs;
            logic [63:0] sh64;
            clz_h   = clz32(div_big_q ? d_rem : d_quot);
            clz_n   = {!div_big_q, clz_h};
            clz_d   = clz32(d_divisor);
            s_bits  = clz_n + {1'b1, ~clz_d};              // - clz_d - 1: from -1 to 31, because the quotient fits and is not zero
            s_pairs = s_bits[5] ? 4'd0 : s_bits[4:1];
            sh64    = {d_rem, d_quot} << {s_pairs, 1'b0};
            d_rem   <= sh64[63:32];
            d_quot  <= sh64[31:0];
            d_steps <= 5'd16 - {1'b0, s_pairs};
            dstate  <= div_ovf_c ? D_DONE : D_RUN;
          end
        end
        D_RUN: begin
          if (flush && rob_fl(flush_rng, div_rob_idx)) begin
            dstate <= D_IDLE;
          end else begin
            d_rem   <= next_rem[31:0];
            d_quot  <= {d_quot[29:0], q_dig};
            d_steps <= d_steps - 5'd1;
            if (d_steps == 5'd1) dstate <= D_DONE;
          end
        end
        D_DONE: begin
          dstate <= D_IDLE;
          if (!(flush && rob_fl(flush_rng, div_rob_idx))) begin
            logic [31:0] q_final, r_final;
            logic        signed_ovf;
            signed_ovf = 1'b0;
            if (div_is_signed) begin
              case (div_w)
                W8:  signed_ovf = div_neg_q ? (d_quot > 32'h0000_0080) : (d_quot > 32'h0000_007F);
                W16: signed_ovf = div_neg_q ? (d_quot > 32'h0000_8000) : (d_quot > 32'h0000_7FFF);
                default: signed_ovf = div_neg_q ? (d_quot > 32'h8000_0000) : (d_quot > 32'h7FFF_FFFF);
              endcase
            end
            q_final = div_neg_q ? (-d_quot) : d_quot;
            r_final = div_neg_r ? (-d_rem)  : d_rem;
            fast_div_wb         <= '0;
            fast_div_wb.valid   <= 1'b1;
            fast_div_wb.rob_idx <= div_rob_idx;
            if (signed_ovf || div_ovf_q) begin
              fast_div_wb.exc_valid <= 1'b1;
              fast_div_wb.exc_vec   <= EXC_DE;
            end else begin
              div_rem_cache       <= r_final;
              fast_div_wb.prd     <= div_prd;
              fast_div_wb.prd_en  <= div_prd_en;
              fast_div_wb.data    <= (div_w == W8)  ? {div_old_dst[31:16], r_final[7:0], q_final[7:0]} :
                                     (div_w == W16) ? {div_old_dst[31:16], q_final[15:0]} : q_final;
            end
          end
        end
        default: ;
      endcase
    end
  end

  // Combine pure-FF MUL and DIV writebacks (1-LUT2 mux -> ZERO comb depth out of u_muldiv!)
  always_comb begin
    if (mul_wb_q.valid)
      wb_out = mul_wb_q;
    else if (fast_div_wb.valid)
      wb_out = fast_div_wb;
    else begin
      wb_out         = '0;
      wb_out.valid   = prep_v_q;
      wb_out.rob_idx = prep_rob_q;
    end
  end

endmodule
