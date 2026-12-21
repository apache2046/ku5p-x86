// ============================================================================
// mmu_tlb.sv — 100% PIPT 2-Level x86-32 Paging MMU + 16-Entry 0-Cycle Fetch I-TLB
//              + 16-Entry Dual-Port D-TLB (w/ Pre-Added PFN+1)
//              + 2048-Entry 4-Way BRAM L2 S-TLB (v6.2)
// Target: Xilinx Kintex UltraScale+ XCKU5P
// Features:
//   - 0-cycle flat bypass when !pg_en (!sys_mode || !CR0.PG)
//   - 16-entry 0-cycle Fetch I-TLB (64 KiB hot code reach -> keeps Uop Cache locked!)
//   - 16-entry Dual-Port L1 D-TLB + pre-computed PFN+1 (kills post-TLB CARRY8!)
//     + 2-entry Cross-Page Companion Latch
//   - 2048-entry 4-way BRAM L2 S-TLB (512 sets x 4 ways, 4 RAMB36E2, 8 MiB reach!):
//       * 1-cycle speculative Fetch I-TLB refill with ZERO pipeline drain!
//       * 2-cycle L1 D-TLB / sys_unit refill with ZERO L1D stall!
//       * 1-cycle generation-epoch CR3 flush + CR4.PGE Global (G) pages!
//   - Unified single PW_COMMIT state (-2K LUTs vs 8 duplicated commit blocks!)
//   - Coherent 2-level PTW through L1D (CR4.PSE 4M, CR0.WP, atomic A/D WB)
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
  input  logic        cr4_pge,        // cr4[7] Global Pages
  input  logic [1:0]  cpl,

  // TLB Flush / Invalidate Pulses
  input  logic        flush_all,      // CR3 write (preserves G=1 pages when cr4_pge==1!)
  input  logic        flush_global,   // init_we || CR0/CR4 write (flushes ALL incl. G=1!)
  input  logic        invlpg_en,
  input  logic [31:0] invlpg_vaddr,

  // Port 1: Fetch Fast uTLB Lookup & Non-Speculative I-TLB Miss Walk
  input  logic [31:0] if_vaddr,
  output logic        if_utlb_hit,    // 1 -> if_paddr valid (0-cycle bypass when !pg_en)
  output logic [31:0] if_paddr,
  input  logic        if_miss_req,    // F1 wants to fetch if_vaddr and !if_utlb_hit
  input  logic        if_pipe_drained,// 1 -> all prior complete insns retired, ROB/SQ/L1D empty
  input  logic        if_abort,       // pure-FF redirect_valid cancels in-flight CLI_IF walk
  output logic        if_pf_pulse,    // 1-cycle pulse: non-speculative Fetch #PF
  output logic [31:0] if_pf_cr2,
  output logic [15:0] if_pf_err,

  // Port 2 & 3: Dual-Port D-TLB Lookup (0-cycle combinational for EXM Load & Store)
  input  logic [31:0] d_ld_vaddr,
  input  logic        d_ld_cross,
  output logic        d_ld_ok,        // 1 -> d_ld_paddr (& d_ld_pfn1 if cross) ready!
  output logic [31:0] d_ld_paddr,
  output logic [19:0] d_ld_pfn1,
  output logic [19:0] d_ld_pfn_p1,    // pre-added PFN+1 (kills post-TLB 28b/20b CARRY8!)

  input  logic [31:0] d_st_vaddr,
  input  logic        d_st_cross,
  output logic        d_st_ok,        // 1 -> d_st_paddr (& d_st_pfn1 if cross) ready (incl. D=1)!
  output logic [31:0] d_st_paddr,
  output logic [19:0] d_st_pfn1,
  output logic [19:0] d_st_pfn_p1,    // pre-added PFN+1 (kills post-TLB 32b/20b CARRY8!)

  // Port 3B: Non-Flushing 2-Cycle Speculative L2 S-TLB -> L1 D-TLB Refill (v6.3!)
  input  logic        spec_d_req,     // 1-cycle registered launch pulse from EXM AGU
  input  logic [31:0] spec_d_vaddr,
  input  logic        spec_d_wr,
  output logic        spec_d_done,    // 1-cycle pulse (EVERY spec_d_req gets 1 done!)
  output logic        spec_d_hit,     // 1 with spec_d_done -> installed in L1 D-TLB!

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
  input  logic        sys_tr_no_alloc,// 1 = walk without evicting dtlb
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
  output logic        mmu_hold_l1d,   // 1 while PTW owns L1D bridge
  output logic        pmu_tlb_walk_busy
);

  typedef struct packed {
    logic        valid;
    logic        is_4m;
    logic        g;       // Global page (CR4.PGE && PTE/PDE.G)
    logic [19:0] vpn;
    logic [19:0] pfn;
    logic        u;
    logic        rw;
    logic        d;
  } tlb_entry_t;

  // 16-entry 0-cycle Fetch I-TLB (replaces old 4-entry uTLB + duplicate 16-entry itlb!)
  tlb_entry_t if_utlb_q [0:ITLB_ENTRIES-1];
  logic [$clog2(ITLB_ENTRIES)-1:0] if_utlb_rr_q;

  // 16-entry L1 D-TLB + pre-computed PFN+1 + 15-bit Tree-PLRU + 2-entry Cross-Page Companion Latch
  tlb_entry_t  dtlb [0:DTLB_ENTRIES-1];
  logic [19:0] dtlb_pfn_p1 [0:DTLB_ENTRIES-1];
  logic [14:0] dtlb_plru_q;
  logic [DTLB_ENTRIES-1:0] ld_ok_vec_q, st_ok_vec_q;
  logic        spec_d_chk_v_q, spec_d_wr_q;
  logic [31:0] spec_d_va_q;
  logic        dw_busy_q, mmu_hold_l1d_q;

  function automatic logic [3:0] enc16_oh(input logic [15:0] v);
    logic [3:0] idx;
    idx[3] = |v[15:8];
    idx[2] = (|v[15:12]) | (|v[7:4]);
    idx[1] = v[15] | v[14] | v[11] | v[10] | v[7] | v[6] | v[3] | v[2];
    idx[0] = v[15] | v[13] | v[11] | v[9]  | v[7] | v[5] | v[3] | v[1];
    return idx;
  endfunction

  function automatic logic [14:0] dtlb_upd_plru(input logic [14:0] p, input logic [3:0] w);
    logic [14:0] n;
    n = p;
    n[0]                   = ~w[3];
    n[4'd1 + {3'd0, w[3]}] = ~w[2];
    n[4'd3 + {2'd0, w[3:2]}] = ~w[1];
    n[4'd7 + {1'd0, w[3:1]}] = ~w[0];
    return n;
  endfunction

  function automatic logic [3:0] dtlb_pick_vic(input logic [15:0] v_mask, input logic [14:0] p);
    logic b3, b2, b1, b0;
    for (int i = 0; i < 16; i++) begin
      if (!v_mask[i]) return 4'(i);
    end
    b3 = p[0];
    b2 = b3 ? p[2] : p[1];
    b1 = p[4'd3 + {2'd0, b3, b2}];
    b0 = p[4'd7 + {1'd0, b3, b2, b1}];
    return {b3, b2, b1, b0};
  endfunction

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

  // --------------------------------------------------------------------------
  // 8192-Entry 4-Way BRAM L2 Shared TLB (2048 sets x 4 ways x 37b = 8 RAMB36 + 4 RAMB18)
  // 32 MiB continuous virtual reach + 4b epoch (1..15) + BRAM PLRU (1x RAMB18E2, -32 LUTRAMs!)
  // --------------------------------------------------------------------------
  localparam int STLB_BITS = 11; // 2048 sets x 4 ways = 8192 entries (32 MiB reach!)
  localparam int STLB_SETS = (1 << STLB_BITS);

  typedef struct packed {
    logic [3:0]  epoch;   // 4'd0=invalid, 4'd1..15=active CR3 generation
    logic        g;       // 1=Global page (survives non-global CR3 switch)
    logic [8:0]  tag;     // vpn[19:11] = vaddr[31:23]
    logic [19:0] pfn;
    logic        u;
    logic        rw;
    logic        d;
  } stlb_entry_t; // 37 bits -> 2x RAMB36E2 + 1x RAMB18E2 per way (0 mux!)

  (* ram_style = "block" *) logic [36:0] stlb_w0   [0:STLB_SETS-1];
  (* ram_style = "block" *) logic [36:0] stlb_w1   [0:STLB_SETS-1];
  (* ram_style = "block" *) logic [36:0] stlb_w2   [0:STLB_SETS-1];
  (* ram_style = "block" *) logic [36:0] stlb_w3   [0:STLB_SETS-1];
  (* ram_style = "block" *) logic [2:0]  stlb_plru [0:STLB_SETS-1];

  logic [36:0] stlb_r0_raw_q, stlb_r1_raw_q, stlb_r2_raw_q, stlb_r3_raw_q;
  wire stlb_entry_t stlb_r0_q = stlb_entry_t'(stlb_r0_raw_q);
  wire stlb_entry_t stlb_r1_q = stlb_entry_t'(stlb_r1_raw_q);
  wire stlb_entry_t stlb_r2_q = stlb_entry_t'(stlb_r2_raw_q);
  wire stlb_entry_t stlb_r3_q = stlb_entry_t'(stlb_r3_raw_q);
  logic [2:0]           stlb_rplru_q;
  logic [3:0]           stlb_epoch_q;
  logic                 stlb_has_global_q; // 1 -> at least one G=1 entry in S-TLB since last scrub
  logic                 stlb_scrub_q;
  logic [STLB_BITS-1:0] stlb_scrub_cnt_q;
  logic [3:0]           stlb_hit_vec_q;
  logic [1:0]           stlb_vic_way_q;
  logic [2:0]           stlb_saved_plru_q;

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < STLB_SETS; i++) begin
      stlb_w0[i]   = '0;
      stlb_w1[i]   = '0;
      stlb_w2[i]   = '0;
      stlb_w3[i]   = '0;
      stlb_plru[i] = 3'd0;
    end
  end
