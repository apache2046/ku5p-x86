// ============================================================================
// pc_piix_ide.sv — PCI function 0:1.1, the IDE controller of the PIIX3 (8086:7010): configuration space and bus master registers.
// Windows 98 loads its own disk driver (ESDI_506.PDR) only for a controller it knows; without this function every sector went through the BIOS in virtual
// 8086 mode ("MS-DOS compatibility mode"). The drive itself is pc_ata_ide.sv on 1F0h-1F7h, 3F6h, IRQ14; it does programmed I/O and says so in its IDENTIFY
// data, so the bus master engine is never started: its registers can be read and written, nothing more. They must not read as FFh ("active, simplex").
// The values after a reset are those a BIOS leaves behind: both channels on, bus master registers at C000h.
// ============================================================================
module pc_piix_ide (
  input  logic        clk, rst,
  input  logic        cfg_we,                // configuration space, one byte
  input  logic [7:0]  cfg_a, cfg_d,
  output logic [7:0]  cfg_q,
  output logic        bm_en,                 // the bus master registers are at {bm_base, 4'h0}: 16 ports
  output logic [11:0] bm_base,
  input  logic        bm_we,                 // one of them, one byte
  input  logic [3:0]  bm_a,
  input  logic [7:0]  bm_d,
  output logic [7:0]  bm_q,
  input  logic [1:0]  irq                    // interrupts of the channels
);
  logic [2:0]  cmd;                          // I/O space, (memory), bus master
  logic [3:0]  lat;
  logic [7:0]  line;
  logic [7:0]  tim [0:4];                    // 40h-44h: timing of the channels; bit 15 of each word: the channel is on

  always_comb case (cfg_a)
    8'h00: cfg_q = 8'h86; 8'h01: cfg_q = 8'h80; 8'h02: cfg_q = 8'h10; 8'h03: cfg_q = 8'h70;
    8'h04: cfg_q = {5'd0, cmd[2], 1'b0, cmd[0]};
    8'h06: cfg_q = 8'h80; 8'h07: cfg_q = 8'h02;
    8'h09: cfg_q = 8'h80; 8'h0A: cfg_q = 8'h01; 8'h0B: cfg_q = 8'h01;
    8'h0D: cfg_q = {lat, 4'd0};
    8'h20: cfg_q = {bm_base[3:0], 4'h1}; 8'h21: cfg_q = bm_base[11:4];
    8'h2C: cfg_q = 8'hF4; 8'h2D: cfg_q = 8'h1A; 8'h2E: cfg_q = 8'h00; 8'h2F: cfg_q = 8'h11;      // as QEMU: Windows installed there knows the device
    8'h3C: cfg_q = line;
    8'h40, 8'h41, 8'h42, 8'h43, 8'h44: cfg_q = tim[cfg_a[2:0]];
    default: cfg_q = 8'h00;
  endcase
  assign bm_en = cmd[0] && bm_base != 12'd0;

  logic [1:0]  c_run, c_dir, s_err, s_int, irq_d; logic [1:0] s_dma [0:1]; logic [29:0] prd [0:1];
  wire         ch = bm_a[3];
  always_comb case (bm_a[2:0])
    3'd0: bm_q = {4'd0, c_dir[ch], 2'd0, c_run[ch]};
    3'd2: bm_q = {1'b0, s_dma[ch], 2'd0, s_int[ch], s_err[ch], 1'b0};
    3'd4: bm_q = {prd[ch][5:0], 2'd0}; 3'd5: bm_q = prd[ch][13:6]; 3'd6: bm_q = prd[ch][21:14]; 3'd7: bm_q = prd[ch][29:22];
    default: bm_q = 8'h00;
  endcase

  always_ff @(posedge clk) begin
    irq_d <= irq;
    if (cfg_we) case (cfg_a)
      8'h04: cmd <= {cfg_d[2], 1'b0, cfg_d[0]};
      8'h0D: lat <= cfg_d[7:4];
      8'h20: bm_base[3:0] <= cfg_d[7:4];
      8'h21: bm_base[11:4] <= cfg_d;
      8'h3C: line <= cfg_d;
      8'h40, 8'h41, 8'h42, 8'h43, 8'h44: tim[cfg_a[2:0]] <= cfg_d;
      default: ;
    endcase
    if (bm_we) case (bm_a[2:0])
      3'd0: begin c_run[ch] <= bm_d[0]; c_dir[ch] <= bm_d[3]; end
      3'd2: begin s_dma[ch] <= bm_d[6:5]; if (bm_d[2]) s_int[ch] <= 1'b0; if (bm_d[1]) s_err[ch] <= 1'b0; end
      3'd4: prd[ch][5:0] <= bm_d[7:2]; 3'd5: prd[ch][13:6] <= bm_d; 3'd6: prd[ch][21:14] <= bm_d; 3'd7: prd[ch][29:22] <= bm_d;
      default: ;
    endcase
    for (int c = 0; c < 2; c++) if (irq[c] && !irq_d[c]) s_int[c] <= 1'b1;
    if (rst) begin
      cmd <= 3'b101; lat <= '0; line <= '0; bm_base <= 12'hC00; tim[0] <= 8'h00; tim[1] <= 8'h80; tim[2] <= 8'h00; tim[3] <= 8'h80; tim[4] <= 8'h00;
      c_run <= '0; c_dir <= '0; s_err <= '0; s_int <= '0; s_dma[0] <= '0; s_dma[1] <= '0; prd[0] <= '0; prd[1] <= '0; irq_d <= '0;
    end
  end
endmodule
