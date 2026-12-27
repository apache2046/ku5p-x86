// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// (ku5p-x86, not part of zSST) The rows of a triangle: for each line the first and the last pixel whose centre is inside.
// zSST walked every position of the bounding box, one a clock: a third of all clocks went to positions left of the triangle. Here eight positions are looked
// at in a clock, 32 are left out when all of them are outside of one edge, and the rows wait in a small queue, so that the walker only meets pixels.
//
//   start      one clock; the vertices (12.4), the sign of the area and the clip rectangle stay as they are until busy falls
//   edges      e(x,y) = (x - x1) (y2 - y1) - (y - y1) (x2 - x1) at the centres of the pixels, exact; its sign turned so that inside is >= 0
//   rule       a centre exactly on an edge belongs to the triangle on a left or an upper edge, not on a right or a lower one: of two triangles with a common
//              edge one draws it. (zSST drew it with both: a bright line across everything that is blended, e.g. the signs on the screen of Half-Life.)
//   clip       cuts the bounding box: the same pixels as a test of each of them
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
    typedef logic signed [35:0] edge_t;

    function automatic pos_t least(input logic signed [15:0] a, b, c);
        logic signed [15:0] v;
        v = a < b ? a : b; v = v < c ? v : c;
        return pos_t'((18'(v) + 18'sd7) >>> 4);
    endfunction
    function automatic pos_t most(input logic signed [15:0] a, b, c);
        logic signed [15:0] v;
        v = a > b ? a : b; v = v > c ? v : c;
        return pos_t'((18'(v) + 18'sd7) >>> 4);
    endfunction

    // ---- three clocks of preparation ----
    logic signed [15:0] vx [0:2], vy [0:2];
    logic signed [16:0] dx [0:2], dy [0:2];
    logic               s1, s2, s3, turn;
    pos_t               x_low, x_high, y_low, y_high;
    edge_t              p_x [0:2], p_y [0:2];
    logic               less [0:2];
    edge_t              ofs [0:2][0:7], ofs31 [0:2], ofs32 [0:2], step_y [0:2];
    logic signed [17:0] from_x [0:2], from_y [0:2];                          // first centre minus vertex
    edge_t              step_x [0:2];
    logic               right [0:2];                                         // right or lower edge: inside is > 0, that is >= 0 of a value one less
    always_comb
        for (int k = 0; k < 3; k++) begin
            from_x[k] = 18'($signed({x_low, 4'd8})) - 18'(vx[k]);
            from_y[k] = 18'($signed({y_low, 4'd8})) - 18'(vy[k]);
            step_x[k] = (turn ? -edge_t'(dy[k]) : edge_t'(dy[k])) <<< 4;
            right[k]  = dy[k] == 0 ? (turn ? dx[k] <= 0 : dx[k] >= 0) : (turn ? dy[k] > 0 : dy[k] < 0);
        end

    edge_t              e_first [0:2];                                       // (a - b - 1 = a + ~b: the rule costs a carry, no second adder)
    always_comb
        for (int k = 0; k < 3; k++)
            e_first[k] = (turn ? p_y[k] : p_x[k]) + ~(turn ? p_x[k] : p_y[k]) + edge_t'({1'b0, !less[k]});

    // ---- the search ----
    logic               run, inside_seen;
    pos_t               x, y, first;
    edge_t              e_row [0:2], e [0:2];
    logic [7:0]         hit;
    logic               none, far;
    logic [2:0]         hit_first, hit_end;
    logic               has_first, has_end;
    logic               push, next_row, room;
    pos_t               push_first, push_last;
    edge_t              at [0:2][0:7];
    edge_t              at31 [0:2];

    always_comb begin
        none = 1'b0; far = 1'b0;
        for (int k = 0; k < 3; k++) begin
            for (int i = 0; i < 8; i++) at[k][i] = e[k] + ofs[k][i];
            at31[k] = e[k] + ofs31[k];
            if (e[k] < 0 && ofs[k][1] <= 0) none = 1'b1;                     // further right it only gets worse
            if (e[k] < 0 && at31[k] < 0) far = 1'b1;                         // a line: both ends outside, so is all between
        end
        for (int i = 0; i < 8; i++)
            hit[i] = at[0][i] >= 0 && at[1][i] >= 0 && at[2][i] >= 0 && x + pos_t'(i) <= x_high;
        has_first = 1'b0; hit_first = '0;
        for (int i = 7; i >= 0; i--) if (hit[i]) begin has_first = 1'b1; hit_first = 3'(i); end
        has_end = 1'b0; hit_end = '0;                                        // the first one behind the row
        for (int i = 7; i >= 0; i--) if (!hit[i] && (inside_seen || (has_first && 3'(i) > hit_first))) begin has_end = 1'b1; hit_end = 3'(i); end
        push       = run && has_end;
        push_first = inside_seen ? first : x + pos_t'(hit_first);
        push_last  = x + pos_t'(hit_end) - 17'sd1;
        next_row   = has_end || (!inside_seen && !has_first && (none || x + 17'sd8 > x_high));
    end

    // ---- the queue of rows ----
    logic [50:0]        rows [0:3];
    logic [1:0]         q_in, q_out;
    logic [2:0]         q_count;
    assign room      = q_count != 3'd4;
    assign row_valid = q_count != 3'd0;
    assign {row_y, row_first, row_last} = rows[q_out];
    assign busy      = s1 || s2 || s3 || run || row_valid;

    always_ff @(posedge clk) begin
        if (start) begin
            vx[0] <= ax; vy[0] <= ay; vx[1] <= bx; vy[1] <= by; vx[2] <= cx; vy[2] <= cy; turn <= !negative;
            dx[0] <= 17'(bx) - 17'(ax); dx[1] <= 17'(cx) - 17'(bx); dx[2] <= 17'(ax) - 17'(cx);
            dy[0] <= 17'(by) - 17'(ay); dy[1] <= 17'(cy) - 17'(by); dy[2] <= 17'(ay) - 17'(cy);
            x_low  <= least(ax, bx, cx); x_high <= most(ax, bx, cx);
            y_low  <= least(ay, by, cy); y_high <= most(ay, by, cy);
            if (clip_enable) begin
                if (least(ax, bx, cx) < $signed({7'd0, clip_left}))  x_low  <= $signed({7'd0, clip_left});
                if (most(ax, bx, cx) >= $signed({7'd0, clip_right})) x_high <= $signed({7'd0, clip_right}) - 17'sd1;
                if (least(ay, by, cy) < $signed({7'd0, clip_low}))   y_low  <= $signed({7'd0, clip_low});
                if (most(ay, by, cy) >= $signed({7'd0, clip_high}))  y_high <= $signed({7'd0, clip_high}) - 17'sd1;
            end
        end
        if (s1)
            for (int k = 0; k < 3; k++) begin
                less[k] <= right[k];
                p_x[k] <= from_x[k] * dy[k];
                p_y[k] <= from_y[k] * dx[k];
                ofs[k][0] <= '0;                          ofs[k][1] <= step_x[k];
                ofs[k][2] <= step_x[k] <<< 1;             ofs[k][3] <= (step_x[k] <<< 1) + step_x[k];
                ofs[k][4] <= step_x[k] <<< 2;             ofs[k][5] <= (step_x[k] <<< 2) + step_x[k];
                ofs[k][6] <= (step_x[k] <<< 2) + (step_x[k] <<< 1);
                ofs[k][7] <= (step_x[k] <<< 3) - step_x[k];
                ofs31[k]  <= (step_x[k] <<< 5) - step_x[k];
                ofs32[k]  <= step_x[k] <<< 5;
                step_y[k] <= turn ? edge_t'(dx[k]) <<< 4 : -(edge_t'(dx[k]) <<< 4);
            end
        if (s2) begin
            for (int k = 0; k < 3; k++) begin
                e[k]     <= e_first[k];
                e_row[k] <= e_first[k];
            end
            x <= x_low; y <= y_low; inside_seen <= 1'b0;
        end
        if (run && (!push || room)) begin
            if (next_row) begin
                x <= x_low; y <= y + 17'sd1; inside_seen <= 1'b0;
                for (int k = 0; k < 3; k++) begin e_row[k] <= e_row[k] + step_y[k]; e[k] <= e_row[k] + step_y[k]; end
            end else begin
                if (!inside_seen && has_first) begin inside_seen <= 1'b1; first <= x + pos_t'(hit_first); end
                if (!inside_seen && !has_first && far) begin x <= x + 17'sd32; for (int k = 0; k < 3; k++) e[k] <= e[k] + ofs32[k]; end
                else begin x <= x + 17'sd8; for (int k = 0; k < 3; k++) e[k] <= e[k] + (ofs32[k] >>> 2); end
            end
        end
        if (push && room) rows[q_in] <= {y, push_first, push_last};

        if (!reset_n) begin
            s1 <= 1'b0; s2 <= 1'b0; s3 <= 1'b0; run <= 1'b0; q_in <= '0; q_out <= '0; q_count <= '0;
        end else begin
            s1 <= start; s2 <= s1; s3 <= 1'b0;
            if (s2) run <= x_low <= x_high && y_low <= y_high;
            else if (run && (!push || room) && next_row && y >= y_high) run <= 1'b0;
            if (push && room) q_in <= q_in + 2'd1;
            if (row_valid && row_ready) q_out <= q_out + 2'd1;
            q_count <= q_count + 3'(push && room) - 3'(row_valid && row_ready);
        end
    end
endmodule
