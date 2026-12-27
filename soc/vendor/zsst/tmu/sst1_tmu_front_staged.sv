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

    logic signed [63:0] p0_s, p0_t;
    logic [31:0] p0_mode, p0_tlod;
    logic [1:0] p0_lod_dither;
    logic p0_q_negative, p0_q_zero;
    logic [6:0] p0_q_msb;
    logic [7:0] p0_recip_index, p0_recip_fraction;
    logic signed [63:0] p0_dsdx_square, p0_dtdx_square;
    logic signed [63:0] p0_dsdy_square, p0_dtdy_square;
    logic signed [31:0] p0_g [4];               // dsdx dtdx dsdy dtdy
    logic signed [39:0] p0_dw [2];              // dwdx dwdy (2.30)

    logic signed [63:0] p1_s, p1_t;
    logic [31:0] p1_mode, p1_tlod;
    logic [1:0] p1_lod_dither;
    logic p1_q_negative, p1_q_zero;
    logic [6:0] p1_q_msb;
    logic [16:0] p1_reciprocal;
    logic signed [15:0] p1_base_lod, p1_perspective_lod;
    logic signed [31:0] p1_g [4];
    logic signed [39:0] p1_dw [2];

    logic [31:0] p2_mode, p2_tlod;
    logic [1:0] p2_lod_dither;
    logic p2_q_negative, p2_q_zero;
    logic [6:0] p2_q_msb;
    logic signed [80:0] p2_product_s, p2_product_t;
    logic signed [63:0] p2_linear_s, p2_linear_t;
    logic signed [15:0] p2_base_lod, p2_perspective_lod;
    logic signed [31:0] p2_g [4];
    logic signed [39:0] p2_dw [2];

    // Stages 3-8: the coordinates, then the exact LOD's gradient
    typedef struct packed {
        logic [31:0] tlod;
        logic dither_enable;
        logic [1:0] lod_dither;
        logic signed [17:0] tex_s, tex_t;
        logic clamp_to_zero;
        logic exact;                            // use the exact LOD
        logic signed [15:0] mame_lod;           // base + perspective
        logic signed [15:0] perspective_lod;
    } carry_t;
    carry_t c [3:11];

    logic signed [17:0] s3_s, s3_t;             // S, T (X.2), not wrapped
    logic signed [31:0] s3_g [4];
    logic signed [26:0] s3_dw [2];              // 2.30, clamped
    logic signed [44:0] s4_prod [4];            // S*dwdx T*dwdx S*dwdy T*dwdy
    logic signed [31:0] s4_g [4];
    logic signed [31:0] s5_g [4];               // the corrected gradients, 14.18
    logic [31:0] s6_abs [4];
    logic [31:0] s7_max [2], s7_min [2];        // x, y
    logic [33:0] s8_len [2];
    logic [33:0] s9_len;
    logic [5:0] s10_msb;
    logic [7:0] s10_fraction;
    logic s10_zero;
    logic signed [15:0] s11_exact_base;

    logic [63:0] input_abs_q, input_normalized_q;
    logic [6:0] input_q_msb;
    logic [16:0] p0_recip_base, p0_recip_next;
    logic [24:0] p0_recip_correction;
    logic [63:0] p0_grad_x, p0_grad_y, p0_grad_max, p0_normalized_grad;
    logic [6:0] p0_grad_msb;
    logic [7:0] p0_grad_fraction;
    logic signed [80:0] p2_rounded_s, p2_rounded_t;
    logic [33:0] s9_normalized;
    logic [5:0] s9_msb;
    logic signed [17:0] p2_s_x2, p2_t_x2;
    logic p2_st_big;
    logic signed [15:0] s11_biased_lod, s11_dithered_lod;
    logic signed [15:0] s11_lod_min, s11_lod_max;
    logic signed [15:0] s11_clamped_lod;
    logic signed [5:0] s11_lod_bias;
    logic signed [80:0] p2_s_wide, p2_t_wide;
    logic signed [33:0] s5_diff [4];
    integer bit_index, k;

    function automatic logic signed [31:0] saturate32(input logic signed [33:0] v);
        if (v > 34'sh0_7fff_ffff)
            return 32'sh7fff_ffff;
        if (v < -34'sh0_7fff_ffff)
            return -32'sh7fff_ffff;
        return v[31:0];
    endfunction

    always_comb begin
        input_abs_q = one_over_w[63] ? $unsigned(-one_over_w) :
                                             $unsigned(one_over_w);
        input_q_msb = 7'd0;
        for (bit_index = 0; bit_index < 64; bit_index = bit_index + 1)
            if (input_abs_q[bit_index])
                input_q_msb = bit_index[6:0];
        input_normalized_q = input_abs_q << (63 - input_q_msb);

        p0_recip_base = sst1_reciprocal_entry({1'b0, p0_recip_index});
        p0_recip_next = sst1_reciprocal_entry({1'b0, p0_recip_index} + 9'd1);
        p0_recip_correction = (25'(p0_recip_base) - 25'(p0_recip_next)) *
                              p0_recip_fraction;
        p0_grad_x = $unsigned(p0_dsdx_square + p0_dtdx_square);
        p0_grad_y = $unsigned(p0_dsdy_square + p0_dtdy_square);
        p0_grad_max = p0_grad_x > p0_grad_y ? p0_grad_x : p0_grad_y;
        p0_grad_msb = 7'd0;
        for (bit_index = 0; bit_index < 64; bit_index = bit_index + 1)
            if (p0_grad_max[bit_index])
                p0_grad_msb = bit_index[6:0];
        p0_normalized_grad = p0_grad_max << (63 - p0_grad_msb);
        p0_grad_fraction = p0_normalized_grad[62:55];

        p2_rounded_s = p2_product_s;
        p2_rounded_t = p2_product_t;
        if (p2_q_msb != 0) begin
            p2_rounded_s = p2_product_s + (81'sd1 <<< (p2_q_msb - 1'b1));
            p2_rounded_t = p2_product_t + (81'sd1 <<< (p2_q_msb - 1'b1));
        end

        // S, T as X.2 for the exact LOD's correction (beyond 18 bits:
        // MAME's LOD)
        p2_s_wide = p2_rounded_s >>> (p2_q_msb + 2);
        p2_t_wide = p2_rounded_t >>> (p2_q_msb + 2);
        p2_s_x2 = p2_s_wide[17:0];
        p2_t_x2 = p2_t_wide[17:0];
        p2_st_big = p2_s_wide != 81'(p2_s_x2) || p2_t_wide != 81'(p2_t_x2) ||
                    p2_dw[0] != 40'($signed(p2_dw[0][26:0])) ||
                    p2_dw[1] != 40'($signed(p2_dw[1][26:0]));

        // The corrected gradients: d(S/W) - S * d(1/W), S X.2 and 1/W 2.30
        // -> 14.18 (>> 14)
        for (k = 0; k < 4; k = k + 1)
            s5_diff[k] = $signed({{2{s4_g[k][31]}}, s4_g[k]}) -
                         34'(s4_prod[k] >>> 14);

        // The length's leading one and the eight bits after it
        s9_msb = 6'd0;
        for (bit_index = 0; bit_index < 34; bit_index = bit_index + 1)
            if (s9_len[bit_index])
                s9_msb = bit_index[5:0];
        s9_normalized = s9_len << (33 - s9_msb);

        s11_lod_bias = c[11].tlod[17:12];
        s11_biased_lod = (c[11].exact ? s11_exact_base + c[11].perspective_lod :
                                        c[11].mame_lod) +
                         (16'($signed(s11_lod_bias)) <<< 6);
        s11_dithered_lod = s11_biased_lod;
        if (c[11].dither_enable)
            s11_dithered_lod = s11_biased_lod +
                               $signed({8'd0, c[11].lod_dither, 6'd0});
        s11_lod_min = $signed({4'd0, c[11].tlod[5:0], 6'd0});
        s11_lod_max = $signed({4'd0, c[11].tlod[11:6], 6'd0});
        if (s11_lod_max > 16'sh0800)
            s11_lod_max = 16'sh0800;
        if (s11_dithered_lod < s11_lod_min)
            s11_clamped_lod = s11_lod_min;
        else if (s11_dithered_lod > s11_lod_max)
            s11_clamped_lod = s11_lod_max;
        else
            s11_clamped_lod = s11_dithered_lod;
    end

    assign busy = |valid_pipe;
    assign done = valid_pipe[LATENCY-1];

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            valid_pipe <= '0;
            tex_s <= '0;
            tex_t <= '0;
            lod <= '0;
            lod_level <= '0;
            magnification <= 1'b0;
            clamp_to_zero <= 1'b0;
        end else begin
            valid_pipe <= {valid_pipe[LATENCY-2:0], start};

            if (start) begin
                p0_s <= s_over_w;
                p0_t <= t_over_w;
                p0_mode <= texture_mode;
                p0_tlod <= tlod;
                p0_lod_dither <= {pixel_x[0] ^ pixel_y[0], pixel_y[0]};
                p0_q_negative <= one_over_w[63];
                p0_q_zero <= one_over_w == 0;
                p0_q_msb <= input_q_msb;
                p0_recip_index <= input_normalized_q[62:55];
                p0_recip_fraction <= input_normalized_q[54:47];
                p0_dsdx_square <= dsdx * dsdx;
                p0_dtdx_square <= dtdx * dtdx;
                p0_dsdy_square <= dsdy * dsdy;
                p0_dtdy_square <= dtdy * dtdy;
                p0_g[0] <= dsdx;
                p0_g[1] <= dtdx;
                p0_g[2] <= dsdy;
                p0_g[3] <= dtdy;
                p0_dw[0] <= dwdx[39:0];
                p0_dw[1] <= dwdy[39:0];
            end

            if (valid_pipe[0]) begin
                p1_s <= p0_s;
                p1_t <= p0_t;
                p1_mode <= p0_mode;
                p1_tlod <= p0_tlod;
                p1_lod_dither <= p0_lod_dither;
                p1_q_negative <= p0_q_negative;
                p1_q_zero <= p0_q_zero;
                p1_q_msb <= p0_q_msb;
                p1_reciprocal <= p0_recip_base - p0_recip_correction[24:8];
                // log2 of the gradient's length: half the log of its square
                // (14.18 squared: 36 fraction bits), in 8.8
                if (p0_grad_max == 0)
                    p1_base_lod <= 16'sd0;
                else
                    p1_base_lod <= ($signed({1'b0, p0_grad_msb, 8'd0}) +
                        $signed({8'd0, sst1_log_fraction(p0_grad_fraction)}) -
                        16'sd9216) >>> 1;
                // -log2(1/W), 1/W being 2.30
                if (!p0_mode[0] || p0_q_negative || p0_q_zero)
                    p1_perspective_lod <= 16'sd0;
                else
                    p1_perspective_lod <= $signed({1'b0, 7'd30, 8'd0}) -
                        $signed({1'b0, p0_q_msb, 8'd0}) -
                        $signed({8'd0, sst1_log_fraction(p0_recip_index)});
                p1_g <= p0_g;
                p1_dw <= p0_dw;
            end

            if (valid_pipe[1]) begin
                p2_mode <= p1_mode;
                p2_tlod <= p1_tlod;
                p2_lod_dither <= p1_lod_dither;
                p2_q_negative <= p1_q_negative;
                p2_q_zero <= p1_q_zero;
                p2_q_msb <= p1_q_msb;
                p2_product_s <= p1_s * $signed({1'b0, p1_reciprocal});
                p2_product_t <= p1_t * $signed({1'b0, p1_reciprocal});
                p2_linear_s <= p1_s;
                p2_linear_t <= p1_t;
                p2_base_lod <= p1_base_lod;
                p2_perspective_lod <= p1_perspective_lod;
                p2_g <= p1_g;
                p2_dw <= p1_dw;
            end

            // 3: the coordinates
            if (valid_pipe[2]) begin
                c[3].tlod <= p2_tlod;
                c[3].dither_enable <= p2_mode[4];
                c[3].lod_dither <= p2_lod_dither;
                c[3].clamp_to_zero <= p2_mode[3] && p2_q_negative;
                c[3].exact <= exact_lod && p2_mode[0] && !p2_q_negative &&
                              !p2_q_zero && !p2_st_big;
                c[3].mame_lod <= p2_base_lod + p2_perspective_lod;
                c[3].perspective_lod <= p2_perspective_lod;
                if (p2_mode[3] && p2_q_negative) begin
                    c[3].tex_s <= 18'sd0;
                    c[3].tex_t <= 18'sd0;
                end else if (!p2_mode[0]) begin
                    c[3].tex_s <= p2_linear_s >>> 14;
                    c[3].tex_t <= p2_linear_t >>> 14;
                end else if (p2_q_zero) begin
                    c[3].tex_s <= 18'sd0;
                    c[3].tex_t <= 18'sd0;
                end else begin
                    c[3].tex_s <= p2_rounded_s >>> p2_q_msb;
                    c[3].tex_t <= p2_rounded_t >>> p2_q_msb;
                end
                s3_s <= p2_s_x2;
                s3_t <= p2_t_x2;
                s3_g <= p2_g;
                s3_dw[0] <= p2_dw[0][26:0];
                s3_dw[1] <= p2_dw[1][26:0];
            end

            // The rest of the exact LOD, carrying the coordinates along
            for (int j = 4; j <= 11; j++)
                if (valid_pipe[j - 1])
                    c[j] <= c[j - 1];

            // 4: S and T times the W gradients
            if (valid_pipe[3]) begin
                s4_prod[0] <= s3_s * s3_dw[0];
                s4_prod[1] <= s3_t * s3_dw[0];
                s4_prod[2] <= s3_s * s3_dw[1];
                s4_prod[3] <= s3_t * s3_dw[1];
                s4_g <= s3_g;
            end

            // 5: the corrected gradients
            if (valid_pipe[4])
                for (int j = 0; j < 4; j++)
                    s5_g[j] <= saturate32(s5_diff[j]);

            // 6: their magnitudes
            if (valid_pipe[5])
                for (int j = 0; j < 4; j++)
                    s6_abs[j] <= s5_g[j][31] ? 32'(-s5_g[j]) : 32'(s5_g[j]);

            // 7: the larger and smaller component in X and in Y
            if (valid_pipe[6])
                for (int j = 0; j < 2; j++) begin
                    s7_max[j] <= s6_abs[2*j] > s6_abs[2*j+1] ? s6_abs[2*j] : s6_abs[2*j+1];
                    s7_min[j] <= s6_abs[2*j] > s6_abs[2*j+1] ? s6_abs[2*j+1] : s6_abs[2*j];
                end

            // 8: the lengths, max + 3/8 min
            if (valid_pipe[7])
                for (int j = 0; j < 2; j++)
                    s8_len[j] <= 34'(s7_max[j]) + 34'(s7_min[j] >> 2) +
                                 34'(s7_min[j] >> 3);

            // 9: the longer
            if (valid_pipe[8])
                s9_len <= s8_len[0] > s8_len[1] ? s8_len[0] : s8_len[1];

            // 10: its leading one
            if (valid_pipe[9]) begin
                s10_zero <= s9_len == 0;
                s10_msb <= s9_msb;
                s10_fraction <= s9_normalized[32:25];
            end

            // 11: log2 (14.18: 18 fraction bits) in 8.8; zero magnifies
            if (valid_pipe[10]) begin
                if (s10_zero)
                    s11_exact_base <= -16'sh0800;
                else
                    s11_exact_base <= $signed({2'b0, s10_msb, 8'd0}) +
                        $signed({8'd0, sst1_log_fraction(s10_fraction)}) -
                        16'sd4608;
            end

            // 12: bias, dither, clamp
            if (valid_pipe[11]) begin
                clamp_to_zero <= c[11].clamp_to_zero;
                tex_s <= c[11].tex_s;
                tex_t <= c[11].tex_t;
                magnification <= s11_biased_lod < s11_lod_min;
                lod <= c[11].tlod[23] ? {s11_clamped_lod[11:8], 8'd0} :
                                        s11_clamped_lod[11:0];
                lod_level <= s11_clamped_lod[11:8] > 4'd8 ? 4'd8 :
                                                            s11_clamped_lod[11:8];
            end
        end
    end
endmodule
