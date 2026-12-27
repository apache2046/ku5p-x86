// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// (ku5p-x86) What the texture cache knows of one set, in block RAM: read one clock ahead (the address of the lookup that comes next), written in four parts.
// Read and written in the same clock: the old contents, the cache then looks at the write itself.
module sst1_texture_tag_ram (
    input  logic        clk,
    input  logic [3:0]  write_enable,             // way 0, way 1, being filled, next victim
    input  logic [7:0]  write_address,
    input  logic [35:0] write_data,
    input  logic [7:0]  read_address,
    output logic [35:0] read_data
);
    (* ram_style = "block" *) logic [35:0] storage [0:255];

    always_ff @(posedge clk) begin
        for (int part = 0; part < 4; part++)
            if (write_enable[part])
                storage[write_address][part*9 +: 9] <= write_data[part*9 +: 9];
        read_data <= storage[read_address];
    end
endmodule

// Two-way, four-read texture cache with coalescing miss contexts.  A
// lookup that misses is parked in a replay queue while independent resident
// lookups continue.  Unique 64-byte lines are allocated to tagged MSHRs and
// may complete out of request order; lookup results retain their caller ID.
// (ku5p-x86) 32 KB instead of 8, and the set is the line number folded once: a texture lies row after row, so with the plain number a walk along T met only
// every fourth set or fewer and read each line again for each pixel (measured in frames of Unreal and Unreal Tournament: 6 .. 18 bytes read for a sample, now
// 0.8 .. 1.8). At most two of the four lines of a bilinear sample share a set: tried for every base, width, height and texel size.
// Without the prefetch of zSST and without its second look at the waiting lookups: neither made any of the recorded frames faster, both cost tag ports.
// The tag of a line that is replaced is cleared at once, so nothing has to look at the fills under way to know what is resident.
// (ku5p-x86) Area: the tags are in block RAM, one for each of the eight addresses that are looked at. The caller therefore shows the addresses of its next lookup
// (next_address) one clock ahead, and all addresses come folded: {tag, set, byte of the line}. "Being filled" is a bit of the set (one fill of a set at a time),
// so no address is compared with those of the fills. voodoo_mem never reports an error, so there is nothing for failed fills.
module sst1_texture_cache #(
    parameter integer MSHR_COUNT = 8,
    parameter integer WAIT_COUNT = 64
) (
    input  logic                    clk,
    input  logic                    reset_n,
    input  logic                    memory_enable,
    input  logic [39:0]             memory_base,
    input  logic [23:0]             memory_size,
    input  logic [21:0]             next_address [0:3],
    input  logic                    lookup_valid,
    output logic                    lookup_ready,
    input  logic [3:0]              lookup_mask,
    input  logic [21:0]             lookup_address [0:3],
    input  logic [7:0]              lookup_id,
    output logic                    response_valid,
    output logic [15:0]             response_texel [0:3],
    output logic [7:0]              response_id,
    output logic                    response_error,
    input  logic                    invalidate_valid,
    input  logic [7:0]              invalidate_set,
    output logic                    mem_req_valid,
    input  logic                    mem_req_ready,
    output sst1_pkg::sst1_mem_req_t mem_req,
    input  logic                    mem_rsp_valid,
    output logic                    mem_rsp_ready,
    input  sst1_pkg::sst1_mem_rsp_t mem_rsp,
    output logic                    initializing,    // 256 clocks after a reset: the caller clears its tables with the same count
    output logic [7:0]              init_index,
    output logic                    idle,
    output sst1_pkg::sst1_cache_perf_events_t perf_events
);
    import sst1_pkg::*;

    localparam integer LINE_BITS = 6;
    localparam integer BEATS_PER_LINE = 4;
    localparam integer MSHR_BITS = $clog2(MSHR_COUNT);
    localparam integer WAIT_BITS = $clog2(WAIT_COUNT);
    localparam integer WAIT_PAYLOAD_BITS = 101;

    typedef struct packed { logic valid; logic [7:0] tag; } way_t;

    // Eight addresses: 0-3 the lookup that arrives, 4-7 the oldest one that waits
    logic [21:0] port_next [0:7], port_address [0:7];
    logic [35:0] tag_data [0:7];
    logic [7:0] port_fill, port_victim, port_same_set, port_same_tag;
    logic [1:0] port_hit [0:7], port_resident [0:7];

    logic [3:0] tag_write_enable;
    logic [7:0] tag_write_set, tag_write_tag;
    logic tag_write_resident, tag_write_fill, tag_write_victim;
    logic [3:0] written_part;                        // the write of the clock before
    logic written_resident, written_fill, written_victim;

    // The oldest waiting lookup and the one behind it are in registers (the
    // second either straight from the caller or from the block RAM with the rest)
    (* ram_style = "block" *) logic [WAIT_PAYLOAD_BITS-1:0] wait_memory [0:WAIT_COUNT-1];
    logic [WAIT_PAYLOAD_BITS-1:0] wait_front_payload, wait_front_next;
    logic [WAIT_PAYLOAD_BITS-1:0] wait_second_direct, wait_second_stored, wait_second;
    logic [WAIT_PAYLOAD_BITS-1:0] wait_push_payload;
    logic wait_second_is_stored, wait_take_new, wait_take_second, wait_read;
    logic wait_front_error;
    logic [3:0] wait_front_mask;
    logic [21:0] wait_front_address [0:3];
    logic [7:0] wait_front_id;
    logic [WAIT_BITS-1:0] wait_head, wait_tail;
    logic [WAIT_BITS:0] wait_count;
    logic [3:0] head_hit;
    logic head_all_hit;
    logic wait_push, wait_pop;

    logic mshr_valid [0:MSHR_COUNT-1];
    logic mshr_issued [0:MSHR_COUNT-1];
    (* ram_style = "distributed" *) logic [16:0] mshr_line [0:MSHR_COUNT-1];   // way, tag, set
    logic [16:0] issue_line, response_line;
    logic [1:0] response_beat;                       // the beats of a line come one after the other
    logic allocate, tag_port_free, fill_ends;

    logic [3:0] live_hit;
    logic live_all_hit, live_range_error;
    logic free_mshr_found;
    logic [MSHR_BITS-1:0] free_mshr;
    logic issue_mshr_found;
    logic [MSHR_BITS-1:0] issue_mshr;
    logic [7:0] allocation_wanted, allocation_select;
    logic allocation_found;
    logic [15:0] allocation_line;
    logic [1:0] allocation_resident;
    logic allocation_victim, allocation_way;
    logic schedule_live, schedule_replay;
    logic scheduled_error;
    logic [7:0] scheduled_id;
    logic [21:0] scheduled_address [0:3];
    logic [3:0] scheduled_way;

    logic cache_read_enable, cache_write_enable;
    logic [15:0] cache_read_data [0:3];
    logic [3:0] response_odd;
    logic response_valid_reg, response_error_reg;
    logic [7:0] response_id_reg;

    logic [MSHR_BITS-1:0] response_mshr;
    logic any_wait, any_mshr;
    logic [4:0] mshr_occupancy;

    integer comb_port, comb_mshr, seq_port, reset_mshr;

    initial begin
        if ((MSHR_COUNT & (MSHR_COUNT - 1)) != 0 || MSHR_COUNT > 16)
            $error("MSHR_COUNT must be a power of two no larger than 16");
        if ((WAIT_COUNT & (WAIT_COUNT - 1)) != 0)
            $error("WAIT_COUNT must be a power of two");
    end

    // ---- tags ----
    always_comb
        for (int p = 0; p < 4; p++) begin
            port_next[p] = next_address[p];
            port_next[p + 4] = wait_front_next[12 + p*22 +: 22];
            port_address[p] = lookup_address[p];
            port_address[p + 4] = wait_front_address[p];
        end

    for (genvar p = 0; p < 8; p++) begin : tag_ports
        sst1_texture_tag_ram tag_ram (
            .clk, .write_enable(tag_write_enable), .write_address(tag_write_set),
            .write_data({8'd0, tag_write_victim, 8'd0, tag_write_fill, {2{tag_write_resident, tag_write_tag}}}),
            .read_address(port_next[p][13:6]), .read_data(tag_data[p])
        );
        always_ff @(posedge clk) begin
            port_same_set[p] <= tag_write_set == port_next[p][13:6];
            port_same_tag[p] <= tag_write_tag == port_next[p][21:14];
        end
        always_comb begin
            for (int w = 0; w < 2; w++) begin
                automatic way_t entry = way_t'(tag_data[p][w*9 +: 9]);
                port_resident[p][w] = port_same_set[p] && written_part[w] ? written_resident : entry.valid;
                port_hit[p][w] = port_same_set[p] && written_part[w] ? written_resident && port_same_tag[p] :
                                 entry.valid && entry.tag == port_address[p][21:14];
            end
            port_fill[p] = port_same_set[p] && written_part[2] ? written_fill : tag_data[p][18];
            port_victim[p] = port_same_set[p] && written_part[3] ? written_victim : tag_data[p][27];
        end
    end
    always_ff @(posedge clk) begin
        written_part <= tag_write_enable;
        written_resident <= tag_write_resident;
        written_fill <= tag_write_fill;
        written_victim <= tag_write_victim;
    end

    // One write of a set in a clock: cleared after a reset, an upload of
    // texels (nothing is under way then), the end of a fill, or a line given
    // to a new fill.
    always_comb begin
        tag_write_enable = 4'b0000;
        tag_write_set = allocation_line[7:0];
        tag_write_tag = response_line[15:8];
        tag_write_resident = 1'b0;
        tag_write_fill = 1'b0;
        tag_write_victim = 1'b0;
        if (initializing) begin
            tag_write_set = init_index;
            tag_write_enable = 4'b1111;
        end else if (invalidate_valid) begin
            tag_write_set = invalidate_set;
            tag_write_enable = 4'b0011;
        end else if (fill_ends) begin
            tag_write_set = response_line[7:0];
            tag_write_enable = {2'b01, response_line[16], !response_line[16]};
            tag_write_resident = 1'b1;
        end else if (allocate) begin
            tag_write_enable = {2'b11, allocation_way, !allocation_way};
            tag_write_fill = 1'b1;
            tag_write_victim = !allocation_way;
        end
    end
    assign fill_ends = mem_rsp_valid && mem_rsp_ready &&
                       (mem_rsp.last || response_beat == 2'(BEATS_PER_LINE-1));
    assign tag_port_free = !initializing && !invalidate_valid && !fill_ends;
    assign allocate = allocation_found && free_mshr_found && tag_port_free;

    // ---- data: four copies, one halfword of each in a clock ----
    for (genvar p = 0; p < 4; p++) begin : g_cache_ram
        sst1_texture_cache_ram ram (
            .clk, .write_enable(cache_write_enable),
            .write_address({response_line[16], response_line[7:0], response_beat}), .write_data(mem_rsp.rdata),
            .read_enable(cache_read_enable),
            .read_address({scheduled_way[p], scheduled_address[p][13:1]}),
            .read_data(cache_read_data[p])
        );
        // (the upper byte only matters for 16-bit texels, and these are even)
        assign response_texel[p] = response_error_reg ? 16'd0 :
            {cache_read_data[p][15:8], response_odd[p] ? cache_read_data[p][15:8] : cache_read_data[p][7:0]};
    end

    // ---- the lookup that arrives, and the oldest one that waits ----
    assign wait_front_id = wait_front_payload[7:0];
    assign wait_front_mask = wait_front_payload[11:8];
    for (genvar p = 0; p < 4; p++) begin : g_wait_address
        assign wait_front_address[p] = wait_front_payload[12 + p*22 +: 22];
    end
    assign wait_front_error = wait_front_payload[100];

    always_comb begin
        live_range_error = !memory_enable;
        for (comb_port = 0; comb_port < 4; comb_port = comb_port + 1) begin
            live_hit[comb_port] = !lookup_mask[comb_port] || |port_hit[comb_port];
            if (lookup_mask[comb_port] &&
                ({2'd0, lookup_address[comb_port][21:14],
                  lookup_address[comb_port][13:6] ^ lookup_address[comb_port][21:14],
                  {LINE_BITS{1'b0}}} + 24'd64 > memory_size))
                live_range_error = 1'b1;
        end
        live_all_hit = &live_hit;
        wait_push_payload = {live_range_error, lookup_address[3],
                             lookup_address[2], lookup_address[1],
                             lookup_address[0], lookup_mask, lookup_id};

        any_wait = wait_count != 0;
        head_all_hit = 1'b1;
        for (comb_port = 0; comb_port < 4; comb_port = comb_port + 1) begin
            head_hit[comb_port] = !wait_front_mask[comb_port] ||
                                  |port_hit[comb_port + 4];
            head_all_hit = head_all_hit && head_hit[comb_port];
        end

        free_mshr_found = 1'b0;
        free_mshr = '0;
        issue_mshr_found = 1'b0;
        issue_mshr = '0;
        any_mshr = 1'b0;
        mshr_occupancy = '0;
        for (comb_mshr = 0; comb_mshr < MSHR_COUNT; comb_mshr = comb_mshr + 1) begin
            any_mshr = any_mshr || mshr_valid[comb_mshr];
            if (mshr_valid[comb_mshr])
                mshr_occupancy = mshr_occupancy + 1'b1;
            if (!mshr_valid[comb_mshr] && !free_mshr_found) begin
                free_mshr_found = 1'b1;
                free_mshr = MSHR_BITS'(comb_mshr);
            end
            if (mshr_valid[comb_mshr] && !mshr_issued[comb_mshr] &&
                !issue_mshr_found) begin
                issue_mshr_found = 1'b1;
                issue_mshr = MSHR_BITS'(comb_mshr);
            end
        end

        // A line to fetch: first those the oldest waiting lookup needs. Once
        // they are under way the lookup that arrives, already on its way into
        // the replay queue in this clock, shows independent lines.  Only one
        // fill of a set (two ways) is in flight at a time: an older response
        // could overwrite the newer line or its tag.
        for (comb_port = 0; comb_port < 4; comb_port = comb_port + 1) begin
            allocation_wanted[comb_port] =
                any_wait && !wait_front_error && wait_front_mask[comb_port] &&
                port_hit[comb_port + 4] == 2'b00 && !port_fill[comb_port + 4];
            allocation_wanted[comb_port + 4] =
                !initializing && lookup_valid && !live_range_error && lookup_mask[comb_port] &&
                port_hit[comb_port] == 2'b00 && !port_fill[comb_port];
        end
        allocation_select = allocation_wanted & (~allocation_wanted + 8'd1);
        allocation_found = |allocation_wanted;
        allocation_line = '0;
        allocation_resident = '0;
        allocation_victim = 1'b0;
        for (comb_port = 0; comb_port < 8; comb_port = comb_port + 1)
            if (allocation_select[comb_port]) begin
                allocation_line = allocation_line | port_address[comb_port ^ 4][21:LINE_BITS];
                allocation_resident = allocation_resident | port_resident[comb_port ^ 4];
                allocation_victim = allocation_victim | port_victim[comb_port ^ 4];
            end
        allocation_way = allocation_resident[0] && (!allocation_resident[1] || allocation_victim);

        // (the caller always takes the answer)
        schedule_replay = !initializing && any_wait &&
                          (wait_front_error || head_all_hit);
        schedule_live = !initializing && !schedule_replay &&
                        lookup_valid && live_all_hit;
        lookup_ready = !initializing &&
                       (live_all_hit ? !schedule_replay :
                                       wait_count < WAIT_COUNT);
        wait_push = lookup_valid && lookup_ready && !live_all_hit;
        wait_pop = schedule_replay;

        scheduled_error = schedule_replay && wait_front_error;
        scheduled_id = schedule_replay ? wait_front_id : lookup_id;
        for (comb_port = 0; comb_port < 4; comb_port = comb_port + 1) begin
            scheduled_address[comb_port] = schedule_replay ? wait_front_address[comb_port] : lookup_address[comb_port];
            scheduled_way[comb_port] = schedule_replay ? port_hit[comb_port + 4][1] : port_hit[comb_port][1];
        end
        cache_read_enable = (schedule_live || schedule_replay) && !scheduled_error;

        mem_req_valid = issue_mshr_found;
        mem_req = '0;
        mem_req.addr = memory_base +
                       {18'd0, issue_line[15:8], issue_line[7:0] ^ issue_line[15:8],
                        {LINE_BITS{1'b0}}};
        mem_req.beats = 8'(BEATS_PER_LINE);
        mem_req.tag = 8'h90 | 8'(issue_mshr);
        mem_req.source = SST1_MEM_TEXTURE;
        mem_req.order_class = SST1_ORDER_RELAXED;

        response_mshr = mem_rsp.tag[MSHR_BITS-1:0];
        mem_rsp_ready = mshr_valid[response_mshr] && mshr_issued[response_mshr];
        cache_write_enable = mem_rsp_valid && mem_rsp_ready;

        response_valid = response_valid_reg;
        response_error = response_error_reg;
        response_id = response_id_reg;
        idle = !initializing && !any_wait && !any_mshr &&
               !response_valid_reg;
    end
    assign issue_line = mshr_line[issue_mshr];
    assign response_line = mshr_line[response_mshr];

    // ---- the queue of waiting lookups ----
    assign wait_take_new = wait_push && (wait_count == 0 || (wait_pop && wait_count == 1));
    assign wait_take_second = wait_pop && wait_count >= 2;
    assign wait_read = wait_pop && wait_count >= 3;
    assign wait_second = wait_second_is_stored ? wait_second_stored : wait_second_direct;
    assign wait_front_next = wait_take_new ? wait_push_payload : wait_take_second ? wait_second : wait_front_payload;

    always_ff @(posedge clk) begin
        wait_front_payload <= wait_front_next;
        if (wait_count == (wait_pop ? 2 : 1))
            wait_second_direct <= wait_push_payload;
        wait_memory[wait_tail] <= wait_push_payload;
        if (wait_read)
            wait_second_stored <= wait_memory[wait_head];
        if (wait_read)
            wait_second_is_stored <= 1'b1;
        else if (wait_push && wait_count == (wait_pop ? 2 : 1))
            wait_second_is_stored <= 1'b0;
        if (allocate)
            mshr_line[free_mshr] <= {allocation_way, allocation_line};
        if (schedule_live || schedule_replay) begin
            response_error_reg <= scheduled_error;
            response_id_reg <= scheduled_id;
            for (seq_port = 0; seq_port < 4; seq_port = seq_port + 1)
                response_odd[seq_port] <= scheduled_address[seq_port][0];
        end

        if (!reset_n) begin
            initializing <= 1'b1;
            init_index <= '0;
            response_valid_reg <= 1'b0;
            response_beat <= '0;
            wait_head <= '0;
            wait_tail <= '0;
            wait_count <= '0;
            for (reset_mshr = 0; reset_mshr < MSHR_COUNT; reset_mshr = reset_mshr + 1) begin
                mshr_valid[reset_mshr] <= 1'b0;
                mshr_issued[reset_mshr] <= 1'b0;
            end
        end else begin
            if (initializing) begin
                init_index <= init_index + 1'b1;
                if (&init_index)
                    initializing <= 1'b0;
            end

            response_valid_reg <= schedule_live || schedule_replay;

            wait_count <= wait_count + (WAIT_BITS+1)'(wait_push) - (WAIT_BITS+1)'(wait_pop);
            if (wait_push && !(wait_count == 0 || wait_count == (wait_pop ? 2 : 1) || (wait_pop && wait_count == 1)))
                wait_tail <= wait_tail + 1'b1;
            if (wait_read)
                wait_head <= wait_head + 1'b1;

            if (allocate) begin
                mshr_valid[free_mshr] <= 1'b1;
                mshr_issued[free_mshr] <= 1'b0;
            end
            if (mem_req_valid && mem_req_ready)
                mshr_issued[issue_mshr] <= 1'b1;
            if (mem_rsp_valid && mem_rsp_ready)
                response_beat <= response_beat + 1'b1;
            if (fill_ends) begin
                mshr_valid[response_mshr] <= 1'b0;
                mshr_issued[response_mshr] <= 1'b0;
                response_beat <= '0;
            end
        end
    end

    // Keep instrumentation out of the request-selection cone. In particular,
    // invalidate_valid is derived from an accepted upload request; placing it
    // in the large cache combinational block creates a false ready/valid loop
    // even though invalidation cannot affect the request being issued.
    always_comb begin
        perf_events = '0;
        perf_events.lookup = lookup_valid && lookup_ready;
        perf_events.hit = perf_events.lookup && live_all_hit;
        perf_events.miss = perf_events.lookup && !live_all_hit;
        perf_events.replay = schedule_replay;
        perf_events.demand_allocation = allocate;
        perf_events.fill_request = mem_req_valid && mem_req_ready;
        perf_events.fill_beat = mem_rsp_valid && mem_rsp_ready;
        perf_events.fill_error = perf_events.fill_beat && mem_rsp.error;
        perf_events.invalidation = invalidate_valid;
        perf_events.wait_occupancy = 7'(wait_count);
        perf_events.mshr_occupancy = mshr_occupancy;
    end

`ifndef SYNTHESIS
    logic [MSHR_BITS-1:0] line_mshr;
    always_ff @(posedge clk)
        if (reset_n) begin
            if (invalidate_valid && any_mshr) $error("texels change while a line is under way");
            if (mem_rsp_valid && mem_rsp_ready && mem_rsp.error) $error("the memory has reported an error");
            if (mem_rsp_valid && mem_rsp_ready) line_mshr <= response_mshr;
            if (mem_rsp_valid && mem_rsp_ready && response_beat != 0 && response_mshr != line_mshr) $error("the beats of two lines are mixed");
        end
`endif
endmodule
