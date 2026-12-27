// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// (ku5p-x86) What the cache below knows of its lines, in block RAM: written once a clock, read a clock ahead. What is read is what holds at the beginning of the
// clock in which it is seen, a write of the clock before included.
module sst1_fb_tags #(
    parameter integer INDEX_BITS = 8,
    parameter integer WIDTH = 13
) (
    input  logic                  clk,
    input  logic                  write_enable,
    input  logic [INDEX_BITS-1:0] write_index,
    input  logic [WIDTH-1:0]      write_data,
    input  logic [INDEX_BITS-1:0] read_index,
    output logic [WIDTH-1:0]      read_data
);
    (* ram_style = "block" *) logic [WIDTH-1:0] storage [0:(1<<INDEX_BITS)-1];
    logic [WIDTH-1:0] stored, written;
    logic             same;
    always_ff @(posedge clk) begin
        if (write_enable) storage[write_index] <= write_data;
        stored  <= storage[read_index];
        written <= write_data;
        same    <= write_enable && write_index == read_index;
    end
    assign read_data = same ? written : stored;
endmodule

// (ku5p-x86, after sst1_fb_read_cache.sv of zSST) Read cache for one stream of 16-bit values of the frame buffer, colour or depth: 256 lines of 32 bytes.
// What is different from zSST's: it stays right while triangles write. Every write that leaves for the memory (sst1_fb_write_combine) comes here, too, and
// changes the line if it is resident; so nothing has to be thrown away between two triangles, and the second pass over a surface finds its depths here.
// Lines of 32 bytes instead of 64: a row of a triangle has 23 pixels on the average, half of a longer line was read for nothing.
//
//   lookup     in order, answered in order; a miss waits in a queue while later ones already start the fills of their lines. A hit waits there, too, when the
//              answer before it has not been taken (the pixel may wait for its texture): otherwise hits would stop the raster
//   fills      up to FILLS under way, in a ring: the memory of this card answers in the order of the requests. "Being filled" is a bit of the set (one fill of a
//              set at a time); the tag of a line is cleared when it is replaced and set when its last beat has come
//   update     a write in the clock after it has got its place in the order of the memory queue; no beat of a fill comes in that clock (the caller holds the
//              answers back and brings both on the same wires). The one who writes shows its line first: check_busy, a clock later, says that a fill of this
//              set is under way. It might bring the old value and has to be waited for; a fill that begins later brings the new one
//   invalidate_all   clears the tags in 256 clocks; as after a reset, lookups wait
module sst1_fb_cache #(
    parameter integer INDEX_BITS = 8,
    parameter integer FILLS = 8,
    parameter integer WAIT_COUNT = 64,
    parameter logic [3:0] TAG_PREFIX = 4'h4,
    parameter sst1_pkg::sst1_mem_source_t MEMORY_SOURCE = sst1_pkg::SST1_MEM_FB_COLOR
) (
    input  logic                    clk,
    input  logic                    reset_n,
    input  logic                    memory_enable,
    input  logic [39:0]             memory_base,
    input  logic [23:0]             memory_size,

    input  logic [23:0]             next_address,        // what lookup_address will be in the next clock
    input  logic                    lookup_valid,
    output logic                    lookup_ready,
    input  logic [23:0]             lookup_address,
    output logic                    response_valid,
    input  logic                    response_ready,
    output logic [15:0]             response_data,

    input  logic [23:4]             check_line,          // the next write, and in the clock before update_valid the one that has gone
    output logic                    check_busy,
    input  logic                    update_valid,
    input  logic [23:4]             update_line,
    input  logic [7:0]              update_strobe,       // a bit for 16
    input  logic [127:0]            write_data,          // of the update, or the answer of the memory
    input  logic                    invalidate_all,

    output logic                    mem_req_valid,
    input  logic                    mem_req_ready,
    output sst1_pkg::sst1_mem_req_t mem_req,
    input  logic                    mem_rsp_valid,       // a beat for this cache; always taken
    input  logic [7:0]              mem_rsp_tag,
    output logic                    idle,
    output sst1_pkg::sst1_cache_perf_events_t perf_events
);
    import sst1_pkg::*;
    localparam integer LINE_BITS = 5;
    localparam integer TAG_BITS  = 24 - LINE_BITS - INDEX_BITS;
    localparam integer FILL_BITS = $clog2(FILLS);
    localparam integer WAIT_BITS = $clog2(WAIT_COUNT);
    typedef logic [INDEX_BITS-1:0] index_t;
    typedef logic [23:LINE_BITS]   line_t;
    typedef struct packed { logic filling, resident; logic [TAG_BITS-1:0] tag; } entry_t;

    // ---- tags: a copy for each of the three that look ----
    logic   sweeping;
    index_t sweep_index;
    logic   tag_write;
    index_t tag_write_index;
    entry_t tag_write_data, live_entry, head_entry, update_entry;
    function automatic index_t index_of(input logic [23:0] address); return address[LINE_BITS +: INDEX_BITS]; endfunction

    // ---- lookups that wait: two registers in front of a memory ----
    logic [23:0]           wait_memory [0:WAIT_COUNT-1];
    logic [23:0]           wait_front, wait_second, wait_in, wait_front_next;       // {error, address without its lowest bit}
    logic [WAIT_BITS-1:0]  wait_head, wait_tail;
    logic [WAIT_BITS:0]    wait_count;
    logic                  wait_push, wait_pop, any_wait;
    wire  [23:0]           head_address = {wait_front[22:0], 1'b0};
    wire                   head_error   = wait_front[23];

    sst1_fb_tags #(.INDEX_BITS(INDEX_BITS), .WIDTH($bits(entry_t))) tags_live (
        .clk, .write_enable(tag_write), .write_index(tag_write_index), .write_data(tag_write_data), .read_index(index_of(next_address)), .read_data(live_entry));
    sst1_fb_tags #(.INDEX_BITS(INDEX_BITS), .WIDTH($bits(entry_t))) tags_head (
        .clk, .write_enable(tag_write), .write_index(tag_write_index), .write_data(tag_write_data), .read_index(index_of({wait_front_next[22:0], 1'b0})), .read_data(head_entry));
    sst1_fb_tags #(.INDEX_BITS(INDEX_BITS), .WIDTH($bits(entry_t))) tags_update (
        .clk, .write_enable(tag_write), .write_index(tag_write_index), .write_data(tag_write_data), .read_index(check_line[LINE_BITS +: INDEX_BITS]), .read_data(update_entry));

    // ---- data: two halves of a line, written by pixels ----
    (* ram_style = "block" *) logic [127:0] cache_data [0:(2<<INDEX_BITS)-1];
    logic [127:0]          cache_read_data;
    logic                  cache_read_enable;
    logic [INDEX_BITS:0]   cache_read_index, cache_write_index;
    logic [7:0]            cache_write_strobe;
    always_ff @(posedge clk) begin
        for (int b = 0; b < 16; b++) if (cache_write_strobe[b/2]) cache_data[cache_write_index][8*b +: 8] <= write_data[8*b +: 8];
        if (cache_read_enable) cache_read_data <= cache_data[cache_read_index];
    end

    // ---- fills: given out, asked for, answered, in this order ----
    (* ram_style = "distributed" *) line_t fill_line [0:FILLS-1];
    logic [FILL_BITS:0]    fill_given, fill_asked, fill_answered;
    logic                  fill_beat, fill_ends;
    line_t                 ask_line, answer_line;
    wire                   any_fill  = fill_given != fill_answered;
    wire                   fill_room = fill_given != {!fill_answered[FILL_BITS], fill_answered[FILL_BITS-1:0]};
    assign ask_line    = fill_line[fill_asked[FILL_BITS-1:0]];
    assign answer_line = fill_line[fill_answered[FILL_BITS-1:0]];

    logic                  live_hit, live_error, head_hit, update_hit, head_wants, live_wants, allocate;
    line_t                 allocation_line;
    logic                  slot_ready, replay, live, answer_error;
    logic [23:0]           scheduled;
    logic [2:0]            answer_offset;

    always_comb begin
        any_wait   = wait_count != 0;
        live_error = !memory_enable || {1'b0, lookup_address} + 25'd2 > {1'b0, memory_size};
        live_hit   = live_entry.resident && live_entry.tag == lookup_address[23 -: TAG_BITS];
        head_hit   = head_entry.resident && head_entry.tag == head_address[23 -: TAG_BITS];
        update_hit = update_entry.resident && update_entry.tag == update_line[23 -: TAG_BITS];
        check_busy = update_entry.filling;
        wait_in    = {live_error, lookup_address[23:1]};

        // the oldest one that waits comes first, then the one that arrives
        head_wants      = any_wait && !head_error && !head_hit && !head_entry.filling;
        live_wants      = lookup_valid && !live_error && !live_hit && !live_entry.filling;
        fill_ends       = mem_rsp_valid && fill_beat;
        allocate        = !sweeping && fill_room && (head_wants || live_wants) && !fill_ends;
        allocation_line = head_wants ? head_address[23:LINE_BITS] : lookup_address[23:LINE_BITS];

        slot_ready   = !response_valid || response_ready;
        replay       = slot_ready && !sweeping && any_wait && (head_error || head_hit);
        live         = slot_ready && !sweeping && !any_wait && lookup_valid && (live_error || live_hit);
        lookup_ready = !sweeping && wait_count < (WAIT_BITS+1)'(WAIT_COUNT);
        wait_push    = lookup_valid && lookup_ready && !live;
        wait_pop     = replay;
        scheduled    = any_wait ? head_address : lookup_address;
        cache_read_enable = live || replay;
        cache_read_index  = scheduled[4 +: INDEX_BITS+1];
        response_data     = answer_error ? 16'd0 : cache_read_data[{answer_offset, 4'd0} +: 16];

        mem_req_valid = fill_given != fill_asked;
        mem_req       = '0;
        mem_req.addr  = memory_base + {16'd0, ask_line, {LINE_BITS{1'b0}}};
        mem_req.beats = 8'd2;
        mem_req.tag   = {TAG_PREFIX, 4'(fill_asked[FILL_BITS-1:0])};
        mem_req.source      = MEMORY_SOURCE;
        mem_req.order_class = SST1_ORDER_RELAXED;

        cache_write_index  = update_valid ? update_line[4 +: INDEX_BITS+1] : {answer_line[LINE_BITS +: INDEX_BITS], fill_beat};
        cache_write_strobe = update_valid ? update_strobe & {8{update_hit}} : {8{mem_rsp_valid}};

        // the one write of the tags in a clock
        tag_write       = sweeping || fill_ends || allocate;
        tag_write_index = sweeping ? sweep_index : fill_ends ? answer_line[LINE_BITS +: INDEX_BITS] : allocation_line[LINE_BITS +: INDEX_BITS];
        tag_write_data  = '{filling: !sweeping && !fill_ends, resident: !sweeping && fill_ends, tag: answer_line[23 -: TAG_BITS]};

        idle = !any_wait && !any_fill && !response_valid;
        perf_events = '0;
        perf_events.lookup            = lookup_valid && lookup_ready;
        perf_events.hit               = perf_events.lookup && live_hit;
        perf_events.miss              = perf_events.lookup && !live_hit;
        perf_events.replay            = replay;
        perf_events.demand_allocation = allocate;
        perf_events.fill_request      = mem_req_valid && mem_req_ready;
        perf_events.fill_beat         = mem_rsp_valid;
        perf_events.invalidation      = invalidate_all;
        perf_events.wait_occupancy    = 7'(wait_count);
        perf_events.mshr_occupancy    = 5'(fill_given - fill_answered);
    end

    always_comb begin
        wait_front_next = wait_front;
        if (wait_push && (wait_count == 0 || (wait_pop && wait_count == 1))) wait_front_next = wait_in;
        else if (wait_pop) wait_front_next = wait_second;
    end
    always_ff @(posedge clk) begin
        if (live || replay) begin
            answer_error  <= any_wait ? head_error : live_error;
            answer_offset <= scheduled[3:1];
        end
        wait_front <= wait_front_next;
        if (wait_push && wait_count == (wait_pop ? 2 : 1)) wait_second <= wait_in;
        else if (wait_pop)                                 wait_second <= wait_memory[wait_head];
        wait_memory[wait_tail] <= wait_in;
        if (allocate) fill_line[fill_given[FILL_BITS-1:0]] <= allocation_line;

        if (!reset_n) begin
            sweeping <= 1'b1; sweep_index <= '0; response_valid <= 1'b0; wait_head <= '0; wait_tail <= '0; wait_count <= '0;
            fill_given <= '0; fill_asked <= '0; fill_answered <= '0; fill_beat <= 1'b0;
        end else begin
            if (sweeping) begin
                sweep_index <= sweep_index + 1'b1;
                if (&sweep_index) sweeping <= 1'b0;
            end
            if (invalidate_all) begin sweeping <= 1'b1; sweep_index <= '0; end
            if (live || replay) response_valid <= 1'b1;
            else if (response_ready) response_valid <= 1'b0;
            wait_count <= wait_count + (WAIT_BITS+1)'(wait_push) - (WAIT_BITS+1)'(wait_pop);
            if (wait_push && !(wait_count == 0 || wait_count == 1 || (wait_count == 2 && wait_pop))) wait_tail <= wait_tail + 1'b1;
            if (wait_pop && wait_count >= 3) wait_head <= wait_head + 1'b1;
            if (allocate) fill_given <= fill_given + 1'b1;
            if (mem_req_valid && mem_req_ready) fill_asked <= fill_asked + 1'b1;
            if (mem_rsp_valid) fill_beat <= !fill_beat;
            if (fill_ends) fill_answered <= fill_answered + 1'b1;
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (reset_n) begin
        if (invalidate_all && (any_fill || any_wait)) $fatal(1, "sst1_fb_cache: invalidated while lookups or fills are under way");
        if (mem_rsp_valid && (fill_answered == fill_asked || mem_rsp_tag != {TAG_PREFIX, 4'(fill_answered[FILL_BITS-1:0])})) $fatal(1, "sst1_fb_cache: an answer out of order");
        if (mem_rsp_valid && update_valid) $fatal(1, "sst1_fb_cache: an answer and an update in one clock");
    end
    logic [23:0] expected_address;
    always_ff @(posedge clk) begin
        expected_address <= next_address;
        if (reset_n && lookup_valid && index_of(lookup_address) != index_of(expected_address)) $fatal(1, "sst1_fb_cache: another lookup than the one announced");
    end
    property p_request_stable;
        @(posedge clk) disable iff (!reset_n) mem_req_valid && !mem_req_ready |=> mem_req_valid && $stable(mem_req);
    endproperty
    assert property (p_request_stable);
`endif
endmodule
