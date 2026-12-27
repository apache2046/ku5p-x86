// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// The 32 KB of the texture cache for one of TREX's four simultaneous bilinear
// neighbors: a beat of a fill is written at once, one halfword is read; the
// caller includes the associative way in each address.
// (ku5p-x86) Each block RAM holds two bits of every halfword, so it selects the halfword itself (written 16 bits wide, read two): no multiplexer behind it.
module sst1_texture_cache_ram (
    input  logic          clk,
    input  logic          write_enable,
    input  logic [10:0]   write_address,             // of 16 bytes
    input  logic [127:0]  write_data,
    input  logic          read_enable,
    input  logic [13:0]   read_address,              // of 2 bytes
    output logic [15:0]   read_data
);
    for (genvar slice = 0; slice < 8; slice++) begin : slices
        (* ram_style = "block" *) logic [1:0] storage [0:16383];
        logic [1:0] read_bits;

        always_ff @(posedge clk)
            if (write_enable)
                for (int half = 0; half < 8; half++)
                    storage[{write_address, 3'(half)}] <= {write_data[half*16 + 8 + slice], write_data[half*16 + slice]};
        always_ff @(posedge clk)
            if (read_enable)
                read_bits <= storage[read_address];
        assign {read_data[8 + slice], read_data[slice]} = read_bits;
    end
endmodule
