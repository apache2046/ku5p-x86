// The secondary stream of the S3 Trio64V+'s streams processor: a window of
// YUV or RGB pixels from display memory, stretched, over the picture. The
// Windows driver offers it as a DirectDraw overlay (YUY2, Y211): the video
// players convert and scale nothing themselves then.
//
// Registers (taken at the start of a picture): 8190h bits 26-24 the format (1
// YCbCr 4:2:2, 2 YUV 4:2:2, 3 RGB 5:5:5, 4 YUV 2:1:1, 5 RGB 5:6:5, 7 RGB with
// 32 bits), bits 30-28 the filter, bits 11-0 the horizontal accumulator's
// start; 8198h K1 and K2 of the horizontal, 81E0h, 81E4h, 81E8h of the
// vertical DDA; 81D0h/81D4h the buffers, 81D8h the bytes a line; 81F0h, 81F8h,
// 81FCh the places and the size on the screen. The DDA as 86Box has it
// (vid_s3.c): the source pixel is shown, then the next one follows when the
// accumulator is not negative (+2 K2), else +2 K1. The filter: linear between
// the source pixel and the next, by the accumulator, in eighths (on the chip
// the weights are a little coarser); none with filter 0.
//
// The lines come from the DDR (vid_mem_port) into a line buffer of two banks
// during the horizontal blank before they are shown; two small FIFOs (source
// pixels in RGB, pixels for the screen) keep ahead of the raster.
`default_nettype none

module s3_overlay (
    input  wire         clk,
    input  wire         rst,

    input  wire         on,             // the streams processor shows the picture
    input  wire  [31:0] r_ctrl,         // 8190h
    input  wire  [31:0] r_hscale,       // 8198h
    input  wire   [2:0] r_mode,         // 81A0h bits 26-24: what is on top
    input  wire  [21:0] r_fb,           // 81D0h or 81D4h
    input  wire  [11:0] r_stride,       // 81D8h
    input  wire  [10:0] r_k1v, r_k2v,   // 81E0h, 81E4h
    input  wire  [11:0] r_vacc,         // 81E8h
    input  wire  [10:0] r_px, r_py,     // 81F0h: the primary stream's place
    input  wire  [10:0] r_sx, r_sy,     // 81F8h
    input  wire  [10:0] r_sw, r_sh,     // 81FCh (the width less one, the height)

    // The raster
    input  wire         ln_go,          // horizontal blank: line ln_y is the next (ln_first: of a picture)
    input  wire  [10:0] ln_y,
    input  wire         ln_first,
    input  wire         ln_start,       // it begins
    input  wire         dot,            // a dot goes out, displayed (de), number x of the line
    input  wire         de,
    input  wire  [10:0] x,
    output logic        v,              // a clock later: the overlay is there, its colour
    output logic [23:0] rgb,

    // The line buffer
    output logic        go,
    output logic [21:4] line,
    output logic  [8:0] beats,
    output logic        bank,
    input  wire         wr,
    input  wire   [8:0] wa,
    input  wire [127:0] wd
);
    // ---------------------------------------------------------------------
    // The registers of this picture

    logic        f_on;
    logic  [2:0] f_fmt;
    logic        f_lin;                 // the filter
    logic [10:0] f_x0, f_y0, f_h;
    logic [11:0] f_x1;                  // the first dot after the window
    logic [11:0] f_stride;
    logic signed [12:0] f_k1v, f_k21v;  // 2 K1, 2 (K2 - K1)
    logic signed [12:0] f_hacc, f_k1h, f_k2h;   // the start, 2 K1, 2 K2
    logic  [9:0] f_last;                // the last source pixel (K1)
    // The filter's steps: accumulators from 2 K2 on, (K1 - K2) / 4 apart
    logic signed [13:0] f_t [1:7];

    logic [21:0] addr;                  // the source line
    logic signed [12:0] vacc;
    logic [10:0] row, want, yq;
    typedef enum logic [1:0] { F_IDLE, F_CHECK, F_STEP } fst_t;
    fst_t        fs;
    logic        nx_on;                 // the next line has the overlay
    logic  [3:2] nx_off;
    wire signed [12:0] va1 = vacc + f_k1v;
    // (a line's bytes, with the pixels the filter looks ahead)
    wire  [12:0] w_src = {3'd0, f_last} + 13'd3;
    wire  [12:0] w_bytes = f_fmt == 3'd7 ? {w_src[10:0], 2'b00} : f_fmt == 3'd4 ? w_src : {w_src[11:0], 1'b0};
    wire  [12:0] w_beats = ({9'd0, addr[3:0]} + w_bytes + 13'd15) >> 4;

    wire signed [10:0] k1h = r_hscale[10:0], k2h = r_hscale[26:16];
    wire signed [11:0] kd = 12'(k1h) - 12'(k2h);
    logic  [2:0] t_i;                   // the steps are added up after the start of the picture
    logic signed [13:0] t_acc;
    always_ff @(posedge clk) begin
        go <= 0;
        if (rst) begin
            fs <= F_IDLE;
            f_on <= 0;
            nx_on <= 0;
            bank <= 0;
            t_i <= 0;
        end else begin
            if (ln_start)
                nx_on <= 0;
            if (t_i != 0) begin
                f_t[t_i] <= 14'(t_acc >>> 2);
                t_acc <= t_acc + 14'(kd);
                t_i <= t_i == 3'd7 ? 3'd0 : t_i + 1'b1;
            end
            case (fs)
            F_IDLE:
                if (ln_go) begin
                    yq <= ln_y;
                    if (ln_first) begin
                        // (on top: 1 is the primary stream, 4 and 7 are reserved)
                        f_on <= on && r_mode != 3'd1 && r_mode != 3'd4 && r_mode != 3'd7 && r_sx >= r_px && r_sy >= r_py &&
                                !k1h[10] && r_ctrl[26:24] != 3'd0 && r_ctrl[26:24] != 3'd6;
                        f_fmt <= r_ctrl[26:24];
                        f_lin <= r_ctrl[30:28] != 0;
                        f_x0 <= r_sx - r_px;
                        f_x1 <= {1'b0, r_sx - r_px} + {1'b0, r_sw} + 12'd1;
                        f_y0 <= r_sy - r_py;
                        f_h <= r_sh;
                        f_stride <= r_stride;
                        f_k1v <= {r_k1v[10], r_k1v, 1'b0};
                        f_k21v <= {{r_k2v[10], r_k2v} - {r_k1v[10], r_k1v}, 1'b0};
                        // (the filter needs the source pixel at or before the place, not the nearest: half a pixel back)
                        f_hacc <= {r_ctrl[11], r_ctrl[11:0]} - (r_ctrl[30:28] != 0 ? 13'(kd) : 13'd0);
                        f_k1h <= {k1h[10], k1h, 1'b0};
                        f_k2h <= {k2h[10], k2h, 1'b0};
                        f_last <= k1h[9:0];
                        addr <= r_fb;
                        vacc <= {r_vacc[11], r_vacc};
                        row <= 0;
                        // (first step: 2 K2 + (K1 - K2) / 4, all times four)
                        t_acc <= (14'(k2h) <<< 3) + 14'(kd);
                        t_i <= 3'd1;
                    end
                    fs <= F_CHECK;
                end
            F_CHECK: begin
                want <= yq - f_y0;
                fs <= f_on && yq >= f_y0 && {1'b0, yq} < {1'b0, f_y0} + {1'b0, f_h} ? F_STEP : F_IDLE;
            end
            default:
                // On to the source line of this line of the window (one step a line, two when interlaced)
                if (row != want) begin
                    row <= row + 1'b1;
                    if (!va1[12]) begin
                        vacc <= va1 + f_k21v;
                        addr <= addr + 22'(f_stride);
                    end else
                        vacc <= va1;
                end else begin
                    go <= 1;
                    line <= addr[21:4];
                    nx_off <= addr[3:2];
                    beats <= w_beats > 13'd256 ? 9'd256 : w_beats[8:0];
                    bank <= !bank;
                    nx_on <= 1;
                    fs <= F_IDLE;
                end
            endcase
        end
    end

    // ---------------------------------------------------------------------
    // The source pixels, in RGB: one a clock while there is room for them

    logic        c_on, c_bank;          // the line being shown
    logic  [3:2] c_off;
    logic [10:0] i;                     // the pixel to read (the last one again and again)
    logic  [4:0] s_cr;                  // pixels asked for and not yet taken (16 at most)
    logic        s_pop, s_push;
    wire         rd = c_on && !ln_start && s_cr < 5'd16;
    wire   [9:0] ix = i > {1'b0, f_last} ? f_last : i[9:0];
    wire   [9:0] a_dw = (f_fmt == 3'd7 ? ix : f_fmt == 3'd4 ? {2'b00, ix[9:2]} : {1'b0, ix[9:1]}) + 10'(c_off);

    (* ram_style = "block" *) logic [127:0] lb [0:511];
    logic [127:0] q0;
    logic [1:0]  dw0, sub0, sub1;
    logic [31:0] q1;
    logic  [5:0] pv;                    // the pipeline's pixels
    always_ff @(posedge clk) begin
        if (wr)
            lb[wa] <= wd;
        q0 <= lb[{c_bank, a_dw[9:2]}];
        dw0 <= a_dw[1:0];
        sub0 <= ix[1:0];
        q1 <= q0[{dw0, 5'd0} +: 32];
        sub1 <= sub0;
    end

    // Formats: luma and colour differences (YUV), or the colour itself
    logic signed [9:0]  y2, u2, v2;
    logic        full2;                 // YUV: full range; else studio range
    logic        isrgb2, isrgb3, isrgb4;
    logic [23:0] c2, c3, c4;
    always_ff @(posedge clk) begin
        logic [15:0] h;
        logic  [7:0] yy;
        h = sub1[0] ? q1[31:16] : q1[15:0];
        yy = f_fmt == 3'd4 ? (sub1[1] ? q1[23:16] : q1[7:0]) : sub1[0] ? q1[23:16] : q1[7:0];
        full2 <= f_fmt != 3'd1;
        y2 <= f_fmt == 3'd1 ? 10'(yy) - 10'd16 : 10'(yy);
        // (YCbCr: around 128; YUV: signed)
        u2 <= f_fmt == 3'd1 ? 10'(q1[15:8]) - 10'd128 : 10'($signed(q1[15:8]));
        v2 <= f_fmt == 3'd1 ? 10'(q1[31:24]) - 10'd128 : 10'($signed(q1[31:24]));
        isrgb2 <= f_fmt == 3'd3 || f_fmt == 3'd5 || f_fmt == 3'd7;
        c2 <= f_fmt == 3'd7 ? q1[23:0] :
              f_fmt == 3'd5 ? {h[15:11], h[15:13], h[10:5], h[10:9], h[4:0], h[4:2]} :
                              {h[14:10], h[14:12], h[9:5], h[9:7], h[4:0], h[4:2]};
        {isrgb3, c3} <= {isrgb2, c2};
        {isrgb4, c4} <= {isrgb3, c3};
    end
    // x 256: luma 1.164, V to red 1.596, U and V to green 0.392 and 0.813, U to blue 2.017; full range: 1, 1.402, 0.344 and
    // 0.714, 1.772 (as measured on the chip, from 86Box)
    (* use_dsp = "yes" *) logic signed [19:0] m_y, m_vr, m_ug, m_vg, m_ub;
    logic signed [20:0] s_r, s_g, s_b;
    always_ff @(posedge clk) begin
        m_y  <= y2 * (full2 ? 10'sd256 : 10'sd298);
        m_vr <= v2 * (full2 ? 10'sd359 : 10'sd409);
        m_ug <= u2 * (full2 ? 10'sd88 : 10'sd100);
        m_vg <= v2 * (full2 ? 10'sd183 : 10'sd208);
        m_ub <= 20'(u2 * (full2 ? 11'sd454 : 11'sd516));
        s_r <= 21'(m_y) + 21'(m_vr) + 21'sd128;
        s_g <= 21'(m_y) - 21'(m_ug) - 21'(m_vg) + 21'sd128;
        s_b <= 21'(m_y) + 21'(m_ub) + 21'sd128;
    end
    function automatic logic [7:0] clamp(logic signed [20:0] a);
        return a[20] ? 8'h00 : a[19:16] != 0 ? 8'hff : a[15:8];
    endfunction
    logic [23:0] px5;
    always_ff @(posedge clk)
        px5 <= isrgb4 ? c4 : {clamp(s_r), clamp(s_g), clamp(s_b)};

    (* ram_style = "distributed" *) logic [23:0] sf [0:15];
    logic  [4:0] sf_w, sf_r;
    wire         sf_v = sf_w != sf_r;
    assign       s_push = pv[5];
    always_ff @(posedge clk)
        if (s_push)
            sf[sf_w[3:0]] <= px5;

    // ---------------------------------------------------------------------
    // The pixels for the screen: the source pixel and the next one, the DDA

    logic [23:0] cur, nxt;
    logic  [1:0] have;                  // cur and nxt are there
    logic signed [12:0] hacc;
    logic  [4:0] o_cr;                  // pixels on the way or waiting (16 at most)
    logic        o_pop;
    wire         emit = c_on && !ln_start && have == 2'd2 && o_cr < 5'd16;
    wire         step = emit && !hacc[12];
    assign       s_pop = c_on && !ln_start && sf_v && (have != 2'd2 || step);
    logic  [2:0] w_c;                   // the next pixel's weight, in eighths
    always_comb begin
        w_c = 0;
        for (int k = 1; k < 8; k++)
            if (14'(hacc) >= f_t[k])
                w_c = 3'(k);
        if (!f_lin)
            w_c = 0;
    end
    logic  [2:0] ev;
    logic [23:0] e0, e1, e2;
    logic  [2:0] w0;
    logic signed [8:0] d0 [0:2];
    (* use_dsp = "yes" *) logic signed [12:0] p1 [0:2];
    always_ff @(posedge clk) begin
        for (int c = 0; c < 3; c++) begin
            d0[c] <= {1'b0, nxt[8 * c +: 8]} - {1'b0, cur[8 * c +: 8]};
            p1[c] <= d0[c] * $signed({1'b0, w0});
            e2[8 * c +: 8] <= 8'(e1[8 * c +: 8] + 8'(p1[c] >>> 3));
        end
        e0 <= cur;
        w0 <= w_c;
        e1 <= e0;
    end
    (* ram_style = "distributed" *) logic [23:0] of [0:15];
    logic  [4:0] of_w, of_r;
    always_ff @(posedge clk)
        if (ev[2])
            of[of_w[3:0]] <= e2;

    wire in_win = c_on && x >= f_x0 && {1'b0, x} < f_x1;
    assign o_pop = dot && de && in_win && of_w != of_r;
    always_ff @(posedge clk) begin
        if (dot) begin
            v <= de && in_win;
            if (o_pop)
                rgb <= of[of_r[3:0]];
        end
        if (rst) begin
            v <= 0;
            c_on <= 0;
        end
        // synthesis translate_off
        if (dot && de && in_win && of_w == of_r)
            $display("s3_overlay: no pixel for dot %0d", x);
        // synthesis translate_on
        if (rst || ln_start) begin
            // (the pixels still on the way belong to the line before)
            c_on <= !rst && nx_on;
            c_bank <= bank;
            c_off <= nx_off;
            i <= 0;
            pv <= 0;
            ev <= 0;
            sf_w <= 0;
            sf_r <= 0;
            of_w <= 0;
            of_r <= 0;
            s_cr <= 0;
            o_cr <= 0;
            have <= 0;
            hacc <= f_hacc;
        end else begin
            pv <= {pv[4:0], rd};
            if (rd && i != 11'h7ff)
                i <= i + 1'b1;
            s_cr <= s_cr + 5'(rd) - 5'(s_pop);
            sf_w <= sf_w + 5'(s_push);
            sf_r <= sf_r + 5'(s_pop);
            if (s_pop) begin
                cur <= nxt;
                nxt <= sf[sf_r[3:0]];
            end
            have <= have - 2'(step) + 2'(s_pop);
            if (emit)
                hacc <= hacc[12] ? hacc + f_k1h : hacc + f_k2h;
            ev <= {ev[1:0], emit};
            of_w <= of_w + 5'(ev[2]);
            of_r <= of_r + 5'(o_pop);
            o_cr <= o_cr + 5'(emit) - 5'(o_pop);
        end
    end
endmodule

`default_nettype wire
