// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// (ku5p-x86) Words of 32 bits in block RAM, written by bytes, read a clock later. For the tables that were registers before; none of them is read in the clock
// in which it is written.
// A module of its own on purpose: with this memory inside sst1_regfile Vivado 2025.2 left out the upper three bytes of all the registers next to it.
module sst1_byte_ram #(
    parameter integer ADDRESS_BITS = 8
) (
    input  logic                    clk,
    input  logic [3:0]              write_enable,
    input  logic [ADDRESS_BITS-1:0] write_address,
    input  logic [31:0]             write_data,
    input  logic                    read_enable,
    input  logic [ADDRESS_BITS-1:0] read_address,
    output logic [31:0]             read_data
);
    (* ram_style = "block" *) logic [31:0] data [0:(1<<ADDRESS_BITS)-1];

    always_ff @(posedge clk) begin
        for (int b = 0; b < 4; b++)
            if (write_enable[b])
                data[write_address][8*b +: 8] <= write_data[8*b +: 8];
        if (read_enable)
            read_data <= data[read_address];
    end
endmodule
