// ============================================================================
// ucode_seq.sv — D2a Hardware Microcode Sequencer for Complex x86 Instructions
// Runs in parallel with u_dec0 & rep_st_q inside fetch_decode.sv (0 extra LUTs
// on the Wall-2 D1 predecode or uop_cache fast paths!).
//
// Supported instructions (16-bit & 32-bit operand/address/stack modes, all segs):
//   - 60       : PUSHA / PUSHAD              (3 beats, 9 uops)
//   - 61       : POPA  / POPAD               (2 beats op32 / 4 beats op16)
//   - C8       : ENTER alloc16, nest8        (1 beat nest=0; 2+nest beats nest>0)
//   - A6 / A7  : CMPSB / CMPSW / CMPSD       (single & REPE/REPNE streaming loop)
//   - AC / AD  : LODSB / LODSW / LODSD       (single & REP streaming loop)
//   - AE / AF  : SCASB / SCASW / SCASD       (single & REPE/REPNE streaming loop)
//   - 6C / 6D  : INSB  / INSW  / INSD        (single; REP by blocks in the system unit or as a streaming loop)
//   - 6E / 6F  : OUTSB / OUTSW / OUTSD       (the same)
// ============================================================================
module ucode_seq (
  input  logic                  valid,
  input  logic [31:0]           pc,
  input  logic [31:0]           next_pc,
  input  logic                  cs_d_mode,
  input  logic                  ss_b_mode,
  input  logic                  df_flag,
  input  logic                  rio_blk,    // REP INS / OUTS by blocks: DF = 0, no single step, not sent back to do one element at a time
  input  logic                  pfx_66,
  input  logic                  pfx_67,
  input  logic                  pfx_rep,    // F3 (REP / REPE)
  input  logic                  pfx_f2,     // F2 (REPNE)
  input  logic [2:0]            seg_ovr,    // 0..5 = ES..GS, 7 = none
  input  logic                  is_0f,
  input  logic [7:0]            op,
  input  logic [31:0]           imm,
  input  logic [2:0]            st,         // current beat state from fetch_decode
  input  logic [4:0]            cnt,        // loop counter (for ENTER nest > 1)
  output logic                  uc_active,  // 1 -> overrides u_dec0 in D2a
  output x86_k62_pkg::dec_uop_t uc_u [0:3],
  output logic [2:0]            uc_n,
  output logic [2:0]            uc_next_st,
  output logic [4:0]            uc_next_cnt,
  output logic                  uc_done     // 1 -> final beat of finite insn (advance D2a)
);
  import x86_k62_pkg::*;

  wire op32       = cs_d_mode ^ pfx_66;
  wire addr32     = cs_d_mode ^ pfx_67;
  wire width_t op_w   = op32 ? W32 : W16;
  wire width_t str_w  = !op[0] ? W8 : op_w;
  wire width_t addr_w = addr32 ? W32 : W16;
  wire width_t sp_w   = ss_b_mode ? W32 : W16;
  wire         a16    = !addr32;
  wire         sp_a16 = !ss_b_mode;
  wire [2:0]   sseg   = (seg_ovr != 3'd7) ? seg_ovr : SEG_DS;
  wire         has_rep = pfx_rep || pfx_f2;
  wire [31:0]  op_sz  = op32 ? 32'd4 : 32'd2;
  wire [31:0]  step   = (str_w == W8)  ? (df_flag ? -32'd1 : 32'd1) :
                        (str_w == W16) ? (df_flag ? -32'd2 : 32'd2) :
                                         (df_flag ? -32'd4 : 32'd4);
  wire [4:0]   enter_nest  = imm[20:16];
  wire [31:0]  enter_alloc = {16'd0, imm[15:0]};

  assign uc_active = valid && !is_0f && (
    op inside {8'h60, 8'h61, 8'hC8,
               8'hA6, 8'hA7, 8'hAC, 8'hAD, 8'hAE, 8'hAF,
               8'h6C, 8'h6D, 8'h6E, 8'h6F}
  );

  function automatic dec_uop_t mk_u(input uop_op_t uop_i, input fu_t fu_i);
    dec_uop_t x;
    x         = '0;
    x.valid   = 1'b1;
    x.op      = uop_i;
    x.fu      = fu_i;
    x.width   = W32;
    x.rs1     = REG_NONE;
    x.rs2     = REG_NONE;
    x.rd      = REG_NONE;
    x.pc      = pc;
    x.next_pc = next_pc;
    x.seg_id  = SEG_FLAT;
    x.addr16  = 1'b0;
    return x;
  endfunction

  function automatic dec_uop_t mk_st_ss(input logic [3:0] data_r, input logic [31:0] disp_i);
    dec_uop_t x;
    x          = mk_u(UOP_ST, FU_ST);
    x.width    = op_w;
    x.has_base = 1'b1;
    x.rs1      = REG_ESP;
    x.rs2      = data_r;
    x.imm      = disp_i;
    x.seg_id   = SEG_SS;
    x.addr16   = sp_a16;
    return x;
  endfunction

  // [SS:base + disp] must be writable; nothing is written (cc = 15)
  function automatic dec_uop_t mk_probe_ss(input logic [3:0] base_r, input logic [31:0] disp_i);
    dec_uop_t x;
    x     = mk_st_ss(REG_NONE, disp_i);
    x.rs1 = base_r;
    x.cc  = 4'd15;
    return x;
  endfunction

  function automatic dec_uop_t mk_ld_ss(input logic [3:0] dst_r, input logic [3:0] base_r, input logic [31:0] disp_i);
    dec_uop_t x;
    x          = mk_u(UOP_LD, FU_LD);
    x.width    = op_w;
    x.has_base = 1'b1;
    x.rs1      = base_r;
    x.rd       = dst_r;
    x.imm      = disp_i;
    x.seg_id   = SEG_SS;
    x.addr16   = sp_a16;
    return x;
  endfunction

  function automatic dec_uop_t mk_merge16(input logic [3:0] dst_r, input logic [3:0] src_r);
    dec_uop_t x;
    x       = mk_u(UOP_MERGE_WORD, FU_ALU);
    x.width = W16;
    x.rs1   = dst_r;
    x.rs2   = src_r;
    x.rd    = dst_r;
    return x;
  endfunction

  function automatic dec_uop_t mk_jcx_exit();
    dec_uop_t x;
    x             = mk_u(UOP_JCC, FU_BR);
    x.width       = addr_w;
    x.has_base    = 1'b1;
    x.rs1         = REG_ECX;
    x.cc          = 4'd0; // internal: exit when rCX == 0
    x.imm         = next_pc;
    x.is_branch   = 1'b1;
    x.pred_target = next_pc;
    return x;
  endfunction

  function automatic dec_uop_t mk_zf_exit(input logic is_repe);
    dec_uop_t x;
    x             = mk_u(UOP_JCC, FU_BR);
    x.width       = W32;
    x.has_base    = 1'b1;
    x.rs1         = REG_NONE;
    x.reads_flags = 1'b1;
    x.cc          = is_repe ? 4'd5 : 4'd4; // internal: 5=!ZF (REPE exit), 4=ZF (REPNE exit)
    x.imm         = next_pc;
    x.next_pc     = pc;
    x.is_branch   = 1'b1;
    x.pred_target = next_pc;
    x.is_last_uop = 1'b1;
    return x;
  endfunction

  always_comb begin
    for (int k = 0; k < 4; k++) uc_u[k] = '0;
    uc_n        = 3'd0;
    uc_next_st  = 3'd0;
    uc_next_cnt = 5'd0;
    uc_done     = 1'b1;

    if (uc_active && has_rep && rio_blk && (op[7:2] == 6'h1B)) begin
      // ------------------------------------------------------------------
      // REP 6C..6F by blocks: the system unit moves the elements up to the end of the page (at most rCX) and answers with their number. What it
      // does not do itself (faults, an element across two pages, video memory) comes back with rio_blk = 0 and takes the loops further down.
      // The elements of REP INS do not go through the store queue and there is no flush behind the block: a load further down that ran before it would keep old
      // data. None can: the exit is never predicted (mk_jcx_exit), and its count comes from the block, so nothing behind the instruction is fetched earlier.
      // ------------------------------------------------------------------
      if (st == 3'd0) begin
        uc_u[0]         = mk_jcx_exit();

        uc_u[1]         = mk_u(UOP_IN, FU_SYS);
        uc_u[1].cc      = {1'b1, !op[1], str_w}; uc_u[1].rs1 = op[1] ? REG_ESI : REG_EDI; uc_u[1].rs2 = REG_EDX;
        uc_u[1].rd      = REG_T0; uc_u[1].seg_id = op[1] ? sseg : SEG_ES; uc_u[1].addr16 = a16;
        uc_u[1].next_pc = pc;                                  // (the way back leads here)

        uc_n       = 3'd2;
        uc_next_st = 3'd1;
        uc_done    = 1'b0;
      end else begin
        uc_u[0]         = mk_u(UOP_SHL, FU_ALU);               // bytes
        uc_u[0].rs1     = REG_T0; uc_u[0].rd = REG_T1; uc_u[0].use_imm = 1'b1; uc_u[0].imm = {30'd0, str_w};

        uc_u[1]         = mk_u(UOP_ADD, FU_ALU);
        uc_u[1].width   = addr_w; uc_u[1].rs1 = op[1] ? REG_ESI : REG_EDI; uc_u[1].rs2 = REG_T1; uc_u[1].rd = op[1] ? REG_ESI : REG_EDI;

        uc_u[2]             = mk_u(UOP_SUB, FU_ALU);
        uc_u[2].width       = addr_w; uc_u[2].rs1 = REG_ECX; uc_u[2].rs2 = REG_T0; uc_u[2].rd = REG_ECX;
        uc_u[2].next_pc     = pc;
        uc_u[2].is_last_uop = 1'b1;

        uc_n       = 3'd3;
        uc_next_st = 3'd0;
        uc_done    = 1'b0;
      end
    end else if (uc_active) begin
      case (op)
        // ------------------------------------------------------------------
        // 60: PUSHA / PUSHAD — store EAX,ECX,EDX,EBX,orig_ESP,EBP,ESI,EDI; ESP -= 8*op_sz
        // ------------------------------------------------------------------
        8'h60: begin
          case (st)
            3'd0: begin
              uc_u[0]    = mk_st_ss(REG_EAX, -op_sz);
              uc_u[1]    = mk_st_ss(REG_ECX, -(op_sz << 1));
              uc_u[2]    = mk_st_ss(REG_EDX, -(op_sz + (op_sz << 1)));
              uc_u[3]    = mk_st_ss(REG_EBX, -(op_sz << 2));
              uc_n       = 3'd4;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end
            3'd1: begin
              uc_u[0]    = mk_st_ss(REG_ESP, -((op_sz << 2) + op_sz));
              uc_u[1]    = mk_st_ss(REG_EBP, -((op_sz << 2) + (op_sz << 1)));
              uc_u[2]    = mk_st_ss(REG_ESI, -((op_sz << 3) - op_sz));
              uc_u[3]    = mk_st_ss(REG_EDI, -(op_sz << 3));
              uc_n       = 3'd4;
              uc_next_st = 3'd2;
              uc_done    = 1'b0;
            end
            default: begin
              uc_u[0]             = mk_u(UOP_SUB, FU_ALU);
              uc_u[0].width       = sp_w;
              uc_u[0].rs1         = REG_ESP;
              uc_u[0].rd          = REG_ESP;
              uc_u[0].use_imm     = 1'b1;
              uc_u[0].imm         = op_sz << 3;
              uc_u[0].is_last_uop = 1'b1;
              uc_n                = 3'd1;
              uc_next_st          = 3'd0;
              uc_done             = 1'b1;
            end
          endcase
        end

        // ------------------------------------------------------------------
        // 61: POPA / POPAD — pop EDI,ESI,EBP,(skip ESP),EBX,EDX,ECX,EAX; ESP += 8*op_sz
        // ------------------------------------------------------------------
        8'h61: begin
          if (op32) begin
            if (st == 3'd0) begin
              uc_u[0]    = mk_ld_ss(REG_EDI, REG_ESP, 32'd0);
              uc_u[1]    = mk_ld_ss(REG_ESI, REG_ESP, 32'd4);
              uc_u[2]    = mk_ld_ss(REG_EBP, REG_ESP, 32'd8);
              uc_u[3]    = mk_ld_ss(REG_EBX, REG_ESP, 32'd16);
              uc_n       = 3'd4;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]             = mk_ld_ss(REG_EDX, REG_ESP, 32'd20);
              uc_u[1]             = mk_ld_ss(REG_ECX, REG_ESP, 32'd24);
              uc_u[2]             = mk_ld_ss(REG_EAX, REG_ESP, 32'd28);
              uc_u[3]             = mk_u(UOP_ADD, FU_ALU);
              uc_u[3].width       = sp_w;
              uc_u[3].rs1         = REG_ESP;
              uc_u[3].rd          = REG_ESP;
              uc_u[3].use_imm     = 1'b1;
              uc_u[3].imm         = 32'd32;
              uc_u[3].is_last_uop = 1'b1;
              uc_n                = 3'd4;
              uc_next_st          = 3'd0;
              uc_done             = 1'b1;
            end
          end else begin
            // op16 POPA: must preserve upper 16 bits of all 7 popped registers!
            case (st)
              3'd0: begin
                uc_u[0]    = mk_ld_ss(REG_T0, REG_ESP, 32'd0);
                uc_u[1]    = mk_merge16(REG_EDI, REG_T0);
                uc_u[2]    = mk_ld_ss(REG_T1, REG_ESP, 32'd2);
                uc_u[3]    = mk_merge16(REG_ESI, REG_T1);
                uc_n       = 3'd4;
                uc_next_st = 3'd1;
                uc_done    = 1'b0;
              end
              3'd1: begin
                uc_u[0]    = mk_ld_ss(REG_T0, REG_ESP, 32'd4);
                uc_u[1]    = mk_merge16(REG_EBP, REG_T0);
                uc_u[2]    = mk_ld_ss(REG_T1, REG_ESP, 32'd8);
                uc_u[3]    = mk_merge16(REG_EBX, REG_T1);
                uc_n       = 3'd4;
                uc_next_st = 3'd2;
                uc_done    = 1'b0;
              end
              3'd2: begin
                uc_u[0]    = mk_ld_ss(REG_T0, REG_ESP, 32'd10);
                uc_u[1]    = mk_merge16(REG_EDX, REG_T0);
                uc_u[2]    = mk_ld_ss(REG_T1, REG_ESP, 32'd12);
                uc_u[3]    = mk_merge16(REG_ECX, REG_T1);
                uc_n       = 3'd4;
                uc_next_st = 3'd3;
                uc_done    = 1'b0;
              end
              default: begin
                uc_u[0]             = mk_ld_ss(REG_T0, REG_ESP, 32'd14);
                uc_u[1]             = mk_merge16(REG_EAX, REG_T0);
                uc_u[2]             = mk_u(UOP_ADD, FU_ALU);
                uc_u[2].width       = sp_w;
                uc_u[2].rs1         = REG_ESP;
                uc_u[2].rd          = REG_ESP;
                uc_u[2].use_imm     = 1'b1;
                uc_u[2].imm         = 32'd16;
                uc_u[2].is_last_uop = 1'b1;
                uc_n                = 3'd3;
                uc_next_st          = 3'd0;
                uc_done             = 1'b1;
              end
            endcase
          end
        end

        // ------------------------------------------------------------------
        // C8: ENTER alloc16, nest8 (nest = imm[20:16], alloc = imm[15:0])
        // At the end the new top of the stack must be writable, else #SS / #PF and nothing has happened.
        // ------------------------------------------------------------------
        8'hC8: begin
          if ((st == 3'd3) && (enter_nest <= 5'd1)) begin
            // The last beat of ENTER imm16, 0 and ENTER imm16, 1: rSP -= alloc
            uc_u[0]             = mk_u(UOP_SUB, FU_ALU);
            uc_u[0].width       = sp_w; uc_u[0].rs1 = REG_ESP; uc_u[0].rd = REG_ESP;
            uc_u[0].use_imm     = 1'b1; uc_u[0].imm = enter_alloc;
            uc_u[1]             = mk_probe_ss(REG_ESP, 32'd0);
            uc_u[1].is_last_uop = 1'b1;
            uc_n                = 3'd2;
            uc_next_st          = 3'd0;
            uc_next_cnt         = 5'd0;
            uc_done             = 1'b1;
          end else if (enter_nest == 5'd0) begin
            // ENTER imm16, 0: push EBP/BP, EBP/BP = rSP
            uc_u[0]         = mk_u(UOP_SUB, FU_ALU);
            uc_u[0].width   = sp_w; uc_u[0].rs1 = REG_ESP; uc_u[0].rd = REG_ESP;
            uc_u[0].use_imm = 1'b1; uc_u[0].imm = op_sz;

            uc_u[1] = mk_st_ss(REG_EBP, 32'd0);

            if (!op32) begin
              uc_u[2] = mk_merge16(REG_EBP, REG_ESP);
            end else if (!ss_b_mode) begin
              uc_u[2] = mk_u(UOP_MOVZX, FU_ALU);
              uc_u[2].width = W16; uc_u[2].rs2 = REG_ESP; uc_u[2].rd = REG_EBP;
            end else begin
              uc_u[2] = mk_u(UOP_MOV, FU_ALU);
              uc_u[2].width = W32; uc_u[2].rs2 = REG_ESP; uc_u[2].rd = REG_EBP;
            end

            uc_n       = 3'd3;
            uc_next_st = 3'd3;
            uc_done    = 1'b0;
          end else if (enter_nest >= 5'd2) begin
            // Route ENTER nest>=2 through sys_unit so a cross-page push cannot deadlock a younger display load via sq_xpage!
            // The check comes first here: the new top is rSP - alloc - (nest + 1) * operand size, and -(nest + 1) = ~nest.
            uc_u[0]             = mk_u(UOP_SUB, FU_ALU);
            uc_u[0].rs1         = REG_ESP; uc_u[0].rd = REG_T0; uc_u[0].use_imm = 1'b1; uc_u[0].imm = enter_alloc;
            uc_u[1]             = mk_probe_ss(REG_T0, op32 ? {25'h1FFFFFF, ~enter_nest, 2'b00} : {26'h3FFFFFF, ~enter_nest, 1'b0});
            uc_u[2]             = mk_u(UOP_SYS_OP, FU_SYS);
            uc_u[2].width       = op32 ? W32 : W16;
            uc_u[2].imm         = {enter_alloc[15:0], 2'b00, op32, 2'b00, enter_nest[4:0], SYS_ENTER};
            uc_u[2].is_last_uop = 1'b1;
            uc_n                = 3'd3;
            uc_next_st          = 3'd0;
            uc_next_cnt         = 5'd0;
            uc_done             = 1'b1;
          end else begin
            // ENTER imm16, 1 (stores only, zero loads -> cannot deadlock!)
            case (st)
              3'd0: begin
                // Push EBP/BP; save FrameTemp = rSP into T1
                uc_u[0]         = mk_u(UOP_SUB, FU_ALU);
                uc_u[0].width   = sp_w; uc_u[0].rs1 = REG_ESP; uc_u[0].rd = REG_ESP;
                uc_u[0].use_imm = 1'b1; uc_u[0].imm = op_sz;

                uc_u[1] = mk_st_ss(REG_EBP, 32'd0);

                if (!ss_b_mode) begin
                  uc_u[2] = mk_u(UOP_MOVZX, FU_ALU);
                  uc_u[2].width = W16; uc_u[2].rs2 = REG_ESP; uc_u[2].rd = REG_T1;
                end else begin
                  uc_u[2] = mk_u(UOP_MOV, FU_ALU);
                  uc_u[2].width = W32; uc_u[2].rs2 = REG_ESP; uc_u[2].rd = REG_T1;
                end
                uc_n        = 3'd3;
                uc_next_st  = 3'd2;
                uc_next_cnt = 5'd0;
                uc_done     = 1'b0;
              end
              default: begin
                // Push FrameTemp (T1); EBP/BP = FrameTemp
                uc_u[0]         = mk_u(UOP_SUB, FU_ALU);
                uc_u[0].width   = sp_w; uc_u[0].rs1 = REG_ESP; uc_u[0].rd = REG_ESP;
                uc_u[0].use_imm = 1'b1; uc_u[0].imm = op_sz;

                uc_u[1] = mk_st_ss(REG_T1, 32'd0);

                if (!op32) begin
                  uc_u[2] = mk_merge16(REG_EBP, REG_T1);
                end else begin
                  uc_u[2] = mk_u(UOP_MOV, FU_ALU);
                  uc_u[2].width = W32; uc_u[2].rs2 = REG_T1; uc_u[2].rd = REG_EBP;
                end

                uc_n        = 3'd3;
                uc_next_st  = 3'd3;
                uc_next_cnt = 5'd0;
                uc_done     = 1'b0;
              end
            endcase
          end
        end

        // ------------------------------------------------------------------
        // A6 / A7: CMPSB / CMPSW / CMPSD (single & REPE/REPNE)
        // ------------------------------------------------------------------
        8'hA6, 8'hA7: begin
          if (!has_rep) begin
            if (st == 3'd0) begin
              uc_u[0]          = mk_u(UOP_LD, FU_LD);
              uc_u[0].width    = str_w; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_ESI;
              uc_u[0].rd       = REG_T0; uc_u[0].seg_id = sseg; uc_u[0].addr16 = a16;

              uc_u[1]          = mk_u(UOP_LD, FU_LD);
              uc_u[1].width    = str_w; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_EDI;
              uc_u[1].rd       = REG_T1; uc_u[1].seg_id = SEG_ES; uc_u[1].addr16 = a16;

              uc_u[2]              = mk_u(UOP_CMP, FU_ALU);
              uc_u[2].width        = str_w; uc_u[2].rs1 = REG_T0; uc_u[2].rs2 = REG_T1;
              uc_u[2].writes_flags = 1'b1; uc_u[2].writes_cf = 1'b1;

              uc_u[3]          = mk_u(UOP_ADD, FU_ALU);
              uc_u[3].width    = addr_w; uc_u[3].rs1 = REG_ESI; uc_u[3].rd = REG_ESI;
              uc_u[3].use_imm  = 1'b1; uc_u[3].imm = step;

              uc_n       = 3'd4;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]             = mk_u(UOP_ADD, FU_ALU);
              uc_u[0].width       = addr_w; uc_u[0].rs1 = REG_EDI; uc_u[0].rd = REG_EDI;
              uc_u[0].use_imm     = 1'b1; uc_u[0].imm = step;
              uc_u[0].is_last_uop = 1'b1;
              uc_n                = 3'd1;
              uc_next_st          = 3'd0;
              uc_done             = 1'b1;
            end
          end else begin
            // REPE (F3) / REPNE (F2) CMPS: 2 beats/iter, continuous until JCC exits to next_pc
            if (st == 3'd0) begin
              uc_u[0]          = mk_jcx_exit();

              uc_u[1]          = mk_u(UOP_LD, FU_LD);
              uc_u[1].width    = str_w; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_ESI;
              uc_u[1].rd       = REG_T0; uc_u[1].seg_id = sseg; uc_u[1].addr16 = a16;

              uc_u[2]          = mk_u(UOP_LD, FU_LD);
              uc_u[2].width    = str_w; uc_u[2].has_base = 1'b1; uc_u[2].rs1 = REG_EDI;
              uc_u[2].rd       = REG_T1; uc_u[2].seg_id = SEG_ES; uc_u[2].addr16 = a16;

              uc_u[3]              = mk_u(UOP_CMP, FU_ALU);
              uc_u[3].width        = str_w; uc_u[3].rs1 = REG_T0; uc_u[3].rs2 = REG_T1;
              uc_u[3].writes_flags = 1'b1; uc_u[3].writes_cf = 1'b1;

              uc_n       = 3'd4;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]         = mk_u(UOP_ADD, FU_ALU);
              uc_u[0].width   = addr_w; uc_u[0].rs1 = REG_ESI; uc_u[0].rd = REG_ESI;
              uc_u[0].use_imm = 1'b1; uc_u[0].imm = step;

              uc_u[1]         = mk_u(UOP_ADD, FU_ALU);
              uc_u[1].width   = addr_w; uc_u[1].rs1 = REG_EDI; uc_u[1].rd = REG_EDI;
              uc_u[1].use_imm = 1'b1; uc_u[1].imm = step;

              uc_u[2]         = mk_u(UOP_SUB, FU_ALU);
              uc_u[2].width   = addr_w; uc_u[2].rs1 = REG_ECX; uc_u[2].rd = REG_ECX;
              uc_u[2].use_imm = 1'b1; uc_u[2].imm = 32'd1;

              uc_u[3]         = mk_zf_exit(pfx_rep);

              uc_n       = 3'd4;
              uc_next_st = 3'd0;
              uc_done    = 1'b0;
            end
          end
        end

        // ------------------------------------------------------------------
        // AE / AF: SCASB / SCASW / SCASD (single & REPE/REPNE)
        // ------------------------------------------------------------------
        8'hAE, 8'hAF: begin
          if (!has_rep) begin
            uc_u[0]          = mk_u(UOP_LD, FU_LD);
            uc_u[0].width    = str_w; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_EDI;
            uc_u[0].rd       = REG_T0; uc_u[0].seg_id = SEG_ES; uc_u[0].addr16 = a16;

            uc_u[1]              = mk_u(UOP_CMP, FU_ALU);
            uc_u[1].width        = str_w; uc_u[1].rs1 = REG_EAX; uc_u[1].rs2 = REG_T0;
            uc_u[1].writes_flags = 1'b1; uc_u[1].writes_cf = 1'b1;

            uc_u[2]             = mk_u(UOP_ADD, FU_ALU);
            uc_u[2].width       = addr_w; uc_u[2].rs1 = REG_EDI; uc_u[2].rd = REG_EDI;
            uc_u[2].use_imm     = 1'b1; uc_u[2].imm = step;
            uc_u[2].is_last_uop = 1'b1;

            uc_n       = 3'd3;
            uc_next_st = 3'd0;
            uc_done    = 1'b1;
          end else begin
            if (st == 3'd0) begin
              uc_u[0]          = mk_jcx_exit();

              uc_u[1]          = mk_u(UOP_LD, FU_LD);
              uc_u[1].width    = str_w; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_EDI;
              uc_u[1].rd       = REG_T0; uc_u[1].seg_id = SEG_ES; uc_u[1].addr16 = a16;

              uc_u[2]              = mk_u(UOP_CMP, FU_ALU);
              uc_u[2].width        = str_w; uc_u[2].rs1 = REG_EAX; uc_u[2].rs2 = REG_T0;
              uc_u[2].writes_flags = 1'b1; uc_u[2].writes_cf = 1'b1;

              uc_n       = 3'd3;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]         = mk_u(UOP_ADD, FU_ALU);
              uc_u[0].width   = addr_w; uc_u[0].rs1 = REG_EDI; uc_u[0].rd = REG_EDI;
              uc_u[0].use_imm = 1'b1; uc_u[0].imm = step;

              uc_u[1]         = mk_u(UOP_SUB, FU_ALU);
              uc_u[1].width   = addr_w; uc_u[1].rs1 = REG_ECX; uc_u[1].rd = REG_ECX;
              uc_u[1].use_imm = 1'b1; uc_u[1].imm = 32'd1;

              uc_u[2]         = mk_zf_exit(pfx_rep);

              uc_n       = 3'd3;
              uc_next_st = 3'd0;
              uc_done    = 1'b0;
            end
          end
        end

        // ------------------------------------------------------------------
        // AC / AD: LODSB / LODSW / LODSD (single & REP)
        // ------------------------------------------------------------------
        8'hAC, 8'hAD: begin
          if (!has_rep) begin
            if (str_w == W32) begin
              uc_u[0]          = mk_u(UOP_LD, FU_LD);
              uc_u[0].width    = W32; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_ESI;
              uc_u[0].rd       = REG_EAX; uc_u[0].seg_id = sseg; uc_u[0].addr16 = a16;

              uc_u[1]             = mk_u(UOP_ADD, FU_ALU);
              uc_u[1].width       = addr_w; uc_u[1].rs1 = REG_ESI; uc_u[1].rd = REG_ESI;
              uc_u[1].use_imm     = 1'b1; uc_u[1].imm = step;
              uc_u[1].is_last_uop = 1'b1;
              uc_n                = 3'd2;
            end else begin
              uc_u[0]          = mk_u(UOP_LD, FU_LD);
              uc_u[0].width    = str_w; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_ESI;
              uc_u[0].rd       = REG_T0; uc_u[0].seg_id = sseg; uc_u[0].addr16 = a16;

              uc_u[1]       = mk_u((str_w == W8) ? UOP_MERGE_BYTE : UOP_MERGE_WORD, FU_ALU);
              uc_u[1].width = str_w; uc_u[1].rs1 = REG_EAX; uc_u[1].rs2 = REG_T0; uc_u[1].rd = REG_EAX;

              uc_u[2]             = mk_u(UOP_ADD, FU_ALU);
              uc_u[2].width       = addr_w; uc_u[2].rs1 = REG_ESI; uc_u[2].rd = REG_ESI;
              uc_u[2].use_imm     = 1'b1; uc_u[2].imm = step;
              uc_u[2].is_last_uop = 1'b1;
              uc_n                = 3'd3;
            end
            uc_next_st = 3'd0;
            uc_done    = 1'b1;
          end else if (str_w == W32) begin
            uc_u[0]          = mk_jcx_exit();
            uc_u[1]          = mk_u(UOP_LD, FU_LD);
            uc_u[1].width    = W32; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_ESI;
            uc_u[1].rd       = REG_EAX; uc_u[1].seg_id = sseg; uc_u[1].addr16 = a16;

            uc_u[2]          = mk_u(UOP_ADD, FU_ALU);
            uc_u[2].width    = addr_w; uc_u[2].rs1 = REG_ESI; uc_u[2].rd = REG_ESI;
            uc_u[2].use_imm  = 1'b1; uc_u[2].imm = step;

            uc_u[3]             = mk_u(UOP_SUB, FU_ALU);
            uc_u[3].width       = addr_w; uc_u[3].rs1 = REG_ECX; uc_u[3].rd = REG_ECX;
            uc_u[3].use_imm     = 1'b1; uc_u[3].imm = 32'd1;
            uc_u[3].next_pc     = pc;
            uc_u[3].is_last_uop = 1'b1;

            uc_n       = 3'd4;
            uc_next_st = 3'd0;
            uc_done    = 1'b0;
          end else begin
            if (st == 3'd0) begin
              uc_u[0]       = mk_jcx_exit();
              uc_u[1]       = mk_u(UOP_LD, FU_LD);
              uc_u[1].width = str_w; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_ESI;
              uc_u[1].rd    = REG_T0; uc_u[1].seg_id = sseg; uc_u[1].addr16 = a16;

              uc_u[2]       = mk_u((str_w == W8) ? UOP_MERGE_BYTE : UOP_MERGE_WORD, FU_ALU);
              uc_u[2].width = str_w; uc_u[2].rs1 = REG_EAX; uc_u[2].rs2 = REG_T0; uc_u[2].rd = REG_EAX;

              uc_n       = 3'd3;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]         = mk_u(UOP_ADD, FU_ALU);
              uc_u[0].width   = addr_w; uc_u[0].rs1 = REG_ESI; uc_u[0].rd = REG_ESI;
              uc_u[0].use_imm = 1'b1; uc_u[0].imm = step;

              uc_u[1]             = mk_u(UOP_SUB, FU_ALU);
              uc_u[1].width       = addr_w; uc_u[1].rs1 = REG_ECX; uc_u[1].rd = REG_ECX;
              uc_u[1].use_imm     = 1'b1; uc_u[1].imm = 32'd1;
              uc_u[1].next_pc     = pc;
              uc_u[1].is_last_uop = 1'b1;

              uc_n       = 3'd2;
              uc_next_st = 3'd0;
              uc_done    = 1'b0;
            end
          end
        end

        // ------------------------------------------------------------------
        // 6C / 6D: INSB / INSW / INSD (single & REP)
        // Always pre-probe [ES:EDI] write permission & DTLB (UOP_ST cc=4'd15, no SQ write)
        // BEFORE UOP_IN so a cross-page DTLB miss or #PF/#GP faults/walks BEFORE popping
        // a word from a side-effecting I/O FIFO port (e.g. IDE 0x1F0)!
        // ------------------------------------------------------------------
        8'h6C, 8'h6D: begin
          if (!has_rep) begin
            if (st == 3'd0) begin
              uc_u[0]          = mk_u(UOP_ST, FU_ST);
              uc_u[0].width    = str_w; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_EDI;
              uc_u[0].rs2      = REG_NONE; uc_u[0].cc = 4'd15; uc_u[0].seg_id = SEG_ES; uc_u[0].addr16 = a16;

              uc_u[1]       = mk_u(UOP_IN, FU_SYS);
              uc_u[1].width = str_w; uc_u[1].rs2 = REG_EDX; uc_u[1].rd = REG_T0;

              uc_u[2]          = mk_u(UOP_ST, FU_ST);
              uc_u[2].width    = str_w; uc_u[2].has_base = 1'b1; uc_u[2].rs1 = REG_EDI;
              uc_u[2].rs2      = REG_T0; uc_u[2].seg_id = SEG_ES; uc_u[2].addr16 = a16;

              uc_n       = 3'd3;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]             = mk_u(UOP_ADD, FU_ALU);
              uc_u[0].width       = addr_w; uc_u[0].rs1 = REG_EDI; uc_u[0].rd = REG_EDI;
              uc_u[0].use_imm     = 1'b1; uc_u[0].imm = step;
              uc_u[0].is_last_uop = 1'b1;

              uc_n       = 3'd1;
              uc_next_st = 3'd0;
              uc_done    = 1'b1;
            end
          end else begin
            if (st == 3'd0) begin
              uc_u[0]       = mk_jcx_exit();

              uc_u[1]          = mk_u(UOP_ST, FU_ST);
              uc_u[1].width    = str_w; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_EDI;
              uc_u[1].rs2      = REG_NONE; uc_u[1].cc = 4'd15; uc_u[1].seg_id = SEG_ES; uc_u[1].addr16 = a16;

              uc_u[2]       = mk_u(UOP_IN, FU_SYS);
              uc_u[2].width = str_w; uc_u[2].rs2 = REG_EDX; uc_u[2].rd = REG_T0;

              uc_n       = 3'd3;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]          = mk_u(UOP_ST, FU_ST);
              uc_u[0].width    = str_w; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_EDI;
              uc_u[0].rs2      = REG_T0; uc_u[0].seg_id = SEG_ES; uc_u[0].addr16 = a16;

              uc_u[1]         = mk_u(UOP_ADD, FU_ALU);
              uc_u[1].width   = addr_w; uc_u[1].rs1 = REG_EDI; uc_u[1].rd = REG_EDI;
              uc_u[1].use_imm = 1'b1; uc_u[1].imm = step;

              uc_u[2]             = mk_u(UOP_SUB, FU_ALU);
              uc_u[2].width       = addr_w; uc_u[2].rs1 = REG_ECX; uc_u[2].rd = REG_ECX;
              uc_u[2].use_imm     = 1'b1; uc_u[2].imm = 32'd1;
              uc_u[2].next_pc     = pc;
              uc_u[2].is_last_uop = 1'b1;

              uc_n       = 3'd3;
              uc_next_st = 3'd0;
              uc_done    = 1'b0;
            end
          end
        end

        // ------------------------------------------------------------------
        // 6E / 6F: OUTSB / OUTSW / OUTSD (single & REP)
        // ------------------------------------------------------------------
        8'h6E, 8'h6F: begin
          if (!has_rep) begin
            uc_u[0]          = mk_u(UOP_LD, FU_LD);
            uc_u[0].width    = str_w; uc_u[0].has_base = 1'b1; uc_u[0].rs1 = REG_ESI;
            uc_u[0].rd       = REG_T0; uc_u[0].seg_id = sseg; uc_u[0].addr16 = a16;

            uc_u[1]       = mk_u(UOP_OUT, FU_SYS);
            uc_u[1].width = str_w; uc_u[1].rs1 = REG_T0; uc_u[1].rs2 = REG_EDX;

            uc_u[2]             = mk_u(UOP_ADD, FU_ALU);
            uc_u[2].width       = addr_w; uc_u[2].rs1 = REG_ESI; uc_u[2].rd = REG_ESI;
            uc_u[2].use_imm     = 1'b1; uc_u[2].imm = step;
            uc_u[2].is_last_uop = 1'b1;

            uc_n       = 3'd3;
            uc_next_st = 3'd0;
            uc_done    = 1'b1;
          end else begin
            if (st == 3'd0) begin
              uc_u[0]          = mk_jcx_exit();

              uc_u[1]          = mk_u(UOP_LD, FU_LD);
              uc_u[1].width    = str_w; uc_u[1].has_base = 1'b1; uc_u[1].rs1 = REG_ESI;
              uc_u[1].rd       = REG_T0; uc_u[1].seg_id = sseg; uc_u[1].addr16 = a16;

              uc_u[2]       = mk_u(UOP_OUT, FU_SYS);
              uc_u[2].width = str_w; uc_u[2].rs1 = REG_T0; uc_u[2].rs2 = REG_EDX;

              uc_n       = 3'd3;
              uc_next_st = 3'd1;
              uc_done    = 1'b0;
            end else begin
              uc_u[0]         = mk_u(UOP_ADD, FU_ALU);
              uc_u[0].width   = addr_w; uc_u[0].rs1 = REG_ESI; uc_u[0].rd = REG_ESI;
              uc_u[0].use_imm = 1'b1; uc_u[0].imm = step;

              uc_u[1]             = mk_u(UOP_SUB, FU_ALU);
              uc_u[1].width       = addr_w; uc_u[1].rs1 = REG_ECX; uc_u[1].rd = REG_ECX;
              uc_u[1].use_imm     = 1'b1; uc_u[1].imm = 32'd1;
              uc_u[1].next_pc     = pc;
              uc_u[1].is_last_uop = 1'b1;

              uc_n       = 3'd2;
              uc_next_st = 3'd0;
              uc_done    = 1'b0;
            end
          end
        end

        default: ;
      endcase
    end
  end

endmodule