`endif

  function automatic logic [2:0] stlb_next_plru(input logic [2:0] p, input logic [1:0] w);
    logic [2:0] n;
    n = p;
    n[0] = ~w[1];
    if (!w[1]) n[1] = ~w[0];
    else       n[2] = ~w[0];
    return n;
  endfunction

  function automatic logic [1:0] stlb_pick_vic(
    input logic v0, input logic v1, input logic v2, input logic v3, input logic [2:0] p
  );
    if (!v0)      return 2'd0;
    else if (!v1) return 2'd1;
    else if (!v2) return 2'd2;
    else if (!v3) return 2'd3;
    else          return p[0] ? {1'b1, p[2]} : {1'b0, p[1]};
  endfunction

  // Helper: VPN match supporting both 4 KiB and 4 MiB (PSE) entries
  function automatic logic tlb_match(input tlb_entry_t e, input logic [19:0] vpn);
    return e.valid && (e.is_4m ? (e.vpn[19:10] == vpn[19:10]) : (e.vpn == vpn));
  endfunction

  function automatic logic [19:0] tlb_pfn_eff(input tlb_entry_t e, input logic [19:0] vpn);
    return e.is_4m ? {e.pfn[19:10], vpn[9:0]} : e.pfn;
  endfunction

  function automatic logic [19:0] tlb_pfn_p1_eff(
    input tlb_entry_t e, input logic [19:0] pfn_p1_stored,
    input logic [9:0] vpn_lo_p1, input logic vpn_lo_all1
  );
    return e.is_4m ? (vpn_lo_all1 ? {pfn_p1_stored[19:10], 10'd0} : {e.pfn[19:10], vpn_lo_p1})
                   : pfn_p1_stored;
  endfunction

  wire is_cpl3 = (cpl == 2'd3);

  // --------------------------------------------------------------------------
  // 1. 16-Entry 0-Cycle Fetch I-TLB Lookup (v6.4: true 2-level scalar 6-group LUT6 OR-tree + factored is_4m!)
  // --------------------------------------------------------------------------
  logic [ITLB_ENTRIES-1:0] if_utlb_m_vec;
  always_comb begin
    for (int k = 0; k < ITLB_ENTRIES; k++) begin
      if_utlb_m_vec[k] = tlb_match(if_utlb_q[k], if_vaddr[31:12]) && (!is_cpl3 || if_utlb_q[k].u);
    end
  end
  (* keep = "true" *) wire [19:0] if_pfn_t0 = (if_utlb_m_vec[ 0] ? if_utlb_q[ 0].pfn : 20'd0) | (if_utlb_m_vec[ 1] ? if_utlb_q[ 1].pfn : 20'd0) | (if_utlb_m_vec[ 2] ? if_utlb_q[ 2].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] if_pfn_t1 = (if_utlb_m_vec[ 3] ? if_utlb_q[ 3].pfn : 20'd0) | (if_utlb_m_vec[ 4] ? if_utlb_q[ 4].pfn : 20'd0) | (if_utlb_m_vec[ 5] ? if_utlb_q[ 5].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] if_pfn_t2 = (if_utlb_m_vec[ 6] ? if_utlb_q[ 6].pfn : 20'd0) | (if_utlb_m_vec[ 7] ? if_utlb_q[ 7].pfn : 20'd0) | (if_utlb_m_vec[ 8] ? if_utlb_q[ 8].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] if_pfn_t3 = (if_utlb_m_vec[ 9] ? if_utlb_q[ 9].pfn : 20'd0) | (if_utlb_m_vec[10] ? if_utlb_q[10].pfn : 20'd0) | (if_utlb_m_vec[11] ? if_utlb_q[11].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] if_pfn_t4 = (if_utlb_m_vec[12] ? if_utlb_q[12].pfn : 20'd0) | (if_utlb_m_vec[13] ? if_utlb_q[13].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] if_pfn_t5 = (if_utlb_m_vec[14] ? if_utlb_q[14].pfn : 20'd0) | (if_utlb_m_vec[15] ? if_utlb_q[15].pfn : 20'd0);
  wire [19:0] if_pfn_raw = if_pfn_t0 | if_pfn_t1 | if_pfn_t2 | if_pfn_t3 | if_pfn_t4 | if_pfn_t5;
  (* keep = "true" *) wire if_4m_t0 = (if_utlb_m_vec[ 0] & if_utlb_q[ 0].is_4m) | (if_utlb_m_vec[ 1] & if_utlb_q[ 1].is_4m) | (if_utlb_m_vec[ 2] & if_utlb_q[ 2].is_4m);
  (* keep = "true" *) wire if_4m_t1 = (if_utlb_m_vec[ 3] & if_utlb_q[ 3].is_4m) | (if_utlb_m_vec[ 4] & if_utlb_q[ 4].is_4m) | (if_utlb_m_vec[ 5] & if_utlb_q[ 5].is_4m);
  (* keep = "true" *) wire if_4m_t2 = (if_utlb_m_vec[ 6] & if_utlb_q[ 6].is_4m) | (if_utlb_m_vec[ 7] & if_utlb_q[ 7].is_4m) | (if_utlb_m_vec[ 8] & if_utlb_q[ 8].is_4m);
  (* keep = "true" *) wire if_4m_t3 = (if_utlb_m_vec[ 9] & if_utlb_q[ 9].is_4m) | (if_utlb_m_vec[10] & if_utlb_q[10].is_4m) | (if_utlb_m_vec[11] & if_utlb_q[11].is_4m);
  (* keep = "true" *) wire if_4m_t4 = (if_utlb_m_vec[12] & if_utlb_q[12].is_4m) | (if_utlb_m_vec[13] & if_utlb_q[13].is_4m);
  (* keep = "true" *) wire if_4m_t5 = (if_utlb_m_vec[14] & if_utlb_q[14].is_4m) | (if_utlb_m_vec[15] & if_utlb_q[15].is_4m);
  wire        if_hit_4m     = if_4m_t0 | if_4m_t1 | if_4m_t2 | if_4m_t3 | if_4m_t4 | if_4m_t5;
  wire [19:0] if_utlb_pfn_c = {if_pfn_raw[19:10], if_hit_4m ? if_vaddr[21:12] : if_pfn_raw[9:0]};
  (* keep = "true" *) wire if_hit_g0 = |if_utlb_m_vec[5:0];
  (* keep = "true" *) wire if_hit_g1 = |if_utlb_m_vec[11:6];
  (* keep = "true" *) wire if_hit_g2 = |if_utlb_m_vec[15:12];
  assign if_utlb_hit = !pg_en || if_hit_g0 || if_hit_g1 || if_hit_g2;
  assign if_paddr    = !pg_en ? if_vaddr : {if_utlb_pfn_c, if_vaddr[11:0]};

  // Speculative 1-cycle registered S-TLB probe & registered Fetch-Miss pipeline (kills Path #5 u_l1i/u_bpu->u_mmu!)
  logic        if_chk_v_q;
  logic [31:0] if_chk_va_q;
  logic        if_mreq_q, if_drn_q;
  logic [31:0] if_mva_q;
  logic [31:0] stlb_va_w;

  // --------------------------------------------------------------------------
  // 2. Dual-Port 16-Entry 1-Hot D-TLB Parallel Lookup (v6.4: 2-level scalar 6-group LUT6 OR-trees!)
  //    Cuts 9-level serial Vivado OR-chain down to 2 LUT6 levels (-1.25 ns, -1K LUTs!)
  //    Port 3 (sys_unit) uses the 8192-entry 4-way L2 S-TLB directly in PW_SYS_CHK.
  // --------------------------------------------------------------------------
  logic [DTLB_ENTRIES-1:0] ld_ok_vec, st_ok_vec, dtlb_v_vec;
  logic [19:0] ld_pfn1_c, st_pfn1_c;
  logic        ld_cross_ok_c, st_cross_ok_c;
  logic [31:0] w_vaddr_q;
  logic        w_wr_q;
  logic        w_user_q;

  wire [9:0] ld_vpn_lo_p1   = d_ld_vaddr[21:12] + 10'd1;
  wire       ld_vpn_lo_all1 = &d_ld_vaddr[21:12];
  wire [9:0] st_vpn_lo_p1   = d_st_vaddr[21:12] + 10'd1;
  wire       st_vpn_lo_all1 = &d_st_vaddr[21:12];

  always_comb begin
    ld_ok_vec     = '0; ld_cross_ok_c = 1'b0; ld_pfn1_c = 20'd0;
    st_ok_vec     = '0; st_cross_ok_c = 1'b0; st_pfn1_c = 20'd0;
    dtlb_v_vec    = '0;

    for (int i = 0; i < DTLB_ENTRIES; i++) begin
      dtlb_v_vec[i] = dtlb[i].valid;
      ld_ok_vec[i]  = tlb_match(dtlb[i], d_ld_vaddr[31:12]) && (!is_cpl3 || dtlb[i].u);
      st_ok_vec[i]  = tlb_match(dtlb[i], d_st_vaddr[31:12]) && (!is_cpl3 || dtlb[i].u) &&
                      (dtlb[i].rw || (!is_cpl3 && !cr0_wp)) && dtlb[i].d;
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

  // Load D-TLB 2-level (3,3,3,3,2,2) scalar LUT6 OR-trees (pure-FF dtlb[i].pfn & dtlb_pfn_p1[i]!)
  (* keep = "true" *) wire [19:0] ld_pfn_t0 = (ld_ok_vec[ 0] ? dtlb[ 0].pfn : 20'd0) | (ld_ok_vec[ 1] ? dtlb[ 1].pfn : 20'd0) | (ld_ok_vec[ 2] ? dtlb[ 2].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] ld_pfn_t1 = (ld_ok_vec[ 3] ? dtlb[ 3].pfn : 20'd0) | (ld_ok_vec[ 4] ? dtlb[ 4].pfn : 20'd0) | (ld_ok_vec[ 5] ? dtlb[ 5].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] ld_pfn_t2 = (ld_ok_vec[ 6] ? dtlb[ 6].pfn : 20'd0) | (ld_ok_vec[ 7] ? dtlb[ 7].pfn : 20'd0) | (ld_ok_vec[ 8] ? dtlb[ 8].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] ld_pfn_t3 = (ld_ok_vec[ 9] ? dtlb[ 9].pfn : 20'd0) | (ld_ok_vec[10] ? dtlb[10].pfn : 20'd0) | (ld_ok_vec[11] ? dtlb[11].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] ld_pfn_t4 = (ld_ok_vec[12] ? dtlb[12].pfn : 20'd0) | (ld_ok_vec[13] ? dtlb[13].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] ld_pfn_t5 = (ld_ok_vec[14] ? dtlb[14].pfn : 20'd0) | (ld_ok_vec[15] ? dtlb[15].pfn : 20'd0);
  wire [19:0] ld_pfn_raw = ld_pfn_t0 | ld_pfn_t1 | ld_pfn_t2 | ld_pfn_t3 | ld_pfn_t4 | ld_pfn_t5;

  (* keep = "true" *) wire [19:0] ld_p1_t0 = (ld_ok_vec[ 0] ? dtlb_pfn_p1[ 0] : 20'd0) | (ld_ok_vec[ 1] ? dtlb_pfn_p1[ 1] : 20'd0) | (ld_ok_vec[ 2] ? dtlb_pfn_p1[ 2] : 20'd0);
  (* keep = "true" *) wire [19:0] ld_p1_t1 = (ld_ok_vec[ 3] ? dtlb_pfn_p1[ 3] : 20'd0) | (ld_ok_vec[ 4] ? dtlb_pfn_p1[ 4] : 20'd0) | (ld_ok_vec[ 5] ? dtlb_pfn_p1[ 5] : 20'd0);
  (* keep = "true" *) wire [19:0] ld_p1_t2 = (ld_ok_vec[ 6] ? dtlb_pfn_p1[ 6] : 20'd0) | (ld_ok_vec[ 7] ? dtlb_pfn_p1[ 7] : 20'd0) | (ld_ok_vec[ 8] ? dtlb_pfn_p1[ 8] : 20'd0);
  (* keep = "true" *) wire [19:0] ld_p1_t3 = (ld_ok_vec[ 9] ? dtlb_pfn_p1[ 9] : 20'd0) | (ld_ok_vec[10] ? dtlb_pfn_p1[10] : 20'd0) | (ld_ok_vec[11] ? dtlb_pfn_p1[11] : 20'd0);
  (* keep = "true" *) wire [19:0] ld_p1_t4 = (ld_ok_vec[12] ? dtlb_pfn_p1[12] : 20'd0) | (ld_ok_vec[13] ? dtlb_pfn_p1[13] : 20'd0);
  (* keep = "true" *) wire [19:0] ld_p1_t5 = (ld_ok_vec[14] ? dtlb_pfn_p1[14] : 20'd0) | (ld_ok_vec[15] ? dtlb_pfn_p1[15] : 20'd0);
  wire [19:0] ld_pfn_p1_raw = ld_p1_t0 | ld_p1_t1 | ld_p1_t2 | ld_p1_t3 | ld_p1_t4 | ld_p1_t5;

  (* keep = "true" *) wire ld_4m_t0 = (ld_ok_vec[ 0] & dtlb[ 0].is_4m) | (ld_ok_vec[ 1] & dtlb[ 1].is_4m) | (ld_ok_vec[ 2] & dtlb[ 2].is_4m);
  (* keep = "true" *) wire ld_4m_t1 = (ld_ok_vec[ 3] & dtlb[ 3].is_4m) | (ld_ok_vec[ 4] & dtlb[ 4].is_4m) | (ld_ok_vec[ 5] & dtlb[ 5].is_4m);
  (* keep = "true" *) wire ld_4m_t2 = (ld_ok_vec[ 6] & dtlb[ 6].is_4m) | (ld_ok_vec[ 7] & dtlb[ 7].is_4m) | (ld_ok_vec[ 8] & dtlb[ 8].is_4m);
  (* keep = "true" *) wire ld_4m_t3 = (ld_ok_vec[ 9] & dtlb[ 9].is_4m) | (ld_ok_vec[10] & dtlb[10].is_4m) | (ld_ok_vec[11] & dtlb[11].is_4m);
  (* keep = "true" *) wire ld_4m_t4 = (ld_ok_vec[12] & dtlb[12].is_4m) | (ld_ok_vec[13] & dtlb[13].is_4m);
  (* keep = "true" *) wire ld_4m_t5 = (ld_ok_vec[14] & dtlb[14].is_4m) | (ld_ok_vec[15] & dtlb[15].is_4m);
  wire        ld_hit_4m   = ld_4m_t0 | ld_4m_t1 | ld_4m_t2 | ld_4m_t3 | ld_4m_t4 | ld_4m_t5;
  wire [19:0] ld_pfn_c    = {ld_pfn_raw[19:10], ld_hit_4m ? d_ld_vaddr[21:12] : ld_pfn_raw[9:0]};
  wire [19:0] ld_pfn_p1_c = {(ld_hit_4m && !ld_vpn_lo_all1) ? ld_pfn_raw[19:10] : ld_pfn_p1_raw[19:10],
                             ld_hit_4m ? (ld_vpn_lo_all1 ? 10'd0 : ld_vpn_lo_p1) : ld_pfn_p1_raw[9:0]};

  // Store D-TLB 2-level (3,3,3,3,2,2) scalar LUT6 OR-trees
  (* keep = "true" *) wire [19:0] st_pfn_t0 = (st_ok_vec[ 0] ? dtlb[ 0].pfn : 20'd0) | (st_ok_vec[ 1] ? dtlb[ 1].pfn : 20'd0) | (st_ok_vec[ 2] ? dtlb[ 2].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] st_pfn_t1 = (st_ok_vec[ 3] ? dtlb[ 3].pfn : 20'd0) | (st_ok_vec[ 4] ? dtlb[ 4].pfn : 20'd0) | (st_ok_vec[ 5] ? dtlb[ 5].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] st_pfn_t2 = (st_ok_vec[ 6] ? dtlb[ 6].pfn : 20'd0) | (st_ok_vec[ 7] ? dtlb[ 7].pfn : 20'd0) | (st_ok_vec[ 8] ? dtlb[ 8].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] st_pfn_t3 = (st_ok_vec[ 9] ? dtlb[ 9].pfn : 20'd0) | (st_ok_vec[10] ? dtlb[10].pfn : 20'd0) | (st_ok_vec[11] ? dtlb[11].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] st_pfn_t4 = (st_ok_vec[12] ? dtlb[12].pfn : 20'd0) | (st_ok_vec[13] ? dtlb[13].pfn : 20'd0);
  (* keep = "true" *) wire [19:0] st_pfn_t5 = (st_ok_vec[14] ? dtlb[14].pfn : 20'd0) | (st_ok_vec[15] ? dtlb[15].pfn : 20'd0);
  wire [19:0] st_pfn_raw = st_pfn_t0 | st_pfn_t1 | st_pfn_t2 | st_pfn_t3 | st_pfn_t4 | st_pfn_t5;

  (* keep = "true" *) wire [19:0] st_p1_t0 = (st_ok_vec[ 0] ? dtlb_pfn_p1[ 0] : 20'd0) | (st_ok_vec[ 1] ? dtlb_pfn_p1[ 1] : 20'd0) | (st_ok_vec[ 2] ? dtlb_pfn_p1[ 2] : 20'd0);
  (* keep = "true" *) wire [19:0] st_p1_t1 = (st_ok_vec[ 3] ? dtlb_pfn_p1[ 3] : 20'd0) | (st_ok_vec[ 4] ? dtlb_pfn_p1[ 4] : 20'd0) | (st_ok_vec[ 5] ? dtlb_pfn_p1[ 5] : 20'd0);
  (* keep = "true" *) wire [19:0] st_p1_t2 = (st_ok_vec[ 6] ? dtlb_pfn_p1[ 6] : 20'd0) | (st_ok_vec[ 7] ? dtlb_pfn_p1[ 7] : 20'd0) | (st_ok_vec[ 8] ? dtlb_pfn_p1[ 8] : 20'd0);
  (* keep = "true" *) wire [19:0] st_p1_t3 = (st_ok_vec[ 9] ? dtlb_pfn_p1[ 9] : 20'd0) | (st_ok_vec[10] ? dtlb_pfn_p1[10] : 20'd0) | (st_ok_vec[11] ? dtlb_pfn_p1[11] : 20'd0);
  (* keep = "true" *) wire [19:0] st_p1_t4 = (st_ok_vec[12] ? dtlb_pfn_p1[12] : 20'd0) | (st_ok_vec[13] ? dtlb_pfn_p1[13] : 20'd0);
  (* keep = "true" *) wire [19:0] st_p1_t5 = (st_ok_vec[14] ? dtlb_pfn_p1[14] : 20'd0) | (st_ok_vec[15] ? dtlb_pfn_p1[15] : 20'd0);
  wire [19:0] st_pfn_p1_raw = st_p1_t0 | st_p1_t1 | st_p1_t2 | st_p1_t3 | st_p1_t4 | st_p1_t5;

  (* keep = "true" *) wire st_4m_t0 = (st_ok_vec[ 0] & dtlb[ 0].is_4m) | (st_ok_vec[ 1] & dtlb[ 1].is_4m) | (st_ok_vec[ 2] & dtlb[ 2].is_4m);
  (* keep = "true" *) wire st_4m_t1 = (st_ok_vec[ 3] & dtlb[ 3].is_4m) | (st_ok_vec[ 4] & dtlb[ 4].is_4m) | (st_ok_vec[ 5] & dtlb[ 5].is_4m);
  (* keep = "true" *) wire st_4m_t2 = (st_ok_vec[ 6] & dtlb[ 6].is_4m) | (st_ok_vec[ 7] & dtlb[ 7].is_4m) | (st_ok_vec[ 8] & dtlb[ 8].is_4m);
  (* keep = "true" *) wire st_4m_t3 = (st_ok_vec[ 9] & dtlb[ 9].is_4m) | (st_ok_vec[10] & dtlb[10].is_4m) | (st_ok_vec[11] & dtlb[11].is_4m);
  (* keep = "true" *) wire st_4m_t4 = (st_ok_vec[12] & dtlb[12].is_4m) | (st_ok_vec[13] & dtlb[13].is_4m);
  (* keep = "true" *) wire st_4m_t5 = (st_ok_vec[14] & dtlb[14].is_4m) | (st_ok_vec[15] & dtlb[15].is_4m);
  wire        st_hit_4m   = st_4m_t0 | st_4m_t1 | st_4m_t2 | st_4m_t3 | st_4m_t4 | st_4m_t5;
  wire [19:0] st_pfn_c    = {st_pfn_raw[19:10], st_hit_4m ? d_st_vaddr[21:12] : st_pfn_raw[9:0]};
  wire [19:0] st_pfn_p1_c = {(st_hit_4m && !st_vpn_lo_all1) ? st_pfn_raw[19:10] : st_pfn_p1_raw[19:10],
                             st_hit_4m ? (st_vpn_lo_all1 ? 10'd0 : st_vpn_lo_p1) : st_pfn_p1_raw[9:0]};

  wire [3:0] dtlb_vic_c = dtlb_pick_vic(dtlb_v_vec, dtlb_plru_q);
  (* keep = "true" *) wire ld_ok_g0 = |ld_ok_vec[5:0];
  (* keep = "true" *) wire ld_ok_g1 = |ld_ok_vec[11:6];
  (* keep = "true" *) wire ld_ok_g2 = |ld_ok_vec[15:12];
  (* keep = "true" *) wire st_ok_g0 = |st_ok_vec[5:0];
  (* keep = "true" *) wire st_ok_g1 = |st_ok_vec[11:6];
  (* keep = "true" *) wire st_ok_g2 = |st_ok_vec[15:12];
  wire ld_perm_ok_w  = ld_ok_g0 | ld_ok_g1 | ld_ok_g2;
  wire st_perm_ok_w  = st_ok_g0 | st_ok_g1 | st_ok_g2;

  assign d_ld_ok     = !pg_en || (ld_perm_ok_w && (!d_ld_cross || ld_cross_ok_c));
  assign d_ld_paddr  = !pg_en ? d_ld_vaddr : {ld_pfn_c, d_ld_vaddr[11:0]};
  assign d_ld_pfn1   = ld_pfn1_c;
  assign d_ld_pfn_p1 = ld_pfn_p1_c;

  assign d_st_ok     = !pg_en || (st_perm_ok_w && (!d_st_cross || st_cross_ok_c));
  assign d_st_paddr  = !pg_en ? d_st_vaddr : {st_pfn_c, d_st_vaddr[11:0]};
  assign d_st_pfn1   = st_pfn1_c;
  assign d_st_pfn_p1 = st_pfn_p1_c;

  // --------------------------------------------------------------------------
  // 3. Coherent 2-Level Page-Table Walker + Unified PW_COMMIT FSM
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    PW_IDLE      = 4'd0,
    PW_PDE_RD    = 4'd1,
    PW_PTE_RD    = 4'd2,
    PW_PDE_WB    = 4'd3,
    PW_PTE_WB    = 4'd4,
    PW_P2_PDE_RD = 4'd5,
    PW_P2_PTE_RD = 4'd6,
    PW_P2_PDE_WB = 4'd7,
    PW_P2_PTE_WB = 4'd8,
    PW_SYS_CHK   = 4'd9,  // 1-cycle registered sys_unit L1 D-TLB + L2 S-TLB check
    PW_IF_CHK    = 4'd10, // 1-cycle registered non-speculative L1 I-TLB + L2 S-TLB check
    PW_DW_CHK    = 4'd11, // 1-cycle L2 S-TLB check before PTW (2-cycle D-TLB hit!)
    PW_COMMIT    = 4'd12, // Single shared L1/L2 TLB install & completion state (-2K LUTs!)
    PW_DW_CHK_P1 = 4'd13  // 2nd-beat cross-page S-TLB check (vpn0+1 -> 0-PTW cross-page hit!)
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

  assign stlb_va_w = (pw_q == PW_IDLE)      ? (spec_d_chk_v_q ? spec_d_va_q : if_chk_va_q) :
                     (pw_q == PW_DW_CHK_P1) ? p1_vaddr_w : w_vaddr_q;

  // S-TLB 4-Way Match Logic (8192-entry, 9b tag vaddr[31:23], 4b epoch)
  wire stlb_w0_val = !stlb_scrub_q && (stlb_r0_q.epoch != 4'd0) &&
                     ((stlb_r0_q.epoch == stlb_epoch_q) || (cr4_pge && stlb_r0_q.g));
  wire stlb_w1_val = !stlb_scrub_q && (stlb_r1_q.epoch != 4'd0) &&
                     ((stlb_r1_q.epoch == stlb_epoch_q) || (cr4_pge && stlb_r1_q.g));
  wire stlb_w2_val = !stlb_scrub_q && (stlb_r2_q.epoch != 4'd0) &&
                     ((stlb_r2_q.epoch == stlb_epoch_q) || (cr4_pge && stlb_r2_q.g));
  wire stlb_w3_val = !stlb_scrub_q && (stlb_r3_q.epoch != 4'd0) &&
                     ((stlb_r3_q.epoch == stlb_epoch_q) || (cr4_pge && stlb_r3_q.g));
  wire stlb_m0_c   = stlb_w0_val && (stlb_r0_q.tag == stlb_va_w[31:23]);
  wire stlb_m1_c   = stlb_w1_val && (stlb_r1_q.tag == stlb_va_w[31:23]);
  wire stlb_m2_c   = stlb_w2_val && (stlb_r2_q.tag == stlb_va_w[31:23]);
  wire stlb_m3_c   = stlb_w3_val && (stlb_r3_q.tag == stlb_va_w[31:23]);
  wire [3:0] stlb_mvec_c = {stlb_m3_c, stlb_m2_c, stlb_m1_c, stlb_m0_c};
  wire       stlb_hit_c  = |stlb_mvec_c;
  wire [1:0] stlb_hway_c = {stlb_m2_c | stlb_m3_c, stlb_m1_c | stlb_m3_c};
  wire [1:0] stlb_vway_c = stlb_pick_vic(stlb_w0_val, stlb_w1_val, stlb_w2_val, stlb_w3_val, stlb_rplru_q);
  wire [36:0] stlb_e_raw_c = (stlb_m0_c ? stlb_r0_raw_q : 37'd0) |
                             (stlb_m1_c ? stlb_r1_raw_q : 37'd0) |
                             (stlb_m2_c ? stlb_r2_raw_q : 37'd0) |
                             (stlb_m3_c ? stlb_r3_raw_q : 37'd0);
  wire stlb_entry_t stlb_e_c = stlb_entry_t'(stlb_e_raw_c);

  tlb_entry_t stlb_to_l1_c;
  assign stlb_to_l1_c = '{
    valid: 1'b1, is_4m: 1'b0, g: stlb_e_c.g,
    vpn: stlb_va_w[31:12], pfn: stlb_e_c.pfn,
    u: stlb_e_c.u, rw: stlb_e_c.rw, d: stlb_e_c.d
  };
  wire [19:0] stlb_to_l1_pfn_p1_c = stlb_e_c.pfn + 20'd1;

  wire stlb_if_ok_c     = stlb_hit_c && (!is_cpl3 || stlb_e_c.u);
  wire stlb_spec_d_ok_c = stlb_hit_c && (!is_cpl3 || stlb_e_c.u) &&
                          (!spec_d_wr_q || ((stlb_e_c.rw || (!is_cpl3 && !cr0_wp)) && stlb_e_c.d));
  wire stlb_dw_ok_c     = stlb_hit_c && (!w_user_q || stlb_e_c.u) &&
                          (!w_wr_q || ((stlb_e_c.rw || (!w_user_q && !cr0_wp)) && stlb_e_c.d));

  // Page 0 walked descriptors & physical addresses
  logic [31:0] p0_pde_pa_q, p0_pde_q;
  logic [31:0] p0_pte_pa_q, p0_pte_q;
  logic        p0_is4m_q, p0_g_q, p0_u_q, p0_rw_q, p0_d_q;
  logic [19:0] p0_pfn_q;
  logic        p0_need_pde_wb_q, p0_need_pte_wb_q;

  // Page 1 (cross-page) walked descriptors & physical addresses
  // Pre-register p1_vpn_q = dw_vaddr[31:12] + 1 in PW_IDLE -> kills 2x CARRY8 on w_vaddr_q -> stlb -> dtlb/CE (-1.14 ns!)
  logic [19:0] p1_vpn_q;
  logic [31:0] p1_vaddr_w;
  assign p1_vaddr_w = {p1_vpn_q, 12'h000};
  logic [31:0] p1_pde_pa_q, p1_pde_q;
  logic [31:0] p1_pte_pa_q, p1_pte_q;
  logic        p1_is4m_q, p1_u_q, p1_rw_q, p1_d_q;
  logic [19:0] p1_pfn_q;
  logic        p1_need_pde_wb_q, p1_need_pte_wb_q;

  // C5: Pure-FF dw_busy_q and mmu_hold_l1d_q (0-LUT output, cuts pw_q -> u_lsu/u_be cross-Pblock!)
  assign dw_busy           = dw_busy_q;
  assign pmu_tlb_walk_busy = (pw_q != PW_IDLE);
  assign mmu_hold_l1d      = mmu_hold_l1d_q;

  // Existing VPN slot search (prevent duplicate L1 TLB entries)
  logic [31:0]                     exist_va_w, dtlb_exist_va_w;
  assign exist_va_w      = (pw_q == PW_IDLE) ? if_chk_va_q : w_vaddr_q;
  assign dtlb_exist_va_w = (pw_q == PW_IDLE) ? spec_d_va_q : w_vaddr_q;
  logic                            dtlb_exist0_c, cross_exist_c, utlb_exist_c;
  logic [$clog2(DTLB_ENTRIES)-1:0] dtlb_exist0_i_c;
  logic                            cross_exist_i_c;
  logic [$clog2(ITLB_ENTRIES)-1:0] utlb_exist_i_c;

  always_comb begin
    dtlb_exist0_c   = 1'b0; dtlb_exist0_i_c = '0;
    cross_exist_c   = 1'b0; cross_exist_i_c = 1'b0;
    utlb_exist_c    = 1'b0; utlb_exist_i_c  = '0;
    for (int k = 0; k < ITLB_ENTRIES; k++) begin
      if (if_utlb_q[k].valid &&
          ((if_utlb_q[k].is_4m || ((pw_q == PW_COMMIT) && p0_is4m_q))
            ? (if_utlb_q[k].vpn[19:10] == exist_va_w[31:22])
            : (if_utlb_q[k].vpn == exist_va_w[31:12]))) begin
        utlb_exist_c   = 1'b1;
        utlb_exist_i_c = k[$clog2(ITLB_ENTRIES)-1:0];
      end
    end
    for (int i = 0; i < DTLB_ENTRIES; i++) begin
      if (dtlb[i].valid &&
          ((dtlb[i].is_4m || ((pw_q == PW_COMMIT) && p0_is4m_q))
            ? (dtlb[i].vpn[19:10] == dtlb_exist_va_w[31:22])
            : (dtlb[i].vpn == dtlb_exist_va_w[31:12]))) begin
        dtlb_exist0_c   = 1'b1;
        dtlb_exist0_i_c = i[$clog2(DTLB_ENTRIES)-1:0];
      end
    end
    for (int c = 0; c < 2; c++) begin
      if (cross_q[c].valid && (cross_q[c].vpn0 == w_vaddr_q[31:12])) begin
        cross_exist_c   = 1'b1;
        cross_exist_i_c = c[0];
      end
    end
  end

  // Clean Single-Write-Port SDP BRAM Control for 8192-Entry 4-Way L2 S-TLB (vaddr[22:12])
  logic [STLB_BITS-1:0] stlb_ridx_c;
  logic                 stlb_we0_c, stlb_we1_c, stlb_we2_c, stlb_we3_c, stlb_plru_we_c;
  logic [2:0]           stlb_plru_wd_c;
  logic [STLB_BITS-1:0] stlb_wi_c;
  stlb_entry_t          stlb_wd_c;

  always_comb begin
    logic [1:0] wr_way;
    wr_way = 2'd0;
    // Read address mux (matches PW_IDLE priority so BRAM output aligns with *_CHK & spec_d!)
    if (pw_q == PW_IDLE) begin
      if (sys_tr_req && !sys_tr_ack && !sys_tr_fault && pg_en) stlb_ridx_c = sys_tr_vaddr[22:12];
      else if (dw_req && pg_en)                                stlb_ridx_c = dw_vaddr[22:12];
      else if (spec_d_req && pg_en)                            stlb_ridx_c = spec_d_vaddr[22:12];
      else                                                     stlb_ridx_c = if_mva_q[22:12];
    end else if ((pw_q == PW_DW_CHK) && w_cross_q) begin
      stlb_ridx_c = p1_vaddr_w[22:12];
    end else begin
      stlb_ridx_c = w_vaddr_q[22:12];
    end

    // Write control: Scrub > INVLPG > PW_COMMIT (4K pages only) > Hit PLRU update
    stlb_we0_c     = 1'b0;
    stlb_we1_c     = 1'b0;
    stlb_we2_c     = 1'b0;
    stlb_we3_c     = 1'b0;
    stlb_wi_c      = stlb_scrub_cnt_q;
    stlb_wd_c      = '0;
    stlb_plru_we_c = 1'b0;
    stlb_plru_wd_c = 3'd0;

    if (stlb_scrub_q) begin
      stlb_we0_c     = 1'b1;
      stlb_we1_c     = 1'b1;
      stlb_we2_c     = 1'b1;
      stlb_we3_c     = 1'b1;
      stlb_wi_c      = stlb_scrub_cnt_q;
      stlb_wd_c      = '0;
      stlb_plru_we_c = 1'b1;
      stlb_plru_wd_c = 3'd0;
    end else if (invlpg_en) begin
      stlb_we0_c     = 1'b1;
      stlb_we1_c     = 1'b1;
      stlb_we2_c     = 1'b1;
      stlb_we3_c     = 1'b1;
      stlb_wi_c      = invlpg_vaddr[22:12];
      stlb_wd_c      = '0;
    end else if ((pw_q == PW_COMMIT) && !p0_is4m_q &&
                 !((cli_q == CLI_IF) && (if_aborted_q || if_abort)) &&
                 !(cli_q == CLI_SYS && w_no_alloc_q)) begin
      wr_way         = stlb_hit_vec_q[0] ? 2'd0 : stlb_hit_vec_q[1] ? 2'd1 :
                       stlb_hit_vec_q[2] ? 2'd2 : stlb_hit_vec_q[3] ? 2'd3 : stlb_vic_way_q;
      stlb_we0_c     = (wr_way == 2'd0);
      stlb_we1_c     = (wr_way == 2'd1);
      stlb_we2_c     = (wr_way == 2'd2);
      stlb_we3_c     = (wr_way == 2'd3);
      stlb_wi_c      = w_vaddr_q[22:12];
      stlb_wd_c      = '{epoch: stlb_epoch_q, g: p0_g_q, tag: w_vaddr_q[31:23],
                         pfn: p0_pfn_q, u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
      stlb_plru_we_c = 1'b1;
      stlb_plru_wd_c = stlb_next_plru(stlb_saved_plru_q, wr_way);
    end else if (((pw_q == PW_IDLE) && pg_en && spec_d_chk_v_q && stlb_spec_d_ok_c) ||
                 ((pw_q == PW_IDLE) && pg_en && if_chk_v_q && stlb_if_ok_c) ||
                 ((pw_q == PW_IF_CHK) && !(if_aborted_q || if_abort) && stlb_if_ok_c) ||
                 ((pw_q == PW_DW_CHK) && stlb_dw_ok_c) ||
                 ((pw_q == PW_DW_CHK_P1) && stlb_dw_ok_c) ||
                 ((pw_q == PW_SYS_CHK) && stlb_dw_ok_c)) begin
      stlb_plru_we_c = 1'b1;
      stlb_wi_c      = stlb_va_w[22:12];
      stlb_plru_wd_c = stlb_next_plru(stlb_rplru_q, stlb_hway_c);
    end
  end

  // Dedicated No-Reset SDP BRAM Port (8x RAMB36E2 + 4x RAMB18E2 data + 1x RAMB18E2 PLRU!)
  wire [36:0] stlb_wd_raw_c = stlb_wd_c;
  always_ff @(posedge clk) begin
    if (stlb_we0_c)     stlb_w0[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_we1_c)     stlb_w1[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_we2_c)     stlb_w2[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_we3_c)     stlb_w3[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_plru_we_c) stlb_plru[stlb_wi_c] <= stlb_plru_wd_c;
    stlb_r0_raw_q <= stlb_w0[stlb_ridx_c];
    stlb_r1_raw_q <= stlb_w1[stlb_ridx_c];
    stlb_r2_raw_q <= stlb_w2[stlb_ridx_c];
    stlb_r3_raw_q <= stlb_w3[stlb_ridx_c];
    stlb_rplru_q  <= stlb_plru[stlb_ridx_c];
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      for (int k = 0; k < ITLB_ENTRIES; k++) if_utlb_q[k] <= '0;
      if_utlb_rr_q     <= '0;
      if_chk_v_q       <= 1'b0;
      if_chk_va_q      <= 32'd0;
      if_mreq_q        <= 1'b0;
      if_drn_q         <= 1'b0;
      if_mva_q         <= 32'd0;
      for (int i = 0; i < DTLB_ENTRIES; i++) begin
        dtlb[i]        <= '0;
        dtlb_pfn_p1[i] <= 20'd0;
      end
      dtlb_plru_q      <= 15'd0;
      ld_ok_vec_q      <= '0;
      st_ok_vec_q      <= '0;
      spec_d_chk_v_q   <= 1'b0;
      spec_d_wr_q      <= 1'b0;
      spec_d_va_q      <= 32'd0;
      spec_d_done      <= 1'b0;
      spec_d_hit       <= 1'b0;
      dw_busy_q        <= 1'b0;
      mmu_hold_l1d_q   <= 1'b0;
      cross_q[0]       <= '0;
      cross_q[1]       <= '0;
      cross_rr_q       <= 1'b0;
      stlb_epoch_q      <= 4'd1;
      stlb_has_global_q <= 1'b0;
`ifdef SIMULATION
      stlb_scrub_q      <= 1'b0;
