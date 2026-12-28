// ============================================================================
// lsu.sv — load/store unit: load queue (16), store queue (16 entries of up to 64 bits), device accesses
// - One load and one store address a clock from the back end; loads run ahead of older stores with unknown addresses. When the address of a store
//   arrives it is compared with the loads that were sent before it: a violation flushes at the ROB head, and the load waits for that store next time (ssit)
// - Loads: S0 choose the oldest one that can go, read the L1D -> S1 bytes of older stores from the store queue, merged with the L1D
//   -> S2 registered integer result (s2_ld_wb_q), or x87_expand for floating point
// - Stores leave the queue after the retirement, in order: up to 64 bits a clock into the L1D, or onto the device bus. Writes to the frame buffer
//   window, the window at A0000h, the drawing engine and the Voodoo are posted (no answer awaited)
// - Finds stores into code that has been fetched (copy of the L1I tags) or that may still be in the micro-op cache (one bit for each 4 KB page)
// ============================================================================
module lsu (
  input  logic                             clk,
  input  logic                             rst,
  input  logic                             flush,
  input  logic                             smc_full_flush,
  input  x86_k62_pkg::flush_rng_t flush_rng,
  input  logic [x86_k62_pkg::LQ_PB-1:0]    ckpt_lq_tail,
  input  logic [x86_k62_pkg::SQ_BITS:0]    ckpt_sq_tail,
  // Copy of the L1I tags and a bit for each page whose code was evicted from the L1I: tells whether a store hits code
  input  logic                             l1i_f1_req_in,
  input  logic [31:5]                      l1i_f1_line_in,
  input  logic [3:0]                       l1i_meta_we_in,
  input  logic [8:0]                       l1i_meta_wi_in,
  input  logic [18:0]                      l1i_meta_wd_in,
  input  logic                             l1i_miss_active_in,
  input  logic [31:5]                      l1i_miss_line_in,
  input  logic                             l1i_evict_pulse_in,
  input  logic [31:5]                      l1i_evict_line_in,
  input  logic                             l1d_snoop_valid_in,
  input  logic [31:5]                      l1d_snoop_line_in,
  input  logic                             uc_inval_in,
  output logic                             ev_snoop_hit_out,
  output logic                             uc_cam_evict_out,
  output logic                             sq_smc_inval_out,
  output logic [2:0]                       sq_smc_next,        // the next three stores to commit wrote lines of fetched code
  output logic                             sq_hits_ic_out,

  // Allocation from rename / dispatch (up to 3 a clock)
  input  logic [2:0]                       alloc_ld_en,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] alloc_ld_rob  [0:2],
  input  logic [7:0]                       alloc_ld_pc_hash [0:2],
  input  x86_k62_pkg::uop_op_t             alloc_ld_op   [0:2],
  input  x86_k62_pkg::width_t              alloc_ld_w    [0:2],
  input  logic [3:0]                       alloc_ld_cc   [0:2], // int: [0]=sext; fp: [2:0]=format, see x87_expand
  input  logic [x86_k62_pkg::PRF_BITS-1:0] alloc_ld_prd  [0:2],
  input  logic                             alloc_ld_prd_en[0:2],
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]alloc_ld_fprd [0:2],
  input  logic                             alloc_ld_fprd_en[0:2],
  output logic [x86_k62_pkg::LQ_BITS-1:0]  alloc_lq_idx  [0:2],
  output logic [x86_k62_pkg::LQ_PB-1:0]    cur_lq_tail,
  output logic [x86_k62_pkg::LQ_BITS:0]    lq_free_cnt,

  input  logic [2:0]                       alloc_st_en,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] alloc_st_rob  [0:2],
  input  x86_k62_pkg::width_t              alloc_st_w    [0:2],
  output logic [x86_k62_pkg::SQ_BITS-1:0]  alloc_sq_idx  [0:2],
  output logic [x86_k62_pkg::SQ_BITS:0]    cur_sq_tail,
  output logic [x86_k62_pkg::SQ_BITS:0]    sq_free_cnt,

  // Addresses from the back end (a load and a store in the same clock).
  // agu_*_en is early (without the TLB) and is the enable of the wide fields; agu_*_valid comes behind the TLB
  input  logic                             agu_ld_en,
  input  logic                             agu_ld_valid,
  input  logic [x86_k62_pkg::LQ_BITS-1:0]  agu_ld_lq_idx,
  input  logic [31:0]                      agu_ld_addr,
  input  logic                             agu_ld_dev,    // a device address (from the TLB)
  input  logic [27:0]                      agu_ld_addr_hi_p1,
  input  logic                             agu_ld_cross,
  input  logic [19:0]                      agu_ld_pfn1,

  input  logic                             agu_st_en,
  input  logic                             agu_st_valid,
  input  logic [x86_k62_pkg::SQ_BITS-1:0]  agu_st_sq_idx,
  input  logic [31:0]                      agu_st_addr,
  input  logic [31:0]                      agu_st_addr_px, // last byte of the store's container: address + 7 for 64 bits, + 3 for the others
  input  logic                             agu_st_cross,
  input  logic [19:0]                      agu_st_pfn1,
  input  logic [31:0]                      agu_st_wdata,
  input  logic                             agu_st_fpd,     // no data here: the FPU delivers it (fps_*), before or after the address

  // Data of the stores of FST, FIST, MOVQ ..., straight from the FPU into the entry of the store. fps_ev: the data of this store will be in the queue in the clock
  // after the next one, as far as is known (a number that needs the long way through the FPU is announced twice)
  input  logic                             fps_v,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] fps_rob,
  input  logic [x86_k62_pkg::SQ_BITS-1:0]  fps_idx,
  input  logic                             fps_w64,        // 64 bits; otherwise the lower 32
  input  logic [63:0]                      fps_data,
  input  logic                             fps_ev_v,
  input  logic [x86_k62_pkg::SQ_BITS-1:0]  fps_ev_idx,

  // Stores retired in this clock: they may leave the queue
  input  logic [1:0]                       ret_st_cnt,
  // Loads retired (not used: entries are freed before, see lq_rel_q)
  input  logic [1:0]                       ret_ld_cnt,

  // Address of the store known (and its data, unless the FPU delivers it): it may retire
  output logic                             st_ready_valid,
  output logic [x86_k62_pkg::ROB_BITS-1:0] st_ready_rob,
  // Memory order violation: this load has read too early
  output logic                             stk_valid,     // lines written by the store that left the AGU in the last cycle
  output logic [31:5]                      stk_line0,
  output logic [31:5]                      stk_line1,
  output logic                             viol_chk_busy,
  output logic [x86_k62_pkg::ROB_BITS-1:0] viol_chk_rob,
  output logic                             mem_viol_valid,
  output logic [x86_k62_pkg::ROB_BITS-1:0] mem_viol_rob,

  // L1D Cache Interface
  output logic                             l1d_ld_req,
  output logic [31:0]                      l1d_ld_addr,
  input  logic                             l1d_ld_resp_valid,
  input  logic                             l1d_ld_resp_hit,
  input  logic [31:0]                      l1d_ld_resp_rdata,
  input  logic [63:0]                      l1d_ld_resp_rdata64,

  output logic                             l1d_st_req,
  output logic [31:0]                      l1d_st_addr,
  output logic [31:0]                      l1d_st_wdata,
  output logic [3:0]                       l1d_st_be,
  output logic [31:0]                      l1d_st_hi_wdata,
  output logic [3:0]                       l1d_st_hi_be,
  input  logic                             l1d_st_ack,
  input  logic                             l1d_busy,
  input  logic                             l1d_hum_ready,   // the L1D waits for a line and can serve other loads meanwhile (hit under miss)
  input  logic [9:0]                       l1d_miss_set,    // set of that line: loads to this set wait
  input  logic                             l1d_refill_done, // pulse: the line is here

  // Device bus: A0000-BFFFF and C0000000 up, only while ext_mmio_en; one access at a time, reads only for the instruction at the ROB head
  input  logic                             ext_mmio_en,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] mmio_rob_head,
  input  logic                             mmio_rob_head_v,
  output logic                             dev_ld_go,      // pulse: a device read (not one of the frame buffer) has left for the bus
  output logic                             mmio_req,
  output logic                             mmio_wr,
  output logic [31:0]                      mmio_addr,
  output logic [31:0]                      mmio_wdata,
  output logic [3:0]                       mmio_be,
  input  logic                             mmio_ack,
  // Posted writes into the linear frame buffer (window of 1 MB, or 4 MB with lfb_4m): one a clock, mmio_ack is not awaited (address, data and
  // byte enables are on mmio_*). lfb_rdy: room for the writes that can still be on their way when it falls
  input  logic                             lfb_en,
  input  logic [11:0]                      lfb_tag,
  input  logic                             lfb_4m,
  input  logic                             lfb_rdy,
  output logic                             lfb_post_v,
  // Writes into the window at A0000-BFFFF: posted the same way while win_en (lfb_post_win: this is one)
  input  logic                             win_en,
  output logic                             lfb_post_win,
  // Writes to the registers of the drawing engine (lfb_tag's 64 MB + 16 MB; not the ports of the VGA and the streams processor there): while eng_en
  input  logic                             eng_en,
  output logic                             lfb_post_eng,
  // Writes to a card that takes everything in order (16 MB at vd_tag, the Voodoo): posted while vd_en; they have a queue of their own (vd_rdy: it takes more; the Voodoo card stops at 22 of 32 entries)
  input  logic                             vd_en = 1'b0,
  input  logic [7:0]                       vd_tag = 8'd0,
  input  logic                             vd_rdy = 1'b0,
  output logic                             lfb_post_vd,
  input  logic [31:0]                      mmio_rdata,
  // Reads of the LFB window (lfb_rbuf; one clock, answered by a hit or not): these need not wait for the commit, only for the older
  // accesses of other device addresses (rob_has_sys: an instruction for the system unit is in the ROB) and older stores to their bytes
  input  logic                             lfb_rd_en,
  output logic                             lfb_rd_req,
  input  logic                             lfb_rd_hit,
  input  logic [31:0]                      lfb_rd_data,
  input  logic                             lfb_rd_busy,   // a line is coming in: no posted writes
  input  logic                             lfb_rd_wait,   // its first bytes are not here yet: no reads
  input  logic                             rob_has_sys,

  // Wake-up in S0, confirmed or taken back in S1, result in S2
  output logic                             ld_wake_v,
  output logic [x86_k62_pkg::PRF_BITS-1:0] ld_wake_prd,
  output logic                             ld_s1_will_wb,
  output logic [x86_k62_pkg::PRF_BITS-1:0] ld_s1_prd,
  output logic                             ld_s1_cancel,
  output x86_k62_pkg::cdb_t                ld_int_wb,
  output x86_k62_pkg::fp_cdb_t             ld_fp_wb,
  // Early wake-up for the users of a floating point load: sent in stage S1, before it is known whether the load hits; ld_fpw_ok one clock later: the
  // number is on ld_fp_wb now. Both sides are flip-flops.
  output logic                             ld_fpw_v,
  output logic [x86_k62_pkg::FPRF_BITS-1:0] ld_fpw_fprd,
  output logic                             ld_fpw_ok,

  // Counters & Status
  output logic                             sq_empty,
  output logic                             mmio_busy,
  output logic [31:0]                      cnt_sq_forwards
);
  import x86_k62_pkg::*;

  // --------------------------------------------------------------------------
  // Load Queue (16 entries)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic                 valid;
    logic                 addr_ready;
    logic                 issued;    // sent to the L1D (or read early): older stores have to be compared with it
    logic                 done;
    logic                 miss_wait; // it missed: wait until the L1D has its line
    logic                 must_wait; // it has run ahead of a store before: wait for dep_zero
    logic [SQ_SIZE-1:0]   wait_m;    // which older stores it has to wait for (matched by store PC hash)
    logic [7:0]           pc_hash;   // of the instruction's address, index into the store-set table
    logic                 is_fp;
    logic [ROB_BITS-1:0]  rob_idx;
    width_t               width;
    logic [3:0]           cc;       // int: cc[0]=sext, cc[3]=written by the same instruction (not looked at here); fp: cc[2:0]=format (0=f32, 1=f64, 2=i32, 3=i16, 4=i64, 5/6=MMX 64/32 bits)
    logic [PRF_BITS-1:0]  prd;
    logic                 prd_en;
    logic [FPRF_BITS-1:0] fprd;
    logic                 fprd_en;
    logic [31:0]          addr;
    logic [27:0]          addr_hi_p1; // addr[31:4] + 1, ready for the comparison with stores
    logic                 page_cross; // reaches into the next 4 KB page
    logic [19:0]          pfn1;       // physical number of that page
    logic                 is_q64;     // the first part reads 64 bits (prepared, like the next fields, when the address arrives)
    logic                 is_mmio;    // device address: only at the ROB head (or lfb_rbuf)
    logic [1:0]           max_beat;   // number of parts - 1
    logic                 int_1beat;  // integer result with one part: ld_wake_v in S0
    logic [SQ_SIZE-1:0]   sq_older;   // the older stores that are still in the queue
    logic                 dep_zero;   // pre-computed: no older store it has to wait for (wait_m) has an unknown address
    logic                 xpage_zero; // pre-computed: no older store that crosses a page is in the queue
  } lq_entry_t;

  lq_entry_t lq [0:LQ_SIZE-1];
  logic [LQ_PB-1:0] lq_head, lq_tail;
  // An entry is only needed until its load is done and every older store address has been compared with it. It is freed then,
  // in order, up to three per cycle, without waiting for the commit. lq_rel_q[i]: entry i may go (or was killed in place).
  logic [LQ_SIZE-1:0] lq_rel_q;
  // Store-Set Wait Table (13 ms epoch), indexed by load PC hash. ssit = 1: this load once ran ahead of an older store to
  // the same address. ssit_mem remembers WHICH store (PC hash) so that the load only waits for that one; a load that
  // conflicts with more than one store falls back to waiting for every older unresolved store (all = 1).
  logic [255:0]     ssit;
  (* ram_style = "distributed" *) logic [8:0] ssit_mem [0:255]; // {all, store PC hash}
