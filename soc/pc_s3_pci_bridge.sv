// ============================================================================
// pc_s3_pci_bridge.sv — PCI Bus 0 (440FX + PIIX3 + S3 Trio64V+ 5333:8811)
//                        + Legacy VGA I/O + S3 2D Engine + 64V1506 Option ROM
//
// Exposed PCI Bus 0 Functions:
//   0:0.0  Intel 82441FX Host Bridge (8086:1237, class 060000)
//   0:1.0  Intel 82371SB PIIX3 ISA Bridge (8086:7000, class 060100, multi-fn)
//   0:2.0  S3 Trio64V+ 86C765 (5333:8811, rev 40, class 030000, BAR0 64 MB)
//
// Hardware Reset Pre-Init:
//   Automatically programs S3 Trio64V+ 0:2.0 CMD=0x03 (I/O+Mem), BAR0=0xE000_0000,
//   INT_LINE=0x0B right out of reset so 64V1506.ROM POST works immediately while
//   still allowing BIOS/Win98 PCI.VXD to probe and remap BAR0 freely!
// ============================================================================
module pc_s3_pci_bridge #(
  parameter real   CLK_HZ       = 100.0e6,
  parameter string VBIOS_HEX    = "soc/firmware/64V1506.hex",
  parameter int    S3_MB        = 1      // video memory: 1, or 4 (past the first megabyte in DDR4)
) (
  input  logic        clk,
  input  logic        rst,

  // Unified I/O & MMIO request interface (1-cycle registered ack!)
  // For I/O (is_io=1): addr[15:0]=port, width=0/1/2 (8/16/32-bit), wdata right-aligned.
  // For MMIO (is_io=0): addr[31:0]=dword-aligned paddr, be[3:0]=byte enables, wdata dword-aligned.
  input  logic        req,
  input  logic        is_io,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [1:0]  io_width,
  input  logic [3:0]  mmio_be,
  input  logic [31:0] wdata,
  output logic        ack,
  output logic [31:0] rdata,

  // IDE controller 0:1.1 (pc_piix_ide.sv): place of its bus master registers, for the decoder of the ports; interrupts of the channels
  output logic        bm_en,
  output logic [11:0] bm_base,
  input  logic [1:0]  ide_irq,

  // Posted LFB writes straight from the CPU store queue (no handshake; the CPU only posts while lfb_rdy)
  output logic        lfb_en,      // LFB window mapped & linear 8/16 bpp fast mode active
  output logic [11:0] lfb_tag,     // paddr[31:20] of the window (S3_MB = 4: only [31:22] count)
  output logic        lfb_rdy,
  output logic        win_en,      // writes into the window at A0000-BFFFF may be posted, too
  input  logic        lfb_win,     // such a write (lfb_addr[16:2])
  output logic        eng_en,      // ... and writes to the registers of the drawing engine, 16 MB behind the frame buffer
  input  logic        lfb_eng,     // such a write (lfb_addr[15:2])
  input  logic        lfb_v,
  input  logic [21:2] lfb_addr,
  input  logic [31:0] lfb_wdata,
  input  logic [3:0]  lfb_be,
  // Line reads (a pulse, one at a time, after the writes posted before it): 4 rows of 8 bytes, beginning with lfb_rrow, ascending modulo 4
  input  logic        lfb_rreq,
  input  logic [21:5] lfb_rline,
  input  logic [1:0]  lfb_rrow,
  output logic        lfb_rv,
  output logic [63:0] lfb_rdata,

  // Native S3 Trio64V+ raster outputs
  output logic        vid_ce,
  output logic        vid_hs,
  output logic        vid_vs,
  output logic        vid_de,
  output logic [23:0] vid_rgb,
  output logic        vid_ilace, vid_field,
  output logic [24:0] cur_pos,     // hardware cursor: on, column, row (signed)

  // Video memory past the first megabyte and the display lines (S3_MB = 4: vid_mem_port; S3_MB = 1: leave open)
  output logic        vm_go,
  output logic [18:0] vm_row,
  output logic [7:0]  vm_be,
  output logic [63:0] vm_wd,
  input  logic        vm_room   = 1'b1,
  output logic        vr_req,
  output logic [18:0] vr_row,
  input  logic [63:0] vr_q      = 64'd0,
  input  logic        vr_done   = 1'b0,
  output logic        sc_go,
  output logic        sc_cur,
  output logic [21:4] sc_cur_line,
  output logic [21:4] sc_line,
  output logic [8:0]  sc_beats,
  output logic        sc_bank,
  input  logic        sc_wr     = 1'b0,
  input  logic [8:0]  sc_a      = 9'd0,
  input  logic        sc_cur_wr = 1'b0,
  input  logic [127:0] sc_d     = 128'd0,
  output logic        ov_go,
  output logic [21:4] ov_line,
  output logic [8:0]  ov_beats,
  output logic        ov_bank,
  input  logic        ov_wr     = 1'b0,
  // Voodoo Graphics, PCI function 0:3.0 (soc/voodoo/voodoo_card.sv; unused: leave open)
  output logic        vd_cfg_wr,
  output logic [7:0]  vd_cfg_a, vd_cfg_wd,
  input  logic [7:0]  vd_cfg_q  = 8'hFF,
  output logic [31:0] vd_addr, vd_wdata,
  output logic        vd_req, vd_we,
  output logic [3:0]  vd_be,
  input  logic        vd_hit    = 1'b0,
  input  logic        vd_done   = 1'b0,
  input  logic [31:0] vd_rdata  = 32'hFFFF_FFFF,
  output logic        s3_irq
);
  // --------------------------------------------------------------------------
  // 32 KiB S3 Trio64V+ Expansion Option ROM (for PCI Expansion ROM BAR reads)
  // --------------------------------------------------------------------------
  (* rom_style = "block" *) logic [31:0] vbios_rom [0:8191];
  initial $readmemh(VBIOS_HEX, vbios_rom);

  // --------------------------------------------------------------------------
  // PCI Configuration Space Mechanism #1 (0xCF8 / 0xCFC)
  // --------------------------------------------------------------------------
  logic [31:0] pci_cfg_addr_q;
  logic [7:0]  hb_cmd_q;       // 0:0.0 Command
  logic [7:0]  hb_pam_q [0:6]; // 0:0.0 PAM0..PAM6 (0x59..0x5F)
  logic [7:0]  isa_pirq_q [0:3]; // 0:1.0 PIRQA..PIRQD (0x60..0x63)

  wire        pci_en   = pci_cfg_addr_q[31];
  wire [7:0]  pci_bus  = pci_cfg_addr_q[23:16];
  wire [4:0]  pci_dev  = pci_cfg_addr_q[15:11];
  wire [2:0]  pci_fn   = pci_cfg_addr_q[10:8];
  wire        sel_hb   = pci_en && (pci_bus == 8'd0) && (pci_dev == 5'd0) && (pci_fn == 3'd0);
  wire        sel_isa  = pci_en && (pci_bus == 8'd0) && (pci_dev == 5'd1) && (pci_fn == 3'd0);
  wire        sel_s3   = pci_en && (pci_bus == 8'd0) && (pci_dev == 5'd2) && (pci_fn == 3'd0);
  wire        sel_ide  = pci_en && (pci_bus == 8'd0) && (pci_dev == 5'd1) && (pci_fn == 3'd1);
  wire        sel_vd   = pci_en && (pci_bus == 8'd0) && (pci_dev == 5'd3) && (pci_fn == 3'd0);

  function automatic logic [7:0] read_hb_cfg(input logic [7:0] reg_a);
    case (reg_a)
      8'h00: return 8'h86; 8'h01: return 8'h80; // Intel 0x8086
      8'h02: return 8'h37; 8'h03: return 8'h12; // 440FX 0x1237
      8'h04: return hb_cmd_q;
      8'h05: return 8'h00;
      8'h06: return 8'h80; 8'h07: return 8'h02; // Status
      8'h08: return 8'h02;                      // Rev 02
      8'h09: return 8'h00; 8'h0A: return 8'h00; 8'h0B: return 8'h06; // Host bridge
      8'h0E: return 8'h00;                      // Header type 0
      8'h59: return hb_pam_q[0];
      8'h5A: return hb_pam_q[1];
      8'h5B: return hb_pam_q[2];
      8'h5C: return hb_pam_q[3];
      8'h5D: return hb_pam_q[4];
      8'h5E: return hb_pam_q[5];
      8'h5F: return hb_pam_q[6];
      default: return 8'h00;
    endcase
  endfunction

  function automatic logic [7:0] read_isa_cfg(input logic [7:0] reg_a);
    case (reg_a)
      8'h00: return 8'h86; 8'h01: return 8'h80; // Intel 0x8086
      8'h02: return 8'h00; 8'h03: return 8'h70; // PIIX3 ISA 0x7000
      8'h04: return 8'h07; 8'h05: return 8'h00;
      8'h06: return 8'h00; 8'h07: return 8'h02;
      8'h08: return 8'h00;
      8'h09: return 8'h00; 8'h0A: return 8'h01; 8'h0B: return 8'h06; // ISA bridge
      8'h0E: return 8'h80;                      // Multi-function header
      8'h60: return isa_pirq_q[0];
      8'h61: return isa_pirq_q[1];
      8'h62: return isa_pirq_q[2];
      8'h63: return isa_pirq_q[3];
      default: return 8'h00;
    endcase
  endfunction

  // --------------------------------------------------------------------------
  // Hardware Reset Pre-Init for S3 Trio64V+ (0:2.0)
  // Writes CMD=0x03 (IO+MEM), BAR0[31:24]=0xE0, INT_LINE=0x0B right after reset!
  // --------------------------------------------------------------------------
  logic [1:0]  init_step_q;
  wire         init_active = (init_step_q != 2'd3);
  logic [7:0]  init_cfg_a, init_cfg_d;
  always_comb begin
    case (init_step_q)
      2'd0:    begin init_cfg_a = 8'h04; init_cfg_d = 8'h03; end // CMD: I/O + Mem
      2'd1:    begin init_cfg_a = 8'h13; init_cfg_d = 8'hE0; end // BAR0 = 0xE000_0000
      default: begin init_cfg_a = 8'h3C; init_cfg_d = 8'h0B; end // IRQ 11
    endcase
  end

  // --------------------------------------------------------------------------
  // Transaction FSM (supports back-to-back req=1 via 1-cycle ack pulse!)
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] {
    ST_IDLE      = 3'd0,
    ST_DISPATCH  = 3'd1,
    ST_BYTE_LOOP = 3'd2,
    ST_VGA_WAIT  = 3'd3,
    ST_CARD_WAIT = 3'd4,
    ST_ROM_WAIT  = 3'd5,
    ST_VD_WAIT   = 3'd6
  } st_t;

  st_t         st_q;
  logic        q_is_io, q_we;
  logic [31:0] q_addr, q_wdata;
  logic [1:0]  q_io_w;
  logic [3:0]  q_mmio_be;
  logic [1:0]  byte_idx_q, byte_max_q;
  logic [2:0]  vga_cnt_q;
  logic [31:0] acc_rdata_q;
  logic [31:0] vbios_q;

  // Current byte port & byte data for I/O byte-splitting (PCI 0xCF8/CFC & legacy VGA 3B0-3DF)
  wire [15:0] cur_io_port = q_addr[15:0] + {14'd0, byte_idx_q};
  wire [7:0]  cur_io_wbyte = q_wdata[8*byte_idx_q +: 8];
  wire        is_cf8_port = (cur_io_port[15:2] == 14'h033E); // 0x0CF8..0x0CFB
  wire        is_cfc_port = (cur_io_port[15:2] == 14'h033F); // 0x0CFC..0x0CFF
  wire        is_vga_port = (cur_io_port >= 16'h03B0) && (cur_io_port <= 16'h03DF);
  wire [7:0]  cur_cfg_reg = {pci_cfg_addr_q[7:2], cur_io_port[1:0]};
  wire        is_bm_port  = bm_en && (cur_io_port[15:4] == bm_base);

  logic [7:0] ide_cfg_q, ide_bm_q;
  pc_piix_ide u_ide (.clk, .rst, .cfg_we((st_q == ST_BYTE_LOOP) && q_is_io && is_cfc_port && sel_ide && q_we), .cfg_a(cur_cfg_reg), .cfg_d(cur_io_wbyte), .cfg_q(ide_cfg_q),
    .bm_en, .bm_base, .bm_we((st_q == ST_BYTE_LOOP) && q_is_io && is_bm_port && q_we), .bm_a(cur_io_port[3:0]), .bm_d(cur_io_wbyte), .bm_q(ide_bm_q), .irq(ide_irq));

  // S3 Trio64V+ Engine I/O port or MMIO dword alignment
  // For S3 Engine I/O ports (is_io=1, not CF8/CFC/3B0-3DF):
  //   s3_trio64 expects dword-aligned mem_addr = {16'd0, port[15:2], 2'b00},
  //   be shifted by port[1:0], and wdata shifted by 8*port[1:0]!
  wire [3:0]  io_raw_be = (q_io_w == 2'd0) ? 4'b0001 :
                          (q_io_w == 2'd1) ? 4'b0011 : 4'b1111;
  wire [3:0]  s3_be     = q_is_io ? (io_raw_be << q_addr[1:0]) : q_mmio_be;
  wire [31:0] s3_wdata  = q_is_io ? (q_wdata << {q_addr[1:0], 3'b000}) : q_wdata;
  wire [31:0] s3_maddr  = q_is_io ? {16'd0, q_addr[15:2], 2'b00} : {q_addr[31:2], 2'b00};

  // Signals to/from s3_trio64
  wire        s3_cfg_wr_cpu = (st_q == ST_BYTE_LOOP) && q_is_io && is_cfc_port && sel_s3 && q_we;
  wire        s3_cfg_wr     = init_active ? 1'b1 : s3_cfg_wr_cpu;
  wire [7:0]  s3_cfg_a      = init_active ? init_cfg_a : cur_cfg_reg;
  wire [7:0]  s3_cfg_wd     = init_active ? init_cfg_d : cur_io_wbyte;
  wire [7:0]  s3_cfg_q;

  assign vd_cfg_wr = (st_q == ST_BYTE_LOOP) && q_is_io && is_cfc_port && sel_vd && q_we;
  assign vd_cfg_a  = cur_cfg_reg;
  assign vd_cfg_wd = cur_io_wbyte;
  assign vd_addr   = s3_maddr;
  assign vd_wdata  = q_wdata;
  assign vd_be     = q_mmio_be;
  assign vd_we     = q_we;
  assign vd_req    = (st_q == ST_VD_WAIT);

  wire        s3_vga_wr = (st_q == ST_BYTE_LOOP) && q_is_io && is_vga_port && q_we;
  // Drop s3_vga_rd during ST_BYTE_LOOP between bytes of 16/32-bit VGA I/O reads so ega.sv
  // io_rd_first sees a clean rising edge on every byte (DAC 0x3C9 & S3 CR45 0x3D5)!
  wire        s3_vga_rd = (st_q == ST_VGA_WAIT) && q_is_io && is_vga_port && !q_we;
  wire [7:0]  s3_vga_q;
  wire        s3_vga_sel;

  wire        s3_mem_hit, s3_rom_hit, s3_done;
  wire [31:0] s3_rdata;
  wire        s3_blank, s3_active;
  wire        s3_lfb_wc_en_q;
  wire [5:0]  s3_lfb_wc_bar_hi_q;
  wire        s3_wc_ack;
  assign vid_de = s3_active;

  // Posted LFB writes: 1-entry 64-bit open combiner + 32-entry LUTRAM FIFO -> S3 URAM (1 qword per cycle).
  // Every other access to this bridge waits for wc_all_idle, i.e. until all earlier LFB writes are in video memory.
  logic        wc_open_v;
  logic [18:0] wc_open_row;
  logic [7:0]  wc_open_be;
  logic [63:0] wc_open_data;
  logic [2:0]  wc_age_q;           // the open entry is closed after 7 cycles without a new write, or by any other request
  logic        wc_open_vga;        // a write for the VGA, as it came (planes, text): never combined
  logic        wc_open_eng;        // a register of the engine: neither
  (* ram_style = "distributed" *) logic [92:0] wc_fifo [0:31];
  logic [5:0]  wc_wptr_q, wc_rptr_q;
  logic        wc_drain_q;

  wire [5:0]   wc_cnt        = wc_wptr_q - wc_rptr_q;
  wire         wc_fifo_empty = (wc_wptr_q == wc_rptr_q);
  wire         s3_wc_busy, s3_win_post, s3_win_lin, s3_eng_post, wc_drain_vga, wc_drain_eng;
  wire [5:0]   s3_win_bank;
  wire         wc_all_idle   = !lfb_v && !wc_open_v && wc_fifo_empty && !wc_drain_q && !s3_wc_busy;
  wire         wc_drain_req  = !wc_fifo_empty;
  wire [18:0]  wc_drain_row;
  wire [7:0]   wc_drain_be;
  wire [63:0]  wc_drain_data;
  assign {wc_drain_eng, wc_drain_vga, wc_drain_row, wc_drain_be, wc_drain_data} = wc_fifo[wc_rptr_q[4:0]];

  assign lfb_en  = s3_lfb_wc_en_q && !init_active;
  assign win_en  = s3_win_post && !init_active;
  assign eng_en  = s3_eng_post && !init_active;
  assign lfb_tag = {s3_lfb_wc_bar_hi_q, 6'd0};

  // Line read: waits for the writes before it; nothing else begins until its last row has come
  logic        lr_pend_q, lr_act_q;
  logic [1:0]  lr_cnt_q;
  logic [18:0] lr_row_q;
  wire         lr_ack;
  wire         lr_go         = lr_pend_q && wc_all_idle && (st_q == ST_IDLE) && !init_active;
  always_ff @(posedge clk) begin
    if (rst) begin
      lr_pend_q <= 1'b0;
      lr_act_q  <= 1'b0;
      lr_cnt_q  <= 2'd0;
      lr_row_q  <= 19'd0;
    end else begin
      if (lfb_rreq) begin
        lr_pend_q <= 1'b1;
        lr_row_q  <= {(S3_MB > 1) ? lfb_rline[21:20] : 2'd0, lfb_rline[19:5], lfb_rrow};
      end else if (lr_ack) begin
        lr_pend_q <= 1'b0;
        lr_act_q  <= 1'b1;
        lr_cnt_q  <= 2'd0;
      end
      if (lfb_rv) begin
        lr_cnt_q <= lr_cnt_q + 2'd1;
        if (lr_cnt_q == 2'd3) lr_act_q <= 1'b0;
      end
    end
  end
  wire         lr_any        = lfb_rreq || lr_pend_q || lr_act_q;

  // Combiner: merge into the open qword, or close it and open a new one. The window: its bank of video memory, or (planes, text) a write for the VGA.
  // (the registers that say so do not change while writes are waiting: accesses to ports wait for wc_all_idle)
  wire         lfb_lin   = !lfb_eng && (!lfb_win || (s3_win_lin && !lfb_addr[16]));
  wire [18:0]  lfb_row   = lfb_eng ? {5'd0, lfb_addr[15:2]} : !lfb_win ? {(S3_MB > 1) ? lfb_addr[21:20] : 2'd0, lfb_addr[19:3]} : lfb_lin ? {s3_win_bank, lfb_addr[15:3]} : {4'd0, lfb_addr[16:2]};
  wire         wc_same   = wc_open_v && !wc_open_vga && !wc_open_eng && lfb_lin && (wc_open_row == lfb_row);
  wire         wc_push   = wc_open_v && (lfb_v ? !wc_same : ((&wc_open_be) || wc_open_vga || wc_open_eng || (wc_age_q == 3'd7) || req || lr_pend_q));
  wire [7:0]   lfb_be8   = (lfb_lin && lfb_addr[2]) ? {lfb_be, 4'b0000} : {4'b0000, lfb_be};
  always_ff @(posedge clk) begin
    if (wc_push) wc_fifo[wc_wptr_q[4:0]] <= {wc_open_eng, wc_open_vga, wc_open_row, wc_open_be, wc_open_data};
    if (rst) begin
      wc_open_v    <= 1'b0;
      wc_open_vga  <= 1'b0;
      wc_open_eng  <= 1'b0;
      wc_open_row  <= 19'd0;
      wc_open_be   <= 8'd0;
      wc_open_data <= 64'd0;
      wc_age_q     <= 3'd0;
      wc_wptr_q    <= 6'd0;
      wc_rptr_q    <= 6'd0;
      wc_drain_q   <= 1'b0;
      lfb_rdy      <= 1'b0;
    end else begin
      if (wc_push)   wc_wptr_q <= wc_wptr_q + 6'd1;
      if (s3_wc_ack) wc_rptr_q <= wc_rptr_q + 6'd1;
      wc_drain_q <= s3_wc_ack;            // 1-cycle S3 URAM write pipeline
      // At most 4 writes are under way when lfb_rdy falls; not ready around any other access (it may move the window)
      lfb_rdy    <= (wc_cnt <= 6'd24) && !req && !ack && !lr_any && (st_q == ST_IDLE) && !init_active;
      wc_age_q   <= lfb_v ? 3'd0 : (wc_age_q + 3'(wc_age_q != 3'd7));
      if (lfb_v) begin
        wc_open_v   <= 1'b1;
        wc_open_row <= lfb_row;
        wc_open_vga <= !lfb_lin && !lfb_eng;
        wc_open_eng <= lfb_eng;
        wc_open_be  <= wc_same ? (wc_open_be | lfb_be8) : lfb_be8;
        for (int b = 0; b < 8; b++)
          if (lfb_be8[b]) wc_open_data[b*8 +: 8] <= lfb_wdata[(b % 4)*8 +: 8];
      end else if (wc_push) begin
        wc_open_v <= 1'b0;
      end
    end
  end

  // Synchronous Expansion ROM read (pure FF q_addr -> zero C11 live addr path!)
  always_ff @(posedge clk) begin
    vbios_q <= vbios_rom[q_addr[14:2]];
  end

  always_ff @(posedge clk) begin
    ack <= 1'b0;
    if (rst) begin
      st_q           <= ST_IDLE;
      init_step_q    <= 2'd0;
      pci_cfg_addr_q <= 32'd0;
      hb_cmd_q       <= 8'h06;
      for (int i = 0; i < 7; i++) hb_pam_q[i] <= 8'h00;
      for (int i = 0; i < 4; i++) isa_pirq_q[i] <= 8'h80;
      q_is_io        <= 1'b0;
      q_we           <= 1'b0;
      q_addr         <= 32'd0;
      q_wdata        <= 32'd0;
      q_io_w         <= 2'd0;
      q_mmio_be      <= 4'd0;
      byte_idx_q     <= 2'd0;
      byte_max_q     <= 2'd0;
      vga_cnt_q      <= 3'd0;
      acc_rdata_q    <= 32'hFFFF_FFFF;
      rdata          <= 32'hFFFF_FFFF;
    end else begin
      if (init_step_q != 2'd3)
        init_step_q <= init_step_q + 2'd1;

      case (st_q)
        ST_IDLE: begin
          if (req && !ack && !init_active && wc_all_idle && !lr_any) begin
            q_is_io     <= is_io;
            q_we        <= we;
            q_addr      <= addr;
            q_wdata     <= wdata;
            q_io_w      <= io_width;
            q_mmio_be   <= mmio_be;
            byte_idx_q  <= 2'd0;
            byte_max_q  <= (io_width == 2'd0) ? 2'd0 :
                           (io_width == 2'd1) ? 2'd1 : 2'd3;
            acc_rdata_q <= 32'hFFFF_FFFF;
            st_q        <= ST_DISPATCH;
          end
        end

        ST_DISPATCH: begin
          if (q_is_io && (is_cf8_port || is_cfc_port || is_vga_port || is_bm_port)) begin
            st_q <= ST_BYTE_LOOP;
          end else if (!q_is_io && s3_rom_hit) begin
            st_q <= ST_ROM_WAIT;
          end else if (!q_is_io && vd_hit) begin
            st_q <= ST_VD_WAIT;
          end else if (s3_mem_hit) begin
            st_q <= ST_CARD_WAIT;
          end else begin
            // Unmapped S3/PCI aperture -> return 0xFFFFFFFF cleanly
            rdata <= 32'hFFFF_FFFF;
            ack   <= 1'b1;
            st_q  <= ST_IDLE;
          end
        end

        ST_BYTE_LOOP: begin
          if (is_cf8_port) begin
            if (q_we) begin
              pci_cfg_addr_q[8*cur_io_port[1:0] +: 8] <= cur_io_wbyte;
            end else begin
              acc_rdata_q[8*byte_idx_q +: 8] <= pci_cfg_addr_q[8*cur_io_port[1:0] +: 8];
            end
            if (byte_idx_q == byte_max_q) begin
              rdata <= q_we ? 32'd0 :
                       ((byte_idx_q == 2'd0) ? {24'hFFFFFF, pci_cfg_addr_q[8*cur_io_port[1:0] +: 8]} :
                        (byte_idx_q == 2'd1) ? {16'hFFFF,   pci_cfg_addr_q[8*cur_io_port[1:0] +: 8], acc_rdata_q[7:0]} :
                                               {pci_cfg_addr_q[8*cur_io_port[1:0] +: 8], acc_rdata_q[23:0]});
              ack  <= 1'b1;
              st_q <= ST_IDLE;
            end else begin
              byte_idx_q <= byte_idx_q + 2'd1;
            end
          end else if (is_cfc_port || is_bm_port) begin
            logic [7:0] cfg_b;
            cfg_b = is_bm_port ? ide_bm_q :
                    sel_hb  ? read_hb_cfg(cur_cfg_reg)  :
                    sel_ide ? ide_cfg_q                 :
                    sel_isa ? read_isa_cfg(cur_cfg_reg) :
                    sel_vd  ? vd_cfg_q                  :
                    sel_s3  ? s3_cfg_q                  : 8'hFF;
            if (q_we && is_cfc_port) begin
              if (sel_hb) begin
                if (cur_cfg_reg == 8'h04) hb_cmd_q <= cur_io_wbyte;
                if (cur_cfg_reg >= 8'h59 && cur_cfg_reg <= 8'h5F) begin
                  logic [7:0] pam_idx;
                  pam_idx = cur_cfg_reg - 8'h59;
                  hb_pam_q[pam_idx[2:0]] <= cur_io_wbyte;
                end
              end else if (sel_isa) begin
                if (cur_cfg_reg >= 8'h60 && cur_cfg_reg <= 8'h63)
                  isa_pirq_q[cur_cfg_reg[1:0]] <= cur_io_wbyte;
              end
              // Note: sel_s3 write happens directly via s3_cfg_wr_cpu! (sel_ide and the bus master registers: pc_piix_ide)
            end else if (!q_we) begin
              acc_rdata_q[8*byte_idx_q +: 8] <= cfg_b;
            end
            if (byte_idx_q == byte_max_q) begin
              logic [31:0] fin_d;
              fin_d = acc_rdata_q;
              fin_d[8*byte_idx_q +: 8] = cfg_b;
              rdata <= q_we ? 32'd0 : fin_d;
              ack   <= 1'b1;
              st_q  <= ST_IDLE;
            end else begin
              byte_idx_q <= byte_idx_q + 2'd1;
            end
          end else if (is_vga_port) begin
            if (q_we) begin
              // s3_vga_wr fires on this exact cycle!
              if (byte_idx_q == byte_max_q) begin
                rdata <= 32'd0;
                ack   <= 1'b1;
                st_q  <= ST_IDLE;
              end else begin
                byte_idx_q <= byte_idx_q + 2'd1;
              end
            end else begin
              vga_cnt_q <= 3'd0;
              st_q      <= ST_VGA_WAIT;
            end
          end else begin
            // Unmapped byte within multi-byte span
            if (byte_idx_q == byte_max_q) begin
              rdata <= acc_rdata_q;
              ack   <= 1'b1;
              st_q  <= ST_IDLE;
            end else begin
              byte_idx_q <= byte_idx_q + 2'd1;
            end
          end
        end

        ST_VGA_WAIT: begin
          // Hold s3_vga_rd for 4 cycles (matches s3_host.sv READ_VGA latency)
          if (vga_cnt_q == 3'd4) begin
            logic [7:0]  vb;
            logic [31:0] fin_d;
            vb    = s3_vga_sel ? s3_vga_q : 8'hFF;
            fin_d = acc_rdata_q;
            fin_d[8*byte_idx_q +: 8] = vb;
            acc_rdata_q <= fin_d;
            if (byte_idx_q == byte_max_q) begin
              rdata <= fin_d;
              ack   <= 1'b1;
              st_q  <= ST_IDLE;
            end else begin
              byte_idx_q <= byte_idx_q + 2'd1;
              st_q       <= ST_BYTE_LOOP;
            end
          end else begin
            vga_cnt_q <= vga_cnt_q + 3'd1;
          end
        end

        ST_CARD_WAIT: begin
          if (s3_done) begin
            rdata <= q_is_io ? (s3_rdata >> {q_addr[1:0], 3'b000}) : s3_rdata;
            ack   <= 1'b1;
            st_q  <= ST_IDLE;
          end
        end

        ST_VD_WAIT:
          if (vd_done) begin
            rdata <= vd_rdata;
            ack   <= 1'b1;
            st_q  <= ST_IDLE;
          end

        ST_ROM_WAIT: begin
          rdata <= q_addr[15] ? 32'hFFFF_FFFF : vbios_q;
          ack   <= 1'b1;
          st_q  <= ST_IDLE;
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // Native S3 Trio64V+ (86C765) Core with 1 MiB On-Chip URAM288 VRAM
  // (With S3=1, ega.sv generates all dot clocks internally from CLK_HZ!)
  // --------------------------------------------------------------------------
  s3_trio64 #(
    .CLK_HZ (CLK_HZ),
    .S3_MB  (S3_MB)
  ) u_s3 (
    .clk       (clk),
    .rst       (rst),
    .dce25     (1'b0),
    .dce28     (1'b0),

    .io_wr     (s3_vga_wr),
    .io_rd     (s3_vga_rd),
    .io_a      (cur_io_port[9:0]),
    .io_wdata  (cur_io_wbyte),
    .io_rdata  (s3_vga_q),
    .io_sel    (s3_vga_sel),

    .cfg_wr    (s3_cfg_wr),
    .cfg_a     (s3_cfg_a),
    .cfg_wdata (s3_cfg_wd),
    .cfg_q     (s3_cfg_q),

    .is_io     (q_is_io),
    .mem_addr  (s3_maddr),
    .mem_hit   (s3_mem_hit),
    .rom_hit   (s3_rom_hit),
    .req       (st_q == ST_CARD_WAIT),
    .we        (q_we),
    .be        (s3_be),
    .wdata     (s3_wdata),
    .done      (s3_done),
    .rdata     (s3_rdata),
    .irq       (s3_irq),

    // The first megabyte is in URAM; every write goes to DDR4, too, from where the enhanced modes are displayed (S3_MB = 4)
    .vm_go     (vm_go),
    .vm_row    (vm_row),
    .vm_be     (vm_be),
    .vm_wd     (vm_wd),
    .vm_room   (vm_room),
    .vr_req    (vr_req),
    .vr_row    (vr_row),
    .vr_q      (vr_q),
    .vr_done   (vr_done),
    .sc_go     (sc_go),
    .sc_cur    (sc_cur),
    .sc_cur_line(sc_cur_line),
    .sc_line   (sc_line),
    .sc_beats  (sc_beats),
    .sc_bank   (sc_bank),
    .sc_start  (),
    .sc_wr     (sc_wr),
    .sc_a      (sc_a),
    .sc_cur_wr (sc_cur_wr),
    .sc_d      (sc_d),
    .ov_go     (ov_go),
    .ov_line   (ov_line),
    .ov_beats  (ov_beats),
    .ov_bank   (ov_bank),
    .ov_wr     (ov_wr),

    .il_on     (vid_ilace),
    .il_field  (vid_field),
    .cur_pos   (cur_pos),

    .ce        (vid_ce),
    .hs        (vid_hs),
    .vs        (vid_vs),
    .blank     (s3_blank),
    .active    (s3_active),
    .rgb       (vid_rgb),

    .dbg_a     (8'd0),
    .dbg_q     (),

    .lr_go           (lr_go),
    .lr_row          (lr_row_q),
    .lr_ack          (lr_ack),
    .lr_v            (lfb_rv),
    .lr_q            (lfb_rdata),
    .lfb_wc_en_q     (s3_lfb_wc_en_q),
    .lfb_wc_bar_hi_q (s3_lfb_wc_bar_hi_q),
    .wc_req          (wc_drain_req),
    .wc_row          (wc_drain_row),
    .wc_be           (wc_drain_be),
    .wc_data         (wc_drain_data),
    .wc_vga          (wc_drain_vga),
    .wc_eng          (wc_drain_eng),
    .eng_post        (s3_eng_post),
    .wc_busy         (s3_wc_busy),
    .win_post        (s3_win_post),
    .win_lin         (s3_win_lin),
    .win_bank        (s3_win_bank),
    .wc_ack          (s3_wc_ack)
  );
endmodule
