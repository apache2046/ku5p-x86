// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// Combines adjacent 16-bit framebuffer updates into aligned 128-bit beats.
// One active line absorbs pixels while a completed/partial older line drains.
// The probe interface exposes newest pending bytes for read-after-write
// forwarding; it does not consume either queue entry.
// (ku5p-x86) Area: a line is not copied when it goes out, the two change their parts. A pixel is offered to all eight places of a line and stored in one;
// what stands in the places that were not written does not matter (they are neither written to memory nor forwarded). Addresses are even. The two lines go to
// the memory request of the FBI unselected (line_data, drain_index), which has one multiplexer for all its sources. fill: both lines take the color of a fast
// fill in all places; only between two commands.
module sst1_fb_write_combine (
    input  logic                     clk,
    input  logic                     reset_n,

    input  logic                     update_valid,
    output logic                     update_ready,
    input  logic [23:0]              update_address,
    input  logic [15:0]              update_data,
    input  logic                     fill,

    input  logic                     flush_valid,

    input  logic [23:0]              probe_address,
    output logic                     probe_hit,
    output logic [15:0]              probe_data,

    output logic                     drain_valid,
    input  logic                     drain_ready,
    output logic                     drain_index,
    output logic [23:4]              drain_line,
    output logic [7:0]               drain_strobe,   // a bit for 16
    output logic [1:0][127:0]        line_data,
    output logic                     idle
);
    logic active_valid, active_index;
    logic [23:4] line_number [0:1];
    logic [7:0] line_strobe [0:1];
    (* ram_style = "distributed" *) logic [15:0] forward_data [0:15];   // the same pixels, for the probe

    logic [2:0] update_lane;
    logic active_match, active_full, drain_available, accept_update;
    logic hand_over, update_index;
    logic [7:0] update_place;
    logic [1:0] probe_match;
    logic probe_index;

    always_comb begin
        drain_index = !active_index;
        update_lane = update_address[3:1];
        update_place = 8'd1 << update_lane;
        active_match = active_valid && line_number[active_index] == update_address[23:4];
        active_full = &(line_strobe[active_index] | update_place);
        drain_available = !drain_valid || drain_ready;

        // A new line can replace the active line only when the old line has a
        // drain slot. A full matching update needs the same slot so it can be
        // handed off immediately instead of blocking the following line.
        update_ready = !flush_valid &&
                       (!active_valid || drain_available ||
                        (active_match && !active_full));
        accept_update = update_valid && update_ready;
        hand_over = active_valid && (flush_valid ? drain_available :
                                     accept_update && (!active_match || active_full));
        update_index = active_valid && !active_match ? drain_index : active_index;

        drain_line = line_number[drain_index];
        drain_strobe = line_strobe[drain_index];
        idle = !active_valid && !drain_valid;

        for (int index = 0; index < 2; index++)
            probe_match[index] = (index == int'(active_index) ? active_valid : drain_valid) &&
                                 line_number[index] == probe_address[23:4] &&
                                 line_strobe[index][probe_address[3:1]];
        probe_hit = |probe_match;
        probe_index = probe_match[active_index] ? active_index : drain_index;
    end
    assign probe_data = forward_data[{probe_index, probe_address[3:1]}];

    always_ff @(posedge clk) begin
        if (accept_update)
            forward_data[{update_index, update_lane}] <= update_data;
        for (int index = 0; index < 2; index++) begin
            for (int lane = 0; lane < 8; lane++)
                if (fill || (accept_update && update_index == index[0] && update_place[lane]))
                    line_data[index][lane*16 +: 16] <= update_data;
            if (accept_update && update_index == index[0]) begin
                line_number[index] <= update_address[23:4];
                line_strobe[index] <= active_match ? line_strobe[index] | update_place : update_place;
            end
        end

        if (!reset_n) begin
            active_valid <= 1'b0;
            active_index <= 1'b0;
            drain_valid <= 1'b0;
        end else begin
            if (hand_over) begin
                drain_valid <= 1'b1;
                active_index <= !active_index;
            end else if (drain_ready)
                drain_valid <= 1'b0;
            // (a full line leaves nothing behind, another line takes its place)
            if (accept_update)
                active_valid <= !(active_match && active_full);
            else if (hand_over)
                active_valid <= 1'b0;
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk)
        if (reset_n) begin
            if (update_valid && update_address[0]) $error("a pixel at an odd address");
            if (fill && !idle) $error("a fill color over a line that is not written yet");
        end
    wire [127:0] drain_data = line_data[drain_index];
    property p_request_stable;
        @(posedge clk) disable iff (!reset_n)
            drain_valid && !drain_ready |=> drain_valid && $stable(drain_line) && $stable(drain_strobe) && $stable(drain_data);
    endproperty
    assert property (p_request_stable);
`endif
endmodule
