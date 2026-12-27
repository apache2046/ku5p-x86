// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

module sst1_pci_fifo #(
    parameter int DEPTH = 64
) (
    input  logic                       clk,
    input  logic                       reset_n,
    input  logic                       push_valid,
    output logic                       push_ready,
    input  sst1_pkg::sst1_fifo_entry_t push_entry,
    output logic                       pop_valid,
    input  logic                       pop_ready,
    output sst1_pkg::sst1_fifo_entry_t pop_entry,
    output logic [$clog2(DEPTH+1)-1:0] occupancy
);
    localparam int POINTER_WIDTH = $clog2(DEPTH);
    localparam int COUNT_WIDTH = $clog2(DEPTH+1);
    localparam int ENTRY_WIDTH = $bits(sst1_pkg::sst1_fifo_entry_t);
    localparam logic [COUNT_WIDTH-1:0] DEPTH_COUNT = COUNT_WIDTH'(DEPTH);

`ifdef ZSST_XILINX
    logic full, empty;
    logic push_fire, pop_fire;
    logic [ENTRY_WIDTH-1:0] fifo_data;

    assign pop_valid = !empty;
    assign pop_entry = sst1_pkg::sst1_fifo_entry_t'(fifo_data);
    // In FWFT mode XPM_FIFO_SYNC has two output-prefetch slots in addition to
    // FIFO_WRITE_DEPTH.  Its physical `full` therefore does not describe the
    // DEPTH-entry queue exported by this module.  Gate writes with our logical
    // occupancy so the public free count never wraps at DEPTH+1/DEPTH+2.  A
    // simultaneous pop still permits a replacement write at logical full.
    assign push_ready = occupancy != DEPTH_COUNT || (pop_valid && pop_ready);
    assign push_fire = push_valid && push_ready;
    assign pop_fire = pop_valid && pop_ready;

    xpm_fifo_sync #(
        .CASCADE_HEIGHT(0),
        .DOUT_RESET_VALUE("0"),
        .ECC_MODE("no_ecc"),
        .FIFO_MEMORY_TYPE("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH(DEPTH),
        .FULL_RESET_VALUE(0),
        .PROG_EMPTY_THRESH(10),
        .PROG_FULL_THRESH(10),
        .RD_DATA_COUNT_WIDTH(1),
        .READ_DATA_WIDTH(ENTRY_WIDTH),
        .READ_MODE("fwft"),
        .SIM_ASSERT_CHK(0),
        .USE_ADV_FEATURES("0000"),
        .WAKEUP_TIME(0),
        .WRITE_DATA_WIDTH(ENTRY_WIDTH),
        .WR_DATA_COUNT_WIDTH(1)
    ) storage (
        .almost_empty(), .almost_full(), .data_valid(), .dbiterr(),
        .dout(fifo_data), .empty, .full, .overflow(), .prog_empty(),
        .prog_full(), .rd_data_count(), .rd_rst_busy(), .sbiterr(),
        .underflow(), .wr_ack(), .wr_data_count(), .wr_rst_busy(),
        .din(push_entry), .injectdbiterr(1'b0), .injectsbiterr(1'b0),
        .rd_en(pop_fire), .rst(!reset_n), .sleep(1'b0),
        .wr_clk(clk), .wr_en(push_fire)
    );

    always_ff @(posedge clk) begin
        if (!reset_n)
            occupancy <= '0;
        else begin
            case ({push_fire, pop_fire})
                2'b10: occupancy <= occupancy + 1'b1;
                2'b01: occupancy <= occupancy - 1'b1;
                default: ;
            endcase
        end
    end
`else
    // (ku5p-x86) Block RAM behind a register for its output and the register that is seen; an entry that finds the queue empty goes there directly. After an
    // almost empty queue pop_valid may be 0 for two clocks although occupancy is not, as with the XPM queue above.
    // Only what cannot be worked out again is stored: region, the register (already remapped) with its chips or the offset, data, bytes.
    localparam int RAW_WIDTH = 2 + 20 + 32 + 4;
    function automatic logic [RAW_WIDTH-1:0] pack(input sst1_pkg::sst1_fifo_entry_t e);
        return {e.region, e.region == sst1_pkg::SST1_REGION_REG ? {4'd0, e.chip_select, e.register_address} : e.region_offset[21:2], e.data, e.byte_enable};
    endfunction
    function automatic sst1_pkg::sst1_fifo_entry_t unpack(input logic [RAW_WIDTH-1:0] r);
        sst1_pkg::sst1_fifo_entry_t e;
        e = '0;
        e.region           = sst1_pkg::sst1_bar_region_t'(r[57:56]);
        e.region_offset    = {r[55:36], 2'b00};
        e.data             = r[35:4];
        e.byte_enable      = r[3:0];
        if (e.region == sst1_pkg::SST1_REGION_REG) begin
            e.register_address = r[47:36];
            e.chip_select      = r[51:48];
        end
        e.sync_required    = e.region == sst1_pkg::SST1_REGION_REG && sst1_regs_pkg::zsst1_reg_sync(e.register_address);
        e.float_alias      = e.region == sst1_pkg::SST1_REGION_REG && sst1_regs_pkg::zsst1_is_float_alias(e.register_address);
        e.float_target     = sst1_regs_pkg::zsst1_float_target(e.register_address);
        e.float_fraction   = sst1_regs_pkg::zsst1_float_fraction(e.register_address);
        e.float_width      = sst1_regs_pkg::zsst1_float_width(e.register_address);
        return e;
    endfunction
    (* ram_style = "block" *) logic [RAW_WIDTH-1:0] storage [0:DEPTH-1];
    logic [RAW_WIDTH-1:0]     next_entry;
    logic [ENTRY_WIDTH-1:0]   head_entry;
    logic                     next_valid, head_valid, seen;
    logic [POINTER_WIDTH:0]   read_pointer, write_pointer;
    wire                      push_fire = push_valid && push_ready;
    wire                      pop_fire  = pop_valid && pop_ready;
    wire                      head_free = !head_valid || pop_fire;
    wire                      behind    = read_pointer != write_pointer;
    wire                      direct    = push_fire && head_free && !next_valid && !behind;
    wire                      read      = behind && (!next_valid || head_free);

    assign push_ready = occupancy != DEPTH_COUNT || pop_fire;
    assign pop_valid  = head_valid;
    assign pop_entry  = sst1_pkg::sst1_fifo_entry_t'(head_entry);

    always_ff @(posedge clk) begin
        if (push_fire && !direct) storage[write_pointer[POINTER_WIDTH-1:0]] <= pack(push_entry);
        if (read) next_entry <= storage[read_pointer[POINTER_WIDTH-1:0]];
        if (head_free && (seen || push_fire)) head_entry <= unpack(next_valid ? next_entry : pack(push_entry));    // (0 until the first entry: the front end counts on it after a reset)
        if (!reset_n) begin
            read_pointer <= '0; write_pointer <= '0; next_valid <= 1'b0; head_valid <= 1'b0; occupancy <= '0; head_entry <= '0; seen <= 1'b0;
        end else begin
            if (push_fire) seen <= 1'b1;
            if (push_fire && !direct) write_pointer <= write_pointer + 1'b1;
            if (read) read_pointer <= read_pointer + 1'b1;
            if (read) next_valid <= 1'b1; else if (head_free) next_valid <= 1'b0;
            if (head_free) head_valid <= next_valid || direct;
            occupancy <= occupancy + COUNT_WIDTH'(push_fire) - COUNT_WIDTH'(pop_fire);
        end
    end
`endif

`ifndef SYNTHESIS
    property p_stable_while_stalled;
        @(posedge clk) disable iff (!reset_n)
            pop_valid && !pop_ready |=>
                pop_ready || (pop_valid && $stable(pop_entry));
    endproperty
    assert property (p_stable_while_stalled);

    property p_no_overflow;
        @(posedge clk) disable iff (!reset_n)
            occupancy <= DEPTH_COUNT;
    endproperty
    assert property (p_no_overflow);
`endif

endmodule
