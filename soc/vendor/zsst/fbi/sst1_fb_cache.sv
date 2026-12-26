// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// (ku5p-x86, after sst1_fb_read_cache.sv of zSST) Read cache for one stream of 16-bit values of the frame buffer, colour or depth: 256 lines of 32 bytes.
// What is different from zSST's: it stays right while triangles write. Every write that leaves for the memory (sst1_fb_write_combine) comes here, too, and
// changes the line if it is resident; so nothing has to be thrown away between two triangles, and the second pass over a surface finds its depths here.
// Lines of 32 bytes instead of 64: a row of a triangle has 23 pixels on the average, half of a longer line was read for nothing.
//
//   lookup     in order, answered in order; a miss waits in a queue while later ones already start the fills of their lines. A hit waits there, too, when the
//              answer before it has not been taken (the pixel may wait for its texture): otherwise hits would stop the raster
//   fills      up to MSHR_COUNT, in any order. The tag of a line is cleared when it is replaced and set when its last beat has come
//   update     a write on its way to the memory, after it has got its place in the order of the memory queue. The one who writes first asks check_busy: a
//              fill of the same line that is under way would bring the old value; it has to be waited for. A fill that begins later brings the new one
//   epoch      invalidate_all gives the tags a new number instead of clearing them; the memory of the tags is swept when the numbers have been used up
module sst1_fb_cache #(
    parameter integer INDEX_BITS = 8,
    parameter integer MSHR_COUNT = 8,
    parameter integer WAIT_COUNT = 64,
    parameter logic [3:0] TAG_PREFIX = 4'h4,
    parameter sst1_pkg::sst1_mem_source_t MEMORY_SOURCE = sst1_pkg::SST1_MEM_FB_COLOR
) (
    input  logic                    clk,
    input  logic                    reset_n,
    input  logic                    memory_enable,
    input  logic [39:0]             memory_base,
    input  logic [23:0]             memory_size,

    input  logic                    lookup_valid,
    output logic                    lookup_ready,
    input  logic [23:0]             lookup_address,
    output logic                    response_valid,
    input  logic                    response_ready,
    output logic [15:0]             response_data,

    input  logic                    update_valid,        // held until update_ready
    output logic                    update_ready,
    input  logic [23:4]             update_line,
    input  logic [127:0]            update_data,
    input  logic [15:0]             update_strobe,
    input  logic [23:4]             check_line,
    output logic                    check_busy,
    input  logic                    invalidate_all,

    output logic                    mem_req_valid,
    input  logic                    mem_req_ready,
    output sst1_pkg::sst1_mem_req_t mem_req,
    input  logic                    mem_rsp_valid,
    output logic                    mem_rsp_ready,
    input  sst1_pkg::sst1_mem_rsp_t mem_rsp,
    output logic                    idle,
    output sst1_pkg::sst1_cache_perf_events_t perf_events
);
    import sst1_pkg::*;
    localparam integer LINE_BITS  = 5;
    localparam integer LINE_COUNT = 1 << INDEX_BITS;
    localparam integer TAG_BITS   = 24 - LINE_BITS - INDEX_BITS;
    localparam integer MSHR_BITS  = $clog2(MSHR_COUNT);
    localparam integer WAIT_BITS  = $clog2(WAIT_COUNT);
    localparam integer EPOCH_BITS = 4;
    typedef logic [INDEX_BITS-1:0] index_t;
    typedef logic [23:LINE_BITS]   line_t;

    // ---- tags: a copy for each of the three that look (LUTRAM), one write a clock ----
    logic [EPOCH_BITS-1:0]          epoch;                                   // 1 .. 15; 0 is never valid
    logic                           sweeping;
    index_t                         sweep_index;
    logic                           tag_write;
    index_t                         tag_write_index;
    logic [EPOCH_BITS+TAG_BITS-1:0] tag_write_data;
    (* ram_style = "distributed" *) logic [EPOCH_BITS+TAG_BITS-1:0] tags_live [0:LINE_COUNT-1], tags_head [0:LINE_COUNT-1], tags_update [0:LINE_COUNT-1];
    always_ff @(posedge clk)
        if (tag_write) begin
            tags_live[tag_write_index]   <= tag_write_data;
            tags_head[tag_write_index]   <= tag_write_data;
            tags_update[tag_write_index] <= tag_write_data;
        end
    function automatic index_t index_of(input logic [23:0] address); return address[LINE_BITS +: INDEX_BITS]; endfunction

    // ---- data: two halves of a line, bytes writable ----
    (* ram_style = "block" *) logic [127:0] cache_data [0:2*LINE_COUNT-1];
    logic [127:0]          cache_read_data, cache_write_data;
    logic                  cache_read_enable;
    logic [INDEX_BITS:0]   cache_read_index, cache_write_index;
    logic [15:0]           cache_write_strobe;
    always_ff @(posedge clk) begin
        for (int b = 0; b < 16; b++) if (cache_write_strobe[b]) cache_data[cache_write_index][8*b +: 8] <= cache_write_data[8*b +: 8];
        if (cache_read_enable) cache_read_data <= cache_data[cache_read_index];
    end

    // ---- lookups that wait: two registers in front of a memory ----
    logic [24:0]           wait_memory [0:WAIT_COUNT-1];
    logic [24:0]           wait_front, wait_second, wait_in;
    logic [WAIT_BITS-1:0]  wait_head, wait_tail;
    logic [WAIT_BITS:0]    wait_count;
    logic                  wait_push, wait_pop, any_wait;

    logic                  mshr_valid [0:MSHR_COUNT-1], mshr_issued [0:MSHR_COUNT-1], mshr_beat [0:MSHR_COUNT-1];
    line_t                 mshr_line [0:MSHR_COUNT-1];
    logic [MSHR_BITS-1:0]  free_mshr, issue_mshr, issue_hold, selected, answer;
    logic                  free_found, issue_found, issue_hold_valid, any_mshr;
    logic                  live_hit, live_error, head_hit, update_hit, head_active, live_active, head_wants, live_wants, allocation, allocate, fill_ends;
    line_t                 allocation_line;
    logic                  slot_ready, replay, live, answer_error;
    logic [23:0]           scheduled;
    logic [3:0]            answer_offset;
    logic [4:0]            occupancy;

    always_comb begin
        any_wait    = wait_count != 0;
        live_error  = !memory_enable || {1'b0, lookup_address} + 25'd2 > {1'b0, memory_size};
        live_hit    = tags_live[index_of(lookup_address)] == {epoch, lookup_address[23 -: TAG_BITS]};
        head_hit    = tags_head[index_of(wait_front[23:0])] == {epoch, wait_front[23 -: TAG_BITS]};
        update_hit  = tags_update[update_line[LINE_BITS +: INDEX_BITS]] == {epoch, update_line[23 -: TAG_BITS]};
        wait_in     = {live_error, lookup_address};

        free_found = 1'b0; free_mshr = '0; issue_found = 1'b0; issue_mshr = '0; any_mshr = 1'b0; occupancy = '0;
        head_active = 1'b0; live_active = 1'b0; check_busy = 1'b0;
        for (int m = 0; m < MSHR_COUNT; m++) begin
            any_mshr  = any_mshr || mshr_valid[m];
            occupancy = occupancy + 5'(mshr_valid[m]);
            if (!mshr_valid[m] && !free_found) begin free_found = 1'b1; free_mshr = MSHR_BITS'(m); end
            if (mshr_valid[m] && !mshr_issued[m] && !issue_found) begin issue_found = 1'b1; issue_mshr = MSHR_BITS'(m); end
            // (one fill a set: the line itself, or another one that would come into the same place)
            if (mshr_valid[m] && mshr_line[m][LINE_BITS +: INDEX_BITS] == index_of(wait_front[23:0])) head_active = 1'b1;
            if (mshr_valid[m] && mshr_line[m][LINE_BITS +: INDEX_BITS] == index_of(lookup_address))   live_active = 1'b1;
            if (mshr_valid[m] && mshr_line[m] == check_line[23:LINE_BITS]) check_busy = 1'b1;
        end

        // the oldest one that waits comes first, then the one that arrives
        head_wants      = any_wait && !wait_front[24] && !head_hit && !head_active;
        live_wants      = lookup_valid && !live_error && !live_hit && !live_active;
        allocation      = !sweeping && free_found && (head_wants || live_wants);
        allocation_line = head_wants ? wait_front[23:LINE_BITS] : lookup_address[23:LINE_BITS];

        slot_ready   = !response_valid || response_ready;
        replay       = slot_ready && !sweeping && any_wait && (wait_front[24] || head_hit);
        live         = slot_ready && !sweeping && !any_wait && lookup_valid && (live_error || live_hit);
        lookup_ready = !sweeping && wait_count < (WAIT_BITS+1)'(WAIT_COUNT);
        wait_push    = lookup_valid && lookup_ready && !live;
        wait_pop     = replay;
        scheduled    = replay ? wait_front[23:0] : lookup_address;
        cache_read_enable = live || replay;
        cache_read_index  = scheduled[4 +: INDEX_BITS+1];
        response_data     = answer_error ? 16'd0 : 16'(cache_read_data >> {answer_offset[3:1], 4'd0});

        selected      = issue_hold_valid ? issue_hold : issue_mshr;
        mem_req_valid = issue_hold_valid || issue_found;
        mem_req       = '0;
        mem_req.addr  = memory_base + {16'd0, mshr_line[selected], {LINE_BITS{1'b0}}};
        mem_req.beats = 8'd2;
        mem_req.tag   = {TAG_PREFIX, 4'(selected)};
        mem_req.source      = MEMORY_SOURCE;
        mem_req.order_class = SST1_ORDER_RELAXED;

        answer        = mem_rsp.tag[MSHR_BITS-1:0];
        mem_rsp_ready = mem_rsp.tag[7:4] == TAG_PREFIX && mshr_valid[answer] && mshr_issued[answer];
        fill_ends     = mem_rsp_valid && mem_rsp_ready && mshr_beat[answer];

        // the write port of the data: a beat of a fill first, then an update
        update_ready       = !(mem_rsp_valid && mem_rsp_ready);
        cache_write_index  = update_ready ? update_line[4 +: INDEX_BITS+1] : {mshr_line[answer][LINE_BITS +: INDEX_BITS], mshr_beat[answer]};
        cache_write_data   = update_ready ? update_data : mem_rsp.rdata;
        cache_write_strobe = !update_ready ? 16'hFFFF : update_valid && update_hit ? update_strobe : 16'd0;

        // the write port of the tags
        allocate        = allocation && !fill_ends;
        tag_write       = sweeping || fill_ends || allocate;
        tag_write_index = sweeping ? sweep_index : fill_ends ? mshr_line[answer][LINE_BITS +: INDEX_BITS] : allocation_line[LINE_BITS +: INDEX_BITS];
        tag_write_data  = !sweeping && fill_ends ? {epoch, mshr_line[answer][23 -: TAG_BITS]} : '0;

        idle = !any_wait && !any_mshr && !response_valid;
        perf_events = '0;
        perf_events.lookup            = lookup_valid && lookup_ready;
        perf_events.hit               = perf_events.lookup && live_hit;
        perf_events.miss              = perf_events.lookup && !live_hit;
        perf_events.replay            = replay;
        perf_events.demand_allocation = allocate;
        perf_events.fill_request      = mem_req_valid && mem_req_ready;
        perf_events.fill_beat         = mem_rsp_valid && mem_rsp_ready;
        perf_events.invalidation      = invalidate_all;
        perf_events.wait_occupancy    = 7'(wait_count);
        perf_events.mshr_occupancy    = occupancy;
    end

    always_ff @(posedge clk) begin
        if (live || replay) begin
            answer_error  <= replay ? wait_front[24] : live_error;
            answer_offset <= scheduled[3:0];
        end
        case ({wait_push, wait_pop})
            2'b10:
                if (wait_count == 0)      wait_front <= wait_in;
                else if (wait_count == 1) wait_second <= wait_in;
                else                      wait_memory[wait_tail] <= wait_in;
            2'b01: begin
                wait_front  <= wait_second;
                wait_second <= wait_memory[wait_head];
            end
            2'b11: begin
                wait_front  <= wait_count == 1 ? wait_in : wait_second;
                wait_second <= wait_count == 2 ? wait_in : wait_memory[wait_head];
                if (wait_count > 2) wait_memory[wait_tail] <= wait_in;
            end
            default: ;
        endcase
        if (allocate) begin mshr_line[free_mshr] <= allocation_line; mshr_beat[free_mshr] <= 1'b0; end
        if (mem_rsp_valid && mem_rsp_ready) mshr_beat[answer] <= 1'b1;

        if (!reset_n) begin
            epoch <= EPOCH_BITS'(1); sweeping <= 1'b1; sweep_index <= '0;
            response_valid <= 1'b0; wait_head <= '0; wait_tail <= '0; wait_count <= '0; issue_hold_valid <= 1'b0; issue_hold <= '0;
            for (int m = 0; m < MSHR_COUNT; m++) begin mshr_valid[m] <= 1'b0; mshr_issued[m] <= 1'b0; end
        end else begin
            if (sweeping) begin
                sweep_index <= sweep_index + 1'b1;
                if (&sweep_index) sweeping <= 1'b0;
            end
            if (invalidate_all) begin
                epoch <= &epoch ? EPOCH_BITS'(1) : epoch + 1'b1;
                if (&epoch) begin sweeping <= 1'b1; sweep_index <= '0; end
            end
            if (live || replay) response_valid <= 1'b1;
            else if (response_ready) response_valid <= 1'b0;
            wait_count <= wait_count + (WAIT_BITS+1)'(wait_push) - (WAIT_BITS+1)'(wait_pop);
            if (wait_push && !(wait_count == 0 || (wait_count == 1) || (wait_count == 2 && wait_pop))) wait_tail <= wait_tail + 1'b1;
            if (wait_pop && wait_count >= 3) wait_head <= wait_head + 1'b1;
            if (allocate) begin mshr_valid[free_mshr] <= 1'b1; mshr_issued[free_mshr] <= 1'b0; end
            if (!issue_hold_valid && issue_found && !mem_req_ready) begin issue_hold_valid <= 1'b1; issue_hold <= issue_mshr; end
            if (mem_req_valid && mem_req_ready) begin mshr_issued[selected] <= 1'b1; issue_hold_valid <= 1'b0; end
            if (fill_ends) begin mshr_valid[answer] <= 1'b0; mshr_issued[answer] <= 1'b0; end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (reset_n) begin
        if (invalidate_all && (any_mshr || any_wait)) $fatal(1, "sst1_fb_cache: invalidated while lookups or fills are under way");
        if (mem_rsp_valid && mem_rsp.tag[7:4] == TAG_PREFIX && !mem_rsp_ready) $fatal(1, "sst1_fb_cache: an answer that nobody has asked for");
    end
    property p_request_stable;
        @(posedge clk) disable iff (!reset_n) mem_req_valid && !mem_req_ready |=> mem_req_valid && $stable(mem_req);
    endproperty
    assert property (p_request_stable);
`endif
endmodule
