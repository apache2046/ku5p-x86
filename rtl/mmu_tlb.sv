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
module mmu_tlb (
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
  output logic        itlb_chg,       // an L1 I-TLB entry was replaced or flushed (registered)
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
  input  logic        d_ld_en,        // a load is in the address stage (d_ld_vaddr is stale otherwise): only for the replacement bits
  input  logic [31:0] d_ld_vaddr,
  input  logic        d_ld_cross,
  output logic        d_ld_ok,        // 1 -> d_ld_paddr (& d_ld_pfn1 if cross) ready!
  output logic [31:0] d_ld_paddr,
  output logic [19:0] d_ld_pfn1,
  output logic [19:0] d_ld_pfn_p1,    // pre-added PFN+1 (kills post-TLB 28b/20b CARRY8!)
  input  logic        a20m,           // address bit 20 is forced to 0
  output logic        d_ld_dev,       // the (masked) physical address belongs to a device: VGA window A0000h-BFFFFh or C0000000h and above

  input  logic        d_st_en,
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
  input  logic        ret_insn,       // an instruction retires in this clock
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

  // --------------------------------------------------------------------------
  // L1 TLBs: 64 sets x 2 ways each in LUTRAM (v7: 128 entries = 512 KiB reach, 8x the former
  // 16-entry FF CAMs, no 16-way AND-OR trees). Valid = 4-bit epoch (1-cycle flush; 64-cycle scrub on wrap).
  // 4 MiB pages are installed as 4 KiB splinters. Entries are written one cycle after the S-TLB/PTW result.
  // --------------------------------------------------------------------------
  localparam int L1T_BITS = 6;
  localparam int L1T_SETS = (1 << L1T_BITS);
  localparam int L1T_TAG  = 20 - L1T_BITS;
  typedef struct packed {
    logic [3:0]         ep;
    logic [L1T_TAG-1:0] tag;
    logic               u;
  } l1t_tag_t;
  typedef struct packed {
    logic        rw;
    logic        d;
    logic [1:0]  dev;            // device address: with address bit 20 masked, as it is
    logic [19:0] pfn;
    logic [19:0] pfn_p1;
  } l1t_dat_t;
  function automatic logic dev_pfn(input logic [19:0] p);
    return (p[19:5] == 15'h0005) || (p[19:18] == 2'b11);
  endfunction
  localparam int L1T_TW = $bits(l1t_tag_t);
  localparam int L1T_DW = $bits(l1t_dat_t);
  // Fetch I-TLB
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] it_tag0 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] it_tag1 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [19:0]       it_pfn0 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [19:0]       it_pfn1 [0:L1T_SETS-1];
  // D-TLB: one full copy per lookup port (load, store) + a tag copy for the install-way choice
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] dl_tag0 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] dl_tag1 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_DW-1:0] dl_dat0 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_DW-1:0] dl_dat1 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] ds_tag0 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] ds_tag1 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_DW-1:0] ds_dat0 [0:L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_DW-1:0] ds_dat1 [0:L1T_SETS-1];
  // Install-side tag copies (shared by I and D: only one install per cycle) + LRU bits
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] ix_tag0 [0:2*L1T_SETS-1];
  (* ram_style = "distributed" *) logic [L1T_TW-1:0] ix_tag1 [0:2*L1T_SETS-1];
  logic [L1T_SETS-1:0] it_lru_q, dt_lru_q;      // 1 -> way 1 is the victim
  logic [3:0]          l1t_ep_q;                // current L1 TLB epoch (1..15)
  logic                l1t_scrub_q;
  logic [L1T_BITS-1:0] l1t_scrub_i_q;
  // Registered install port (S-TLB hit / PTW commit -> next cycle LUTRAM write)
  logic                ins_i_q, ins_d_q;
  logic                ins_dw_q;                // ... for the instruction at the ROB head
  logic [19:0]         ins_vpn_q, ins_pfn_q;
  logic                ins_u_q, ins_rw_q, ins_dty_q;
  // 1-cycle lagged hit tracking for LRU (0 ps on the EXM / F1 paths)
  logic                lh_v_q, lh_w_q, sh_v_q, sh_w_q, ih_v_q, ih_w_q;
  logic [L1T_BITS-1:0] lh_i_q, sh_i_q, ih_i_q;
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < L1T_SETS; i++) begin
      it_tag0[i] = '0; it_tag1[i] = '0; it_pfn0[i] = '0; it_pfn1[i] = '0;
      dl_tag0[i] = '0; dl_tag1[i] = '0; dl_dat0[i] = '0; dl_dat1[i] = '0;
      ds_tag0[i] = '0; ds_tag1[i] = '0; ds_dat0[i] = '0; ds_dat1[i] = '0;
    end
    for (int i = 0; i < 2*L1T_SETS; i++) begin ix_tag0[i] = '0; ix_tag1[i] = '0; end
  end
