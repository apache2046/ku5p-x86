// ============================================================================
// pc_ata_ide.sv — Primary ATA/IDE Controller (0x1F0-0x1F7, 0x3F6, IRQ14)
// Supports 8/16/32-bit PIO (IN/OUT, INSW/OUTSW, INSD/OUTSD), LBA28 + CHS,
// IDENTIFY DEVICE (0xEC), READ/WRITE SECTORS (0x20/21/30/31),
// READ/WRITE MULTIPLE (0xC4/C5/C6), VERIFY (0x40/41), SEEK/RECAL/DIAG/FLUSH.
// Unified 512B sector-buffer backend compatible with BOTH Verilator COW disk
// and pure-RTL Gigabit RGMII UDP Block Client.
//
// Slave position: an ATAPI CD-ROM drive while the host program has one (cd_on = 1, registers in pc_atapi_cd.sv), otherwise nobody (status 0). The
// disk behaves the same in both cases. The drive uses the sector buffer and the data port of this module; its sectors have bit 27 of blk_lba set.
// ============================================================================
module pc_ata_ide (
  input  logic        clk,
  input  logic        rst,

  // Disk geometry (dynamic from host/UDP server; e.g., 4194304 = 2 GiB)
  input  logic [27:0] disk_sectors,

  // CPU I/O interface (1-cycle strobe when io_req & !io_ack; ack pulses 1 cycle)
  input  logic        io_req,
  input  logic        io_wr,
  input  logic [15:0] io_port,
  input  logic [1:0]  io_width,   // 0=8b, 1=16b, 2=32b
  input  logic [31:0] io_wdata,
  output logic        io_ack,
  output logic [31:0] io_rdata,

  // Interrupt output (IRQ14); irq_new: a new command, a request that still waits in the interrupt controller belongs to the last one
  output logic        irq,
  output logic        irq_new,

  // Unified Block Backend Interface (512B = 128 x 32-bit dwords)
  output logic        blk_rd_req,
  output logic        blk_wr_req,
  output logic [27:0] blk_lba,
  input  logic        blk_buf_we,
  input  logic [6:0]  blk_buf_waddr,
  input  logic [31:0] blk_buf_wdata,
  input  logic [6:0]  blk_buf_raddr,
  output logic [31:0] blk_buf_rdata,
  input  logic        blk_done,
  input  logic        blk_err,

  // CD-ROM drive (slave): a command for the host program and its answer, see pc_atapi_cd.sv
  input  logic         cd_on   = 1'b0,
  output logic         cd_req,
  output logic [120:0] cd_c,
  input  logic         cd_busy = 1'b0,
  input  logic         cd_ans  = 1'b0,
  input  logic [59:0]  cd_a    = 60'd0,
  output logic         cd_irq                  // its interrupt (for the state report)
);
  // --------------------------------------------------------------------------
  // ATA Task File Registers
  // --------------------------------------------------------------------------
  logic [7:0]  reg_features;
  logic [7:0]  reg_error;
  logic [7:0]  reg_sec_cnt;
  logic [7:0]  reg_sec_num;   // LBA[7:0]
  logic [7:0]  reg_cyl_lo;    // LBA[15:8]
  logic [7:0]  reg_cyl_hi;    // LBA[23:16]
  logic [7:0]  reg_dev_head;  // [6]=LBA, [4]=DRV (0=master, 1=slave), [3:0]=head/LBA[27:24]
  logic [7:0]  reg_dev_ctrl;  // [2]=SRST, [1]=nIEN

  // Status bits
  logic        st_bsy;
  logic        st_drdy;
  logic        st_drq;
  logic        st_err;
  logic        irq_q;
  logic        irq_rearm_q;

  wire         slave_sel = reg_dev_head[4];
  logic        cd_sel;                         // the slave is selected and there is a drive
  logic [7:0]  cd_reg;                         // its register (0 without a drive)
  wire [7:0]   status_byte = slave_sel ? cd_reg :
                             {st_bsy, st_drdy, 1'b0, 1'b1, st_drq, 1'b0, 1'b0, st_err};

  assign irq = (cd_sel ? cd_irq : irq_q) && !reg_dev_ctrl[1];

  // Dynamic CHS calculation: 16 heads, 63 sectors/track -> 1008 sectors/cyl
  // Compute cyls = min(disk_sectors / 1008, 16383) cleanly without division:
  // Use approximate exact shift/compare or registered divider? Since disk_sectors is static
  // after reset, a tiny sequential divider computes exact cyls in 28 cycles!
  logic [27:0] div_rem_q;
  logic [15:0] chs_cyls_q;
  logic [27:0] last_sectors_q;
  logic [4:0]  div_cnt_q;
  logic        div_busy_q;

  always_ff @(posedge clk) begin
    if (rst) begin
      last_sectors_q <= 28'd0;
      chs_cyls_q     <= 16'd1024;
      div_rem_q      <= 28'd0;
      div_cnt_q      <= 5'd0;
      div_busy_q     <= 1'b0;
    end else if (disk_sectors != last_sectors_q) begin
      last_sectors_q <= disk_sectors;
      div_rem_q      <= 28'd0;
      chs_cyls_q     <= 16'd0;
      div_cnt_q      <= 5'd28;
      div_busy_q     <= 1'b1;
    end else if (div_busy_q) begin
      logic [27:0] rem_next;
      logic [15:0] q_next;
      rem_next = {div_rem_q[26:0], last_sectors_q[div_cnt_q - 5'd1]};
      if (rem_next >= 28'd1008) begin
        rem_next = rem_next - 28'd1008;
        q_next   = {chs_cyls_q[14:0], 1'b1};
      end else begin
        q_next   = {chs_cyls_q[14:0], 1'b0};
      end
      div_rem_q  <= rem_next;
      chs_cyls_q <= (div_cnt_q == 5'd1 && q_next > 16'd16383) ? 16'd16383 : q_next;
      if (div_cnt_q == 5'd1)
        div_busy_q <= 1'b0;
      else
        div_cnt_q <= div_cnt_q - 5'd1;
    end
  end

  wire [31:0] chs_total_sectors = {16'd0, chs_cyls_q} * 32'd1008;

  // --------------------------------------------------------------------------
  // 512-Byte Sector Buffer (128 x 32-bit dwords, clean 1W distributed LUTRAM!)
  // Dedicated reset-free byte-lane write port saves ~6,300 LUTs + 4,096 FFs!
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [31:0] sec_buf [0:127];
  assign blk_buf_rdata = sec_buf[blk_buf_raddr];

  logic [3:0]  sec_wr_be;
  logic [6:0]  sec_wr_addr;
  logic [31:0] sec_wr_data;

  always_ff @(posedge clk) begin
    if (sec_wr_be[0]) sec_buf[sec_wr_addr][7:0]   <= sec_wr_data[7:0];
    if (sec_wr_be[1]) sec_buf[sec_wr_addr][15:8]  <= sec_wr_data[15:8];
    if (sec_wr_be[2]) sec_buf[sec_wr_addr][23:16] <= sec_wr_data[23:16];
    if (sec_wr_be[3]) sec_buf[sec_wr_addr][31:24] <= sec_wr_data[31:24];
  end

  // Transfer State Machine
  typedef enum logic [2:0] {
    IDE_IDLE      = 3'd0,
    IDE_RD_WAIT   = 3'd1,
    IDE_RD_DATA   = 3'd2,
    IDE_WR_DATA   = 3'd3,
    IDE_WR_WAIT   = 3'd4,
    IDE_IDENT_RD  = 3'd5
  } ide_state_t;

  ide_state_t  st_q;
  logic [8:0]  buf_byte_q;    // 0..511 byte cursor within current 512B sector
  logic [8:0]  rem_secs_q;    // remaining sectors (1..256)
  logic [27:0] cur_lba_q;
  logic [7:0]  mult_cur_q;    // current SET MULTIPLE sector count (default 16)
  logic        is_multi_q;
  logic [7:0]  mult_rem_q;    // remaining sectors in current multiple-sector block

  logic        rd_req_q, wr_req_q;             // the disk wants a sector read, written
  logic        cd_rd;                          // the drive wants one
  logic [26:0] cd_sec;
  wire         cd_go = cd_rd && cd_sel && !rd_req_q && !wr_req_q;
  assign blk_rd_req = rd_req_q || cd_go;
  assign blk_wr_req = wr_req_q;
  assign blk_lba    = cd_go ? {1'b1, cd_sec} : cur_lba_q;

  // Compute starting LBA from Task File (either LBA28 or CHS)
  function automatic logic [27:0] calc_task_lba(
    input logic [7:0] dh,
    input logic [7:0] ch,
    input logic [7:0] cl,
    input logic [7:0] sn
  );
    logic [27:0] cyl, head, sec;
    if (dh[6]) begin
      return {dh[3:0], ch, cl, sn};
    end else begin
      cyl  = {12'd0, ch, cl};
      head = {24'd0, dh[3:0]};
      sec  = (sn == 8'd0) ? 28'd0 : ({20'd0, sn} - 28'd1);
      // (cyl * 16 + head) * 63 + sec = (cyl * 16 + head) * 64 - (cyl * 16 + head) + sec
      return (((cyl << 4) + head) << 6) - ((cyl << 4) + head) + sec;
    end
  endfunction

  // IDENTIFY DEVICE (0xEC) 16-bit word generator (256 words); cd: IDENTIFY PACKET DEVICE (0xA1) of the drive, only what is different
  function automatic logic [15:0] ident_word(
    input logic        cd,
    input logic [7:0]  widx,
    input logic [15:0] cyls,
    input logic [31:0] chs_tot,
    input logic [27:0] lba_tot,
    input logic [7:0]  mcur
  );
    if (cd)
      case (widx)
        8'd0:  return 16'h85C0;        // Packet device, CD-ROM, removable, DRQ within 50 us, 12 bytes
        8'd1, 8'd3, 8'd4, 8'd5, 8'd6, 8'd47, 8'd53, 8'd54, 8'd55, 8'd56, 8'd57, 8'd58, 8'd59, 8'd60, 8'd61: return 16'h0000;
        8'd31: return " C"; 8'd32: return "D-"; 8'd33: return "RO"; 8'd34: return "M ";
        8'd35: return "DR"; 8'd36: return "IV"; 8'd37: return "E "; 8'd38: return "  ";
        default: ;
      endcase
    case (widx)
      8'd0:  return 16'h0040;          // Fixed hard disk
      8'd1:  return cyls;              // Logical cylinders
      8'd3:  return 16'd16;            // Logical heads
      8'd4:  return 16'h7E00;          // Bytes per track and per sector (obsolete, but our BIOS hands word 5 on as the size of a sector: INT 13h, AH = 48h.
      8'd5:  return 16'h0200;          //  With 0 the loaders of ReactOS and Windows NT do not find the disk)
      8'd6:  return 16'd63;            // Sectors per track
      // Serial: "KU5PX86-UDP-SSD-0001"
      8'd10: return "KU"; 8'd11: return "5P"; 8'd12: return "X8"; 8'd13: return "6-";
      8'd14: return "UD"; 8'd15: return "P-"; 8'd16: return "SS"; 8'd17: return "D-";
      8'd18: return "00"; 8'd19: return "01";
      8'd20: return 16'd3;             // Dual-ported buffer
      8'd21: return 16'd16;            // Buffer size in 512B increments
      8'd22: return 16'd4;             // ECC bytes
      // Firmware: "2026.01 "
      8'd23: return "20"; 8'd24: return "26"; 8'd25: return ".0"; 8'd26: return "1 ";
      // Model: "KU5P-X86 GIGABIT UDP SSD                "
      8'd27: return "KU"; 8'd28: return "5P"; 8'd29: return "-X"; 8'd30: return "86";
      8'd31: return " G"; 8'd32: return "IG"; 8'd33: return "AB"; 8'd34: return "IT";
      8'd35: return " U"; 8'd36: return "DP"; 8'd37: return " S"; 8'd38: return "SD";
      8'd39, 8'd40, 8'd41, 8'd42, 8'd43, 8'd44, 8'd45, 8'd46: return "  ";
      8'd47: return 16'h8010;          // Max 16 sectors per R/W MULTIPLE
      8'd48: return 16'h0001;          // 32-bit PIO supported
      8'd49: return 16'h0200;          // LBA supported
      8'd51: return 16'h0200;          // PIO data transfer cycle timing mode 2
      8'd53: return 16'h0001;          // Words 54-58 valid
      8'd54: return cyls;
      8'd55: return 16'd16;
      8'd56: return 16'd63;
      8'd57: return chs_tot[15:0];
      8'd58: return chs_tot[31:16];
      8'd59: return {8'h01, mcur};     // Current multiple sector setting valid
      8'd60: return lba_tot[15:0];     // Total LBA28 sectors low
      8'd61: return {4'd0, lba_tot[27:16]};
      8'd80: return 16'h001E;          // ATA-1..ATA-4
      default: return 16'h0000;
    endcase
  endfunction

  // Write port from Block Backend or CPU PIO into 512B distributed LUTRAM buffer
  wire is_alt_ctrl    = (io_port == 16'h03F6);
  wire [2:0] reg_idx  = io_port[2:0];
  // Hardware IOCHRDY wait-state on Data Port 0x1F0 while backend fetches/flushes a sector!
  // Essential for ATA READ/WRITE MULTIPLE (0xC4/0xC5) REP INSW/OUTSW crossing 512B sector
  // boundaries when the Gigabit UDP disk backend takes >100 cycles (4 KiB hit or LAN miss).
  wire ide_data_stall = !is_alt_ctrl && (reg_idx == 3'd0) &&
                        ((!io_wr && (st_q == IDE_RD_WAIT)) ||
                         ( io_wr && (st_q == IDE_WR_WAIT)));
  // The drive: a register is there one clock later; its data port waits for the next sector in the middle of a block
  wire is_data        = !is_alt_ctrl && (reg_idx == 3'd0);
  logic cd_seen, cd_hold, cd_din, cd_id, cd_pos0, cd_pkt;
  wire cd_first       = io_req && !io_ack && cd_sel && !is_data && !cd_seen;
  wire cpu_fire       = io_req && !io_ack && !(cd_sel ? (is_data ? cd_hold : !cd_seen) : ide_data_stall);

  logic        acc_q, acc_wr_q, acc_alt_q, acc_dw_q;   // the access one clock later, for the drive
  logic [2:0]  acc_reg_q;
  logic [31:0] acc_data_q;
  always_ff @(posedge clk) begin
    cd_sel     <= slave_sel && cd_on && !rst;
    cd_seen    <= cd_first;
    acc_q      <= cpu_fire && !rst;
    acc_wr_q   <= io_wr;
    acc_alt_q  <= is_alt_ctrl;
    acc_dw_q   <= (io_width == 2'd2);
    acc_reg_q  <= reg_idx;
    acc_data_q <= io_wdata;
  end

  pc_atapi_cd u_cd (
    .clk, .rst, .on(cd_on), .srst(reg_dev_ctrl[2]), .sel(cd_sel),
    .av(acc_q), .awr(acc_wr_q), .aalt(acc_alt_q), .adw(acc_dw_q), .areg(acc_reg_q), .ad(acc_data_q), .feat(reg_features[1:0]),
    .astat(cd_first && !io_wr && !is_alt_ctrl && (reg_idx == 3'd7)), .rreg(reg_idx), .rq(cd_reg), .irq(cd_irq), .pkt(cd_pkt),
    .din(cd_din), .id(cd_id), .hold(cd_hold), .pos0(cd_pos0), .pos_z(buf_byte_q[8:1] == 8'd0),
    .rd_req(cd_rd), .rd_sec(cd_sec), .rd_done(blk_done && cd_go),
    .cd_req, .cd_c, .cd_busy, .cd_ans, .cd_a
  );

  always_comb begin
    sec_wr_be   = 4'b0000;
    sec_wr_addr = blk_buf_waddr;
    sec_wr_data = blk_buf_wdata;
    if (!rst) begin
      if (blk_buf_we) begin
        sec_wr_be   = 4'b1111;
        sec_wr_addr = blk_buf_waddr;
        sec_wr_data = blk_buf_wdata;
      end else if (cpu_fire && io_wr && !is_alt_ctrl && (reg_idx == 3'd0) && (st_q == IDE_WR_DATA)) begin
        sec_wr_addr = buf_byte_q[8:2];
        if (io_width == 2'd2) begin
          sec_wr_be   = 4'b1111;
          sec_wr_data = io_wdata;
        end else if (io_width == 2'd1) begin
          sec_wr_be   = buf_byte_q[1] ? 4'b1100 : 4'b0011;
          sec_wr_data = {io_wdata[15:0], io_wdata[15:0]};
        end else begin
          sec_wr_be   = 4'b0001 << buf_byte_q[1:0];
          sec_wr_data = {4{io_wdata[7:0]}};
        end
      end
    end
  end

  // With the drive also: its commands, one clock later, when its interrupt has fallen, too (while the line is up the interrupt controller forgets nothing);
  // a packet; and the other device is selected while the interrupt of this one is up: the line will rise again when it is selected again
  always_ff @(posedge clk) irq_new <= rst || (cpu_fire && io_wr && (is_alt_ctrl ? io_wdata[2] : reg_idx == 3'd7)) ||
                                      cd_pkt || (cd_sel && acc_q && acc_wr_q && (acc_alt_q ? acc_data_q[2] : acc_reg_q == 3'd7)) || (cd_on && irq && slave_sel != cd_sel);

  always_ff @(posedge clk) begin
    io_ack <= 1'b0;

    if (rst) begin
      st_q          <= IDE_IDLE;
      reg_features  <= 8'h00;
      reg_error     <= 8'h01;
      reg_sec_cnt   <= 8'h01;
      reg_sec_num   <= 8'h01;
      reg_cyl_lo    <= 8'h00;
      reg_cyl_hi    <= 8'h00;
      reg_dev_head  <= 8'hA0;
      reg_dev_ctrl  <= 8'h00;
      st_bsy        <= 1'b0;
      st_drdy       <= 1'b1;
      st_drq        <= 1'b0;
      st_err        <= 1'b0;
      irq_q         <= 1'b0;
      irq_rearm_q   <= 1'b0;
      rd_req_q      <= 1'b0;
      wr_req_q      <= 1'b0;
      buf_byte_q    <= 9'd0;
      rem_secs_q    <= 9'd0;
      cur_lba_q     <= 28'd0;
      mult_cur_q    <= 8'd16;
      is_multi_q    <= 1'b0;
      mult_rem_q    <= 8'd0;
      io_rdata      <= 32'd0;
    end else begin
      // (Backend & PIO sector buffer writes handled in dedicated reset-free LUTRAM block)
      // Complete 1-cycle low-to-high IRQ14 re-arm edge for edge-triggered 8259 PIC
      if (irq_rearm_q) begin
        irq_q       <= 1'b1;
        irq_rearm_q <= 1'b0;
      end

      // Backend completion handling
      if (st_q == IDE_RD_WAIT && blk_done) begin
        rd_req_q   <= 1'b0;
        st_bsy     <= 1'b0;
        if (blk_err) begin
          st_drq    <= 1'b0;
          st_err    <= 1'b1;
          reg_error <= 8'h10; // IDNF/UNC
          irq_q     <= 1'b1;
          st_q      <= IDE_IDLE;
        end else begin
          st_drq     <= 1'b1;
          buf_byte_q <= 9'd0;
          st_q       <= IDE_RD_DATA;
          // Raise IRQ at start of each sector (single) or each multi-sector block
          if (!is_multi_q || mult_rem_q == 8'd0) begin
            irq_q      <= 1'b1;
            mult_rem_q <= (mult_cur_q == 8'd0) ? 8'd1 : mult_cur_q;
          end
        end
      end else if (st_q == IDE_WR_WAIT && blk_done) begin
        wr_req_q   <= 1'b0;
        st_bsy     <= 1'b0;
        if (blk_err) begin
          st_drq    <= 1'b0;
          st_err    <= 1'b1;
          reg_error <= 8'h04;
          irq_q     <= 1'b1;
          st_q      <= IDE_IDLE;
        end else begin
          logic [8:0] next_rem;
          logic [27:0] next_lba;
          next_rem = rem_secs_q - 9'd1;
          next_lba = cur_lba_q + 28'd1;
          rem_secs_q  <= next_rem;
          reg_sec_cnt <= next_rem[7:0];
          cur_lba_q   <= next_lba;
          if (reg_dev_head[6]) begin
            reg_sec_num       <= next_lba[7:0];
            reg_cyl_lo        <= next_lba[15:8];
            reg_cyl_hi        <= next_lba[23:16];
            reg_dev_head[3:0] <= next_lba[27:24];
          end
          if (next_rem == 9'd0) begin
            st_drq <= 1'b0;
            irq_q  <= 1'b1;
            st_q   <= IDE_IDLE;
          end else begin
            st_drq     <= 1'b1;
            buf_byte_q <= 9'd0;
            st_q       <= IDE_WR_DATA;
            if (!is_multi_q || mult_rem_q <= 8'd1) begin
              irq_q      <= 1'b1;
              mult_rem_q <= (mult_cur_q == 8'd0) ? 8'd1 : mult_cur_q;
            end else begin
              mult_rem_q <= mult_rem_q - 8'd1;
            end
          end
        end
      end

      // CPU I/O Access
      if (cpu_fire) begin
        io_ack <= 1'b1;

        if (!io_wr) begin
          // ---- READ ----
          if (is_alt_ctrl) begin
            // 0x3F6: Alternate Status (does NOT clear IRQ!)
            io_rdata <= {24'd0, status_byte};
          end else begin
            case (reg_idx)
              3'd0: begin
                // 0x1F0: Data Port (8/16/32-bit PIO read)
                logic [31:0] dw;
                logic [9:0]  adv, next_b;
                logic [6:0]  widx;
                widx = buf_byte_q[8:2];
                if (cd_sel ? cd_id : (st_q == IDE_IDENT_RD)) begin
                  logic [15:0] wlo, whi;
                  wlo = ident_word(cd_sel, {widx, 1'b0}, chs_cyls_q, chs_total_sectors, disk_sectors, mult_cur_q);
                  whi = ident_word(cd_sel, {widx, 1'b1}, chs_cyls_q, chs_total_sectors, disk_sectors, mult_cur_q);
                  dw  = {whi, wlo};
                end else begin
                  dw = sec_buf[widx];
                end

                if (io_width == 2'd2) begin
                  io_rdata <= dw;
                  adv = 10'd4;
                end else if (io_width == 2'd1) begin
                  io_rdata <= {16'd0, buf_byte_q[1] ? dw[31:16] : dw[15:0]};
                  adv = 10'd2;
                end else begin
                  io_rdata <= {24'd0, dw[8*buf_byte_q[1:0] +: 8]};
                  adv = cd_sel ? 10'd2 : 10'd1;
                end

                if (cd_sel) begin
                  if (cd_din) buf_byte_q <= buf_byte_q + adv[8:0];
                end else if (st_q == IDE_RD_DATA || st_q == IDE_IDENT_RD) begin
                  next_b = {1'b0, buf_byte_q} + adv;
                  if (next_b >= 10'd512) begin
                    buf_byte_q <= 9'd0;
                    if (st_q == IDE_IDENT_RD) begin
                      st_drq <= 1'b0;
                      st_q   <= IDE_IDLE;
                    end else begin
                      logic [8:0] next_rem;
                      logic [27:0] next_lba;
                      next_rem = rem_secs_q - 9'd1;
                      next_lba = cur_lba_q + 28'd1;
                      rem_secs_q  <= next_rem;
                      reg_sec_cnt <= next_rem[7:0];
                      cur_lba_q   <= next_lba;
                      if (reg_dev_head[6]) begin
                        reg_sec_num       <= next_lba[7:0];
                        reg_cyl_lo        <= next_lba[15:8];
                        reg_cyl_hi        <= next_lba[23:16];
                        reg_dev_head[3:0] <= next_lba[27:24];
                      end
                      if (is_multi_q && mult_rem_q > 8'd0)
                        mult_rem_q <= mult_rem_q - 8'd1;
                      if (next_rem == 9'd0) begin
                        st_drq <= 1'b0;
                        st_q   <= IDE_IDLE;
                      end else begin
                        st_drq     <= 1'b0;
                        st_bsy     <= 1'b1;
                        rd_req_q   <= 1'b1;
                        st_q       <= IDE_RD_WAIT;
                      end
                    end
                  end else begin
                    buf_byte_q <= next_b[8:0];
                  end
                end
              end
              3'd1: io_rdata <= {24'd0, slave_sel ? cd_reg : reg_error};
              3'd2: io_rdata <= {24'd0, slave_sel ? cd_reg : reg_sec_cnt};
              3'd3: io_rdata <= {24'd0, slave_sel ? cd_reg : reg_sec_num};
              3'd4: io_rdata <= {24'd0, slave_sel ? cd_reg : reg_cyl_lo};
              3'd5: io_rdata <= {24'd0, slave_sel ? cd_reg : reg_cyl_hi};
              3'd6: io_rdata <= {24'd0, reg_dev_head};
              3'd7: begin
                io_rdata <= {24'd0, status_byte};
                // Do not swallow an IRQ14 asserted by blk_done on the exact same cycle!
                if (!((st_q == IDE_RD_WAIT || st_q == IDE_WR_WAIT) && blk_done)) begin
                  irq_q       <= 1'b0;  // Reading Status clears IRQ14
                  irq_rearm_q <= 1'b0;
                end
              end
            endcase
          end
        end else begin
          // ---- WRITE ----
          if (is_alt_ctrl) begin
            // 0x3F6: Device Control
            logic prev_srst;
            prev_srst    = reg_dev_ctrl[2];
            reg_dev_ctrl <= io_wdata[7:0];
            if (io_wdata[2]) begin
              // Assert software reset
              st_bsy     <= 1'b1;
              st_drq     <= 1'b0;
              st_err      <= 1'b0;
              irq_q       <= 1'b0;
              irq_rearm_q <= 1'b0;
              rd_req_q    <= 1'b0;
              wr_req_q   <= 1'b0;
              st_q       <= IDE_IDLE;
            end else if (prev_srst && !io_wdata[2]) begin
              // Release software reset -> ATA signature
              st_bsy       <= 1'b0;
              st_drdy      <= 1'b1;
              st_drq       <= 1'b0;
              st_err       <= 1'b0;
              reg_error    <= 8'h01;
              reg_sec_cnt  <= 8'h01;
              reg_sec_num  <= 8'h01;
              reg_cyl_lo   <= 8'h00;
              reg_cyl_hi   <= 8'h00;
              reg_dev_head <= 8'hA0;
            end
          end else begin
            case (reg_idx)
              3'd0: begin
                // 0x1F0: Data Port (8/16/32-bit PIO write; data written by LUTRAM port)
                if (st_q == IDE_WR_DATA && !cd_sel) begin          // (not what the drive gets: the position must stay, or the disk would be written)
                  logic [9:0] adv, next_b;
                  adv    = (io_width == 2'd2) ? 10'd4 : (io_width == 2'd1) ? 10'd2 : 10'd1;
                  next_b = {1'b0, buf_byte_q} + adv;
                  if (next_b >= 10'd512) begin
                    buf_byte_q <= 9'd0;
                    st_drq     <= 1'b0;
                    st_bsy     <= 1'b1;
                    wr_req_q   <= 1'b1;
                    st_q       <= IDE_WR_WAIT;
                  end else begin
                    buf_byte_q <= next_b[8:0];
                  end
                end
              end
              3'd1: reg_features <= io_wdata[7:0];
              3'd2: reg_sec_cnt  <= io_wdata[7:0];
              3'd3: reg_sec_num  <= io_wdata[7:0];
              3'd4: reg_cyl_lo   <= io_wdata[7:0];
              3'd5: reg_cyl_hi   <= io_wdata[7:0];
              3'd6: reg_dev_head <= io_wdata[7:0];
              3'd7: begin
                // 0x1F7: Command Register — force 1-cycle 0->1 edge if immediate cmd fires while irq_q==1
                logic prev_irq;
                prev_irq    = irq_q;
                irq_q       <= 1'b0;
                irq_rearm_q <= 1'b0;
                if (!slave_sel) begin
                  st_err    <= 1'b0;
                  reg_error <= 8'h00;
                  case (io_wdata[7:0])
                    8'hEC: begin // IDENTIFY DEVICE
                      st_bsy     <= 1'b0;
                      st_drdy    <= 1'b1;
                      st_drq     <= 1'b1;
                      buf_byte_q <= 9'd0;
                      if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                      st_q       <= IDE_IDENT_RD;
                    end
                    8'h20, 8'h21, 8'hC4: begin // READ SECTORS / READ MULTIPLE
                      cur_lba_q  <= calc_task_lba(reg_dev_head, reg_cyl_hi, reg_cyl_lo, reg_sec_num);
                      rem_secs_q <= (reg_sec_cnt == 8'd0) ? 9'd256 : {1'b0, reg_sec_cnt};
                      is_multi_q <= (io_wdata[7:0] == 8'hC4);
                      mult_rem_q <= 8'd0;
                      st_bsy     <= 1'b1;
                      st_drq     <= 1'b0;
                      rd_req_q   <= 1'b1;
                      st_q       <= IDE_RD_WAIT;
                    end
                    8'h30, 8'h31, 8'hC5: begin // WRITE SECTORS / WRITE MULTIPLE
                      cur_lba_q  <= calc_task_lba(reg_dev_head, reg_cyl_hi, reg_cyl_lo, reg_sec_num);
                      rem_secs_q <= (reg_sec_cnt == 8'd0) ? 9'd256 : {1'b0, reg_sec_cnt};
                      is_multi_q <= (io_wdata[7:0] == 8'hC5);
                      mult_rem_q <= (mult_cur_q == 8'd0) ? 8'd1 : mult_cur_q;
                      buf_byte_q <= 9'd0;
                      st_bsy     <= 1'b0;
                      st_drdy    <= 1'b1;
                      st_drq     <= 1'b1;
                      st_q       <= IDE_WR_DATA;
                    end
                    8'hC6: begin // SET MULTIPLE MODE
                      if (reg_sec_cnt <= 8'd16) begin
                        mult_cur_q <= (reg_sec_cnt == 8'd0) ? 8'd1 : reg_sec_cnt;
                        st_drdy    <= 1'b1;
                        if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                      end else begin
                        st_err    <= 1'b1;
                        reg_error <= 8'h04; // ABRT
                        if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                      end
                    end
                    8'h90: begin // EXECUTE DEVICE DIAGNOSTIC
                      reg_error <= 8'h01;
                      st_bsy    <= 1'b0;
                      st_drdy   <= 1'b1;
                      st_drq    <= 1'b0;
                      if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                    end
                    8'h10, 8'h40, 8'h41, 8'h70, 8'h91, 8'hE0, 8'hE1, 8'hE7, 8'hEF: begin
                      // RECALIBRATE, VERIFY, SEEK, INIT DEV PARAMS, STANDBY/IDLE, FLUSH, SET FEATURES
                      st_bsy  <= 1'b0;
                      st_drdy <= 1'b1;
                      st_drq  <= 1'b0;
                      if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                    end
                    8'hE5: begin // CHECK POWER MODE -> Active (0xFF)
                      reg_sec_cnt <= 8'hFF;
                      st_bsy      <= 1'b0;
                      st_drdy     <= 1'b1;
                      st_drq      <= 1'b0;
                      if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                    end
                    default: begin
                      // Abort unsupported command cleanly (e.g. ATAPI 0xA1 IDENTIFY PACKET!)
                      st_bsy    <= 1'b0;
                      st_drdy   <= 1'b1;
                      st_drq    <= 1'b0;
                      st_err    <= 1'b1;
                      reg_error <= 8'h04; // ABRT
                      if (prev_irq) irq_rearm_q <= 1'b1; else irq_q <= 1'b1;
                    end
                  endcase
                end
              end
            endcase
          end
        end
      end

      if (cd_pos0) buf_byte_q <= 9'd0;           // a sector for the drive, its IDENTIFY words
    end
  end
endmodule
