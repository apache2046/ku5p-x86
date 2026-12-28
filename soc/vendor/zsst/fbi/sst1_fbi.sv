// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// The FBI of the SST-1: triangles, fast fill and linear frame buffer. All
// software-visible storage is in external memory; this block emits byte-masked
// 128-bit requests (in ku5p-x86 to soc/voodoo/voodoo_mem.sv).
//
// (ku5p-x86) Triangles follow each other without a gap when only their parameters differ (command_follow_*): while the last row of one is walked the rows of
// the next are looked for, and its pixels go into the same pipeline. A pixel must not read what an earlier triangle has still to write there:
//   ticket     every pixel that leaves the issue stage has a number, one more than the one before it (nine bits, the ninth is the sign of a difference).
//              ticket_table keeps the last number (eight bits) for each key, eight bits of the place (a group of eight pixels)
//   safe       all pixels before this number are done: turned down, or their lines are in the read caches (and in the memory queue)
//   held back  a pixel whose key has a number from "safe" on up to the first one of its own triangle. Within one triangle no place is visited twice
// It is decided a clock before it is needed. A number that has long been safe can look like a late one after 256 pixels: the pixel waits for nothing, but not
// forever, for in the end all pixels before it are safe.
module sst1_fbi (
    input  logic                            clk,
    input  logic                            reset_n,
    input  logic                            memory_enable,
    input  logic [39:0]                     memory_base,
    input  logic [23:0]                     memory_size,

    input  logic                            command_valid,
    output logic                            command_ready,
    input  sst1_pkg::sst1_render_command_t  command,
    input  logic                            command_follow_valid,    // a triangle with the state of the last one waits; stays until taken either way
    output logic                            command_follow_ready,
    input  logic                            lfb_valid,
    output logic                            lfb_ready,
    input  sst1_pkg::sst1_lfb_command_t     lfb,
    output logic                            lfb_read_rsp_valid,
    input  logic                            lfb_read_rsp_ready,
    output logic [31:0]                     lfb_read_rsp_data,
    output logic                            lfb_read_rsp_error,

    output logic                            texture_sample_valid,
    input  logic                            texture_sample_ready,
    output sst1_pkg::sst1_texture_sample_t  texture_sample,
    input  logic                            texture_result_valid,
    output logic                            texture_result_ready,
    input  sst1_pkg::sst1_texture_result_t  texture_result,

    output logic                            mem_req_valid,
    input  logic                            mem_req_ready,
    output sst1_pkg::sst1_mem_req_t         mem_req,
    input  logic                            mem_rsp_valid,
    output logic                            mem_rsp_ready,
    input  sst1_pkg::sst1_mem_rsp_t         mem_rsp,

    output logic                            idle,
    input  logic [1:0]                      displayed_buffer,
    output logic [31:0]                     pixels_in,
    output logic [31:0]                     chroma_fail,
    output logic [31:0]                     zfunc_fail,
    output logic [31:0]                     afunc_fail,
    output logic [31:0]                     pixels_out,
    output logic [31:0]                     current_stipple,
    output logic                            state_taken,            // a command has been taken
    input  logic                            register_write_valid,   // every write of a register (for the fog table)
    input  logic [11:0]                     register_write_address,
    input  logic [31:0]                     register_write_data,
    input  logic [3:0]                      register_write_be,
    output logic [31:0]                     last_alpha,
    output logic [31:0]                     last_w,
    output sst1_pkg::sst1_fbi_perf_events_t perf_events
);
    import sst1_pkg::*;
    import sst1_regs_pkg::ZSST1_REG_FOGTABLE00;

    typedef enum logic [4:0] {
        ST_IDLE,
        ST_LFB_WRITE,
        ST_LFB_READ_REQ,
        ST_LFB_READ_WAIT,
        ST_LFB_READ_RSP,
        ST_LFB_PIPE_SETUP,
        ST_FILL,
        ST_UNUSED1,
        ST_UNUSED2,
        ST_TRI_PREFETCH,
        ST_TRI_EVALUATE,
        ST_TRI_PIPE_WAIT,
        ST_TRI_WRITE_COLOR,
        ST_TRI_WRITE_AUX,
        ST_PIXEL_FINISH,
        ST_TRI_STREAM,
        ST_TRI_STREAM_DRAIN,
        ST_WRITE_DRAIN
    } state_t;

    state_t state;
    // (ku5p-x86) The registers as they are now, and as they were when the command at work was given. The front end writes those of the first group in the block
    // below only while nothing is under way (zsst1_reg_sync), so there is no copy of them; the parameters of a triangle do not matter to a pixel of the host.
    sst1_render_state_t now, taken, work;
    assign now = lfb.state;
    always_comb begin
        work = now;                                  // fbzMode, lfbMode, clip, colors, chroma key, stipple
        work.triangle_parameters = taken.triangle_parameters;
        work.stw_high = taken.stw_high;
        work.stw_extended = taken.stw_extended;
        work.tmu_w = taken.tmu_w;
        work.tmu_w_high = taken.tmu_w_high;
        work.tmu_w_extended = taken.tmu_w_extended;
        work.tmu_state = taken.tmu_state;
        work.fbz_color_path = taken.fbz_color_path;
        work.fog_mode = taken.fog_mode;
        work.alpha_mode = taken.alpha_mode;
        work.fbi_init1 = taken.fbi_init1;
        work.fbi_init2 = taken.fbi_init2;
        work.video_dimensions = taken.video_dimensions;
    end
    logic [2:0] lfb_step;
    // A write of the host: its word after the swaps, one or two pixels; lfb_step[0] says which one is at work
    logic [31:0] lfb_word;
    logic [3:0] lfb_enable;
    logic [15:0] lfb_half, lfb_565_value;
    logic [23:0] lfb_rgb;
    logic [7:0] lfb_alpha;
    logic [15:0] lfb_depth, lfb_aux_value;
    logic lfb_one_pixel, lfb_pixel_valid, lfb_color_valid, lfb_aux_valid;
    logic [9:0] lfb_pixel_x;
    logic [9:0] lfb_pixel_y;
    logic pixel_source_lfb;
    logic pixel_input_ready;
    logic pixel_output_valid;
    // Color and depth of a pixel are at the same place of their buffers, which begin at multiples of 4 KB: only the upper halves of the addresses differ
    logic [11:0] lfb_place_low, lfb_color_high, lfb_aux_high;
    logic [23:0] lfb_color_address, lfb_aux_address;

    wire signed [16:0] ax = 17'($signed(work.triangle_parameters[0][15:0])), ay = 17'($signed(work.triangle_parameters[1][15:0]));
    logic signed [16:0] raster_x, raster_y;
    logic [23:0] raster_row;                         // the address of the row in its buffer
    // The next triangle: its rows are looked for (next_started) while this one is walked; rows_own: the rows that come belong to this one
    logic rows_own, next_started, follow_go, accept_follow, accept_triangle, last_step;
    logic [6:0] sample_recent;                       // samples of the last seven clocks
    // The rows of the triangle come from sst1_spans, the walker only meets pixels inside
    logic spans_valid, spans_ready, spans_busy, walk_valid;
    logic signed [16:0] spans_y, spans_first, spans_last, walk_last;
    logic [15:0] destination_color;
    logic [15:0] destination_aux;
    logic [31:0] stipple_value;
    logic stipple_candidate;
    logic pixel_stipple_latched;
    logic pixel_accepted;
    logic pixel_chroma_failed;
    logic pixel_depth_failed;
    logic pixel_alpha_failed;
    logic pixel_color_write;
    logic pixel_aux_write;
    logic [15:0] pixel_color_value;
    logic [15:0] pixel_aux_value;
    logic triangle_aux_request_pending;
    logic triangle_aux_done;
    logic triangle_color_request_pending;
    logic triangle_color_done;

    // (ku5p-x86) Fast fill: eight pixels, a write of memory, a clock; a row of colour, then the row of depth
    logic [10:0] fill_y;
    logic [7:0] fill_group;
    logic [10:0] fill_left, fill_right, fill_high;
    logic fill_aux, fill_plane_on, fill_row_end, fill_twice;
    logic fill_row_ready;                            // fill_row belongs to fill_y
    logic [23:0] fill_row, fill_address;
    logic [7:0] fill_lanes;

    logic [23:0] row_width;
    logic [23:0] buffer_size;
    logic [23:0] front_base;
    logic [23:0] back_base;
    logic [23:0] aux_base;
    logic [23:0] draw_base;

    logic [23:0] active_write_address;
    logic active_write_valid;
    logic request_fire;
    logic read_request_valid;
    sst1_mem_req_t read_request;
    logic write_update_valid, write_update_ready, write_update_fire;
    logic color_update_ready, aux_update_ready;
    logic color_combiner_update_valid, aux_combiner_update_valid;
    logic [23:0] color_combiner_update_address;
    logic [23:0] aux_combiner_update_address;
    logic [15:0] color_combiner_update_data;
    logic [15:0] aux_combiner_update_data;
    logic color_drain_index, aux_drain_index;
    logic [23:4] color_drain_line, aux_drain_line;
    logic [7:0] color_drain_strobe, aux_drain_strobe;
    logic [1:0][127:0] color_line_data, aux_line_data;
    logic active_write_aux;
    logic write_flush_valid;
    logic write_combiner_idle;
    logic color_write_idle, aux_write_idle;
    logic color_mem_req_valid, color_mem_req_ready;
    logic aux_mem_req_valid, aux_mem_req_ready;
    logic color_span_valid, aux_span_valid;
    logic [23:4] color_span_line, aux_span_line;
    logic [127:0] color_span_data, aux_span_data;
    logic color_span_hit, aux_span_hit;
    logic color_value_ready, aux_value_ready;
    logic [15:0] cached_color_value, cached_aux_value;
    logic [31:0] response_word;
    logic [15:0] response_half;
    logic need_color_read, need_aux_read;

    logic fb_color_lookup_valid, fb_color_lookup_ready;
    logic fb_aux_lookup_valid, fb_aux_lookup_ready;
    logic fb_color_response_valid, fb_color_response_ready;
    logic fb_aux_response_valid, fb_aux_response_ready;
    logic [15:0] fb_color_response_data, fb_aux_response_data;
    logic fb_color_cache_mem_req_valid, fb_color_cache_mem_req_ready;
    logic fb_aux_cache_mem_req_valid, fb_aux_cache_mem_req_ready;
    logic fb_color_cache_mem_rsp_valid;
    logic fb_aux_cache_mem_rsp_valid;
    logic fb_color_cache_idle, fb_aux_cache_idle;
    sst1_cache_perf_events_t fb_color_cache_perf, fb_aux_cache_perf;
    sst1_mem_req_t fb_color_cache_mem_req, fb_aux_cache_mem_req;
    logic fb_invalidate_all;
    logic [12:0] layout_seen;                        // fbiInit1, fbiInit2 as the caches know them
    // A line that has just got its place in the memory queue, on its way into its read cache; the answers of the memory use the same wires
    logic color_update_valid, aux_update_valid;
    logic [23:4] update_line;
    logic [7:0] update_strobe;
    logic [127:0] update_data, cache_write_data;
    logic color_fetching, aux_fetching;

    typedef enum logic [2:0] {
        MEM_ARB_COLOR_WRITE,
        MEM_ARB_AUX_WRITE,
        MEM_ARB_AUX_READ,
        MEM_ARB_COLOR_READ,
        MEM_ARB_LEGACY_READ
    } mem_arb_source_t;
    mem_arb_source_t mem_arb_select, mem_hold_source, mem_source;
    logic mem_arb_select_valid, mem_hold_valid;
    logic legacy_mem_req_ready, legacy_mem_rsp_ready;

    // Sixty-four entries cover the measured ~28-cycle DDR latency plus
    // response reordering and the six-stage pixel pipeline without forcing
    // the raster walker to stop at ordinary scanline boundaries.
    localparam integer STREAM_FIFO_DEPTH = 64;
    localparam integer STREAM_FIFO_BITS = $clog2(STREAM_FIFO_DEPTH);
    logic stream_textured, stream_needs_join;
    logic stream_issue_slot_ready;
    logic stream_step, stream_issue, stream_dispatch, stream_pipeline_fire;
    logic stream_issue_valid;
    logic [9:0] stream_pixel_x, stream_pixel_y;
    logic stream_stipple;
    logic [23:0] stream_iter_rgb;
    logic [7:0] stream_iter_alpha;
    logic [15:0] stream_iter_z;                      // as depth
    logic signed [63:0] stream_iter_w;
    logic [15:0] stream_w_depth;
    logic signed [63:0] stream_iter_tw;
    logic signed [63:0] stream_iter_s, stream_iter_t;
    typedef struct packed { logic [11:0] aux_high, color_high, low; } place_t;      // see lfb_place_low
    place_t stream_place, retire_place;
    (* ram_style = "distributed" *) logic [35:0] stream_places [0:STREAM_FIFO_DEPTH-1];  // of the pixels under way, up to their retirement
    logic [23:0] stream_place_next;
    place_t stream_place_following;                  // stream_place in the next clock
    logic [23:0] stream_color_address, stream_aux_address;
    logic [5:0] stream_address_valid;
    logic [STREAM_FIFO_BITS-1:0] stream_fifo_head, stream_fifo_tail;
    logic [STREAM_FIFO_BITS:0] stream_fifo_count, stream_pending_count;
    logic stream_fifo_accepted [0:STREAM_FIFO_DEPTH-1];
    logic stream_fifo_chroma_failed [0:STREAM_FIFO_DEPTH-1];
    logic stream_fifo_depth_failed [0:STREAM_FIFO_DEPTH-1];
    logic stream_fifo_alpha_failed [0:STREAM_FIFO_DEPTH-1];
    logic stream_fifo_color_write [0:STREAM_FIFO_DEPTH-1];
    logic [15:0] stream_fifo_color_value [0:STREAM_FIFO_DEPTH-1];
    logic stream_fifo_aux_write [0:STREAM_FIFO_DEPTH-1];
    logic [15:0] stream_fifo_aux_value [0:STREAM_FIFO_DEPTH-1];
    logic stream_output, stream_retire_valid, stream_retire_fire;

    logic [STREAM_FIFO_BITS-1:0] stream_join_head, stream_join_tail;
    logic [STREAM_FIFO_BITS:0] stream_join_count;
    logic [1:0] stream_join_x [0:STREAM_FIFO_DEPTH-1];
    logic [1:0] stream_join_y [0:STREAM_FIFO_DEPTH-1];
    logic stream_join_stipple [0:STREAM_FIFO_DEPTH-1];
    logic [23:0] stream_join_rgb [0:STREAM_FIFO_DEPTH-1];
    logic [7:0] stream_join_alpha [0:STREAM_FIFO_DEPTH-1];
    logic [15:0] stream_join_z [0:STREAM_FIFO_DEPTH-1];
    logic [15:0] stream_join_w [0:STREAM_FIFO_DEPTH-1];
    logic stream_texture_push, stream_texture_pop, stream_leave;

    // ---- which pixels are under way (see above) ----
    typedef logic [8:0] ticket_t;
    (* ram_style = "distributed" *) logic [7:0] ticket_table [0:255];
    ticket_t ticket_next, ticket_retired, ticket_first, ticket_safe, ticket_mark, tickets_out, tickets_before, retired_own, retired_marked;
    logic [7:0] ticket_found, ticket_age;
    logic others_late;                               // a pixel of an earlier triangle may not be safe
    logic [3:0] lines_marked, lines_pending, lines_gone;
    logic [7:0] walk_key, stream_key, key_wanted;
    logic held_back, tickets_low, flush_held, flush_old;
    assign walk_key   = {raster_y[3:0], raster_x[6:3]};
    assign key_wanted = stream_issue_slot_ready ? walk_key : stream_key;     // of the pixel that is in the issue stage in the next clock
    assign ticket_found = ticket_table[key_wanted];
    assign ticket_age   = ticket_found - ticket_safe[7:0];
    assign tickets_out    = ticket_next - ticket_safe;           // at most 184 and what is on its way
    assign tickets_before = ticket_first - ticket_safe;          // negative: "safe" is among the own ones
    assign retired_own    = ticket_retired - ticket_first;
    assign retired_marked = ticket_retired - ticket_mark;
    always_ff @(posedge clk) begin
        if (stream_leave) ticket_table[stream_key] <= ticket_next[7:0];
        if (stream_step) stream_key <= walk_key;
        held_back <= (need_color_read || need_aux_read) && others_late && ticket_age < tickets_before[7:0];
        if (!reset_n) begin
            ticket_next <= '0; ticket_retired <= '0; ticket_first <= '0; ticket_safe <= '0; ticket_mark <= '0; lines_marked <= '0;
            tickets_low <= 1'b0; flush_held <= 1'b0; flush_old <= 1'b0; others_late <= 1'b0;
        end else begin
            ticket_next    <= ticket_next + 9'(stream_leave);
            ticket_retired <= ticket_retired + 9'(stream_retire_fire);
            if (accept_triangle || accept_follow) begin
                ticket_first <= ticket_next;                 // (nothing is in the issue stage)
                others_late  <= 1'b1;
            end else if (tickets_before[8] || tickets_before == 9'd0)
                others_late <= 1'b0;
            // What is safe: when all lines have gone that had pixels at some moment, all pixels before that moment are
            if (lines_marked == 4'd0) begin
                ticket_safe  <= ticket_mark;
                ticket_mark  <= ticket_retired;
                lines_marked <= lines_pending & ~lines_gone;
            end else
                lines_marked <= lines_marked & ~lines_gone;
            // The line in the way may have to be pushed out, nobody else would write into it; nor may one stay for hundreds of pixels that write nothing
            flush_held  <= held_back && stream_issue_valid && !retired_own[8];
            flush_old   <= |retired_marked[7:6];
            tickets_low <= tickets_out >= 9'd184;
        end
    end

    logic [9:0] lfb_x;
    logic [1:0] pipeline_pixel_x, pipeline_pixel_y;
    logic pipeline_stipple, pipeline_clip;
    logic [23:0] pipeline_iter_rgb;
    logic [7:0] pipeline_iter_alpha;
    logic [15:0] pipeline_iter_z, pipeline_iter_w;
    logic [23:0] pipeline_texture_rgb;
    logic [7:0] pipeline_texture_alpha;
    logic [15:0] pipeline_destination_color, pipeline_destination_aux;

    assign current_stipple = stipple_value;
    assign state_taken = (lfb_valid && lfb_ready) || (command_valid && command_ready);

    sst1_spans spans (
        .clk, .reset_n, .start(accept_triangle || follow_go),
        .ax(command.state.triangle_parameters[0][15:0]), .ay(command.state.triangle_parameters[1][15:0]),
        .bx(command.state.triangle_parameters[2][15:0]), .by(command.state.triangle_parameters[3][15:0]),
        .cx(command.state.triangle_parameters[4][15:0]), .cy(command.state.triangle_parameters[5][15:0]),
        .negative(command.command_data[31]), .clip_enable(work.fbz_mode[0]),
        .clip_left(work.clip_left_right[25:16]), .clip_right(work.clip_left_right[9:0]),
        .clip_low(work.clip_low_y_high_y[25:16]), .clip_high(work.clip_low_y_high_y[9:0]),
        .row_valid(spans_valid), .row_ready(spans_ready), .row_y(spans_y), .row_first(spans_first), .row_last(spans_last),
        .busy(spans_busy)
    );

    // The read caches follow the writes. A line that gets its place in the memory queue is in update_* in the next clock and goes into its cache then
    // (the answers of the memory wait for that clock)
    assign cache_write_data = color_update_valid || aux_update_valid ? update_data : mem_rsp.rdata;
    always_ff @(posedge clk) begin
        color_update_valid <= reset_n && color_mem_req_valid && color_mem_req_ready;
        aux_update_valid   <= reset_n && aux_mem_req_valid && aux_mem_req_ready;
        update_line        <= mem_source == MEM_ARB_AUX_WRITE ? aux_drain_line : color_drain_line;
        update_strobe      <= mem_source == MEM_ARB_AUX_WRITE ? aux_drain_strobe : color_drain_strobe;
        update_data        <= mem_req.wdata;
    end
    sst1_fb_cache #(.TAG_PREFIX(4'h4), .MEMORY_SOURCE(SST1_MEM_FB_COLOR)) color_read_cache (
        .clk, .reset_n, .memory_enable, .memory_base, .memory_size, .next_address({stream_place_following.color_high, stream_place_following.low}),
        .lookup_valid(fb_color_lookup_valid), .lookup_ready(fb_color_lookup_ready), .lookup_address(stream_color_address),
        .response_valid(fb_color_response_valid), .response_ready(fb_color_response_ready), .response_data(fb_color_response_data),
        .check_line(color_drain_line), .check_busy(color_fetching), .update_valid(color_update_valid), .update_line, .update_strobe, .write_data(cache_write_data), .invalidate_all(fb_invalidate_all),
        .mem_req_valid(fb_color_cache_mem_req_valid), .mem_req_ready(fb_color_cache_mem_req_ready), .mem_req(fb_color_cache_mem_req),
        .mem_rsp_valid(fb_color_cache_mem_rsp_valid && mem_rsp_ready), .mem_rsp_tag(mem_rsp.tag), .idle(fb_color_cache_idle), .perf_events(fb_color_cache_perf)
    );
    sst1_fb_cache #(.TAG_PREFIX(4'h5), .MEMORY_SOURCE(SST1_MEM_FB_AUX)) aux_read_cache (
        .clk, .reset_n, .memory_enable, .memory_base, .memory_size, .next_address({stream_place_following.aux_high, stream_place_following.low}),
        .lookup_valid(fb_aux_lookup_valid), .lookup_ready(fb_aux_lookup_ready), .lookup_address(stream_aux_address),
        .response_valid(fb_aux_response_valid), .response_ready(fb_aux_response_ready), .response_data(fb_aux_response_data),
        .check_line(aux_drain_line), .check_busy(aux_fetching), .update_valid(aux_update_valid), .update_line, .update_strobe, .write_data(cache_write_data), .invalidate_all(fb_invalidate_all),
        .mem_req_valid(fb_aux_cache_mem_req_valid), .mem_req_ready(fb_aux_cache_mem_req_ready), .mem_req(fb_aux_cache_mem_req),
        .mem_rsp_valid(fb_aux_cache_mem_rsp_valid && mem_rsp_ready), .mem_rsp_tag(mem_rsp.tag), .idle(fb_aux_cache_idle), .perf_events(fb_aux_cache_perf)
    );

    sst1_pixel_pipeline pixel_pipeline (
        .clk,
        .reset_n,
        .input_valid(stream_output ? stream_pipeline_fire :
                                           state == ST_TRI_EVALUATE),
        .input_ready(pixel_input_ready),
        .output_valid(pixel_output_valid),
        .pixel_x(pipeline_pixel_x),
        .pixel_y(pipeline_pixel_y),
        .clip_pass(pipeline_clip),
        .lfb_pixel(pixel_source_lfb),
        .stipple_pass(pipeline_stipple),
        .lfb_rgb, .lfb_alpha, .lfb_depth,
        .iter_rgb(pipeline_iter_rgb),
        .iter_alpha(pipeline_iter_alpha),
        .iter_z_depth(pipeline_iter_z),
        .iter_w_depth(pipeline_iter_w),
        .texture_rgb(pipeline_texture_rgb),
        .texture_alpha(pipeline_texture_alpha),
        .destination_color(pipeline_destination_color),
        .destination_aux(pipeline_destination_aux),
        .state(work),
        .fog_write(register_write_valid && register_write_address >= ZSST1_REG_FOGTABLE00 &&
                   register_write_address < ZSST1_REG_FOGTABLE00 + 12'h080),
        .fog_address(5'((register_write_address - ZSST1_REG_FOGTABLE00) >> 2)),
        .fog_byte_enable(register_write_be), .fog_data(register_write_data),
        .accepted(pixel_accepted),
        .chroma_failed(pixel_chroma_failed),
        .depth_failed(pixel_depth_failed),
        .alpha_failed(pixel_alpha_failed),
        .color_write(pixel_color_write),
        .aux_write(pixel_aux_write),
        .color_value(pixel_color_value),
        .aux_value(pixel_aux_value),
        .color_before_fog(), .color_after_fog(), .alpha_value(),
        .depth_value(), .w_depth()
    );

    // Between two commands the combiners' lines hold the colors of a fast fill, which then only sends them
    wire fill_colors = state == ST_IDLE && write_combiner_idle;
    sst1_fb_write_combine color_write_combiner (
        .clk, .reset_n,
        .update_valid(color_combiner_update_valid),
        .update_ready(color_update_ready),
        .update_address(color_combiner_update_address),
        .update_data(color_combiner_update_data), .fill(fill_colors),
        .flush_valid(write_flush_valid || flush_held || flush_old),
        .drain_hold(color_fetching), .line_pending(lines_pending[1:0]),
        .drain_valid(color_mem_req_valid), .drain_ready(color_mem_req_ready),
        .drain_index(color_drain_index), .drain_line(color_drain_line),
        .drain_strobe(color_drain_strobe), .line_data(color_line_data),
        .idle(color_write_idle)
    );

    sst1_fb_write_combine aux_write_combiner (
        .clk, .reset_n,
        .update_valid(aux_combiner_update_valid),
        .update_ready(aux_update_ready),
        .update_address(aux_combiner_update_address),
        .update_data(aux_combiner_update_data), .fill(fill_colors),
        .flush_valid(write_flush_valid || flush_held || flush_old),
        .drain_hold(aux_fetching), .line_pending(lines_pending[3:2]),
        .drain_valid(aux_mem_req_valid), .drain_ready(aux_mem_req_ready),
        .drain_index(aux_drain_index), .drain_line(aux_drain_line),
        .drain_strobe(aux_drain_strobe), .line_data(aux_line_data),
        .idle(aux_write_idle)
    );

    assign lines_gone[1:0] = color_mem_req_valid && color_mem_req_ready ? 2'b01 << color_drain_index : 2'b00;
    assign lines_gone[3:2] = aux_mem_req_valid && aux_mem_req_ready ? 2'b01 << aux_drain_index : 2'b00;

    function automatic logic [15:0] lfb_565(
        input logic [15:0] value,
        input logic [1:0] channels,
        input logic shifted_555
    );
        logic [4:0] red;
        logic [4:0] green;
        logic [4:0] blue;
        begin
            if (shifted_555 || channels[1]) begin
                red = channels[0] ? value[5:1] : value[15:11];
                green = value[10:6];
                blue = channels[0] ? value[15:11] : value[5:1];
            end else begin
                red = channels[0] ? value[4:0] : value[14:10];
                green = value[9:5];
                blue = channels[0] ? value[14:10] : value[4:0];
            end
            return {red, green, green[4], blue};
        end
    endfunction

    function automatic logic [23:0] lfb_rgb888(
        input logic [31:0] value,
        input logic [1:0] channels
    );
        logic [7:0] red;
        logic [7:0] green;
        logic [7:0] blue;
        begin
            green = channels[1] ? value[23:16] : value[15:8];
            if (channels[1]) begin
                red = channels[0] ? value[15:8] : value[31:24];
                blue = channels[0] ? value[31:24] : value[15:8];
            end else begin
                red = channels[0] ? value[7:0] : value[23:16];
                blue = channels[0] ? value[23:16] : value[7:0];
            end
            return {red, green, blue};
        end
    endfunction

    function automatic logic [23:0] expand_rgb565(input logic [15:0] value);
        return {{value[15:11], value[15:13]},
                {value[10:5], value[10:9]},
                {value[4:0], value[4:2]}};
    endfunction

    function automatic logic [15:0] rgb888_to_565(input logic [23:0] value);
        return {value[23:19], value[15:10], value[7:3]};
    endfunction

    // 1/W as floating depth 4.12
    function automatic logic [15:0] compute_w_depth(input logic signed [63:0] value);
        logic [63:0] normalized;
        logic [15:0] upper;
        logic [4:0] leading;
        logic [16:0] encoded;
        logic [63:0] mantissa_shifted;
        integer bit_index;
        begin
            normalized = $unsigned(value <<< 2);
            if (|normalized[47:32])
                return 16'h0000;
            upper = normalized[31:16];
            if (upper == 0)
                return 16'hf001;
            leading = 5'd16;
            for (bit_index = 15; bit_index >= 0; bit_index = bit_index - 1)
                if (upper[bit_index] && leading == 16)
                    leading = 5'(15 - bit_index);
            mantissa_shifted = ~normalized >> (19 - leading);
            encoded = {leading, 12'd0} | {5'd0, mantissa_shifted[11:0]};
            encoded = encoded + 1'b1;
            return encoded[16] ? 16'hffff : encoded[15:0];
        end
    endfunction

    // The iterated Z (20.12) as depth. Its upper byte is also the alpha that is made of Z.
    function automatic logic [15:0] clamp_depth(input logic signed [47:0] value);
        if (value < 0)
            return 16'd0;
        if (|value[46:28])
            return 16'hffff;
        return value[27:12];
    endfunction

    function automatic logic [7:0] clamp_color(input logic signed [47:0] value);
        logic signed [47:0] integer_value;
        begin
            integer_value = value >>> 12;
            if (integer_value < 0)
                return 8'd0;
            if (integer_value > 255)
                return 8'd255;
            return integer_value[7:0];
        end
    endfunction

    // ---- a word of the host as the pixel lfb_step[0] ----
    always_comb begin
        lfb_half = lfb_step[0] ? lfb_word[31:16] : lfb_word[15:0];
        lfb_one_pixel = now.lfb_mode[3:0] inside {4'd4, 4'd5, 4'd12, 4'd13, 4'd14};
        lfb_565_value = now.lfb_mode[3:0] inside {4'd0, 4'd12} ?
            (now.lfb_mode[9] ? {lfb_half[4:0], lfb_half[10:5], lfb_half[15:11]} : lfb_half) :
            lfb_565(lfb_half, now.lfb_mode[10:9], 1'b0);
        lfb_rgb = expand_rgb565(lfb_565_value);
        lfb_alpha = now.za_color[31:24];
        lfb_depth = now.za_color[15:0];
        case (now.lfb_mode[3:0])
            4'd2, 4'd14: lfb_alpha = {8{lfb_half[now.lfb_mode[10] ? 0 : 15]}};
            4'd4: lfb_rgb = lfb_rgb888(lfb_word, now.lfb_mode[10:9]);
            4'd5: begin
                lfb_rgb = lfb_rgb888(lfb_word, now.lfb_mode[10:9]);
                lfb_alpha = now.lfb_mode[10] ? lfb_word[7:0] : lfb_word[31:24];
            end
            4'd15: lfb_rgb = now.color1[23:0];
            default: begin end
        endcase
        if (now.lfb_mode[3:0] inside {4'd12, 4'd13, 4'd14})
            lfb_depth = lfb_word[31:16];
        else if (now.lfb_mode[3:0] == 4'd15)
            lfb_depth = lfb_half;
        // A pixel past the pipeline: its color, and depth or alpha
        lfb_aux_value = now.fbz_mode[18] && now.lfb_mode[3:0] inside {4'd2, 4'd5, 4'd14} ? {8'd0, lfb_alpha} : lfb_depth;
        lfb_pixel_valid = lfb_one_pixel ? !lfb_step[0] && |lfb_enable :
                          now.lfb_mode[3:0] inside {4'd0, 4'd1, 4'd2, 4'd15} && |(lfb_step[0] ? lfb_enable[3:2] : lfb_enable[1:0]);
        lfb_color_valid = 1'b0;
        lfb_aux_valid = 1'b0;
        case (now.lfb_mode[3:0])
            4'd0, 4'd1, 4'd4: lfb_color_valid = lfb_pixel_valid;
            4'd2, 4'd5: begin
                lfb_color_valid = lfb_pixel_valid;
                lfb_aux_valid = lfb_pixel_valid && now.fbz_mode[18];
            end
            4'd12, 4'd13, 4'd14: begin
                lfb_color_valid = !lfb_step[0] && |lfb_enable[1:0];
                lfb_aux_valid = !lfb_step[0] && |lfb_enable[3:2];
            end
            4'd15: lfb_aux_valid = lfb_pixel_valid;
            default: begin end
        endcase
        // (two pixels of a word begin at a multiple of four)
        lfb_color_address = {lfb_color_high, lfb_place_low[11:2], lfb_place_low[1] | lfb_step[0], 1'b0};
        lfb_aux_address = {lfb_aux_high, lfb_color_address[11:0]};
    end

    always_comb begin
        row_width = {20'd0, work.fbi_init1[7:4]} << 7;
        buffer_size = {15'd0, work.fbi_init2[19:11]} << 12;
        front_base = displayed_buffer[0] ? buffer_size : 24'd0;
        back_base = displayed_buffer[0] ? 24'd0 : buffer_size;
        aux_base = buffer_size << 1;
        draw_base = work.fbz_mode[15:14] == 2'd1 ? back_base : front_base;
        // (ku5p-x86) Not for a blend that does not look at it: destination factor 0 and a source factor that is not the destination's colour. Unreal draws
        // its first pass that way (one, zero).
        need_color_read = work.alpha_mode[4] &&
                          !(work.alpha_mode[15:12] == 4'd0 && !(work.alpha_mode[11:8] inside {4'd2, 4'd6}));
        need_aux_read = work.fbz_mode[4] ||
                        (work.alpha_mode[4] && work.fbz_mode[18]);
        stream_textured = work.fbz_color_path[27];
        stream_needs_join = stream_textured || need_color_read || need_aux_read;
        stream_output = state == ST_TRI_STREAM ||
                        state == ST_TRI_STREAM_DRAIN;
        stream_dispatch = stream_output && stream_issue_valid && !held_back &&
            (!stream_textured || texture_sample_ready) &&
            (!need_color_read || fb_color_lookup_ready) &&
            (!need_aux_read || fb_aux_lookup_ready);
        stream_issue_slot_ready = !stream_issue_valid ||
            (stream_needs_join ? stream_dispatch : pixel_input_ready);
        stream_step = state == ST_TRI_STREAM && walk_valid && stream_issue_slot_ready &&
                      stream_pending_count < STREAM_FIFO_DEPTH && !tickets_low;
        stream_issue = stream_step;
        last_step = stream_step && raster_x == walk_last;
        // The next triangle: its rows are looked for as soon as the last row of this one has been taken; it begins when that row has been walked, its last pixel
        // has left the issue stage and, with a texture, the first stages of the texture unit (they look at the registers of the triangle)
        accept_triangle = command_valid && command_ready && !(lfb_valid && lfb_ready) &&
                          command.kind inside {SST1_COMMAND_TRIANGLE_FIXED, SST1_COMMAND_TRIANGLE_FLOAT};
        follow_go = command_follow_valid && !next_started && rows_own && !spans_busy && stream_output;
        accept_follow = next_started && !walk_valid && stream_output && !stream_issue_valid && sample_recent == 7'd0;
        command_follow_ready = accept_follow;
        spans_ready = state == ST_TRI_STREAM && (rows_own || accept_follow) && (!walk_valid || last_step);
        stream_texture_push = stream_dispatch && stream_needs_join;
        stream_leave = stream_output && stream_issue_valid && stream_issue_slot_ready;
        retire_place = stream_places[stream_fifo_head];
        stream_color_address = {stream_place.color_high, stream_place.low};
        stream_aux_address = {stream_place.aux_high, stream_place.low};
        stream_w_depth = compute_w_depth(stream_iter_w);
        stream_texture_pop = stream_output && stream_needs_join &&
            stream_join_count != 0 && pixel_input_ready &&
            (!stream_textured || texture_result_valid) &&
            (!need_color_read || fb_color_response_valid) &&
            (!need_aux_read || fb_aux_response_valid);
        stream_pipeline_fire = stream_needs_join ? stream_texture_pop :
            (stream_issue_valid && pixel_input_ready);
        stream_retire_valid = stream_fifo_count != 0;
        stream_retire_fire = stream_retire_valid &&
            (!stream_fifo_color_write[stream_fifo_head] || color_update_ready) &&
            (!stream_fifo_aux_write[stream_fifo_head] || aux_update_ready);

        lfb_x = {lfb_pixel_x[9:1], lfb_pixel_x[0] | lfb_step[0]};
        pipeline_pixel_x = pixel_source_lfb ? lfb_x[1:0] :
                           stream_needs_join ? stream_join_x[stream_join_head] : stream_pixel_x[1:0];
        pipeline_pixel_y = pixel_source_lfb ? lfb_pixel_y[1:0] :
                           stream_needs_join ? stream_join_y[stream_join_head] : stream_pixel_y[1:0];
        // (the rows of a triangle are cut at the clip rectangle by sst1_spans)
        pipeline_clip = !pixel_source_lfb || !work.fbz_mode[0] ||
            (lfb_x >= work.clip_left_right[25:16] && lfb_x < work.clip_left_right[9:0] &&
             lfb_pixel_y >= work.clip_low_y_high_y[25:16] && lfb_pixel_y < work.clip_low_y_high_y[9:0]);
        pipeline_stipple = stream_output && stream_needs_join ?
                               stream_join_stipple[stream_join_head] :
                           stream_output ? stream_stipple :
                                           pixel_stipple_latched;
        // (a pixel written by the host has none of these)
        pipeline_iter_rgb = !stream_output ? 24'd0 : stream_needs_join ? stream_join_rgb[stream_join_head] : stream_iter_rgb;
        pipeline_iter_alpha = !stream_output ? 8'd0 : stream_needs_join ? stream_join_alpha[stream_join_head] : stream_iter_alpha;
        pipeline_iter_z = !stream_output ? 16'd0 : stream_needs_join ? stream_join_z[stream_join_head] : stream_iter_z;
        pipeline_iter_w = !stream_output ? 16'hf001 : stream_needs_join ? stream_join_w[stream_join_head] : stream_w_depth;
        pipeline_texture_rgb = stream_output && stream_textured ? texture_result.rgb : 24'd0;
        pipeline_texture_alpha = stream_output && stream_textured ? texture_result.alpha : 8'd0;
        pipeline_destination_color = stream_output && need_color_read ?
                                     fb_color_response_data : destination_color;
        pipeline_destination_aux = stream_output && need_aux_read ?
                                   fb_aux_response_data : destination_aux;
        if (!work.fbz_mode[2])
            stipple_candidate = 1'b1;
        else if (work.fbz_mode[12])
            stipple_candidate = stipple_value[
                {pixel_source_lfb ? lfb_pixel_y[1:0] : raster_y[1:0],
                 ~(pixel_source_lfb ? lfb_x[2:0] :
                                      raster_x[2:0])}];
        else
            stipple_candidate = stipple_value[31];

        write_combiner_idle = color_write_idle && aux_write_idle && !color_update_valid && !aux_update_valid &&
                              fb_color_cache_idle && fb_aux_cache_idle;
        command_ready = state == ST_IDLE && memory_enable &&
                        write_combiner_idle;
        lfb_ready = state == ST_IDLE && memory_enable && write_combiner_idle;
        idle = state == ST_IDLE && write_combiner_idle;
        lfb_read_rsp_valid = state == ST_LFB_READ_RSP;
        legacy_mem_rsp_ready = state == ST_LFB_READ_WAIT ||
                               (state == ST_TRI_PREFETCH &&
                                ((mem_rsp.tag == 8'h20 && !triangle_aux_done) ||
                                 (mem_rsp.tag == 8'h21 && !triangle_color_done)));
        fb_color_cache_mem_rsp_valid = mem_rsp_valid &&
                                       mem_rsp.tag[7:4] == 4'h4;
        fb_aux_cache_mem_rsp_valid = mem_rsp_valid &&
                                     mem_rsp.tag[7:4] == 4'h5;
        mem_rsp_ready = mem_rsp.tag[7:4] inside {4'h4, 4'h5} ? !color_update_valid && !aux_update_valid : legacy_mem_rsp_ready;
        texture_sample_valid = stream_output && stream_textured && stream_issue_valid && !held_back &&
                                   (!need_color_read || fb_color_lookup_ready) &&
                                   (!need_aux_read || fb_aux_lookup_ready);
        texture_sample = '0;
        texture_sample.pixel_x = stream_pixel_x;
        texture_sample.pixel_y = stream_pixel_y;
        texture_sample.s_over_w = stream_iter_s;
        texture_sample.t_over_w = stream_iter_t;
        texture_sample.one_over_w = stream_iter_tw;
        texture_sample.dsdx = work.triangle_parameters[19];
        texture_sample.dtdx = work.triangle_parameters[20];
        texture_sample.dsdy = work.triangle_parameters[27];
        texture_sample.dtdy = work.triangle_parameters[28];
        texture_sample.state = work;
        texture_result_ready = stream_output && stream_textured &&
                               stream_join_count != 0 && pixel_input_ready &&
                                   (!need_color_read || fb_color_response_valid) &&
                                   (!need_aux_read || fb_aux_response_valid);
        fb_color_lookup_valid = stream_output && need_color_read && !held_back &&
            stream_issue_valid && (!stream_textured || texture_sample_ready) &&
            (!need_aux_read || fb_aux_lookup_ready);
        fb_aux_lookup_valid = stream_output && need_aux_read && !held_back &&
            stream_issue_valid && (!stream_textured || texture_sample_ready) &&
            (!need_color_read || fb_color_lookup_ready);
        fb_color_response_ready = stream_output && need_color_read &&
            stream_join_count != 0 && pixel_input_ready &&
            (!stream_textured || texture_result_valid) &&
            (!need_aux_read || fb_aux_response_valid);
        fb_aux_response_ready = stream_output && need_aux_read &&
            stream_join_count != 0 && pixel_input_ready &&
            (!stream_textured || texture_result_valid) &&
            (!need_color_read || fb_color_response_valid);

        active_write_aux = state == ST_TRI_WRITE_AUX ||
                           (state == ST_LFB_WRITE && lfb_step[1]);
        active_write_address = active_write_aux ? lfb_aux_address : lfb_color_address;
        active_write_valid =
            state == ST_LFB_WRITE ? (lfb_step[1] ? lfb_aux_valid : lfb_color_valid) :
            state == ST_TRI_WRITE_COLOR ? pixel_color_write :
            state == ST_TRI_WRITE_AUX && pixel_aux_write;
        write_update_ready = active_write_aux ? aux_update_ready :
                                                color_update_ready;
        write_update_valid = active_write_valid && memory_enable &&
                             active_write_address < memory_size;       // (both even)
        write_update_fire = write_update_valid && write_update_ready;
        color_combiner_update_valid = stream_output ?
            stream_retire_valid &&
                stream_fifo_color_write[stream_fifo_head] :
            write_update_valid && !active_write_aux;
        aux_combiner_update_valid = stream_output ?
            stream_retire_valid && stream_fifo_aux_write[stream_fifo_head] :
            write_update_valid && active_write_aux;
        color_combiner_update_address = stream_output ?
            {retire_place.color_high, retire_place.low} : lfb_color_address;
        aux_combiner_update_address = stream_output ?
            {retire_place.aux_high, retire_place.low} : lfb_aux_address;
        color_combiner_update_data = stream_output ? stream_fifo_color_value[stream_fifo_head] :
            state == ST_IDLE ? rgb888_to_565(now.color1[23:0]) :
            pixel_source_lfb ? pixel_color_value : rgb888_to_565(lfb_rgb);
        aux_combiner_update_data = stream_output ? stream_fifo_aux_value[stream_fifo_head] :
            state == ST_IDLE ? now.za_color[15:0] :
            pixel_source_lfb ? pixel_aux_value : lfb_aux_value;
        write_flush_valid = state == ST_WRITE_DRAIN;

        // Pixels of the host that are blended or tested: the line read last is kept, once for each plane (both pixels of a word are in it)
        color_span_hit = color_span_valid &&
                         color_span_line == lfb_color_address[23:4];
        aux_span_hit = aux_span_valid &&
                       aux_span_line == lfb_aux_address[23:4];
        response_word = mem_rsp.rdata[lfb_color_address[3:2]*32 +: 32];
        response_half = lfb_color_address[1] ? response_word[31:16] : response_word[15:0];
        cached_color_value = color_span_data[lfb_color_address[3:1]*16 +: 16];
        cached_aux_value = aux_span_data[lfb_aux_address[3:1]*16 +: 16];
        color_value_ready = color_span_hit;
        aux_value_ready = aux_span_hit;

        read_request = '0;
        read_request.beats = 8'd1;
        read_request.order_class = SST1_ORDER_SOURCE;
        read_request.write = 1'b0;
        read_request_valid = 1'b0;
        fill_plane_on = fill_aux ? work.fbz_mode[10] : work.fbz_mode[9];
        for (int lane = 0; lane < 8; lane++)
            fill_lanes[lane] = {fill_group, 3'(lane)} >= fill_left && {fill_group, 3'(lane)} < fill_right;
        // a line of the memory has two groups: both in one write when all of them is filled
        fill_twice = !fill_address[4] && &fill_lanes && {fill_group, 3'd0} + 12'd16 <= {1'b0, fill_right};
        fill_row_end = {fill_group, 3'd0} + (fill_twice ? 12'd16 : 12'd8) >= {1'b0, fill_right};
        if (state == ST_FILL) begin
            read_request_valid = fill_row_ready && fill_plane_on && |fill_lanes;
            read_request.write = 1'b1;
            read_request.addr = {16'd0, fill_address};
            read_request.twice = fill_twice;
            for (int lane = 0; lane < 8; lane++)
                read_request.wstrb[2*lane +: 2] = {2{fill_lanes[lane]}};
            read_request.tag = 8'h01;
            read_request.source = SST1_MEM_FB_WRITE;
        end else if (state == ST_LFB_READ_REQ) begin
            read_request_valid = 1'b1;
            read_request.addr = {16'd0, lfb_color_address[23:4], 4'd0};
            read_request.tag = 8'h10;
            read_request.source = SST1_MEM_FB_COLOR;
        end else if (state == ST_TRI_PREFETCH &&
                     triangle_aux_request_pending && !aux_value_ready) begin
            read_request_valid = 1'b1;
            read_request.addr = {16'd0, lfb_aux_address[23:4], 4'd0};
            read_request.tag = 8'h20;
            read_request.source = SST1_MEM_FB_AUX;
        end else begin
            read_request_valid = state == ST_TRI_PREFETCH &&
                                 triangle_color_request_pending && !color_value_ready;
            read_request.addr = {16'd0, lfb_color_address[23:4], 4'd0};
            read_request.tag = 8'h21;
            read_request.source = SST1_MEM_FB_COLOR;
        end
        if (read_request.addr[23:0] >= memory_size)
            read_request_valid = 1'b0;

        // Who may ask. A request that is not taken at once stays (every source
        // keeps its own as it is until then).
        mem_arb_select_valid = 1'b1;
        if (color_mem_req_valid)
            mem_arb_select = MEM_ARB_COLOR_WRITE;
        else if (aux_mem_req_valid)
            mem_arb_select = MEM_ARB_AUX_WRITE;
        else if (fb_aux_cache_mem_req_valid)
            mem_arb_select = MEM_ARB_AUX_READ;
        else if (fb_color_cache_mem_req_valid)
            mem_arb_select = MEM_ARB_COLOR_READ;
        else begin
            mem_arb_select = MEM_ARB_LEGACY_READ;
            mem_arb_select_valid = read_request_valid;
        end
        mem_source = mem_hold_valid ? mem_hold_source : mem_arb_select;

        mem_req_valid = mem_hold_valid || mem_arb_select_valid;
        case (mem_source)
            MEM_ARB_AUX_READ: mem_req = fb_aux_cache_mem_req;
            MEM_ARB_COLOR_READ: mem_req = fb_color_cache_mem_req;
            default: begin
                mem_req = read_request;
                mem_req.addr = memory_base + read_request.addr;
            end
        endcase
        if (mem_source inside {MEM_ARB_COLOR_WRITE, MEM_ARB_AUX_WRITE}) begin
            mem_req.addr = memory_base + {16'd0, mem_source == MEM_ARB_AUX_WRITE ? aux_drain_line : color_drain_line, 4'd0};
            for (int lane = 0; lane < 8; lane++)
                mem_req.wstrb[2*lane +: 2] = {2{mem_source == MEM_ARB_AUX_WRITE ? aux_drain_strobe[lane] : color_drain_strobe[lane]}};
            mem_req.beats = 8'd1;
            mem_req.tag = 8'h01;
            mem_req.source = mem_source == MEM_ARB_AUX_WRITE ? SST1_MEM_FB_AUX : SST1_MEM_FB_COLOR;
            mem_req.order_class = SST1_ORDER_SOURCE;
            mem_req.write = 1'b1;
        end
        // (what a read has here does not matter; a fill finds its color in either line)
        mem_req.wdata = mem_source == MEM_ARB_AUX_WRITE || (mem_source == MEM_ARB_LEGACY_READ && fill_aux) ?
                        aux_line_data[aux_drain_index] : color_line_data[color_drain_index];
        color_mem_req_ready = mem_req_ready && mem_req_valid && mem_source == MEM_ARB_COLOR_WRITE;
        aux_mem_req_ready = mem_req_ready && mem_req_valid && mem_source == MEM_ARB_AUX_WRITE;
        fb_aux_cache_mem_req_ready = mem_req_ready && mem_req_valid && mem_source == MEM_ARB_AUX_READ;
        fb_color_cache_mem_req_ready = mem_req_ready && mem_req_valid && mem_source == MEM_ARB_COLOR_READ;
        legacy_mem_req_ready = mem_req_ready && mem_req_valid && mem_source == MEM_ARB_LEGACY_READ;
        request_fire = read_request_valid && legacy_mem_req_ready;

        perf_events = '0;
        perf_events.raster_candidate = stream_step;
        perf_events.pixel_issue = stream_issue;
        perf_events.pixel_retire = stream_retire_fire;
        perf_events.join_allocate = stream_texture_push;
        perf_events.join_complete = stream_texture_pop;
        perf_events.pixel_pass = stream_retire_fire &&
                                 stream_fifo_accepted[stream_fifo_head];
        perf_events.chroma_fail = stream_retire_fire &&
                                  stream_fifo_chroma_failed[stream_fifo_head];
        perf_events.depth_fail = stream_retire_fire &&
                                 stream_fifo_depth_failed[stream_fifo_head];
        perf_events.alpha_fail = stream_retire_fire &&
                                 stream_fifo_alpha_failed[stream_fifo_head];
        perf_events.color_read = fb_color_lookup_valid &&
                                 fb_color_lookup_ready;
        perf_events.aux_read = fb_aux_lookup_valid && fb_aux_lookup_ready;
        perf_events.color_update = color_combiner_update_valid &&
                                   color_update_ready;
        perf_events.aux_update = aux_combiner_update_valid && aux_update_ready;
        perf_events.color_drain = color_mem_req_valid && color_mem_req_ready;
        perf_events.aux_drain = aux_mem_req_valid && aux_mem_req_ready;
        perf_events.pending_occupancy = 7'(stream_pending_count);
        perf_events.join_occupancy = 7'(stream_join_count);
        perf_events.color_cache = fb_color_cache_perf;
        perf_events.aux_cache = fb_aux_cache_perf;
    end

    // (ku5p-x86) Where an access of the host goes: one address for reads and writes, in LUTs: from the same sums behind the state Vivado 2025.2 makes a DSP
    // cascade that adds -1. In a write of 32 bits a pixel the addresses are twice as far apart.
    wire        lfb_wide = lfb.write && now.lfb_mode[3:0] inside {4'd4, 4'd5, 4'd12, 4'd13, 4'd14};
    wire [21:0] lfb_mapped     = lfb_wide ? lfb.offset >> 1 : lfb.offset;
    wire        lfb_flip       = !lfb.write && now.lfb_mode[8] ? now.fbz_mode[17] : now.lfb_mode[13];
    wire [10:0] lfb_y          = lfb_flip ? {1'b0, now.video_dimensions[25:16]} - 11'd1 - {1'b0, lfb_mapped[20:11]} : {1'b0, lfb_mapped[20:11]};
    wire [1:0]  lfb_buffer     = lfb.write ? now.lfb_mode[5:4] : now.lfb_mode[7:6];
    (* use_dsp = "no" *) wire [23:0] lfb_row;
    (* use_dsp = "no" *) wire [23:0] lfb_place;
    assign lfb_row   = {13'd0, lfb_y} * {13'd0, now.fbi_init1[7:4], 7'd0};
    assign lfb_place = lfb_row + {13'd0, lfb_mapped[10:1], 1'b0};
    // The address of a group of eight pixels of a fast fill (the buffers begin at multiples of 4 KB). The row is known a clock after its number.
    wire [23:0] fill_base = fill_aux ? aux_base : draw_base;
    assign fill_address = fill_row + {fill_base[23:12], fill_group, 4'd0};
    always_ff @(posedge clk) fill_row <= 24'(fill_y * row_width);

    // The place of the pixel in its buffer (24 bits, as the sums with the bases): the row's when the row begins
    assign stream_place_next = raster_row + raster_x * 2;
    always_comb begin
        stream_place_following = stream_place;
        if (stream_step)
            stream_place_following = '{low: stream_place_next[11:0], color_high: stream_place_next[23:12] + draw_base[23:12], aux_high: stream_place_next[23:12] + aux_base[23:12]};
    end

    // Registers without a reset: nobody looks before they are written
    always_ff @(posedge clk) begin
        if (state == ST_IDLE) begin
            lfb_enable <= lfb.byte_enable;
            for (int b = 0; b < 4; b++)
                lfb_word[8*b +: 8] <= lfb.data[8*(2'(b) ^ {now.lfb_mode[11] && !(now.lfb_mode[3:0] inside {4'd4, 4'd5}), 1'b0} ^ {2{now.lfb_mode[12]}}) +: 8];
            lfb_place_low <= lfb_place[11:0];
            lfb_color_high <= lfb_place[23:12] + (!lfb.write && lfb_buffer == 2'd2 ? {2'd0, now.fbi_init2[19:11], 1'b0} :
                                                  (lfb_buffer == 2'd1) != displayed_buffer[0] ? {3'd0, now.fbi_init2[19:11]} : 12'd0);
            lfb_aux_high <= lfb_place[23:12] + {2'd0, now.fbi_init2[19:11], 1'b0};
            lfb_pixel_x <= lfb_mapped[10:1];
            lfb_pixel_y <= lfb_y[9:0];
        end
        stream_place <= stream_place_following;
        if (stream_leave)
            stream_places[stream_join_tail] <= stream_place;
        if (mem_rsp_valid && mem_rsp_ready && mem_rsp.tag == 8'h20) begin
            aux_span_line <= lfb_aux_address[23:4];
            aux_span_data <= mem_rsp.rdata;
        end else if (write_update_fire && active_write_aux && aux_span_hit)
            aux_span_data[lfb_aux_address[3:1]*16 +: 16] <= aux_combiner_update_data;
        if (mem_rsp_valid && mem_rsp_ready && mem_rsp.tag == 8'h21) begin
            color_span_line <= lfb_color_address[23:4];
            color_span_data <= mem_rsp.rdata;
        end else if (write_update_fire && !active_write_aux && color_span_hit)
            color_span_data[lfb_color_address[3:1]*16 +: 16] <= color_combiner_update_data;
    end

    always_ff @(posedge clk) begin : engine
        logic signed [47:0] red_value;
        logic signed [47:0] green_value;
        logic signed [47:0] blue_value;
        logic signed [47:0] z_value;
        logic signed [47:0] alpha_value;
        logic signed [63:0] w_value;
        logic signed [63:0] tw_value;
        logic signed [63:0] s_value;
        logic signed [63:0] t_value;
        logic signed [17:0] dx_subpixel;
        logic signed [17:0] dy_subpixel;
        logic [31:0] read_word;

        if (!reset_n) begin
            state <= ST_IDLE;
            taken <= '0;
            lfb_read_rsp_data <= '0;
            lfb_read_rsp_error <= 1'b0;
            pixels_in <= '0;
            chroma_fail <= '0;
            zfunc_fail <= '0;
            afunc_fail <= '0;
            pixels_out <= '0;
            stipple_value <= '0;
            pixel_source_lfb <= 1'b0;
            destination_color <= '0;
            destination_aux <= '0;
            pixel_stipple_latched <= 1'b1;
            last_alpha <= 32'd0;
            last_w <= 32'd0;
            walk_valid <= 1'b0;
            rows_own <= 1'b1;
            next_started <= 1'b0;
            sample_recent <= '0;
            layout_seen <= '0;
            triangle_aux_request_pending <= 1'b0;
            triangle_aux_done <= 1'b0;
            triangle_color_request_pending <= 1'b0;
            triangle_color_done <= 1'b0;
            mem_hold_valid <= 1'b0;
            mem_hold_source <= MEM_ARB_LEGACY_READ;
            color_span_valid <= 1'b0;
            aux_span_valid <= 1'b0;
            stream_issue_valid <= 1'b0;
            stream_address_valid <= '0;
            stream_fifo_head <= '0;
            stream_fifo_tail <= '0;
            stream_fifo_count <= '0;
            stream_pending_count <= '0;
            stream_pixel_x <= '0;
            stream_pixel_y <= '0;
            stream_stipple <= 1'b1;
            stream_iter_rgb <= '0;
            stream_iter_alpha <= '0;
            stream_iter_z <= '0;
            stream_iter_w <= '0;
            stream_iter_tw <= '0;
            stream_iter_s <= '0;
            stream_iter_t <= '0;
            stream_join_head <= '0;
            stream_join_tail <= '0;
            stream_join_count <= '0;
            fb_invalidate_all <= 1'b0;
            fill_row_ready <= 1'b0;
        end else begin
            // The read caches follow the writes of triangles and of the host. Only a fast fill passes them, and a new layout of the buffers could show one
            // place to both of them.
            fb_invalidate_all <= command_valid && command_ready && !(lfb_valid && lfb_ready) &&
                                 (command.kind == SST1_COMMAND_FASTFILL ||
                                  {command.state.fbi_init1[7:4], command.state.fbi_init2[19:11]} != layout_seen);
            if (command_valid && command_ready)
                layout_seen <= {command.state.fbi_init1[7:4], command.state.fbi_init2[19:11]};
            if (follow_go) begin next_started <= 1'b1; rows_own <= 1'b0; end
            if (accept_follow) begin next_started <= 1'b0; rows_own <= 1'b1; taken <= command.state; end
            sample_recent <= {sample_recent[5:0], texture_sample_valid && texture_sample_ready};
            if (stream_issue_slot_ready)
                stream_issue_valid <= stream_issue;
            stream_address_valid <= {stream_address_valid[4:0],
                                     stream_pipeline_fire};
            if (stream_texture_push) begin
                stream_join_x[stream_join_tail] <= stream_pixel_x[1:0];
                stream_join_y[stream_join_tail] <= stream_pixel_y[1:0];
                stream_join_stipple[stream_join_tail] <= stream_stipple;
                stream_join_rgb[stream_join_tail] <= stream_iter_rgb;
                stream_join_alpha[stream_join_tail] <= stream_iter_alpha;
                stream_join_z[stream_join_tail] <= stream_iter_z;
                stream_join_w[stream_join_tail] <= stream_w_depth;
            end
            if (stream_leave)                        // (also of the pixels that wait for nothing: the number of their place)
                stream_join_tail <= stream_join_tail + 1'b1;
            if (stream_output && stream_pipeline_fire)
                stream_join_head <= stream_join_head + 1'b1;
            case ({stream_texture_push, stream_texture_pop})
                2'b10: stream_join_count <= stream_join_count + 1'b1;
                2'b01: stream_join_count <= stream_join_count - 1'b1;
                default: stream_join_count <= stream_join_count;
            endcase

            if (stream_output && pixel_output_valid) begin
                stream_fifo_accepted[stream_fifo_tail] <= pixel_accepted;
                stream_fifo_chroma_failed[stream_fifo_tail] <=
                    pixel_chroma_failed;
                stream_fifo_depth_failed[stream_fifo_tail] <=
                    pixel_depth_failed;
                stream_fifo_alpha_failed[stream_fifo_tail] <=
                    pixel_alpha_failed;
                stream_fifo_color_write[stream_fifo_tail] <=
                    pixel_color_write;
                stream_fifo_color_value[stream_fifo_tail] <=
                    pixel_color_value;
                stream_fifo_aux_write[stream_fifo_tail] <= pixel_aux_write;
                stream_fifo_aux_value[stream_fifo_tail] <= pixel_aux_value;
                stream_fifo_tail <= stream_fifo_tail + 1'b1;
            end
            if (stream_retire_fire) begin
                if (stream_fifo_chroma_failed[stream_fifo_head])
                    chroma_fail <= {8'd0, chroma_fail[23:0] + 1'b1};
                if (stream_fifo_depth_failed[stream_fifo_head])
                    zfunc_fail <= {8'd0, zfunc_fail[23:0] + 1'b1};
                if (stream_fifo_alpha_failed[stream_fifo_head])
                    afunc_fail <= {8'd0, afunc_fail[23:0] + 1'b1};
                if (stream_fifo_accepted[stream_fifo_head])
                    pixels_out <= {8'd0, pixels_out[23:0] + 1'b1};
                if (stream_fifo_color_write[stream_fifo_head])
                    color_span_valid <= 1'b0;
                if (stream_fifo_aux_write[stream_fifo_head])
                    aux_span_valid <= 1'b0;
                stream_fifo_head <= stream_fifo_head + 1'b1;
            end
            case ({stream_output && pixel_output_valid, stream_retire_fire})
                2'b10: stream_fifo_count <= stream_fifo_count + 1'b1;
                2'b01: stream_fifo_count <= stream_fifo_count - 1'b1;
                default: stream_fifo_count <= stream_fifo_count;
            endcase
            case ({stream_issue, stream_retire_fire})
                2'b10: stream_pending_count <= stream_pending_count + 1'b1;
                2'b01: stream_pending_count <= stream_pending_count - 1'b1;
                default: stream_pending_count <= stream_pending_count;
            endcase

            if (!mem_hold_valid && mem_arb_select_valid && !mem_req_ready) begin
                mem_hold_valid <= 1'b1;
                mem_hold_source <= mem_arb_select;
            end else if (mem_hold_valid && mem_req_ready) begin
                mem_hold_valid <= 1'b0;
            end
            case (state)
                ST_IDLE: begin
                    if (state_taken && now.stipple_fresh)
                        stipple_value <= now.stipple;
                    if (lfb_valid && lfb_ready) begin
                        taken.fbz_color_path <= now.fbz_color_path;
                        taken.fog_mode <= now.fog_mode;
                        taken.alpha_mode <= now.alpha_mode;
                        taken.fbi_init1 <= now.fbi_init1;
                        taken.fbi_init2 <= now.fbi_init2;
                        taken.video_dimensions <= now.video_dimensions;
                        lfb_step <= 3'd0;
                        pixel_source_lfb <= lfb.write && now.lfb_mode[8];
                        state <= !lfb.write ? ST_LFB_READ_REQ :
                                 now.lfb_mode[8] ? ST_LFB_PIPE_SETUP : ST_LFB_WRITE;
                    end else if (command_valid && command_ready) begin
                        taken <= command.state;
                        if (command.kind == SST1_COMMAND_FASTFILL) begin
                            fill_left <= now.clip_left_right[25:16];
                            fill_right <= now.clip_left_right[9:0];
                            if (now.fbz_mode[17]) begin
                                fill_high <= command.state.video_dimensions[25:16] -
                                             now.clip_low_y_high_y[25:16];
                            end else begin
                                fill_high <= now.clip_low_y_high_y[9:0];
                            end
                            fill_group <= {1'b0, now.clip_left_right[25:19]};
                            fill_y <= now.fbz_mode[17] ?
                                      command.state.video_dimensions[25:16] -
                                      now.clip_low_y_high_y[9:0] :
                                      now.clip_low_y_high_y[25:16];
                            fill_aux <= 1'b0;
                            color_span_valid <= 1'b0;
                            aux_span_valid <= 1'b0;
                            state <= ST_FILL;
                        end else if (command.kind inside {SST1_COMMAND_TRIANGLE_FIXED,
                                                         SST1_COMMAND_TRIANGLE_FLOAT}) begin
                            pixel_source_lfb <= 1'b0;
                            walk_valid <= 1'b0;
                            state <= ST_TRI_STREAM;
                        end else if (command.kind == SST1_COMMAND_NOP &&
                                     command.command_data[0]) begin
                            pixels_in <= '0;
                            chroma_fail <= '0;
                            zfunc_fail <= '0;
                            afunc_fail <= '0;
                            pixels_out <= '0;
                        end
                    end
                end

                ST_LFB_WRITE: begin
                    if (!active_write_valid || write_update_fire) begin
                        if (lfb_step == 3'd3)
                            state <= ST_WRITE_DRAIN;
                        else
                            lfb_step <= lfb_step + 1'b1;
                    end
                end
                ST_LFB_READ_REQ: if (request_fire) state <= ST_LFB_READ_WAIT;
                ST_LFB_READ_WAIT: if (mem_rsp_valid && mem_rsp_ready) begin
                    read_word = response_word;
                    if (work.lfb_mode[15])
                        read_word = {read_word[15:0], read_word[31:16]};
                    if (work.lfb_mode[16])
                        read_word = {read_word[7:0], read_word[15:8],
                                     read_word[23:16], read_word[31:24]};
                    lfb_read_rsp_data <= read_word;
                    lfb_read_rsp_error <= mem_rsp.error;
                    state <= ST_LFB_READ_RSP;
                end
                ST_LFB_READ_RSP: if (lfb_read_rsp_ready) state <= ST_IDLE;

                ST_LFB_PIPE_SETUP: begin
                    if (lfb_pixel_valid) begin
                        pixel_stipple_latched <= stipple_candidate;
                        if (!work.fbz_mode[12])
                            stipple_value <= {stipple_value[30:0], stipple_value[31]};
                        triangle_aux_request_pending <= need_aux_read;
                        triangle_aux_done <= !need_aux_read;
                        triangle_color_request_pending <= need_color_read;
                        triangle_color_done <= !need_color_read;
                        state <= ST_TRI_PREFETCH;
                    end else if (!lfb_step[0]) begin
                        lfb_step <= 3'd1;
                    end else begin
                        state <= ST_WRITE_DRAIN;
                    end
                end

                ST_FILL: begin
                    fill_row_ready <= 1'b1;
                    if (!fill_row_ready) begin
                        // (fill_row is worked out) behind the last row; or there is nothing in the rectangle at all (as it was given: turned upside down, 481..480 would be 2,047 rows)
                        if (fill_y >= fill_high || fill_left >= fill_right || work.clip_low_y_high_y[25:16] >= work.clip_low_y_high_y[9:0]) begin
                            fill_row_ready <= 1'b0;
                            state <= ST_WRITE_DRAIN;
                        end
                    end else if (!read_request_valid || request_fire) begin
                        if (fill_plane_on && !fill_row_end) begin
                            fill_group <= fill_group + (fill_twice ? 8'd2 : 8'd1);
                        end else begin
                            fill_group <= {1'b0, work.clip_left_right[25:19]};
                            fill_aux <= !fill_aux;
                            if (fill_aux) begin
                                pixels_out <= {8'd0, pixels_out[23:0] + 24'(fill_right - fill_left)};
                                fill_row_ready <= 1'b0;
                                fill_y <= fill_y + 1'b1;
                            end
                        end
                    end
                end

                ST_TRI_STREAM: begin
                    if (stream_step) begin
                        if (stream_issue) begin
                            dx_subpixel = (raster_x <<< 4) + 8 - ax;
                            dy_subpixel = (raster_y <<< 4) + 8 - ay;
                            red_value = $signed(work.triangle_parameters[6]) +
                                (($signed(work.triangle_parameters[14]) * dx_subpixel +
                                  $signed(work.triangle_parameters[22]) * dy_subpixel) >>> 4);
                            green_value = $signed(work.triangle_parameters[7]) +
                                (($signed(work.triangle_parameters[15]) * dx_subpixel +
                                  $signed(work.triangle_parameters[23]) * dy_subpixel) >>> 4);
                            blue_value = $signed(work.triangle_parameters[8]) +
                                (($signed(work.triangle_parameters[16]) * dx_subpixel +
                                  $signed(work.triangle_parameters[24]) * dy_subpixel) >>> 4);
                            z_value = $signed(work.triangle_parameters[9]) +
                                (($signed(work.triangle_parameters[17]) * dx_subpixel +
                                  $signed(work.triangle_parameters[25]) * dy_subpixel) >>> 4);
                            alpha_value = $signed(work.triangle_parameters[10]) +
                                (($signed(work.triangle_parameters[18]) * dx_subpixel +
                                  $signed(work.triangle_parameters[26]) * dy_subpixel) >>> 4);
                            w_value = stw_parameter(work, 13) +
                                ((stw_parameter(work, 21) * dx_subpixel +
                                  stw_parameter(work, 29) * dy_subpixel) >>> 4);
                            tw_value = tmu_w_parameter(work, 0) +
                                ((tmu_w_parameter(work, 1) * dx_subpixel +
                                  tmu_w_parameter(work, 2) * dy_subpixel) >>> 4);
                            s_value = stw_parameter(work, 11) +
                                ((stw_parameter(work, 19) * dx_subpixel +
                                  stw_parameter(work, 27) * dy_subpixel) >>> 4);
                            t_value = stw_parameter(work, 12) +
                                ((stw_parameter(work, 20) * dx_subpixel +
                                  stw_parameter(work, 28) * dy_subpixel) >>> 4);
                            stream_pixel_x <= raster_x[9:0];
                            stream_pixel_y <= raster_y[9:0];
                            stream_stipple <= stipple_candidate;
                            stream_iter_rgb <= {clamp_color(red_value),
                                                clamp_color(green_value),
                                                clamp_color(blue_value)};
                            stream_iter_alpha <= clamp_color(alpha_value);
                            stream_iter_z <= clamp_depth(z_value);
                            stream_iter_w <= w_value;
                            stream_iter_tw <= tw_value;
                            stream_iter_s <= s_value;
                            stream_iter_t <= t_value;
                            pixels_in <= {8'd0, pixels_in[23:0] + 1'b1};
                            last_alpha <= alpha_value[31:0];
                            last_w <= w_value[31:0];
                            if (!work.fbz_mode[12])
                                stipple_value <= {stipple_value[30:0],
                                                  stipple_value[31]};
                        end
                        raster_x <= raster_x + 1'b1;
                    end
                    if (!walk_valid || last_step) begin
                        walk_valid <= spans_valid && (rows_own || accept_follow);
                        raster_x <= spans_first;
                        raster_y <= spans_y;
                        raster_row <= (work.fbz_mode[17] ?
                                       (work.video_dimensions[25:16] - 1'b1 - spans_y) :
                                       spans_y) * row_width;
                        walk_last <= spans_last;
                        if (!walk_valid && rows_own && !spans_busy)
                            state <= ST_TRI_STREAM_DRAIN;
                    end
                end

                ST_TRI_STREAM_DRAIN: begin
                    if (accept_follow)
                        state <= ST_TRI_STREAM;
                    else if (stream_pending_count == 0 && !next_started && !follow_go &&
                        stream_fifo_count == 0 && !stream_issue_valid &&
                        stream_join_count == 0 && stream_address_valid == 0)
                        state <= ST_WRITE_DRAIN;
                end

                ST_TRI_PREFETCH: begin
                    if (triangle_aux_request_pending && aux_value_ready) begin
                        destination_aux <= cached_aux_value;
                        triangle_aux_request_pending <= 1'b0;
                        triangle_aux_done <= 1'b1;
                    end
                    if (triangle_color_request_pending && color_value_ready) begin
                        destination_color <= cached_color_value;
                        triangle_color_request_pending <= 1'b0;
                        triangle_color_done <= 1'b1;
                    end
                    if (request_fire) begin
                        if (read_request.tag == 8'h20)
                            triangle_aux_request_pending <= 1'b0;
                        else if (read_request.tag == 8'h21)
                            triangle_color_request_pending <= 1'b0;
                    end
                    if (mem_rsp_valid && mem_rsp_ready) begin
                        if (mem_rsp.tag == 8'h20) begin
                            aux_span_valid <= !mem_rsp.error;
                            destination_aux <= response_half;
                            triangle_aux_done <= 1'b1;
                        end else if (mem_rsp.tag == 8'h21) begin
                            color_span_valid <= !mem_rsp.error;
                            destination_color <= response_half;
                            triangle_color_done <= 1'b1;
                        end
                    end
                    if ((triangle_aux_done ||
                         (triangle_aux_request_pending && aux_value_ready) ||
                         (mem_rsp_valid && mem_rsp_ready && mem_rsp.tag == 8'h20)) &&
                        (triangle_color_done ||
                         (triangle_color_request_pending && color_value_ready) ||
                         (mem_rsp_valid && mem_rsp_ready && mem_rsp.tag == 8'h21)))
                        state <= ST_TRI_EVALUATE;
                end
                ST_TRI_EVALUATE: begin
                    if (pixel_input_ready)
                        state <= ST_TRI_PIPE_WAIT;
                end
                ST_TRI_PIPE_WAIT: if (pixel_output_valid) begin
                    if (pixel_chroma_failed)
                        chroma_fail <= {8'd0, chroma_fail[23:0] + 1'b1};
                    if (pixel_depth_failed)
                        zfunc_fail <= {8'd0, zfunc_fail[23:0] + 1'b1};
                    if (pixel_alpha_failed)
                        afunc_fail <= {8'd0, afunc_fail[23:0] + 1'b1};
                    if (pixel_accepted)
                        pixels_out <= {8'd0, pixels_out[23:0] + 1'b1};
                    if (pixel_color_write)
                        state <= ST_TRI_WRITE_COLOR;
                    else if (pixel_aux_write)
                        state <= ST_TRI_WRITE_AUX;
                    else
                        state <= ST_PIXEL_FINISH;
                end
                ST_TRI_WRITE_COLOR: begin
                    if (!active_write_valid || write_update_fire) begin
                        if (pixel_aux_write)
                            state <= ST_TRI_WRITE_AUX;
                        else
                            state <= ST_PIXEL_FINISH;
                    end
                end
                ST_TRI_WRITE_AUX: if (!active_write_valid || write_update_fire) begin
                    state <= ST_PIXEL_FINISH;
                end
                ST_PIXEL_FINISH: begin
                    if (!lfb_step[0]) begin
                        lfb_step <= 3'd1;
                        state <= ST_LFB_PIPE_SETUP;
                    end else begin
                        state <= ST_WRITE_DRAIN;
                    end
                end
                ST_WRITE_DRAIN: begin
                    if (write_combiner_idle)
                        state <= ST_IDLE;
                end
                default: state <= ST_IDLE;
            endcase
        end
    end

`ifndef SYNTHESIS
    property p_memory_request_stable;
        @(posedge clk) disable iff (!reset_n)
            mem_req_valid && !mem_req_ready |=> mem_req_valid && $stable(mem_req.addr) && $stable(mem_req.tag) && $stable(mem_req.beats) && $stable(mem_req.twice) &&
                $stable(mem_req.write) && (!mem_req.write || ($stable(mem_req.wdata) && $stable(mem_req.wstrb)));
    endproperty
    assert property (p_memory_request_stable);

    property p_lfb_response_stable;
        @(posedge clk) disable iff (!reset_n)
            lfb_read_rsp_valid && !lfb_read_rsp_ready |=>
                lfb_read_rsp_valid && $stable(lfb_read_rsp_data) &&
                $stable(lfb_read_rsp_error);
    endproperty
    assert property (p_lfb_response_stable);

    // (that every pixel reads what the ones before it have written is checked in sim/voodoo_bench.sv, with a copy of the frame buffer)
    always_ff @(posedge clk)
        if (reset_n && tickets_out > 9'd200) $fatal(1, "sst1_fbi: too many tickets out");
`endif

endmodule
