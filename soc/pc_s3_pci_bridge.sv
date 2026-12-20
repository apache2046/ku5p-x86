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
  parameter string VBIOS_HEX    = "soc/firmware/64V1506.hex"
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

  // Native S3 Trio64V+ raster outputs
  output logic        vid_ce,
  output logic        vid_hs,
  output logic        vid_vs,
  output logic        vid_de,
  output logic [23:0] vid_rgb,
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
    ST_ROM_WAIT  = 3'd5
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

  // v6.3: 8-Entry 64-Bit Write-Combining Posted LFB FIFO + 1-Entry Open Combiner
  // (1-cycle posted LFB write ack + 64-bit URAM drain + kills C11 live addr->u_s3 bypass!)
  logic        wc_open_v;
  logic [16:0] wc_open_row;
  logic [7:0]  wc_open_be;
  logic [63:0] wc_open_data;
  logic [16:0] wc_fifo_row  [0:7];
  logic [7:0]  wc_fifo_be   [0:7];
  logic [63:0] wc_fifo_data [0:7];
  logic [3:0]  wc_wptr_q, wc_rptr_q;
  logic        wc_drain_q;

  wire         wc_fifo_empty = (wc_wptr_q == wc_rptr_q);
  wire         wc_fifo_full  = (wc_wptr_q[2:0] == wc_rptr_q[2:0]) && (wc_wptr_q[3] != wc_rptr_q[3]);
  wire         wc_all_idle   = !wc_open_v && wc_fifo_empty && !wc_drain_q;
  wire         wc_drain_req  = !wc_fifo_empty;
  wire [16:0]  wc_drain_row  = wc_fifo_row[wc_rptr_q[2:0]];
  wire [7:0]   wc_drain_be   = wc_fifo_be[wc_rptr_q[2:0]];
  wire [63:0]  wc_drain_data = wc_fifo_data[wc_rptr_q[2:0]];

  // Pure-FF LFB fast-write decode (0 comb path into u_s3!)
  wire         is_lfb_wc_wr  = req && !ack && !init_active && (st_q == ST_IDLE) &&
                               !is_io && we && s3_lfb_wc_en_q &&
                               (addr[31:20] == {s3_lfb_wc_bar_hi_q, 6'd0});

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
      wc_open_v      <= 1'b0;
      wc_open_row    <= 17'd0;
      wc_open_be     <= 8'd0;
      wc_open_data   <= 64'd0;
      wc_wptr_q      <= 4'd0;
      wc_rptr_q      <= 4'd0;
      wc_drain_q     <= 1'b0;
    end else begin
      if (init_step_q != 2'd3)
        init_step_q <= init_step_q + 2'd1;

      // Track 1-cycle S3 URAM write pipeline + pop WC FIFO on s3_wc_ack
      wc_drain_q <= s3_wc_ack;
      if (s3_wc_ack)
        wc_rptr_q <= wc_rptr_q + 4'd1;

      // Write-Combining Posted LFB FIFO intake & idle/barrier flush
      if (is_lfb_wc_wr) begin
        logic [16:0] w_row;
        logic [7:0]  w_be8, m_be;
        logic [63:0] m_dat;
        w_row = addr[19:3];
        w_be8 = addr[2] ? {mmio_be, 4'b0000} : {4'b0000, mmio_be};
        if (mmio_be == 4'd0) begin
          ack <= 1'b1;
        end else if (!wc_open_v) begin
          wc_open_v    <= 1'b1;
          wc_open_row  <= w_row;
          wc_open_be   <= w_be8;
          wc_open_data <= {wdata, wdata};
          ack          <= 1'b1;
        end else if (wc_open_row == w_row) begin
          m_be  = wc_open_be | w_be8;
          m_dat = wc_open_data;
          for (int b = 0; b < 8; b++) begin
            if (w_be8[b]) m_dat[b*8 +: 8] = wdata[(b[1:0])*8 +: 8];
          end
          if ((m_be == 8'hFF) && !wc_fifo_full) begin
            wc_fifo_row[wc_wptr_q[2:0]]  <= w_row;
            wc_fifo_be[wc_wptr_q[2:0]]   <= 8'hFF;
            wc_fifo_data[wc_wptr_q[2:0]] <= m_dat;
            wc_wptr_q                    <= wc_wptr_q + 4'd1;
            wc_open_v                    <= 1'b0;
          end else begin
            wc_open_be   <= m_be;
            wc_open_data <= m_dat;
          end
          ack <= 1'b1;
        end else if (!wc_fifo_full) begin
          wc_fifo_row[wc_wptr_q[2:0]]  <= wc_open_row;
          wc_fifo_be[wc_wptr_q[2:0]]   <= wc_open_be;
          wc_fifo_data[wc_wptr_q[2:0]] <= wc_open_data;
          wc_wptr_q                    <= wc_wptr_q + 4'd1;
          wc_open_v                    <= 1'b1;
          wc_open_row                  <= w_row;
          wc_open_be                   <= w_be8;
          wc_open_data                 <= {wdata, wdata};
          ack                          <= 1'b1;
        end
      end else if (wc_open_v && !wc_fifo_full) begin
        // Immediately push open combiner line whenever idle or non-LFB barrier arrives!
        wc_fifo_row[wc_wptr_q[2:0]]  <= wc_open_row;
        wc_fifo_be[wc_wptr_q[2:0]]   <= wc_open_be;
        wc_fifo_data[wc_wptr_q[2:0]] <= wc_open_data;
        wc_wptr_q                    <= wc_wptr_q + 4'd1;
        wc_open_v                    <= 1'b0;
      end

      case (st_q)
        ST_IDLE: begin
          if (req && !ack && !init_active && !is_lfb_wc_wr && wc_all_idle) begin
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
          if (q_is_io && (is_cf8_port || is_cfc_port || is_vga_port)) begin
            st_q <= ST_BYTE_LOOP;
          end else if (!q_is_io && s3_rom_hit) begin
            st_q <= ST_ROM_WAIT;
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
          end else if (is_cfc_port) begin
            logic [7:0] cfg_b;
            cfg_b = sel_hb  ? read_hb_cfg(cur_cfg_reg)  :
                    sel_isa ? read_isa_cfg(cur_cfg_reg) :
                    sel_s3  ? s3_cfg_q                  : 8'hFF;
            if (q_we) begin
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
              // Note: sel_s3 write happens directly via s3_cfg_wr_cpu!
            end else begin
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
    .S3_MB  (1)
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

    // On-chip 1 MiB URAM only (no DDR VRAM mirror needed!)
    .vm_go     (),
    .vm_row    (),
    .vm_be     (),
    .vm_wd     (),
    .vm_room   (1'b1),
    .vr_req    (),
    .vr_row    (),
    .vr_q      (64'd0),
    .vr_done   (1'b0),
    .sc_go     (),
    .sc_cur    (),
    .sc_cur_line(),
    .sc_line   (),
    .sc_beats  (),
    .sc_bank   (),
    .sc_start  (),
    .sc_wr     (1'b0),
    .sc_a      (9'd0),
    .sc_cur_wr (1'b0),
    .sc_d      (128'd0),

    .ce        (vid_ce),
    .hs        (vid_hs),
    .vs        (vid_vs),
    .blank     (s3_blank),
    .active    (s3_active),
    .rgb       (vid_rgb),

    .dbg_a     (8'd0),
    .dbg_q     (),

    .lfb_wc_en_q     (s3_lfb_wc_en_q),
    .lfb_wc_bar_hi_q (s3_lfb_wc_bar_hi_q),
    .wc_req          (wc_drain_req),
    .wc_row          (wc_drain_row),
    .wc_be           (wc_drain_be),
    .wc_data         (wc_drain_data),
    .wc_ack          (s3_wc_ack)
  );
endmodule
