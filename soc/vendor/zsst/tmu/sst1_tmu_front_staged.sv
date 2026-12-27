// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// Thirteen-stage, initiation-interval-one TREX perspective/LOD front end.
// zSST also has a combinational version, sst1_tmu_front (not in this repository);
// this implementation places registers around square/normalize, reciprocal/log,
// perspective multiply, and final shift/clamp boundaries.
//
// Two LODs: MAME's (the S/W, T/W gradients of the triangle, plus log2 W
// per pixel) and, with exact_lod, the texel gradient itself: d(S/W)/dx -
// S * d(1/W)/dx = (1/W) * dS/dx, per pixel from the perspective-corrected
// S and T. They differ when S and T are far from the texture's origin
// (Unreal's large surfaces: S near 2000 texels made the ground three or
// more levels too coarse). The LATENCY clocks are the same either way.
// The exact LOD is cheap rather than precise: S and T as X.2 (18 bits),
// the W gradients clamped to 27 bits (one DSP a product; out of range:
// MAME's LOD for that pixel), and a gradient's length as max + 3/8 min
// (within 0.1 of a level), one carry chain a stage.
//
// (ku5p-x86) Area: what belongs to the triangle (modes, gradients) is not carried along, it stays at the inputs until eight clocks after its last pixel; the LOD
// of its gradients is made once, in ten clocks, and the first pixel needs it twelve clocks after its start (at the earliest a clock after the change). The pipeline runs freely, only 'done'
// says which clocks count. Tables and the way past the exact LOD are in block RAM, sums behind products in the DSP blocks.
module sst1_tmu_front_staged (
    input  logic               clk,
    input  logic               reset_n,
    input  logic               exact_lod,
    input  logic               start,
    input  logic [9:0]         pixel_x,
    input  logic [9:0]         pixel_y,
    input  logic signed [63:0] s_over_w,
    input  logic signed [63:0] t_over_w,
    input  logic signed [63:0] one_over_w,
    // of the triangle
    input  logic signed [31:0] dsdx,
    input  logic signed [31:0] dtdx,
    input  logic signed [31:0] dsdy,
    input  logic signed [31:0] dtdy,
    input  logic signed [63:0] dwdx,
    input  logic signed [63:0] dwdy,
    input  logic [31:0]        texture_mode,
    input  logic [31:0]        tlod,

    output logic               busy,
    output logic               done,
    output logic signed [17:0] tex_s,
    output logic signed [17:0] tex_t,
    output logic [11:0]        lod,
    output logic [3:0]         lod_level,
    output logic               magnification,
    output logic               clamp_to_zero
);
    import sst1_tmu_tables_pkg::*;

    localparam integer LATENCY = 13;

    logic [LATENCY-1:0] valid_pipe;
    assign busy = |valid_pipe;
    assign done = valid_pipe[LATENCY-1];
    always_ff @(posedge clk)
        if (!reset_n)
            valid_pipe <= '0;
        else
            valid_pipe <= {valid_pipe[LATENCY-2:0], start};

    wire perspective = texture_mode[0];

    // ---- functions ----
    // Place of the leading one (0 for zero) and the 16 bits behind it, in
    // three steps of a 4:1 selection each
    function automatic logic [21:0] leading64(input logic [63:0] value);
        logic [5:0] place;
        logic [31:0] a;
        logic [19:0] b;
        logic [16:0] c;
        begin
            place[5:4] = |value[63:48] ? 2'd3 : |value[47:32] ? 2'd2 : |value[31:16] ? 2'd1 : 2'd0;
            case (place[5:4])
                2'd3: a = value[63:32];
                2'd2: a = value[47:16];
                2'd1: a = value[31:0];
                default: a = {value[15:0], 16'd0};
            endcase
            place[3:2] = |a[31:28] ? 2'd3 : |a[27:24] ? 2'd2 : |a[23:20] ? 2'd1 : 2'd0;
            case (place[3:2])
                2'd3: b = a[31:12];
                2'd2: b = a[27:8];
                2'd1: b = a[23:4];
                default: b = a[19:0];
            endcase
            place[1:0] = b[19] ? 2'd3 : b[18] ? 2'd2 : b[17] ? 2'd1 : 2'd0;
            case (place[1:0])
                2'd3: c = b[19:3];
                2'd2: c = b[18:2];
                2'd1: c = b[17:1];
                default: c = b[16:0];
            endcase
            return {place, c[15:0]};
        end
    endfunction

    // The same for 32 bits, and the 8 bits behind the leading one
    function automatic logic [12:0] leading32(input logic [31:0] value);
        logic [4:0] place;
        logic [15:0] a;
        logic [9:0] b;
        begin
            place[4:3] = |value[31:24] ? 2'd3 : |value[23:16] ? 2'd2 : |value[15:8] ? 2'd1 : 2'd0;
            case (place[4:3])
                2'd3: a = value[31:16];
                2'd2: a = value[23:8];
                2'd1: a = value[15:0];
                default: a = {value[7:0], 8'd0};
            endcase
            place[2:1] = |a[15:14] ? 2'd3 : |a[13:12] ? 2'd2 : |a[11:10] ? 2'd1 : 2'd0;
            case (place[2:1])
                2'd3: b = a[15:6];
                2'd2: b = a[13:4];
                2'd1: b = a[11:2];
                default: b = a[9:0];
            endcase
            place[0] = b[9];
            return {place, b[9] ? b[8:1] : b[7:0]};
        end
    endfunction

    // product >>> amount, rounded: floor(product / 2^amount + 1/2) is the
    // shifted value plus the last bit that was shifted out. 20 bits, and
    // whether they are all of it.
    function automatic logic [20:0] shift_and_round(input logic signed [80:0] product,
                                                     input logic [5:0] amount,
                                                     input logic round);
        logic sign;
        logic [84:0] wide;
        logic [36:0] a;
        logic [24:0] b;
        logic [21:0] c;
        logic [2:0] above_a, above_b;                // groups of bits above the selection that are only sign
        logic fits;
        logic signed [21:0] rounded;
        begin
            sign = product[80];
            wide = {{3{sign}}, product, 1'b0};
            above_a = {wide[81:69] == {13{sign}}, wide[68:53] == {16{sign}}, wide[52:37] == {16{sign}}};
            case (amount[5:4])
                2'd0: begin a = wide[36:0];  fits = &above_a; end
                2'd1: begin a = wide[52:16]; fits = &above_a[2:1]; end
                2'd2: begin a = wide[68:32]; fits = above_a[2]; end
                default: begin a = wide[84:48]; fits = 1'b1; end
            endcase
            above_b = {a[36:33] == {4{sign}}, a[32:29] == {4{sign}}, a[28:25] == {4{sign}}};
            case (amount[3:2])
                2'd0: begin b = a[24:0];  fits = fits && &above_b; end
                2'd1: begin b = a[28:4];  fits = fits && &above_b[2:1]; end
                2'd2: begin b = a[32:8];  fits = fits && above_b[2]; end
                default: b = a[36:12];
            endcase
            case (amount[1:0])
                2'd0: begin c = b[21:0]; fits = fits && b[24:21] == {4{sign}}; end
                2'd1: begin c = b[22:1]; fits = fits && b[24:22] == {3{sign}}; end
                2'd2: begin c = b[23:2]; fits = fits && b[24:23] == {2{sign}}; end
                default: begin c = b[24:3]; fits = fits && b[24] == sign; end
            endcase
            rounded = $signed({c[21], c[21:1]}) + $signed({21'd0, c[0] && round});
            return {fits && (rounded[21:19] == 3'b000 || rounded[21:19] == 3'b111), rounded[19:0]};
        end
    endfunction

    // ---- tables ----
    // For an index of 8 bits: 1/x (1.16), how much it falls to the next entry, log2 (0.8)
    (* rom_style = "block" *) logic [32:0] reciprocal_rom [0:255];
    (* rom_style = "block" *) logic [7:0] log_rom [0:255];
    initial
        for (int i = 0; i < 256; i++) begin
            reciprocal_rom[i] = {sst1_reciprocal_entry(9'(i)), 8'(sst1_reciprocal_entry(9'(i)) - sst1_reciprocal_entry(9'(i + 1))), sst1_log_fraction(8'(i))};
            log_rom[i] = sst1_log_fraction(8'(i));
        end

    // ---- of the triangle: the LOD of its gradients (MAME) ----
    // The sum of two squares of 32 bits: three sums of 17 bits distance, one
    // DSP block after the other (its inputs do not change while it is made)
    logic [63:0] square_sum [2];                     // of the X and of the Y gradient, 28.36
    for (genvar axis = 0; axis < 2; axis++) begin : gradient
        wire signed [31:0] g = axis == 0 ? dsdx : dsdy;
        wire signed [31:0] h = axis == 0 ? dtdx : dtdy;
        wire signed [17:0] g_low = {1'b0, g[16:0]}, h_low = {1'b0, h[16:0]};
        wire signed [15:0] g_high = {g[31], g[31:17]}, h_high = {h[31], h[31:17]};
        logic signed [47:0] low0, low1, middle0, middle1, high0, high1;
        always_ff @(posedge clk) begin
            low0 <= g_low * g_low;
            low1 <= low0 + h_low * h_low;
            middle0 <= (low1 >>> 17) + $signed({g_high, 1'b0}) * g_low;
            middle1 <= middle0 + $signed({h_high, 1'b0}) * h_low;
            high0 <= (middle1 >>> 17) + g_high * g_high;
            high1 <= high0 + h_high * h_high;
        end
        assign square_sum[axis] = {high1[29:0], middle1[16:0], low1[16:0]};
    end

    // log2 of the length: half the log of the square (14.18 squared: 36
    // fraction bits), in 8.8. One after the other; the larger counts.
    logic axis_now;
    logic [1:0] axis_seen;
    logic [5:0] base_place;
    logic base_nonzero;
    logic [7:0] base_log;
    logic [21:0] base_leading;
    logic [14:0] axis_log [2];
    logic [14:0] larger_log;
    logic signed [15:0] biased_base_lod;             // with tLOD's bias
    wire signed [15:0] lod_bias = 16'($signed(tlod[17:12])) <<< 6;
    wire [63:0] square_now = square_sum[axis_now];
    assign base_leading = leading64(square_now);
    assign larger_log = axis_log[0] > axis_log[1] ? axis_log[0] : axis_log[1];
    always_ff @(posedge clk) begin
        if (!reset_n)
            axis_now <= 1'b0;
        else
            axis_now <= !axis_now;
        axis_seen <= {axis_seen[0], axis_now};
        base_place <= base_leading[21:16];
        base_nonzero <= |square_now;
        base_log <= log_rom[base_leading[15:8]];
        axis_log[axis_seen[0]] <= {base_nonzero, base_nonzero ? {base_place, base_log} : 14'd0};
        biased_base_lod <= lod_bias + (larger_log[14] ? ($signed({2'd0, larger_log[13:0]}) - 16'sd9216) >>> 1 : 16'sd0);
    end
    wire gradient_fits = dwdx[39:26] == {14{dwdx[26]}} && dwdy[39:26] == {14{dwdy[26]}};

    // ---- 0: 1/W as 1.x * 2^msb ----
    logic signed [63:0] p0_s, p0_t;
    logic [1:0] p0_lod_dither;
    logic p0_q_negative, p0_q_zero;
    logic [5:0] p0_q_msb;
    logic [7:0] p0_fraction;
    logic [32:0] p0_entry;
    wire [63:0] input_magnitude = (one_over_w ^ {64{one_over_w[63]}}) + 64'(one_over_w[63]);
    wire [21:0] input_leading = leading64(input_magnitude);
    always_ff @(posedge clk) begin
        p0_s <= s_over_w;
        p0_t <= t_over_w;
        p0_lod_dither <= {pixel_x[0] ^ pixel_y[0], pixel_y[0]};
        p0_q_negative <= one_over_w[63];
        p0_q_zero <= one_over_w == 0;
        p0_q_msb <= input_leading[21:16];
        p0_fraction <= input_leading[7:0];
        p0_entry <= reciprocal_rom[input_leading[15:8]];
        if (!perspective) begin                      // 1/W = 1 (2.30): S and T pass with a shift by 14
            p0_q_msb <= 6'd30;
            p0_fraction <= '0;
            p0_entry <= {17'h10000, 16'd0};
        end
    end

    // ---- 1: W, interpolated between two entries; -log2(1/W), 1/W being 2.30 ----
    logic signed [63:0] p1_s, p1_t;
    logic [1:0] p1_lod_dither;
    logic p1_q_negative, p1_q_zero;
    logic [5:0] p1_q_msb;
    logic signed [27:0] p1_reciprocal;               // (entry - floor(step * fraction / 256)) in bits 24:8
    logic signed [15:0] p1_perspective_lod;
    always_ff @(posedge clk) begin
        p1_s <= p0_s;
        p1_t <= p0_t;
        p1_lod_dither <= p0_lod_dither;
        p1_q_negative <= p0_q_negative;
        p1_q_zero <= p0_q_zero;
        p1_q_msb <= p0_q_msb;
        p1_reciprocal <= $signed({3'd0, p0_entry[32:16], 8'hff}) -
                         $signed({1'b0, p0_entry[15:8]}) * $signed({1'b0, p0_fraction});
        p1_perspective_lod <= $signed({2'b00, 6'd30, 8'd0}) - $signed({2'b00, p0_q_msb, p0_entry[7:0]});
        if (!perspective || p0_q_negative || p0_q_zero)
            p1_perspective_lod <= 16'sd0;
    end

    // ---- 2: the products ----
    logic [1:0] p2_lod_dither;
    logic p2_q_negative, p2_q_zero;
    logic [5:0] p2_q_msb;
    logic signed [80:0] p2_product_s, p2_product_t;
    logic signed [15:0] p2_perspective_lod;
    wire signed [17:0] p1_w = {1'b0, p1_reciprocal[24:8]};
    always_ff @(posedge clk) begin
        p2_product_s <= p1_s * p1_w;
        p2_product_t <= p1_t * p1_w;
        p2_lod_dither <= p1_lod_dither;
        p2_q_negative <= p1_q_negative;
        p2_q_zero <= p1_q_zero;
        p2_q_msb <= p1_q_msb;
        p2_perspective_lod <= p1_perspective_lod;
    end

    // ---- 3: the coordinates: S, T (X.4); bits 19:2 are the X.2 of the exact LOD ----
    typedef struct packed {
        logic [1:0] lod_dither;
        logic clamp_to_zero;
        logic exact;                                 // use the exact LOD
        logic signed [15:0] perspective_lod;
        logic signed [17:0] tex_s, tex_t;
    } carry_t;
    logic signed [19:0] s3_s, s3_t;
    logic [1:0] s3_lod_dither;
    logic s3_clamp_to_zero, s3_exact;
    logic signed [15:0] s3_perspective_lod;
    wire [20:0] p2_rounded_s = shift_and_round(p2_product_s, p2_q_msb, perspective);
    wire [20:0] p2_rounded_t = shift_and_round(p2_product_t, p2_q_msb, perspective);
    always_ff @(posedge clk) begin
        s3_lod_dither <= p2_lod_dither;
        s3_perspective_lod <= p2_perspective_lod;
        s3_clamp_to_zero <= texture_mode[3] && p2_q_negative;
        s3_exact <= exact_lod && perspective && !p2_q_negative && !p2_q_zero &&
                    p2_rounded_s[20] && p2_rounded_t[20] && gradient_fits;
        s3_s <= p2_rounded_s[19:0];
        s3_t <= p2_rounded_t[19:0];
        if ((texture_mode[3] && p2_q_negative) || (perspective && p2_q_zero)) begin
            s3_s <= '0;
            s3_t <= '0;
        end
    end

    // The way past the exact LOD: eight clocks, in a ring of block RAM
    carry_t s3_carry, s11;
    (* ram_style = "block" *) logic [$bits(carry_t)-1:0] carry_ring [0:7];
    logic [2:0] ring_place;
    assign s3_carry = '{s3_lod_dither, s3_clamp_to_zero, s3_exact, s3_perspective_lod, s3_s[17:0], s3_t[17:0]};
    always_ff @(posedge clk) begin
        if (!reset_n)
            ring_place <= '0;
        else
            ring_place <= ring_place + 1'b1;
        carry_ring[ring_place] <= s3_carry;
        s11 <= carry_ring[ring_place + 3'd1];
    end

    // ---- 4, 5: the corrected gradients: d(S/W) - S * d(1/W), S X.2 and 1/W 2.30 -> 14.18 (>> 14) ----
    // g - floor(p / 2^14) = floor((g * 2^14 + 2^14 - 1 - p) / 2^14)
    logic signed [44:0] s4_prod [4];                 // S*dwdx T*dwdx S*dwdy T*dwdy
    logic signed [47:0] s5_g [4];
    logic [30:0] s6_abs [4];
    for (genvar j = 0; j < 4; j++) begin : corrected
        wire signed [31:0] g = j == 0 ? dsdx : j == 1 ? dtdx : j == 2 ? dsdy : dtdy;
        wire signed [26:0] dw = j < 2 ? dwdx[26:0] : dwdy[26:0];
        wire signed [17:0] coordinate = j % 2 == 0 ? s3_s[19:2] : s3_t[19:2];
        wire signed [33:0] value = s5_g[j][47:14];
        wire signed [33:0] magnitude = (value ^ {34{value[33]}}) + 34'(value[33]);
        always_ff @(posedge clk) begin
            s4_prod[j] <= coordinate * dw;
            s5_g[j] <= $signed({{2{g[31]}}, g, 14'h3fff}) - s4_prod[j];
            // 6: their magnitudes, at most 2^31 - 1
            s6_abs[j] <= magnitude[30:0];
            if (magnitude[33:31] != 0)
                s6_abs[j] <= '1;
        end
    end

    // ---- 7, 8, 9: the larger and smaller component in X and in Y; the lengths, max + 3/8 min; the longer ----
    logic [30:0] s7_max [2], s7_min [2];
    logic [31:0] s8_len [2];
    logic [31:0] s9_len;
    always_ff @(posedge clk) begin
        for (int j = 0; j < 2; j++) begin
            s7_max[j] <= s6_abs[2*j] > s6_abs[2*j+1] ? s6_abs[2*j] : s6_abs[2*j+1];
            s7_min[j] <= s6_abs[2*j] > s6_abs[2*j+1] ? s6_abs[2*j+1] : s6_abs[2*j];
            s8_len[j] <= 32'(s7_max[j]) + 32'(s7_min[j] >> 2) + 32'(s7_min[j] >> 3);
        end
        s9_len <= s8_len[0] > s8_len[1] ? s8_len[0] : s8_len[1];
    end

    // ---- 10, 11: its log2 (14.18: 18 fraction bits) in 8.8, zero magnifies; with tLOD's bias ----
    logic [4:0] s10_place;
    logic [7:0] s10_log;
    logic s10_zero;
    logic signed [15:0] s11_exact_base;
    wire [12:0] s9_leading = leading32(s9_len);
    always_ff @(posedge clk) begin
        s10_zero <= s9_len == 0;
        s10_place <= s9_leading[12:8];
        s10_log <= log_rom[s9_leading[7:0]];
        s11_exact_base <= (s10_zero ? -16'sh0800 : $signed({3'b000, s10_place, s10_log}) - 16'sd4608) + lod_bias;
    end

    // ---- 12: dither, clamp ----
    logic signed [15:0] s11_biased_lod, s11_dithered_lod;
    logic signed [15:0] s11_lod_min, s11_lod_max;
    logic signed [15:0] s11_clamped_lod;
    always_comb begin
        s11_biased_lod = (s11.exact ? s11_exact_base : biased_base_lod) + s11.perspective_lod;
        s11_dithered_lod = s11_biased_lod;
        if (texture_mode[4])
            s11_dithered_lod = s11_biased_lod +
                               $signed({8'd0, s11.lod_dither, 6'd0});
        s11_lod_min = $signed({4'd0, tlod[5:0], 6'd0});
        s11_lod_max = $signed({4'd0, tlod[11:6], 6'd0});
        if (s11_lod_max > 16'sh0800)
            s11_lod_max = 16'sh0800;
        if (s11_dithered_lod < s11_lod_min)
            s11_clamped_lod = s11_lod_min;
        else if (s11_dithered_lod > s11_lod_max)
            s11_clamped_lod = s11_lod_max;
        else
            s11_clamped_lod = s11_dithered_lod;
    end
    always_ff @(posedge clk) begin
        clamp_to_zero <= s11.clamp_to_zero;
        tex_s <= s11.tex_s;
        tex_t <= s11.tex_t;
        magnification <= s11_biased_lod < s11_lod_min;
        lod <= tlod[23] ? {s11_clamped_lod[11:8], 8'd0} : s11_clamped_lod[11:0];
        lod_level <= s11_clamped_lod[11:8] > 4'd8 ? 4'd8 :
                                                    s11_clamped_lod[11:8];
    end

`ifndef SYNTHESIS
    // What is not carried along must not change under the pixels (stages 3 to 5 use the gradients), and the LOD of the gradients has to be the one of the
    // pixel in stage 12: for four clocks after a change it is still the old one (dtdx and dtdy enter behind the first product), after ten the new one
    logic [287:0] constants, constants_before;
    int unsigned settled = 0;
    assign constants = {dsdx, dtdx, dsdy, dtdy, dwdx[39:0], dwdy[39:0], texture_mode, tlod, 15'd0, exact_lod};
    always_ff @(posedge clk) begin
        constants_before <= constants;
        settled <= constants != constants_before ? 1 : settled + 1;
        if (reset_n && |valid_pipe[4:0] && constants != constants_before) $error("the triangle changes under its pixels");
        if (reset_n && valid_pipe[LATENCY-2] && settled >= 4 && settled < 10) $error("the LOD of the gradients is not ready");
    end
`endif
endmodule
