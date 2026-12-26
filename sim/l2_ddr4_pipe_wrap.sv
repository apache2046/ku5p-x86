// ============================================================================
// l2_ddr4_pipe_wrap.sv — Coupled L2 + ROM/RAM Router + Async DDR4 Bridge UT
// Exercises real-silicon v6.2 pipelined memory path (2-in-flight DDR4 reads,
// stream prefetch, L1D HUM hints, BIOS/VBIOS ROM interleaving, dirty evictions)
// under asynchronous soc_clk <-> 250 MHz MIG ui_clk.
// ============================================================================
module l2_ddr4_pipe_wrap (
  input  logic         soc_clk,
  input  logic         soc_rst,
  input  logic         ui_clk,
  input  logic         ui_rst,
  input  logic         init_calib_complete,
  input  logic         ram_pipe_en,

  // L2 CPU-side ports
  input  logic         d_req,
  input  logic         d_wr,
  input  logic [31:5]  d_addr,
  input  logic [255:0] d_wdata,
  output logic         d_ack,
  output logic [255:0] d_rdata,
  input  logic         hum_pf_valid,
  input  logic [31:5]  hum_pf_addr,
  input  logic         i_req,
  input  logic [31:5]  i_addr,
  output logic         i_ack,
  output logic [255:0] i_rdata,

  // MIG UI ports
  output logic [28:0]  app_addr,
  output logic [2:0]   app_cmd,
  output logic         app_en,
  output logic [255:0] app_wdf_data,
  output logic         app_wdf_end,
  output logic [31:0]  app_wdf_mask,
  output logic         app_wdf_wren,
  input  logic [255:0] app_rd_data,
  input  logic         app_rd_data_valid,
  input  logic         app_rdy,
  input  logic         app_wdf_rdy
);
  logic         cpu_mem_req, cpu_mem_wr, cpu_mem_ack, cpu_mem_cmd_ack, cpu_mem_rd_valid;
  logic [31:5]  cpu_mem_addr;
  logic [255:0] cpu_mem_wdata, cpu_mem_rdata;

  logic [31:0]  unused_l2_hits, unused_l2_misses;
  logic         unused_l2_pmu, unused_d_pf_miss, unused_d_ack_may;
  l2_uram_cache u_l2 (
    .clk             (soc_clk),
    .rst             (soc_rst),
    .d_req           (d_req),
    .d_wr            (d_wr),
    .d_is_pf         (1'b0),
    .d_addr          (d_addr),
    .d_wdata         (d_wdata),
    .d_ack           (d_ack),
    .d_ack_may       (unused_d_ack_may),
    .d_pf_miss       (unused_d_pf_miss),
    .d_rdata         (d_rdata),
    .hum_pf_valid    (hum_pf_valid),
    .hum_pf_addr     (hum_pf_addr),
    .i_req           (i_req),
    .i_addr          (i_addr),
    .i_ack           (i_ack),
    .i_rdata         (i_rdata),
    .mem_req         (cpu_mem_req),
    .mem_wr          (cpu_mem_wr),
    .mem_addr        (cpu_mem_addr),
    .mem_wdata       (cpu_mem_wdata),
    .mem_ack         (cpu_mem_ack),
    .mem_rdata       (cpu_mem_rdata),
    .mem_pipe_en     (ram_pipe_en),
    .mem_cmd_ack     (cpu_mem_cmd_ack),
    .mem_rd_valid    (cpu_mem_rd_valid),
    .cnt_l2_hits     (unused_l2_hits),
    .cnt_l2_misses   (unused_l2_misses),
    .pmu_l2_miss_cyc (unused_l2_pmu)
  );

  // Exact replica of pc_soc_top.sv ROM/RAM arbiter
  wire line_is_bios  = (cpu_mem_addr[31:16] == 16'h000F);
  wire line_is_vbios = (cpu_mem_addr[31:16] == 16'h000C);
  wire line_is_ram   = (cpu_mem_addr[31:27] == 5'd0) && !line_is_bios && !line_is_vbios;

  logic [255:0] bios_rom_q, vbios_rom_q;
  logic         rom_ack_q, rom_sel_bios_q, rom_sel_vbios_q;
  logic [2:0]   ddr_rd_out_q;
  logic         rom_rd_pend_q;

  logic         ram_req, ram_wr, ram_ack, ram_cmd_ack, ram_rd_valid;
  logic [21:0]  ram_addr;
  logic [255:0] ram_wdata, ram_rdata;

  wire rom_wr_accept = cpu_mem_req && !line_is_ram && cpu_mem_wr;
  wire rom_rd_accept = cpu_mem_req && !line_is_ram && !cpu_mem_wr &&
                       (ddr_rd_out_q == 3'd0) && !rom_rd_pend_q;
  wire ram_rd_accept = ram_pipe_en && ram_req && !ram_wr && ram_cmd_ack;

  always_ff @(posedge soc_clk) begin
    bios_rom_q  <= {8{32'hB105_0000 | {21'd0, cpu_mem_addr[15:5]}}};
    vbios_rom_q <= {8{32'h5300_0000 | {21'd0, cpu_mem_addr[15:5]}}};
  end

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      rom_ack_q       <= 1'b0;
      rom_sel_bios_q  <= 1'b0;
      rom_sel_vbios_q <= 1'b0;
      ddr_rd_out_q    <= 3'd0;
      rom_rd_pend_q   <= 1'b0;
    end else begin
      rom_ack_q     <= cpu_mem_req && !line_is_ram && !rom_ack_q;
      rom_rd_pend_q <= ram_pipe_en && rom_rd_accept;
      if (!ram_pipe_en || rom_rd_accept) begin
        rom_sel_bios_q  <= line_is_bios;
        rom_sel_vbios_q <= line_is_vbios;
      end
      ddr_rd_out_q <= ddr_rd_out_q + {2'd0, ram_rd_accept} - {2'd0, (ram_pipe_en && ram_rd_valid)};
    end
  end

  wire [255:0] rom_rdata_w = rom_sel_bios_q  ? bios_rom_q :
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

  // (the video client and the disk store are not used here)
  logic         v_rst, vw_ready, vq_ready, vd_valid, k_ready, kd_valid;
  logic [255:0] vd_data, kd_data;
  ku5p_ddr4_bridge u_bridge (
    /* verilator lint_off PINCONNECTEMPTY */
    .g_valid(1'b0), .g_wr(1'b0), .g_addr(26'd0), .g_data(256'd0), .g_be(32'd0), .g_ready(), .gd_valid(), .gd_data(),   // (no Voodoo)
    /* verilator lint_on PINCONNECTEMPTY */
    .v_rst               (v_rst),
    .vw_ready            (vw_ready),
    .vq_ready            (vq_ready),
    .vd_valid            (vd_valid),
    .vd_data             (vd_data),
    .k_ready             (k_ready),
    .kd_valid            (kd_valid),
    .kd_data             (kd_data),
    .soc_clk             (soc_clk),
    .soc_rst             (soc_rst),
    .ram_req             (ram_req),
    .ram_wr              (ram_wr),
    .ram_line_addr       (ram_addr),
    .ram_wdata           (ram_wdata),
    .ram_pipe_en         (ram_pipe_en),
    .ram_ack             (ram_ack),
    .ram_cmd_ack         (ram_cmd_ack),
    .ram_rd_valid        (ram_rd_valid),
    .ram_rdata           (ram_rdata),
    .ui_clk              (ui_clk),
    .ui_rst              (ui_rst),
    .init_calib_complete (init_calib_complete),
    .app_addr            (app_addr),
    .app_cmd             (app_cmd),
    .app_en              (app_en),
    .app_wdf_data        (app_wdf_data),
    .app_wdf_end         (app_wdf_end),
    .app_wdf_mask        (app_wdf_mask),
    .app_wdf_wren        (app_wdf_wren),
    .app_rd_data         (app_rd_data),
    .app_rd_data_valid   (app_rd_data_valid),
    .app_rdy             (app_rdy),
    .app_wdf_rdy         (app_wdf_rdy)
  );
endmodule