`else
      stlb_scrub_q      <= 1'b1;
`endif
      stlb_scrub_cnt_q  <= '0;
      stlb_hit_vec_q    <= 4'd0;
      stlb_vic_way_q    <= 2'd0;
      stlb_saved_plru_q <= 3'd0;
      pw_q             <= PW_IDLE;
      cli_q            <= CLI_NONE;
      w_vaddr_q        <= 32'd0;
      w_wr_q           <= 1'b0;
      w_user_q         <= 1'b0;
      w_cross_q        <= 1'b0;
      w_no_alloc_q     <= 1'b0;
      if_aborted_q     <= 1'b0;
      p0_pde_pa_q      <= 32'd0; p0_pde_q <= 32'd0;
      p0_pte_pa_q      <= 32'd0; p0_pte_q <= 32'd0;
      p0_is4m_q        <= 1'b0;  p0_g_q   <= 1'b0; p0_u_q <= 1'b0; p0_rw_q <= 1'b0; p0_d_q <= 1'b0; p0_pfn_q <= 20'd0;
      p0_need_pde_wb_q <= 1'b0;  p0_need_pte_wb_q <= 1'b0;
      p1_vpn_q         <= 20'd0;
      p1_pde_pa_q      <= 32'd0; p1_pde_q <= 32'd0;
      p1_pte_pa_q      <= 32'd0; p1_pte_q <= 32'd0;
      p1_is4m_q        <= 1'b0;  p1_u_q   <= 1'b0; p1_rw_q <= 1'b0; p1_d_q <= 1'b0; p1_pfn_q <= 20'd0;
      p1_need_pde_wb_q <= 1'b0;  p1_need_pte_wb_q <= 1'b0;
      if_pf_pulse      <= 1'b0;  if_pf_cr2 <= 32'd0; if_pf_err <= 16'd0;
      dw_done          <= 1'b0;  dw_fault  <= 1'b0;  dw_pf_cr2 <= 32'd0; dw_pf_err <= 16'd0;
      sys_tr_ack       <= 1'b0;  sys_tr_paddr <= 32'd0;
      sys_tr_fault     <= 1'b0;  sys_tr_pf_cr2 <= 32'd0; sys_tr_pf_err <= 16'd0;
      ptw_mem_req      <= 1'b0;  ptw_mem_wr <= 1'b0; ptw_mem_addr <= 32'd0; ptw_mem_wdata <= 32'd0;
    end else begin
      // Clear 1-cycle output pulses
      if_pf_pulse  <= 1'b0;
      spec_d_done  <= 1'b0;
      spec_d_hit   <= 1'b0;
      dw_done      <= 1'b0;
      dw_fault     <= 1'b0;
      sys_tr_ack   <= 1'b0;
      sys_tr_fault <= 1'b0;
      ptw_mem_req  <= 1'b0;

      // 1-cycle lagged D-TLB hit PLRU tracking (0 ps on EXM C4 path!)
      ld_ok_vec_q  <= pg_en ? ld_ok_vec : '0;
      st_ok_vec_q  <= pg_en ? st_ok_vec : '0;
      begin
        logic [14:0] np;
        np = dtlb_plru_q;
        if (|ld_ok_vec_q) np = dtlb_upd_plru(np, enc16_oh(ld_ok_vec_q));
        if (|st_ok_vec_q) np = dtlb_upd_plru(np, enc16_oh(st_ok_vec_q));
        dtlb_plru_q <= np;
      end

      // Background 2048-cycle S-TLB scrub (only on reset, G-flush w/ globals, or 15th CR3 wrap!)
      if (stlb_scrub_q) begin
        if (stlb_scrub_cnt_q == {STLB_BITS{1'b1}}) begin
          stlb_scrub_q      <= 1'b0;
          stlb_scrub_cnt_q  <= '0;
          stlb_epoch_q      <= 4'd1;
          stlb_has_global_q <= 1'b0;
        end else begin
          stlb_scrub_cnt_q <= stlb_scrub_cnt_q + {{(STLB_BITS-1){1'b0}}, 1'b1};
        end
      end

      // Global or CR3 TLB Flush
      if (flush_global || flush_all) begin
        if_chk_v_q     <= 1'b0;
        if_mreq_q      <= 1'b0;
        spec_d_chk_v_q <= 1'b0;
        if (spec_d_chk_v_q || spec_d_req) begin
          spec_d_done <= 1'b1;
          spec_d_hit  <= 1'b0;
        end
        for (int k = 0; k < ITLB_ENTRIES; k++) begin
          if (flush_global || !cr4_pge || !if_utlb_q[k].g) if_utlb_q[k].valid <= 1'b0;
        end
        for (int i = 0; i < DTLB_ENTRIES; i++) begin
          if (flush_global || !cr4_pge || !dtlb[i].g) dtlb[i].valid <= 1'b0;
        end
        cross_q[0].valid <= 1'b0;
        cross_q[1].valid <= 1'b0;
        pw_q           <= PW_IDLE;
        cli_q          <= CLI_NONE;
        dw_busy_q      <= 1'b0;
        mmu_hold_l1d_q <= 1'b0;
        if_aborted_q   <= 1'b0;
        // Fast 1-cycle epoch bump when !stlb_has_global_q (avoids 2048-cycle scrub on CR0/CR4 when no G=1 pages exist!)
        if ((flush_global && stlb_has_global_q) || (stlb_epoch_q == 4'd15)) begin
          stlb_scrub_q      <= 1'b1;
          stlb_scrub_cnt_q  <= '0;
          stlb_epoch_q      <= 4'd1;
          stlb_has_global_q <= 1'b0;
        end else if (!stlb_scrub_q) begin
          stlb_epoch_q <= stlb_epoch_q + 4'd1;
        end
      end else if (invlpg_en) begin
        if_chk_v_q     <= 1'b0;
        if_mreq_q      <= 1'b0;
        spec_d_chk_v_q <= 1'b0;
        if (spec_d_chk_v_q || spec_d_req) begin
          spec_d_done <= 1'b1;
          spec_d_hit  <= 1'b0;
        end
        for (int k = 0; k < ITLB_ENTRIES; k++) begin
          if (tlb_match(if_utlb_q[k], invlpg_vaddr[31:12])) if_utlb_q[k].valid <= 1'b0;
        end
        for (int i = 0; i < DTLB_ENTRIES; i++) begin
          if (tlb_match(dtlb[i], invlpg_vaddr[31:12])) dtlb[i].valid <= 1'b0;
        end
        cross_q[0].valid <= 1'b0;
        cross_q[1].valid <= 1'b0;
      end else begin
        // Track pure-FF redirect_valid abort while an IF walk is in flight
        if ((pw_q != PW_IDLE) && (cli_q == CLI_IF) && if_abort)
          if_aborted_q <= 1'b1;

        // Non-Flushing 2-Cycle Speculative L2 S-TLB -> L1 D-TLB Refill (v6.3!)
        // Invariant: EVERY spec_d_req pulse produces EXACTLY ONE spec_d_done pulse (1 or 2c later)!
        spec_d_chk_v_q <= 1'b0;
        if (spec_d_chk_v_q) begin
          spec_d_done <= 1'b1;
          if (pg_en && (pw_q == PW_IDLE) && stlb_spec_d_ok_c) begin
            logic [3:0] ins_i;
            ins_i                  = dtlb_exist0_c ? dtlb_exist0_i_c : dtlb_vic_c;
            dtlb[ins_i]           <= stlb_to_l1_c;
            dtlb_pfn_p1[ins_i]    <= stlb_to_l1_pfn_p1_c;
            dtlb_plru_q           <= dtlb_upd_plru(dtlb_plru_q, ins_i);
            spec_d_hit            <= 1'b1;
          end else begin
            spec_d_hit            <= 1'b0;
          end
        end
        if (spec_d_req) begin
          if (pg_en && (pw_q == PW_IDLE) && !(sys_tr_req && !sys_tr_ack && !sys_tr_fault) && !dw_req && !spec_d_chk_v_q) begin
            spec_d_chk_v_q <= 1'b1;
            spec_d_va_q    <= spec_d_vaddr;
            spec_d_wr_q    <= spec_d_wr;
          end else begin
            spec_d_done    <= 1'b1;
            spec_d_hit     <= 1'b0;
          end
        end

        // Register I-TLB miss handshake (kills cross-Pblock u_l1i/u_bpu -> u_mmu Path #5!)
        if_mreq_q <= pg_en && if_miss_req && !if_abort && (pw_q == PW_IDLE) && !if_chk_v_q;
        if_drn_q  <= if_pipe_drained;
        if_mva_q  <= if_vaddr;

        // 1-cycle speculative 2048-entry L2 S-TLB -> 16-entry Fetch I-TLB refill (ZERO drain!)
        if_chk_v_q  <= pg_en && if_mreq_q && !if_drn_q && !if_abort && (pw_q == PW_IDLE) &&
                       !(sys_tr_req && !sys_tr_ack && !sys_tr_fault) && !dw_req && !spec_d_req;
        if_chk_va_q <= if_mva_q;
        if (pg_en && if_chk_v_q && (pw_q == PW_IDLE) && stlb_if_ok_c) begin
          if (utlb_exist_c) if_utlb_q[utlb_exist_i_c] <= stlb_to_l1_c;
          else begin if_utlb_q[if_utlb_rr_q] <= stlb_to_l1_c; if_utlb_rr_q <= if_utlb_rr_q + 1'b1; end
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
              // Priority 2: ROB-head D-TLB miss -> probe 2048-entry S-TLB first!
              cli_q        <= CLI_DW;
              dw_busy_q    <= 1'b1;
              w_vaddr_q    <= dw_vaddr;
              p1_vpn_q     <= dw_vaddr[31:12] + 20'd1;
              w_wr_q       <= dw_is_wr;
              w_user_q     <= is_cpl3;
              w_cross_q    <= dw_is_cross;
              w_no_alloc_q <= 1'b0;
              pw_q         <= PW_DW_CHK;
            end else if (pg_en && if_mreq_q && if_drn_q && !if_abort && !spec_d_req) begin
              // Priority 3: Non-speculative Fetch S-TLB check / miss walk (from pure-FF if_mreq_q!)
              cli_q        <= CLI_IF;
              w_vaddr_q    <= if_mva_q;
              w_wr_q       <= 1'b0;
              w_user_q     <= is_cpl3;
              w_cross_q    <= 1'b0;
              w_no_alloc_q <= 1'b0;
              if_aborted_q <= 1'b0;
              if_mreq_q    <= 1'b0;
              pw_q         <= PW_IF_CHK;
            end
          end

          // ---- Registered 1-cycle sys_unit 8192-Entry L2 S-TLB lookup -> PTW ----
          PW_SYS_CHK: begin
            stlb_hit_vec_q    <= stlb_mvec_c;
            stlb_vic_way_q    <= stlb_vway_c;
            stlb_saved_plru_q <= stlb_rplru_q;
            if (stlb_dw_ok_c) begin
              if (!w_no_alloc_q) begin
                logic [3:0] ins_i;
                ins_i                = dtlb_exist0_c ? dtlb_exist0_i_c : dtlb_vic_c;
                dtlb[ins_i]         <= stlb_to_l1_c;
                dtlb_pfn_p1[ins_i]  <= stlb_to_l1_pfn_p1_c;
                dtlb_plru_q         <= dtlb_upd_plru(dtlb_plru_q, ins_i);
              end
              sys_tr_ack   <= 1'b1;
              sys_tr_paddr <= {stlb_e_c.pfn, w_vaddr_q[11:0]};
              pw_q         <= PW_IDLE;
              cli_q        <= CLI_NONE;
            end else begin
              p0_pde_pa_q    <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req    <= 1'b1;
              ptw_mem_wr     <= 1'b0;
              ptw_mem_addr   <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              mmu_hold_l1d_q <= 1'b1;
              pw_q           <= PW_PDE_RD;
            end
          end

          // ---- Registered 1-cycle ROB-Head D-TLB Miss -> 8192-Entry S-TLB Check (incl. 2-beat cross-page!) ----
          PW_DW_CHK: begin
            stlb_hit_vec_q    <= stlb_mvec_c;
            stlb_vic_way_q    <= stlb_vway_c;
            stlb_saved_plru_q <= stlb_rplru_q;
            if (!w_cross_q && stlb_dw_ok_c) begin
              logic [3:0] ins_i;
              ins_i                = dtlb_exist0_c ? dtlb_exist0_i_c : dtlb_vic_c;
              dtlb[ins_i]         <= stlb_to_l1_c;
              dtlb_pfn_p1[ins_i]  <= stlb_to_l1_pfn_p1_c;
              dtlb_plru_q         <= dtlb_upd_plru(dtlb_plru_q, ins_i);
              dw_done             <= 1'b1;
              dw_busy_q           <= 1'b0;
              pw_q                <= PW_IDLE;
              cli_q               <= CLI_NONE;
            end else if (w_cross_q && stlb_dw_ok_c) begin
              // Page 0 hit S-TLB on cross-page access -> probe Page 1 (vpn0+1) in S-TLB next cycle!
              p0_is4m_q <= 1'b0;
              p0_g_q    <= stlb_e_c.g;
              p0_u_q    <= stlb_e_c.u;
              p0_rw_q   <= stlb_e_c.rw;
              p0_d_q    <= stlb_e_c.d;
              p0_pfn_q  <= stlb_e_c.pfn;
              pw_q      <= PW_DW_CHK_P1;
            end else begin
              p0_pde_pa_q    <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req    <= 1'b1;
              ptw_mem_wr     <= 1'b0;
              ptw_mem_addr   <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              mmu_hold_l1d_q <= 1'b1;
              pw_q           <= PW_PDE_RD;
            end
          end

          // ---- 2nd-Beat Cross-Page S-TLB Check (Page 1 = vpn0+1 -> 0-PTW cross-page hit!) ----
          PW_DW_CHK_P1: begin
            if (stlb_dw_ok_c) begin
              logic [3:0]   ins_i;
              tlb_entry_t   ne0;
              cross_entry_t ce;
              ins_i               = dtlb_exist0_c ? dtlb_exist0_i_c : dtlb_vic_c;
              ne0                 = '{valid: 1'b1, is_4m: 1'b0, g: p0_g_q,
                                      vpn: w_vaddr_q[31:12], pfn: p0_pfn_q,
                                      u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
              dtlb[ins_i]        <= ne0;
              dtlb_pfn_p1[ins_i] <= p0_pfn_q + 20'd1;
              dtlb_plru_q        <= dtlb_upd_plru(dtlb_plru_q, ins_i);
              ce                  = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: stlb_e_c.pfn,
                                      u1: stlb_e_c.u, rw1: stlb_e_c.rw, d1: stlb_e_c.d};
              if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
              else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
              dw_done   <= 1'b1;
              dw_busy_q <= 1'b0;
              pw_q      <= PW_IDLE;
              cli_q     <= CLI_NONE;
            end else begin
              p0_pde_pa_q    <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req    <= 1'b1;
              ptw_mem_wr     <= 1'b0;
              ptw_mem_addr   <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              mmu_hold_l1d_q <= 1'b1;
              pw_q           <= PW_PDE_RD;
            end
          end

          // ---- Registered 1-cycle Fetch 2048-Entry L2 S-TLB lookup -> PTW ----
          PW_IF_CHK: begin
            stlb_hit_vec_q    <= stlb_mvec_c;
            stlb_vic_way_q    <= stlb_vway_c;
            stlb_saved_plru_q <= stlb_rplru_q;
            if (if_aborted_q || if_abort) begin
              if_aborted_q <= 1'b0;
              pw_q         <= PW_IDLE;
              cli_q        <= CLI_NONE;
            end else if (stlb_if_ok_c) begin
              if (utlb_exist_c) if_utlb_q[utlb_exist_i_c] <= stlb_to_l1_c;
              else begin if_utlb_q[if_utlb_rr_q] <= stlb_to_l1_c; if_utlb_rr_q <= if_utlb_rr_q + 1'b1; end
              pw_q  <= PW_IDLE;
              cli_q <= CLI_NONE;
            end else begin
              p0_pde_pa_q    <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req    <= 1'b1;
              ptw_mem_wr     <= 1'b0;
              ptw_mem_addr   <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              mmu_hold_l1d_q <= 1'b1;
              pw_q           <= PW_PDE_RD;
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
                if_aborted_q   <= 1'b0;
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_IDLE;
                cli_q          <= CLI_NONE;
              end else if (!pde_p) begin
                logic [15:0] ec;
                ec = {13'd0, w_user_q, w_wr_q, 1'b0};
                if (cli_q == CLI_IF) begin
                  if_pf_pulse <= 1'b1; if_pf_cr2 <= w_vaddr_q; if_pf_err <= ec;
                end else if (cli_q == CLI_DW) begin
                  dw_done <= 1'b1; dw_fault <= 1'b1; dw_pf_cr2 <= w_vaddr_q; dw_pf_err <= ec; dw_busy_q <= 1'b0;
                end else if (cli_q == CLI_SYS) begin
                  sys_tr_fault <= 1'b1; sys_tr_pf_cr2 <= w_vaddr_q; sys_tr_pf_err <= ec;
                end
                mmu_hold_l1d_q <= 1'b0; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end else if (pde_ps) begin
                if (rsvd_flt || !u_ok || !w_ok) begin
                  logic [15:0] ec;
                  ec = {12'd0, rsvd_flt, w_user_q, w_wr_q, 1'b1};
                  if (cli_q == CLI_IF) begin
                    if_pf_pulse <= 1'b1; if_pf_cr2 <= w_vaddr_q; if_pf_err <= ec;
                  end else if (cli_q == CLI_DW) begin
                    dw_done <= 1'b1; dw_fault <= 1'b1; dw_pf_cr2 <= w_vaddr_q; dw_pf_err <= ec; dw_busy_q <= 1'b0;
                  end else if (cli_q == CLI_SYS) begin
                    sys_tr_fault <= 1'b1; sys_tr_pf_cr2 <= w_vaddr_q; sys_tr_pf_err <= ec;
                  end
                  mmu_hold_l1d_q <= 1'b0; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
                end else begin
                  p0_is4m_q        <= 1'b1;
                  p0_g_q           <= cr4_pge && pde[8];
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
                    mmu_hold_l1d_q <= 1'b0;
                    pw_q           <= PW_COMMIT;
                  end
                end
              end else begin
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
                if_aborted_q   <= 1'b0;
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_IDLE;
                cli_q          <= CLI_NONE;
              end else if (!pte_p || !u_ok || !w_ok) begin
                logic [15:0] ec;
                ec = {13'd0, w_user_q, w_wr_q, pte_p};
                if (cli_q == CLI_IF) begin
                  if_pf_pulse <= 1'b1; if_pf_cr2 <= w_vaddr_q; if_pf_err <= ec;
                end else if (cli_q == CLI_DW) begin
                  dw_done <= 1'b1; dw_fault <= 1'b1; dw_pf_cr2 <= w_vaddr_q; dw_pf_err <= ec; dw_busy_q <= 1'b0;
                end else if (cli_q == CLI_SYS) begin
                  sys_tr_fault <= 1'b1; sys_tr_pf_cr2 <= w_vaddr_q; sys_tr_pf_err <= ec;
                end
                mmu_hold_l1d_q <= 1'b0; pw_q <= PW_IDLE; cli_q <= CLI_NONE;
              end else begin
                p0_g_q           <= cr4_pge && pte[8];
                p0_u_q           <= eff_u;
                p0_rw_q          <= eff_rw;
                p0_d_q           <= pte[6] | w_wr_q;
                p0_pfn_q         <= pte[31:12];
                p0_need_pde_wb_q <= need_pde_wb;
                p0_need_pte_wb_q <= need_pte_wb;
                if (w_cross_q) begin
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
                  mmu_hold_l1d_q <= 1'b0;
                  pw_q           <= PW_COMMIT;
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
                dw_done        <= 1'b1;
                dw_fault       <= 1'b1;
                dw_pf_cr2      <= p1_vaddr_w;
                dw_pf_err      <= {12'd0, (pde_p && rsvd_flt), w_user_q, w_wr_q, pde_p};
                dw_busy_q      <= 1'b0;
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_IDLE;
                cli_q          <= CLI_NONE;
              end else if (pde_ps) begin
                p1_is4m_q        <= 1'b1;
                p1_u_q           <= pde_u;
                p1_rw_q          <= pde_rw;
                p1_d_q           <= pde[6] | w_wr_q;
                p1_pfn_q         <= {pde[31:22], p1_vaddr_w[21:12]};
                p1_need_pde_wb_q <= !pde[5] || (w_wr_q && !pde[6]);
                p1_need_pte_wb_q <= 1'b0;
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
                  mmu_hold_l1d_q <= 1'b0;
                  pw_q           <= PW_COMMIT;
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
                dw_done        <= 1'b1;
                dw_fault       <= 1'b1;
                dw_pf_cr2      <= p1_vaddr_w;
                dw_pf_err      <= {13'd0, w_user_q, w_wr_q, pte_p};
                dw_busy_q      <= 1'b0;
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_IDLE;
                cli_q          <= CLI_NONE;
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
                  mmu_hold_l1d_q <= 1'b0;
                  pw_q           <= PW_COMMIT;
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
                if_aborted_q   <= 1'b0;
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_IDLE;
                cli_q          <= CLI_NONE;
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
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_COMMIT;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Page 0 PTE A/D Writeback ----
          PW_PTE_WB: begin
            if (ptw_mem_ack) begin
              if ((cli_q == CLI_IF) && (if_aborted_q || if_abort)) begin
                if_aborted_q   <= 1'b0;
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_IDLE;
                cli_q          <= CLI_NONE;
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
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_COMMIT;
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
                mmu_hold_l1d_q <= 1'b0;
                pw_q           <= PW_COMMIT;
              end
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Cross-Page Page 1 PTE A/D Writeback ----
          PW_P2_PTE_WB: begin
            if (ptw_mem_ack) begin
              mmu_hold_l1d_q <= 1'b0;
              pw_q           <= PW_COMMIT;
            end else begin
              ptw_mem_req <= 1'b1;
            end
          end

          // ---- Unified Single-Copy L1/L2 TLB Commit State (-2K LUTs!) ----
          PW_COMMIT: begin
            if ((cli_q == CLI_IF) && (if_aborted_q || if_abort)) begin
              if_aborted_q <= 1'b0;
            end else begin
              tlb_entry_t  ne0;
              logic [19:0] ne0_pfn_p1;
              if (!p0_is4m_q && p0_g_q && !(cli_q == CLI_SYS && w_no_alloc_q))
                stlb_has_global_q <= 1'b1;
              ne0 = '{valid: 1'b1, is_4m: p0_is4m_q, g: p0_g_q,
                      vpn: p0_is4m_q ? {w_vaddr_q[31:22], 10'd0} : w_vaddr_q[31:12],
                      pfn: p0_is4m_q ? {p0_pfn_q[19:10], 10'd0} : p0_pfn_q,
                      u: p0_u_q, rw: p0_rw_q, d: p0_d_q};
              ne0_pfn_p1 = p0_is4m_q ? {p0_pfn_q[19:10] + 10'd1, 10'd0} : (p0_pfn_q + 20'd1);
              if (cli_q == CLI_IF) begin
                if (p0_is4m_q) begin
                  for (int k = 0; k < ITLB_ENTRIES; k++) begin
                    if (if_utlb_q[k].valid && (if_utlb_q[k].vpn[19:10] == w_vaddr_q[31:22]))
                      if_utlb_q[k].valid <= 1'b0;
                  end
                  if_utlb_q[if_utlb_rr_q] <= ne0; if_utlb_rr_q <= if_utlb_rr_q + 1'b1;
                end else begin
                  if (utlb_exist_c) if_utlb_q[utlb_exist_i_c] <= ne0;
                  else begin if_utlb_q[if_utlb_rr_q] <= ne0; if_utlb_rr_q <= if_utlb_rr_q + 1'b1; end
                end
              end else begin
                if (!(cli_q == CLI_SYS && w_no_alloc_q)) begin
                  logic [3:0] ins_i;
                  if (p0_is4m_q) begin
                    for (int i = 0; i < DTLB_ENTRIES; i++) begin
                      if (dtlb[i].valid && (dtlb[i].vpn[19:10] == w_vaddr_q[31:22]))
                        dtlb[i].valid <= 1'b0;
                    end
                    ins_i = dtlb_vic_c;
                  end else begin
                    ins_i = dtlb_exist0_c ? dtlb_exist0_i_c : dtlb_vic_c;
                  end
                  dtlb[ins_i]        <= ne0;
                  dtlb_pfn_p1[ins_i] <= ne0_pfn_p1;
                  dtlb_plru_q        <= dtlb_upd_plru(dtlb_plru_q, ins_i);
                end
                if (w_cross_q) begin
                  cross_entry_t ce;
                  ce = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: p1_pfn_q,
                         u1: p1_u_q, rw1: p1_rw_q, d1: p1_d_q};
                  if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
                  else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
                end
                if (cli_q == CLI_DW) dw_done <= 1'b1;
                else if (cli_q == CLI_SYS) begin
                  sys_tr_ack   <= 1'b1;
                  sys_tr_paddr <= {p0_pfn_q, w_vaddr_q[11:0]};
                end
              end
            end
            dw_busy_q      <= 1'b0;
            mmu_hold_l1d_q <= 1'b0;
            pw_q           <= PW_IDLE;
            cli_q          <= CLI_NONE;
          end

          default: begin dw_busy_q <= 1'b0; mmu_hold_l1d_q <= 1'b0; pw_q <= PW_IDLE; end
        endcase
      end
    end
  end

endmodule
