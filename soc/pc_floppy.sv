// ============================================================================
// pc_floppy.sv — Standard IBM PC/AT Intel 82077AA Floppy Controller Stub
//                (No physical drives attached; clean HSFLOP.PDR / BIOS probe)
//
// I/O Ports (8-bit Legacy ISA byte interface, registered io_readdata):
//   0x3F2 (addr=3'd2): DOR  (Digital Output Register — bit2=nRESET, bit3=DMA/IRQ en)
//   0x3F4 (addr=3'd4): MSR  (read: Main Status Register) / DSR (write: bit7=SW reset)
//   0x3F5 (addr=3'd5): FIFO (command / parameter / result bytes)
//   0x3F7 (addr=3'd7): DIR  (read: 0x80 Disk Change / no media) / CCR (write: ignored)
//   (0x3F6 is Primary IDE Alternate Status / DevCtl — decoded by pc_ata_ide!)
//
// Interrupt:
//   IRQ6 raised on DOR nRESET release / DSR SW reset / Seek / Recalibrate /
//   Data-Transfer no-media error completion, gated by DOR[3] && DOR[2].
// ============================================================================
module pc_floppy (
  input  logic       clk,
  input  logic       rst,
  input  logic [2:0] io_address,
  input  logic       io_read,
  input  logic       io_write,
  input  logic [7:0] io_writedata,
  output logic [7:0] io_readdata,
  output logic       irq6
);
  logic [7:0] dor_q;
  logic [7:0] cmd_q, unit_q, track_q, sector_q;
  logic [3:0] args_left_q, args_seen_q, results_q, reply_idx_q;
  logic [7:0] reply_q [0:9];
  logic [2:0] reset_units_q;
  logic       seek_done_q, irq_latched_q, locked_q;
  logic [7:0] seek_status_q;

  wire [7:0] msr_w = !dor_q[2]          ? 8'h00 :
                     (results_q != 4'd0) ? 8'hD0 : // RQM=1, DIO=1 (FDC->CPU), CB=1
                     (args_left_q != 4'd0) ? 8'h90 : // RQM=1, DIO=0 (CPU->FDC), CB=1
                                            8'h80;   // RQM=1, ready for command

  assign irq6 = irq_latched_q && dor_q[3] && dor_q[2];

  always_ff @(posedge clk) begin
    if (rst) begin
      dor_q         <= 8'h0C; // nRESET=1, IRQ/DMA enabled
      cmd_q         <= 8'h00;
      unit_q        <= 8'h00;
      track_q       <= 8'h00;
      sector_q      <= 8'h00;
      args_left_q   <= 4'd0;
      args_seen_q   <= 4'd0;
      results_q     <= 4'd0;
      reply_idx_q   <= 4'd0;
      for (int i = 0; i < 10; i++) reply_q[i] <= 8'h00;
      reset_units_q <= 3'd0;
      seek_done_q   <= 1'b0;
      irq_latched_q <= 1'b0;
      locked_q      <= 1'b0;
      seek_status_q <= 8'h00;
      io_readdata   <= 8'hFF;
    end else begin
      if (io_read) begin
        case (io_address)
          3'd2: io_readdata <= dor_q;
          3'd4: io_readdata <= msr_w;
          3'd5: begin
            if (dor_q[2] && (results_q != 4'd0)) begin
              io_readdata   <= reply_q[reply_idx_q];
              results_q     <= results_q - 4'd1;
              reply_idx_q   <= reply_idx_q + 4'd1;
              irq_latched_q <= 1'b0;
            end else begin
              io_readdata <= 8'hFF;
            end
          end
          3'd7:    io_readdata <= 8'h80; // DIR: disk change asserted (no media)
          default: io_readdata <= 8'hFF;
        endcase
      end else if (io_write) begin
        case (io_address)
          3'd2: begin // DOR
            dor_q <= io_writedata;
            if (!io_writedata[2] || !dor_q[2]) begin
              args_left_q   <= 4'd0;
              results_q     <= 4'd0;
              reply_idx_q   <= 4'd0;
              seek_done_q   <= 1'b0;
              reset_units_q <= io_writedata[2] ? 3'd4 : 3'd0;
              irq_latched_q <= io_writedata[2];
            end
          end
          3'd4: begin // DSR (bit 7 = software reset)
            if (io_writedata[7] && dor_q[2]) begin
              args_left_q   <= 4'd0;
              results_q     <= 4'd0;
              reply_idx_q   <= 4'd0;
              seek_done_q   <= 1'b0;
              reset_units_q <= 3'd4;
              irq_latched_q <= 1'b1;
            end
          end
          3'd5: begin // FIFO command / parameter write
            if (dor_q[2]) begin
              if ((results_q == 4'd0) && (args_left_q == 4'd0)) begin
                cmd_q       <= io_writedata;
                args_seen_q <= 4'd0;
                reply_idx_q <= 4'd0;
                case (io_writedata[4:0])
                  5'h03: args_left_q <= 4'd2; // SPECIFY
                  5'h13: args_left_q <= 4'd3; // CONFIGURE
                  5'h12, 5'h04, 5'h07: args_left_q <= 4'd1; // PERPENDICULAR / SENSE DRIVE / RECALIBRATE
                  5'h0F: args_left_q <= 4'd2; // SEEK
                  5'h05, 5'h06, 5'h09, 5'h0C: args_left_q <= 4'd8; // READ/WRITE DATA/DEL
                  5'h0A: args_left_q <= 4'd1; // READ ID
                  5'h0D: args_left_q <= 4'd5; // FORMAT TRACK
                  5'h08: begin // SENSE INTERRUPT STATUS
                    irq_latched_q <= 1'b0;
                    if (reset_units_q != 3'd0) begin
                      reply_q[0]    <= 8'hC0 | {5'd0, (3'd4 - reset_units_q)};
                      reply_q[1]    <= 8'h00;
                      results_q     <= 4'd2;
                      reset_units_q <= reset_units_q - 3'd1;
                    end else if (seek_done_q) begin
                      reply_q[0]  <= seek_status_q;
                      reply_q[1]  <= 8'h00;
                      results_q   <= 4'd2;
                      seek_done_q <= 1'b0;
                    end else begin
                      reply_q[0] <= 8'h80; // Invalid command when no IRQ pending
                      results_q  <= 4'd1;
                    end
                  end
                  5'h10: begin // VERSION -> 0x90 (82077AA enhanced controller)
                    reply_q[0] <= 8'h90;
                    results_q  <= 4'd1;
                  end
                  5'h14: begin // LOCK / UNLOCK
                    locked_q   <= io_writedata[7];
                    reply_q[0] <= {3'd0, io_writedata[7], 4'd0};
                    results_q  <= 4'd1;
                  end
                  5'h0E: begin // DUMPREG
                    for (int i = 0; i < 10; i++) reply_q[i] <= 8'h00;
                    reply_q[7] <= {locked_q, 7'd0};
                    results_q  <= 4'd10;
                  end
                  default: begin
                    reply_q[0] <= 8'h80;
                    results_q  <= 4'd1;
                  end
                endcase
              end else if (args_left_q != 4'd0) begin
                args_seen_q <= args_seen_q + 4'd1;
                args_left_q <= args_left_q - 4'd1;
                case (args_seen_q)
                  4'd0: unit_q   <= io_writedata;
                  4'd1: track_q  <= io_writedata;
                  4'd3: sector_q <= io_writedata;
                  default: ;
                endcase
                if (args_left_q == 4'd1) begin
                  case (cmd_q[4:0])
                    5'h04: begin // SENSE DRIVE STATUS (not ready / track 0)
                      reply_q[0] <= {5'd0, io_writedata[2:0]};
                      results_q  <= 4'd1;
                    end
                    5'h07, 5'h0F: begin // RECALIBRATE / SEEK -> Equipment Check (no drive) + IRQ6
                      seek_status_q <= 8'h70 | ((cmd_q[4:0] == 5'h07) ? {5'd0, io_writedata[2:0]} : {5'd0, unit_q[2:0]});
                      seek_done_q   <= 1'b1;
                      irq_latched_q <= 1'b1;
                    end
                    5'h05, 5'h06, 5'h09, 5'h0C, 5'h0A, 5'h0D: begin // Data/ID/Format -> Abnormal Term (no media) + IRQ6
                      reply_q[0]    <= 8'h48 | ((cmd_q[4:0] == 5'h0A) ? {5'd0, io_writedata[2:0]} : {5'd0, unit_q[2:0]});
                      reply_q[1]    <= 8'h04; // No Data
                      reply_q[2]    <= 8'h00;
                      reply_q[3]    <= track_q;
                      reply_q[4]    <= {7'd0, unit_q[2]};
                      reply_q[5]    <= sector_q;
                      reply_q[6]    <= 8'h02;
                      results_q     <= 4'd7;
                      irq_latched_q <= 1'b1;
                    end
                    default: ;
                  endcase
                end
              end
            end
          end
          default: ; // 3'd7 CCR write ignored
        endcase
      end
    end
  end
endmodule
