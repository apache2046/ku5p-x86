// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// (ku5p-x86, not part of zSST) The rows of a triangle: for each line the first and the last pixel whose centre is inside.
// zSST walked every position of the bounding box, one a clock: a third of all clocks went to positions left of the triangle. Here eight positions are looked
// at in a clock, 32 are left out when all of them are outside of one edge, and the rows wait in a small queue, so that the walker only meets pixels.
//
//   start      one clock; the vertices (12.4), the sign of the area and the clip rectangle stay as they are until busy falls
//   edges      e(x,y) = (x - x1) (y2 - y1) - (y - y1) (x2 - x1) at the centres of the pixels, exact; both differences turned with the sign of the area so
//              that inside is >= 0. From one pixel to the next e changes by multiples of 16: only floor(e / 16) is kept, its sign is that of e.
//   rule       a centre exactly on an edge belongs to the triangle on a left or an upper edge, not on a right or a lower one: of two triangles with a common
//              edge one draws it. (zSST drew it with both: a bright line across everything that is blended, e.g. the signs on the screen of Half-Life.)
//   clip       cuts the bounding box: the same pixels as a test of each of them
//   area       the 24 sums a clock whose signs say what is inside are DSP blocks
module sst1_spans (
    input  logic               clk,
    input  logic               reset_n,
    input  logic               start,
    input  logic signed [15:0] ax, ay, bx, by, cx, cy,
    input  logic               negative,
    input  logic               clip_enable,
    input  logic [9:0]         clip_left, clip_right, clip_low, clip_high,   // left and low belong to it, right and high do not
    output logic               row_valid,
    input  logic               row_ready,
    output logic signed [16:0] row_y, row_first, row_last,
    output logic               busy                                          // rows may still come (or wait)
);
    typedef logic signed [16:0] pos_t;
    typedef logic signed [31:0] edge_t;

    // First and last line (or column) of three corners: centres, so the corner plus 7/16, rounded down; at the clip rectangle at the latest
    function automatic pos_t least(input logic signed [15:0] a, b, c, input logic clip, input logic [9:0] bound);
        logic signed [15:0] v;
        logic signed [12:0] p;
        v = a < b ? a : b; v = v < c ? v : c;
        p = 13'((17'(v) + 17'sd7) >>> 4);
        return pos_t'(clip && p < $signed({3'd0, bound}) ? $signed({3'd0, bound}) : p);
    endfunction
    function automatic pos_t most(input logic signed [15:0] a, b, c, input logic clip, input logic [9:0] bound);
        logic signed [15:0] v;
        logic signed [12:0] p;
        v = a > b ? a : b; v = v > c ? v : c;
        p = 13'((17'(v) + 17'sd7) >>> 4);
        return pos_t'(clip && p >= $signed({3'd0, bound}) ? $signed({3'd0, bound}) - 13'sd1 : p);
    endfunction

    // ---- three clocks of preparation ----
    logic signed [15:0] vx [0:2], vy [0:2];
    logic signed [16:0] dx [0:2], dy [0:2];                                  // turned
    logic               s1, s2;
    pos_t               x_low, x_high, y_low, y_high;
    logic signed [17:0] width, height;                                       // last minus first
    logic signed [34:0] p_x [0:2], p_y [0:2];
    logic               less [0:2], falls [0:2];                             // falls: e does not grow to the right
    logic signed [17:0] from_x [0:2], from_y [0:2];                          // first centre minus vertex
    logic               right [0:2];                                         // right or lower edge: inside is > 0, that is >= 0 of a value one less
    logic signed [35:0] e_exact [0:2];
    logic signed [21:0] ofs [0:2][1:7], ofs31 [0:2];                         // e of the places beside the first one
    always_comb
        for (int k = 0; k < 3; k++) begin
            from_x[k]  = 18'($signed({x_low, 4'd8})) - 18'(vx[k]);
            from_y[k]  = 18'($signed({y_low, 4'd8})) - 18'(vy[k]);
            right[k]   = dy[k] == 0 ? dx[k] >= 0 : dy[k] < 0;
            e_exact[k] = 36'(p_x[k]) - 36'(p_y[k]) - 36'({1'b0, less[k]});
        end

    // ---- the search ----
    logic               run, inside_seen;
    pos_t               x, y, first;
    logic signed [14:0] left_8;                                              // columns from x to the last one, in eighths; the rest:
    logic [2:0]         left_1;
    edge_t              e_row [0:2], e [0:2];                                // e_row: of the next line
    logic [7:0]         hit;
    logic               none, far;
    logic [2:0]         hit_first, hit_end;
    logic               has_first, has_end;
    logic               push, next_row, room, skip;
    pos_t               push_first, push_last;
    (* use_dsp = "yes" *) logic signed [47:0] at [0:2][1:7];
    (* use_dsp = "yes" *) logic signed [47:0] at31 [0:2];

    always_comb begin
        none = 1'b0; far = 1'b0;
        for (int k = 0; k < 3; k++) begin
            for (int i = 1; i < 8; i++) at[k][i] = 48'(e[k]) + 48'(ofs[k][i]);
            at31[k] = 48'(e[k]) + 48'(ofs31[k]);
            if (e[k] < 0 && falls[k]) none = 1'b1;                           // further right it only gets worse
            if (e[k] < 0 && at31[k][47]) far = 1'b1;                         // a line: both ends outside, so is all between
        end
        hit[0] = e[0] >= 0 && e[1] >= 0 && e[2] >= 0 && left_8 >= 0;
        for (int i = 1; i < 8; i++)
            hit[i] = !at[0][i][47] && !at[1][i][47] && !at[2][i][47] && (left_8 > 0 || (left_8 == 0 && 3'(i) <= left_1));
        has_first = 1'b0; hit_first = '0;
        for (int i = 7; i >= 0; i--) if (hit[i]) begin has_first = 1'b1; hit_first = 3'(i); end
        has_end = 1'b0; hit_end = '0;                                        // the first one behind the row
        for (int i = 7; i >= 0; i--) if (!hit[i] && (inside_seen || (has_first && 3'(i) > hit_first))) begin has_end = 1'b1; hit_end = 3'(i); end
        push       = run && has_end;
        push_first = inside_seen ? first : x + pos_t'(hit_first);
        push_last  = x + pos_t'(hit_end) - 17'sd1;
        next_row   = has_end || (!inside_seen && !has_first && (none || left_8 <= 0));
        skip       = !inside_seen && !has_first && far;
    end

    // ---- the queue of rows ----
    logic [50:0]        rows [0:3];
    logic [1:0]         q_in, q_out;
    logic [2:0]         q_count;
    assign room      = q_count != 3'd4;
    assign row_valid = q_count != 3'd0;
    assign {row_y, row_first, row_last} = rows[q_out];
    assign busy      = s1 || s2 || run || row_valid;

    always_ff @(posedge clk) begin
        if (start) begin
            vx[0] <= ax; vy[0] <= ay; vx[1] <= bx; vy[1] <= by; vx[2] <= cx; vy[2] <= cy;
            dx[0] <= negative ? 17'(bx) - 17'(ax) : 17'(ax) - 17'(bx); dx[1] <= negative ? 17'(cx) - 17'(bx) : 17'(bx) - 17'(cx); dx[2] <= negative ? 17'(ax) - 17'(cx) : 17'(cx) - 17'(ax);
            dy[0] <= negative ? 17'(by) - 17'(ay) : 17'(ay) - 17'(by); dy[1] <= negative ? 17'(cy) - 17'(by) : 17'(by) - 17'(cy); dy[2] <= negative ? 17'(ay) - 17'(cy) : 17'(cy) - 17'(ay);
            x_low  <= least(ax, bx, cx, clip_enable, clip_left); x_high <= most(ax, bx, cx, clip_enable, clip_right);
            y_low  <= least(ay, by, cy, clip_enable, clip_low);  y_high <= most(ay, by, cy, clip_enable, clip_high);
        end
        if (s1) begin
            width <= 18'(x_high) - 18'(x_low); height <= 18'(y_high) - 18'(y_low);
            for (int k = 0; k < 3; k++) begin
                less[k]  <= right[k];
                falls[k] <= dy[k] <= 0;
                p_x[k]   <= from_x[k] * dy[k];
                p_y[k]   <= from_y[k] * dx[k];
                ofs[k][1] <= 22'(dy[k]);                     ofs[k][2] <= 22'(dy[k]) <<< 1;
                ofs[k][3] <= (22'(dy[k]) <<< 1) + 22'(dy[k]); ofs[k][4] <= 22'(dy[k]) <<< 2;
                ofs[k][5] <= (22'(dy[k]) <<< 2) + 22'(dy[k]); ofs[k][6] <= (22'(dy[k]) <<< 2) + (22'(dy[k]) <<< 1);
                ofs[k][7] <= (22'(dy[k]) <<< 3) - 22'(dy[k]); ofs31[k]  <= (22'(dy[k]) <<< 5) - 22'(dy[k]);
            end
        end
        if (s2) begin
            for (int k = 0; k < 3; k++) begin
                e[k]     <= edge_t'(e_exact[k] >>> 4);
                e_row[k] <= edge_t'(e_exact[k] >>> 4) - edge_t'(dx[k]);
            end
            x <= x_low; y <= y_low; inside_seen <= 1'b0; {left_8, left_1} <= width;
        end
        if (run && (!push || room)) begin
            x      <= pos_t'({(next_row ? x_low[16:3] : x[16:3]) + (next_row ? 14'd0 : skip ? 14'd4 : 14'd1), x[2:0]});
            left_8 <= (next_row ? width[17:3] : left_8) - (next_row ? 15'sd0 : skip ? 15'sd4 : 15'sd1);
            if (next_row) begin
                y <= y + 17'sd1; inside_seen <= 1'b0;
                for (int k = 0; k < 3; k++) begin e_row[k] <= e_row[k] - edge_t'(dx[k]); e[k] <= e_row[k]; end
            end else begin
                if (!inside_seen && has_first) begin inside_seen <= 1'b1; first <= x + pos_t'(hit_first); end
                for (int k = 0; k < 3; k++) e[k] <= e[k] + (skip ? edge_t'(dy[k]) <<< 5 : edge_t'(dy[k]) <<< 3);
            end
        end
        if (push && room) rows[q_in] <= {y, push_first, push_last};

        if (!reset_n) begin
            s1 <= 1'b0; s2 <= 1'b0; run <= 1'b0; q_in <= '0; q_out <= '0; q_count <= '0;
        end else begin
            s1 <= start; s2 <= s1;
            if (s2) run <= width >= 0 && height >= 0;
            else if (run && (!push || room) && next_row && y == y_high) run <= 1'b0;
            if (push && room) q_in <= q_in + 2'd1;
            if (row_valid && row_ready) q_out <= q_out + 2'd1;
            q_count <= q_count + 3'(push && room) - 3'(row_valid && row_ready);
        end
    end
endmodule