`ifdef SIMULATION
  initial for (int i = 0; i < 256; i++) ssit_mem[i] = '0;
`endif
  logic [20:0]      ssit_clr_cnt;

  // --------------------------------------------------------------------------
  // Store Queue (16 entries of up to 64 bits)
  // The data lies in lanes: the byte of address A in byte A[1:0] of a doubleword. A store of up to 64 bits covers up to three doublewords; dlo holds the first and
  // the third one (they never need the same lane), dhi the second one of a 64-bit store. For the others dlo holds both. So a load only chooses between two halves.
  // Address and data come independently for stores of the FPU. Data that is here before the address is not in its lanes yet (d_raw): that is right for addresses
  // that are multiples of 4; the others are turned when they leave the queue, and loads that need them wait for that.
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic                 valid;
    logic                 addr_ready;
    logic                 committed;
    logic                 d_ok;     // the data is here and in its lanes. Cleared when the entry becomes free (the data may come before the store itself)
    logic                 d_raw;    // the data came before the address
    logic [ROB_BITS-1:0]  rob_idx;
    width_t               width;
    logic [31:0]          addr;
    logic [31:0]          addr_px;  // last byte of the container: addr + 7 (64 bits), addr + 3 (others)
    logic [31:0]          dlo, dhi;
    logic                 crosses;  // covers more than one doubleword
    logic                 page_cross; // reaches into the next 4 KB page
    logic [19:0]          pfn1;       // physical number of that page
    logic                 is_mmio;  // goes to the device bus instead of the L1D
    logic                 is_mmio1; // ... the part of the store that lies in the next page
    logic                 is_lfb;   // ... inside the frame buffer window (known long before the store retires)
    logic                 is_win;   // 1 -> ... inside the window at A0000-BFFFF
    logic                 is_eng;   // 1 -> ... a register of the drawing engine
    logic                 is_vd;    // 1 -> ... the Voodoo
    logic [7:0]           pc_hash;  // store PC hash (Store-Set Wait Table match)
  } sq_entry_t;

  sq_entry_t sq [0:SQ_SIZE-1];
  logic [SQ_BITS:0] sq_head, sq_tail, sq_commit_ptr;
  // The store wrote a line that the front end has fetched, or is fetching: its instruction flushes when it retires. Stores retire in order, so the
  // ROB only needs the marks of the entries behind the commit pointer
  logic [SQ_SIZE-1:0] sq_smc_q;
  wire  [SQ_BITS-1:0] sq_c0 = sq_commit_ptr[SQ_BITS-1:0];
  assign sq_smc_next = {sq_smc_q[SQ_BITS'(sq_c0 + SQ_BITS'(2))], sq_smc_q[SQ_BITS'(sq_c0 + SQ_BITS'(1))], sq_smc_q[sq_c0]};
  // Classes of the stores in the queue. Together with the age matrix lq[i].sq_older they say what load i has to look at: sq_older & sq_unk = older stores
  // with an unknown address, sq_older & sq_xp = older stores that cross a page (they are not forwarded: the load waits until they have left)
  logic [SQ_SIZE-1:0] sq_unk, sq_xp;
  always_comb for (int s = 0; s < SQ_SIZE; s++) begin
    sq_unk[s] = sq[s].valid && !sq[s].addr_ready;
    sq_xp[s]  = sq[s].valid && sq[s].addr_ready && sq[s].page_cross;
  end
  // Hit under miss: the load is to the set of the missing line (compared a clock ahead)
  logic [LQ_SIZE-1:0] lq_hum_same_q;
  logic               l1d_hum_d1_q;
  wire                l1d_hum_eff = l1d_hum_ready && l1d_hum_d1_q;

  // The store that has just left the queue, for the loads that were between S0 and S1; and what S0 found out about the stores
  logic                 last_st_v;
  logic [SQ_BITS-1:0]   last_sq_h_q;
  logic [31:0]          last_st_dlo, last_st_dhi;
  logic [7:0]         s1_sq_hit_q [0:SQ_SIZE-1];   // bytes of the window that the store covers
  logic [SQ_SIZE-1:0] s1_sq_any_q;                 // ... any of them
  logic [1:0]         s1_sq_hs_q  [0:SQ_SIZE-1];   // which half of the store's data (1 = dhi) for the lower and the upper doubleword of the window
  logic [7:0]         s1_last_hit_q;
  logic [1:0]         s1_last_hs_q;
  // Loads that wait for the data of a store: they have miss_wait set like those that wait for the L1D, lq_dw_q tells the reason
  logic [LQ_SIZE-1:0] lq_dw_q;
  logic [SQ_BITS-1:0] lq_dw_sq_q [0:LQ_SIZE-1];
  logic               dw_all_q;                    // a store with data out of its lanes has left the queue: all of them look again
  logic [SQ_SIZE-1:0] fps_ev_q;                    // announcement of the last clock
  // Is a store going into code? Two copies (first and last byte of the store) of the L1I tags, 4 ways x 512 sets, in 8 RAMB18,
  // and one bit for each 4 KB page (32,768 of them, 3 RAMB36: two for stores, one for DMA writes): code of this page has left the L1I but may still be in
  // the micro-op cache
  function automatic logic [14:0] smc_pg_idx(input logic [31:12] pfn);
    return pfn[26:12] ^ {10'd0, pfn[31:27]};
  endfunction

  logic             l1i_f1_req_q;
  logic [31:5]      l1i_f1_line_q;
  logic [3:0]       l1i_m_we_q;
  logic [8:0]       l1i_m_wi_q;
  logic [18:0]      l1i_m_wd_q;
  logic             l1i_miss_act_q;
  logic [31:5]      l1i_miss_line_q;
  logic             l1i_evict_v_q;
  logic [31:5]      l1i_evict_line_q;
  (* ram_style = "block" *) logic [18:0] sh_w0_lo [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w1_lo [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w2_lo [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w3_lo [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w0_hi [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w1_hi [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w2_hi [0:511];
  (* ram_style = "block" *) logic [18:0] sh_w3_hi [0:511];
  logic [18:0]      sh_lo_m0_q, sh_lo_m1_q, sh_lo_m2_q, sh_lo_m3_q;
  logic [18:0]      sh_hi_m0_q, sh_hi_m1_q, sh_hi_m2_q, sh_hi_m3_q;
  logic [3:0]       sh_fwd_lo_q, sh_fwd_hi_q;
  logic [18:0]      sh_fwd_wd_q;

  (* ram_style = "block" *) logic ev_bm_lo [0:32767];
  (* ram_style = "block" *) logic ev_bm_hi [0:32767];
  (* ram_style = "block" *) logic ev_bm_sn [0:32767];
  logic             ev_lo_q, ev_hi_q, ev_sn_q;
  logic             ev_fwd_lo_q, ev_fwd_hi_q, ev_fwd_sn_q;
  logic             sn_v_q;
  logic [14:0]      sn_pg_q;
  logic             ev_clr_v_q;
  logic [14:0]      ev_clr_pg_q;
  logic             sq_hits_ic_q;
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < 512; i++) begin
      sh_w0_lo[i] = 19'd0; sh_w1_lo[i] = 19'd0; sh_w2_lo[i] = 19'd0; sh_w3_lo[i] = 19'd0;
      sh_w0_hi[i] = 19'd0; sh_w1_hi[i] = 19'd0; sh_w2_hi[i] = 19'd0; sh_w3_hi[i] = 19'd0;
    end
    for (int i = 0; i < 32768; i++) begin
      ev_bm_lo[i] = 1'b0; ev_bm_hi[i] = 1'b0; ev_bm_sn[i] = 1'b0;
    end
  end
`endif
  wire [31:0] s0_smc_hi_a   = agu_st_cross ? {agu_st_pfn1, 12'h000} : agu_st_addr_px;
  wire [8:0]  s0_smc_lo_idx = agu_st_addr[13:5];
  wire [8:0]  s0_smc_hi_idx = s0_smc_hi_a[13:5];
  wire [14:0] s0_smc_lo_pg  = smc_pg_idx(agu_st_addr[31:12]);
  wire [14:0] s0_smc_hi_pg  = smc_pg_idx(s0_smc_hi_a[31:12]);
  wire [14:0] sn_smc_pg     = smc_pg_idx(l1d_snoop_line_in[31:12]);
  wire [14:0] evict_pg_w    = smc_pg_idx(l1i_evict_line_q[31:12]);
  wire        ev_bm_we      = l1i_evict_v_q || ev_clr_v_q;
  wire [14:0] ev_bm_waddr   = l1i_evict_v_q ? evict_pg_w : ev_clr_pg_q;
  wire        ev_bm_wdata   = l1i_evict_v_q ? 1'b1 : 1'b0;

  // The copy follows the L1I in every clock, also during a reset
  always_ff @(posedge clk) begin
    l1i_m_we_q <= l1i_meta_we_in;
    l1i_m_wi_q <= l1i_meta_wi_in;
    l1i_m_wd_q <= l1i_meta_wd_in;
    if (l1i_m_we_q[0]) begin sh_w0_lo[l1i_m_wi_q] <= l1i_m_wd_q; sh_w0_hi[l1i_m_wi_q] <= l1i_m_wd_q; end
    if (l1i_m_we_q[1]) begin sh_w1_lo[l1i_m_wi_q] <= l1i_m_wd_q; sh_w1_hi[l1i_m_wi_q] <= l1i_m_wd_q; end
    if (l1i_m_we_q[2]) begin sh_w2_lo[l1i_m_wi_q] <= l1i_m_wd_q; sh_w2_hi[l1i_m_wi_q] <= l1i_m_wd_q; end
    if (l1i_m_we_q[3]) begin sh_w3_lo[l1i_m_wi_q] <= l1i_m_wd_q; sh_w3_hi[l1i_m_wi_q] <= l1i_m_wd_q; end
    sh_lo_m0_q <= sh_w0_lo[s0_smc_lo_idx];
    sh_lo_m1_q <= sh_w1_lo[s0_smc_lo_idx];
    sh_lo_m2_q <= sh_w2_lo[s0_smc_lo_idx];
    sh_lo_m3_q <= sh_w3_lo[s0_smc_lo_idx];
    sh_hi_m0_q <= sh_w0_hi[s0_smc_hi_idx];
    sh_hi_m1_q <= sh_w1_hi[s0_smc_hi_idx];
    sh_hi_m2_q <= sh_w2_hi[s0_smc_hi_idx];
    sh_hi_m3_q <= sh_w3_hi[s0_smc_hi_idx];

    if (ev_bm_we) begin
      ev_bm_lo[ev_bm_waddr] <= ev_bm_wdata;
      ev_bm_hi[ev_bm_waddr] <= ev_bm_wdata;
      ev_bm_sn[ev_bm_waddr] <= ev_bm_wdata;
    end
    ev_lo_q <= ev_bm_lo[s0_smc_lo_pg];
    ev_hi_q <= ev_bm_hi[s0_smc_hi_pg];
    ev_sn_q <= ev_bm_sn[sn_smc_pg];
  end

  wire ev_snoop_hit_c = sn_v_q &&
                        (ev_sn_q || ev_fwd_sn_q || (l1i_evict_v_q && (evict_pg_w == sn_pg_q)));
  // Registered: the block RAM has no output register
  assign ev_snoop_hit_out = ev_clr_v_q;
  assign uc_cam_evict_out = 1'b0;
  // The L1I's request waits a clock at the beginning of a miss, until it is known whether a store to that line is still in the queue
  assign sq_hits_ic_out   = (!l1i_miss_act_q && l1i_miss_active_in) || sq_hits_ic_q;

  assign cur_lq_tail = lq_tail;
  assign cur_sq_tail = sq_tail;

  // Free entries: SIZE - (tail - head) = (head ^ SIZE) - tail, one subtraction
  assign lq_free_cnt = {~lq_head[LQ_BITS], lq_head[LQ_BITS-1:0]} - lq_tail[LQ_BITS:0];
  wire [LQ_BITS:0]   lq_occ  = lq_tail[LQ_BITS:0] - lq_head[LQ_BITS:0];
  wire [LQ_BITS-1:0] lq_h0   = lq_head[LQ_BITS-1:0];
  wire [LQ_BITS-1:0] lq_h1   = lq_head[LQ_BITS-1:0] + LQ_BITS'(1);
  wire [LQ_BITS-1:0] lq_h2   = lq_head[LQ_BITS-1:0] + LQ_BITS'(2);
  wire               lq_rel0 = !flush && lq_rel_q[lq_h0] && (lq_occ != '0);
  wire               lq_rel1 = lq_rel0 && lq_rel_q[lq_h1] && (|lq_occ[LQ_BITS:1]);
  wire               lq_rel2 = lq_rel1 && lq_rel_q[lq_h2] && ((|lq_occ[LQ_BITS:2]) || (&lq_occ[1:0]));
  // Branch flush: loads younger than the branch may have left the queue already; then the head goes back with the tail
  wire [LQ_PB-1:0]   lq_ckpt_d = ckpt_lq_tail - lq_head;
  assign sq_free_cnt = {~sq_head[SQ_BITS], sq_head[SQ_BITS-1:0]} - sq_tail;
  assign sq_empty    = (sq_head == sq_commit_ptr);

  // Declared here because they are used before the logic that leaves the queue
  logic [1:0]  st_beat_q;          // the doubleword of the store with which this part begins (0, 1, 2)
  logic        st_pg2_q;           // ... lies in the next page
  logic [31:0] st_hi_addr_q;
  logic        mmio_ld_busy_q;
  logic [LQ_BITS-1:0] mmio_ld_lq_q;
  logic [31:0] mmio_ld_addr_q, mmio_ld_rdata_q;
  logic [1:0]  mmio_ld_beat_q, mmio_ld_max_beat_q;
  logic [3:0]  mmio_ld_be_q;
  logic [ROB_BITS-1:0] mmio_ld_rob_q;
  logic        mmio_ld_lfb_q;      // the read goes to lfb_rbuf (one clock)
  logic        s1_is_mmio_q;
  // LFB reads ahead of the commit
  logic [LQ_SIZE-1:0] lq_cls_q;    // the address is known since the last clock ...
  logic [LQ_SIZE-1:0] lq_lfb_q;    // ... and lies in the LFB window
  logic [LQ_SIZE-1:0] lq_drdy_q;   // device read: the oldest entry; LFB read: no line is awaited
  logic [LQ_SIZE-1:0] lf_ok_q;     // checked: may go
  logic               lf_c_v_q;    // the entry being checked
  logic [LQ_BITS-1:0] lf_c_q;
  logic [13:2]        lf_c_a_q;
  logic [3:0]         lf_c_be_q;
  logic               lf_c_one_q;  // (one doubleword)
  logic [SQ_SIZE-1:0] lf_c_old_q;
  logic [SQ_SIZE-1:0] sq_cls_q;    // is_lfb is valid
  logic               dev_ld_q;    // a read of another device address is waiting
  logic               dev_fire_q;  // ... was sent in the last clock
  wire [SQ_BITS-1:0] sq_h            = sq_head[SQ_BITS-1:0];
  wire               sq_h_req        = sq[sq_h].valid && sq[sq_h].committed && sq[sq_h].addr_ready;
  wire               sq_h_is_mmio    = st_pg2_q ? sq[sq_h].is_mmio1 : sq[sq_h].is_mmio;
  // Parts: the L1D takes two neighbouring doublewords of a line in one clock, the device bus one doubleword
  wire               sq_h_w64        = (sq[sq_h].width == W64);
  wire               sq_h_eol        = (sq[sq_h].addr[4:2] == 3'b111);                           // the first doubleword is the last one of its line
  wire  [1:0]        sq_h_last_dw    = sq_h_w64 ? ((sq[sq_h].addr[1:0] != 2'd0) ? 2'd2 : 2'd1) : {1'b0, sq[sq_h].crosses};
  wire               sq_h_last       = sq_h_is_mmio ? (st_beat_q == sq_h_last_dw) :
                                       (st_beat_q != 2'd0) || (sq_h_eol ? (sq_h_last_dw == 2'd0) : !sq_h_last_dw[1]);
  wire               sq_h_win        = sq[sq_h].is_win && win_en && !st_pg2_q;
  wire               sq_h_eng        = sq[sq_h].is_eng && eng_en && !st_pg2_q;
  wire               sq_h_vd         = sq[sq_h].is_vd && vd_en && !st_pg2_q;
  wire               sq_h_post       = (sq[sq_h].is_lfb && lfb_en && !st_pg2_q) || sq_h_win || sq_h_eng || sq_h_vd;      // leaves without waiting for an answer
  assign             lfb_post_win    = sq_h_win;
  assign             lfb_post_eng    = sq_h_eng;
  assign             lfb_post_vd     = sq_h_vd;
  // A device write keeps its request until the answer. Early frame buffer reads use the same bus; one that has begun before the address of the write was
  // known (it will be repeated) still sends its later doublewords. So the write first holds them back (dev_st_q), then starts: nothing interrupts it.
  logic              dev_st_q;
  wire               dev_st_c        = sq_h_req && sq_h_is_mmio && !sq_h_post;
  wire               mmio_st_go      = sq_h_req && sq_h_is_mmio && !mmio_ld_busy_q && (sq_h_post || dev_st_q);
  wire               lfb_post_ok     = (sq_h_vd ? vd_rdy : lfb_rdy) && !lfb_rd_busy;
  assign             lfb_post_v      = mmio_st_go && sq_h_post && lfb_post_ok;
  wire               sq_drain_step   = sq_h_is_mmio ? (mmio_st_go && (sq_h_post ? lfb_post_ok : mmio_ack))
                                                    : (l1d_st_req && l1d_st_ack);
  wire               sq_drain_fin    = sq_drain_step && sq_h_last;

  // Queue entries for the three lanes, and the older stores of a new load
  logic [SQ_SIZE-1:0] ld_sq_older_c [0:2];
  logic [2:0]         ld_dep_zero_c;
  logic [2:0]         ld_xpage_zero_c;
  always_comb begin
    logic [LQ_PB-1:0]   lt;
    logic [SQ_BITS:0]   st;
    logic [SQ_SIZE-1:0] cur_older;
    logic               cur_dep_z, cur_xp_z;
    lt = lq_tail;
    st = sq_tail;
    // (from flip-flops: an address that arrives in this clock counts in the next one)
    for (int s = 0; s < SQ_SIZE; s++) begin
      cur_older[s] = sq[s].valid;
    end
    cur_dep_z          = (sq_unk == '0);
    cur_xp_z           = (sq_xp == '0);
    ld_dep_zero_c[0]   = cur_dep_z;
    ld_dep_zero_c[1]   = cur_dep_z && !alloc_st_en[0];
    ld_dep_zero_c[2]   = cur_dep_z && !alloc_st_en[0] && !alloc_st_en[1];
    ld_xpage_zero_c[0] = cur_xp_z;
    ld_xpage_zero_c[1] = cur_xp_z;
    ld_xpage_zero_c[2] = cur_xp_z;
    for (int i = 0; i < 3; i++) begin
      alloc_lq_idx[i]  = lt[LQ_BITS-1:0];
      alloc_sq_idx[i]  = st[SQ_BITS-1:0];
      ld_sq_older_c[i] = cur_older;
      if (alloc_ld_en[i]) lt = lt + 1'b1;
      if (alloc_st_en[i]) begin
        cur_older[st[SQ_BITS-1:0]] = 1'b1;
        st = st + 1'b1;
      end
    end
  end

  // Helper: size in bytes for a load or store
  function automatic logic [3:0] byte_size(input width_t w, input logic is_fp, input logic [2:0] fp_fmt);
    if (is_fp) begin
      case (fp_fmt)
        3'd1, 3'd4, 3'd5: return 4'd8; // fp64, int64, MMX raw 64
        3'd3:       return 4'd2; // int16
        default:    return 4'd4; // fp32, int32, MMX raw 32
      endcase
    end else begin
      case (w)
        W8:  return 4'd1;
        W16: return 4'd2;
        W64: return 4'd8;
        default: return 4'd4;
      endcase
    end
  endfunction

  // --------------------------------------------------------------------------
  // Loads: S0 (choose, read the L1D) -> S1 (store queue, merge) -> S2 (result)
  // --------------------------------------------------------------------------
  logic [LQ_SIZE-1:0] lq_can_issue;
  logic               pick_valid;
  logic [LQ_BITS-1:0] pick_idx;

  // Loads of several parts (unaligned, across a line, 64 bits)
  logic               mb_active;
  logic [LQ_BITS-1:0] mb_lq_idx;
  logic [1:0]         mb_beat;     // 0, 1, 2
  logic [1:0]         mb_max_beat; // 0 for 1-beat, 1 for 2-beat, 2 for 3-beat
  logic [31:0]        mb_word_addr_q; // address of the next part, prepared
  logic [27:0]        mb_hi_p1_q;     // ... [31:4] + 1
  logic [95:0]        mb_accum;    // holds up to 3 aligned dwords (12 bytes)

  // Stage S1, beside the block RAMs of the L1D
  logic                 s1_valid;
  logic [LQ_SIZE-1:0]   s1_lq_oh_q; // one-hot copy of s1_lq_idx
  logic [LQ_BITS-1:0]   s1_lq_idx;
  logic [31:0]          s1_word_addr;
  logic [1:0]           s1_byte_off;
  logic                 s1_is_q64;
  logic [1:0]           s1_beat;
  logic [1:0]           s1_max_beat;
  logic [SQ_SIZE-1:0]   s1_sq_older_q;   // older stores
  logic                 s1_last_older_q; // ... the one that is leaving the queue in this clock
  logic                 s1_is_fp;
  width_t               s1_width;
  logic [3:0]           s1_cc;
  logic [ROB_BITS-1:0]  s1_rob_idx;
  logic [PRF_BITS-1:0]  s1_prd;
  logic                 s1_prd_en;
  logic                 s1_int_last_q; // last part of an integer load (prepared)
  logic                 s1_aligned0_q; // the data needs no shift (prepared): fast path of x87_expand
  logic [FPRF_BITS-1:0] s1_fprd;
  logic                 s1_fpw_q;      // last part of a floating point load whose number may take the fast path of x87_expand

  // S2: registered integer result
  cdb_t               s2_ld_wb_q;

  // S0: the oldest load that can go
  // (no committed store is left when a device read goes: mmio_rob_head_v was made with sq_empty, and nothing retires before that read is done)
  // The permission of the back end (mmio_rob_head_v) is looked at behind the choice of the load (s0_hold): it would be the start of the longest ways here, and
  // only device reads need it. One that is chosen without it stays: lq_athd_q was made with the permission of the last clock, so this lasts one clock.
  wire mm_common = !mmio_ld_busy_q && !s1_valid && !mb_active;
  // Is this load the oldest instruction? Compared a clock ahead: when the number of the oldest one is valid in both clocks, it changes only after that load is
  // done or killed, and a new entry has no address in its first clock.
  logic [LQ_SIZE-1:0] lq_athd_q;
  always_ff @(posedge clk) for (int i = 0; i < LQ_SIZE; i++) lq_athd_q[i] <= mmio_rob_head_v && (lq[i].rob_idx == mmio_rob_head);
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst) for (int i = 0; i < LQ_SIZE; i++)
    if (lq[i].valid && lq[i].addr_ready && !lq[i].done && lq[i].is_mmio && mm_common && mmio_rob_head_v && lq_drdy_q[i] && lq_athd_q[i] && (lq[i].rob_idx != mmio_rob_head))
      $fatal(1, "lsu: a device read is taken for the oldest instruction");
`endif
  // (a store whose address has just become known is compared in this clock with the reads already sent: none may leave now)
  wire lf_common = !mmio_ld_busy_q && !mb_active && !(s1_valid && (s1_max_beat != 2'd0)) && !viol_chk_v_q && !lfb_rd_wait && !dev_st_q;
  always_comb begin
    logic [3:0] g_v, hm_raw, hm_hi;
    logic [1:0] g_i [0:3];
    logic [1:0] hg, g_sel, g_lo_hi;
    logic       hi_v;
    for (int i = 0; i < LQ_SIZE; i++) begin
      logic mmio_ok, hum_skip;
      mmio_ok = !lq[i].is_mmio ||
                (mm_common && lq_drdy_q[i] && lq_athd_q[i]) ||
                (lf_common && lf_ok_q[i]);
      // While the L1D waits for a line, only loads of one part to other sets go
      hum_skip = l1d_hum_eff && !lq[i].is_mmio &&
                 (mb_active || (lq[i].max_beat != 2'd0) || lq_hum_same_q[i]);
      lq_can_issue[i] = lq[i].valid && lq[i].addr_ready && !lq[i].done &&
                        !lq[i].miss_wait && !hum_skip &&
                        (!lq[i].must_wait || lq[i].dep_zero) && lq[i].xpage_zero &&
                        !s1_lq_oh_q[i] && mmio_ok;
    end
    for (int g = 0; g < 4; g++) begin
      logic [3:0] m;
      m      = lq_can_issue[g*4 +: 4];
      g_v[g] = |m;
      if      (m[0]) g_i[g] = 2'd0;
      else if (m[1]) g_i[g] = 2'd1;
      else if (m[2]) g_i[g] = 2'd2;
      else           g_i[g] = 2'd3;
    end
    hg = lq_head[3:2];
    case (hg)
      2'd0:    hm_raw = lq_can_issue[3:0];
      2'd1:    hm_raw = lq_can_issue[7:4];
      2'd2:    hm_raw = lq_can_issue[11:8];
      default: hm_raw = lq_can_issue[15:12];
    endcase
    hm_hi = hm_raw & (4'hF << lq_head[1:0]);
    hi_v  = |hm_hi;
    if      (hm_hi[0]) g_lo_hi = 2'd0;
    else if (hm_hi[1]) g_lo_hi = 2'd1;
    else if (hm_hi[2]) g_lo_hi = 2'd2;
    else               g_lo_hi = 2'd3;

    g_sel      = hg;
    pick_valid = |g_v;
    if (hi_v) begin
      pick_idx = {hg, g_lo_hi};
    end else begin
      if      (g_v[hg + 2'd1]) g_sel = hg + 2'd1;
      else if (g_v[hg + 2'd2]) g_sel = hg + 2'd2;
      else if (g_v[hg + 2'd3]) g_sel = hg + 2'd3;
      else                     g_sel = hg;
      pick_idx = {g_sel, g_i[g_sel]};
    end
  end

  logic [LQ_SIZE-1:0] lq_hold_c;
  always_comb for (int i = 0; i < LQ_SIZE; i++) lq_hold_c[i] = lq[i].is_mmio && !(lf_common && lf_ok_q[i]) && !mmio_rob_head_v;
  wire s0_hold = !mb_active && lq_hold_c[pick_idx];

  logic               pf1_v_q;        // second page of the load that left the AGU in the last clock
  logic [LQ_BITS-1:0] pf1_i_q;
  logic [19:0]        pf1_q;

  // S0: which part of the load is read
  logic               s0_issue;
  logic [LQ_BITS-1:0] s0_lq_idx;
  logic [31:0]        s0_word_addr;
  logic               s0_is_q64;
  logic [1:0]         s0_beat, s0_max_beat;

  // Pause S0 when L1D is busy. (No pause for the slow path of x87_expand (FILD, 0.0, unaligned): it is fully pipelined, and a fast
  // load that would collide with it at the output register takes the slow path as well.)
  logic exp_busy;
  always_comb begin
    s0_issue     = 1'b0;
    s0_lq_idx    = mb_active ? mb_lq_idx : pick_idx;
    s0_is_q64    = mb_active ? 1'b0 : (lq[pick_idx].is_q64 && !lq[pick_idx].is_mmio);
    s0_max_beat  = mb_active ? mb_max_beat :
                   ((lq[pick_idx].is_q64 && lq[pick_idx].is_mmio && (lq[pick_idx].max_beat == 2'd0)) ? 2'd1 : lq[pick_idx].max_beat);
    s0_beat      = mb_active ? mb_beat : 2'd0;
    s0_word_addr = mb_active ? mb_word_addr_q : {lq[pick_idx].addr[31:2], 2'b00};

    // Not while the L1D is busy (except device reads and hits under a miss), a device read is going on, or a store that
    // crosses a page has just been found (a clock until sq_xp knows it)
    if (!mmio_ld_busy_q && !viol_chk_xpf_q &&
        (!l1d_busy || lq[s0_lq_idx].is_mmio || (l1d_hum_eff && !mb_active))) begin
      if (mb_active) begin
        // The next parts wait for older stores that cross a page, too.
        // Doublewords of a frame buffer read: not while its line is on the way or a device write is going on. They do not wait for such stores: the read
        // will be repeated anyway, and a store that still needs a page walk would wait for the end of the read.
        if (!s1_valid && (lq[mb_lq_idx].is_mmio ? !(lfb_rd_wait || dev_st_q) : lq[mb_lq_idx].xpage_zero)) s0_issue = 1'b1;
      end else if (pick_valid) begin
        s0_issue = 1'b1;
      end
    end
  end

  wire s0_is_mmio    = lq[s0_lq_idx].is_mmio;
  logic [3:0] s0_mmio_be;
  always_comb begin
    logic [3:0] lsz;
    logic [7:0] rlbe, slbe;
    lsz  = byte_size(lq[s0_lq_idx].width, lq[s0_lq_idx].is_fp, lq[s0_lq_idx].cc[2:0]);
    rlbe = (lsz == 4'd1) ? 8'h01 : (lsz == 4'd2) ? 8'h03 : 8'h0F;
    slbe = rlbe << lq[s0_lq_idx].addr[1:0];
    if (s0_beat == 2'd0)
      s0_mmio_be = (lsz == 4'd8) ? (4'hF << lq[s0_lq_idx].addr[1:0]) : slbe[3:0];
    else if (s0_beat == 2'd1)
      s0_mmio_be = (lsz == 4'd8) ? 4'hF : slbe[7:4];
    else
      s0_mmio_be = (4'h1 << lq[s0_lq_idx].addr[1:0]) - 4'h1;
  end

  assign l1d_ld_req  = s0_issue && !s0_is_mmio;
  assign l1d_ld_addr = s0_word_addr;

  // Wake-up of the consumers, before it is known whether the load hits. Not in the clock of a flush: a load that survives it
  // wakes them later (ld_s1_will_wb / ld_int_wb)
  assign ld_wake_v   = s0_issue && !s0_is_mmio && !flush &&
                       (mb_active ? ((mb_beat == mb_max_beat) && !lq[mb_lq_idx].is_fp && lq[mb_lq_idx].prd_en)
                                  : lq[pick_idx].int_1beat);
  assign ld_wake_prd = lq[s0_lq_idx].prd;

  // S1: confirmed by the hit of the L1D, or because the stores deliver all bytes
  // s1_blk: older stores (s1_blk_c) cover bytes of the load, and their data is not here yet. From flip-flops; it joins in the last LUT behind the L1D hit
  logic [SQ_SIZE-1:0] s1_blk_c;
  wire s1_blk          = |s1_blk_c;
  wire s1_l1d_hit      = l1d_ld_resp_valid && l1d_ld_resp_hit;
  wire s1_hit_or_fwd   = !s1_blk && (s1_l1d_hit || (!s1_is_mmio_q && s1_full_fwd));
  wire s1_int_last     = s1_valid && s1_int_last_q;
  assign ld_s1_will_wb = s1_int_last && s1_hit_or_fwd && !(flush && rob_fl(flush_rng, s1_rob_idx));
  assign ld_s1_prd     = s1_prd;
  assign ld_s1_cancel  = s1_int_last && !s1_hit_or_fwd;

  // S0: address comparison with all stores. Whether a store is older, valid or leaving is looked at in S1, where there is more time;
  // the store at the head is compared separately, because it may leave in this clock
  logic [7:0]         s0_raw_hit [0:SQ_SIZE-1];
  logic [SQ_SIZE-1:0] s0_raw_any;
  logic [1:0]         s0_raw_hs  [0:SQ_SIZE-1];
  logic [7:0]         s0_last_hit;
  logic [1:0]         s0_last_hs;
  wire [27:0]         s0_hi_p1 = mb_active ? mb_hi_p1_q : lq[pick_idx].addr_hi_p1;
  // Bytes of the window that a store covers. d: distance from the first byte of the window to the last byte of the store's container (0..15)
  function automatic logic [7:0] st_cover(input logic [3:0] d, input width_t w);
    for (int b = 0; b < 8; b++)
      case (w)
        W8:      st_cover[b] = (d == 4'(b + 3));
        W16:     st_cover[b] = (d == 4'(b + 2)) || (d == 4'(b + 3));
        W64:     st_cover[b] = (d >= 4'(b)) && (d <= 4'(b + 7));
        default: st_cover[b] = (d >= 4'(b)) && (d <= 4'(b + 3));
      endcase
  endfunction
  // ... whether it covers any; the window has 8 (q64) or 4 bytes
  function automatic logic st_cover_any(input logic [3:0] d, input width_t w, input logic q64);
    case (w)
      W8:      return (d >= 4'd3) && (d <= (q64 ? 4'd10 : 4'd6));
      W16:     return (d >= 4'd2) && (d <= (q64 ? 4'd10 : 4'd6));
      W64:     return (d <= (q64 ? 4'd14 : 4'd10));
      default: return (d <= (q64 ? 4'd10 : 4'd6));
    endcase
  endfunction
  always_comb begin
    logic [2:0] d_hi2;
    logic [3:0] d_lo;
    logic [7:0] m;
    logic       eq, x;
    sq_entry_t  sq_he;
    d_hi2 = 3'd0; d_lo = 4'd0; m = 8'd0; eq = 1'b0; x = 1'b0;
    for (int s = 0; s < SQ_SIZE; s++) begin
      d_hi2         = {1'b0, sq[s].addr_px[3:2]} - {1'b0, s0_word_addr[3:2]};
      d_lo          = {d_hi2[1:0], sq[s].addr_px[1:0]};
      eq            = sq[s].valid && sq[s].addr_ready && !sq[s].page_cross && (sq[s].addr_px[31:4] == (d_hi2[2] ? s0_hi_p1 : s0_word_addr[31:4]));
      m             = st_cover(d_lo, sq[s].width);
      x             = sq[s].addr[2] ^ s0_word_addr[2];
      s0_raw_hit[s] = eq ? {m[7:4] & {4{s0_is_q64}}, m[3:0]} : 8'd0;
      s0_raw_any[s] = eq && st_cover_any(d_lo, sq[s].width, s0_is_q64);
      s0_raw_hs[s]  = {(sq[s].width == W64) && !x, (sq[s].width == W64) && x};
    end
    // The same for the store at the head
    sq_he       = sq[sq_head[SQ_BITS-1:0]];
    d_hi2       = {1'b0, sq_he.addr_px[3:2]} - {1'b0, s0_word_addr[3:2]};
    d_lo        = {d_hi2[1:0], sq_he.addr_px[1:0]};
    eq          = sq_he.valid && sq_he.addr_ready && !sq_he.page_cross && (sq_he.addr_px[31:4] == (d_hi2[2] ? s0_hi_p1 : s0_word_addr[31:4]));
    m           = st_cover(d_lo, sq_he.width);
    x           = sq_he.addr[2] ^ s0_word_addr[2];
    s0_last_hit = eq ? {m[7:4] & {4{s0_is_q64}}, m[3:0]} : 8'd0;
    s0_last_hs  = {(sq_he.width == W64) && !x, (sq_he.width == W64) && x};
  end

  // --------------------------------------------------------------------------
  // S1: bytes from the store queue, for each byte those of the youngest older store. A tree over the 16 entries in fixed order:
  //     entries below sq_head have wrapped round and are younger than those above; within each half the larger index is younger
  // --------------------------------------------------------------------------
  logic [7:0]         s1_fwd_mask;
  logic [63:0]        s1_fwd_data;
  // Which of the stores without data the load waits for: the youngest one, whose data mostly comes last. Not for one that has just been announced: if there is no
  // other, the load tries again at once
  logic [SQ_SIZE-1:0] fps_ev_c, s1_park_c;
  logic [SQ_BITS-1:0] s1_park_i;
  always_comb begin
    for (int s = 0; s < SQ_SIZE; s++) fps_ev_c[s] = fps_ev_v && (fps_ev_idx == SQ_BITS'(s));
    s1_park_c = s1_blk_c & ~fps_ev_c & ~fps_ev_q;
    s1_park_i = '0;
    for (int s = 0; s < SQ_SIZE; s++) if (s1_park_c[s]) s1_park_i = SQ_BITS'(s);
    for (int s = 0; s < SQ_SIZE; s++) if (s1_park_c[s] && (SQ_BITS'(s) < sq_head[SQ_BITS-1:0])) s1_park_i = SQ_BITS'(s);     // (behind the end of the ring)
  end
  always_comb begin
    logic [7:0]  st_hit  [0:SQ_SIZE-1], st_wrap [0:SQ_SIZE-1];
    logic [63:0] st_dat  [0:SQ_SIZE-1];
    logic [7:0]  l1_hit  [0:7], l1_wrap [0:7];
    logic [7:0]  p_hit   [0:3], p_wrap  [0:3];
    logic [7:0]  q_hit   [0:1], q_wrap  [0:1];
    logic [63:0] l1_dat  [0:7], p_dat   [0:3], q_dat [0:1];
    logic [7:0]  tree_hit, last_hit;
    logic [63:0] tree_dat, last_dat;
    logic [SQ_BITS-1:0] sq_h_lo;
    logic               en_s, w_s, pr;

    sq_h_lo = sq_head[SQ_BITS-1:0];
    en_s    = 1'b0;
    w_s     = 1'b0;
    pr      = 1'b0;

    // 1. The half of the store's data for each doubleword of the window (the bytes are in their lanes already)
    for (int s = 0; s < SQ_SIZE; s++) begin
      st_dat[s]   = {s1_sq_hs_q[s][1] ? sq[s].dhi : sq[s].dlo, s1_sq_hs_q[s][0] ? sq[s].dhi : sq[s].dlo};
      en_s        = s1_sq_older_q[s] && sq[s].valid && sq[s].addr_ready;
      s1_blk_c[s] = en_s && s1_sq_any_q[s] && !sq[s].d_ok;
      w_s        = (SQ_BITS'(s) < sq_h_lo);
      st_hit[s]  = en_s ? s1_sq_hit_q[s] : 8'd0;
      st_wrap[s] = {8{w_s}};
    end

    // 2. The store that has just left the queue
    last_hit = (last_st_v && s1_last_older_q) ? s1_last_hit_q : 8'd0;
    last_dat = {s1_last_hs_q[1] ? last_st_dhi : last_st_dlo, s1_last_hs_q[0] ? last_st_dhi : last_st_dlo};

    // 3. The tree (16 -> 8 -> 4 -> 2 -> 1)
    for (int j = 0; j < 8; j++) begin
      l1_hit[j] = st_hit[2*j] | st_hit[2*j+1];
      for (int b = 0; b < 8; b++) begin
        pr = st_hit[2*j+1][b] && !(st_hit[2*j][b] && st_wrap[2*j][b] && !st_wrap[2*j+1][b]);
        l1_wrap[j][b]       = pr ? st_wrap[2*j+1][b]       : st_wrap[2*j][b];
        l1_dat[j][b*8 +: 8] = pr ? st_dat[2*j+1][b*8 +: 8] : st_dat[2*j][b*8 +: 8];
      end
    end
    for (int j = 0; j < 4; j++) begin
      p_hit[j] = l1_hit[2*j] | l1_hit[2*j+1];
      for (int b = 0; b < 8; b++) begin
        pr = l1_hit[2*j+1][b] && !(l1_hit[2*j][b] && l1_wrap[2*j][b] && !l1_wrap[2*j+1][b]);
        p_wrap[j][b]       = pr ? l1_wrap[2*j+1][b]       : l1_wrap[2*j][b];
        p_dat[j][b*8 +: 8] = pr ? l1_dat[2*j+1][b*8 +: 8] : l1_dat[2*j][b*8 +: 8];
      end
    end
    for (int j = 0; j < 2; j++) begin
      q_hit[j] = p_hit[2*j] | p_hit[2*j+1];
      for (int b = 0; b < 8; b++) begin
        pr = p_hit[2*j+1][b] && !(p_hit[2*j][b] && p_wrap[2*j][b] && !p_wrap[2*j+1][b]);
        q_wrap[j][b]       = pr ? p_wrap[2*j+1][b]       : p_wrap[2*j][b];
        q_dat[j][b*8 +: 8] = pr ? p_dat[2*j+1][b*8 +: 8] : p_dat[2*j][b*8 +: 8];
      end
    end
    tree_hit = q_hit[0] | q_hit[1];
    for (int b = 0; b < 8; b++) begin
      pr = q_hit[1][b] && !(q_hit[0][b] && q_wrap[0][b] && !q_wrap[1][b]);
      tree_dat[b*8 +: 8] = pr ? q_dat[1][b*8 +: 8] : q_dat[0][b*8 +: 8];
    end

    // The store that has left is the oldest
    s1_fwd_mask = tree_hit | last_hit;
    for (int b = 0; b < 8; b++)
      s1_fwd_data[b*8 +: 8] = tree_hit[b] ? tree_dat[b*8 +: 8] : last_dat[b*8 +: 8];
  end

  // S1: bytes of the L1D and of the stores
  logic        s1_full_fwd;
  logic        s1_can_complete;
  logic [63:0] s1_merged64;
  logic [95:0] s1_final_raw;
  logic [63:0] s1_extracted64;

  always_comb begin
    s1_full_fwd     = s1_is_q64 ? (&s1_fwd_mask) : (&s1_fwd_mask[3:0]);
    s1_can_complete = s1_valid && (s1_is_mmio_q || (!s1_blk && (s1_full_fwd || (l1d_ld_resp_valid && l1d_ld_resp_hit))));

    // (l1d_ld_resp_rdata is the lower half of l1d_ld_resp_rdata64)
    s1_merged64 = s1_is_mmio_q ? {32'd0, mmio_ld_rdata_q} : l1d_ld_resp_rdata64;
    for (int b = 0; b < 8; b++) begin
      if (!s1_is_mmio_q && s1_fwd_mask[b])
        s1_merged64[b*8 +: 8] = s1_fwd_data[b*8 +: 8];
    end

    s1_final_raw = mb_accum;
    if (s1_is_q64) begin
      s1_final_raw[63:0] = s1_merged64;
    end else begin
      case (s1_beat)
        2'd0: s1_final_raw[31:0]  = s1_merged64[31:0];
        2'd1: s1_final_raw[63:32] = s1_merged64[31:0];
        default: s1_final_raw[95:64] = s1_merged64[31:0];
      endcase
    end

    s1_extracted64 = 64'(s1_final_raw >> {s1_byte_off, 3'b000});
  end

  // S1: sign or zero extension of an integer load
  logic [31:0] s1_int_val;
  always_comb begin
    case (s1_width)
      W8:  s1_int_val = s1_cc[0] ? {{24{s1_extracted64[7]}},  s1_extracted64[7:0]}
                                 : {24'd0,                    s1_extracted64[7:0]};
      W16: s1_int_val = s1_cc[0] ? {{16{s1_extracted64[15]}}, s1_extracted64[15:0]}
                                 : {16'd0,                    s1_extracted64[15:0]};
      default: s1_int_val = s1_extracted64[31:0];
    endcase
  end

  wire s1_finishes_load = s1_can_complete && (s1_beat == s1_max_beat) &&
                          !(flush && rob_fl(flush_rng, s1_rob_idx));

  // S2: integer result
  always_comb begin
    ld_int_wb = s2_ld_wb_q;
    if (flush && rob_fl(flush_rng, s2_ld_wb_q.rob_idx)) ld_int_wb.valid = 1'b0;
  end

  // Floating point loads: conversion to 80 bits
  logic                 exp_out_valid;
  logic [79:0]          exp_out_ext80;
  logic [ROB_BITS-1:0]  exp_out_rob;
  logic [FPRF_BITS-1:0] exp_out_fprd;

  (* keep_hierarchy = "yes" *)
  x87_expand u_expand (
    .clk         (clk),
    .rst         (rst),
    .flush       (flush),
    .flush_rng   (flush_rng),
    .in_valid    (s1_finishes_load && s1_is_fp),
    .in_aligned0 (s1_aligned0_q),
    .in_fmt      (s1_cc[2:0]),
    .in_fast_data(s1_merged64),
    .in_data     (s1_extracted64),
    .in_rob      (s1_rob_idx),
    .in_fprd     (s1_fprd),
    .busy        (exp_busy),
    .out_valid   (exp_out_valid),
    .out_fast    (ld_fpw_ok),
    .out_ext80   (exp_out_ext80),
    .out_rob     (exp_out_rob),
    .out_fprd    (exp_out_fprd)
  );

  assign ld_fpw_v    = s1_valid && s1_fpw_q;
  assign ld_fpw_fprd = s1_fprd;

  always_comb begin
    ld_fp_wb         = '0;
    ld_fp_wb.valid   = exp_out_valid && !(flush && rob_fl(flush_rng, exp_out_rob));
    ld_fp_wb.rob_idx = exp_out_rob;
    ld_fp_wb.fprd    = exp_out_fprd;
    ld_fp_wb.fprd_en = 1'b1;
    ld_fp_wb.fdata   = exp_out_ext80;
  end

  // --------------------------------------------------------------------------
  // Stores Leave the Queue: into the L1D or onto the Device Bus
  // Doublewords 0, 1 and 2 of the store; the bytes are in their lanes, only data that came before an odd address is turned here
  // --------------------------------------------------------------------------
  // (byte i of w to byte i + r; what leaves at the top enters below)
  function automatic logic [63:0] st_lane(input logic [63:0] w, input logic [1:0] r);
    case (r)
      2'd1:    return {w[55:0], w[63:56]};
      2'd2:    return {w[47:0], w[63:48]};
      2'd3:    return {w[39:0], w[63:40]};
      default: return w;
    endcase
  endfunction
  function automatic logic [3:0] st_mask(input width_t w);
    return (w == W8) ? 4'b0001 : (w == W16) ? 4'b0011 : 4'b1111;
  endfunction
  wire  [1:0]  sq_h_r    = sq[sq_h].addr[1:0];
  wire  [63:0] sq_h_lane = st_lane({sq[sq_h].dhi, sq[sq_h].dlo}, sq_h_r & {2{sq[sq_h].d_raw}});
  wire  [7:0]  sq_h_rbe  = {4'd0, st_mask(sq[sq_h].width)} << sq_h_r;
  wire  [3:0]  sq_h_be1  = sq_h_w64 ? 4'hF : sq_h_rbe[7:4];                    // doubleword 1
  wire  [3:0]  sq_h_be2  = sq_h_w64 ? ~sq_h_rbe[3:0] : 4'd0;                   // doubleword 2
  wire  [31:0] sq_h_dw1  = sq_h_w64 ? sq_h_lane[63:32] : sq_h_lane[31:0];

  assign l1d_st_req      = sq_h_req && !sq_h_is_mmio;
  assign l1d_st_addr     = (st_beat_q != 2'd0) ? st_hi_addr_q : {sq[sq_h].addr[31:2], 2'b00};
  assign l1d_st_wdata    = st_beat_q[0] ? sq_h_dw1 : sq_h_lane[31:0];
  assign l1d_st_be       = (st_beat_q == 2'd0) ? sq_h_rbe[3:0] : st_beat_q[0] ? sq_h_be1 : sq_h_be2;
  assign l1d_st_hi_wdata = st_beat_q[0] ? sq_h_lane[31:0] : sq_h_dw1;
  assign l1d_st_hi_be    = st_beat_q[0] ? sq_h_be2 : ((st_beat_q == 2'd0) && !sq_h_eol) ? sq_h_be1 : 4'd0;

  assign dev_ld_go       = dev_fire_q;
  assign mmio_req        = (mmio_ld_busy_q && !mmio_ld_lfb_q) || (mmio_st_go && !sq_h_post);
  assign lfb_rd_req      = mmio_ld_busy_q && mmio_ld_lfb_q;
  assign mmio_busy       = mmio_ld_busy_q || lfb_rd_busy || (mb_active && lq[mb_lq_idx].is_mmio) || (s1_valid && s1_is_mmio_q);
  assign mmio_wr         = !mmio_ld_busy_q && mmio_st_go;
  assign mmio_addr       = mmio_ld_busy_q ? mmio_ld_addr_q : l1d_st_addr;
  assign mmio_wdata      = l1d_st_wdata;
  assign mmio_be         = mmio_ld_busy_q ? mmio_ld_be_q : l1d_st_be;

  wire agu_ld_is_mmio    = ext_mmio_en && agu_ld_dev;
`ifdef SIMULATION
  always_ff @(posedge clk)
    if (!rst && agu_ld_en && agu_ld_valid && (agu_ld_dev != ((agu_ld_addr[31:17] == 15'h0005) || (agu_ld_addr[31:30] == 2'b11))))
      $fatal(1, "lsu: device class of a load wrong, address %h", agu_ld_addr);
`endif
  wire agu_st_is_mmio    = ext_mmio_en && ((agu_st_addr[31:17] == 15'h0005) || (agu_st_addr[31:30] == 2'b11));

  // Parts of the load whose address arrives
  logic [3:0] agu_ld_sz, agu_ld_end;
  logic       agu_ld_is_q64;
  logic [1:0] agu_ld_max_beat;
  always_comb begin
    agu_ld_sz       = byte_size(lq[agu_ld_lq_idx].width, lq[agu_ld_lq_idx].is_fp, lq[agu_ld_lq_idx].cc[2:0]);
    agu_ld_is_q64   = (agu_ld_addr[4:2] != 3'b111) &&
                      ((agu_ld_sz == 4'd8) ||
                       (agu_ld_sz <= 4'd4 && (({2'b0, agu_ld_addr[1:0]} + agu_ld_sz) > 4'd4)));
    agu_ld_end      = {2'b0, agu_ld_addr[1:0]} + agu_ld_sz - 4'd1;
    // An unaligned 8-byte load covers three dwords: beat 0 reads the first two (is_q64), beat 2 the last one
    agu_ld_max_beat = (agu_ld_is_q64 && !agu_ld_end[3]) ? 2'd0 : agu_ld_end[3:2];
  end

  // Size and doubleword-cross flag of the store in the AGU; integer data goes into its lanes here
  logic [3:0]  agu_asz;
  logic        agu_crosses;
  always_comb begin
    agu_asz     = byte_size(sq[agu_st_sq_idx].width, 1'b0, 3'd0);
    agu_crosses = (({2'b0, agu_st_addr[1:0]} + agu_asz) > 4'd4);
  end
  wire [63:0] agu_st_lane = st_lane({2{agu_st_wdata}}, agu_st_addr[1:0]);
  // Data of the FPU: into its lanes if the address is known (a free entry still has the address of its last store: valid counts)
  wire        fps_ok      = fps_v && !(flush && rob_fl(flush_rng, fps_rob));
  wire        fps_known   = sq[fps_idx].valid && sq[fps_idx].addr_ready;
  wire [63:0] fps_lane    = st_lane({fps_w64 ? fps_data[63:32] : fps_data[31:0], fps_data[31:0]}, sq[fps_idx].addr[1:0] & {2{fps_known}});

`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst) begin
    if (sq_h_req && !sq[sq_h].d_ok && !sq[sq_h].d_raw) $fatal(1, "lsu: a store leaves the queue without its data");
    if (fps_ok && (sq[fps_idx].d_ok || sq[fps_idx].d_raw)) $fatal(1, "lsu: data of the FPU for store %0d, which has data already", fps_idx);
    if (fps_ok && sq[fps_idx].valid && sq[fps_idx].committed) $fatal(1, "lsu: data of the FPU for a store that is committed");
  end
`endif

  // A store's address has arrived: were younger loads to the same bytes sent already? Does it hit code?
  // - 1st clock: comparison with all loads (viol_vec_q); tags of the L1I and page bits (sq_smc_q); st_ready to the ROB
  // - 2nd clock: the oldest of these loads -> mem_viol_*
  logic                viol_chk_v_q;
  logic                viol_chk_xpf_q;
  logic [SQ_BITS-1:0]  viol_chk_sq_q;
  logic [ROB_BITS-1:0] viol_chk_rob_q;
  logic [31:0]         viol_chk_addr_q;
  logic [31:0]         viol_chk_addr_px_q;
  logic                viol_chk_cross_q;
  logic [19:0]         viol_chk_pfn1_q;
  logic [3:0]          viol_chk_lomin_q;
  logic                viol_chk_w64_q;
  logic                viol_chk_mmio_q;
  logic [LQ_SIZE-1:0]  viol_chk_dep_q;
  logic                viol_vec_v_q;
  logic [ROB_BITS-1:0] viol_vec_rob_q;
  logic [LQ_SIZE-1:0]  viol_vec_q;
  logic [7:0]          viol_pc_hash_q;
  logic [7:0]          viol_st_h1_q, viol_st_h2_q;   // PC hash of the store that detected the violation
  // Store-Set lookup of the load leaving the AGU
  wire  [7:0]          ssit_li = lq[agu_ld_lq_idx].pc_hash;
  wire  [8:0]          ssit_rd = ssit_mem[ssit_li];
  logic [SQ_SIZE-1:0]  ssit_wm_c;
  always_comb for (int s = 0; s < SQ_SIZE; s++) ssit_wm_c[s] = ssit_rd[8] || (sq[s].pc_hash == ssit_rd[7:0]);

  assign stk_valid = viol_chk_v_q;
  assign stk_line0 = viol_chk_addr_q[31:5];
  assign stk_line1 = viol_chk_cross_q ? {viol_chk_pfn1_q, 7'd0} : viol_chk_addr_px_q[31:5];

  wire [31:12] viol_hi_pg_c = viol_chk_cross_q ? viol_chk_pfn1_q : viol_chk_addr_px_q[31:12];     // page of the last byte

  assign viol_chk_busy = viol_vec_v_q;
  assign viol_chk_rob  = viol_vec_rob_q;

  // 1st clock
  logic [LQ_SIZE-1:0]  viol_vec_c, ov_c;
  wire                 viol_dev_c = viol_chk_mmio_q && !(lfb_en && (viol_chk_addr_q[31:22] == lfb_tag[11:2]) && (lfb_4m || (viol_chk_addr_q[21:20] == lfb_tag[1:0])));
  logic                st_smc_hit_c;
  always_comb begin
    logic [3:0]  lsz, lo_max;
    logic [4:0]  d_lo;
    logic        hi_eq, st_ok, cross_ov, sh_hit, ev_hit;
    logic [31:0] smc_hi_a;
    logic [18:0] eff_lo_m0, eff_lo_m1, eff_lo_m2, eff_lo_m3;
    logic [18:0] eff_hi_m0, eff_hi_m1, eff_hi_m2, eff_hi_m3;
    st_ok      = viol_chk_v_q && !(flush && rob_fl(flush_rng, viol_chk_rob_q));
    lsz        = 4'd0; lo_max = 4'd0; d_lo = 5'd0; hi_eq = 1'b0; cross_ov = 1'b0;
    viol_vec_c = '0;
    ov_c       = '0;
    for (int i = 0; i < LQ_SIZE; i++) begin
      lsz      = byte_size(lq[i].width, lq[i].is_fp, lq[i].cc[2:0]);
      lo_max   = (viol_chk_w64_q ? 4'd6 : 4'd2) + lsz;
      d_lo     = {1'b0, viol_chk_addr_px_q[3:0]} - {1'b0, lq[i].addr[3:0]};
      // Both the next physical block (stores of 1 to 3 bytes at the end of a page, whose container reaches over it)
      // and the translated next page (stores at the start of a page against loads that cross into it)
      hi_eq    = (viol_chk_addr_px_q[31:4] == (d_lo[4] ? lq[i].addr_hi_p1 : lq[i].addr[31:4])) ||
                 (lq[i].page_cross && d_lo[4] && (viol_chk_addr_px_q[31:4] == {lq[i].pfn1, 8'h00}));
      // A store that crosses a page (rare) counts as a hit for every younger load that was sent: saves the second comparison
      cross_ov = viol_chk_cross_q;
      ov_c[i] = cross_ov || (viol_dev_c && lq_lfb_q[i]) || (hi_eq && (d_lo[3:0] >= viol_chk_lomin_q) && (d_lo[3:0] <= lo_max));
      viol_vec_c[i] = st_ok && lq[i].valid && lq[i].addr_ready && lq[i].issued &&
                      viol_chk_dep_q[i] && !(flush && rob_fl(flush_rng, lq[i].rob_idx)) && ov_c[i];
    end
    smc_hi_a  = viol_chk_cross_q ? {viol_chk_pfn1_q, 12'h000} : viol_chk_addr_px_q;
    eff_lo_m0 = (l1i_m_we_q[0] && (l1i_m_wi_q == viol_chk_addr_q[13:5])) ? l1i_m_wd_q : sh_fwd_lo_q[0] ? sh_fwd_wd_q : sh_lo_m0_q;
    eff_lo_m1 = (l1i_m_we_q[1] && (l1i_m_wi_q == viol_chk_addr_q[13:5])) ? l1i_m_wd_q : sh_fwd_lo_q[1] ? sh_fwd_wd_q : sh_lo_m1_q;
    eff_lo_m2 = (l1i_m_we_q[2] && (l1i_m_wi_q == viol_chk_addr_q[13:5])) ? l1i_m_wd_q : sh_fwd_lo_q[2] ? sh_fwd_wd_q : sh_lo_m2_q;
    eff_lo_m3 = (l1i_m_we_q[3] && (l1i_m_wi_q == viol_chk_addr_q[13:5])) ? l1i_m_wd_q : sh_fwd_lo_q[3] ? sh_fwd_wd_q : sh_lo_m3_q;
    eff_hi_m0 = (l1i_m_we_q[0] && (l1i_m_wi_q == smc_hi_a[13:5]))        ? l1i_m_wd_q : sh_fwd_hi_q[0] ? sh_fwd_wd_q : sh_hi_m0_q;
    eff_hi_m1 = (l1i_m_we_q[1] && (l1i_m_wi_q == smc_hi_a[13:5]))        ? l1i_m_wd_q : sh_fwd_hi_q[1] ? sh_fwd_wd_q : sh_hi_m1_q;
    eff_hi_m2 = (l1i_m_we_q[2] && (l1i_m_wi_q == smc_hi_a[13:5]))        ? l1i_m_wd_q : sh_fwd_hi_q[2] ? sh_fwd_wd_q : sh_hi_m2_q;
    eff_hi_m3 = (l1i_m_we_q[3] && (l1i_m_wi_q == smc_hi_a[13:5]))        ? l1i_m_wd_q : sh_fwd_hi_q[3] ? sh_fwd_wd_q : sh_hi_m3_q;
    sh_hit    = (eff_lo_m0[18] && (eff_lo_m0[17:0] == viol_chk_addr_q[31:14])) ||
                (eff_lo_m1[18] && (eff_lo_m1[17:0] == viol_chk_addr_q[31:14])) ||
                (eff_lo_m2[18] && (eff_lo_m2[17:0] == viol_chk_addr_q[31:14])) ||
                (eff_lo_m3[18] && (eff_lo_m3[17:0] == viol_chk_addr_q[31:14])) ||
                (eff_hi_m0[18] && (eff_hi_m0[17:0] == smc_hi_a[31:14])) ||
                (eff_hi_m1[18] && (eff_hi_m1[17:0] == smc_hi_a[31:14])) ||
                (eff_hi_m2[18] && (eff_hi_m2[17:0] == smc_hi_a[31:14])) ||
                (eff_hi_m3[18] && (eff_hi_m3[17:0] == smc_hi_a[31:14])) ||
                (l1i_miss_act_q && ((l1i_miss_line_q == viol_chk_addr_q[31:5]) ||
                                    (l1i_miss_line_q == smc_hi_a[31:5]))) ||
                (l1i_miss_active_in && ((l1i_miss_line_in == viol_chk_addr_q[31:5]) ||
                                        (l1i_miss_line_in == smc_hi_a[31:5])));
    ev_hit    = ev_lo_q || ev_hi_q || ev_fwd_lo_q || ev_fwd_hi_q ||
                (l1i_evict_v_q && ((evict_pg_w == smc_pg_idx(viol_chk_addr_q[31:12])) ||
                                   (evict_pg_w == smc_pg_idx(smc_hi_a[31:12]))));
    st_smc_hit_c = !viol_chk_mmio_q && (sh_hit || ev_hit);
  end

  // 2nd clock: the oldest one, from flip-flops. If it is flushed in this clock, all younger ones are flushed, too: so lq_flushed is
  // only looked at for this one, beside the choice
  logic                viol_hit_c;
  logic [ROB_BITS-1:0] viol_rob_c;
  logic [7:0]          viol_pc_hash_c;
  always_comb begin
    logic [LQ_SIZE-1:0]  viol_eff, hi_mask, v_hi, pick_v, lq_flushed;
    logic [3:0]          g_any, g_bits;
    logic [1:0]          v_hi2, v_lo2;
    logic [LQ_BITS-1:0]  v_idx;
    logic                s2_ok;
    s2_ok = viol_vec_v_q && !(flush && rob_fl(flush_rng, viol_vec_rob_q));
    for (int i = 0; i < LQ_SIZE; i++) begin
      viol_eff[i]   = viol_vec_q[i] && lq[i].valid;
      lq_flushed[i] = flush && rob_fl(flush_rng, lq[i].rob_idx);
    end
    hi_mask    = 16'hFFFF << lq_head[LQ_BITS-1:0];
    v_hi       = viol_eff & hi_mask;
    pick_v     = (|v_hi) ? v_hi : viol_eff;
    g_any[0]   = |pick_v[3:0];
    g_any[1]   = |pick_v[7:4];
    g_any[2]   = |pick_v[11:8];
    g_any[3]   = |pick_v[15:12];
    if      (g_any[0]) begin v_hi2 = 2'd0; g_bits = pick_v[3:0];   end
    else if (g_any[1]) begin v_hi2 = 2'd1; g_bits = pick_v[7:4];   end
    else if (g_any[2]) begin v_hi2 = 2'd2; g_bits = pick_v[11:8];  end
    else               begin v_hi2 = 2'd3; g_bits = pick_v[15:12]; end
    v_lo2          = g_bits[0] ? 2'd0 : g_bits[1] ? 2'd1 : g_bits[2] ? 2'd2 : 2'd3;
    v_idx          = {v_hi2, v_lo2};
    viol_hit_c     = s2_ok && (|g_any) && !lq_flushed[v_idx];
    viol_rob_c     = lq[v_idx].rob_idx;
    viol_pc_hash_c = lq[v_idx].pc_hash;
  end

  // Which loads have to go on waiting: agu_st_valid comes late, so there is an answer with and one without the store in the AGU
  logic [SQ_SIZE-1:0] lq_fl_clr_m_c, lq_old_clr_m_c;
  logic [SQ_SIZE-1:0] unk_no_c, unk_with_c, xp_nx_c;      // sq_unk without the flushed stores / and without the one in the AGU; sq_xp in the next clock
  // (dont_touch, not keep: opt_design joined the two again to save area, and the late agu_st_valid went through eight LUTs in a row)
  (* dont_touch = "true" *) logic [LQ_SIZE-1:0] lq_dz_no_st_c, lq_dz_with_st_c;
  always_comb begin
    lq_fl_clr_m_c      = '0;
    lq_old_clr_m_c     = '0;
    if (last_st_v) lq_old_clr_m_c[last_sq_h_q] = 1'b1;
    if (flush) begin
      for (int s = 0; s < SQ_SIZE; s++) begin
        if (sq[s].valid && !sq[s].committed && rob_fl(flush_rng, sq[s].rob_idx)) begin
          lq_fl_clr_m_c[s]  = 1'b1;
          lq_old_clr_m_c[s] = 1'b1;
        end
      end
    end
    unk_no_c   = sq_unk & ~lq_fl_clr_m_c;
    unk_with_c = unk_no_c & ~(SQ_SIZE'(1) << agu_st_sq_idx);
    xp_nx_c    = sq_xp & ~lq_old_clr_m_c;
    for (int i = 0; i < LQ_SIZE; i++) begin
      lq_dz_no_st_c[i]  = ((lq[i].sq_older & unk_no_c   & lq[i].wait_m) == '0);
      lq_dz_with_st_c[i]= ((lq[i].sq_older & unk_with_c & lq[i].wait_m) == '0);
    end
  end

  // LFB reads: the oldest one that has neither been sent nor checked is compared with the older stores that wait in the queue. (Stores
  // with an address that is still unknown are compared later, like for other loads: viol_vec_c, or ov_c for a read not sent yet.)
  logic [LQ_SIZE-1:0] lf_cand_c, lf_sent_c;
  logic               lf_pick_v_c;
  logic [LQ_BITS-1:0] lf_pick_c;
  logic               lf_conf_c;
  always_comb begin
    logic [LQ_SIZE-1:0] hi_m, p;
    logic [3:0]         be_s;
    for (int i = 0; i < LQ_SIZE; i++) begin
      lf_cand_c[i] = lq[i].valid && lq[i].addr_ready && lq_cls_q[i] && lq_lfb_q[i] && !lq[i].issued && !lq[i].done && !lf_ok_q[i] &&
                     !(lf_c_v_q && (lf_c_q == LQ_BITS'(i)));
      lf_sent_c[i] = lq[i].valid && lq_cls_q[i] && lq_lfb_q[i] && lq[i].issued;
    end
    hi_m        = lf_cand_c & (16'hFFFF << lq_head[LQ_BITS-1:0]);
    p           = (|hi_m) ? hi_m : lf_cand_c;
    lf_pick_v_c = |lf_cand_c;
    lf_pick_c   = '0;
    for (int i = LQ_SIZE-1; i >= 0; i--) if (p[i]) lf_pick_c = LQ_BITS'(i);
    lf_conf_c   = 1'b0;
    be_s        = 4'd0;
    for (int s = 0; s < SQ_SIZE; s++) begin
      be_s = st_mask(sq[s].width) << sq[s].addr[1:0];
      if (lf_c_old_q[s] && sq[s].valid && sq[s].addr_ready && sq[s].is_mmio &&
          (sq[s].crosses || !lf_c_one_q || (sq_cls_q[s] && !sq[s].is_lfb) ||
           ((sq[s].addr[13:2] == lf_c_a_q) && (|(be_s & lf_c_be_q))))) lf_conf_c = 1'b1;
    end
  end

  // --------------------------------------------------------------------------
  // Sequential State Updates
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      lq_head         <= '0;
      lq_tail         <= '0;
      sq_head         <= '0;
      sq_tail         <= '0;
      sq_commit_ptr   <= '0;
      lq_hum_same_q   <= '0;
      lq_cls_q        <= '0;
      lq_lfb_q        <= '0;
      lq_drdy_q       <= '0;
      lf_ok_q         <= '0;
      lf_c_v_q        <= 1'b0;
      lf_c_q          <= '0;
      lf_c_a_q        <= '0;
      lf_c_be_q       <= '0;
      lf_c_one_q      <= 1'b0;
      lf_c_old_q      <= '0;
      sq_cls_q        <= '0;
      dev_ld_q        <= 1'b0;
      dev_fire_q      <= 1'b0;
      dev_st_q        <= 1'b0;
      mmio_ld_rob_q   <= '0;
      mmio_ld_lfb_q   <= 1'b0;
      lq_rel_q        <= '0;
      l1d_hum_d1_q    <= 1'b0;
      s1_valid        <= 1'b0;
      s1_lq_oh_q      <= '0;
      s1_sq_older_q   <= '0;
      s1_last_older_q <= 1'b0;
      s1_int_last_q   <= 1'b0;
      s1_aligned0_q   <= 1'b0;
      s1_fpw_q        <= 1'b0;
      s2_ld_wb_q      <= '0;
      mb_active       <= 1'b0;
      mb_word_addr_q  <= 32'd0;
      mb_hi_p1_q      <= 28'd0;
      st_beat_q       <= 2'd0;
      st_pg2_q        <= 1'b0;
      st_hi_addr_q    <= 32'd0;
      lq_dw_q         <= '0;
      dw_all_q        <= 1'b0;
      fps_ev_q        <= '0;
      mmio_ld_busy_q  <= 1'b0;
      mmio_ld_lq_q    <= '0;
      mmio_ld_addr_q  <= 32'd0;
      mmio_ld_rdata_q <= 32'd0;
      mmio_ld_beat_q  <= 2'd0;
      mmio_ld_max_beat_q <= 2'd0;
      mmio_ld_be_q    <= 4'd0;
      s1_is_mmio_q    <= 1'b0;
      st_ready_valid  <= 1'b0;
      st_ready_rob    <= '0;
      viol_chk_v_q       <= 1'b0;
      viol_chk_xpf_q     <= 1'b0;
      viol_chk_sq_q      <= '0;
      viol_chk_rob_q     <= '0;
      viol_chk_addr_q    <= 32'd0;
      viol_chk_addr_px_q <= 32'd0;
      viol_chk_cross_q   <= 1'b0;
      viol_chk_pfn1_q    <= 20'd0;
      viol_chk_lomin_q   <= 4'd0;
      viol_chk_w64_q     <= 1'b0;
      viol_chk_mmio_q    <= 1'b0;
      viol_chk_dep_q     <= '0;
      viol_vec_v_q       <= 1'b0;
      viol_vec_rob_q     <= '0;
      viol_vec_q         <= '0;
      viol_pc_hash_q     <= 8'd0;
      viol_st_h1_q       <= 8'd0;
      viol_st_h2_q       <= 8'd0;
      mem_viol_valid     <= 1'b0;
      mem_viol_rob       <= '0;
      ssit            <= 256'd0;
      ssit_clr_cnt    <= 21'd0;
      l1i_f1_req_q     <= 1'b0;
      l1i_f1_line_q    <= 27'd0;
      l1i_miss_act_q   <= 1'b0;
      l1i_miss_line_q  <= 27'd0;
      l1i_evict_v_q    <= 1'b0;
      l1i_evict_line_q <= 27'd0;
      sh_fwd_lo_q      <= 4'd0;
      sh_fwd_hi_q      <= 4'd0;
      sh_fwd_wd_q      <= 19'd0;
      ev_fwd_lo_q      <= 1'b0;
      ev_fwd_hi_q      <= 1'b0;
      ev_fwd_sn_q      <= 1'b0;
      sn_v_q           <= 1'b0;
      sn_pg_q          <= 15'd0;
      ev_clr_v_q       <= 1'b0;
      ev_clr_pg_q      <= 15'd0;
      sq_smc_inval_out <= 1'b0;
      sq_smc_q         <= '0;
      sq_hits_ic_q     <= 1'b0;
      last_st_v       <= 1'b0;
      last_sq_h_q     <= '0;
      last_st_dlo     <= 32'd0;
      last_st_dhi     <= 32'd0;
      for (int s = 0; s < SQ_SIZE; s++) begin
        s1_sq_hit_q[s] <= 8'd0;
        s1_sq_hs_q[s]  <= 2'd0;
      end
      s1_sq_any_q     <= '0;
      s1_last_hit_q   <= 8'd0;
      s1_last_hs_q    <= 2'd0;
      cnt_sq_forwards <= 32'd0;
      for (int i = 0; i < LQ_SIZE; i++) begin
        lq[i].valid      <= 1'b0;
        lq[i].miss_wait  <= 1'b0;
        lq[i].xpage_zero <= 1'b1;
      end
      for (int i = 0; i < SQ_SIZE; i++) begin
        sq[i].valid      <= 1'b0;
        sq[i].page_cross <= 1'b0;
        sq[i].d_ok       <= 1'b0;
        sq[i].d_raw      <= 1'b0;
      end
    end else begin
      // The store that leaves the AGU
      viol_chk_v_q       <= agu_st_valid && sq[agu_st_sq_idx].valid &&
                            !(flush && rob_fl(flush_rng, sq[agu_st_sq_idx].rob_idx));
      viol_chk_xpf_q     <= agu_st_valid && agu_st_cross && sq[agu_st_sq_idx].valid &&
                            !(flush && rob_fl(flush_rng, sq[agu_st_sq_idx].rob_idx));
      viol_chk_sq_q      <= agu_st_sq_idx;
      viol_chk_rob_q     <= sq[agu_st_sq_idx].rob_idx;
      viol_chk_addr_q    <= agu_st_addr;
      viol_chk_addr_px_q <= agu_st_addr_px;
      viol_chk_cross_q   <= agu_st_cross;
      viol_chk_pfn1_q    <= agu_st_pfn1;
      viol_chk_lomin_q   <= (agu_asz == 4'd8) ? 4'd0 : (4'd4 - agu_asz);
      viol_chk_w64_q     <= (agu_asz == 4'd8);
      viol_chk_mmio_q    <= agu_st_is_mmio;
      sh_fwd_lo_q        <= (l1i_m_wi_q == s0_smc_lo_idx) ? l1i_m_we_q : 4'd0;
      sh_fwd_hi_q        <= (l1i_m_wi_q == s0_smc_hi_idx) ? l1i_m_we_q : 4'd0;
      sh_fwd_wd_q        <= l1i_m_wd_q;
      ev_fwd_lo_q        <= l1i_evict_v_q && (evict_pg_w == s0_smc_lo_pg);
      ev_fwd_hi_q        <= l1i_evict_v_q && (evict_pg_w == s0_smc_hi_pg);
      ev_fwd_sn_q        <= l1i_evict_v_q && (evict_pg_w == sn_smc_pg);
      sn_v_q             <= l1d_snoop_valid_in && !uc_inval_in;
      sn_pg_q            <= sn_smc_pg;
      ev_clr_v_q         <= ev_snoop_hit_c;
      ev_clr_pg_q        <= sn_pg_q;
      for (int i = 0; i < LQ_SIZE; i++)
        viol_chk_dep_q[i] <= lq[i].sq_older[agu_st_sq_idx] && sq_unk[agu_st_sq_idx];
      // 1st clock -> 2nd clock
      st_ready_valid <= viol_chk_v_q && !(flush && rob_fl(flush_rng, viol_chk_rob_q));
      st_ready_rob   <= viol_chk_rob_q;
      if (viol_chk_v_q && st_smc_hit_c) sq_smc_q[viol_chk_sq_q] <= 1'b1;
      // (a read of another device address has left, from the head of the ROB: LFB reads that went before it have to be repeated)
      viol_vec_v_q   <= (viol_chk_v_q && !(flush && rob_fl(flush_rng, viol_chk_rob_q))) || dev_fire_q;
      viol_vec_rob_q <= dev_fire_q ? mmio_ld_rob_q : viol_chk_rob_q;
      viol_vec_q     <= viol_vec_c | (dev_fire_q ? lf_sent_c : '0);
      // 2nd clock -> output
      mem_viol_valid <= viol_hit_c;
      mem_viol_rob   <= viol_rob_c;
      viol_pc_hash_q <= viol_pc_hash_c;
      viol_st_h1_q   <= sq[viol_chk_sq_q].pc_hash;
      viol_st_h2_q   <= viol_st_h1_q;
      ssit_clr_cnt   <= ssit_clr_cnt + 21'd1;
      if (ssit_clr_cnt == 21'h1FFFFF) begin
        ssit <= 256'd0;
      end else if (mem_viol_valid) begin
        ssit[viol_pc_hash_q]     <= 1'b1;
        ssit_mem[viol_pc_hash_q] <= {ssit[viol_pc_hash_q], viol_st_h2_q};
      end
      // LFB reads: classes of the waiting accesses, the check
      begin
        logic dev_c;
        dev_c = 1'b0;
        for (int i = 0; i < LQ_SIZE; i++) begin
          lq_cls_q[i]  <= lq[i].addr_ready;
          lq_lfb_q[i]  <= lq[i].addr_ready && lq[i].is_mmio && !lq[i].page_cross && lfb_en && lfb_rd_en &&
                          (lq[i].addr[31:22] == lfb_tag[11:2]) && (lfb_4m || (lq[i].addr[21:20] == lfb_tag[1:0]));
          lq_drdy_q[i] <= lq_cls_q[i] && lq[i].addr_ready && (lq_lfb_q[i] ? !lfb_rd_wait : (lq_h0 == LQ_BITS'(i)));
          if (lq[i].valid && lq[i].addr_ready && lq_cls_q[i] && lq[i].is_mmio && !lq_lfb_q[i] && !lq[i].done) dev_c = 1'b1;
        end
        dev_ld_q <= dev_c;
        for (int s = 0; s < SQ_SIZE; s++) sq_cls_q[s] <= sq[s].addr_ready;
        lf_c_v_q   <= lf_pick_v_c;
        lf_c_q     <= lf_pick_c;
        lf_c_a_q   <= lq[lf_pick_c].addr[13:2];
        lf_c_one_q <= (lq[lf_pick_c].max_beat == 2'd0) && !lq[lf_pick_c].is_q64;
        lf_c_be_q  <= lq[lf_pick_c].is_fp ? 4'hF : 4'((lq[lf_pick_c].width == W8) ? 4'h1 : (lq[lf_pick_c].width == W16) ? 4'h3 : 4'hF) << lq[lf_pick_c].addr[1:0];
        lf_c_old_q <= lq[lf_pick_c].sq_older;
        for (int i = 0; i < LQ_SIZE; i++) begin
          if (lf_c_v_q && (lf_c_q == LQ_BITS'(i)) && lq[i].valid && !rob_has_sys && !dev_ld_q && !lf_conf_c) lf_ok_q[i] <= 1'b1;
          if (!lq[i].valid || (viol_chk_v_q && viol_chk_dep_q[i] && ov_c[i])) lf_ok_q[i] <= 1'b0;
        end
      end
      dev_fire_q       <= 1'b0;
      dev_st_q         <= dev_st_c;
      // (place and data of the store that leaves are taken along in every clock, last_st_v says whether there was one)
      last_st_v        <= 1'b0;
      last_sq_h_q      <= sq_h;
      last_st_dlo      <= sq_h_lane[31:0];
      last_st_dhi      <= sq_h_lane[63:32];
      dw_all_q         <= sq_drain_fin && sq[sq_h].d_raw && (sq_h_r != 2'd0);
      fps_ev_q         <= fps_ev_c;
      // Page-crossing stores keep the acknowledged path (their second half may leave the LFB window)
      // (once, a clock after the address has come: the windows do not move while stores wait)
      if (viol_chk_v_q) begin
        sq[viol_chk_sq_q].is_win <= !viol_chk_xpf_q && (viol_chk_addr_q[31:17] == 15'h0005);
        sq[viol_chk_sq_q].is_eng <= !viol_chk_xpf_q && (viol_chk_addr_q[31:26] == lfb_tag[11:6]) && (viol_chk_addr_q[25:16] == 10'h100) &&
                                    (viol_chk_addr_q[15:8] != 8'h83) && (viol_chk_addr_q[15:7] != 9'h103);
        sq[viol_chk_sq_q].is_vd  <= !viol_chk_xpf_q && (viol_chk_addr_q[31:24] == vd_tag);
        sq[viol_chk_sq_q].is_lfb <= !viol_chk_xpf_q && (viol_chk_addr_q[31:22] == lfb_tag[11:2]) && (lfb_4m || (viol_chk_addr_q[21:20] == lfb_tag[1:0]));
        sq[viol_chk_sq_q].is_mmio1 <= ext_mmio_en && ((viol_hi_pg_c[31:17] == 15'h0005) || (viol_hi_pg_c[31:30] == 2'b11));
        // The data was here before the address, and it lies in its lanes. (In time for the first load that sees the address: it compares in this clock.)
        if (sq[viol_chk_sq_q].d_raw && (viol_chk_addr_q[1:0] == 2'd0)) sq[viol_chk_sq_q].d_ok <= 1'b1;
      end
      l1i_f1_req_q     <= l1i_f1_req_in;
      l1i_f1_line_q    <= l1i_f1_line_in;
      l1i_miss_act_q   <= l1i_miss_active_in;
      l1i_miss_line_q  <= l1i_miss_line_in;
      l1i_evict_v_q    <= l1i_evict_pulse_in;
      l1i_evict_line_q <= l1i_evict_line_in;
      sq_smc_inval_out <= 1'b0;
      sq_hits_ic_q     <= 1'b0;
      l1d_hum_d1_q <= l1d_hum_ready;
      // Is the load to the set of the missing line? A load whose address arrives in this clock counts as one: its address
      // comes too late for the comparison
      for (int i = 0; i < LQ_SIZE; i++) begin
        lq_hum_same_q[i] <= (agu_ld_en && (agu_ld_lq_idx == LQ_BITS'(i)))
                            ? 1'b1
                            : (lq[i].addr[14:5] == l1d_miss_set);
      end
      if (l1i_f1_req_q) begin
        // The L1I reads a line that a store in the queue will change: a store that has retired flushes at once, another one is
        // marked and flushes when it retires
        for (int s = 0; s < SQ_SIZE; s++) begin
          if (sq[s].valid && sq[s].addr_ready && !sq[s].is_mmio &&
              ((sq[s].addr[31:5] == l1i_f1_line_q) ||
               (sq[s].crosses && ((sq[s].page_cross ? {sq[s].pfn1, 7'd0}
                                                    : sq[s].addr_px[31:5]) == l1i_f1_line_q)))) begin
            if (sq[s].committed) sq_smc_inval_out <= 1'b1;
            else                 sq_smc_q[s]      <= 1'b1;
          end
        end
      end
      // Is a retired store to the missing line of the L1I still in the queue? Then the L1I waits for it
      if (l1i_miss_active_in) begin
        for (int s = 0; s < SQ_SIZE; s++) begin
          if (sq[s].valid && sq[s].committed && !sq[s].is_mmio &&
              (!sq[s].addr_ready ||
               (sq[s].addr[31:5] == l1i_miss_line_in) ||
               (sq[s].crosses && ((sq[s].page_cross ? {sq[s].pfn1, 7'd0}
                                                    : sq[s].addr_px[31:5]) == l1i_miss_line_in)))) begin
            sq_hits_ic_q <= 1'b1;
          end
        end
      end

      // The loads and the older stores (a store leaves sq_older one clock after it has left the queue, together with its shadow last_st_*)
      for (int i = 0; i < LQ_SIZE; i++) begin
        lq[i].dep_zero   <= agu_st_valid ? lq_dz_with_st_c[i] : lq_dz_no_st_c[i];
        lq[i].sq_older   <= lq[i].sq_older & ~lq_old_clr_m_c;
        lq_rel_q[i]      <= !lq[i].valid || (lq[i].done && ((lq[i].sq_older & sq_unk) == '0));
        lq[i].xpage_zero <= ((lq[i].sq_older & xp_nx_c) == '0);
      end

      // Loads that wait for the L1D look again when its line is here or when it is idle; those that wait for the data of a store
      // when it is announced: chosen in the next clock, they find it in the one after that
      for (int i = 0; i < LQ_SIZE; i++)
        if (lq_dw_q[i] ? (dw_all_q || (fps_ev_v && (fps_ev_idx == lq_dw_sq_q[i]))) : (l1d_refill_done || !l1d_busy)) begin
          lq[i].miss_wait <= 1'b0;
          lq_dw_q[i]      <= 1'b0;
        end

      // 1. Addresses from the back end. The wide fields have agu_*_en as their enable, only addr_ready waits
      //    for the TLB (agu_*_valid)
      if (agu_st_en) begin
        if (sq[agu_st_sq_idx].valid && !(flush && rob_fl(flush_rng, sq[agu_st_sq_idx].rob_idx))) begin
          sq[agu_st_sq_idx].addr_ready <= agu_st_valid;
          sq[agu_st_sq_idx].addr       <= agu_st_addr;
          sq[agu_st_sq_idx].addr_px    <= agu_st_addr_px;
          sq[agu_st_sq_idx].page_cross <= agu_st_cross;
          sq[agu_st_sq_idx].pfn1       <= agu_st_pfn1;
          sq[agu_st_sq_idx].crosses    <= agu_crosses;
          sq[agu_st_sq_idx].is_mmio    <= agu_st_is_mmio;
          if (!agu_st_fpd) begin
            sq[agu_st_sq_idx].dlo      <= agu_st_lane[31:0];
            sq[agu_st_sq_idx].d_ok     <= 1'b1;
          end
        end
      end
      if (fps_ok) begin
        {sq[fps_idx].dhi, sq[fps_idx].dlo} <= fps_lane;
        sq[fps_idx].d_ok  <= fps_known;
        sq[fps_idx].d_raw <= !fps_known;
      end
      // The number of the second page comes last from the TLB: it is entered a clock later. The first one who reads it is stage S1 of the first beat, two clocks
      // behind the address; the check of stores looks only at loads that have been sent.
      pf1_v_q <= agu_ld_en;
      pf1_i_q <= agu_ld_lq_idx;
      pf1_q   <= agu_ld_pfn1;
      if (pf1_v_q) lq[pf1_i_q].pfn1 <= pf1_q;
      if (agu_ld_en) begin
        if (lq[agu_ld_lq_idx].valid && !(flush && rob_fl(flush_rng, lq[agu_ld_lq_idx].rob_idx))) begin
          lq[agu_ld_lq_idx].addr_ready <= agu_ld_valid;
          lq[agu_ld_lq_idx].addr       <= agu_ld_addr;
          lq[agu_ld_lq_idx].addr_hi_p1 <= agu_ld_addr_hi_p1;
          lq[agu_ld_lq_idx].page_cross <= agu_ld_cross;
          lq[agu_ld_lq_idx].must_wait  <= ssit[ssit_li];
          lq[agu_ld_lq_idx].wait_m     <= ssit_wm_c;
          lq[agu_ld_lq_idx].is_q64     <= agu_ld_is_q64;
          lq[agu_ld_lq_idx].is_mmio    <= agu_ld_is_mmio;
          lq[agu_ld_lq_idx].max_beat   <= agu_ld_max_beat;
          lq[agu_ld_lq_idx].int_1beat  <= !lq[agu_ld_lq_idx].is_fp && lq[agu_ld_lq_idx].prd_en &&
                                          (agu_ld_max_beat == 2'd0);
        end
      end

      // A part of a load that is not the last one: kept whether it hits or not. s1_final_raw changes only the doubleword of this part, and a part that has
      // missed is read again before the next one, so the late hit of the L1D does not have to reach 96 clock enables.
      if (s1_valid && (s1_beat != s1_max_beat)) mb_accum <= s1_final_raw;
`ifdef SIMULATION
      if (s1_valid && (s1_beat != s1_max_beat) && mb_active && (mb_lq_idx != s1_lq_idx)) $fatal(1, "lsu: parts of two loads are collected at the same time");
`endif

      // 2. S1 -> S2
      s2_ld_wb_q.valid <= 1'b0;
      if (s1_valid) begin
        if (flush && rob_fl(flush_rng, s1_rob_idx)) begin
          mb_active <= 1'b0;
        end else if (s1_can_complete) begin
          if (|s1_fwd_mask) cnt_sq_forwards <= cnt_sq_forwards + 32'd1;
          if (s1_beat == s1_max_beat) begin
            lq[s1_lq_idx].done <= 1'b1;
            mb_active          <= 1'b0;
            if (!s1_is_fp) begin
              s2_ld_wb_q.valid        <= 1'b1;
              s2_ld_wb_q.rob_idx      <= s1_rob_idx;
              s2_ld_wb_q.prd          <= s1_prd;
              s2_ld_wb_q.prd_en       <= s1_prd_en;
              s2_ld_wb_q.data         <= s1_int_val;
              s2_ld_wb_q.writes_flags <= 1'b0;
            end
          end else begin
            logic [31:0] mb_next_w;
            mb_next_w      = ((s1_word_addr[11:3] == 9'h1FF) && (s1_word_addr[2] || s1_is_q64)) ? {lq[s1_lq_idx].pfn1, 12'h000}
                                                             : (s1_word_addr + (s1_is_q64 ? 32'd8 : 32'd4));
            mb_active      <= 1'b1;
            mb_lq_idx      <= s1_lq_idx;
            mb_beat        <= s1_is_q64 ? 2'd2 : (s1_beat + 2'd1);
            mb_max_beat    <= s1_max_beat;
            mb_word_addr_q <= mb_next_w;
            mb_hi_p1_q     <= mb_next_w[31:4] + 28'd1;
          end
        end else if (!s1_is_mmio_q && s1_blk) begin
          // The data of an older store is still on its way from the FPU. The load waits for it. One of several parts begins again then: what the store waits
          // for may be the result of an older load, and that needs the way through S0. (Nothing has been taken: a store whose address comes now need not repeat it.)
          mb_active            <= 1'b0;
          lq[s1_lq_idx].issued <= 1'b0;
          if (|s1_park_c) begin
            lq[s1_lq_idx].miss_wait <= 1'b1;
            lq_dw_q[s1_lq_idx]      <= 1'b1;
            lq_dw_sq_q[s1_lq_idx]   <= s1_park_i;
          end
        end else if (!s1_is_mmio_q && !l1d_refill_done) begin
          // The L1D does not have it: the load waits, others go on meanwhile
          lq[s1_lq_idx].miss_wait <= 1'b1;
        end
      end
      // A flush also ends a load of several parts that is between two parts
      // (s1_valid = 0)
      if (flush && mb_active && rob_fl(flush_rng, lq[mb_lq_idx].rob_idx)) begin
        mb_active <= 1'b0;
      end
      // An older store turned out to cross a page after the first part was read: the load has to wait until that store has left, but not here. The store may be
      // waiting for an older load, which needs the way through S0 (it stood still then until the next interrupt). The load begins again, as from the start.
      if (mb_active && !s1_valid && !lq[mb_lq_idx].is_mmio && !lq[mb_lq_idx].xpage_zero) begin
        mb_active            <= 1'b0;
        lq[mb_lq_idx].issued <= 1'b0;
      end

      // 3. S0 -> S1. The payload is taken over in every clock; only s1_valid
      //    depends on the choice
      s1_lq_idx       <= s0_lq_idx;
      s1_word_addr    <= s0_word_addr;
      s1_byte_off     <= lq[s0_lq_idx].addr[1:0];
      s1_is_q64       <= s0_is_q64;
      s1_beat         <= s0_beat;
      s1_max_beat     <= s0_max_beat;
      s1_sq_older_q   <= lq[s0_lq_idx].sq_older;
      s1_last_older_q <= lq[s0_lq_idx].sq_older[sq_h];
      s1_is_fp        <= lq[s0_lq_idx].is_fp;
      s1_width        <= lq[s0_lq_idx].width;
      s1_cc           <= lq[s0_lq_idx].cc;
      s1_rob_idx      <= lq[s0_lq_idx].rob_idx;
      s1_prd          <= lq[s0_lq_idx].prd;
      s1_prd_en       <= lq[s0_lq_idx].prd_en;
      s1_int_last_q   <= (s0_beat == s0_max_beat) && !lq[s0_lq_idx].is_fp && lq[s0_lq_idx].prd_en;
      s1_aligned0_q   <= (lq[s0_lq_idx].addr[1:0] == 2'd0) && (s0_is_q64 || (s0_beat == 2'd0));
      s1_fprd         <= lq[s0_lq_idx].fprd;
      s1_fpw_q        <= (s0_beat == s0_max_beat) && lq[s0_lq_idx].is_fp && (lq[s0_lq_idx].addr[1:0] == 2'd0) && (s0_is_q64 || (s0_beat == 2'd0)) &&
                         (lq[s0_lq_idx].cc[2:0] inside {3'd0, 3'd1, 3'd5, 3'd6});
      for (int s = 0; s < SQ_SIZE; s++) begin
        s1_sq_hit_q[s] <= s0_raw_hit[s];
        s1_sq_hs_q[s]  <= s0_raw_hs[s];
      end
      s1_sq_any_q   <= s0_raw_any;
      s1_last_hit_q <= s0_last_hit;
      s1_last_hs_q  <= s0_last_hs;
      s1_lq_oh_q    <= '0;
      s1_is_mmio_q  <= 1'b0;
      if (mmio_ld_busy_q) begin
        if (mmio_ld_lfb_q && !lfb_rd_hit) begin
          // Not in the buffer: the line is on its way; once more when it is here (the other loads go on)
          mmio_ld_busy_q <= 1'b0;
          s1_valid       <= 1'b0;
          // (a later doubleword of the read: the first ones have been read, so it stays "issued" for the comparison with older stores)
          if (!(flush && rob_fl(flush_rng, mmio_ld_rob_q)) && (mmio_ld_beat_q == 2'd0)) lq[mmio_ld_lq_q].issued <= 1'b0;
        end else if (mmio_ld_lfb_q || mmio_ack) begin
          mmio_ld_busy_q  <= 1'b0;
          mmio_ld_rdata_q <= mmio_ld_lfb_q ? lfb_rd_data : mmio_rdata;
          if (!(flush && rob_fl(flush_rng, mmio_ld_rob_q))) begin
            s1_valid               <= 1'b1;
            s1_is_mmio_q           <= 1'b1;
            s1_lq_oh_q[mmio_ld_lq_q] <= 1'b1;
            s1_lq_idx              <= mmio_ld_lq_q;
            s1_word_addr           <= mmio_ld_addr_q;
            s1_byte_off            <= lq[mmio_ld_lq_q].addr[1:0];
            s1_is_q64              <= 1'b0;
            s1_beat                <= mmio_ld_beat_q;
            s1_max_beat            <= mmio_ld_max_beat_q;
            if (mmio_ld_beat_q != mmio_ld_max_beat_q) begin    // the next one is asked for now: no other load in between (its end would end the read, which would begin again)
              mb_active <= 1'b1;
              mb_lq_idx <= mmio_ld_lq_q;
            end
            s1_is_fp               <= lq[mmio_ld_lq_q].is_fp;
            s1_width               <= lq[mmio_ld_lq_q].width;
            s1_cc                  <= lq[mmio_ld_lq_q].cc;
            s1_rob_idx             <= lq[mmio_ld_lq_q].rob_idx;
            s1_prd                 <= lq[mmio_ld_lq_q].prd;
            s1_prd_en              <= lq[mmio_ld_lq_q].prd_en;
            s1_int_last_q          <= 1'b0; // device reads wake their consumers with the result (S2)
            s1_fpw_q               <= 1'b0;
            s1_aligned0_q          <= (lq[mmio_ld_lq_q].addr[1:0] == 2'd0) && (mmio_ld_beat_q == 2'd0);
            s1_fprd                <= lq[mmio_ld_lq_q].fprd;
          end else begin
            s1_valid <= 1'b0;
          end
        end else begin
          s1_valid <= 1'b0;
        end
      end else if (s0_issue && !s0_hold && !(flush && rob_fl(flush_rng, lq[s0_lq_idx].rob_idx))) begin
        if (s0_is_mmio) begin
          s1_valid           <= 1'b0;
          mmio_ld_busy_q     <= 1'b1;
          mmio_ld_lq_q       <= s0_lq_idx;
          mmio_ld_addr_q     <= s0_word_addr;
          mmio_ld_beat_q     <= s0_beat;
          mmio_ld_max_beat_q <= s0_max_beat;
          mmio_ld_be_q       <= s0_mmio_be;
          mmio_ld_rob_q      <= lq[s0_lq_idx].rob_idx;
          mmio_ld_lfb_q      <= lq_lfb_q[s0_lq_idx];
          dev_fire_q         <= !lq_lfb_q[s0_lq_idx];
          lq[s0_lq_idx].issued <= 1'b1;
        end else begin
          s1_valid               <= 1'b1;
          s1_lq_oh_q[s0_lq_idx]  <= 1'b1;
          lq[s0_lq_idx].issued   <= 1'b1;
          if (s0_beat == 2'd0 && s0_max_beat != 2'd0) begin
            mb_active      <= 1'b1;
            mb_lq_idx      <= s0_lq_idx;
            mb_beat        <= 2'd0;
            mb_max_beat    <= s0_max_beat;
            mb_word_addr_q <= {lq[s0_lq_idx].addr[31:2], 2'b00};
            mb_hi_p1_q     <= lq[s0_lq_idx].addr_hi_p1;
          end
        end
      end else begin
        s1_valid <= 1'b0;
      end

      // 4. Retired stores
      if (ret_st_cnt != 2'd0) begin
        for (int k = 0; k < 3; k++) begin
          if (2'(k) < ret_st_cnt) begin
            sq[SQ_BITS'(sq_commit_ptr + (SQ_BITS+1)'(k))].committed <= 1'b1;
          end
        end
        sq_commit_ptr <= sq_commit_ptr + (SQ_BITS+1)'(ret_st_cnt);
      end

      // 5. Free the load queue entries at the head (they need not have retired)
      for (int i = 0; i < LQ_SIZE; i++)
        if ((lq_rel0 && (lq_h0 == LQ_BITS'(i))) || (lq_rel1 && (lq_h1 == LQ_BITS'(i))) || (lq_rel2 && (lq_h2 == LQ_BITS'(i))))
          lq[i].valid <= 1'b0;
      lq_head <= lq_head + {(LQ_PB-2)'(0), lq_rel1, lq_rel0 && (!lq_rel1 || lq_rel2)};

      // 6. The store at the head of the queue leaves
      if (sq_drain_step) begin
        if (!sq_h_last) begin
          // The next part: the doubleword behind this one (device), or the first one that the L1D could not take: the next line, or the third doubleword
          logic [1:0]  nb;
          logic [19:0] hp;
          nb = (sq_h_is_mmio || sq_h_eol) ? (st_beat_q + 2'd1) : 2'd2;
          hp = sq[sq_h].page_cross ? sq[sq_h].pfn1 : sq[sq_h].addr_px[31:12];
          st_beat_q    <= nb;
          st_hi_addr_q <= (nb[0] && sq_h_w64) ? (sq_h_eol ? {hp, sq[sq_h].addr_px[11:5], 5'd0} : {sq[sq_h].addr[31:5], sq[sq_h].addr[4:2] + 3'd1, 2'b00})
                                              : {hp, sq[sq_h].addr_px[11:2], 2'b00};
          st_pg2_q     <= (sq[sq_h].addr_px[12] != sq[sq_h].addr[12]) && !(nb[0] && sq_h_w64 && !sq_h_eol);
        end else begin
          st_beat_q        <= 2'd0;
          st_pg2_q         <= 1'b0;
          sq[sq_h].valid   <= 1'b0;
          sq[sq_h].d_ok    <= 1'b0;
          sq[sq_h].d_raw   <= 1'b0;
          sq_head          <= sq_head + 1'b1;
          // A load between S0 and S1 still has to see it
          last_st_v        <= 1'b1;
        end
      end

      // 7. New entries, or back to the state behind the branch
      // (alloc_*_en are 0 in a flush)
      begin
        logic [LQ_BITS-1:0] lt_p0, lt_p1, lt_p2;
        logic [SQ_BITS-1:0] st_p0, st_p1, st_p2;
        lt_p0 = lq_tail[LQ_BITS-1:0];
        lt_p1 = lt_p0 + LQ_BITS'(1);
        lt_p2 = lt_p0 + LQ_BITS'(2);
        st_p0 = sq_tail[SQ_BITS-1:0];
        st_p1 = st_p0 + SQ_BITS'(1);
        st_p2 = st_p0 + SQ_BITS'(2);

        for (int s = 0; s < LQ_SIZE; s++) begin
          logic h0, h1, h2, w0, w1, w2;
          logic [1:0] sel;
          h0 = (lt_p0 == LQ_BITS'(s));
          h1 = (lt_p1 == LQ_BITS'(s));
          h2 = (lt_p2 == LQ_BITS'(s));
          w0 = alloc_ld_en[0] && h0;
          w1 = alloc_ld_en[1] && (alloc_ld_en[0] ? h1 : h0);
          w2 = alloc_ld_en[2] && ((alloc_ld_en[0] && alloc_ld_en[1]) ? h2 :
                                  (alloc_ld_en[0] || alloc_ld_en[1]) ? h1 : h0);
          if (w0 || w1 || w2) begin
            sel = w0 ? 2'd0 : w1 ? 2'd1 : 2'd2;
            lq[s].is_fp      <= (alloc_ld_op[sel] == UOP_LD_FP);
            lq[s].rob_idx    <= alloc_ld_rob[sel];
            lq[s].pc_hash    <= alloc_ld_pc_hash[sel];
            lq[s].wait_m     <= '1;
            lq[s].width      <= alloc_ld_w[sel];
            lq[s].cc         <= alloc_ld_cc[sel];
            lq[s].prd        <= alloc_ld_prd[sel];
            lq[s].prd_en     <= alloc_ld_prd_en[sel];
            lq[s].fprd       <= alloc_ld_fprd[sel];
            lq[s].fprd_en    <= alloc_ld_fprd_en[sel];
            lq[s].addr_ready <= 1'b0;
            lq[s].issued     <= 1'b0;
            lq[s].done       <= 1'b0;
            lq[s].miss_wait  <= 1'b0;
            lq_dw_q[s]       <= 1'b0;
            lq_rel_q[s]      <= 1'b0;
          end
        end

        for (int s = 0; s < SQ_SIZE; s++) begin
          logic h0, h1, h2, w0, w1, w2;
          logic [1:0] sel;
          h0 = (st_p0 == SQ_BITS'(s));
          h1 = (st_p1 == SQ_BITS'(s));
          h2 = (st_p2 == SQ_BITS'(s));
          w0 = alloc_st_en[0] && h0;
          w1 = alloc_st_en[1] && (alloc_st_en[0] ? h1 : h0);
          w2 = alloc_st_en[2] && ((alloc_st_en[0] && alloc_st_en[1]) ? h2 :
                                  (alloc_st_en[0] || alloc_st_en[1]) ? h1 : h0);
          if (w0 || w1 || w2) begin
            sel = w0 ? 2'd0 : w1 ? 2'd1 : 2'd2;
            sq[s].addr_ready <= 1'b0;
            sq[s].committed  <= 1'b0;
            sq[s].page_cross <= 1'b0;
            sq[s].rob_idx    <= alloc_st_rob[sel];
            sq[s].pc_hash    <= alloc_ld_pc_hash[sel];
            sq[s].width      <= alloc_st_w[sel];
            sq_smc_q[s]      <= 1'b0;
          end
        end

        if (flush) begin
          for (int i = 0; i < LQ_SIZE; i++) begin
            if (smc_full_flush || rob_fl(flush_rng, lq[i].rob_idx)) lq[i].valid <= 1'b0;
          end
          for (int i = 0; i < SQ_SIZE; i++) begin
            if (sq[i].valid && !sq[i].committed && rob_fl(flush_rng, sq[i].rob_idx)) sq[i].valid <= 1'b0;
            // (data for a store that has not come yet is flushed together with it: they are parts of one instruction)
            if (!sq[i].valid || (!sq[i].committed && rob_fl(flush_rng, sq[i].rob_idx))) begin
              sq[i].d_ok  <= 1'b0;
              sq[i].d_raw <= 1'b0;
            end
          end
          lq_tail <= smc_full_flush ? lq_head : ckpt_lq_tail;
          if (!smc_full_flush && lq_ckpt_d[LQ_PB-1]) lq_head <= ckpt_lq_tail;
          sq_tail <= smc_full_flush ? (sq_commit_ptr + (SQ_BITS+1)'(ret_st_cnt)) : ckpt_sq_tail;
        end else begin
          logic [1:0] n_ld, n_st;
          n_ld = {1'b0, alloc_ld_en[0]} + {1'b0, alloc_ld_en[1]} + {1'b0, alloc_ld_en[2]};
          n_st = {1'b0, alloc_st_en[0]} + {1'b0, alloc_st_en[1]} + {1'b0, alloc_st_en[2]};
          for (int s = 0; s < LQ_SIZE; s++) begin
            logic h0, h1, h2, w0, w1, w2;
            logic [1:0] sel;
            h0 = (lt_p0 == LQ_BITS'(s));
            h1 = (lt_p1 == LQ_BITS'(s));
            h2 = (lt_p2 == LQ_BITS'(s));
            w0 = alloc_ld_en[0] && h0;
            w1 = alloc_ld_en[1] && (alloc_ld_en[0] ? h1 : h0);
            w2 = alloc_ld_en[2] && ((alloc_ld_en[0] && alloc_ld_en[1]) ? h2 :
                                    (alloc_ld_en[0] || alloc_ld_en[1]) ? h1 : h0);
            if (w0 || w1 || w2) begin
              sel = w0 ? 2'd0 : w1 ? 2'd1 : 2'd2;
              lq[s].valid      <= 1'b1;
              lq[s].sq_older   <= ld_sq_older_c[sel];
              lq[s].dep_zero   <= ld_dep_zero_c[sel];
              lq[s].xpage_zero <= ld_xpage_zero_c[sel];
            end
          end
          for (int s = 0; s < SQ_SIZE; s++) begin
            logic h0, h1, h2, w0, w1, w2;
            h0 = (st_p0 == SQ_BITS'(s));
            h1 = (st_p1 == SQ_BITS'(s));
            h2 = (st_p2 == SQ_BITS'(s));
            w0 = alloc_st_en[0] && h0;
            w1 = alloc_st_en[1] && (alloc_st_en[0] ? h1 : h0);
            w2 = alloc_st_en[2] && ((alloc_st_en[0] && alloc_st_en[1]) ? h2 :
                                    (alloc_st_en[0] || alloc_st_en[1]) ? h1 : h0);
            if (w0 || w1 || w2) begin
              sq[s].valid <= 1'b1;
            end
          end
          lq_tail <= lq_tail + LQ_PB'(n_ld);
          sq_tail <= sq_tail + (SQ_BITS+1)'(n_st);
        end
      end
    end
  end

`ifdef SIMULATION
  logic chk_wr_q;
  always_ff @(posedge clk) begin
    chk_wr_q <= !rst && mmio_req && mmio_wr && !mmio_ack;
    if (!rst && chk_wr_q && !(mmio_req && mmio_wr)) $fatal(1, "lsu: a device write was interrupted before its answer");
  end
`endif

`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && s0_issue && !s0_hold && !mb_active && lq[pick_idx].is_mmio && !(lf_common && lf_ok_q[pick_idx]) && !sq_empty)
    $fatal(1, "lsu: a device read starts while a committed store waits");
`endif
endmodule
