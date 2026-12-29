// ============================================================================
// ku5p_ddr4_bridge.sv — all users of the DDR4: from lines of 32 bytes to the user interface of the controller (one burst of 8 = 256 bits)
//
// First client: the memory of the PC (128 MB), in its own clock:
//   - writes (`wf`), read requests (`rf_req`) and read data (`rf_resp`) go through asynchronous FIFOs of 4 entries with Gray-coded pointers:
//     a write is accepted in one clock, up to 4 reads are under way
//   - `ram_pipe_en = 1` (the board): `ram_cmd_ack` when a command is in its FIFO, `ram_rd_valid` with the data, in order.
//     `ram_pipe_en = 0`: one read at a time, `ram_ack` when a write is accepted or the data are there
//   - a read waits for an earlier write to the same line, and a write for an earlier read
//   - the write data go to the controller before the command (PG150); a reset of the PC in the middle of an operation is allowed
// Second client: the video side (vid_mem_port) with lines above the 128 MB of the PC. Reads of both take turns, writes
//   follow when no read waits; the controller returns data in order, `own` remembers whose they are.
// Third client: the disk store (ku5_store), whole lines anywhere in the 2 GB. It is served when no request of the PC or the video side waits, or first of all after 63 clocks
//   of waiting (always before the Voodoo); it goes on while the PC is in reset (sectors the guest has written are still on their way to the host then).
// Fourth client: the Voodoo, see its ports.
// ============================================================================
module ku5p_ddr4_bridge (
  // ---- SoC Clock Domain (pc_soc_top) ----
  input  logic         soc_clk,
  input  logic         soc_rst,
  input  logic         ram_req,
  input  logic         ram_wr,
  input  logic [21:0]  ram_line_addr, // 4M lines
  input  logic [255:0] ram_wdata,
  input  logic         ram_pipe_en,   // 1 = the pipelined interface
  output logic         ram_ack,       // write accepted, or read data (ram_pipe_en = 0)
  output logic         ram_cmd_ack,   // command accepted, one clock
  output logic         ram_rd_valid,  // ram_rdata is valid, one clock
  output logic [255:0] ram_rdata,

  // ---- DDR4 MIG Native UI Clock Domain (ui_clk) ----
  input  logic         ui_clk,
  input  logic         ui_rst,        // c0_ddr4_ui_clk_sync_rst (active-high)
  input  logic         init_calib_complete,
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
  input  logic         app_wdf_rdy,

  // ---- Video client (ui_clk; unused: leave open) ----
  output logic         v_rst,           // the client's FIFOs start again with the SoC
  input  logic         vw_valid = 1'b0, // writes: held until vw_ready (the command is in the controller)
  input  logic [19:0]  vw_addr  = 20'd0,
  input  logic [255:0] vw_data  = 256'd0,
  input  logic [31:0]  vw_be    = 32'd0,
  output logic         vw_ready,
  input  logic         vq_valid = 1'b0, // reads
  input  logic [19:0]  vq_addr  = 20'd0,
  output logic         vq_ready,
  output logic         vd_valid,        // their data, in order
  output logic [255:0] vd_data,

  // ---- Disk store (ui_clk; unused: leave open) ----
  input  logic         k_valid = 1'b0,  // a line to write or to read: held until k_ready
  input  logic         k_wr    = 1'b0,
  input  logic [25:0]  k_addr  = 26'd0,
  input  logic [255:0] k_data  = 256'd0,
  output logic         k_ready,
  output logic         kd_valid,        // data of its reads, in order
  output logic [255:0] kd_data,

  // ---- Voodoo (ui_clk; unused: leave open): lines behind the reads of the PC and of the display, but before all their writes; after 15 clocks of waiting before the reads, too, behind the disk store only; goes on in reset ----
  input  logic         g_valid = 1'b0,
  input  logic         g_wr    = 1'b0,
  input  logic [25:0]  g_addr  = 26'd0,
  input  logic [255:0] g_data  = 256'd0,
  input  logic [31:0]  g_be    = 32'd0,
  output logic         g_ready,
  output logic         gd_valid,
  output logic [255:0] gd_data
);
  function automatic logic [2:0] bin2gray(input logic [2:0] b);
    return b ^ (b >> 1);
  endfunction

  function automatic logic [2:0] gray2bin(input logic [2:0] g);
    return {g[2], g[2] ^ g[1], g[2] ^ g[1] ^ g[0]};
  endfunction

  // ---- 1. Writes, 4 entries (soc_clk -> ui_clk) ----
  logic [21:0]  wf_addr [0:3];
  logic [255:0] wf_data [0:3];

  logic [2:0]   wf_wptr_soc, wf_wptr_gray_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_rptr_g_s1_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_rptr_g_s2_soc;

  logic [2:0]   wf_rptr_ui, wf_rptr_gray_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_wptr_g_s1_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_wptr_g_s2_ui;

  wire [2:0] wf_rptr_bin_soc = gray2bin(wf_rptr_g_s2_soc);
  wire [2:0] wf_cnt_soc      = wf_wptr_soc - wf_rptr_bin_soc;
  wire       wf_full_soc     = (wf_wptr_gray_soc == {~wf_rptr_g_s2_soc[2:1], wf_rptr_g_s2_soc[0]});
  wire       wf_empty_ui     = (wf_rptr_gray_ui == wf_wptr_g_s2_ui);

  // ---- 2. Read requests, 4 entries (soc_clk -> ui_clk) ----
  logic [21:0]  rf_req_addr [0:3];

  logic [2:0]   rf_req_wptr_soc, rf_req_wptr_gray_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_req_rptr_g_s1_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_req_rptr_g_s2_soc;

  logic [2:0]   rf_req_rptr_ui, rf_req_rptr_gray_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_req_wptr_g_s1_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_req_wptr_g_s2_ui;

  wire [2:0] rf_req_rptr_bin_soc = gray2bin(rf_req_rptr_g_s2_soc);
  wire [2:0] rf_req_cnt_soc      = rf_req_wptr_soc - rf_req_rptr_bin_soc;
  wire       rf_req_full_soc     = (rf_req_wptr_gray_soc == {~rf_req_rptr_g_s2_soc[2:1], rf_req_rptr_g_s2_soc[0]});
  wire       rf_req_empty_ui     = (rf_req_rptr_gray_ui == rf_req_wptr_g_s2_ui);

  // ---- 3. Read data, 4 entries (ui_clk -> soc_clk) ----
  logic [255:0] rf_resp_data [0:3];

  logic [2:0]   rf_resp_wptr_ui, rf_resp_wptr_gray_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_resp_rptr_g_s1_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_resp_rptr_g_s2_ui;

  logic [2:0]   rf_resp_rptr_soc, rf_resp_rptr_gray_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_resp_wptr_g_s1_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rf_resp_wptr_g_s2_soc;

  wire [2:0] rf_resp_rptr_bin_ui = gray2bin(rf_resp_rptr_g_s2_ui);
  wire [2:0] rf_resp_cnt_ui      = rf_resp_wptr_ui - rf_resp_rptr_bin_ui;
  wire       rf_resp_empty_soc   = (rf_resp_rptr_gray_soc == rf_resp_wptr_g_s2_soc);

  // ---- Request that has to wait; addresses that are still under way ----
  logic         pend_v_q, pend_wr_q;
  logic [21:0]  pend_addr_q;
  logic [255:0] pend_wdata_q;
  logic         legacy_rd_busy_q;

  wire [21:0] chk_addr = pend_v_q ? pend_addr_q : ram_line_addr;
  logic raw_haz_soc, war_haz_soc;
  always_comb begin
    raw_haz_soc = 1'b0;
    war_haz_soc = 1'b0;
    for (int i = 0; i < 4; i++) begin
      logic [2:0] wage, rage;
      wage = {1'b0, i[1:0]} - {1'b0, wf_rptr_bin_soc[1:0]};
      if ((wage[1:0] < wf_cnt_soc[1:0] || wf_cnt_soc[2]) && (wf_addr[i] == chk_addr))
        raw_haz_soc = 1'b1;
      rage = {1'b0, i[1:0]} - {1'b0, rf_req_rptr_bin_soc[1:0]};
      if ((rage[1:0] < rf_req_cnt_soc[1:0] || rf_req_cnt_soc[2]) && (rf_req_addr[i] == chk_addr))
        war_haz_soc = 1'b1;
    end
  end

  wire can_push_wr = !wf_full_soc && !war_haz_soc;
  wire can_push_rd = !rf_req_full_soc && !raw_haz_soc && (ram_pipe_en || !legacy_rd_busy_q);

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      wf_wptr_soc           <= 3'd0;
      wf_wptr_gray_soc      <= 3'd0;
      wf_rptr_g_s1_soc      <= 3'd0;
      wf_rptr_g_s2_soc      <= 3'd0;
      rf_req_wptr_soc       <= 3'd0;
      rf_req_wptr_gray_soc  <= 3'd0;
      rf_req_rptr_g_s1_soc  <= 3'd0;
      rf_req_rptr_g_s2_soc  <= 3'd0;
      rf_resp_rptr_soc      <= 3'd0;
      rf_resp_rptr_gray_soc <= 3'd0;
      rf_resp_wptr_g_s1_soc <= 3'd0;
      rf_resp_wptr_g_s2_soc <= 3'd0;
      pend_v_q              <= 1'b0;
      pend_wr_q             <= 1'b0;
      pend_addr_q           <= 22'd0;
      pend_wdata_q          <= '0;
      legacy_rd_busy_q      <= 1'b0;
      ram_ack               <= 1'b0;
      ram_cmd_ack           <= 1'b0;
      ram_rd_valid          <= 1'b0;
      ram_rdata             <= '0;
    end else begin
      wf_rptr_g_s1_soc      <= wf_rptr_gray_ui;
      wf_rptr_g_s2_soc      <= wf_rptr_g_s1_soc;
      rf_req_rptr_g_s1_soc  <= rf_req_rptr_gray_ui;
      rf_req_rptr_g_s2_soc  <= rf_req_rptr_g_s1_soc;
      rf_resp_wptr_g_s1_soc <= rf_resp_wptr_gray_ui;
      rf_resp_wptr_g_s2_soc <= rf_resp_wptr_g_s1_soc;

      ram_ack      <= 1'b0;
      ram_cmd_ack  <= 1'b0;
      ram_rd_valid <= 1'b0;

      // 1. Data that have come back
      if (!rf_resp_empty_soc) begin
        logic [2:0] nrp;
        nrp = rf_resp_rptr_soc + 3'd1;
        ram_rdata             <= rf_resp_data[rf_resp_rptr_soc[1:0]];
        rf_resp_rptr_soc      <= nrp;
        rf_resp_rptr_gray_soc <= bin2gray(nrp);
        ram_rd_valid          <= 1'b1;
        legacy_rd_busy_q      <= 1'b0;
        if (!ram_pipe_en) ram_ack <= 1'b1;
      end

      // The data go into the next free place whenever there is one, without waiting for the comparison of the addresses (that way was too long).
      // The same for the addresses and for the pending request: a free place takes whatever is there, only the pointers and pend_v_q wait for the
      // hazard compare. (The compare looks at places between the pointers only, the other clock's side reads behind them only.)
      if (!wf_full_soc) begin
        wf_data[wf_wptr_soc[1:0]] <= pend_v_q ? pend_wdata_q : ram_wdata;
        wf_addr[wf_wptr_soc[1:0]] <= chk_addr;
      end
      if (!rf_req_full_soc) rf_req_addr[rf_req_wptr_soc[1:0]] <= chk_addr;
      if (!pend_v_q) begin
        pend_addr_q  <= ram_line_addr;
        pend_wdata_q <= ram_wdata;
      end

      // 2. Accept new Read or write (a pulse of one clock, or held)
      if (pend_v_q) begin
        if (pend_wr_q) begin
          if (can_push_wr) begin
            logic [2:0] nw;
            nw = wf_wptr_soc + 3'd1;
            wf_wptr_soc               <= nw;
            wf_wptr_gray_soc          <= bin2gray(nw);
            pend_v_q                  <= 1'b0;
            ram_cmd_ack               <= 1'b1;
            ram_ack                   <= 1'b1;
          end
        end else begin
          if (can_push_rd) begin
            logic [2:0] nrq;
            nrq = rf_req_wptr_soc + 3'd1;
            rf_req_wptr_soc                   <= nrq;
            rf_req_wptr_gray_soc              <= bin2gray(nrq);
            pend_v_q                          <= 1'b0;
            ram_cmd_ack                       <= 1'b1;
            if (!ram_pipe_en) legacy_rd_busy_q <= 1'b1;
          end
        end
      end else if (ram_req && !ram_cmd_ack && (ram_pipe_en || (!ram_ack && !legacy_rd_busy_q))) begin
        if (ram_wr) begin
          if (can_push_wr) begin
            logic [2:0] nw;
            nw = wf_wptr_soc + 3'd1;
            wf_wptr_soc               <= nw;
            wf_wptr_gray_soc          <= bin2gray(nw);
            ram_cmd_ack               <= 1'b1;
            ram_ack                   <= 1'b1;
          end else begin
            pend_v_q     <= 1'b1;
            pend_wr_q    <= 1'b1;
          end
        end else begin
          if (can_push_rd) begin
            logic [2:0] nrq;
            nrq = rf_req_wptr_soc + 3'd1;
            rf_req_wptr_soc                   <= nrq;
            rf_req_wptr_gray_soc              <= bin2gray(nrq);
            ram_cmd_ack                       <= 1'b1;
            if (!ram_pipe_en) legacy_rd_busy_q <= 1'b1;
          end else begin
            pend_v_q    <= 1'b1;
            pend_wr_q   <= 1'b0;
          end
        end
      end
    end
  end

  // ---- ui_clk (250 MHz): one command after the other, reads before writes ----
  (* ASYNC_REG = "TRUE" *) logic [1:0] soc_rst_ui_sync;
  typedef enum logic [3:0] {
    UI_IDLE   = 4'd0,
    UI_WR_WDF = 4'd1,
    UI_WR_CMD = 4'd2,
    UI_RD_CMD = 4'd3,
    UI_VW_WDF = 4'd5,
    UI_VW_CMD = 4'd6,
    UI_VR_CMD = 4'd7,
    UI_KW_WDF = 4'd8,
    UI_KW_CMD = 4'd9,
    UI_KR_CMD = 4'd10,
    UI_GW_WDF = 4'd11,
    UI_GW_CMD = 4'd12,
    UI_GR_CMD = 4'd13
  } ui_state_t;

  ui_state_t    ui_state;
  logic [2:0]   rd_inflight_ui; // reads of the PC in the controller whose data are still wanted
  // Reads in the controller, oldest first: whose they are, and whether the SoC was reset since (their data is dropped then)
  logic [31:0]  own_vid, own_k, own_g, own_dead;
  logic [3:0]   g_age_q;
  logic [4:0]   own_wp, own_rp;
  logic [4:0]   own_cnt;                 // = own_wp - own_rp
  logic         own_room;                // = own_cnt < 28; both from flip-flops, worked out a clock ahead: who is late must see a free place in the same clock as everybody else
  wire          own_put  = app_rdy && ((ui_state == UI_RD_CMD) || (ui_state == UI_VR_CMD) || (ui_state == UI_KR_CMD) || (ui_state == UI_GR_CMD));
  wire  [4:0]   own_cnt_n  = own_cnt + {4'd0, own_put} - {4'd0, app_rd_data_valid};
  wire          own_room_n = (own_cnt_n < 5'd28);
  logic         turn_rd, turn_wr;       // the video side is next when both wait
  logic [31:0]  ui_cur_mask_q;
  logic         wr_aborted_ui;
  logic [25:0]  ui_cur_addr_q;           // line in the 2 GB
  logic [5:0]   k_age_q;                 // how long the disk store has been waiting
  logic [9:0]   w_age_q;                 // how long the writes of the PC and of the video side have been waiting: reads and the Voodoo go before them, but not for ever:
  logic         w_late;                  // after 1,024 clocks it is their turn (every change between reads and writes costs the memory some ten clocks: with 64 the Voodoo lost up to 16 % of its pictures),
  logic [1:0]   w_n_q;                   // four of them
  // Who has waited too long goes before the reads: the store, the Voodoo, the writes. A memory that is slow for a while makes all three late all the time, so they take turns,
  // and behind each of them a read that can go goes first: whatever the memory does, everybody is served within a few commands
  // (late is only who can go now: with 28 reads on their way a read of the store must not hold back a write of the Voodoo)
  logic         k_late, g_late;
  logic [1:0]   late_q;                  // who went last: 0 the writes, 1 the store, 2 the Voodoo
  logic         r_turn, r_ok_q;          // the next one is a read; there is one that can go (a clock old)
  logic [255:0] ui_cur_wdata_q;

  // At most 4 reads of the PC, in the controller or in rf_resp, so that rf_resp cannot overflow
  wire [3:0] rd_total_out_ui = {1'b0, rd_inflight_ui} + {1'b0, rf_resp_cnt_ui};
  wire       rd_slot_avail   = (rd_total_out_ui < 4'd4) && own_room;
  wire       sel_k = k_late && ((late_q == 2'd0) || ((late_q == 2'd1) ? !(g_late || w_late) : !w_late));
  wire       sel_g = g_late && ((late_q == 2'd1) || ((late_q == 2'd2) ? !(w_late || k_late) : !k_late));
  wire       sel_w = w_late && ((late_q == 2'd2) || ((late_q == 2'd0) ? !(k_late || g_late) : !g_late));
  wire       r_first = r_turn && r_ok_q;

  always_ff @(posedge ui_clk) begin
    if (ui_rst) begin
      soc_rst_ui_sync      <= 2'b11;
      wf_wptr_g_s1_ui      <= 3'd0;
      wf_wptr_g_s2_ui      <= 3'd0;
      wf_rptr_ui           <= 3'd0;
      wf_rptr_gray_ui      <= 3'd0;
      rf_req_wptr_g_s1_ui  <= 3'd0;
      rf_req_wptr_g_s2_ui  <= 3'd0;
      rf_req_rptr_ui       <= 3'd0;
      rf_req_rptr_gray_ui  <= 3'd0;
      rf_resp_rptr_g_s1_ui <= 3'd0;
      rf_resp_rptr_g_s2_ui <= 3'd0;
      rf_resp_wptr_ui      <= 3'd0;
      rf_resp_wptr_gray_ui <= 3'd0;
      rd_inflight_ui       <= 3'd0;
      own_vid <= '0; own_k <= '0; own_g <= '0; g_age_q <= '0; own_dead <= '0; k_age_q <= '0; w_age_q <= '0; w_late <= 1'b0; w_n_q <= '0; k_late <= 1'b0; g_late <= 1'b0; late_q <= '0; r_turn <= 1'b0; r_ok_q <= 1'b0; own_wp <= '0; own_rp <= '0; own_cnt <= '0; own_room <= 1'b1; turn_rd <= 1'b0; turn_wr <= 1'b0; ui_cur_mask_q <= '0;
      wr_aborted_ui        <= 1'b0;
      ui_state             <= UI_IDLE;
      ui_cur_addr_q        <= 26'd0;
      ui_cur_wdata_q       <= '0;
    end else begin
      logic [2:0] next_inflight;
      logic       rd_cmd_fire, vr_cmd_fire, kr_cmd_fire, gr_cmd_fire, rd_ret_live;

      soc_rst_ui_sync <= {soc_rst_ui_sync[0], soc_rst};

      rd_cmd_fire  = (ui_state == UI_RD_CMD) && app_rdy;
      vr_cmd_fire  = (ui_state == UI_VR_CMD) && app_rdy;
      kr_cmd_fire  = (ui_state == UI_KR_CMD) && app_rdy;
      gr_cmd_fire  = (ui_state == UI_GR_CMD) && app_rdy;
      if (!g_valid || g_ready) begin g_age_q <= '0; g_late <= 1'b0; end
      else begin if (!(&g_age_q)) g_age_q <= g_age_q + 4'd1; g_late <= &g_age_q && (g_wr || own_room_n); end
      r_ok_q <= own_room_n && (vq_valid || (!rf_req_empty_ui && (rd_total_out_ui < 4'd4)));
      own_cnt  <= own_cnt_n;
      own_room <= own_room_n;
      rd_ret_live  = app_rd_data_valid && !own_vid[own_rp] && !own_k[own_rp] && !own_g[own_rp] && !own_dead[own_rp];
      if (!k_valid || k_ready) begin k_age_q <= '0; k_late <= 1'b0; end
      else begin if (!(&k_age_q)) k_age_q <= k_age_q + 6'd1; k_late <= &k_age_q && (k_wr || own_room_n); end
      if (!(vw_valid || !wf_empty_ui)) begin w_age_q <= '0; w_late <= 1'b0; w_n_q <= '0; end
      else if (((ui_state == UI_VW_CMD) || (ui_state == UI_WR_CMD)) && app_rdy) begin
        w_age_q <= '0;
        w_n_q   <= w_late ? w_n_q + 2'd1 : 2'd0;
        if (&w_n_q) w_late <= 1'b0;
      end else begin
        w_age_q <= w_age_q + 10'd1;
        if (&w_age_q) w_late <= 1'b1;
      end
      if (rd_cmd_fire || vr_cmd_fire || kr_cmd_fire || gr_cmd_fire) begin
        own_g[own_wp]    <= gr_cmd_fire;
        own_vid[own_wp]  <= vr_cmd_fire;
        own_k[own_wp]    <= kr_cmd_fire;
        own_dead[own_wp] <= wr_aborted_ui || soc_rst_ui_sync[1];
        own_wp           <= own_wp + 5'd1;
      end
      if (app_rd_data_valid) own_rp <= own_rp + 5'd1;

      next_inflight = rd_inflight_ui + {2'd0, (rd_cmd_fire && !wr_aborted_ui && !soc_rst_ui_sync[1])}
                                     - {2'd0, rd_ret_live};

      if (soc_rst_ui_sync[1]) begin
        // The PC is in reset: the data of its reads that are in the controller are dropped, and the FIFOs begin again.
        // A command that has begun is finished (PG150)
        wf_wptr_g_s1_ui      <= 3'd0;
        wf_wptr_g_s2_ui      <= 3'd0;
        rf_req_wptr_g_s1_ui  <= 3'd0;
        rf_req_wptr_g_s2_ui  <= 3'd0;
        rf_resp_rptr_g_s1_ui <= 3'd0;
        rf_resp_rptr_g_s2_ui <= 3'd0;
        wf_rptr_ui           <= 3'd0;
        wf_rptr_gray_ui      <= 3'd0;
        rf_req_rptr_ui       <= 3'd0;
        rf_req_rptr_gray_ui  <= 3'd0;
        rf_resp_wptr_ui      <= 3'd0;
        rf_resp_wptr_gray_ui <= 3'd0;
        own_dead             <= '1;
        rd_inflight_ui       <= 3'd0;
        if (ui_state != UI_IDLE) wr_aborted_ui <= 1'b1;
        else                     wr_aborted_ui <= 1'b0;
      end else begin
        wf_wptr_g_s1_ui      <= wf_wptr_gray_soc;
        wf_wptr_g_s2_ui      <= wf_wptr_g_s1_ui;
        rf_req_wptr_g_s1_ui  <= rf_req_wptr_gray_soc;
        rf_req_wptr_g_s2_ui  <= rf_req_wptr_g_s1_ui;
        rf_resp_rptr_g_s1_ui <= rf_resp_rptr_gray_soc;
        rf_resp_rptr_g_s2_ui <= rf_resp_rptr_g_s1_ui;
        rd_inflight_ui       <= next_inflight;

        // Data of the PC's reads, in order
        if (rd_ret_live) begin
          logic [2:0] nw_resp;
          nw_resp = rf_resp_wptr_ui + 3'd1;
          rf_resp_data[rf_resp_wptr_ui[1:0]] <= app_rd_data;
          rf_resp_wptr_ui                    <= nw_resp;
          rf_resp_wptr_gray_ui               <= bin2gray(nw_resp);
        end
      end

      // Commands: reads before writes, but not for more than 1,024 clocks when some wait
      case (ui_state)
        UI_IDLE: begin
          if (init_calib_complete && k_valid && (k_wr || own_room) &&
              ((sel_k && !r_first) || (!g_valid && (soc_rst_ui_sync[1] || !(vq_valid || vw_valid || !rf_req_empty_ui || !wf_empty_ui))))) begin
            late_q <= 2'd1; r_turn <= 1'b1;
            ui_cur_addr_q  <= k_addr;
            ui_cur_wdata_q <= k_data;
            ui_cur_mask_q  <= 32'd0;
            ui_state       <= k_wr ? UI_KW_WDF : UI_KR_CMD;
          end else if (init_calib_complete && g_valid && (g_wr || own_room) && (soc_rst_ui_sync[1] || (sel_g && !r_first) || (!sel_w && !(vq_valid || !rf_req_empty_ui)))) begin
            late_q <= 2'd2; r_turn <= 1'b1;
            ui_cur_addr_q  <= g_addr;
            ui_cur_wdata_q <= g_data;
            ui_cur_mask_q  <= ~g_be;
            ui_state       <= g_wr ? UI_GW_WDF : UI_GR_CMD;
          end else if (!soc_rst_ui_sync[1] && init_calib_complete) begin
            if ((!sel_w || r_first) && vq_valid && own_room && (turn_rd || rf_req_empty_ui || !rd_slot_avail)) begin
              r_turn        <= 1'b0;
              wr_aborted_ui <= 1'b0;
              turn_rd       <= 1'b0;
              ui_cur_addr_q <= {6'b000100, vq_addr};
              ui_state      <= UI_VR_CMD;
            end else if ((!sel_w || r_first) && !rf_req_empty_ui && rd_slot_avail) begin
              r_turn        <= 1'b0;
              wr_aborted_ui <= 1'b0;
              turn_rd       <= vq_valid;
              ui_cur_addr_q <= {4'd0, rf_req_addr[rf_req_rptr_ui[1:0]]};
              ui_state      <= UI_RD_CMD;
            end else if (vw_valid && (turn_wr || wf_empty_ui)) begin
              late_q <= 2'd0; r_turn <= 1'b1;
              wr_aborted_ui  <= 1'b0;
              turn_wr        <= 1'b0;
              ui_cur_addr_q  <= {6'b000100, vw_addr};
              ui_cur_wdata_q <= vw_data;
              ui_cur_mask_q  <= ~vw_be;
              ui_state       <= UI_VW_WDF;
            end else if (!wf_empty_ui) begin
              late_q <= 2'd0; r_turn <= 1'b1;
              wr_aborted_ui  <= 1'b0;
              turn_wr        <= vw_valid;
              ui_cur_mask_q  <= 32'd0;
              ui_cur_addr_q  <= {4'd0, wf_addr[wf_rptr_ui[1:0]]};
              ui_cur_wdata_q <= wf_data[wf_rptr_ui[1:0]];
              ui_state       <= UI_WR_WDF;
            end
          end
        end

        UI_WR_WDF: begin
          if (app_wdf_rdy)
            ui_state <= UI_WR_CMD;
        end

        UI_WR_CMD: begin
          if (app_rdy) begin
            if (!wr_aborted_ui && !soc_rst_ui_sync[1]) begin
              logic [2:0] nr;
              nr = wf_rptr_ui + 3'd1;
              wf_rptr_ui      <= nr;
              wf_rptr_gray_ui <= bin2gray(nr);
            end
            wr_aborted_ui <= 1'b0;
            ui_state      <= UI_IDLE;
          end
        end

        UI_RD_CMD: begin
          if (app_rdy) begin
            if (!wr_aborted_ui && !soc_rst_ui_sync[1]) begin
              logic [2:0] nr;
              nr = rf_req_rptr_ui + 3'd1;
              rf_req_rptr_ui      <= nr;
              rf_req_rptr_gray_ui <= bin2gray(nr);
            end
            wr_aborted_ui <= 1'b0;
            ui_state      <= UI_IDLE;
          end
        end

        UI_VW_WDF: if (app_wdf_rdy) ui_state <= UI_VW_CMD;
        UI_VW_CMD: if (app_rdy) begin wr_aborted_ui <= 1'b0; ui_state <= UI_IDLE; end
        UI_VR_CMD: if (app_rdy) begin wr_aborted_ui <= 1'b0; ui_state <= UI_IDLE; end
        UI_KW_WDF: if (app_wdf_rdy) ui_state <= UI_KW_CMD;
        UI_KW_CMD: if (app_rdy) begin wr_aborted_ui <= 1'b0; ui_state <= UI_IDLE; end
        UI_KR_CMD: if (app_rdy) begin wr_aborted_ui <= 1'b0; ui_state <= UI_IDLE; end
        UI_GW_WDF: if (app_wdf_rdy) ui_state <= UI_GW_CMD;
        UI_GW_CMD: if (app_rdy) begin wr_aborted_ui <= 1'b0; ui_state <= UI_IDLE; end
        UI_GR_CMD: if (app_rdy) begin wr_aborted_ui <= 1'b0; ui_state <= UI_IDLE; end

        default: ui_state <= UI_IDLE;
      endcase
    end
  end

  // the guest's 128 MiB at 0, the video side's 32 MiB (line numbers of 20 bits) right above them, with the Voodoo's 12 MiB from 132 MiB on among them; the disk store: 160 .. 224 MiB (sectors of a CD), 224 .. 232 MiB (log of the writes that the host does not have yet) and from 240 MiB on
  // (app_addr[28:0] counts 4 bytes: 8 for a line)
  wire ui_is_wr = (ui_state == UI_WR_CMD) || (ui_state == UI_VW_CMD) || (ui_state == UI_KW_CMD) || (ui_state == UI_GW_CMD);
  assign app_addr     = {ui_cur_addr_q, 3'b000};
  assign app_cmd      = ui_is_wr ? 3'b000 : 3'b001;
  assign app_en       = ui_is_wr || (ui_state == UI_RD_CMD) || (ui_state == UI_VR_CMD) || (ui_state == UI_KR_CMD) || (ui_state == UI_GR_CMD);
  assign app_wdf_data = ui_cur_wdata_q;
  assign app_wdf_mask = ui_cur_mask_q;
  assign app_wdf_wren = (ui_state == UI_WR_WDF) || (ui_state == UI_VW_WDF) || (ui_state == UI_KW_WDF) || (ui_state == UI_GW_WDF);
  assign app_wdf_end  = app_wdf_wren;

  wire v_live = !wr_aborted_ui && !soc_rst_ui_sync[1];
  assign v_rst    = ui_rst || soc_rst_ui_sync[1];
  assign vw_ready = (ui_state == UI_VW_CMD) && app_rdy && v_live;
  assign vq_ready = (ui_state == UI_VR_CMD) && app_rdy && v_live;
  assign vd_valid = app_rd_data_valid && own_vid[own_rp] && !own_dead[own_rp] && !v_rst;
  assign vd_data  = app_rd_data;
  assign k_ready  = ((ui_state == UI_KW_CMD) || (ui_state == UI_KR_CMD)) && app_rdy;
  assign kd_valid = app_rd_data_valid && own_k[own_rp];
  assign kd_data  = app_rd_data;
  assign g_ready  = ((ui_state == UI_GW_CMD) || (ui_state == UI_GR_CMD)) && app_rdy;
  assign gd_valid = app_rd_data_valid && own_g[own_rp];
  assign gd_data  = app_rd_data;
endmodule
