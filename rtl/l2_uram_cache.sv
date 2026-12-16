// ============================================================================
// l2_uram_cache.sv — 1 MiB 4-Way Speculative Parallel-Tag/URAM L2 + Prefetcher
// - 3-Cycle L2 Read Hit (down from 5c!): fires all 4 URAM ways speculatively on
//   S_IDLE -> S_TAG_WAIT in parallel with l2_tags BRAM read (0 extra URAMs,
//   100% pure-FF URAM inputs & OREG outputs preserved -> 300+ MHz clean!).
// - Also cuts 2 cycles from every dirty L2 eviction (skips S_EVICT_RD0/RD1!).
// - 2-Stream Next-Line L2->DDR4 Prefetcher (fires strictly when L2 S_IDLE on
//   confirmed sequential +32B stride within same 4 KiB page).
// ============================================================================
module l2_uram_cache (
  input  logic         clk,
  input  logic         rst,

  // L1D port (higher priority)
  input  logic         d_req,
  input  logic         d_wr,
  input  logic [31:5]  d_addr,
  input  logic [255:0] d_wdata,
  output logic         d_ack,
  output logic [255:0] d_rdata,

  // L1I port
  input  logic         i_req,
  input  logic [31:5]  i_addr,
  output logic         i_ack,
  output logic [255:0] i_rdata,

  // External Backing Memory (DDR4 / System RAM) 256-bit Port
  output logic         mem_req,
  output logic         mem_wr,
  output logic [31:5]  mem_addr,
  output logic [255:0] mem_wdata,
  input  logic         mem_ack,
  input  logic [255:0] mem_rdata,

  // Performance Counters
  output logic [31:0]  cnt_l2_hits,
  output logic [31:0]  cnt_l2_misses
);
  localparam int SETS     = 8192;
  localparam int IDX_BITS = 13; // addr[17:5]
  localparam int TAG_BITS = 14; // addr[31:18]

  // 4 independent per-way 256 KiB URAM288 arrays -> 32 URAM288 total, cascade_height=1!
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w0 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w1 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w2 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w3 [0:SETS-1];

  // 4-Way Tag Array -> 16 RAMB36E2, cascade_height=1 + explicit OREG!
  (* ram_style = "block", cascade_height = 1 *) logic [63:0]  l2_tags [0:SETS-1];
  (* ram_style = "distributed" *)               logic [2:0]   l2_plru [0:SETS-1];

  typedef enum logic [3:0] {
    S_RESET_SCRUB,
    S_IDLE,
    S_TAG_WAIT,
    S_TAG_CMP,
    S_URAM_WR,
    S_URAM_RD2,
    S_EVICT_RD2,
    S_EVICT_WB,
    S_MEM_RD,
    S_INSTALL
  } state_t;
  state_t state;

  logic [IDX_BITS-1:0] scrub_cnt;
  logic                req_owner_d; // 1=L1D, 0=L1I
  logic                req_is_pf_q; // 1=background next-line prefetch (no L1 ack!)
  logic                req_wr_q;
  logic [31:5]         req_addr_q;
  logic [255:0]        req_wdata_q;
  logic [1:0]          sel_way_q;
  logic [TAG_BITS-1:0] evict_tag_q;
  logic [255:0]        evict_line_q;
  logic [255:0]        fill_line_q;
  logic [2:0]          cur_plru_q; // pre-fetched from l2_plru during S_TAG_WAIT -> 0 LUTRAM in S_TAG_CMP!

  // 2-Stream Next-Line L2->DDR4 Prefetcher state
  logic                pf_pend_v;
  logic [31:5]         pf_pend_addr;
  logic [31:5]         pf_last0_q, pf_last1_q;

  // Tag BRAM with 2-stage output register (absorbs into RAMB36E2 OREG!)
  logic [63:0]         tag_rd_r1, tag_rd_r2;
  logic                tag_we;
  logic [IDX_BITS-1:0] tag_widx;
  logic [63:0]         tag_wdata;
  wire  [IDX_BITS-1:0] idle_idx = d_req ? d_addr[17:5] :
                                  i_req ? i_addr[17:5] : pf_pend_addr[17:5];
  wire  [IDX_BITS-1:0] tag_ridx = (state == S_IDLE) ? idle_idx : req_addr_q[17:5];

  always_ff @(posedge clk) begin
    if (tag_we) l2_tags[tag_widx] <= tag_wdata;
    tag_rd_r1 <= l2_tags[tag_ridx];
    tag_rd_r2 <= tag_rd_r1;
  end

  // Per-way dedicated FF-driven URAM control registers (ZERO comb mux on URAM inputs!)
  (* max_fanout = 8 *)  logic [3:0]          uram_en_q;
  (* max_fanout = 8 *)  logic [3:0]          uram_we_q;
  (* max_fanout = 8 *)  logic [IDX_BITS-1:0] uram_addr_w0_q, uram_addr_w1_q;
  (* max_fanout = 8 *)  logic [IDX_BITS-1:0] uram_addr_w2_q, uram_addr_w3_q;
  (* max_fanout = 32 *) logic [255:0]        uram_wdata_q;

  logic [255:0] dout_w0_r1, dout_w1_r1, dout_w2_r1, dout_w3_r1;
  logic [255:0] dout_w0_r2, dout_w1_r2, dout_w2_r2, dout_w3_r2;

  always_ff @(posedge clk) begin
    if (uram_en_q[0]) begin
      if (uram_we_q[0]) l2_data_w0[uram_addr_w0_q] <= uram_wdata_q;
      else              dout_w0_r1                 <= l2_data_w0[uram_addr_w0_q];
    end
    if (uram_en_q[1]) begin
      if (uram_we_q[1]) l2_data_w1[uram_addr_w1_q] <= uram_wdata_q;
      else              dout_w1_r1                 <= l2_data_w1[uram_addr_w1_q];
    end
    if (uram_en_q[2]) begin
      if (uram_we_q[2]) l2_data_w2[uram_addr_w2_q] <= uram_wdata_q;
      else              dout_w2_r1                 <= l2_data_w2[uram_addr_w2_q];
    end
    if (uram_en_q[3]) begin
      if (uram_we_q[3]) l2_data_w3[uram_addr_w3_q] <= uram_wdata_q;
      else              dout_w3_r1                 <= l2_data_w3[uram_addr_w3_q];
    end
    dout_w0_r2 <= dout_w0_r1;
    dout_w1_r2 <= dout_w1_r1;
    dout_w2_r2 <= dout_w2_r1;
    dout_w3_r2 <= dout_w3_r1;
  end

  logic [255:0] uram_dout_sel;
  always_comb begin
    case (sel_way_q)
      2'd0:    uram_dout_sel = dout_w0_r2;
      2'd1:    uram_dout_sel = dout_w1_r2;
      2'd2:    uram_dout_sel = dout_w2_r2;
      default: uram_dout_sel = dout_w3_r2;
    endcase
  end

  // Unpack 4 ways from registered tag_rd_r2 & pre-registered cur_plru_q (pure FFs!)
  logic [3:0]          w_val, w_dir, w_hit;
  logic [TAG_BITS-1:0] w_tag [0:3];
  logic                any_hit;
  logic [1:0]          hit_way, victim_way;

  always_comb begin
    for (int w = 0; w < 4; w++) begin
      w_tag[w] = tag_rd_r2[w*16 +: TAG_BITS];
      w_dir[w] = tag_rd_r2[w*16 + 14];
      w_val[w] = tag_rd_r2[w*16 + 15];
      w_hit[w] = w_val[w] && (w_tag[w] == req_addr_q[31:18]);
    end
    any_hit  = |w_hit;
    hit_way  = w_hit[0] ? 2'd0 : w_hit[1] ? 2'd1 : w_hit[2] ? 2'd2 : 2'd3;
    if (!w_val[0])      victim_way = 2'd0;
    else if (!w_val[1]) victim_way = 2'd1;
    else if (!w_val[2]) victim_way = 2'd2;
    else if (!w_val[3]) victim_way = 2'd3;
    else                victim_way = cur_plru_q[0] ? {1'b1, cur_plru_q[2]} : {1'b0, cur_plru_q[1]};
  end

  function automatic logic [2:0] next_plru(input logic [2:0] old_p, input logic [1:0] used_w);
    logic [2:0] n;
    n = old_p;
    n[0] = ~used_w[1];
    if (!used_w[1]) n[1] = ~used_w[0];
    else            n[2] = ~used_w[0];
    return n;
  endfunction

  // Flop-driven Tag BRAM write control
  always_comb begin
    tag_we    = 1'b0;
    tag_widx  = req_addr_q[17:5];
    tag_wdata = tag_rd_r2;
    case (state)
      S_RESET_SCRUB: begin
        tag_we    = 1'b1;
        tag_widx  = scrub_cnt;
        tag_wdata = 64'd0;
      end
      S_URAM_WR: begin
        tag_we    = 1'b1;
        tag_wdata[sel_way_q*16 + 14] = 1'b1; // mark dirty
      end
      S_INSTALL: begin
        tag_we    = 1'b1;
        tag_wdata[sel_way_q*16 +: 16] = {1'b1, req_wr_q, req_addr_q[31:18]};
      end
      default: ;
    endcase
  end

  assign mem_req   = (state == S_EVICT_WB) || (state == S_MEM_RD);
  assign mem_wr    = (state == S_EVICT_WB);
  assign mem_addr  = (state == S_EVICT_WB) ? {evict_tag_q, req_addr_q[17:5]} : req_addr_q;
  assign mem_wdata = evict_line_q;

  assign d_rdata   = (state == S_URAM_RD2) ? uram_dout_sel : fill_line_q;
  assign i_rdata   = (state == S_URAM_RD2) ? uram_dout_sel : fill_line_q;

  always_comb begin
    d_ack = 1'b0;
    i_ack = 1'b0;
    if (!req_is_pf_q && ((state == S_URAM_WR) || (state == S_URAM_RD2) || (state == S_INSTALL))) begin
      d_ack =  req_owner_d;
      i_ack = !req_owner_d;
    end
  end

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < SETS; i++) begin
      l2_tags[i] = 64'd0;
      l2_plru[i] = 3'd0;
    end
  end
