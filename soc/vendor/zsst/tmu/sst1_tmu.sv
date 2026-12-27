// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// One-TREX TMU with an elastic, in-order retirement pipeline. Samples reserve
// a reorder entry before entering the fixed-latency perspective/LOD front end.
// Cache requests and responses carry that entry ID, allowing resident hits to
// run at one sample per clock while delayed misses remain correctly ordered.
// (ku5p-x86) Area: nothing of an entry is in registers any more. Up to the cache the samples stay in order, so three pointers say how far each one is; every
// table has one place that writes it (LUT RAM), or is read a clock ahead (block RAM).
module sst1_tmu #(
    parameter integer ROB_DEPTH = 64
) (
    input  logic                             clk,
    input  logic                             reset_n,
    input  logic                             memory_enable,
    input  logic                             exact_lod,          // the exact texel-gradient LOD (sst1_tmu_front_staged)
    input  logic [39:0]                      memory_base,
    input  logic [23:0]                      memory_size,

    input  logic                             command_valid,
    output logic                             command_ready,
    input  sst1_pkg::sst1_texture_command_t command,
    input  logic                             sample_valid,
    output logic                             sample_ready,
    input  sst1_pkg::sst1_texture_sample_t  sample,
    output logic                             result_valid,
    input  logic                             result_ready,
    output sst1_pkg::sst1_texture_result_t  result,

    output logic                             mem_req_valid,
    input  logic                             mem_req_ready,
    output sst1_pkg::sst1_mem_req_t          mem_req,
    input  logic                             mem_rsp_valid,
    output logic                             mem_rsp_ready,
    input  sst1_pkg::sst1_mem_rsp_t          mem_rsp,
    output logic                             idle,
    output sst1_pkg::sst1_tmu_perf_events_t  perf_events
);
    import sst1_pkg::*;

    localparam integer ROB_BITS = $clog2(ROB_DEPTH);

    logic layout_valid;
    logic [22:0] layout_offset;
    logic [31:0] layout_data;
    logic [3:0] layout_enable;

    // The registers of the texture unit stay as they are from the first sample of a triangle to its last result: the FBI takes no command before
    wire [8:0][31:0] tmu_state = sample.state.tmu_state;

    // One more bit than an entry's number: which round
    logic [ROB_BITS:0] allocate_pointer, front_pointer, issue_pointer, retire_pointer;
    logic [ROB_BITS:0] issue_next;
    logic sample_fire, retire_fire, issue_advance;
    wire rob_empty = allocate_pointer == retire_pointer;
    wire rob_full = allocate_pointer == {!retire_pointer[ROB_BITS], retire_pointer[ROB_BITS-1:0]};

    // Per sample: its addresses for the cache; what the filter and the combine unit need; the result
    typedef struct packed {
        logic error;
        logic bilinear;
        logic [3:0][21:0] address;                   // {tag, set, byte}: see sst1_texture_cache
    } lookup_t;
    (* ram_style = "distributed" *) lookup_t rob_lookup [0:ROB_DEPTH-1];
    lookup_t lookup_new, lookup_next, lookup;
    (* ram_style = "distributed" *) logic rob_error [0:ROB_DEPTH-1];
    (* ram_style = "block" *) logic [31:0] rob_other [0:ROB_DEPTH-1];
    (* ram_style = "block" *) logic [20:0] rob_filter [0:ROB_DEPTH-1];           // bilinear, dt, ds, lod
    (* ram_style = "distributed" *) logic [31:0] rob_result [0:ROB_DEPTH-1];
    // A sample is done when its two bits differ: "sent" becomes equal on the way into the cache, "finished" different behind the filter
    (* ram_style = "distributed" *) logic rob_sent [0:ROB_DEPTH-1];
    (* ram_style = "distributed" *) logic rob_finished [0:ROB_DEPTH-1];

    logic front_start, front_busy, front_done;
    logic signed [17:0] front_s, front_t;
    logic [11:0] front_lod;
    logic [3:0] front_lod_level;
    logic front_magnification, front_clamp_to_zero;

    sst1_render_state_t address_state;
    logic address_bilinear;
    logic [3:0] address_ds, address_dt;
    logic [21:0] address_value [0:3];
    logic address_valid;
    logic [20:0] address_filter;

    logic cache_lookup_ready, cache_response_valid;
    logic [15:0] cache_texel [0:3];
    logic [7:0] cache_response_id;
    logic cache_response_error;
    logic cache_mem_req_valid, cache_mem_req_ready, cache_mem_rsp_ready;
    logic cache_idle, initializing;
    logic [7:0] init_index;
    logic [21:0] next_address [0:3], lookup_address [0:3];
    sst1_cache_perf_events_t cache_perf_events;
    sst1_mem_req_t cache_mem_req;

    // Texture writes gathered 16 bytes at a time (a write of memory for each
    // 32 bits was a slot on the shared port each): written out when full,
    // for another row, before a sample, and after a pause
    logic upload_pending;
    logic [22:4] upload_row;
    logic [127:0] upload_data;
    logic [15:0] upload_enable;
    logic upload_fire;
    logic gather_valid;
    logic [22:4] gather_row;
    logic [127:0] gather_data;
    logic [15:0] gather_enable;
    logic [4:0] gather_idle;

    logic command_table_number;
    logic [3:0] command_table_index;

    logic decode0_valid, decode1_valid, filter_valid;
    logic [ROB_BITS-1:0] decode0_id, decode1_id, filter_id;
    logic [15:0] decode0_raw [0:3];
    logic [20:0] decode0_filter;
    logic [11:0] decode1_lod, filter_lod;
    logic [23:0] decode_rgb_comb [0:3];
    logic [7:0] decode_alpha_comb [0:3];
    logic [23:0] decode1_rgb [0:3];
    logic [7:0] decode1_alpha [0:3];
    logic [3:0][8:0] filter_weight;
    logic [19:0] filter_sum_rgb [0:2];
    logic [19:0] filter_sum_alpha;
    logic [23:0] filtered_rgb;
    logic [7:0] filtered_alpha;
    logic [31:0] filter_other;
    logic [23:0] combined_rgb;
    logic [7:0] combined_alpha;

    initial begin
        if (ROB_DEPTH < 8 || (ROB_DEPTH & (ROB_DEPTH - 1)) != 0)
            $error("ROB_DEPTH must be a power of two and at least eight");
        if (ROB_DEPTH > 256)
            $error("ROB_DEPTH must fit in the cache lookup ID");
    end

    function automatic logic [21:0] fold(input logic [21:0] address);
        return {address[21:14], address[13:6] ^ address[21:14], address[5:0]};
    endfunction

    sst1_texture_layout layout (
        .aperture_offset(command.aperture_offset),
        .write_data(command.data), .write_enable(command.byte_enable),
        .state(command.state), .valid(layout_valid),
        .memory_offset(layout_offset), .memory_data(layout_data),
        .memory_enable(layout_enable)
    );

    assign command_table_number = command.register_address >= 12'h354;
    assign command_table_index =
        (command.register_address -
         (command_table_number ? 12'h354 : 12'h324)) >> 2;

    assign sample_ready = !command_valid && !upload_pending && !gather_valid && !rob_full;
    assign sample_fire = sample_valid && sample_ready;
    assign front_start = sample_fire;

    sst1_tmu_front_staged front (
        .clk, .reset_n, .exact_lod, .start(front_start), .busy(front_busy), .done(front_done),
        .pixel_x(sample.pixel_x), .pixel_y(sample.pixel_y),
        .s_over_w(sample.s_over_w), .t_over_w(sample.t_over_w),
        .one_over_w(sample.one_over_w), .dsdx(sample.dsdx),
        .dtdx(sample.dtdx), .dsdy(sample.dsdy), .dtdy(sample.dtdy),
        .dwdx(sst1_pkg::tmu_w_parameter(sample.state, 1)),
        .dwdy(sst1_pkg::tmu_w_parameter(sample.state, 2)),
        .texture_mode(tmu_state[0]), .tlod(tmu_state[1]),
        .tex_s(front_s), .tex_t(front_t), .lod(front_lod),
        .lod_level(front_lod_level), .magnification(front_magnification),
        .clamp_to_zero(front_clamp_to_zero)
    );

    always_comb begin
        address_state = '0;
        address_state.tmu_state = tmu_state;
    end

    sst1_texture_address address (
        .tex_s(front_s), .tex_t(front_t), .lod_level(front_lod_level),
        .magnification(front_magnification),
        .clamp_to_zero(front_clamp_to_zero), .state(address_state),
        .bilinear(address_bilinear), .ds(address_ds), .dt(address_dt),
        .address0(address_value[0]), .address1(address_value[1]),
        .address2(address_value[2]), .address3(address_value[3])
    );

    // The addresses of the front end pass through a register (address_valid)
    // into the reorder buffer.  The sample for the cache is in a register as
    // well; the one that follows it is known a clock ahead, for the tags in
    // block RAM: from the buffer, or the one that is just written there.
    wire lookup_present = issue_pointer != front_pointer;
    assign issue_advance = lookup_present && (lookup.error || cache_lookup_ready);
    assign issue_next = issue_pointer + (ROB_BITS+1)'(issue_advance);
    assign lookup_next = issue_next == front_pointer ? lookup_new : rob_lookup[issue_next[ROB_BITS-1:0]];
    for (genvar p = 0; p < 4; p++) begin : lookup_addresses
        assign next_address[p] = lookup_next.address[p];
        assign lookup_address[p] = lookup.address[p];
    end

    sst1_texture_cache cache (
        .clk, .reset_n, .memory_enable, .memory_base, .memory_size,
        .next_address,
        .lookup_valid(lookup_present && !lookup.error),
        .lookup_ready(cache_lookup_ready),
        .lookup_mask(lookup.bilinear ? 4'hf : 4'h1),
        .lookup_address,
        .lookup_id(8'(issue_pointer[ROB_BITS-1:0])),
        .response_valid(cache_response_valid), .response_texel(cache_texel),
        .response_id(cache_response_id),
        .response_error(cache_response_error),
        .invalidate_valid(upload_fire),
        .invalidate_set(upload_row[13:6] ^ upload_row[21:14]),
        .mem_req_valid(cache_mem_req_valid),
        .mem_req_ready(cache_mem_req_ready), .mem_req(cache_mem_req),
        .mem_rsp_valid, .mem_rsp_ready(cache_mem_rsp_ready), .mem_rsp,
        .initializing, .init_index,
        .idle(cache_idle), .perf_events(cache_perf_events)
    );

    // Palette and NCC tables, one copy for each neighbor, read together with
    // the texel. Zero after a reset.
    wire command_fire = command_valid && command_ready;
    wire palette_entry = !command_table_number && command_table_index >= 4 && command.data[31];
    wire [3:0] ncc_enable = initializing ? 4'hf :
        command_fire && command.table_write && !palette_entry && command_table_index < 12 ? command.byte_enable : 4'h0;
    wire [2:0] ncc_address = initializing ? init_index[2:0] : {command_table_number, command_table_index[1:0]};
    wire [31:0] table_data = initializing ? 32'd0 : command.data;
    for (genvar p = 0; p < 4; p++) begin : g_decode
        logic [31:0] palette_word, ncc_y_word, ncc_i_word, ncc_q_word;
        sst1_texel_table #(.ADDRESS_BITS(8)) palette (
            .clk, .write_enable({4{initializing || (command_fire && command.table_write && palette_entry)}}),
            .write_address(initializing ? init_index : {command.data[30:24], command_table_index[0]}), .write_data(table_data),
            .read_address(cache_texel[p][7:0]), .read_data(palette_word)
        );
        sst1_texel_table #(.ADDRESS_BITS(3)) ncc_y (
            .clk, .write_enable(ncc_enable & {4{initializing || command_table_index[3:2] == 2'd0}}), .write_address(ncc_address), .write_data(table_data),
            .read_address({tmu_state[0][5], cache_texel[p][7:6]}), .read_data(ncc_y_word)
        );
        sst1_texel_table #(.ADDRESS_BITS(3)) ncc_i (
            .clk, .write_enable(ncc_enable & {4{initializing || command_table_index[3:2] == 2'd1}}), .write_address(ncc_address), .write_data(table_data),
            .read_address({tmu_state[0][5], cache_texel[p][3:2]}), .read_data(ncc_i_word)
        );
        sst1_texel_table #(.ADDRESS_BITS(3)) ncc_q (
            .clk, .write_enable(ncc_enable & {4{initializing || command_table_index[3:2] == 2'd2}}), .write_address(ncc_address), .write_data(table_data),
            .read_address({tmu_state[0][5], cache_texel[p][1:0]}), .read_data(ncc_q_word)
        );
        sst1_texel_decode decoder (
            .raw_texel(decode0_raw[p]), .format(tmu_state[0][11:8]),
            .ncc_y(ncc_y_word[decode0_raw[p][5:4]*8 +: 8]), .ncc_i(ncc_i_word[26:0]), .ncc_q(ncc_q_word[26:0]),
            .palette_rgb(palette_word[23:0]),
            .rgb(decode_rgb_comb[p]), .alpha(decode_alpha_comb[p])
        );
    end

    // The weights of the four neighbors, from a table; one texel alone has
    // the weight 256, so it passes the filter unchanged.
    (* rom_style = "block" *) logic [35:0] weight_rom [0:511];
    initial
        for (int i = 0; i < 512; i++)
            weight_rom[i] = !i[8] ? 36'd256 :
                {9'(int'(i[3:0]) * int'(i[7:4])), 9'((16 - int'(i[3:0])) * int'(i[7:4])),
                 9'(int'(i[3:0]) * (16 - int'(i[7:4]))), 9'((16 - int'(i[3:0])) * (16 - int'(i[7:4])))};

    always_comb begin
        for (int channel = 0; channel < 3; channel++)
            filter_sum_rgb[channel] =
                decode1_rgb[0][channel*8 +: 8] * filter_weight[0] +
                decode1_rgb[1][channel*8 +: 8] * filter_weight[1] +
                decode1_rgb[2][channel*8 +: 8] * filter_weight[2] +
                decode1_rgb[3][channel*8 +: 8] * filter_weight[3];
        filter_sum_alpha = decode1_alpha[0] * filter_weight[0] +
                           decode1_alpha[1] * filter_weight[1] +
                           decode1_alpha[2] * filter_weight[2] +
                           decode1_alpha[3] * filter_weight[3];
    end

    sst1_texture_combine combine (
        .local_rgb(filtered_rgb), .local_alpha(filtered_alpha),
        .other_rgb(filter_other[31:8]), .other_alpha(filter_other[7:0]),
        .lod(filter_lod),
        .texture_mode(tmu_state[0]),
        .tdetail(tmu_state[2]),
        .result_rgb(combined_rgb), .result_alpha(combined_alpha)
    );

    // An entry without memory behind it is ready, and black, as soon as it has its address
    wire retire_error = rob_error[retire_pointer[ROB_BITS-1:0]];
    assign result_valid = retire_pointer != front_pointer &&
        (retire_error || (retire_pointer != issue_pointer &&
                          rob_finished[retire_pointer[ROB_BITS-1:0]] != rob_sent[retire_pointer[ROB_BITS-1:0]]));
    always_comb begin
        result = '0;                                 // (nobody looks at the lod)
        result.error = retire_error;
        if (!retire_error)
            {result.rgb, result.alpha} = rob_result[retire_pointer[ROB_BITS-1:0]];
    end
    assign retire_fire = result_valid && result_ready;

    assign command_ready = rob_empty && !upload_pending && cache_idle;
    assign upload_fire = upload_pending && mem_req_valid && mem_req_ready;
    assign idle = command_ready && !gather_valid;
    always_comb begin
        perf_events = '0;
        perf_events.sample_accept = sample_fire;
        perf_events.result_retire = retire_fire;
        perf_events.rob_occupancy = 7'(allocate_pointer - retire_pointer);
        perf_events.cache = cache_perf_events;
    end

    always_comb begin
        mem_req_valid = upload_pending || cache_mem_req_valid;
        mem_req = cache_mem_req;
        mem_req.wdata = upload_data;                 // (only looked at in a write)
        mem_req.wstrb = upload_enable;
        if (upload_pending) begin
            mem_req.addr = memory_base + {17'd0, upload_row, 4'd0};
            mem_req.beats = 8'd1;
            mem_req.order_class = SST1_ORDER_SOURCE;
            mem_req.tag = 8'h80;
            mem_req.source = SST1_MEM_TEX_UPLOAD;
            mem_req.write = 1'b1;
        end
        cache_mem_req_ready = mem_req_ready && !upload_pending;
        mem_rsp_ready = cache_mem_rsp_ready;
    end

    // ---- tables and pipeline registers: no reset ----
    always_ff @(posedge clk) begin
        if (sample_fire)
            rob_other[allocate_pointer[ROB_BITS-1:0]] <= {sample.other_rgb, sample.other_alpha};

        if (front_done) begin
            address_filter <= {address_bilinear, address_dt, address_ds, front_lod};
            lookup_new.bilinear <= address_bilinear;
            lookup_new.error <= !memory_enable ||
                                address_value[0] + 2 > memory_size;
            for (int texel = 0; texel < 4; texel++)
                lookup_new.address[texel] <= fold(address_value[texel]);
        end
        if (address_valid) begin
            rob_lookup[front_pointer[ROB_BITS-1:0]] <= lookup_new;
            rob_error[front_pointer[ROB_BITS-1:0]] <= lookup_new.error;
            rob_filter[front_pointer[ROB_BITS-1:0]] <= address_filter;
        end
        lookup <= lookup_next;
        if (issue_advance)
            rob_sent[issue_pointer[ROB_BITS-1:0]] <= rob_finished[issue_pointer[ROB_BITS-1:0]];

        // texel and filter parameters; decoded texel and weights; filtered
        // color, with the FBI's color for the combine unit
        decode0_id <= cache_response_id[ROB_BITS-1:0];
        decode0_raw <= cache_texel;
        decode0_filter <= rob_filter[cache_response_id[ROB_BITS-1:0]];
        decode1_id <= decode0_id;
        decode1_rgb <= decode_rgb_comb;
        decode1_alpha <= decode_alpha_comb;
        decode1_lod <= decode0_filter[11:0];
        filter_weight <= weight_rom[decode0_filter[20:12]];
        filter_id <= decode1_id;
        filter_lod <= decode1_lod;
        filter_other <= rob_other[decode1_id];
        filtered_rgb <= {filter_sum_rgb[2][15:8], filter_sum_rgb[1][15:8], filter_sum_rgb[0][15:8]};
        filtered_alpha <= filter_sum_alpha[15:8];
        if (filter_valid) begin
            rob_result[filter_id] <= {combined_rgb, combined_alpha};
            rob_finished[filter_id] <= !rob_sent[filter_id];
        end
    end

    // ---- a texture write goes into its row, wherever it begins ----
    logic [15:0] word_enable;
    logic [31:0] word;
    wire same_row = gather_valid && gather_row == layout_offset[22:4];
    wire texel_write = command_fire && !command.table_write && layout_valid &&
                       memory_enable && layout_offset + 4 <= memory_size;
    always_comb begin
        word_enable = 16'(layout_enable) << layout_offset[3:0];
        for (int b = 0; b < 4; b++)
            word[8*b +: 8] = layout_data[8*2'(b - int'(layout_offset[1:0])) +: 8];
    end
    always_ff @(posedge clk) begin
        if (texel_write) begin
            gather_row <= layout_offset[22:4];
            for (int b = 0; b < 16; b++)
                if (word_enable[b])
                    gather_data[8*b +: 8] <= word[8*(b & 3) +: 8];
        end
        if (!upload_pending) begin                   // (what has to go out stays here from the clock in which upload_pending rises)
            upload_row <= gather_row;
            upload_data <= gather_data;
            upload_enable <= gather_enable;
        end
    end

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            allocate_pointer <= '0;
            front_pointer <= '0;
            issue_pointer <= '0;
            retire_pointer <= '0;
            upload_pending <= 1'b0;
            gather_valid <= 1'b0;
            gather_enable <= '0;
            gather_idle <= '0;
            decode0_valid <= 1'b0;
            decode1_valid <= 1'b0;
            filter_valid <= 1'b0;
            address_valid <= 1'b0;
        end else begin
            allocate_pointer <= allocate_pointer + (ROB_BITS+1)'(sample_fire);
            front_pointer <= front_pointer + (ROB_BITS+1)'(address_valid);
            issue_pointer <= issue_next;
            retire_pointer <= retire_pointer + (ROB_BITS+1)'(retire_fire);
            address_valid <= front_done;
            decode0_valid <= cache_response_valid;
            decode1_valid <= decode0_valid;
            filter_valid <= decode1_valid;

            if (upload_fire)
                upload_pending <= 1'b0;

            // (no command this clock: out when full, for a sample, or idle)
            if (gather_valid && !upload_pending && !command_fire) begin
                gather_idle <= gather_idle + 1'b1;
                if (&gather_enable || sample_valid || &gather_idle) begin
                    upload_pending <= 1'b1;
                    gather_valid <= 1'b0;
                    gather_enable <= '0;
                end
            end
            if (texel_write) begin
                // Another row sends this one on first
                if (gather_valid && !same_row)
                    upload_pending <= 1'b1;
                gather_valid <= 1'b1;
                gather_idle <= '0;
                gather_enable <= (same_row ? gather_enable : 16'd0) | word_enable;
            end
        end
    end
endmodule

// 256 or 8 words of a table for the texels, written by bytes, read a clock
// later (written and read are never in the same clock: see command_ready).
module sst1_texel_table #(
    parameter integer ADDRESS_BITS = 8
) (
    input  logic                    clk,
    input  logic [3:0]              write_enable,
    input  logic [ADDRESS_BITS-1:0] write_address, read_address,
    input  logic [31:0]             write_data,
    output logic [31:0]             read_data
);
    (* ram_style = "block" *) logic [31:0] data [0:(1<<ADDRESS_BITS)-1];
    always_ff @(posedge clk) begin
        for (int b = 0; b < 4; b++)
            if (write_enable[b])
                data[write_address][8*b +: 8] <= write_data[8*b +: 8];
        read_data <= data[read_address];
    end
endmodule
