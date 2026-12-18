// ============================================================================
// mmu_tlb.sv — 100% PIPT 2-Level x86-32 Paging MMU + I-TLB + D-TLB + Coherent PTW
// Target: Xilinx Kintex UltraScale+ XCKU5P (ku5p-x86 Milestone M1.3)
// Features:
//   - 0-cycle flat bypass when !pg_en (!sys_mode || !CR0.PG) -> 0% overhead on flat workloads
//   - 1-entry registered Fetch uTLB (2-LUT fast path) + 16-entry fully-assoc I-TLB (1-cyc refill)
//   - Dual-port 32-entry fully-assoc D-TLB (parallel Load & Store translation in EXM)
//   - 2-entry Cross-Page companion latch (supports non-contiguous 4 KiB page crossings natively!)
//   - Coherent 2-level PTW through L1D (sees dirty OS PTE stores & writes A/D bits coherently!)
//   - CR4.PSE 4 MiB pages, CR0.WP supervisor write-protect, INVLPG, CR3/CR0/CR4 full flush
//   - Atomic permission checks before A/D writeback (0 PT writes on #PF, exact CR2 & error code)
// ============================================================================
module mmu_tlb #(
  parameter int ITLB_ENTRIES = 16,
  parameter int DTLB_ENTRIES = 16
) (
  input  logic        clk,
  input  logic        rst,

  // Architectural Control State
  input  logic        pg_en,          // sys_mode && cr0[31]
  input  logic        cr0_wp,         // cr0[16]
  input  logic [31:0] cr3,
  input  logic        cr4_pse,        // cr4[4]
  input  logic [1:0]  cpl,

  // TLB Flush / Invalidate Pulses
  input  logic        flush_all,      // init_we || CR3 write || CR0.PG/WP change || CR4.PSE change
  input  logic        invlpg_en,
  input  logic [31:0] invlpg_vaddr,

  // Port 1: Fetch Fast uTLB Lookup & Non-Speculative I-TLB Miss Walk
  input  logic [31:0] if_vaddr,
  output logic        if_utlb_hit,    // 1 -> if_paddr valid (0-cycle bypass when !pg_en)
  output logic [31:0] if_paddr,
  input  logic        if_miss_req,    // F1 wants to fetch if_vaddr and !if_utlb_hit
  input  logic        if_pipe_drained,// 1 -> all prior complete insns retired, ROB/SQ/L1D empty
  input  logic        if_abort,       // 1 -> redirect/d2_redirect cancels any in-flight CLI_IF walk
  output logic        if_pf_pulse,    // 1-cycle pulse: non-speculative Fetch #PF
  output logic [31:0] if_pf_cr2,
  output logic [15:0] if_pf_err,

  // Port 2 & 3: Dual-Port D-TLB Lookup (0-cycle combinational for EXM Load & Store)
  input  logic [31:0] d_ld_vaddr,
  input  logic        d_ld_cross,
  output logic        d_ld_ok,        // 1 -> d_ld_paddr (& d_ld_pfn1 if cross) ready!
  output logic [31:0] d_ld_paddr,
  output logic [19:0] d_ld_pfn1,

  input  logic [31:0] d_st_vaddr,
  input  logic        d_st_cross,
  output logic        d_st_ok,        // 1 -> d_st_paddr (& d_st_pfn1 if cross) ready (incl. D=1)!
  output logic [31:0] d_st_paddr,
  output logic [19:0] d_st_pfn1,

  // Port 4: ROB-Head Data Walk (from u_be when EXC_TLB_WALK reaches ROB head + sys_drain_rdy)
  input  logic        dw_req,         // 1-cycle launch pulse
  input  logic [31:0] dw_vaddr,
  input  logic        dw_is_wr,
  input  logic        dw_is_cross,
  output logic        dw_busy,
  output logic        dw_done,        // 1-cycle pulse (succeeded or faulted)
  output logic        dw_fault,       // 1 with dw_done -> #PF!
  output logic [31:0] dw_pf_cr2,
  output logic [15:0] dw_pf_err,

  // Port 5: sys_unit Linear Memory Translation (GDT/LDT/IDT/TSS/Stack/Data)
  input  logic        sys_tr_req,     // held high until sys_tr_ack or sys_tr_fault
  input  logic [31:0] sys_tr_vaddr,
  input  logic        sys_tr_wr,
  input  logic        sys_tr_user,    // 0 = supervisor (GDT/LDT/IDT/TSS/ring0 stack), 1 = user
  input  logic        sys_tr_no_alloc,// 1 = walk without evicting dtlb (protects INS [ES:EDI] across IOPB check!)
  output logic        sys_tr_ack,     // 1-cycle pulse: sys_tr_paddr valid
  output logic [31:0] sys_tr_paddr,
  output logic        sys_tr_fault,   // 1-cycle pulse: #PF
  output logic [31:0] sys_tr_pf_cr2,
  output logic [15:0] sys_tr_pf_err,

  // Coherent PTW Memory Port -> shared sys_l1d_bridge -> u_l1d
  output logic        ptw_mem_req,
  output logic        ptw_mem_wr,
  output logic [31:0] ptw_mem_addr,   // physical address!
  output logic [31:0] ptw_mem_wdata,
  input  logic        ptw_mem_ack,
  input  logic [31:0] ptw_mem_rdata,
  output logic        mmu_hold_l1d    // 1 while PTW owns L1D bridge
);

  typedef struct packed {
    logic        valid;
    logic        is_4m;
    logic [19:0] vpn;
    logic [19:0] pfn;
    logic        u;
    logic        rw;
    logic        d;
  } tlb_entry_t;

  // 1-entry registered Fetch uTLB + 16-entry I-TLB
  tlb_entry_t if_utlb_q;
  tlb_entry_t itlb [0:ITLB_ENTRIES-1];
  logic [$clog2(ITLB_ENTRIES)-1:0] itlb_rr_q;

  // 32-entry D-TLB + 2-entry Cross-Page Companion Latch
  tlb_entry_t dtlb [0:DTLB_ENTRIES-1];
  logic [$clog2(DTLB_ENTRIES)-1:0] dtlb_rr_q;

  typedef struct packed {
    logic        valid;
    logic [19:0] vpn0;
    logic [19:0] pfn1;
    logic        u1;
    logic        rw1;
    logic        d1;
  } cross_entry_t;

  cross_entry_t cross_q [0:1];
  logic         cross_rr_q;

  // Helper: VPN match supporting both 4 KiB and 4 MiB (PSE) entries
  function automatic logic tlb_match(input tlb_entry_t e, input logic [19:0] vpn);
    return e.valid && (e.is_4m ? (e.vpn[19:10] == vpn[19:10]) : (e.vpn == vpn));
  endfunction

  function automatic logic [19:0] tlb_pfn_eff(input tlb_entry_t e, input logic [19:0] vpn);
    return e.is_4m ? {e.pfn[19:10], vpn[9:0]} : e.pfn;
  endfunction

  wire is_cpl3 = (cpl == 2'd3);

  // --------------------------------------------------------------------------
  // 1. Fetch Fast uTLB (0-cycle) & Registered-VA 1-Hot I-TLB Lookup
  // --------------------------------------------------------------------------
  wire if_utlb_match_w = tlb_match(if_utlb_q, if_vaddr[31:12]) && (!is_cpl3 || if_utlb_q.u);
  assign if_utlb_hit   = !pg_en || if_utlb_match_w;
  assign if_paddr      = !pg_en ? if_vaddr : {tlb_pfn_eff(if_utlb_q, if_vaddr[31:12]), if_vaddr[11:0]};

  // Speculative 1-cycle registered I-TLB probe address (breaks u_bpu -> u_mmu CAM path!)
  logic        if_chk_v_q;
  logic [31:0] if_chk_va_q;
  logic [31:0] itlb_va_w;

  logic [ITLB_ENTRIES-1:0] itlb_m_vec;
  logic       itlb_hit_c;
  tlb_entry_t itlb_hit_e_c;
  always_comb begin
    itlb_m_vec   = '0;
    itlb_hit_e_c = '0;
    for (int i = 0; i < ITLB_ENTRIES; i++) begin
      itlb_m_vec[i] = tlb_match(itlb[i], itlb_va_w[31:12]) && (!is_cpl3 || itlb[i].u);
      if (itlb_m_vec[i]) itlb_hit_e_c |= itlb[i];
    end
    itlb_hit_c = |itlb_m_vec;
  end

  // --------------------------------------------------------------------------
  // 2. Dual-Port 16-Entry 1-Hot D-TLB Parallel Lookup (EXM Load & Store)
  //    (sys_unit lookup shares registered w_vaddr_q in PW_SYS_CHK -> breaks u_sys -> u_mmu!)
  // --------------------------------------------------------------------------
  logic [DTLB_ENTRIES-1:0] ld_ok_vec, st_ok_vec, sys_ok_vec;
  logic [19:0] ld_pfn_c, ld_pfn1_c;
  logic [19:0] st_pfn_c, st_pfn1_c;
  logic [19:0] sys_pfn_c;
  logic        ld_cross_ok_c, st_cross_ok_c;
  logic [31:0] w_vaddr_q;
  logic        w_wr_q;
  logic        w_user_q;

  always_comb begin
    ld_ok_vec     = '0; ld_pfn_c  = 20'd0; ld_cross_ok_c = 1'b0; ld_pfn1_c = 20'd0;
    st_ok_vec     = '0; st_pfn_c  = 20'd0; st_cross_ok_c = 1'b0; st_pfn1_c = 20'd0;
    sys_ok_vec    = '0; sys_pfn_c = 20'd0;

    for (int i = 0; i < DTLB_ENTRIES; i++) begin
      logic lm, sm, ym;
      lm = tlb_match(dtlb[i], d_ld_vaddr[31:12]) && (!is_cpl3 || dtlb[i].u);
      sm = tlb_match(dtlb[i], d_st_vaddr[31:12]) && (!is_cpl3 || dtlb[i].u) &&
           (dtlb[i].rw || (!is_cpl3 && !cr0_wp)) && dtlb[i].d;
      ym = tlb_match(dtlb[i], w_vaddr_q[31:12]) && (!w_user_q || dtlb[i].u) &&
           (!w_wr_q || ((dtlb[i].rw || (!w_user_q && !cr0_wp)) && dtlb[i].d));
      ld_ok_vec[i]  = lm;
      st_ok_vec[i]  = sm;
      sys_ok_vec[i] = ym;
      if (lm) ld_pfn_c  |= tlb_pfn_eff(dtlb[i], d_ld_vaddr[31:12]);
      if (sm) st_pfn_c  |= tlb_pfn_eff(dtlb[i], d_st_vaddr[31:12]);
      if (ym) sys_pfn_c |= tlb_pfn_eff(dtlb[i], w_vaddr_q[31:12]);
    end

    for (int c = 0; c < 2; c++) begin
      if (cross_q[c].valid && (cross_q[c].vpn0 == d_ld_vaddr[31:12]) &&
          (!is_cpl3 || cross_q[c].u1)) begin
        ld_cross_ok_c = 1'b1;
        ld_pfn1_c    |= cross_q[c].pfn1;
      end
      if (cross_q[c].valid && (cross_q[c].vpn0 == d_st_vaddr[31:12]) &&
          (!is_cpl3 || cross_q[c].u1) &&
          (cross_q[c].rw1 || (!is_cpl3 && !cr0_wp)) &&
          cross_q[c].d1) begin
        st_cross_ok_c = 1'b1;
        st_pfn1_c    |= cross_q[c].pfn1;
      end
    end
  end

  wire ld_perm_ok_w  = |ld_ok_vec;
  wire st_perm_ok_w  = |st_ok_vec;
  wire sys_perm_ok_w = |sys_ok_vec;

  assign d_ld_ok    = !pg_en || (ld_perm_ok_w && (!d_ld_cross || ld_cross_ok_c));
  assign d_ld_paddr = !pg_en ? d_ld_vaddr : {ld_pfn_c, d_ld_vaddr[11:0]};
  assign d_ld_pfn1  = ld_pfn1_c;

  assign d_st_ok    = !pg_en || (st_perm_ok_w && (!d_st_cross || st_cross_ok_c));
  assign d_st_paddr = !pg_en ? d_st_vaddr : {st_pfn_c, d_st_vaddr[11:0]};
  assign d_st_pfn1  = st_pfn1_c;

  // --------------------------------------------------------------------------
  // 3. Coherent 2-Level Page-Table Walker FSM
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    PW_IDLE      = 4'd0,
    PW_PDE_RD    = 4'd1,
    PW_PTE_RD    = 4'd2,
    PW_PDE_WB    = 4'd3,
    PW_PTE_WB    = 4'd4,
    PW_P2_PDE_RD = 4'd5, // Cross-page 2nd page check (before A/D commit of page 0 on writes!)
    PW_P2_PTE_RD = 4'd6,
    PW_P2_PDE_WB = 4'd7,
    PW_P2_PTE_WB = 4'd8,
    PW_SYS_CHK   = 4'd9, // 1-cycle registered sys_unit D-TLB hit check (breaks u_sys -> u_mmu)
    PW_IF_CHK    = 4'd10 // 1-cycle registered non-speculative I-TLB check (breaks u_fe -> u_mmu)
  } pw_st_t;

  typedef enum logic [1:0] {
    CLI_NONE = 2'd0,
    CLI_IF   = 2'd1,
    CLI_DW   = 2'd2,
    CLI_SYS  = 2'd3
  } cli_t;

  pw_st_t      pw_q;
  cli_t        cli_q;
  logic        w_cross_q, w_no_alloc_q, if_aborted_q;

  assign itlb_va_w = (pw_q == PW_IF_CHK) ? w_vaddr_q : if_chk_va_q;

  // Page 0 walked descriptors & physical addresses
  logic [31:0] p0_pde_pa_q, p0_pde_q;
  logic [31:0] p0_pte_pa_q, p0_pte_q;
  logic        p0_is4m_q, p0_u_q, p0_rw_q, p0_d_q;
  logic [19:0] p0_pfn_q;
  logic        p0_need_pde_wb_q, p0_need_pte_wb_q;

  // Page 1 (cross-page) walked descriptors & physical addresses
  logic [31:0] p1_vaddr_w;
  assign p1_vaddr_w = {w_vaddr_q[31:12] + 20'd1, 12'h000};
  logic [31:0] p1_pde_pa_q, p1_pde_q;
  logic [31:0] p1_pte_pa_q, p1_pte_q;
  logic        p1_is4m_q, p1_u_q, p1_rw_q, p1_d_q;
  logic [19:0] p1_pfn_q;
  logic        p1_need_pde_wb_q, p1_need_pte_wb_q;

  assign dw_busy      = (pw_q != PW_IDLE) && (cli_q == CLI_DW);
  assign mmu_hold_l1d = (pw_q != PW_IDLE) && (pw_q != PW_SYS_CHK) && (pw_q != PW_IF_CHK);

  // Task-like combinational helpers for existing VPN slot search (prevent duplicate TLB entries!)
  logic                          itlb_exist_c, dtlb_exist0_c, dtlb_exist1_c, cross_exist_c;
  logic [$clog2(ITLB_ENTRIES)-1:0] itlb_exist_i_c;
  logic [$clog2(DTLB_ENTRIES)-1:0] dtlb_exist0_i_c, dtlb_exist1_i_c;
  logic                          cross_exist_i_c;

  always_comb begin
    itlb_exist_c    = 1'b0; itlb_exist_i_c  = '0;
    dtlb_exist0_c   = 1'b0; dtlb_exist0_i_c = '0;
    dtlb_exist1_c   = 1'b0; dtlb_exist1_i_c = '0;
    cross_exist_c   = 1'b0; cross_exist_i_c = 1'b0;
    for (int i = 0; i < ITLB_ENTRIES; i++) begin
      if (itlb[i].valid &&
          ((itlb[i].is_4m || p0_is4m_q) ? (itlb[i].vpn[19:10] == w_vaddr_q[31:22])
                                        : (itlb[i].vpn == w_vaddr_q[31:12]))) begin
        itlb_exist_c   = 1'b1;
        itlb_exist_i_c = i[$clog2(ITLB_ENTRIES)-1:0];
      end
    end
    for (int i = 0; i < DTLB_ENTRIES; i++) begin
      if (dtlb[i].valid &&
          ((dtlb[i].is_4m || p0_is4m_q) ? (dtlb[i].vpn[19:10] == w_vaddr_q[31:22])
                                        : (dtlb[i].vpn == w_vaddr_q[31:12]))) begin
        dtlb_exist0_c   = 1'b1;
        dtlb_exist0_i_c = i[$clog2(DTLB_ENTRIES)-1:0];
      end
      if (dtlb[i].valid &&
          ((dtlb[i].is_4m || p1_is4m_q) ? (dtlb[i].vpn[19:10] == p1_vaddr_w[31:22])
                                        : (dtlb[i].vpn == p1_vaddr_w[31:12]))) begin
        dtlb_exist1_c   = 1'b1;
        dtlb_exist1_i_c = i[$clog2(DTLB_ENTRIES)-1:0];
      end
    end
    for (int c = 0; c < 2; c++) begin
      if (cross_q[c].valid && (cross_q[c].vpn0 == w_vaddr_q[31:12])) begin
        cross_exist_c   = 1'b1;
        cross_exist_i_c = c[0];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      if_utlb_q     <= '0;
      if_chk_v_q    <= 1'b0;
      if_chk_va_q   <= 32'd0;
      for (int i = 0; i < ITLB_ENTRIES; i++) itlb[i] <= '0;
      for (int i = 0; i < DTLB_ENTRIES; i++) dtlb[i] <= '0;
      itlb_rr_q     <= '0;
      dtlb_rr_q     <= '0;
      cross_q[0]    <= '0;
      cross_q[1]    <= '0;
      cross_rr_q    <= 1'b0;
      pw_q          <= PW_IDLE;
      cli_q         <= CLI_NONE;
      w_vaddr_q     <= 32'd0;
      w_wr_q        <= 1'b0;
      w_user_q      <= 1'b0;
      w_cross_q     <= 1'b0;
      w_no_alloc_q  <= 1'b0;
      if_aborted_q  <= 1'b0;
      p0_pde_pa_q   <= 32'd0; p0_pde_q <= 32'd0;
      p0_pte_pa_q   <= 32'd0; p0_pte_q <= 32'd0;
      p0_is4m_q     <= 1'b0;  p0_u_q   <= 1'b0; p0_rw_q <= 1'b0; p0_d_q <= 1'b0; p0_pfn_q <= 20'd0;
      p0_need_pde_wb_q <= 1'b0; p0_need_pte_wb_q <= 1'b0;
      p1_pde_pa_q   <= 32'd0; p1_pde_q <= 32'd0;
      p1_pte_pa_q   <= 32'd0; p1_pte_q <= 32'd0;
      p1_is4m_q     <= 1'b0;  p1_u_q   <= 1'b0; p1_rw_q <= 1'b0; p1_d_q <= 1'b0; p1_pfn_q <= 20'd0;
      p1_need_pde_wb_q <= 1'b0; p1_need_pte_wb_q <= 1'b0;
      if_pf_pulse   <= 1'b0;  if_pf_cr2 <= 32'd0; if_pf_err <= 16'd0;
      dw_done       <= 1'b0;  dw_fault  <= 1'b0;  dw_pf_cr2 <= 32'd0; dw_pf_err <= 16'd0;
      sys_tr_ack    <= 1'b0;  sys_tr_paddr <= 32'd0;
      sys_tr_fault  <= 1'b0;  sys_tr_pf_cr2 <= 32'd0; sys_tr_pf_err <= 16'd0;
      ptw_mem_req   <= 1'b0;  ptw_mem_wr <= 1'b0; ptw_mem_addr <= 32'd0; ptw_mem_wdata <= 32'd0;
    end else begin
      // Clear 1-cycle output pulses
      if_pf_pulse  <= 1'b0;
      dw_done      <= 1'b0;
      dw_fault     <= 1'b0;
      sys_tr_ack   <= 1'b0;
      sys_tr_fault <= 1'b0;
      ptw_mem_req  <= 1'b0;

      // Global TLB Flush (CR3 / CR0.PG,WP / CR4.PSE / init_we)
      if (flush_all) begin
        if_utlb_q  <= '0;
        if_chk_v_q <= 1'b0;
        for (int i = 0; i < ITLB_ENTRIES; i++) itlb[i].valid <= 1'b0;
        for (int i = 0; i < DTLB_ENTRIES; i++) dtlb[i].valid <= 1'b0;
        cross_q[0].valid <= 1'b0;
        cross_q[1].valid <= 1'b0;
        pw_q         <= PW_IDLE;
        cli_q        <= CLI_NONE;
        if_aborted_q <= 1'b0;
      end else if (invlpg_en) begin
        if_chk_v_q <= 1'b0;
        if (tlb_match(if_utlb_q, invlpg_vaddr[31:12])) if_utlb_q.valid <= 1'b0;
        for (int i = 0; i < ITLB_ENTRIES; i++) begin
          if (tlb_match(itlb[i], invlpg_vaddr[31:12])) itlb[i].valid <= 1'b0;
        end
        for (int i = 0; i < DTLB_ENTRIES; i++) begin
          if (tlb_match(dtlb[i], invlpg_vaddr[31:12])) dtlb[i].valid <= 1'b0;
        end
        // Unconditionally flush 2-entry cross-page companion cache (covers both 4K & 4M superpages)
        cross_q[0].valid <= 1'b0;
        cross_q[1].valid <= 1'b0;
      end else begin
        // Track any frontend redirect/abort while an IF walk is in flight
        if ((pw_q != PW_IDLE) && (cli_q == CLI_IF) && if_abort)
          if_aborted_q <= 1'b1;
        // 1-cycle registered speculative I-TLB -> Fetch uTLB refill (breaks u_fe/u_bpu -> u_mmu!)
        if_chk_v_q  <= pg_en && if_miss_req && !if_pipe_drained && !if_abort && (pw_q == PW_IDLE);
        if_chk_va_q <= if_vaddr;
        if (pg_en && if_chk_v_q && itlb_hit_c && (pw_q == PW_IDLE)) begin
          if_utlb_q <= itlb_hit_e_c;
        end

        case (pw_q)
          PW_IDLE: begin
            // Priority 1: sys_unit translation (ROB already drained)
            if (sys_tr_req && !sys_tr_ack && !sys_tr_fault) begin
              if (!pg_en) begin
                sys_tr_ack   <= 1'b1;
                sys_tr_paddr <= sys_tr_vaddr;
              end else begin
                cli_q        <= CLI_SYS;
                w_vaddr_q    <= sys_tr_vaddr;
                w_wr_q       <= sys_tr_wr;
                w_user_q     <= sys_tr_user;
                w_cross_q    <= 1'b0;
                w_no_alloc_q <= sys_tr_no_alloc;
                pw_q         <= PW_SYS_CHK;
              end
            end else if (dw_req && pg_en) begin
              // Priority 2: ROB-head D-TLB miss / clean-store / cross-page walk
              cli_q        <= CLI_DW;
              w_vaddr_q    <= dw_vaddr;
              w_wr_q       <= dw_is_wr;
              w_user_q     <= is_cpl3;
              w_cross_q    <= dw_is_cross;
              p0_pde_pa_q  <= {cr3[31:12], dw_vaddr[31:22], 2'b00};
              ptw_mem_req  <= 1'b1;
              ptw_mem_wr   <= 1'b0;
              ptw_mem_addr <= {cr3[31:12], dw_vaddr[31:22], 2'b00};
              pw_q         <= PW_PDE_RD;
            end else if (pg_en && if_miss_req && if_pipe_drained && !if_abort) begin
              // Priority 3: Non-speculative Fetch I-TLB check / miss walk (pipeline 100% drained!)
              cli_q        <= CLI_IF;
              w_vaddr_q    <= if_vaddr;
              w_wr_q       <= 1'b0;
              w_user_q     <= is_cpl3;
              w_cross_q    <= 1'b0;
              if_aborted_q <= 1'b0;
              pw_q         <= PW_IF_CHK;
            end
          end

          // ---- Registered 1-cycle sys_unit D-TLB lookup -> PTW ----
          PW_SYS_CHK: begin
            if (sys_perm_ok_w) begin
              sys_tr_ack   <= 1'b1;
              sys_tr_paddr <= {sys_pfn_c, w_vaddr_q[11:0]};
              pw_q         <= PW_IDLE;
              cli_q        <= CLI_NONE;
            end else begin
              p0_pde_pa_q  <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req  <= 1'b1;
              ptw_mem_wr   <= 1'b0;
              ptw_mem_addr <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              pw_q         <= PW_PDE_RD;
            end
          end

          // ---- Registered 1-cycle Fetch I-TLB lookup -> uTLB refill or PTW ----
          PW_IF_CHK: begin
            if (if_aborted_q || if_abort) begin
              if_aborted_q <= 1'b0;
              pw_q         <= PW_IDLE;
              cli_q        <= CLI_NONE;
            end else if (itlb_hit_c) begin
              if_utlb_q <= itlb_hit_e_c;
              pw_q      <= PW_IDLE;
              cli_q     <= CLI_NONE;
            end else begin
              p0_pde_pa_q  <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req  <= 1'b1;
              ptw_mem_wr   <= 1'b0;
              ptw_mem_addr <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              pw_q         <= PW_PDE_RD;
            end
          end

          // ---- Page 0 PDE Read ----
          PW_PDE_RD: begin
            if (ptw_mem_ack) begin
              logic [31:0] pde;
              logic        pde_p, pde_rw, pde_u, pde_ps, rsvd_flt, u_ok, w_ok;
              pde      = ptw_mem_rdata;
              pde_p    = pde[0];
              pde_rw   = pde[1];
              pde_u    = pde[2];
              pde_ps   = cr4_pse && pde[7];
              rsvd_flt = pde_ps && (pde[21:13] != 9'd0);
              u_ok     = !w_user_q || pde_u;
              w_ok     = !w_wr_q || pde_rw || (!w_user_q && !cr0_wp);
              p0_pde_q <= pde;

              if ((cli_q == CLI_IF) && (if_aborted_q || if_abort)) begin
                if_aborted_q <= 1'b0;
                pw_q         <= PW_IDLE;
                cli_q        <= CLI_NONE;
              end else if (!pde_p) begin
                // Non-present PDE -> #PF (P=0), zero PT RAM writes!
                logic [15:0] ec;
                ec = {13'd0, w_user_q, w_wr_q, 1'b0};
                if (cli_q == CLI_IF) begin
                  if_pf_pulse <= 1'b1; if_pf_cr2 <= w_vaddr_q; if_pf_err <= ec;
                end else if (cli_q == CLI_DW) begin
                  dw_done <= 1'b1; dw_fault <= 1'b1; dw_pf_cr2 <= w_vaddr_q; dw_pf_err <= ec;
                end else if (cli_q == CLI_SYS) begin
                  sys_tr_fault <= 1'b1; sys_tr_pf_cr2 <= w_vaddr_q; sys_tr_pf_err <= ec;
                end
                pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end else if (pde_ps) begin
                // 4 MiB Superpage (CR4.PSE=1 && PDE.PS=1)
                if (rsvd_flt || !u_ok || !w_ok) begin
                  logic [15:0] ec;
                  ec = {12'd0, rsvd_flt, w_user_q, w_wr_q, 1'b1};
                  if (cli_q == CLI_IF) begin
                    if_pf_pulse <= 1'b1; if_pf_cr2 <= w_vaddr_q; if_pf_err <= ec;
                  end else if (cli_q == CLI_DW) begin
                    dw_done <= 1'b1; dw_fault <= 1'b1; dw_pf_cr2 <= w_vaddr_q; dw_pf_err <= ec;
                  end else if (cli_q == CLI_SYS) begin
                    sys_tr_fault <= 1'b1; sys_tr_pf_cr2 <= w_vaddr_q; sys_tr_pf_err <= ec;
                  end
                  pw_q <= PW_IDLE; cli_q <= CLI_NONE;
                end else begin
                  p0_is4m_q        <= 1'b1;
                  p0_u_q           <= pde_u;
                  p0_rw_q          <= pde_rw;
                  p0_d_q           <= pde[6] | w_wr_q;
                  p0_pfn_q         <= {pde[31:22], w_vaddr_q[21:12]};
                  p0_need_pde_wb_q <= !pde[5] || (w_wr_q && !pde[6]);
                  p0_need_pte_wb_q <= 1'b0;
                  if (w_cross_q) begin
                    p1_pde_pa_q  <= {cr3[31:12], p1_vaddr_w[31:22], 2'b00};
                    ptw_mem_req  <= 1'b1;
                    ptw_mem_wr   <= 1'b0;
                    ptw_mem_addr <= {cr3[31:12], p1_vaddr_w[31:22], 2'b00};
                    pw_q         <= PW_P2_PDE_RD;
                  end else if (!pde[5] || (w_wr_q && !pde[6])) begin
                    ptw_mem_req   <= 1'b1;
                    ptw_mem_wr    <= 1'b1;
                    ptw_mem_addr  <= p0_pde_pa_q;
                    ptw_mem_wdata <= pde | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                    pw_q          <= PW_PDE_WB;
                  end else begin
                    // Complete immediately (no A/D write needed)!
                    // Invalidate any overlapping 4K/4M entries in the same 4M region first (zero dupes!)
                    tlb_entry_t ne;
                    ne = '{valid: 1'b1, is_4m: 1'b1, vpn: {w_vaddr_q[31:22], 10'd0},
                           pfn: {pde[31:22], 10'd0}, u: pde_u, rw: pde_rw, d: pde[6] | w_wr_q};
                    if (cli_q == CLI_IF) begin
                      if_utlb_q <= ne;
                      for (int i = 0; i < ITLB_ENTRIES; i++) begin
                        if (itlb[i].valid && (itlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                          itlb[i].valid <= 1'b0;
                      end
                      itlb[itlb_rr_q] <= ne; itlb_rr_q <= itlb_rr_q + 1'b1;
                    end else begin
                      if (!(cli_q == CLI_SYS && w_no_alloc_q)) begin
                        for (int i = 0; i < DTLB_ENTRIES; i++) begin
                          if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                            dtlb[i].valid <= 1'b0;
                        end
                        dtlb[dtlb_rr_q] <= ne; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                      end
                      if (cli_q == CLI_DW) dw_done <= 1'b1;
                      else if (cli_q == CLI_SYS) begin
                        sys_tr_ack   <= 1'b1;
                        sys_tr_paddr <= {pde[31:22], w_vaddr_q[21:0]};
                      end
                    end
                    pw_q <= PW_IDLE; cli_q <= CLI_NONE;
                  end
                end
              end else begin
                // Normal 4 KiB PDE -> read PTE!
                p0_is4m_q    <= 1'b0;
                p0_pte_pa_q  <= {pde[31:12], w_vaddr_q[21:12], 2'b00};
                ptw_mem_req  <= 1'b1;
                ptw_mem_wr   <= 1'b0;
                ptw_mem_addr <= {pde[31:12], w_vaddr_q[21:12], 2'b00};
                pw_q         <= PW_PTE_RD;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Page 0 PTE Read ----
          PW_PTE_RD: begin
            if (ptw_mem_ack) begin
              logic [31:0] pte;
              logic        pte_p, eff_u, eff_rw, u_ok, w_ok, need_pde_wb, need_pte_wb;
              pte         = ptw_mem_rdata;
              pte_p       = pte[0];
              eff_u       = p0_pde_q[2] && pte[2];
              eff_rw      = p0_pde_q[1] && pte[1];
              u_ok        = !w_user_q || eff_u;
              w_ok        = !w_wr_q || eff_rw || (!w_user_q && !cr0_wp);
              need_pde_wb = !p0_pde_q[5];
              need_pte_wb = !pte[5] || (w_wr_q && !pte[6]);
              p0_pte_q    <= pte;

              if ((cli_q == CLI_IF) && (if_aborted_q || if_abort)) begin
                if_aborted_q <= 1'b0;
                pw_q         <= PW_IDLE;
                cli_q        <= CLI_NONE;
              end else if (!pte_p || !u_ok || !w_ok) begin
                logic [15:0] ec;
                ec = {13'd0, w_user_q, w_wr_q, pte_p};
                if (cli_q == CLI_IF) begin
                  if_pf_pulse <= 1'b1; if_pf_cr2 <= w_vaddr_q; if_pf_err <= ec;
                end else if (cli_q == CLI_DW) begin
                  dw_done <= 1'b1; dw_fault <= 1'b1; dw_pf_cr2 <= w_vaddr_q; dw_pf_err <= ec;
                end else if (cli_q == CLI_SYS) begin
                  sys_tr_fault <= 1'b1; sys_tr_pf_cr2 <= w_vaddr_q; sys_tr_pf_err <= ec;
                end
                pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end else begin
                p0_u_q           <= eff_u;
                p0_rw_q          <= eff_rw;
                p0_d_q           <= pte[6] | w_wr_q;
                p0_pfn_q         <= pte[31:12];
                p0_need_pde_wb_q <= need_pde_wb;
                p0_need_pte_wb_q <= need_pte_wb;
                if (w_cross_q) begin
                  // Check Page 1 BEFORE writing A/D on Page 0!
                  p1_pde_pa_q  <= {cr3[31:12], p1_vaddr_w[31:22], 2'b00};
                  ptw_mem_req  <= 1'b1;
                  ptw_mem_wr   <= 1'b0;
                  ptw_mem_addr <= {cr3[31:12], p1_vaddr_w[31:22], 2'b00};
                  pw_q         <= PW_P2_PDE_RD;
                end else if (need_pde_wb) begin
                  ptw_mem_req   <= 1'b1;
                  ptw_mem_wr    <= 1'b1;
                  ptw_mem_addr  <= p0_pde_pa_q;
                  ptw_mem_wdata <= p0_pde_q | 32'h0000_0020;
                  pw_q          <= PW_PDE_WB;
                end else if (need_pte_wb) begin
                  ptw_mem_req   <= 1'b1;
                  ptw_mem_wr    <= 1'b1;
                  ptw_mem_addr  <= p0_pte_pa_q;
                  ptw_mem_wdata <= pte | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_PTE_WB;
                end else begin
                  tlb_entry_t ne;
                  ne = '{valid: 1'b1, is_4m: 1'b0, vpn: w_vaddr_q[31:12],
                         pfn: pte[31:12], u: eff_u, rw: eff_rw, d: pte[6] | w_wr_q};
                  if (cli_q == CLI_IF) begin
                    if_utlb_q <= ne;
                    if (itlb_exist_c) itlb[itlb_exist_i_c] <= ne;
                    else begin itlb[itlb_rr_q] <= ne; itlb_rr_q <= itlb_rr_q + 1'b1; end
                  end else begin
                    if (!(cli_q == CLI_SYS && w_no_alloc_q)) begin
                      if (dtlb_exist0_c) dtlb[dtlb_exist0_i_c] <= ne;
                      else begin dtlb[dtlb_rr_q] <= ne; dtlb_rr_q <= dtlb_rr_q + 1'b1; end
                    end
                    if (cli_q == CLI_DW) dw_done <= 1'b1;
                    else if (cli_q == CLI_SYS) begin
                      sys_tr_ack   <= 1'b1;
                      sys_tr_paddr <= {pte[31:12], w_vaddr_q[11:0]};
                    end
                  end
                  pw_q <= PW_IDLE; cli_q <= CLI_NONE;
                end
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Cross-Page Page 1 PDE Read ----
          PW_P2_PDE_RD: begin
            if (ptw_mem_ack) begin
              logic [31:0] pde;
              logic        pde_p, pde_rw, pde_u, pde_ps, rsvd_flt, u_ok, w_ok;
              pde      = ptw_mem_rdata;
              pde_p    = pde[0];
              pde_rw   = pde[1];
              pde_u    = pde[2];
              pde_ps   = cr4_pse && pde[7];
              rsvd_flt = pde_ps && (pde[21:13] != 9'd0);
              u_ok     = !w_user_q || pde_u;
              w_ok     = !w_wr_q || pde_rw || (!w_user_q && !cr0_wp);
              p1_pde_q <= pde;

              if (!pde_p || (pde_ps && (rsvd_flt || !u_ok || !w_ok))) begin
                dw_done   <= 1'b1;
                dw_fault  <= 1'b1;
                dw_pf_cr2 <= p1_vaddr_w;
                dw_pf_err <= {12'd0, (pde_p && rsvd_flt), w_user_q, w_wr_q, pde_p};
                pw_q      <= PW_IDLE;
                cli_q     <= CLI_NONE;
              end else if (pde_ps) begin
                p1_is4m_q        <= 1'b1;
                p1_u_q           <= pde_u;
                p1_rw_q          <= pde_rw;
                p1_d_q           <= pde[6] | w_wr_q;
                p1_pfn_q         <= {pde[31:22], p1_vaddr_w[21:12]};
                p1_need_pde_wb_q <= !pde[5] || (w_wr_q && !pde[6]);
                p1_need_pte_wb_q <= 1'b0;
                // Both Page 0 & Page 1 validated! Start A/D writeback chain (P0 -> P1)
                if (p0_need_pde_wb_q) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p0_pde_pa_q;
                  ptw_mem_wdata <= p0_pde_q | 32'h0000_0020 | ((p0_is4m_q && w_wr_q) ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_PDE_WB;
                end else if (p0_need_pte_wb_q) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p0_pte_pa_q;
                  ptw_mem_wdata <= p0_pte_q | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_PTE_WB;
                end else if (!pde[5] || (w_wr_q && !pde[6])) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p1_pde_pa_q;
                  ptw_mem_wdata <= pde | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_P2_PDE_WB;
                end else begin
                  // Install P0 in D-TLB & P1 in cross_q!
                  tlb_entry_t ne0;
                  cross_entry_t ce;
                  ne0 = '{valid: 1'b1, is_4m: p0_is4m_q, vpn: p0_is4m_q ? {w_vaddr_q[31:22], 10'd0} : w_vaddr_q[31:12],
                          pfn: p0_is4m_q ? {p0_pfn_q[19:10], 10'd0} : p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
                  ce  = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: {pde[31:22], p1_vaddr_w[21:12]},
                          u1: pde_u, rw1: pde_rw, d1: pde[6] | w_wr_q};
                  if (p0_is4m_q) begin
                    for (int i = 0; i < DTLB_ENTRIES; i++) begin
                      if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                        dtlb[i].valid <= 1'b0;
                    end
                    dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                  end else if (dtlb_exist0_c) begin
                    dtlb[dtlb_exist0_i_c] <= ne0;
                  end else begin
                    dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                  end
                  if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
                  else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
                  dw_done <= 1'b1; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
                end
              end else begin
                p1_is4m_q    <= 1'b0;
                p1_pte_pa_q  <= {pde[31:12], p1_vaddr_w[21:12], 2'b00};
                ptw_mem_req  <= 1'b1;
                ptw_mem_wr   <= 1'b0;
                ptw_mem_addr <= {pde[31:12], p1_vaddr_w[21:12], 2'b00};
                pw_q         <= PW_P2_PTE_RD;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Cross-Page Page 1 PTE Read ----
          PW_P2_PTE_RD: begin
            if (ptw_mem_ack) begin
              logic [31:0] pte;
              logic        pte_p, eff_u, eff_rw, u_ok, w_ok, n_pde1, n_pte1;
              pte      = ptw_mem_rdata;
              pte_p    = pte[0];
              eff_u    = p1_pde_q[2] && pte[2];
              eff_rw   = p1_pde_q[1] && pte[1];
              u_ok     = !w_user_q || eff_u;
              w_ok     = !w_wr_q || eff_rw || (!w_user_q && !cr0_wp);
              n_pde1   = !p1_pde_q[5] && (p1_pde_pa_q != p0_pde_pa_q);
              n_pte1   = !pte[5] || (w_wr_q && !pte[6]);
              p1_pte_q <= pte;

              if (!pte_p || !u_ok || !w_ok) begin
                dw_done   <= 1'b1;
                dw_fault  <= 1'b1;
                dw_pf_cr2 <= p1_vaddr_w;
                dw_pf_err <= {13'd0, w_user_q, w_wr_q, pte_p};
                pw_q      <= PW_IDLE;
                cli_q     <= CLI_NONE;
              end else begin
                p1_u_q           <= eff_u;
                p1_rw_q          <= eff_rw;
                p1_d_q           <= pte[6] | w_wr_q;
                p1_pfn_q         <= pte[31:12];
                p1_need_pde_wb_q <= n_pde1;
                p1_need_pte_wb_q <= n_pte1;
                if (p0_need_pde_wb_q) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p0_pde_pa_q;
                  ptw_mem_wdata <= p0_pde_q | 32'h0000_0020 | ((p0_is4m_q && w_wr_q) ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_PDE_WB;
                end else if (p0_need_pte_wb_q) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p0_pte_pa_q;
                  ptw_mem_wdata <= p0_pte_q | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_PTE_WB;
                end else if (n_pde1) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p1_pde_pa_q;
                  ptw_mem_wdata <= p1_pde_q | 32'h0000_0020;
                  pw_q          <= PW_P2_PDE_WB;
                end else if (n_pte1) begin
                  ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                  ptw_mem_addr  <= p1_pte_pa_q;
                  ptw_mem_wdata <= pte | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                  pw_q          <= PW_P2_PTE_WB;
                end else begin
                  tlb_entry_t ne0;
                  cross_entry_t ce;
                  ne0 = '{valid: 1'b1, is_4m: p0_is4m_q, vpn: p0_is4m_q ? {w_vaddr_q[31:22], 10'd0} : w_vaddr_q[31:12],
                          pfn: p0_is4m_q ? {p0_pfn_q[19:10], 10'd0} : p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
                  ce  = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: pte[31:12],
                          u1: eff_u, rw1: eff_rw, d1: pte[6] | w_wr_q};
                  if (p0_is4m_q) begin
                    for (int i = 0; i < DTLB_ENTRIES; i++) begin
                      if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                        dtlb[i].valid <= 1'b0;
                    end
                    dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                  end else if (dtlb_exist0_c) begin
                    dtlb[dtlb_exist0_i_c] <= ne0;
                  end else begin
                    dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                  end
                  if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
                  else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
                  dw_done <= 1'b1; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
                end
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Page 0 PDE A/(D) Writeback ----
          PW_PDE_WB: begin
            if (ptw_mem_ack) begin
              if ((cli_q == CLI_IF) && (if_aborted_q || if_abort)) begin
                if_aborted_q <= 1'b0;
                pw_q         <= PW_IDLE;
                cli_q        <= CLI_NONE;
              end else if (p0_need_pte_wb_q) begin
                ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                ptw_mem_addr  <= p0_pte_pa_q;
                ptw_mem_wdata <= p0_pte_q | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                pw_q          <= PW_PTE_WB;
              end else if (w_cross_q && p1_need_pde_wb_q) begin
                ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                ptw_mem_addr  <= p1_pde_pa_q;
                ptw_mem_wdata <= p1_pde_q | 32'h0000_0020 | ((p1_is4m_q && w_wr_q) ? 32'h0000_0040 : 32'd0);
                pw_q          <= PW_P2_PDE_WB;
              end else if (w_cross_q && p1_need_pte_wb_q) begin
                ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                ptw_mem_addr  <= p1_pte_pa_q;
                ptw_mem_wdata <= p1_pte_q | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                pw_q          <= PW_P2_PTE_WB;
              end else begin
                tlb_entry_t ne0;
                ne0 = '{valid: 1'b1, is_4m: p0_is4m_q, vpn: p0_is4m_q ? {w_vaddr_q[31:22], 10'd0} : w_vaddr_q[31:12],
                        pfn: p0_is4m_q ? {p0_pfn_q[19:10], 10'd0} : p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
                if (cli_q == CLI_IF) begin
                  if_utlb_q <= ne0;
                  if (p0_is4m_q) begin
                    for (int i = 0; i < ITLB_ENTRIES; i++) begin
                      if (itlb[i].valid && (itlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                        itlb[i].valid <= 1'b0;
                    end
                    itlb[itlb_rr_q] <= ne0; itlb_rr_q <= itlb_rr_q + 1'b1;
                  end else if (itlb_exist_c) begin
                    itlb[itlb_exist_i_c] <= ne0;
                  end else begin
                    itlb[itlb_rr_q] <= ne0; itlb_rr_q <= itlb_rr_q + 1'b1;
                  end
                end else begin
                  if (!(cli_q == CLI_SYS && w_no_alloc_q)) begin
                    if (p0_is4m_q) begin
                      for (int i = 0; i < DTLB_ENTRIES; i++) begin
                        if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                          dtlb[i].valid <= 1'b0;
                      end
                      dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                    end else if (dtlb_exist0_c) begin
                      dtlb[dtlb_exist0_i_c] <= ne0;
                    end else begin
                      dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                    end
                  end
                  if (w_cross_q) begin
                    cross_entry_t ce;
                    ce = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: p1_pfn_q, u1: p1_u_q, rw1: p1_rw_q, d1: p1_d_q};
                    if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
                    else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
                  end
                  if (cli_q == CLI_DW) dw_done <= 1'b1;
                  else if (cli_q == CLI_SYS) begin
                    sys_tr_ack   <= 1'b1;
                    sys_tr_paddr <= {p0_pfn_q, w_vaddr_q[11:0]};
                  end
                end
                pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Page 0 PTE A/D Writeback ----
          PW_PTE_WB: begin
            if (ptw_mem_ack) begin
              if ((cli_q == CLI_IF) && (if_aborted_q || if_abort)) begin
                if_aborted_q <= 1'b0;
                pw_q         <= PW_IDLE;
                cli_q        <= CLI_NONE;
              end else if (w_cross_q && p1_need_pde_wb_q) begin
                ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                ptw_mem_addr  <= p1_pde_pa_q;
                ptw_mem_wdata <= p1_pde_q | 32'h0000_0020 | ((p1_is4m_q && w_wr_q) ? 32'h0000_0040 : 32'd0);
                pw_q          <= PW_P2_PDE_WB;
              end else if (w_cross_q && p1_need_pte_wb_q) begin
                ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                ptw_mem_addr  <= p1_pte_pa_q;
                ptw_mem_wdata <= p1_pte_q | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                pw_q          <= PW_P2_PTE_WB;
              end else begin
                tlb_entry_t ne0;
                ne0 = '{valid: 1'b1, is_4m: 1'b0, vpn: w_vaddr_q[31:12],
                        pfn: p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
                if (cli_q == CLI_IF) begin
                  if_utlb_q <= ne0;
                  if (itlb_exist_c) itlb[itlb_exist_i_c] <= ne0;
                  else begin itlb[itlb_rr_q] <= ne0; itlb_rr_q <= itlb_rr_q + 1'b1; end
                end else begin
                  if (!(cli_q == CLI_SYS && w_no_alloc_q)) begin
                    if (dtlb_exist0_c) dtlb[dtlb_exist0_i_c] <= ne0;
                    else begin dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1; end
                  end
                  if (w_cross_q) begin
                    cross_entry_t ce;
                    ce = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: p1_pfn_q, u1: p1_u_q, rw1: p1_rw_q, d1: p1_d_q};
                    if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
                    else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
                  end
                  if (cli_q == CLI_DW) dw_done <= 1'b1;
                  else if (cli_q == CLI_SYS) begin
                    sys_tr_ack   <= 1'b1;
                    sys_tr_paddr <= {p0_pfn_q, w_vaddr_q[11:0]};
                  end
                end
                pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Cross-Page Page 1 PDE A/(D) Writeback ----
          PW_P2_PDE_WB: begin
            if (ptw_mem_ack) begin
              if (p1_need_pte_wb_q) begin
                ptw_mem_req   <= 1'b1; ptw_mem_wr <= 1'b1;
                ptw_mem_addr  <= p1_pte_pa_q;
                ptw_mem_wdata <= p1_pte_q | 32'h0000_0020 | (w_wr_q ? 32'h0000_0040 : 32'd0);
                pw_q          <= PW_P2_PTE_WB;
              end else begin
                tlb_entry_t ne0;
                cross_entry_t ce;
                ne0 = '{valid: 1'b1, is_4m: p0_is4m_q, vpn: p0_is4m_q ? {w_vaddr_q[31:22], 10'd0} : w_vaddr_q[31:12],
                        pfn: p0_is4m_q ? {p0_pfn_q[19:10], 10'd0} : p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
                ce  = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: p1_pfn_q, u1: p1_u_q, rw1: p1_rw_q, d1: p1_d_q};
                if (p0_is4m_q) begin
                  for (int i = 0; i < DTLB_ENTRIES; i++) begin
                    if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                      dtlb[i].valid <= 1'b0;
                  end
                  dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                end else if (dtlb_exist0_c) begin
                  dtlb[dtlb_exist0_i_c] <= ne0;
                end else begin
                  dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
                end
                if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
                else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
                dw_done <= 1'b1; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Cross-Page Page 1 PTE A/D Writeback ----
          PW_P2_PTE_WB: begin
            if (ptw_mem_ack) begin
              tlb_entry_t ne0;
              cross_entry_t ce;
              ne0 = '{valid: 1'b1, is_4m: p0_is4m_q, vpn: p0_is4m_q ? {w_vaddr_q[31:22], 10'd0} : w_vaddr_q[31:12],
                      pfn: p0_is4m_q ? {p0_pfn_q[19:10], 10'd0} : p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
              ce  = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: p1_pfn_q, u1: p1_u_q, rw1: p1_rw_q, d1: p1_d_q};
              if (p0_is4m_q) begin
                for (int i = 0; i < DTLB_ENTRIES; i++) begin
                  if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                    dtlb[i].valid <= 1'b0;
                end
                dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
              end else if (dtlb_exist0_c) begin
                dtlb[dtlb_exist0_i_c] <= ne0;
              end else begin
                dtlb[dtlb_rr_q] <= ne0; dtlb_rr_q <= dtlb_rr_q + 1'b1;
              end
              if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
              else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
              dw_done <= 1'b1; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          default: pw_q <= PW_IDLE;
        endcase
      end
    end
  end

endmodule