`endif

  always_ff @(posedge clk) begin
    if (rst) begin
`ifdef SIMULATION
      state         <= S_IDLE;
`else
      state         <= S_RESET_SCRUB;
`endif
      scrub_cnt      <= '0;
      req_is_pf_q    <= 1'b0;
      pf_pend_v      <= 1'b0;
      pf_pend_addr   <= '0;
      pf_last0_q     <= '0;
      pf_last1_q     <= '0;
      uram_en_q      <= 4'b0;
      uram_we_q      <= 4'b0;
      uram_addr_w0_q <= '0;
      uram_addr_w1_q <= '0;
      uram_addr_w2_q <= '0;
      uram_addr_w3_q <= '0;
      uram_wdata_q   <= '0;
      cnt_l2_hits    <= 32'd0;
      cnt_l2_misses  <= 32'd0;
    end else begin
      // Default: deassert 1-cycle URAM pulse; unconditional 1-LUT uram_wdata_q mux (zero CE fanout!)
      uram_en_q    <= 4'b0;
      uram_we_q    <= 4'b0;
      uram_wdata_q <= (state == S_MEM_RD) ? mem_rdata : req_wdata_q;

      case (state)
        S_RESET_SCRUB: begin
          l2_plru[scrub_cnt] <= 3'd0;
          if (scrub_cnt == IDX_BITS'(SETS - 1)) state <= S_IDLE;
          else scrub_cnt <= scrub_cnt + 1'b1;
        end

        S_IDLE: begin
          if (d_req) begin
            req_owner_d    <= 1'b1;
            req_is_pf_q    <= 1'b0;
            req_wr_q       <= d_wr;
            req_addr_q     <= d_addr;
            req_wdata_q    <= d_wdata;
            // Speculatively fire all 4 URAM ways in parallel with l2_tags read!
            uram_en_q      <= 4'b1111;
            uram_we_q      <= 4'b0000;
            uram_addr_w0_q <= d_addr[17:5];
            uram_addr_w1_q <= d_addr[17:5];
            uram_addr_w2_q <= d_addr[17:5];
            uram_addr_w3_q <= d_addr[17:5];
            state          <= S_TAG_WAIT;
          end else if (i_req) begin
            req_owner_d    <= 1'b0;
            req_is_pf_q    <= 1'b0;
            req_wr_q       <= 1'b0;
            req_addr_q     <= i_addr;
            uram_en_q      <= 4'b1111;
            uram_we_q      <= 4'b0000;
            uram_addr_w0_q <= i_addr[17:5];
            uram_addr_w1_q <= i_addr[17:5];
            uram_addr_w2_q <= i_addr[17:5];
            uram_addr_w3_q <= i_addr[17:5];
            state          <= S_TAG_WAIT;
          end else if (pf_pend_v) begin
            req_owner_d    <= 1'b0;
            req_is_pf_q    <= 1'b1;
            req_wr_q       <= 1'b0;
            req_addr_q     <= pf_pend_addr;
            pf_pend_v      <= 1'b0;
            uram_en_q      <= 4'b1111;
            uram_we_q      <= 4'b0000;
            uram_addr_w0_q <= pf_pend_addr[17:5];
            uram_addr_w1_q <= pf_pend_addr[17:5];
            uram_addr_w2_q <= pf_pend_addr[17:5];
            uram_addr_w3_q <= pf_pend_addr[17:5];
            state          <= S_TAG_WAIT;
          end
        end

        S_TAG_WAIT: begin
          cur_plru_q <= l2_plru[req_addr_q[17:5]];
          state      <= S_TAG_CMP;
        end

        S_TAG_CMP: begin
          uram_addr_w0_q <= req_addr_q[17:5];
          uram_addr_w1_q <= req_addr_q[17:5];
          uram_addr_w2_q <= req_addr_q[17:5];
          uram_addr_w3_q <= req_addr_q[17:5];
          if (any_hit) begin
            if (req_is_pf_q) begin
              // Prefetch target already resident in L2 -> done immediately!
              state <= S_IDLE;
            end else begin
              cnt_l2_hits               <= cnt_l2_hits + 32'd1;
              l2_plru[req_addr_q[17:5]] <= next_plru(cur_plru_q, hit_way);
              sel_way_q                 <= hit_way;
              if (req_wr_q) begin
                uram_en_q <= (4'b0001 << hit_way);
                uram_we_q <= (4'b0001 << hit_way);
                state     <= S_URAM_WR;
              end else begin
                // All 4 URAM ways already read in parallel -> OREG dout_w*_r2 ready next cycle!
                state     <= S_URAM_RD2;
              end
            end
          end else begin
            if (!req_is_pf_q) begin
              cnt_l2_misses <= cnt_l2_misses + 32'd1;
              if (!req_wr_q) begin
                if (((req_addr_q == (pf_last0_q + 27'd1)) || (req_addr_q == (pf_last1_q + 27'd1))) &&
                    (req_addr_q[11:5] != 7'h7F)) begin
                  pf_pend_v    <= 1'b1;
                  pf_pend_addr <= req_addr_q + 27'd1;
                end
                pf_last1_q <= pf_last0_q;
                pf_last0_q <= req_addr_q;
              end
            end
            sel_way_q   <= victim_way;
            evict_tag_q <= w_tag[victim_way];
            if (w_val[victim_way] && w_dir[victim_way]) begin
              // Dirty victim already read into dout_w*_r1 -> OREG dout_w*_r2 ready next cycle!
              state <= S_EVICT_RD2;
            end else if (req_wr_q) begin
              uram_en_q <= (4'b0001 << victim_way);
              uram_we_q <= (4'b0001 << victim_way);
              state     <= S_INSTALL;
            end else begin
              state <= S_MEM_RD;
            end
          end
        end

        S_URAM_WR:  state <= S_IDLE;
        S_URAM_RD2: state <= S_IDLE;

        S_EVICT_RD2: begin
          evict_line_q <= uram_dout_sel;
          state        <= S_EVICT_WB;
        end

        S_EVICT_WB: begin
          if (mem_ack) begin
            if (req_wr_q) begin
              uram_en_q      <= (4'b0001 << sel_way_q);
              uram_we_q      <= (4'b0001 << sel_way_q);
              uram_addr_w0_q <= req_addr_q[17:5];
              uram_addr_w1_q <= req_addr_q[17:5];
              uram_addr_w2_q <= req_addr_q[17:5];
              uram_addr_w3_q <= req_addr_q[17:5];
              state          <= S_INSTALL;
            end else begin
              state <= S_MEM_RD;
            end
          end
        end

        S_MEM_RD: begin
          if (mem_ack) begin
            fill_line_q    <= mem_rdata;
            uram_en_q      <= (4'b0001 << sel_way_q);
            uram_we_q      <= (4'b0001 << sel_way_q);
            uram_addr_w0_q <= req_addr_q[17:5];
            uram_addr_w1_q <= req_addr_q[17:5];
            uram_addr_w2_q <= req_addr_q[17:5];
            uram_addr_w3_q <= req_addr_q[17:5];
            state          <= S_INSTALL;
          end
        end

        S_INSTALL: begin
          l2_plru[req_addr_q[17:5]] <= next_plru(cur_plru_q, sel_way_q);
          state <= S_IDLE;
        end

        default: state <= S_IDLE;
      endcase
    end
  end

endmodule