`endif
  logic        spec_d_chk_v_q, spec_d_wr_q;
  logic [31:0] spec_d_va_q;
  logic        dw_busy_q, mmu_hold_l1d_q;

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
  // One bit for every 4 MiB of the linear space: its translations came from a 4 MiB page and lie in the S-TLB as 4 KiB splinters, in up to 1024 sets. INVLPG of an
  // address there drops everything (one clock later); elsewhere only the set of the address. A bit that stays set while nothing of its 4 MiB is in the TLB does no harm,
  // so flushes leave the bits alone. (One flag for the whole TLB, cleared by the scrub, made every INVLPG a full flush, and with global pages one scrub started the next.)
  (* ram_style = "distributed" *) logic lp_mem [0:1023];
  logic                 lp_w_q;            // the bit of the walk's address (w_vaddr_q)
  logic                 lp_set_q;          // the walk found the first 4 MiB page there: set it
  logic                 inv_lp_q;          // the INVLPG of the clock before hit such an address: full flush, clear it
  logic [9:0]           inv_lpa_q;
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
    for (int i = 0; i < 1024; i++) lp_mem[i] = 1'b0;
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

  wire is_cpl3 = (cpl == 2'd3);

  // --------------------------------------------------------------------------
  // 1. Fetch I-TLB lookup (combinational: 1 LUTRAM read + 19-bit tag compare + 2:1 way mux)
  // --------------------------------------------------------------------------
  wire l1t_tag_t it_t0 = l1t_tag_t'(it_tag0[if_vaddr[12 +: L1T_BITS]]);
  wire l1t_tag_t it_t1 = l1t_tag_t'(it_tag1[if_vaddr[12 +: L1T_BITS]]);
  wire if_h0 = (it_t0.ep == l1t_ep_q) && (it_t0.tag == if_vaddr[31 -: L1T_TAG]) && (!is_cpl3 || it_t0.u);
  wire if_h1 = (it_t1.ep == l1t_ep_q) && (it_t1.tag == if_vaddr[31 -: L1T_TAG]) && (!is_cpl3 || it_t1.u);
  assign if_utlb_hit = !pg_en || ((if_h0 || if_h1) && !l1t_scrub_q);
  assign if_paddr    = !pg_en ? if_vaddr
                              : {if_h1 ? it_pfn1[if_vaddr[12 +: L1T_BITS]] : it_pfn0[if_vaddr[12 +: L1T_BITS]], if_vaddr[11:0]};

  // Speculative 1-cycle registered S-TLB probe & registered Fetch-Miss pipeline (kills Path #5 u_l1i/u_bpu->u_mmu!)
  logic        if_chk_v_q;
  logic [31:0] if_chk_va_q;
  logic        if_mreq_q, if_drn_q;
  logic [31:0] if_mva_q;
  logic [31:0] stlb_va_w;

  // --------------------------------------------------------------------------
  // 2. Dual-Port L1 D-TLB lookup (load port + store port, each with its own LUTRAM copy)
  //    Port 3 (sys_unit) uses the 8192-entry 4-way L2 S-TLB directly in PW_SYS_CHK.
  // --------------------------------------------------------------------------
  logic [19:0] ld_pfn1_c, st_pfn1_c;
  logic        ld_cross_ok_c, st_cross_ok_c;
  logic [31:0] w_vaddr_q;
  logic        w_wr_q;
  logic        w_user_q;

  wire l1t_tag_t dl_t0 = l1t_tag_t'(dl_tag0[d_ld_vaddr[12 +: L1T_BITS]]);
  wire l1t_tag_t dl_t1 = l1t_tag_t'(dl_tag1[d_ld_vaddr[12 +: L1T_BITS]]);
  wire l1t_dat_t dl_d0 = l1t_dat_t'(dl_dat0[d_ld_vaddr[12 +: L1T_BITS]]);
  wire l1t_dat_t dl_d1 = l1t_dat_t'(dl_dat1[d_ld_vaddr[12 +: L1T_BITS]]);
  wire l1t_tag_t ds_t0 = l1t_tag_t'(ds_tag0[d_st_vaddr[12 +: L1T_BITS]]);
  wire l1t_tag_t ds_t1 = l1t_tag_t'(ds_tag1[d_st_vaddr[12 +: L1T_BITS]]);
  wire l1t_dat_t ds_d0 = l1t_dat_t'(ds_dat0[d_st_vaddr[12 +: L1T_BITS]]);
  wire l1t_dat_t ds_d1 = l1t_dat_t'(ds_dat1[d_st_vaddr[12 +: L1T_BITS]]);
  wire ld_h0 = (dl_t0.ep == l1t_ep_q) && (dl_t0.tag == d_ld_vaddr[31 -: L1T_TAG]) && (!is_cpl3 || dl_t0.u);
  wire ld_h1 = (dl_t1.ep == l1t_ep_q) && (dl_t1.tag == d_ld_vaddr[31 -: L1T_TAG]) && (!is_cpl3 || dl_t1.u);
  wire st_h0 = (ds_t0.ep == l1t_ep_q) && (ds_t0.tag == d_st_vaddr[31 -: L1T_TAG]) && (!is_cpl3 || ds_t0.u) &&
               ds_d0.d && (ds_d0.rw || (!is_cpl3 && !cr0_wp));
  wire st_h1 = (ds_t1.ep == l1t_ep_q) && (ds_t1.tag == d_st_vaddr[31 -: L1T_TAG]) && (!is_cpl3 || ds_t1.u) &&
               ds_d1.d && (ds_d1.rw || (!is_cpl3 && !cr0_wp));

  always_comb begin
    ld_cross_ok_c = 1'b0; ld_pfn1_c = 20'd0;
    st_cross_ok_c = 1'b0; st_pfn1_c = 20'd0;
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

  wire [19:0] ld_pfn_c     = ld_h1 ? dl_d1.pfn    : dl_d0.pfn;
  wire [19:0] ld_pfn_p1_c  = ld_h1 ? dl_d1.pfn_p1 : dl_d0.pfn_p1;
  wire [19:0] st_pfn_c     = st_h1 ? ds_d1.pfn    : ds_d0.pfn;
  wire [19:0] st_pfn_p1_c  = st_h1 ? ds_d1.pfn_p1 : ds_d0.pfn_p1;
  wire        ld_perm_ok_w = (ld_h0 || ld_h1) && !l1t_scrub_q;
  wire        st_perm_ok_w = (st_h0 || st_h1) && !l1t_scrub_q;

  assign d_ld_ok     = !pg_en || (ld_perm_ok_w && (!d_ld_cross || ld_cross_ok_c));
  assign d_ld_paddr  = !pg_en ? d_ld_vaddr : {ld_pfn_c, d_ld_vaddr[11:0]};
  assign d_ld_pfn1   = ld_pfn1_c;
  assign d_ld_pfn_p1 = ld_pfn_p1_c;
  assign d_ld_dev    = !pg_en ? dev_pfn(d_ld_vaddr[31:12] & {11'h7FF, !a20m, 8'hFF}) : ld_h1 ? dl_d1.dev[a20m] : dl_d0.dev[a20m];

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
    PW_DW_CHK_P1 = 4'd13, // 2nd-beat cross-page S-TLB check (vpn0+1 -> 0-PTW cross-page hit!)
    PW_DW_INS_P1 = 4'd14  // ... hit: its entry goes from registers into cross_q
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

  // Existing cross-page companion slot search
  logic cross_exist_c, cross_exist_i_c;
  always_comb begin
    cross_exist_c = 1'b0; cross_exist_i_c = 1'b0;
    for (int c = 0; c < 2; c++) begin
      if (cross_q[c].valid && (cross_q[c].vpn0 == w_vaddr_q[31:12])) begin
        cross_exist_c   = 1'b1;
        cross_exist_i_c = c[0];
      end
    end
  end

  // --------------------------------------------------------------------------
  // L1 TLB install / flush / scrub port. A same-VPN entry is replaced in place (D-bit upgrade), else LRU way.
  // --------------------------------------------------------------------------
  logic                fl4m_q;   // first 4 MiB page since the last full flush: drop 4 KiB entries it may overlap
  wire                 l1t_flush = flush_global || flush_all || invlpg_en || fl4m_q;
  wire [L1T_BITS-1:0]  ins_i     = ins_vpn_q[L1T_BITS-1:0];
  wire l1t_tag_t       ix_t0     = l1t_tag_t'(ix_tag0[{ins_d_q, ins_i}]);
  wire l1t_tag_t       ix_t1     = l1t_tag_t'(ix_tag1[{ins_d_q, ins_i}]);
  wire                 ix_h0     = (ix_t0.ep == l1t_ep_q) && (ix_t0.tag == ins_vpn_q[19 -: L1T_TAG]);
  wire                 ix_h1     = (ix_t1.ep == l1t_ep_q) && (ix_t1.tag == ins_vpn_q[19 -: L1T_TAG]);
  wire                 ix_v0     = (ix_t0.ep == l1t_ep_q);
  wire                 ix_v1     = (ix_t1.ep == l1t_ep_q);
  // Forward progress: after a walk at the ROB head everything starts again there, and younger loads that run ahead could evict the new entry
  // before the head instruction (a store waits for its data) gets to use it, every time. So the entries of the last two walks stay until an
  // instruction has retired: nothing else replaces them.
  logic [1:0]          pr_v_q, pr_w_q;
  logic [L1T_BITS-1:0] pr_i_q [0:1];
  logic                prog_q;
  wire [1:0]           pr_m      = {pr_v_q[1] && (pr_i_q[1] == ins_i), pr_v_q[0] && (pr_i_q[0] == ins_i)} & {2{ins_d_q}};
  wire                 pr_0      = |(pr_m & ~pr_w_q);      // way 0 of this set is held
  wire                 pr_1      = |(pr_m &  pr_w_q);
  wire                 ins_lru   = ins_d_q ? dt_lru_q[ins_i] : it_lru_q[ins_i];
  wire                 ins_way   = ix_h0 ? 1'b0 : ix_h1 ? 1'b1 : !ix_v0 ? 1'b0 : !ix_v1 ? 1'b1 :
                                   (pr_0 && !pr_1) ? 1'b1 : (pr_1 && !pr_0) ? 1'b0 : ins_lru;
  wire                 ins_full  = pr_0 && pr_1 && !ix_h0 && !ix_h1 && !ins_dw_q;
  wire                 ins_go    = (ins_i_q || (ins_d_q && !ins_full)) && !l1t_flush && !l1t_scrub_q;
  always_ff @(posedge clk) begin
    if (rst) begin
      pr_v_q    <= 2'b00;
      pr_w_q    <= 2'b00;
      pr_i_q[0] <= '0;
      pr_i_q[1] <= '0;
      prog_q    <= 1'b0;
    end else begin
      prog_q <= ret_insn;
      if (l1t_flush || l1t_scrub_q || prog_q) pr_v_q <= 2'b00;
      if (ins_go && ins_d_q && ins_dw_q && !(ins_way ? pr_1 : pr_0)) begin
        pr_v_q    <= {pr_v_q[0] && !prog_q, 1'b1};
        pr_w_q    <= {pr_w_q[0], ins_way};
        pr_i_q[1] <= pr_i_q[0];
        pr_i_q[0] <= ins_i;
      end
    end
  end
  wire [L1T_BITS-1:0]  l1t_wi    = l1t_scrub_q ? l1t_scrub_i_q : ins_i;
  wire l1t_tag_t       l1t_wt    = l1t_scrub_q ? '0 : '{ep: l1t_ep_q, tag: ins_vpn_q[19 -: L1T_TAG], u: ins_u_q};
  wire l1t_dat_t       l1t_wd    = '{rw: ins_rw_q, d: ins_dty_q, dev: {dev_pfn(ins_pfn_q & ~20'h00100), dev_pfn(ins_pfn_q)},
                                      pfn: ins_pfn_q, pfn_p1: ins_pfn_q + 20'd1};
  wire                 it_we0    = l1t_scrub_q || (ins_go && ins_i_q && !ins_way);
  wire                 it_we1    = l1t_scrub_q || (ins_go && ins_i_q &&  ins_way);
  wire                 dt_we0    = l1t_scrub_q || (ins_go && ins_d_q && !ins_way);
  wire                 dt_we1    = l1t_scrub_q || (ins_go && ins_d_q &&  ins_way);
  always_ff @(posedge clk) itlb_chg <= l1t_flush || l1t_scrub_q || (ins_go && ins_i_q);
  always_ff @(posedge clk) begin
    if (it_we0) begin it_tag0[l1t_wi] <= L1T_TW'(l1t_wt); it_pfn0[l1t_wi] <= ins_pfn_q; end
    if (it_we1) begin it_tag1[l1t_wi] <= L1T_TW'(l1t_wt); it_pfn1[l1t_wi] <= ins_pfn_q; end
    if (dt_we0) begin
      dl_tag0[l1t_wi] <= L1T_TW'(l1t_wt); dl_dat0[l1t_wi] <= L1T_DW'(l1t_wd);
      ds_tag0[l1t_wi] <= L1T_TW'(l1t_wt); ds_dat0[l1t_wi] <= L1T_DW'(l1t_wd);
    end
    if (dt_we1) begin
      dl_tag1[l1t_wi] <= L1T_TW'(l1t_wt); dl_dat1[l1t_wi] <= L1T_DW'(l1t_wd);
      ds_tag1[l1t_wi] <= L1T_TW'(l1t_wt); ds_dat1[l1t_wi] <= L1T_DW'(l1t_wd);
    end
    // Install-side copy: scrubbed only through ins way selection (stale epochs never match after a wrap
    // because the lookup copies are scrubbed; a stale match here merely picks that way as victim).
    if (ins_go && !ins_way) ix_tag0[{ins_d_q, ins_i}] <= L1T_TW'(l1t_wt);
    if (ins_go &&  ins_way) ix_tag1[{ins_d_q, ins_i}] <= L1T_TW'(l1t_wt);
    if (rst) begin
      it_lru_q      <= '0;
      dt_lru_q      <= '0;
      l1t_ep_q      <= 4'd1;
      l1t_scrub_i_q <= '0;
      l1t_scrub_q   <= 1'b1;
      lh_v_q <= 1'b0; sh_v_q <= 1'b0; ih_v_q <= 1'b0;
      lh_w_q <= 1'b0; sh_w_q <= 1'b0; ih_w_q <= 1'b0;
      lh_i_q <= '0;   sh_i_q <= '0;   ih_i_q <= '0;
    end else begin
      lh_v_q <= pg_en && d_ld_en && (ld_h0 || ld_h1); lh_w_q <= ld_h1; lh_i_q <= d_ld_vaddr[12 +: L1T_BITS];
      sh_v_q <= pg_en && d_st_en && (st_h0 || st_h1); sh_w_q <= st_h1; sh_i_q <= d_st_vaddr[12 +: L1T_BITS];
      ih_v_q <= pg_en && (if_h0 || if_h1); ih_w_q <= if_h1; ih_i_q <= if_vaddr[12 +: L1T_BITS];
      if (lh_v_q) dt_lru_q[lh_i_q] <= !lh_w_q;
      if (sh_v_q) dt_lru_q[sh_i_q] <= !sh_w_q;
      if (ih_v_q) it_lru_q[ih_i_q] <= !ih_w_q;
      if (ins_go && ins_d_q) dt_lru_q[ins_i] <= !ins_way;
      if (ins_go && ins_i_q) it_lru_q[ins_i] <= !ins_way;
      if (l1t_scrub_q) begin
        l1t_scrub_i_q <= l1t_scrub_i_q + 1'b1;
        if (&l1t_scrub_i_q) l1t_scrub_q <= 1'b0;
      end else if (l1t_flush) begin
        if (l1t_ep_q == 4'd15) begin
          l1t_ep_q      <= 4'd1;
          l1t_scrub_q   <= 1'b1;
          l1t_scrub_i_q <= '0;
        end else begin
          l1t_ep_q      <= l1t_ep_q + 4'd1;
        end
      end
    end
  end

  // Clean Single-Write-Port SDP BRAM Control for 8192-Entry 4-Way L2 S-TLB (vaddr[22:12])
  logic [STLB_BITS-1:0] stlb_ridx_c;
  logic                 stlb_we0_c, stlb_we1_c, stlb_we2_c, stlb_we3_c, stlb_plru_we_c;
  logic [2:0]           stlb_plru_wd_c;
  logic [STLB_BITS-1:0] stlb_wi_c, stlb_pwi_c;       // of the four ways / of the replacement order (only this one is written after a hit)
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

    // Write control: Scrub > INVLPG > PW_COMMIT (4M pages stored as 4K splinters) > Hit PLRU update
    stlb_we0_c     = 1'b0;
    stlb_we1_c     = 1'b0;
    stlb_we2_c     = 1'b0;
    stlb_we3_c     = 1'b0;
    stlb_wi_c      = stlb_scrub_q ? stlb_scrub_cnt_q : invlpg_en ? invlpg_vaddr[22:12] : w_vaddr_q[22:12];   // (flip-flops only)
    stlb_pwi_c     = stlb_scrub_q ? stlb_scrub_cnt_q : (pw_q == PW_COMMIT) ? w_vaddr_q[22:12] : stlb_va_w[22:12];
    stlb_wd_c      = '0;
    stlb_plru_we_c = 1'b0;
    stlb_plru_wd_c = 3'd0;

    if (stlb_scrub_q) begin
      stlb_we0_c     = 1'b1;
      stlb_we1_c     = 1'b1;
      stlb_we2_c     = 1'b1;
      stlb_we3_c     = 1'b1;
      stlb_wd_c      = '0;
      stlb_plru_we_c = 1'b1;
      stlb_plru_wd_c = 3'd0;
    end else if (invlpg_en) begin
      stlb_we0_c     = 1'b1;
      stlb_we1_c     = 1'b1;
      stlb_we2_c     = 1'b1;
      stlb_we3_c     = 1'b1;
      stlb_wd_c      = '0;
    end else if ((pw_q == PW_COMMIT) &&
                 !((cli_q == CLI_IF) && (if_aborted_q || if_abort)) &&
                 !(cli_q == CLI_SYS && w_no_alloc_q)) begin
      wr_way         = stlb_hit_vec_q[0] ? 2'd0 : stlb_hit_vec_q[1] ? 2'd1 :
                       stlb_hit_vec_q[2] ? 2'd2 : stlb_hit_vec_q[3] ? 2'd3 : stlb_vic_way_q;
      stlb_we0_c     = (wr_way == 2'd0);
      stlb_we1_c     = (wr_way == 2'd1);
      stlb_we2_c     = (wr_way == 2'd2);
      stlb_we3_c     = (wr_way == 2'd3);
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
      stlb_plru_wd_c = stlb_next_plru(stlb_rplru_q, stlb_hway_c);
    end
  end

  // INVLPG of a page that may be backed by 4M splinters -> drop everything (incl. G=1). The pipeline is empty: nothing looks up between the two clocks
  // (the L1 TLBs are flushed in the first one, and a lookup that starts in the second is cancelled by the flush). The walker stands still in the clock of an INVLPG:
  // lp_set_q and inv_lp_q are never 1 together, one write port is enough.
  wire       fl_g   = flush_global || inv_lp_q;
  wire       lp_rd  = lp_mem[invlpg_en ? invlpg_vaddr[31:22] : w_vaddr_q[31:22]];
  always_ff @(posedge clk) if (lp_set_q || inv_lp_q) lp_mem[inv_lp_q ? inv_lpa_q : w_vaddr_q[31:22]] <= !inv_lp_q;

  // Free-running L1 TLB install payload: S-TLB hit entry or walked/cross page-0 registers
  wire ins_from_p0 = (pw_q == PW_COMMIT) || (pw_q == PW_DW_INS_P1);
  always_ff @(posedge clk) begin
    ins_vpn_q <= ins_from_p0 ? w_vaddr_q[31:12] : stlb_va_w[31:12];
    ins_pfn_q <= ins_from_p0 ? p0_pfn_q         : stlb_e_c.pfn;
    ins_u_q   <= ins_from_p0 ? p0_u_q           : stlb_e_c.u;
    ins_rw_q  <= ins_from_p0 ? p0_rw_q          : stlb_e_c.rw;
    ins_dty_q <= ins_from_p0 ? p0_d_q           : stlb_e_c.d;
  end

  // Dedicated No-Reset SDP BRAM Port (8x RAMB36E2 + 4x RAMB18E2 data + 1x RAMB18E2 PLRU!)
  wire [36:0] stlb_wd_raw_c = stlb_wd_c;
  always_ff @(posedge clk) begin
    if (stlb_we0_c)     stlb_w0[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_we1_c)     stlb_w1[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_we2_c)     stlb_w2[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_we3_c)     stlb_w3[stlb_wi_c]   <= stlb_wd_raw_c;
    if (stlb_plru_we_c) stlb_plru[stlb_pwi_c] <= stlb_plru_wd_c;
    stlb_r0_raw_q <= stlb_w0[stlb_ridx_c];
    stlb_r1_raw_q <= stlb_w1[stlb_ridx_c];
    stlb_r2_raw_q <= stlb_w2[stlb_ridx_c];
    stlb_r3_raw_q <= stlb_w3[stlb_ridx_c];
    stlb_rplru_q  <= stlb_plru[stlb_ridx_c];
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      fl4m_q           <= 1'b0;
      ins_i_q          <= 1'b0;
      ins_d_q          <= 1'b0;
      ins_dw_q         <= 1'b0;
      if_chk_v_q       <= 1'b0;
      if_chk_va_q      <= 32'd0;
      if_mreq_q        <= 1'b0;
      if_drn_q         <= 1'b0;
      if_mva_q         <= 32'd0;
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
      lp_w_q            <= 1'b0;
      lp_set_q          <= 1'b0;
      inv_lp_q          <= 1'b0;
      inv_lpa_q         <= 10'd0;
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

      // L1 TLB install port: 1-cycle valid pulses (set below), free-running payload
      ins_i_q <= 1'b0;
      ins_d_q <= 1'b0;
      ins_dw_q <= 1'b0;
      fl4m_q  <= 1'b0;

      lp_set_q  <= 1'b0;
      inv_lp_q  <= invlpg_en && lp_rd;
      inv_lpa_q <= invlpg_vaddr[31:22];
      if (!invlpg_en) lp_w_q <= lp_rd;      // (valid from the second clock of a walk on)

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
      if (fl_g || flush_all) begin
        if_chk_v_q     <= 1'b0;
        if_mreq_q      <= 1'b0;
        spec_d_chk_v_q <= 1'b0;
        if (spec_d_chk_v_q || spec_d_req) begin
          spec_d_done <= 1'b1;
          spec_d_hit  <= 1'b0;
        end
        cross_q[0].valid <= 1'b0;
        cross_q[1].valid <= 1'b0;
        pw_q           <= PW_IDLE;
        cli_q          <= CLI_NONE;
        dw_busy_q      <= 1'b0;
        mmu_hold_l1d_q <= 1'b0;
        if_aborted_q   <= 1'b0;
        // Fast 1-cycle epoch bump when !stlb_has_global_q (avoids 2048-cycle scrub on CR0/CR4 when no G=1 pages exist!)
        if ((fl_g && stlb_has_global_q) || (stlb_epoch_q == 4'd15)) begin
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
            ins_d_q               <= 1'b1;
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
        if_mreq_q <= pg_en && if_miss_req && !if_abort && (pw_q == PW_IDLE) && !if_chk_v_q && !ins_i_q;
        if_drn_q  <= if_pipe_drained;
        if_mva_q  <= if_vaddr;

        // 1-cycle speculative 2048-entry L2 S-TLB -> 16-entry Fetch I-TLB refill (ZERO drain!)
        if_chk_v_q  <= pg_en && if_mreq_q && !if_drn_q && !if_abort && (pw_q == PW_IDLE) &&
                       !(sys_tr_req && !sys_tr_ack && !sys_tr_fault) && !dw_req && !spec_d_req;
        if_chk_va_q <= if_mva_q;
        if (pg_en && if_chk_v_q && (pw_q == PW_IDLE) && stlb_if_ok_c) begin
          ins_i_q <= 1'b1;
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
              // sys_unit has its own translation latch: descriptor/stack pages no longer evict L1 D-TLB ways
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
              ins_d_q             <= 1'b1;
              ins_dw_q            <= 1'b1;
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
            p1_pfn_q <= stlb_e_c.pfn;                // (a page walk sets them again)
            p1_u_q   <= stlb_e_c.u;
            p1_rw_q  <= stlb_e_c.rw;
            p1_d_q   <= stlb_e_c.d;
            if (stlb_dw_ok_c) begin
              pw_q <= PW_DW_INS_P1;
            end else begin
              p0_pde_pa_q    <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              ptw_mem_req    <= 1'b1;
              ptw_mem_wr     <= 1'b0;
              ptw_mem_addr   <= {cr3[31:12], w_vaddr_q[31:22], 2'b00};
              mmu_hold_l1d_q <= 1'b1;
              pw_q           <= PW_PDE_RD;
            end
          end

          PW_DW_INS_P1: begin
            cross_entry_t ce;
            ins_d_q   <= 1'b1;
            ins_dw_q  <= 1'b1;
            ce        = '{valid: 1'b1, vpn0: w_vaddr_q[31:12], pfn1: p1_pfn_q, u1: p1_u_q, rw1: p1_rw_q, d1: p1_d_q};
            if (cross_exist_c) cross_q[cross_exist_i_c] <= ce;
            else begin cross_q[cross_rr_q] <= ce; cross_rr_q <= ~cross_rr_q; end
            dw_done   <= 1'b1;
            dw_busy_q <= 1'b0;
            pw_q      <= PW_IDLE;
            cli_q     <= CLI_NONE;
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
              ins_i_q <= 1'b1;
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
                  // Older 4 KiB translations of this 4 MiB range may still be cached (only one of them was INVLPGed):
                  // retire them all once, before the first superpage splinter of the range is installed (W18)
                  if (!lp_w_q) begin
                    lp_set_q         <= 1'b1;
                    fl4m_q           <= 1'b1;
                    cross_q[0].valid <= 1'b0;
                    cross_q[1].valid <= 1'b0;
                    if (stlb_has_global_q || (stlb_epoch_q == 4'd15)) begin
                      stlb_scrub_q      <= 1'b1;
                      stlb_scrub_cnt_q  <= '0;
                      stlb_epoch_q      <= 4'd1;
                      stlb_has_global_q <= 1'b0;
                    end else begin
                      stlb_epoch_q <= stlb_epoch_q + 4'd1;
                    end
                  end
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
              if (p0_g_q && !(cli_q == CLI_SYS && w_no_alloc_q))
                stlb_has_global_q <= 1'b1;
              if (cli_q == CLI_IF) begin
                ins_i_q <= 1'b1;
              end else begin
                if (cli_q == CLI_DW) begin ins_d_q <= 1'b1; ins_dw_q <= 1'b1; end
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
