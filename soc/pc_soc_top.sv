// ============================================================================
// pc_soc_top.sv — Standalone Single-FPGA IBM PC/AT + PCI + S3 Trio64V+ + SB16 SoC
// Core:     ku5p-x86 Superscalar OoO x86-32 + ext80 x87 + PIPT Paging MMU
// Video:    S3 Trio64V+ 86C765 (PCI 0:2.0, 5333:8811, 1 MiB URAM288 VRAM, 64V1506.ROM)
// Audio:    Sound Blaster 16 (0x220, IRQ5, DMA ch1/5) + OPL3 (0x388) + PC Speaker
// Storage:  Primary ATA/IDE (0x1F0/3F6, IRQ14, 8/16/32-bit PIO) -> Unified Block Port
// Input:    IBM 8042 PS/2 (IRQ1 KBD + IRQ12 MSE) w/ Built-in Device Responder +
//           Dual Open-Drain Wired-AND (Virtual UDP/Sim HID + Physical J16 PS/2)
// Firmware: Bochs ROM BIOS + PCI BIOS (boot0_pci_256.hex) + S3 VBIOS (64V1506_256.hex)
// Zero Linux / RV64 coprocessor required!
// ============================================================================
module pc_soc_top #(
  parameter real         CLK_HZ        = 100.0e6,
  parameter logic [27:0] CLOCK_RATE_HZ = 28'd100_000_000,
  parameter string       BIOS_256_HEX  = "soc/firmware/boot0_pci_256.hex",
  parameter string       VBIOS_256_HEX = "soc/firmware/64V1506_256.hex",
  parameter string       VBIOS_32_HEX  = "soc/firmware/64V1506.hex",
  parameter int          S3_MB         = 1      // video memory of the S3: 1 (URAM) or 4 (with vid_mem_port outside)
) (
  input  logic        clk,
  input  logic        clk_audio,   // 24.576 MHz for OPL3 FM synth (or clk in sim)
  input  logic        rst,

  // External 128 MiB System RAM (256-bit cache-line interface -> Sim RAM or DDR4 MIG)
  output logic        ram_req,
  output logic        ram_wr,
  output logic [26:5] ram_addr,    // 128 MiB = 27-bit byte addr [26:5]
  output logic [255:0] ram_wdata,
  input  logic        ram_ack,
  input  logic [255:0] ram_rdata,
  input  logic        ram_pipe_en,
  input  logic        ram_cmd_ack,
  input  logic        ram_rd_valid,

  // Unified Block Disk Backend (Verilator COW disk OR Gigabit RGMII UDP Block Client)
  input  logic [27:0] disk_sectors,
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

  // Virtual HID Injection (PS/2 Set 2 keyboard bytes & 3-byte PS/2 mouse packets)
  input  logic        kbd_inj_we,
  input  logic [7:0]  kbd_inj_data,
  output logic        kbd_inj_ready,
  input  logic        mouse_inj_we,
  input  logic [7:0]  mouse_inj_data,
  output logic        mouse_inj_ready,

  // Physical Open-Drain PS/2 Pins (tie inputs to 1'b1 in sim; wired-AND with virtual!)
  input  logic        phys_ps2_kbclk_in,
  input  logic        phys_ps2_kbdat_in,
  output logic        phys_ps2_kbclk_oe_n,   // 0 = pull low, 1 = Hi-Z
  output logic        phys_ps2_kbdat_oe_n,
  input  logic        phys_ps2_mouseclk_in,
  input  logic        phys_ps2_mousedat_in,
  output logic        phys_ps2_mouseclk_oe_n,
  output logic        phys_ps2_mousedat_oe_n,
  input  logic        phys_ps2_kbd_present,   // 1 = suppress virtual kbd command responder
  input  logic        phys_ps2_mouse_present, // 1 = suppress virtual mouse command responder

  // Native S3 Trio64V+ Video Raster (feeds pc_video_scaler_720p -> HDMI & Sim PNG capture)
  output logic        vid_ce,
  output logic        vid_hs,
  output logic        vid_vs,
  output logic        vid_de,
  output logic [23:0] vid_rgb,
  output logic        vid_ilace, vid_field,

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

  // Mixed 24-bit 48 kHz Stereo Audio (feeds HDMI Audio Packets & Sim WAV capture)
  output logic        aud_sample_valid,
  output logic signed [23:0] aud_sample_l,
  output logic signed [23:0] aud_sample_r,

  // Optional External Battery-Backed Hardware RTC Seeder (PCF8563 on ATK-KU5; tie 0 in sim)
  input  logic        ext_rtc_valid    = 1'b0,
  input  logic        ext_rtc_sync     = 1'b0, // 1-cycle pulse in clk domain -> live reload u_rtc
  input  logic [55:0] ext_rtc_bcd_time = 56'd0, // {yr, c_mon, dow(0..6), day, hr, min, sec}

  // Debug Console (Bochs 0xE9/0x402 + COM1 0x3F8 TX) & POST/CPU Observability
  output logic        dbg_char_we,
  output logic [7:0]  dbg_char_data,
  output logic [7:0]  dbg_post_code,
  output logic        dbg_post_we,
  output logic        dbg_cpu_halted,
  output logic [31:0] dbg_cpu_pc,
  output logic [2:0]  dbg_ret_insn_v,
  output logic [31:0] dbg_cr0,
  output logic [1:0]  dbg_cpl,
  output logic [31:0] dbg_eflags,
  output logic [31:0] dbg_cs_base,
  output logic [31:0] dbg_f1_pc,
  output logic [31:0] dbg_rob_head_pc,
  output logic [6:0]  dbg_rob_head_op,
  output logic [6:0]  dbg_rob_cnt,
  output logic        dbg_pic_intr,
  output logic [7:0]  dbg_pic_vec,
  output logic        dbg_io_v,
  output logic        dbg_io_wr,
  output logic [15:0] dbg_io_port,
  output logic [31:0] dbg_io_data,
  output logic        dbg_io_pending,
  output logic        dbg_mmio_pending,
  output logic [31:0] dbg_mmio_addr,
  // Extended JTAG X-Ray Diagnostics (0 gates on critical path)
  output logic [31:0] dbg_cr2,
  output logic [31:0] dbg_cr3,
  output logic [31:0] dbg_arch_eax,
  output logic [31:0] dbg_arch_ebx,
  output logic [31:0] dbg_arch_ecx,
  output logic [31:0] dbg_arch_edx,
  output logic [31:0] dbg_arch_esp,
  output logic [15:0] dbg_cs_sel,
  output logic [15:0] dbg_ss_sel,
  output logic        dbg_sys_done,
  output logic        dbg_sys_faulted,
  output logic [4:0]  dbg_sys_fault_vec,
  output logic [15:0] dbg_sys_fault_err,
  output logic [31:0] dbg_sys_done_eip,
  output logic        dbg_intr_ack,
  // Hardware PMU 1-bit Cycle/Event Probes (v6.2)
  output logic        pmu_l1d_miss_cyc,
  output logic        pmu_hum_hit,
  output logic        pmu_l2_miss_cyc,
  output logic        pmu_tlb_walk_busy,
  output logic        pmu_uc_hit_cyc,
  output logic        pmu_flush_cyc,
  output logic [6:0]  pmu_flush_vec
);
  // ==========================================================================
  // 1. Cold-Boot CMOS Seeder (16 cycles) + Warm-Reset Sequencer (Port 0x64/92)
  // ==========================================================================
  logic [5:0]  init_cnt_q;
  logic [4:0]  warm_rst_cnt_q;
  wire         init_done = (init_cnt_q == 6'd32);
  wire         ps2_output_reset_n;

  always_ff @(posedge clk) begin
    if (rst) begin
      init_cnt_q     <= 6'd0;
      warm_rst_cnt_q <= 5'd0;
    end else begin
      if (init_cnt_q < 6'd32)
        init_cnt_q <= init_cnt_q + 6'd1;

      if (warm_rst_cnt_q != 5'd0)
        warm_rst_cnt_q <= warm_rst_cnt_q - 5'd1;
      else if (init_done && !ps2_output_reset_n)
        warm_rst_cnt_q <= 5'd16;
    end
  end

  logic init_done_q;                                   // (a flip-flop of its own: the reset reaches every corner of the core)
  always_ff @(posedge clk) init_done_q <= !rst && init_done;
  wire cpu_hard_rst = rst || !init_done_q;
  wire cpu_warm_rst = (warm_rst_cnt_q != 5'd0);
  wire cpu_rst      = cpu_hard_rst || cpu_warm_rst;
  wire ps2_rst_n    = !rst && (warm_rst_cnt_q == 5'd0);

  // 16-entry CMOS RAM default table (sum of 0x10..0x2D = 0x01E3; rtc.v auto-adjusts
  // 0x14 FPU+Mouse bits, 0x17/18/30/31/34/35 128 MiB RAM, and 0x2E/2F checksum!)
  // Plus live 8-cycle hardware PCF8563 RTC reload whenever ext_rtc_sync pulses!
  logic        rtc_cpu_busy;
  logic        init_rtc_v_q;
  logic [55:0] init_rtc_lat_q;
  logic [3:0]  rtc_sync_cnt_q;
  logic [55:0] rtc_sync_lat_q;
  always_ff @(posedge clk) begin
    if (rst) begin
      init_rtc_v_q   <= 1'b0;
      init_rtc_lat_q <= 56'd0;
      rtc_sync_cnt_q <= 4'd0;
      rtc_sync_lat_q <= 56'd0;
    end else begin
      if (init_cnt_q == 6'd0) begin
        init_rtc_v_q   <= ext_rtc_valid;
        init_rtc_lat_q <= ext_rtc_bcd_time;
      end
      if (ext_rtc_sync && ext_rtc_valid) begin
        rtc_sync_cnt_q <= 4'd1;
        rtc_sync_lat_q <= ext_rtc_bcd_time;
      end else if ((rtc_sync_cnt_q != 4'd0) && !rtc_cpu_busy) begin
        rtc_sync_cnt_q <= (rtc_sync_cnt_q == 4'd8) ? 4'd0 : (rtc_sync_cnt_q + 4'd1);
      end
    end
  end

  wire [7:0] ext_rtc_sec  = init_rtc_lat_q[7:0];
  wire [7:0] ext_rtc_min  = init_rtc_lat_q[15:8];
  wire [7:0] ext_rtc_hr   = init_rtc_lat_q[23:16];
  wire [7:0] ext_rtc_day  = init_rtc_lat_q[31:24];
  wire [7:0] ext_rtc_dow  = {5'd0, init_rtc_lat_q[34:32] + 3'd1}; // PCF8563 0..6 -> CMOS 1..7
  wire [7:0] ext_rtc_mon  = {3'd0, init_rtc_lat_q[44:40]};
  wire [7:0] ext_rtc_cent = init_rtc_lat_q[47] ? 8'h19 : 8'h20;   // C=1 -> 19xx, C=0 -> 20xx
  wire [7:0] ext_rtc_yr   = init_rtc_lat_q[55:48];

  logic        cmos_init_we;
  logic [7:0]  cmos_init_addr, cmos_init_data;
  always_comb begin
    cmos_init_we   = 1'b0;
    cmos_init_addr = 8'h00;
    cmos_init_data = 8'h00;
    if (!rst && init_cnt_q < 6'd22) begin
      cmos_init_we = 1'b1;
      case (init_cnt_q[4:0])
        5'd0:  begin cmos_init_addr = 8'h0A; cmos_init_data = 8'h26; end // 32.768 kHz, 1024 Hz
        5'd1:  begin cmos_init_addr = 8'h0B; cmos_init_data = 8'h02; end // 24-hour BCD
        5'd2:  begin cmos_init_addr = 8'h10; cmos_init_data = 8'h00; end // No floppy drives
        5'd3:  begin cmos_init_addr = 8'h12; cmos_init_data = 8'hF0; end // Fixed disk C: type 15
        5'd4:  begin cmos_init_addr = 8'h14; cmos_init_data = 8'h06; end // FPU + PS/2 mouse + VGA
        5'd5:  begin cmos_init_addr = 8'h15; cmos_init_data = 8'h80; end // Base mem 640 KB lo
        5'd6:  begin cmos_init_addr = 8'h16; cmos_init_data = 8'h02; end // Base mem 640 KB hi
        5'd7:  begin cmos_init_addr = 8'h17; cmos_init_data = 8'h00; end // Ext mem base lo (15MB)
        5'd8:  begin cmos_init_addr = 8'h18; cmos_init_data = 8'h3C; end // Ext mem base hi (15MB)
        5'd9:  begin cmos_init_addr = 8'h19; cmos_init_data = 8'h2F; end // Ext disk C: type 47
        5'd10: begin cmos_init_addr = 8'h2E; cmos_init_data = 8'h01; end // Checksum hi (0x01E3)
        5'd11: begin cmos_init_addr = 8'h2F; cmos_init_data = 8'hE3; end // Checksum lo: F0+06+80+02+3C+2F = 0x1E3!
        5'd12: begin cmos_init_addr = 8'h32; cmos_init_data = init_rtc_v_q ? ext_rtc_cent : 8'h19; end
        5'd13: begin cmos_init_addr = 8'h09; cmos_init_data = init_rtc_v_q ? ext_rtc_yr   : 8'h98; end
        5'd14: begin cmos_init_addr = 8'h08; cmos_init_data = init_rtc_v_q ? ext_rtc_mon  : 8'h06; end
        5'd15: begin cmos_init_addr = 8'h07; cmos_init_data = init_rtc_v_q ? ext_rtc_day  : 8'h15; end
        5'd16: begin cmos_init_addr = 8'h06; cmos_init_data = init_rtc_v_q ? ext_rtc_dow  : 8'h02; end
        5'd17: begin cmos_init_addr = 8'h04; cmos_init_data = init_rtc_v_q ? ext_rtc_hr   : 8'h12; end
        5'd18: begin cmos_init_addr = 8'h02; cmos_init_data = init_rtc_v_q ? ext_rtc_min  : 8'h00; end
        5'd19: begin cmos_init_addr = 8'h00; cmos_init_data = init_rtc_v_q ? ext_rtc_sec  : 8'h00; end
        5'd20: begin cmos_init_addr = 8'h39; cmos_init_data = 8'h01; end // ATA0-0 translation: LBA
        5'd21: begin cmos_init_addr = 8'h0F; cmos_init_data = 8'h00; end // Clean cold-POST shutdown byte!
        default: cmos_init_we = 1'b0;
      endcase
    end else if (!rst && (rtc_sync_cnt_q != 4'd0) && !rtc_cpu_busy) begin
      cmos_init_we = 1'b1;
      case (rtc_sync_cnt_q)
        4'd1: begin cmos_init_addr = 8'h32; cmos_init_data = rtc_sync_lat_q[47] ? 8'h19 : 8'h20; end
        4'd2: begin cmos_init_addr = 8'h09; cmos_init_data = rtc_sync_lat_q[55:48]; end
        4'd3: begin cmos_init_addr = 8'h08; cmos_init_data = {3'd0, rtc_sync_lat_q[44:40]}; end
        4'd4: begin cmos_init_addr = 8'h07; cmos_init_data = rtc_sync_lat_q[31:24]; end
        4'd5: begin cmos_init_addr = 8'h06; cmos_init_data = {5'd0, rtc_sync_lat_q[34:32] + 3'd1}; end
        4'd6: begin cmos_init_addr = 8'h04; cmos_init_data = rtc_sync_lat_q[23:16]; end
        4'd7: begin cmos_init_addr = 8'h02; cmos_init_data = rtc_sync_lat_q[15:8]; end
        4'd8: begin cmos_init_addr = 8'h00; cmos_init_data = rtc_sync_lat_q[7:0]; end
        default: cmos_init_we = 1'b0;
      endcase
    end
  end

  // ==========================================================================
  // 2. On-Chip BIOS (64 KiB) & S3 VBIOS (32 KiB) 256-bit Cache-Line ROMs
  // ==========================================================================
  (* rom_style = "block" *) logic [255:0] bios_rom  [0:2047];
  (* rom_style = "block" *) logic [255:0] vbios_rom [0:1023];
  initial $readmemh(BIOS_256_HEX,  bios_rom);
  initial $readmemh(VBIOS_256_HEX, vbios_rom);

  // ==========================================================================
  // 3. x86_k62_top Superscalar OoO CPU Core
  // ==========================================================================
  logic        cpu_mem_req, cpu_mem_wr, cpu_mem_ack, cpu_mem_cmd_ack, cpu_mem_rd_valid;
  logic [31:5] cpu_mem_addr;
  logic [255:0] cpu_mem_wdata, cpu_mem_rdata;

  logic        cpu_io_rd, cpu_io_wr, cpu_io_ack;
  logic [15:0] cpu_io_port;
  logic [1:0]  cpu_io_width;
  logic [31:0] cpu_io_wdata, cpu_io_rdata;

  logic        cpu_mmio_req, cpu_mmio_wr, cpu_mmio_ack;
  logic [31:0] cpu_mmio_addr, cpu_mmio_wdata, cpu_mmio_rdata;
  logic [3:0]  cpu_mmio_be;
  logic        cpu_lfb_en, cpu_lfb_rdy, cpu_lfb_v;   // posted LFB writes (CPU store queue -> S3 write combiner)
  logic        cpu_win_en, cpu_lfb_win;              // ... and those into the window at A0000-BFFFF
  logic        cpu_eng_en, cpu_lfb_eng;              // ... and to the drawing engine's registers
  logic [11:0] cpu_lfb_tag;
  logic [21:2] cpu_lfb_addr;
  logic [31:0] cpu_lfb_wdata;
  logic [3:0]  cpu_lfb_be;
  logic        cpu_lfb_rreq, cpu_lfb_rv;                   // line reads of the frame buffer
  logic [21:5] cpu_lfb_rline;
  logic [1:0]  cpu_lfb_rrow;
  logic [63:0] cpu_lfb_rdata;

  logic        cpu_dma_req, cpu_dma_wr, cpu_dma_ack;
  logic [31:0] cpu_dma_addr, cpu_dma_wdata, cpu_dma_rdata;
  logic [3:0]  cpu_dma_be;

  logic        pic_intr_do, cpu_inta;
  logic [7:0]  pic_intr_vec;
  logic        ps2_a20_enable;

  // Tie unused init arrays cleanly to zero
  logic [15:0] zero_seg_sel   [0:5];
  logic [31:0] zero_seg_base  [0:5];
  logic [19:0] zero_seg_lim   [0:5];
  logic [15:0] zero_seg_flags [0:5];
  always_comb begin
    for (int i = 0; i < 6; i++) begin
      zero_seg_sel[i]   = 16'd0;
      zero_seg_base[i]  = 32'd0;
      zero_seg_lim[i]   = 20'd0;
      zero_seg_flags[i] = 16'd0;
    end
  end

  logic [31:0] ret_pc0_w;
  logic [15:0] cpu_seg_sel_w  [0:5];
  logic [31:0] cpu_seg_base_w [0:5];
  assign dbg_cpu_pc       = ret_pc0_w;
  assign dbg_cs_base      = cpu_seg_base_w[1]; // SEG_CS = 1
  assign dbg_cs_sel       = cpu_seg_sel_w[1];  // SEG_CS = 1
  assign dbg_ss_sel       = cpu_seg_sel_w[2];  // SEG_SS = 2
  assign dbg_pic_intr     = pic_intr_do;
  assign dbg_pic_vec      = pic_intr_vec;
  assign dbg_intr_ack     = cpu_inta;
  assign dbg_io_pending   = cpu_io_rd || cpu_io_wr;
  assign dbg_mmio_pending = cpu_mmio_req;
  assign dbg_mmio_addr    = cpu_mmio_addr;

  x86_k62_top #(
    .SYS_MODE_CONST  (1'b1),
    .SYS_MODE_VAL    (1'b1),
    .ENABLE_INIT_DBG (1'b0)
  ) u_cpu (
    .clk             (clk),
    .rst             (cpu_hard_rst),
    .warm_rst        (cpu_warm_rst),
    .entry_pc        (32'h0000_FFF0),
    .init_esp        (32'h0000_0000),
    .cfg_cs_d_mode   (1'b0),
    .cfg_ss_b_mode   (1'b0),
    .cfg_es_base     (32'd0),
    .cfg_cs_base     (32'hFFFF_0000),
    .cfg_ss_base     (32'd0),
    .cfg_ds_base     (32'd0),
    .cfg_fs_base     (32'd0),
    .cfg_gs_base     (32'd0),

    .sys_mode        (1'b1),
    .ext_intr        (pic_intr_do),
    .ext_intr_vec    (pic_intr_vec),
    .ext_nmi         (1'b0),
    .ext_a20m        (~ps2_a20_enable),
    .ext_inta        (cpu_inta),

    .ext_io_en       (1'b1),
    .ext_io_rd       (cpu_io_rd),
    .ext_io_wr       (cpu_io_wr),
    .ext_io_port     (cpu_io_port),
    .ext_io_width    (cpu_io_width),
    .ext_io_wdata    (cpu_io_wdata),
    .ext_io_rdata    (cpu_io_rdata),
    .ext_io_ack      (cpu_io_ack),

    .ext_mmio_en     (1'b1),
    .ext_mmio_req    (cpu_mmio_req),
    .ext_mmio_wr     (cpu_mmio_wr),
    .ext_mmio_addr   (cpu_mmio_addr),
    .ext_mmio_wdata  (cpu_mmio_wdata),
    .ext_mmio_be     (cpu_mmio_be),
    .ext_mmio_ack    (cpu_mmio_ack),
    .ext_mmio_rdata  (cpu_mmio_rdata),
    .ext_lfb_en      (cpu_lfb_en),
    .ext_lfb_tag     (cpu_lfb_tag),
    .ext_lfb_4m      (S3_MB > 1),
    .ext_lfb_rdy     (cpu_lfb_rdy),
    .ext_lfb_v       (cpu_lfb_v),
    .ext_win_en      (cpu_win_en),
    .ext_lfb_win     (cpu_lfb_win),
    .ext_eng_en      (cpu_eng_en),
    .ext_lfb_eng     (cpu_lfb_eng),
    .ext_lfb_addr    (cpu_lfb_addr),
    .ext_lfb_wdata   (cpu_lfb_wdata),
    .ext_lfb_be      (cpu_lfb_be),
    .ext_lfb_rd_en   (1'b1),
    .ext_lfb_rreq    (cpu_lfb_rreq),
    .ext_lfb_rline   (cpu_lfb_rline),
    .ext_lfb_rrow    (cpu_lfb_rrow),
    .ext_lfb_rv      (cpu_lfb_rv),
    .ext_lfb_rdata   (cpu_lfb_rdata),

    .dma_req         (cpu_dma_req),
    .dma_wr          (cpu_dma_wr),
    .dma_addr        (cpu_dma_addr),
    .dma_wdata       (cpu_dma_wdata),
    .dma_be          (cpu_dma_be),
    .dma_ack         (cpu_dma_ack),
    .dma_rdata       (cpu_dma_rdata),

    .init_we         (1'b0),
    .init_gpr_en     (1'b0),
    .dbg_step_mode   (1'b0),
    .init_eax        (32'd0),
    .init_ecx        (32'd0),
    .init_edx        (32'd0),
    .init_ebx        (32'd0),
    .init_ebp        (32'd0),
    .init_esi        (32'd0),
    .init_edi        (32'd0),
    .init_cr0        (32'd0),
    .init_cr3        (32'd0),
    .init_eflags     (32'd0),
    .init_gdtr_base  (32'd0),
    .init_gdtr_lim   (16'd0),
    .init_idtr_base  (32'd0),
    .init_idtr_lim   (16'd0),
    .init_seg_sel    (zero_seg_sel),
    .init_seg_base   (zero_seg_base),
    .init_seg_lim    (zero_seg_lim),
    .init_seg_flags  (zero_seg_flags),
    .init_ldtr_sel   (16'd0),
    .init_ldtr_base  (32'd0),
    .init_ldtr_lim   (20'd0),
    .init_ldtr_flags (16'd0),
    .init_tr_sel     (16'd0),
    .init_tr_base    (32'd0),
    .init_tr_lim     (20'd0),
    .init_tr_flags   (16'd0),

    .mem_req         (cpu_mem_req),
    .mem_wr          (cpu_mem_wr),
    .mem_addr        (cpu_mem_addr),
    .mem_wdata       (cpu_mem_wdata),
    .mem_ack         (cpu_mem_ack),
    .mem_rdata       (cpu_mem_rdata),
    .mem_pipe_en     (ram_pipe_en),
    .mem_cmd_ack     (cpu_mem_cmd_ack),
    .mem_rd_valid    (cpu_mem_rd_valid),

    .halted          (dbg_cpu_halted),
    .arch_eax        (dbg_arch_eax), .arch_ecx(dbg_arch_ecx), .arch_edx(dbg_arch_edx), .arch_ebx(dbg_arch_ebx),
    .arch_esp        (dbg_arch_esp), .arch_ebp(), .arch_esi(), .arch_edi(),
    .arch_eflags     (dbg_eflags),
    .arch_cr0        (dbg_cr0),
    .arch_cr2        (dbg_cr2), .arch_cr3(dbg_cr3), .arch_cr4(),
    .arch_cpl        (dbg_cpl),
    .arch_seg_sel    (cpu_seg_sel_w), .arch_seg_base(cpu_seg_base_w), .arch_seg_lim(), .arch_seg_flags(),
    .arch_ldtr_sel   (), .arch_ldtr_base(), .arch_ldtr_lim(), .arch_ldtr_flags(),
    .arch_tr_sel     (), .arch_tr_base(), .arch_tr_lim(), .arch_tr_flags(),
    .arch_gdtr_base  (), .arch_gdtr_lim(), .arch_idtr_base(), .arch_idtr_lim(),

    .dbg_ret_insn_v  (dbg_ret_insn_v),
    .dbg_ret_insn_pc0(ret_pc0_w),
    .dbg_ret_insn_pc1(), .dbg_ret_insn_pc2(),
    .dbg_last_ret_next_pc(),
    .dbg_step_done   (), .dbg_sq_empty(),
    .dbg_st_commit_v (), .dbg_st_commit_addr(), .dbg_st_commit_wdata(),
    .dbg_st_commit_be(), .dbg_st_commit_hi_wdata(), .dbg_st_commit_hi_be(),
    .dbg_sys_done    (dbg_sys_done), .dbg_sys_faulted(dbg_sys_faulted), .dbg_sys_fault_vec(dbg_sys_fault_vec),
    .dbg_sys_fault_err(dbg_sys_fault_err), .dbg_sys_done_eip(dbg_sys_done_eip),
    .dbg_f1_pc       (dbg_f1_pc), .dbg_fb_cnt(), .dbg_uq_cnt(),
    .dbg_rob_cnt     (dbg_rob_cnt), .dbg_rob_head_pc(dbg_rob_head_pc), .dbg_rob_head_op(dbg_rob_head_op),
    .cnt_cycles      (), .cnt_retired_insns(), .cnt_retired_uops(),
    .cnt_branches    (), .cnt_mispredicts(), .cnt_fp_ops(),
    .cnt_l1i_hits    (), .cnt_l1i_misses(),
    .cnt_l1d_ld_hits (), .cnt_l1d_ld_misses(),
    .cnt_l1d_st_hits (), .cnt_l1d_st_misses(),
    .cnt_l2_hits     (), .cnt_l2_misses(),
    .cnt_sq_forwards (),
    .pmu_l1d_miss_cyc(pmu_l1d_miss_cyc),
    .pmu_hum_hit     (pmu_hum_hit),
    .pmu_l2_miss_cyc (pmu_l2_miss_cyc),
    .pmu_tlb_walk_busy(pmu_tlb_walk_busy),
    .pmu_uc_hit_cyc  (pmu_uc_hit_cyc),
    .pmu_flush_cyc   (pmu_flush_cyc),
    .pmu_flush_vec   (pmu_flush_vec)
  );

  // ==========================================================================
  // 4. 256-bit Cache-Line Memory Router (BIOS ROM / VBIOS ROM / 128 MiB RAM)
  // ==========================================================================
  wire line_is_bios  = (cpu_mem_addr[31:16] == 16'hFFFF) || (cpu_mem_addr[31:16] == 16'h000F);
  wire line_is_vbios = (cpu_mem_addr[31:15] == 17'h0018); // 0x000C_0000..0x000C_7FFF
  wire line_is_ram   = (cpu_mem_addr[31:5] < 27'h000_5000) ||
                       ((cpu_mem_addr[31:5] >= 27'h000_8000) && (cpu_mem_addr[31:27] == 5'd0));

  wire mmio_is_bios_hi = cpu_mmio_req && (cpu_mmio_addr[31:16] == 16'hFFFF);

  logic [255:0] bios_rom_q, vbios_rom_q;
  logic         rom_ack_q, rom_sel_bios_q, rom_sel_vbios_q;
  logic [2:0]   ddr_rd_out_q;
  logic         rom_rd_pend_q;
  logic         mmio_bios_ack_q;
  logic [2:0]   mmio_bios_dw_q;

  wire [10:0] bios_rom_idx = (cpu_mem_req && line_is_bios) ? cpu_mem_addr[15:5] : cpu_mmio_addr[15:5];
  wire        rom_wr_accept = cpu_mem_req && !line_is_ram && cpu_mem_wr;
  wire        rom_rd_accept = cpu_mem_req && !line_is_ram && !cpu_mem_wr &&
                              (ddr_rd_out_q == 3'd0) && !rom_rd_pend_q;
  wire        ram_rd_accept = ram_pipe_en && ram_req && !ram_wr && ram_cmd_ack;

  always_ff @(posedge clk) begin
    bios_rom_q  <= bios_rom[bios_rom_idx];
    vbios_rom_q <= vbios_rom[cpu_mem_addr[14:5]];
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      rom_ack_q       <= 1'b0;
      rom_sel_bios_q  <= 1'b0;
      rom_sel_vbios_q <= 1'b0;
      ddr_rd_out_q    <= 3'd0;
      rom_rd_pend_q   <= 1'b0;
      mmio_bios_ack_q <= 1'b0;
      mmio_bios_dw_q  <= 3'd0;
    end else begin
      rom_ack_q       <= cpu_mem_req && !line_is_ram && !rom_ack_q;
      rom_rd_pend_q   <= ram_pipe_en && rom_rd_accept;
      if (!ram_pipe_en) begin
        rom_sel_bios_q  <= line_is_bios;
        rom_sel_vbios_q <= line_is_vbios;
      end else if (rom_rd_accept) begin
        rom_sel_bios_q  <= line_is_bios;
        rom_sel_vbios_q <= line_is_vbios;
      end
      ddr_rd_out_q    <= ddr_rd_out_q + {2'd0, ram_rd_accept} - {2'd0, (ram_pipe_en && ram_rd_valid)};
      // Only serve MMIO 0xFFFF_xxxx read when L2 isn't reading bios_rom on the same cycle
      mmio_bios_ack_q <= mmio_is_bios_hi && !mmio_bios_ack_q && !(cpu_mem_req && line_is_bios);
      mmio_bios_dw_q  <= cpu_mmio_addr[4:2];
    end
  end

  wire [255:0] rom_rdata_w = rom_sel_bios_q ? bios_rom_q :
                             rom_sel_vbios_q ? vbios_rom_q : {256{1'b1}};

  assign ram_req          = cpu_mem_req && line_is_ram && !(ram_pipe_en && rom_rd_pend_q);
  assign ram_wr           = cpu_mem_wr;
  assign ram_addr         = cpu_mem_addr[26:5];
  assign ram_wdata        = cpu_mem_wdata;
  assign cpu_mem_ack      = line_is_ram ? ram_ack : rom_ack_q;
  assign cpu_mem_cmd_ack  = line_is_ram ? (!rom_rd_pend_q && ram_cmd_ack) : (rom_wr_accept || rom_rd_accept);
  assign cpu_mem_rd_valid = rom_rd_pend_q || ram_rd_valid;
  assign cpu_mem_rdata    = ram_pipe_en ? (rom_rd_pend_q ? rom_rdata_w : ram_rdata)
                                        : (line_is_ram   ? ram_rdata   : rom_rdata_w);

  // ==========================================================================
  // 5. I/O & MMIO Bus Routing (ATA/IDE, S3+PCI, Legacy 8-bit ISA Chipset)
  // ==========================================================================
  wire cpu_io_req = cpu_io_rd || cpu_io_wr;

  wire io_is_ide = ({cpu_io_port[15:3], 3'd0} == 16'h01F0) || (cpu_io_port == 16'h03F6);
  wire io_is_s3  = (cpu_io_port[15:2] == 14'h033E) || // 0x0CF8..0x0CFB PCI Addr
                   (cpu_io_port[15:2] == 14'h033F) || // 0x0CFC..0x0CFF PCI Data
                   ((cpu_io_port >= 16'h03B0) && (cpu_io_port <= 16'h03DF)) || // VGA
                   (cpu_io_port[15:2] == 14'h10BA) || // 0x42E8..0x42EB S3 Subsys
                   (cpu_io_port[15:2] == 14'h12BA) || // 0x4AE8..0x4AEB S3 AdvFunc
                   (cpu_io_port[15] && (cpu_io_port[9:2] == 8'hBA)); // 0x82E8..0xFEEB S3 2D Engine
  wire io_is_isa = cpu_io_req && !io_is_ide && !io_is_s3;

  // ---- Primary ATA/IDE ----
  logic        ide_ack, irq_14;
  logic [31:0] ide_rdata;

  pc_ata_ide u_ide (
    .clk           (clk),
    .rst           (rst),
    .disk_sectors  (disk_sectors),
    .io_req        (cpu_io_req && io_is_ide),
    .io_wr         (cpu_io_wr),
    .io_port       (cpu_io_port),
    .io_width      (cpu_io_width),
    .io_wdata      (cpu_io_wdata),
    .io_ack        (ide_ack),
    .io_rdata      (ide_rdata),
    .irq           (irq_14),
    .blk_rd_req    (blk_rd_req),
    .blk_wr_req    (blk_wr_req),
    .blk_lba       (blk_lba),
    .blk_buf_we    (blk_buf_we),
    .blk_buf_waddr (blk_buf_waddr),
    .blk_buf_wdata (blk_buf_wdata),
    .blk_buf_raddr (blk_buf_raddr),
    .blk_buf_rdata (blk_buf_rdata),
    .blk_done      (blk_done),
    .blk_err       (blk_err)
  );

  // ---- S3 Trio64V+ + PCI Bus 0 Bridge (shared cleanly between S3 I/O & MMIO) ----
  wire         s3_io_req   = cpu_io_req && io_is_s3;
  wire         s3_mmio_req = cpu_mmio_req && !mmio_is_bios_hi;
  logic        s3_grant_io_q, s3_busy_q;
  wire         s3_sel_io   = s3_busy_q ? s3_grant_io_q : s3_io_req;
  wire         s3_req_w    = s3_sel_io ? s3_io_req : s3_mmio_req;
  logic        s3_ack_w, s3_irq_w;
  logic [31:0] s3_rdata_w;

  always_ff @(posedge clk) begin
    if (rst) begin
      s3_busy_q     <= 1'b0;
      s3_grant_io_q <= 1'b0;
    end else if (!s3_busy_q) begin
      if (s3_io_req || s3_mmio_req) begin
        s3_busy_q     <= 1'b1;
        s3_grant_io_q <= s3_io_req;
      end
    end else if (s3_ack_w) begin
      s3_busy_q <= 1'b0;
    end
  end

  pc_s3_pci_bridge #(
    .CLK_HZ    (CLK_HZ),
    .VBIOS_HEX (VBIOS_32_HEX),
    .S3_MB     (S3_MB)
  ) u_s3_pci (
    .clk      (clk),
    .rst      (rst),
    .req      (s3_req_w),
    .is_io    (s3_sel_io),
    .we       (s3_sel_io ? cpu_io_wr : cpu_mmio_wr),
    .addr     (s3_sel_io ? {16'd0, cpu_io_port} : cpu_mmio_addr),
    .io_width (cpu_io_width),
    .mmio_be  (cpu_mmio_be),
    .wdata    (s3_sel_io ? cpu_io_wdata : cpu_mmio_wdata),
    .ack      (s3_ack_w),
    .rdata    (s3_rdata_w),
    .lfb_en   (cpu_lfb_en),
    .lfb_tag  (cpu_lfb_tag),
    .lfb_rdy  (cpu_lfb_rdy),
    .lfb_v    (cpu_lfb_v),
    .win_en   (cpu_win_en),
    .lfb_win  (cpu_lfb_win),
    .eng_en   (cpu_eng_en),
    .lfb_eng  (cpu_lfb_eng),
    .lfb_addr (cpu_lfb_addr),
    .lfb_wdata(cpu_lfb_wdata),
    .lfb_be   (cpu_lfb_be),
    .lfb_rreq (cpu_lfb_rreq),
    .lfb_rline(cpu_lfb_rline),
    .lfb_rrow (cpu_lfb_rrow),
    .lfb_rv   (cpu_lfb_rv),
    .lfb_rdata(cpu_lfb_rdata),
    .vid_ce   (vid_ce),
    .vid_hs   (vid_hs),
    .vid_vs   (vid_vs),
    .vid_de   (vid_de),
    .vid_rgb  (vid_rgb),
    .vid_ilace(vid_ilace), .vid_field(vid_field),
    .vm_go(vm_go), .vm_row(vm_row), .vm_be(vm_be), .vm_wd(vm_wd), .vm_room(vm_room),
    .vr_req(vr_req), .vr_row(vr_row), .vr_q(vr_q), .vr_done(vr_done),
    .sc_go(sc_go), .sc_cur(sc_cur), .sc_cur_line(sc_cur_line), .sc_line(sc_line), .sc_beats(sc_beats), .sc_bank(sc_bank),
    .sc_wr(sc_wr), .sc_a(sc_a), .sc_cur_wr(sc_cur_wr), .sc_d(sc_d),
    .ov_go(ov_go), .ov_line(ov_line), .ov_beats(ov_beats), .ov_bank(ov_bank), .ov_wr(ov_wr),
    .s3_irq   (s3_irq_w)
  );

  assign cpu_mmio_ack   = mmio_is_bios_hi ? mmio_bios_ack_q : (!s3_sel_io && s3_ack_w);
  assign cpu_mmio_rdata = mmio_is_bios_hi ? bios_rom_q[32*mmio_bios_dw_q +: 32] : s3_rdata_w;

  // ---- Legacy 8-bit ISA Byte-Splitter FSM ----
  typedef enum logic [1:0] {
    ISA_IDLE     = 2'd0,
    ISA_STROBE   = 2'd1,
    ISA_WAIT     = 2'd2,
    ISA_OPL_WAIT = 2'd3
  } isa_st_t;

  isa_st_t     isa_st_q;
  logic        isa_wr_q, isa_rd_pulse_q, isa_wr_pulse_q;
  logic [15:0] isa_base_port_q;
  logic [31:0] isa_wdata_q, isa_rdata_acc_q;
  logic [1:0]  isa_lane_q, isa_max_lane_q;
  logic        isa_ack_q;
  logic [31:0] isa_rdata_q;

  wire [15:0]  isa_port  = isa_base_port_q + {14'd0, isa_lane_q};
  wire [7:0]   isa_wbyte = isa_wdata_q[8*isa_lane_q +: 8];

  // Legacy ISA Chip Selects (exact non-overlapping decode!)
  wire dma_slave_cs  = (isa_port[15:4] == 12'h000);                          // 0x000-0x00F
  wire pic_master_cs = (isa_port[15:1] == 15'h0010);                         // 0x020-0x021
  wire pit_cs        = (isa_port[15:2] == 14'h0010) || (isa_port == 16'h0061); // 0x040-0x043, 0x061
  wire ps2_io_cs     = (isa_port == 16'h0060) || (isa_port == 16'h0064);     // 0x060, 0x064 (NOT 0x61!)
  wire rtc_cs        = (isa_port[15:1] == 15'h0038);                         // 0x070-0x071
  assign rtc_cpu_busy = rtc_cs && (isa_wr_pulse_q || isa_rd_pulse_q);
  wire dma_page_cs   = (isa_port[15:4] == 12'h008);                          // 0x080-0x08F
  wire ps2_ctl_cs    = (isa_port[15:4] == 12'h009);                          // 0x090-0x09F (esp. 0x092)
  wire pic_slave_cs  = (isa_port[15:1] == 15'h0050);                         // 0x0A0-0x0A1
  wire dma_master_cs = (isa_port[15:5] == 11'h006);                          // 0x0C0-0x0DF
  wire sb_cs         = (isa_port[15:4] == 12'h022);                          // 0x220-0x22F
  wire fm_cs         = (isa_port[15:2] == 14'h00E2);                         // 0x388-0x38B
  wire opl_rd_cs     = fm_cs || (sb_cs && (isa_port[2:1] == 2'b00 || isa_port[3:1] == 3'b001));
  wire fdc_cs        = (isa_port == 16'h03F2) || (isa_port == 16'h03F4) ||
                       (isa_port == 16'h03F5) || (isa_port == 16'h03F7);     // 0x3F2,3F4,3F5,3F7 (0x3F6=IDE!)
  wire com1_cs       = (isa_port[15:3] == 13'h007F);                         // 0x3F8-0x3FF
  wire elcr_cs       = (isa_port[15:1] == 15'h0268);                         // 0x4D0-0x4D1
  wire bochs_dbg_cs  = (isa_port == 16'h00E9) || (isa_port == 16'h0402);     // Bochs debug console

  logic [7:0] pic_rdata, pit_rdata, rtc_rdata, dma_rdata, ps2_rdata, sound_rdata, fdc_rdata;
  logic [7:0] elcr0_q, elcr1_q;
  logic [7:0] com1_ier_q, com1_lcr_q, com1_mcr_q, com1_scr_q, com1_dll_q, com1_dlm_q;

  logic [7:0] com1_rdata_c;
  always_comb begin
    case (isa_port[2:0])
      3'd0: com1_rdata_c = com1_lcr_q[7] ? com1_dll_q : 8'h00;
      3'd1: com1_rdata_c = com1_lcr_q[7] ? com1_dlm_q : com1_ier_q;
      3'd2: com1_rdata_c = 8'h01; // No IRQ pending
      3'd3: com1_rdata_c = com1_lcr_q;
      3'd4: com1_rdata_c = com1_mcr_q;
      3'd5: com1_rdata_c = 8'h60; // THR empty & Transmitter empty
      3'd6: com1_rdata_c = 8'h30; // CTS + DSR
      3'd7: com1_rdata_c = com1_scr_q;
    endcase
  end

  logic [7:0] isa_mux_byte;
  always_comb begin
    if (pic_master_cs || pic_slave_cs)                   isa_mux_byte = pic_rdata;
    else if (pit_cs)                                     isa_mux_byte = pit_rdata;
    else if (rtc_cs)                                     isa_mux_byte = rtc_rdata;
    else if (dma_master_cs || dma_slave_cs || dma_page_cs) isa_mux_byte = dma_rdata;
    else if (ps2_io_cs || ps2_ctl_cs)                    isa_mux_byte = ps2_rdata;
    else if (sb_cs || fm_cs)                             isa_mux_byte = sound_rdata;
    else if (fdc_cs)                                     isa_mux_byte = fdc_rdata;
    else if (com1_cs)                                    isa_mux_byte = com1_rdata_c;
    else if (elcr_cs)                                    isa_mux_byte = isa_port[0] ? elcr1_q : elcr0_q;
    else if (bochs_dbg_cs)                               isa_mux_byte = 8'hE9;
    else                                                 isa_mux_byte = 8'hFF;
  end

  always_ff @(posedge clk) begin
    isa_ack_q      <= 1'b0;
    isa_rd_pulse_q <= 1'b0;
    isa_wr_pulse_q <= 1'b0;
    dbg_char_we    <= 1'b0;
    dbg_post_we    <= 1'b0;

    if (rst) begin
      isa_st_q        <= ISA_IDLE;
      isa_wr_q        <= 1'b0;
      isa_base_port_q <= 16'd0;
      isa_wdata_q     <= 32'd0;
      isa_rdata_acc_q <= 32'hFFFF_FFFF;
      isa_lane_q      <= 2'd0;
      isa_max_lane_q  <= 2'd0;
      isa_rdata_q     <= 32'hFFFF_FFFF;
      elcr0_q         <= 8'h00;
      elcr1_q         <= 8'h00;
      com1_ier_q      <= 8'h00;
      com1_lcr_q      <= 8'h03;
      com1_mcr_q      <= 8'h00;
      com1_scr_q      <= 8'h00;
      com1_dll_q      <= 8'h01;
      com1_dlm_q      <= 8'h00;
      dbg_char_data   <= 8'h00;
      dbg_post_code   <= 8'h00;
    end else begin
      // Local COM1 / ELCR / Bochs Debug / POST 0x80 write capture on isa_wr_pulse_q
      if (isa_wr_pulse_q) begin
        if (isa_port == 16'h0080) begin
          dbg_post_code <= isa_wbyte;
          dbg_post_we   <= 1'b1;
        end
        if (bochs_dbg_cs || (com1_cs && (isa_port[2:0] == 3'd0) && !com1_lcr_q[7])) begin
          dbg_char_data <= isa_wbyte;
          dbg_char_we   <= 1'b1;
        end
        if (elcr_cs) begin
          if (isa_port[0]) elcr1_q <= isa_wbyte;
          else             elcr0_q <= isa_wbyte;
        end
        if (com1_cs) begin
          case (isa_port[2:0])
            3'd0: if (com1_lcr_q[7]) com1_dll_q <= isa_wbyte;
            3'd1: if (com1_lcr_q[7]) com1_dlm_q <= isa_wbyte; else com1_ier_q <= isa_wbyte;
            3'd3: com1_lcr_q <= isa_wbyte;
            3'd4: com1_mcr_q <= isa_wbyte;
            3'd7: com1_scr_q <= isa_wbyte;
            default: ;
          endcase
        end
      end

      case (isa_st_q)
        ISA_IDLE: begin
          if (io_is_isa && !isa_ack_q) begin
            isa_wr_q        <= cpu_io_wr;
            isa_base_port_q <= cpu_io_port;
            isa_wdata_q     <= cpu_io_wdata;
            isa_rdata_acc_q <= 32'hFFFF_FFFF;
            isa_lane_q      <= 2'd0;
            isa_max_lane_q  <= (cpu_io_width == 2'd0) ? 2'd0 :
                               (cpu_io_width == 2'd1) ? 2'd1 : 2'd3;
            isa_rd_pulse_q  <= cpu_io_rd;
            isa_wr_pulse_q  <= cpu_io_wr;
            isa_st_q        <= ISA_STROBE;
          end
        end

        ISA_STROBE: begin
          // isa_rd_pulse_q / isa_wr_pulse_q is HIGH during this cycle!
          // Chipset peripherals register their read data at the end of this cycle.
          // OPL3 host_if pipelines address_p1 (1 cyc) before sound.v registers readdata (+1 cyc).
          isa_st_q <= (!isa_wr_q && opl_rd_cs) ? ISA_OPL_WAIT : ISA_WAIT;
        end

        ISA_OPL_WAIT: begin
          // Extra 1-cycle settle so sound.v latches OPL3 dout after host_if.address_p1 updates.
          isa_st_q <= ISA_WAIT;
        end

        ISA_WAIT: begin
          // Registered peripheral read data is now valid!
          logic [31:0] next_acc;
          next_acc = isa_rdata_acc_q;
          next_acc[8*isa_lane_q +: 8] = isa_mux_byte;
          isa_rdata_acc_q <= next_acc;
          if (isa_lane_q == isa_max_lane_q) begin
            isa_rdata_q <= isa_wr_q ? 32'd0 : next_acc;
            isa_ack_q   <= 1'b1;
            isa_st_q    <= ISA_IDLE;
          end else begin
            isa_lane_q     <= isa_lane_q + 2'd1;
            isa_rd_pulse_q <= !isa_wr_q;
            isa_wr_pulse_q <=  isa_wr_q;
            isa_st_q       <= ISA_STROBE;
          end
        end

        default: isa_st_q <= ISA_IDLE;
      endcase
    end
  end

  assign cpu_io_ack   = io_is_ide ? ide_ack   :
                        io_is_s3  ? (s3_sel_io && s3_ack_w) :
                                    isa_ack_q;
  assign cpu_io_rdata = io_is_ide ? ide_rdata :
                        io_is_s3  ? s3_rdata_w :
                                    isa_rdata_q;
  assign dbg_io_v     = cpu_io_req && cpu_io_ack;
  assign dbg_io_wr    = cpu_io_wr;
  assign dbg_io_port  = cpu_io_port;
  assign dbg_io_data  = cpu_io_wr ? cpu_io_wdata : cpu_io_rdata;

  // ==========================================================================
  // 6. PC Chipset: Dual 8259 PIC, 8254 PIT, MC146818 RTC, 8237 DMA
  // ==========================================================================
  logic irq_0, irq_1, irq_5, irq_6, irq_7, irq_8, irq_10, irq_12;
  wire [15:0] pic_irq_bus = {
    1'b0,     // IRQ15 (Secondary IDE - unused)
    irq_14,   // IRQ14 (Primary ATA/IDE)
    1'b0,     // IRQ13 (x87 FPU internal)
    irq_12,   // IRQ12 (PS/2 Mouse)
    s3_irq_w, // IRQ11 (PCI INTA / S3)
    irq_10,   // IRQ10 (SB16 alt)
    1'b0,     // IRQ9
    irq_8,    // IRQ8  (RTC)
    irq_7,    // IRQ7  (SB16 alt)
    irq_6,    // IRQ6  (82077AA Floppy Controller)
    irq_5,    // IRQ5  (Sound Blaster 16)
    1'b0,     // IRQ4  (COM1)
    1'b0,     // IRQ3
    1'b0,     // IRQ2  (Cascade internal in pic.v)
    irq_1,    // IRQ1  (PS/2 Keyboard)
    irq_0     // IRQ0  (8254 PIT Timer)
  };

  pc_floppy u_fdc (
    .clk          (clk),
    .rst          (rst),
    .io_address   (isa_port[2:0]),
    .io_read      (isa_rd_pulse_q & fdc_cs),
    .io_write     (isa_wr_pulse_q & fdc_cs),
    .io_writedata (isa_wbyte),
    .io_readdata  (fdc_rdata),
    .irq6         (irq_6)
  );

  pic u_pic (
    .clk              (clk),
    .rst_n            (!rst),
    .io_address       (isa_port[0]),
    .io_read          (isa_rd_pulse_q),
    .io_readdata      (pic_rdata),
    .io_write         (isa_wr_pulse_q),
    .io_writedata     (isa_wbyte),
    .io_master_cs     (pic_master_cs),
    .io_slave_cs      (pic_slave_cs),
    .interrupt_input  (pic_irq_bus),
    .interrupt_do     (pic_intr_do),
    .interrupt_vector (pic_intr_vec),
    .interrupt_done   (cpu_inta)
  );

  logic speaker_out;
  pit u_pit (
    .clk          (clk),
    .rst_n        (!rst),
    .irq          (irq_0),
    .io_address   ({isa_port[5], isa_port[1:0]}),
    .io_read      (isa_rd_pulse_q & pit_cs),
    .io_readdata  (pit_rdata),
    .io_write     (isa_wr_pulse_q & pit_cs),
    .io_writedata (isa_wbyte),
    .speaker_out  (speaker_out),
    .clock_rate   (CLOCK_RATE_HZ)
  );

  rtc #(
    .FPU_PRESENT (1'b1)
  ) u_rtc (
    .clk            (clk),
    .rst_n          (!rst),
    .irq            (irq_8),
    .io_address     (isa_port[0]),
    .io_read        (isa_rd_pulse_q & rtc_cs),
    .io_readdata    (rtc_rdata),
    .io_write       (isa_wr_pulse_q & rtc_cs),
    .io_writedata   (isa_wbyte),
    .bootcfg        (6'b00_00_10),  // Boot Hard Disk C: first!
    .ram_size       (2'd3),         // 128 MiB RAM
    .mgmt_address   (cmos_init_addr),
    .mgmt_write     (cmos_init_we),
    .mgmt_writedata (cmos_init_data),
    .clock_rate     (CLOCK_RATE_HZ)
  );

  // ---- 8237 Dual DMA <-> u_cpu Coherent DMA Snoop Port ----
  logic [23:0] dma_m_addr;
  logic        dma_m_16bit, dma_m_read, dma_m_write;
  logic [15:0] dma_m_wdata, dma_m_rdata_q;
  logic        dma_m_rvalid_q, dma_m_busy_q, dma_m_is_rd_q, dma_m_is16_q;
  logic [1:0]  dma_m_off_q;

  wire dma_m_waitreq = dma_m_busy_q;

  always_ff @(posedge clk) begin
    dma_m_rvalid_q <= 1'b0;
    if (rst) begin
      dma_m_busy_q  <= 1'b0;
      dma_m_is_rd_q <= 1'b0;
      dma_m_is16_q  <= 1'b0;
      dma_m_off_q   <= 2'd0;
      dma_m_rdata_q <= 16'd0;
      cpu_dma_req   <= 1'b0;
      cpu_dma_wr    <= 1'b0;
      cpu_dma_addr  <= 32'd0;
      cpu_dma_wdata <= 32'd0;
      cpu_dma_be    <= 4'd0;
    end else if (!dma_m_busy_q) begin
      if (dma_m_read || dma_m_write) begin
        dma_m_busy_q  <= 1'b1;
        dma_m_is_rd_q <= dma_m_read;
        dma_m_is16_q  <= dma_m_16bit;
        dma_m_off_q   <= dma_m_addr[1:0];
        cpu_dma_req   <= 1'b1;
        cpu_dma_wr    <= dma_m_write;
        cpu_dma_addr  <= {8'd0, dma_m_addr[23:2], 2'b00};
        cpu_dma_be    <= dma_m_16bit ? (dma_m_addr[1] ? 4'b1100 : 4'b0011)
                                     : (4'b0001 << dma_m_addr[1:0]);
        cpu_dma_wdata <= dma_m_16bit ? (dma_m_addr[1] ? {dma_m_wdata, 16'd0} : {16'd0, dma_m_wdata})
                                     : ({24'd0, dma_m_wdata[7:0]} << {dma_m_addr[1:0], 3'b000});
      end
    end else if (cpu_dma_ack) begin
      cpu_dma_req  <= 1'b0;
      dma_m_busy_q <= 1'b0;
      if (dma_m_is_rd_q) begin
        logic [31:0] shifted;
        shifted        = cpu_dma_rdata >> {dma_m_off_q, 3'b000};
        dma_m_rdata_q  <= dma_m_is16_q ? shifted[15:0] : {8'd0, shifted[7:0]};
        dma_m_rvalid_q <= 1'b1;
      end
    end
  end

  logic        dma_sb_req8, dma_sb_req16, dma_sb_ack8, dma_sb_ack16;
  logic [7:0]  dma_sb_rd8;
  logic [15:0] dma_sb_rd16, dma_sb_wd;

  dma u_dma (
    .clk               (clk),
    .rst_n             (!rst),
    .io_address        (isa_port[4:0]),
    .io_read           (isa_rd_pulse_q),
    .io_readdata       (dma_rdata),
    .io_write          (isa_wr_pulse_q),
    .io_writedata      (isa_wbyte),
    .io_master_cs      (dma_master_cs),
    .io_slave_cs       (dma_slave_cs),
    .io_page_cs        (dma_page_cs),
    .mem_address       (dma_m_addr),
    .mem_16bit         (dma_m_16bit),
    .mem_waitrequest   (dma_m_waitreq),
    .mem_read          (dma_m_read),
    .mem_readdatavalid (dma_m_rvalid_q),
    .mem_readdata      (dma_m_rdata_q),
    .mem_write         (dma_m_write),
    .mem_writedata     (dma_m_wdata),
    .dma_0_req         (1'b0), .dma_0_ack(), .dma_0_tc(), .dma_0_readdata(), .dma_0_writedata(8'd0),
    .dma_1_req         (dma_sb_req8),
    .dma_1_ack         (dma_sb_ack8),
    .dma_1_tc          (),
    .dma_1_readdata    (dma_sb_rd8),
    .dma_1_writedata   (dma_sb_wd[7:0]),
    .dma_2_req         (1'b0), .dma_2_ack(), .dma_2_tc(), .dma_2_readdata(), .dma_2_writedata(8'd0),
    .dma_3_req         (1'b0), .dma_3_ack(), .dma_3_tc(), .dma_3_readdata(), .dma_3_writedata(8'd0),
    .dma_5_req         (dma_sb_req16),
    .dma_5_ack         (dma_sb_ack16),
    .dma_5_tc          (),
    .dma_5_readdata    (dma_sb_rd16),
    .dma_5_writedata   (dma_sb_wd),
    .dma_6_req         (1'b0), .dma_6_ack(), .dma_6_tc(), .dma_6_readdata(), .dma_6_writedata(16'd0),
    .dma_7_req         (1'b0), .dma_7_ack(), .dma_7_tc(), .dma_7_readdata(), .dma_7_writedata(16'd0)
  );

  // ==========================================================================
  // 7. IBM 8042 PS/2 Controller + Virtual Keyboard/Mouse Auto-Responder
  //    + Open-Drain Wired-AND Dual-Mux with Physical ATK-KU5 J16 PS/2 Pins
  // ==========================================================================
  // PS/2 serial clock (~12.5 kHz @ any CLOCK_RATE_HZ; half-period = CLOCK_RATE_HZ / 25000)
  localparam logic [13:0] PS2_HALF_DIV = 14'((CLOCK_RATE_HZ / 28'd25000) - 28'd1);
  logic [13:0] ps2_div_q;
  logic        ps2_ser_clk_q;
  always_ff @(posedge clk) begin
    if (rst) begin
      ps2_div_q     <= 14'd0;
      ps2_ser_clk_q <= 1'b0;
    end else if (ps2_div_q == PS2_HALF_DIV) begin
      ps2_div_q     <= 14'd0;
      ps2_ser_clk_q <= ~ps2_ser_clk_q;
    end else begin
      ps2_div_q <= ps2_div_q + 14'd1;
    end
  end

  // Virtual Keyboard & Mouse Protocol Responder (handles BIOS & Win98 init!)
  logic [8:0] kbd_host_cmd, mouse_host_cmd;
  logic       kbd_host_cmd_rd, mouse_host_cmd_rd;
  logic       kbd_dev_tx_empty, mouse_dev_tx_empty;
  logic       kbd_dev_we, mouse_dev_we;
  logic [7:0] kbd_dev_wdata, mouse_dev_wdata;

  // Keyboard reply queue (up to 3 bytes: e.g. FA AB 83)
  logic [1:0] kbd_rep_cnt_q;
  logic [7:0] kbd_rep_b0_q, kbd_rep_b1_q, kbd_rep_b2_q;
  logic       kbd_expect_param_q;

  always_ff @(posedge clk) begin
    kbd_host_cmd_rd <= 1'b0;
    if (!ps2_rst_n) begin
      kbd_rep_cnt_q      <= 2'd0;
      kbd_rep_b0_q       <= 8'd0;
      kbd_rep_b1_q       <= 8'd0;
      kbd_rep_b2_q       <= 8'd0;
      kbd_expect_param_q <= 1'b0;
    end else if (kbd_host_cmd[8] && !kbd_host_cmd_rd && !phys_ps2_kbd_present) begin
      kbd_host_cmd_rd <= 1'b1;
      if (kbd_expect_param_q) begin
        kbd_expect_param_q <= 1'b0;
        kbd_rep_b0_q       <= 8'hFA;
        kbd_rep_cnt_q      <= 2'd1;
      end else begin
        case (kbd_host_cmd[7:0])
          8'hFF: begin // Reset -> ACK + BAT OK
            kbd_rep_b0_q  <= 8'hFA; kbd_rep_b1_q <= 8'hAA;
            kbd_rep_cnt_q <= 2'd2;
          end
          8'hF2: begin // Identify -> ACK + MF2 AT Keyboard (AB 83)
            kbd_rep_b0_q  <= 8'hFA; kbd_rep_b1_q <= 8'hAB; kbd_rep_b2_q <= 8'h83;
            kbd_rep_cnt_q <= 2'd3;
          end
          8'hEE: begin // Echo -> EE
            kbd_rep_b0_q  <= 8'hEE;
            kbd_rep_cnt_q <= 2'd1;
          end
          8'hED, 8'hF0, 8'hF3: begin // Param commands (LEDs, Scancode Set, Typematic)
            kbd_expect_param_q <= 1'b1;
            kbd_rep_b0_q       <= 8'hFA;
            kbd_rep_cnt_q      <= 2'd1;
          end
          default: begin // F4 Enable, F5 Disable, F6 Defaults, etc. -> ACK
            kbd_rep_b0_q  <= 8'hFA;
            kbd_rep_cnt_q <= 2'd1;
          end
        endcase
      end
    end else if (kbd_rep_cnt_q != 2'd0 && !kbd_host_cmd[8]) begin
      // Push 1 reply byte per cycle into z86_ps2_device FIFO
      kbd_rep_b0_q  <= kbd_rep_b1_q;
      kbd_rep_b1_q  <= kbd_rep_b2_q;
      kbd_rep_cnt_q <= kbd_rep_cnt_q - 2'd1;
    end
  end

  assign kbd_dev_we    = (kbd_rep_cnt_q != 2'd0 && !kbd_host_cmd[8]) ? 1'b1 :
                         (!phys_ps2_kbd_present && kbd_inj_we);
  assign kbd_dev_wdata = (kbd_rep_cnt_q != 2'd0 && !kbd_host_cmd[8]) ? kbd_rep_b0_q : kbd_inj_data;
  assign kbd_inj_ready = !phys_ps2_kbd_present && (kbd_rep_cnt_q == 2'd0) && !kbd_host_cmd[8];

  // Mouse reply queue (up to 4 bytes: e.g. FA 20 02 64 for Status 0xE9)
  logic [2:0] mse_rep_cnt_q;
  logic [7:0] mse_rep_b0_q, mse_rep_b1_q, mse_rep_b2_q, mse_rep_b3_q;
  logic       mse_expect_param_q;
  logic [7:0] mse_last_cmd_q, mse_res_q, mse_rate_q;
  logic       mse_enabled_q;

  always_ff @(posedge clk) begin
    mouse_host_cmd_rd <= 1'b0;
    if (!ps2_rst_n) begin
      mse_rep_cnt_q      <= 3'd0;
      mse_rep_b0_q       <= 8'd0;
      mse_rep_b1_q       <= 8'd0;
      mse_rep_b2_q       <= 8'd0;
      mse_rep_b3_q       <= 8'd0;
      mse_expect_param_q <= 1'b0;
      mse_last_cmd_q     <= 8'd0;
      mse_res_q          <= 8'h02;
      mse_rate_q         <= 8'd100;
      mse_enabled_q      <= 1'b0;
    end else if (mouse_host_cmd[8] && !mouse_host_cmd_rd && !phys_ps2_mouse_present) begin
      mouse_host_cmd_rd <= 1'b1;
      if (mse_expect_param_q) begin
        mse_expect_param_q <= 1'b0;
        if (mse_last_cmd_q == 8'hE8) mse_res_q  <= mouse_host_cmd[7:0];
        if (mse_last_cmd_q == 8'hF3) mse_rate_q <= mouse_host_cmd[7:0];
        mse_rep_b0_q       <= 8'hFA;
        mse_rep_cnt_q      <= 3'd1;
      end else begin
        mse_last_cmd_q <= mouse_host_cmd[7:0];
        case (mouse_host_cmd[7:0])
          8'hFF: begin // Reset -> ACK + BAT AA + Mouse ID 00
            mse_enabled_q <= 1'b0;
            mse_res_q     <= 8'h02;
            mse_rate_q    <= 8'd100;
            mse_rep_b0_q  <= 8'hFA; mse_rep_b1_q <= 8'hAA; mse_rep_b2_q <= 8'h00;
            mse_rep_cnt_q <= 3'd3;
          end
          8'hF2: begin // Get Device ID -> ACK + 00 (standard 3-byte PS/2 mouse)
            mse_rep_b0_q  <= 8'hFA; mse_rep_b1_q <= 8'h00;
            mse_rep_cnt_q <= 3'd2;
          end
          8'hE9: begin // Status Request -> ACK + status + res + rate
            mse_rep_b0_q  <= 8'hFA;
            mse_rep_b1_q  <= {2'b00, mse_enabled_q, 5'b00000};
            mse_rep_b2_q  <= mse_res_q;
            mse_rep_b3_q  <= mse_rate_q;
            mse_rep_cnt_q <= 3'd4;
          end
          8'hEB: begin // Read Data -> ACK + zero movement packet
            mse_rep_b0_q  <= 8'hFA; mse_rep_b1_q <= 8'h08;
            mse_rep_b2_q  <= 8'h00; mse_rep_b3_q <= 8'h00;
            mse_rep_cnt_q <= 3'd4;
          end
          8'hF4: begin // Enable Data Reporting
            mse_enabled_q <= 1'b1;
            mse_rep_b0_q  <= 8'hFA;
            mse_rep_cnt_q <= 3'd1;
          end
          8'hF5: begin // Disable Data Reporting
            mse_enabled_q <= 1'b0;
            mse_rep_b0_q  <= 8'hFA;
            mse_rep_cnt_q <= 3'd1;
          end
          8'hE8, 8'hF3: begin // Set Resolution / Set Sample Rate (takes 1 param byte)
            mse_expect_param_q <= 1'b1;
            mse_rep_b0_q       <= 8'hFA;
            mse_rep_cnt_q      <= 3'd1;
          end
          default: begin
            mse_rep_b0_q  <= 8'hFA;
            mse_rep_cnt_q <= 3'd1;
          end
        endcase
      end
    end else if (mse_rep_cnt_q != 3'd0 && !mouse_host_cmd[8]) begin
      mse_rep_b0_q  <= mse_rep_b1_q;
      mse_rep_b1_q  <= mse_rep_b2_q;
      mse_rep_b2_q  <= mse_rep_b3_q;
      mse_rep_cnt_q <= mse_rep_cnt_q - 3'd1;
    end
  end

  assign mouse_dev_we    = (mse_rep_cnt_q != 3'd0 && !mouse_host_cmd[8]) ? 1'b1 :
                           (!phys_ps2_mouse_present && mouse_inj_we);
  assign mouse_dev_wdata = (mse_rep_cnt_q != 3'd0 && !mouse_host_cmd[8]) ? mse_rep_b0_q : mouse_inj_data;
  assign mouse_inj_ready = !phys_ps2_mouse_present && (mse_rep_cnt_q == 3'd0) && !mouse_host_cmd[8];

  logic virt_kbclk_out, virt_kbdat_out, virt_mouseclk_out, virt_mousedat_out;
  logic ps2_kbclk_host, ps2_kbdat_host, ps2_mouseclk_host, ps2_mousedat_host;

  z86_ps2_device #(.PS2_FIFO_BITS(6)) u_ps2_kbd_dev (
    .clk_sys     (clk),
    .reset       (!ps2_rst_n),
    .wdata       (kbd_dev_wdata),
    .we          (kbd_dev_we),
    .ps2_clk     (ps2_ser_clk_q),
    .ps2_clk_out (virt_kbclk_out),
    .ps2_dat_out (virt_kbdat_out),
    .tx_empty    (kbd_dev_tx_empty),
    .ps2_clk_in  (ps2_kbclk_host),
    .ps2_dat_in  (ps2_kbdat_host),
    .rdata       (kbd_host_cmd),
    .rd          (kbd_host_cmd_rd)
  );

  z86_ps2_device #(.PS2_FIFO_BITS(6)) u_ps2_mouse_dev (
    .clk_sys     (clk),
    .reset       (!ps2_rst_n),
    .wdata       (mouse_dev_wdata),
    .we          (mouse_dev_we),
    .ps2_clk     (ps2_ser_clk_q),
    .ps2_clk_out (virt_mouseclk_out),
    .ps2_dat_out (virt_mousedat_out),
    .tx_empty    (mouse_dev_tx_empty),
    .ps2_clk_in  (ps2_mouseclk_host),
    .ps2_dat_in  (ps2_mousedat_host),
    .rdata       (mouse_host_cmd),
    .rd          (mouse_host_cmd_rd)
  );

  // Open-drain wired-AND between virtual HID device & physical J16 PS/2 pins
  wire ps2_kbclk_bus    = (phys_ps2_kbd_present   ? 1'b1 : virt_kbclk_out)    & phys_ps2_kbclk_in;
  wire ps2_kbdat_bus    = (phys_ps2_kbd_present   ? 1'b1 : virt_kbdat_out)    & phys_ps2_kbdat_in;
  wire ps2_mouseclk_bus = (phys_ps2_mouse_present ? 1'b1 : virt_mouseclk_out) & phys_ps2_mouseclk_in;
  wire ps2_mousedat_bus = (phys_ps2_mouse_present ? 1'b1 : virt_mousedat_out) & phys_ps2_mousedat_in;

  assign phys_ps2_kbclk_oe_n    = ps2_kbclk_host;
  assign phys_ps2_kbdat_oe_n    = ps2_kbdat_host;
  assign phys_ps2_mouseclk_oe_n = ps2_mouseclk_host;
  assign phys_ps2_mousedat_oe_n = ps2_mousedat_host;

  ps2 u_ps2 (
    .clk               (clk),
    .rst_n             (ps2_rst_n),
    .irq_keyb          (irq_1),
    .irq_mouse         (irq_12),
    .io_address        (isa_port[3:0]),
    .io_read           (isa_rd_pulse_q),
    .io_readdata       (ps2_rdata),
    .io_write          (isa_wr_pulse_q),
    .io_writedata      (isa_wbyte),
    .io_cs             (ps2_io_cs),
    .ctl_cs            (ps2_ctl_cs),
    .output_a20_enable (),
    .output_reset_n    (ps2_output_reset_n),
    .a20_enable        (ps2_a20_enable),
    .ps2_kbclk         (ps2_kbclk_bus),
    .ps2_kbdat         (ps2_kbdat_bus),
    .ps2_kbclk_out     (ps2_kbclk_host),
    .ps2_kbdat_out     (ps2_kbdat_host),
    .ps2_mouseclk      (ps2_mouseclk_bus),
    .ps2_mousedat      (ps2_mousedat_bus),
    .ps2_mouseclk_out  (ps2_mouseclk_host),
    .ps2_mousedat_out  (ps2_mousedat_host)
  );

  // ==========================================================================
  // 8. Sound Blaster 16 + OPL3 FM Synth + 24-bit 48 kHz Stereo Mixer
  // ==========================================================================
  logic signed [15:0] sample_sb_l, sample_sb_r, sample_opl_l, sample_opl_r;
  logic [4:0]  vol_master_l, vol_master_r, vol_voice_l, vol_voice_r, vol_midi_l, vol_midi_r;
  logic [1:0]  vol_spk;

  sound #(
    .ENABLE_CMS (1'b0)
  ) u_sound (
    .clk           (clk),
    .clk_audio     (clk_audio),
    .rst_n         (!rst),
    .irq_5         (irq_5),
    .irq_7         (irq_7),
    .irq_10        (irq_10),
    .address       (isa_port[3:0]),
    .read          (isa_rd_pulse_q),
    .readdata      (sound_rdata),
    .write         (isa_wr_pulse_q),
    .writedata     (isa_wbyte),
    .sb_cs         (sb_cs),
    .fm_cs         (fm_cs),
    .fm_mode       (1'b1), // OPL3 enabled
    .cms_en        (1'b0),
    .sbp           (),
    .vol_master_l  (vol_master_l),
    .vol_master_r  (vol_master_r),
    .vol_voice_l   (vol_voice_l),
    .vol_voice_r   (vol_voice_r),
    .vol_midi_l    (vol_midi_l),
    .vol_midi_r    (vol_midi_r),
    .vol_cd_l      (), .vol_cd_r(),
    .vol_line_l    (), .vol_line_r(),
    .vol_spk       (vol_spk),
    .vol_en        (),
    .dma_req8      (dma_sb_req8),
    .dma_req16     (dma_sb_req16),
    .dma_ack       (dma_sb_ack8 | dma_sb_ack16),
    .dma_readdata  (dma_sb_req16 ? dma_sb_rd16 : {8'd0, dma_sb_rd8}),
    .dma_writedata (dma_sb_wd),
    .sample_cms_l  (), .sample_cms_r(),
    .sample_sb_l   (sample_sb_l),
    .sample_sb_r   (sample_sb_r),
    .sample_opl_l  (sample_opl_l),
    .sample_opl_r  (sample_opl_r),
    .clock_rate    (CLOCK_RATE_HZ)
  );

  pc_audio_mixer u_mixer (
    .clk          (clk),
    .rst          (rst),
    .clock_rate   (CLOCK_RATE_HZ),
    .sample_sb_l  (sample_sb_l),
    .sample_sb_r  (sample_sb_r),
    .sample_opl_l (sample_opl_l),
    .sample_opl_r (sample_opl_r),
    .speaker_out  (speaker_out),
    .vol_master_l (vol_master_l),
    .vol_master_r (vol_master_r),
    .vol_voice_l  (vol_voice_l),
    .vol_voice_r  (vol_voice_r),
    .vol_midi_l   (vol_midi_l),
    .vol_midi_r   (vol_midi_r),
    .vol_spk      (vol_spk),
    .sample_valid (aud_sample_valid),
    .sample_l     (aud_sample_l),
    .sample_r     (aud_sample_r)
  );

`ifdef SIMULATION
  logic [19:0] sim_stall_cnt_q;
  always_ff @(posedge clk) begin
    if (cpu_rst || (dbg_ret_insn_v != 3'd0)) begin
      sim_stall_cnt_q <= 20'd0;
    end else begin
      if (sim_stall_cnt_q == 20'd490_000) begin
        $display("[WATCHDOG] sys(st=%0d op=%0d hlt=%0d busy=%0d mem_req=%0d mem_ack=%0d io_rd=%0d io_wr=%0d)",
                 u_cpu.u_sys.st_q, u_cpu.u_sys.op_q, u_cpu.u_sys.hlt_sleep_q,
                 u_cpu.sys_unit_busy, u_cpu.sys_mem_req, u_cpu.sys_mem_ack,
                 cpu_io_rd, cpu_io_wr);
        $display("[WATCHDOG] be(sys_act=%0d sys_req=%0d smc=%0d rob_cnt=%0d sq_empty=%0d sys_q=%0d sys_wbp=%0d h0_done=%0d intr_rdy=%0d mv=%0d aux=%0d) top(sm_st=%0d dma_g=%0d l1d_b=%0d)",
                 u_cpu.u_be.sys_u_active_q, u_cpu.u_be.sys_u_req_v_q, u_cpu.u_be.smc_st,
                 u_cpu.u_be.rob_cnt, u_cpu.sq_empty, u_cpu.u_be.sys_q.valid,
                 u_cpu.u_be.sys_wb_pending_q, u_cpu.u_be.rob_h0_done, u_cpu.sys_intr_ready,
                 u_cpu.u_be.mem_viol_pend_q, u_cpu.u_be.aux_cnt,
                 u_cpu.sm_st_q, u_cpu.dma_grant_q, u_cpu.l1d_busy);
        $display("[WATCHDOG] fe(fb_cnt=%0d uq_cnt=%0d l1i_req=%0d l1i_hit=%0d l1i_mb=%0d l1i_a=0x%08x)",
                 u_cpu.dbg_fb_cnt, u_cpu.dbg_uq_cnt,
                 u_cpu.l1i_f1_req, u_cpu.l1i_f2_hit, u_cpu.l1i_miss_busy, u_cpu.l1i_f1_addr);
        $display("[WATCHDOG] l1i_l2=%0d l1d_l2=%0d mem_req=%0d mem_ack=%0d ram_req=%0d ram_ack=%0d",
                 u_cpu.l1i_l2_req, u_cpu.l1d_l2_req, u_cpu.mem_req, u_cpu.mem_ack, ram_req, ram_ack);
        $display("[WATCHDOG] pic_mas(irr=%02x isr=%02x imr=%02x do=%0d vec=%02x) pic_sla(irr=%02x isr=%02x imr=%02x) irq0=%0d",
                 u_pic.pic_mas.irr, u_pic.pic_mas.isr, u_pic.pic_mas.imr, pic_intr_do, pic_intr_vec,
                 u_pic.pic_sla.irr, u_pic.pic_sla.isr, u_pic.pic_sla.imr, irq_0);
        $display("[WATCHDOG] cs_sel=0x%04x cs_base=0x%08x cs_lim=0x%05x cs_fl=0x%04x",
                 u_cpu.arch_seg_sel[1], u_cpu.arch_seg_base[1],
                 u_cpu.arch_seg_lim[1], u_cpu.arch_seg_flags[1]);
        $display("[WATCHDOG] lsu(lq_h=%0d lq_t=%0d sq_h=%0d sq_t=%0d mb=%0d s1v=%0d mmio_b=%0d mmio_rh=%0d/%0d lq0:v=%0d ar=%0d dn=%0d mw=%0d dz=%0d mm=%0d rob=%0d a=0x%08x)",
                 u_cpu.u_lsu.lq_head, u_cpu.u_lsu.lq_tail, u_cpu.u_lsu.sq_head, u_cpu.u_lsu.sq_tail,
                 u_cpu.u_lsu.mb_active, u_cpu.u_lsu.s1_valid, u_cpu.u_lsu.mmio_ld_busy_q,
                 u_cpu.mmio_rob_head_v, u_cpu.mmio_rob_head,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].valid,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].addr_ready,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].done,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].must_wait,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].dep_zero,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].is_mmio,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].rob_idx,
                 u_cpu.u_lsu.lq[u_cpu.u_lsu.lq_head[3:0]].addr);
        $display("[WATCHDOG] rob_h0(idx=%0d v=%0d dn=%0d exc=%0d last=%0d mid=%0d iat=%0d prs1=%0d/%0d(r=%0d sr=%0d) prs2=%0d/%0d(r=%0d sr=%0d) scan:ok=%0d uv=%0d ui=%0d ex=%0d)",
                 u_cpu.u_be.rob_head[5:0], u_cpu.u_be.rob_h0_valid, u_cpu.u_be.rob_h0_done,
                 u_cpu.u_be.rob_h0_exc, u_cpu.u_be.rob_h0.is_last_uop,
                 u_cpu.u_be.mid_insn_q, u_cpu.u_be.in_atomic_ret_q,
                 u_cpu.u_be.rob_h0.prs1_en, u_cpu.u_be.rob_h0.prs1,
                 u_cpu.u_be.int_ready[u_cpu.u_be.rob_h0.prs1], u_cpu.u_be.int_spec_ready[u_cpu.u_be.rob_h0.prs1],
                 u_cpu.u_be.rob_h0.prs2_en, u_cpu.u_be.rob_h0.prs2,
                 u_cpu.u_be.int_ready[u_cpu.u_be.rob_h0.prs2], u_cpu.u_be.int_spec_ready[u_cpu.u_be.rob_h0.prs2],
                 u_cpu.u_be.scan_ok_q, u_cpu.u_be.scan_undone_v_q, u_cpu.u_be.scan_undone_idx_q, u_cpu.u_be.scan_exc_q);
        for (int iq_i = 0; iq_i < 8; iq_i++) begin
          if (u_cpu.u_be.iq_ld[iq_i].valid)
            $display("[WATCHDOG] iq_ld[%0d]: rob=%0d r1=%0d r2=%0d p1=%0d p2=%0d sp=%0d%0d g2=%0d%0d",
                     iq_i, u_cpu.u_be.iq_ld[iq_i].u.rob_idx, u_cpu.u_be.iq_ld[iq_i].rdy1, u_cpu.u_be.iq_ld[iq_i].rdy2,
                     u_cpu.u_be.iq_ld[iq_i].u.prs1, u_cpu.u_be.iq_ld[iq_i].u.prs2,
                     u_cpu.u_be.iq_ld[iq_i].spec1, u_cpu.u_be.iq_ld[iq_i].spec2,
                     u_cpu.u_be.iq_ld[iq_i].g2_1, u_cpu.u_be.iq_ld[iq_i].g2_2);
        end
        for (int rj = 0; rj < 4; rj++) begin
          automatic logic [5:0] ri = u_cpu.u_be.rob_head[5:0] + 6'(rj);
          $display("[WATCHDOG] rob[%0d]: v=%0d dn=%0d exc=%0d last=%0d sys=%0d",
                   ri, u_cpu.u_be.rob_valid_v[ri], u_cpu.u_be.rob_done_v[ri],
                   u_cpu.u_be.rob_exc_v[ri], u_cpu.u_be.rob_last_v[ri], u_cpu.u_be.rob_sys_v[ri]);
        end
      end
      if (sim_stall_cnt_q < 20'd500_000)
        sim_stall_cnt_q <= sim_stall_cnt_q + 20'd1;
    end
  end
`endif
endmodule
