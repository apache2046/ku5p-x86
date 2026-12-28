// SPDX-License-Identifier: GPL-3.0-or-later. From kr260-pc (github.com/the-parts-bin/kr260-pc, rtl/video/s3/s3_accel.sv), changed here. The S3 Trio64V+'s graphics engine (docs/M7.md of kr260-pc): the 8514/A-style
// drawing engine as 86Box has it (vid_s3.c: s3_accel_out_fifo,
// s3_accel_start), in 8-, 16- and 32-bit colour, up to 8 bytes of a row in a step.
//
// Its registers by port (82E8h-BEE8h, E2E8h the pixel transfer, 42E8h,
// 4AE8h; the card maps its I/O ports and its MMIO onto these): the current
// position (CUR_X/Y), the destination or the line's steps (DESTX_DIASTP,
// DESTY_AXSTP), the error term, the major axis count, the command, the
// colours, masks and mixes, the multifunction registers (BEE8h: the minor
// axis count, the scissors, PIX_CNTL, MULT_MISC). Writes go through a FIFO
// (w_*: a register's bytes, or a pixel transfer of 1, 2 or 4 bytes) and
// take effect in order: the command's high byte starts it; a command with
// CPU data (CMD bit 8) takes the pixel transfers that follow, each as
// 86Box's s3_accel_out_pixtrans_w/l splits it into batches (mono bits by
// the bus size and byte swap, or pixels), the rest of a batch dropped at
// the end of a rectangle's row. Reads (r_port's four bytes) answer at once,
// the registers as they are.
//
// Commands: 1 a line (Bresenham, or radial with CMD bit 3), 2 a rectangle
// fill, 6 a BitBLT, 7 a pattern fill (an 8 x 8 source); the source by the
// foreground or background mix (the colour registers, CPU data, display
// memory), selected per pixel by the mono bits (PIX_CNTL: always the
// foreground, CPU data, or display memory against RD_MASK); the 16 mixes,
// WRT_MASK, the scissors, the colour compare (MULT_MISC bit 8), the source
// and destination bases (MULT_MISC2, MULT_MISC: whole megabytes). 8, 16 and
// 32 bits a pixel. Not yet: short-stroke vectors, polygons, reads through
// the pixel transfer, packed 24-bit colour.
//
// Video memory: m_req a row's read (m_a's row of 8 bytes, m_rd) or write
// (m_be its bytes: the pixels gathered there), m_ack when done.
`default_nettype none

module s3_accel (
    input  wire         clk,
    input  wire         rst,

    // The display's: CR50 (the screen width for the engine, the pixel
    // size), CR31 bit 1 (2048 wide), CR53 bit 3 (the new MMIO: 32 mono bits
    // a word on the 32-bit bus), the enhanced modes (GP_STAT's 42E8h bit 7)
    input  wire   [7:0] cr50,
    input  wire         cr31_b1,
    input  wire         cr53_b3,
    input  wire         enh,

    // Writes into the FIFO: a register's bytes (w_port's, by w_be) or a
    // pixel transfer (w_pix: w_be its bytes, from the lowest)
    input  wire         w_valid,
    output logic        w_ready,
    input  wire         w_pix,
    input  wire  [15:0] w_port,         // (bits 1-0 zero)
    input  wire   [3:0] w_be,
    input  wire  [31:0] w_data,

    // Reads: the four bytes at r_port (bits 1-0 zero); r_ready when they
    // are valid
    input  wire  [15:0] r_port,
    output logic        r_ready,
    input  wire         r_done,         // the read taken (its bytes: w_be)
    output logic [31:0] r_q,

    // Video memory
    output logic        m_req,
    output logic        m_we,
    output logic [21:0] m_a,
    output logic  [7:0] m_be,
    output logic [63:0] m_wd,
    input  wire         m_ack,
    input  wire  [63:0] m_rd,

    output logic        busy,
    output logic        bus32,          // CMD's bus: 32 bits (the card pairs I/O words)

    // Debug: the registers and counters by index (the card's peek)
    input  wire   [4:0] dbg_a,
    output logic  [7:0] dbg_q
);
    // ---------------------------------------------------------------------
    // Registers

    logic [11:0] cur_x, cur_y, maj_axis;
    logic signed [15:0] desty_axstp, destx_distp, err_term;
    logic [15:0] cmd, short_stroke;
    logic [31:0] bkgd_color, frgd_color, wrt_mask, rd_mask, color_cmp;
    logic  [7:0] bkgd_mix, frgd_mix, advfunc, subsys_stat;
    logic [15:0] subsys_cntl;
    logic [11:0] mf [0:15];             // the multifunction registers
    logic [15:0] mf_cntl;               // BEE8h as written

    // The pixel size (bytes), the screen width (CR50, CR31 bit 1)
    // Register quasi-static display-mode px16/pitch locally to cut s3_cr -> DSP48E2 -> m_wd/CE (-1.17 ns!)
    wire         px16_c = cr50[5:4] == 2'd1;
    wire         px32_c = cr50[5:4] == 2'd3;
    logic [13:0] pitch_c;
    logic        px16, px32;            // (neither: 8 bits)
    logic [13:0] pitch;                 // bytes a line (registered)
    // The bases, in megabytes: MULT_MISC2 has priority over MULT_MISC
    logic  [1:0] sbase, dbase;
    always_ff @(posedge clk) begin
        sbase <= mf[13][6:4] != 0 ? mf[13][5:4] : mf[14][3:2];
        dbase <= mf[13][2:0] != 0 ? mf[13][1:0] : mf[14][1:0];
    end
    always_comb begin
        logic [11:0] w;
        case ({cr50[7:6], cr50[0]})
        3'b000:  w = cr31_b1 ? 12'd2048 : 12'd1024;
        3'b001:  w = 12'd1152;
        3'b010:  w = 12'd640;
        // (4AE8h bit 2: 1600, but not in the enhanced 8-bit modes)
        3'b100:  w = advfunc[2] && !enh ? 12'd1600 : 12'd800;
        3'b101:  w = 12'd1600;
        3'b110:  w = 12'd1280;
        default: w = 12'd1024;
        endcase
        pitch_c = px32_c ? {w, 2'b00} : px16_c ? {1'b0, w, 1'b0} : {2'b00, w};
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            px16  <= 1'b0;
            px32  <= 1'b0;
            pitch <= 14'd1024;
        end else begin
            px16  <= px16_c;
            px32  <= px32_c;
            pitch <= pitch_c;
        end
    end

    // ---------------------------------------------------------------------
    // The FIFO: {pixel transfer, port, byte enables, data}

    localparam int FD = 16;
    logic [52:0] fifo [0:FD-1];
    logic  [3:0] f_rd, f_wr;
    logic  [4:0] f_used;
    wire         f_empty = f_used == 0;
    assign w_ready = f_used != 5'(FD);
    wire  [52:0] f_q = fifo[f_rd];
    logic        f_pop;
    always_ff @(posedge clk) begin
        if (rst) begin
            f_rd <= 0;
            f_wr <= 0;
            f_used <= 0;
        end else begin
            if (w_valid && w_ready) begin
                fifo[f_wr] <= {w_pix, w_port, w_be, w_data};
                f_wr <= f_wr + 1'b1;
            end
            if (f_pop)
                f_rd <= f_rd + 1'b1;
            f_used <= f_used + 5'(w_valid && w_ready) - 5'(f_pop);
        end
    end
    wire         q_pix = f_q[52];
    wire  [15:0] q_port = f_q[51:36];
    wire   [3:0] q_be = f_q[35:32];
    wire  [31:0] q_data = f_q[31:0];

    // ---------------------------------------------------------------------
    // The engine's state

    typedef enum logic [4:0] {
        E_IDLE,         // taking the FIFO's register writes
        E_REG,          // a register write's bytes, in turn
        E_START,        // a command's start
        E_WAIT,         // a CPU-data command: for its pixel transfers
        E_BATCH,        // a pixel transfer's batches, in turn
        E_PIX,          // a pixel: clip, the source's read
        E_SRC,          // waiting for the source pixel
        E_DST,          // the destination's read
        E_DSTW,         // waiting for it
        E_WR,           // the write (into the row being gathered)
        E_NEXT,         // on to the next pixel
        E_FLUSH,        // the gathered row's write, then back (ret)
        E_BLT_FA,       // a whole row (8 bytes): its first access
        E_BLT_RD0,      // 64-bit low source row read
        E_BLT_RD1,      // 64-bit high source row read (funnel shift)
        E_BLT_RDD,      // 64-bit destination row read (the mixes that need it)
        E_BLT_WR,       // 64-bit streaming write
        E_BLT_MB,       // the row of a mono pattern: its bits
        E_BLT_MC        // (they reach mm_q)
    } estate_t;
    estate_t st;

    logic [63:0] blt_lo_q;              // the colour, the low source row, then the aligned source
    logic  [2:0] blt_sh_q;              // source byte alignment offset (0..7)

    logic  [1:0] lane;                  // E_REG: the byte
    logic  [3:0] reg_left;
    logic        running;               // a command (E_WAIT and the pixels)
    logic        cpu_in;                // the pixels of a CPU batch
    logic  [5:0] count;                 // its pixels left
    logic [31:0] mix_dat, cpu_dat;
    logic  [2:0] batch_i;               // E_BATCH: the batch of the transfer
    logic signed [12:0] sx, sy;         // pixels left in the row, rows left
    logic [11:0] cx, cy, dx, dy;        // source (or the position), destination
    logic [21:0] pattern;               // the pattern's origin (bytes)
    logic [31:0] src_dat, dst_dat, old_dst;
    logic        hw_v;                  // 32 bits a pixel from 16-bit transfers: the low half is here
    logic [15:0] hw_q;
    logic [21:0] w_a;                   // the pixel's address
    // The writes gathered into one row of video memory (8 bytes), written
    // when a pixel falls in another row, before a read of the row, and
    // before the engine waits or idles
    logic        wc_valid;
    logic [21:3] wc_row;
    logic  [7:0] wc_be;
    logic [63:0] wc_data;
    estate_t     ret;
    // The row last read (its pixels the next reads', in the command; the
    // gathered writes kept in it)
    logic        rc_valid;
    logic [21:3] rc_row;
    logic [63:0] rc_data;
    logic        px_wr;                 // (debug: a pixel written)

    wire  [2:0] op = cmd[15:13];
    // The operation decoded, in registers: for the states behind E_START (the command does not change while they run). E_START is the clock right after the
    // command's high byte, it looks at op itself, and so do the registers that are ready for E_PIX (f_*_q).
    logic       op_line, op_rect, op_blt, op_pat, op_two;
    always_ff @(posedge clk) begin
        op_line <= op == 3'd1;
        op_rect <= op == 3'd2;
        op_blt  <= op == 3'd6;
        op_pat  <= op == 3'd7;
        op_two  <= op == 3'd6 || op == 3'd7;
    end
    wire        cmd_cpu = cmd[8];       // CPU data (the Trio64V+: always a source)
    wire        draw = cmd[4];
    wire        dir_x = cmd[5];         // + in X
    wire        dir_y = cmd[7];         // + in Y
    wire  [1:0] bus = cmd[10:9];
    wire        swap = cmd[12];
    wire  [1:0] pix_sel = mf[10][7:6];  // PIX_CNTL: the mono bits' source
    wire        vram_mask = pix_sel == 2'b11;
    // (the mono bit's position in mix_dat, by the bus size; the Trio's
    // 32-bit byte-packed bus takes bytes)
    wire [31:0] mix_mask = bus == 2'd1 ? 32'h8000 : bus == 2'd2 ? 32'h80000000 : 32'h80;
    wire        mono = (pix_sel == 2'b10 || cmd[1]) && !(frgd_mix[6:5] == 2'd2 && bkgd_mix[6:5] == 2'd2);
    wire [31:0] pmask = px32 ? 32'hffffffff : px16 ? 32'h0000ffff : 32'h000000ff;

    // The scissors (top, left, bottom, right); MULT_MISC bit 5: outside
    // them instead
    function automatic logic in_clip(logic [11:0] x, logic [11:0] y);
        return (x >= mf[2] && x <= mf[4] && y >= mf[1] && y <= mf[3]) != mf[14][5];
    endfunction

    // A pixel's byte address: the start of its line and the column
    function automatic logic [21:0] px_off(logic [11:0] x);
        return px32 ? {8'd0, x, 2'b00} : px16 ? {9'd0, x, 1'b0} : {10'd0, x};
    endfunction
    function automatic logic [21:0] px_addr(logic [11:0] x, logic [11:0] y);
        return 22'(y * pitch) + px_off(x);
    endfunction

    // The mixes (86Box's MIX_READ)
    function automatic logic [31:0] mix_fn(logic [3:0] f, logic [31:0] s, logic [31:0] d);
        case (f)
        4'h0: return ~d;
        4'h1: return 32'h00000000;
        4'h2: return 32'hffffffff;
        4'h3: return d;
        4'h4: return ~s;
        4'h5: return s ^ d;
        4'h6: return ~(s ^ d);
        4'h7: return s;
        4'h8: return ~(s & d);
        4'h9: return ~s | d;
        4'ha: return s | ~d;
        4'hb: return s | d;
        4'hc: return s & d;
        4'hd: return s & ~d;
        4'he: return ~s & d;
        default: return ~(s | d);
        endcase
    endfunction

    // This pixel: foreground or background, its source (0 background colour,
    // 1 foreground colour, 2 CPU data, 3 display memory)
    logic       fg;
    wire  [1:0] src_sel = fg ? frgd_mix[6:5] : bkgd_mix[6:5];
    wire  [3:0] mix_f = fg ? frgd_mix[3:0] : bkgd_mix[3:0];
    wire [31:0] cpu_px = cpu_dat & pmask;
    // (the destination of this pixel: the position for lines and
    // rectangles, the destination for BitBLT and patterns)
    wire        two = op == 3'd6 || op == 3'd7;
    wire [11:0] px_x = op_two ? dx : cx;
    wire [11:0] px_y = op_two ? dy : cy;
    // The line starts of destination and source: registers, formed when the line changes (E_START, E_NEXT). The sums behind them must not go into DSP
    // blocks: of the cascade that Vivado 2025.2 makes of
    // them the last block adds its unused C input, tied to ones, and every address is one byte too low (seen on the board, bitstream s13; the source is
    // right in every simulation; fpga/dsp_check.tcl, sim/ut/gate.py)
    logic [21:0] ln_dst, ln_src;
    function automatic logic [21:0] line_at(logic [11:0] y);
        return 22'(y * pitch);
    endfunction
    // (this pixel's destination, with the base)
    (* use_dsp = "no" *) wire [21:0] px_dst;
    assign px_dst = ln_dst + px_off(px_x) + {dbase, 20'd0};
    // (the source: the position for BitBLT; for patterns, its 8 x 8 cell)
    (* use_dsp = "no" *) wire [21:0] src_l;
    assign src_l = ln_src + (op_pat ? pattern : 22'd0) + {sbase, 20'd0};
    wire [11:0] src_x = op_pat ? {9'd0, cx[2:0]} : cx;
    (* use_dsp = "no" *) wire [21:0] src_a;
    assign src_a = src_l + px_off(src_x);
    // (the source of the first pixel of the destination's row of memory)
    wire [12:0] src_x0 = op_pat ? (px32 ? {10'd0, cx[2:1], 1'b0} : px16 ? {10'd0, cx[2], 2'b00} : 13'd0) :
                                      {1'b0, cx} - (px32 ? {12'd0, px_x[0]} : px16 ? {11'd0, px_x[1:0]} : {10'd0, px_x[2:0]});
    (* use_dsp = "no" *) wire [21:0] src_a0;
    assign src_a0 = src_l + (px32 ? {{7{src_x0[12]}}, src_x0, 2'b00} : px16 ? {{8{src_x0[12]}}, src_x0, 1'b0} : {{9{src_x0[12]}}, src_x0});

    // A pixel transfer's batches (86Box's s3_accel_out_pixtrans_w/_l):
    // {mono, the count, the data} for batch i of a transfer of n bytes
    function automatic logic [39:0] batch(logic [2:0] i, logic [2:0] n, logic [31:0] v);
        logic [31:0] d, s;
        logic [5:0]  c;
        logic        m, ok;
        d = v;
        m = mono;
        ok = 0;
        c = 0;
        if (n == 3'd1) begin
            // A byte (MMIO): itself four times
            d = {4{v[7:0]}};
            ok = i == 0;
            c = m ? (bus == 2'd1 ? 6'd16 : 6'd8) : (bus == 2'd1 ? 6'd2 : 6'd1);
        end else if (n == 3'd2) begin
            s = swap ? {v[7:0], v[15:8], v[7:0], v[15:8]} : {v[15:0], v[15:0]};
            case (bus)
            2'd0: begin ok = i == 0; c = m ? 6'd8 : 6'd1; d = m ? s : {v[15:0], v[15:0]}; end
            2'd1: begin ok = i == 0; c = m ? 6'd16 : 6'd2; d = m ? s : {v[15:0], v[15:0]}; end
            2'd2: begin ok = i == 0; c = m ? (cr53_b3 ? 6'd32 : 6'd16) : 6'd4; d = m ? s : {v[15:0], v[15:0]}; end
            default: begin
                // (byte-packed: the high byte, then the low)
                ok = m && i < 2;
                c = 6'd8;
                d = {24'd0, i == 0 ? s[15:8] : s[7:0]};
            end
            endcase
        end else begin
            case (bus)
            2'd0, 2'd1: begin
                s = swap ? {v[23:16], v[31:24], v[7:0], v[15:8]} : v;
                ok = i < 2;
                c = m ? (bus == 2'd1 ? 6'd16 : 6'd8) : (bus == 2'd1 ? 6'd2 : 6'd1);
                d = m ? (i == 0 ? s : {16'd0, s[31:16]}) : (i == 0 ? v : {16'd0, v[31:16]});
            end
            2'd2: begin
                s = swap ? {v[7:0], v[15:8], v[23:16], v[31:24]} : v;
                ok = i == 0;
                c = m ? 6'd32 : 6'd4;
                d = m ? s : v;
            end
            default: begin
                s = swap ? {v[7:0], v[15:8], v[23:16], v[31:24]} : v;
                ok = m && i < 4;
                c = 6'd8;
                d = {24'd0, s[8 * (3 - i) +: 8]};
            end
            endcase
        end
        // Pixels: as many as the bytes hold
        if (!m && px16)
            c = c >> 1;
        // (32 bits a pixel: a doubleword is one, whatever the bus; words in pairs: E_BATCH)
        if (!m && px32) begin
            ok = i == 0 && n == 3'd4;
            c = 6'd1;
            d = v;
        end
        return {ok && c != 0, m, c, d};
    endfunction
    wire [2:0] q_n = q_be == 4'hf ? 3'd4 : q_be[1:0] == 2'b11 || q_be[3:2] == 2'b11 ? 3'd2 : 3'd1;
    // (a transfer's bytes from its lowest lane)
    wire [31:0] q_v = q_be[0] ? q_data : q_be[1] ? q_data >> 8 : q_be[2] ? q_data >> 16 : q_data >> 24;
    // (the transfer, kept from the FIFO's head as it is taken)
    logic [2:0]  tr_n;
    logic [31:0] tr_v;
    wire [39:0] bt = batch(batch_i, tr_n, tr_v);

    // ---------------------------------------------------------------------
    // Rows of video memory (8 bytes, 4 or 8 pixels) at a time: rectangle fills, BitBLTs, 8 x 8 patterns and mono bits from
    // the CPU (text) or from an 8 x 8 mono pattern, with every mix, in both X directions. A step handles the pixels from
    // the current position to the end of the row of memory or of the line (byte enables), if they lie inside the scissors.
    // Everything else (colour compare, write masks, inverted scissors, CPU pixels, a source in the destination's own row)
    // is left to the pixel states.
    logic        f_cmd_q;               // the command allows it (its registers do not change while it runs)
    logic        f_vsrc_q;              // the source: display memory, colours
    logic        f_mpat_q;              // the source: an 8 x 8 pattern of mono bits in display memory
    logic        f_cpu_q;               // the source: mono bits from the CPU
    logic        f_dst_q;               // the destination has to be read
    logic        f_skip;                // not this pixel
    logic        f_grp;                 // E_NEXT: steps over the pixels of a row step (g_n_q)
    logic [21:3] f_dw;                  // the destination row
    logic [21:0] f_sa;                  // the source byte that belongs to the destination row's first byte
    logic        pw_q;                  // a posted write: its acknowledge is still to come (m_* are held)
    wire         pw_hold = pw_q && !m_ack;
    wire         f_two = op == 3'd6 || op == 3'd7;
    function automatic logic mix_dst(logic [3:0] f);    // the mix reads the destination
        return !(f == 4'h1 || f == 4'h2 || f == 4'h4 || f == 4'h7);
    endfunction
    always_ff @(posedge clk) begin
        logic ok, cf, cb;
        ok = draw && !mf[14][8] && !mf[14][5] && (wrt_mask & pmask) == pmask;
        cf = !frgd_mix[6];              // (a colour register)
        cb = !bkgd_mix[6];
        f_vsrc_q <= f_two && frgd_mix[6:5] == 2'd3;
        f_mpat_q <= op == 3'd7 && vram_mask;
        f_cpu_q  <= cmd_cpu;
        // (a mono pattern in display memory: not with 32 bits a pixel)
        f_cmd_q  <= ok && !(px32 && vram_mask) && (op == 3'd2 && (cmd_cpu ? cf && cb && dir_x : cf) ||
                           f_two && !cmd_cpu && (vram_mask ? op == 3'd7 && cf && cb : cf || frgd_mix[6:5] == 2'd3));
        f_dst_q  <= mix_dst(frgd_mix[3:0]) && frgd_mix[3:0] != 4'h3 ||
                    (cmd_cpu || vram_mask) && mix_dst(bkgd_mix[3:0]) && bkgd_mix[3:0] != 4'h3;
    end
    // The step: g_n pixels, at the row's pixels g_lo..g_hi; registered (the position changes at least two clocks before
    // g_*_q are used)
    wire   [2:0] g_off = px32 ? {2'b00, px_x[0]} : px16 ? {1'b0, px_x[1:0]} : px_x[2:0];
    wire   [3:0] g_av  = dir_x ? (px32 ? 4'd2 : px16 ? 4'd4 : 4'd8) - {1'b0, g_off} : {1'b0, g_off} + 4'd1;
    wire         g_end = sx[12:3] == 10'd0 && {1'b0, sx[2:0]} < g_av;           // the line ends in this row
    wire   [3:0] g_nl  = g_end ? {1'b0, sx[2:0]} + 4'd1 : g_av;
    wire   [3:0] g_n   = f_cpu_q && count < {2'b0, g_nl} ? count[3:0] : g_nl;   // (at most the batch's bits)
    wire   [2:0] g_lo  = dir_x ? g_off : g_off - 3'(g_n - 4'd1);
    wire   [2:0] g_hi  = dir_x ? g_off + 3'(g_n - 4'd1) : g_off;
    // Mono bits by byte: the CPU's next eight bits moved to the position in the row; the pattern's line
    wire   [7:0] g_top = bus == 2'd1 ? mix_dat[15:8] : bus == 2'd2 ? mix_dat[31:24] : mix_dat[7:0];
    wire   [7:0] g_al  = g_top >> g_off;
    logic  [7:0] pl_q;                  // the pattern line's bits, by column
    logic  [1:0] pl_v;                  // valid (16 bits a pixel: by half)
    logic [21:3] pl_row [0:1];          // where they came from
    wire         pl_h = px16 && cx[2];
    logic  [3:0] g_n_q;
    logic        g_end_q;
    logic  [7:0] g_be_q, mm_q;
    always_ff @(posedge clk) begin
        g_n_q   <= g_n;
        g_end_q <= g_end;
        for (int b = 0; b < 8; b++) begin
            logic [2:0] j;
            j = px32 ? 3'(b >> 2) : px16 ? 3'(b >> 1) : 3'(b);
            g_be_q[b] <= j >= g_lo && j <= g_hi;
            mm_q[b]   <= f_cpu_q ? g_al[3'd7 - j] : f_mpat_q ? pl_q[px16 ? {cx[2], j[1:0]} : j] : 1'b1;
        end
    end
    wire         f_edge = dir_x ? {1'b0, px_x} + 13'(g_n_q) <= {1'b0, mf[4]} + 13'd1 : {1'b0, px_x} + 13'd1 >= {1'b0, mf[2]} + 13'(g_n_q);
    // (12-bit coordinates: a step that ends at the last one leaves the row path, unless the line ends there too)
    function automatic logic x_ok(logic [11:0] x);
        return dir_x ? {1'b0, x} + 13'(g_n_q) <= 13'h0fff + 13'(g_end_q) : {1'b0, x} + 13'(g_end_q) >= 13'(g_n_q);
    endfunction
    wire         f_xok = x_ok(px_x) && (!op_blt || x_ok(cx));
    wire         f_go = f_edge && f_xok;
    // (the source's step: the next row, or the other half of the pattern's line, 8 pixels of 2 bytes)
    // (32 bits a pixel: the next quarter of it, round)
    wire  [18:0] f_si = op_pat ? (px32 ? (dir_x ? (cx[2:1] == 2'd3 ? -19'd3 : 19'd1) : (cx[2:1] == 2'd0 ? 19'd3 : -19'd1)) :
                                      px16 ? (cx[2] ? -19'd1 : 19'd1) : 19'd0) : dir_x ? 19'd1 : -19'd1;
    wire         f_same = f_dw == f_sa[21:3] || f_sa[2:0] != 3'd0 && f_dw == f_sa[21:3] + 19'd1;
    // The row to write. Colours from display memory: the source (the row just read, or the funnel's output) mixed with the
    // destination (the row just read). Colour registers: every bit of the result is 0, 1, D or ~D, chosen by the mono bit
    wire [63:0]  f_shr = 64'({m_rd, blt_lo_q} >> {st == E_BLT_RD1 ? blt_sh_q : 3'd0, 3'b000});
    wire [63:0]  f_s = st == E_BLT_RD0 ? m_rd : f_shr;
    logic [31:0] fg_a, fg_x, bg_a, bg_x;                // result = (D & a) ^ x
    always_ff @(posedge clk) begin
        logic [31:0] cf, cb;
        cf = frgd_mix[5] ? frgd_color : bkgd_color;
        cb = bkgd_mix[5] ? frgd_color : bkgd_color;
        if (!px16 && !px32) begin
            cf[15:8] = cf[7:0];
            cb[15:8] = cb[7:0];
        end
        if (!px32) begin
            cf[31:16] = cf[15:0];
            cb[31:16] = cb[15:0];
        end
        fg_x <= mix_fn(frgd_mix[3:0], cf, 32'h00000000);
        fg_a <= mix_fn(frgd_mix[3:0], cf, 32'h00000000) ^ mix_fn(frgd_mix[3:0], cf, 32'hffffffff);
        bg_x <= mix_fn(bkgd_mix[3:0], cb, 32'h00000000);
        bg_a <= mix_fn(bkgd_mix[3:0], cb, 32'h00000000) ^ mix_fn(bkgd_mix[3:0], cb, 32'hffffffff);
    end
    logic [63:0] f_v;
    logic  [7:0] f_be;
    always_comb begin
        for (int i = 0; i < 64; i++)
            f_v[i] = f_vsrc_q && !f_mpat_q ? 1'(mix_fn(frgd_mix[3:0], {31'd0, f_s[i]}, {31'd0, m_rd[i]})) :
                     mm_q[i >> 3] ? (m_rd[i] & fg_a[i & 31]) ^ fg_x[i & 31] : (m_rd[i] & bg_a[i & 31]) ^ bg_x[i & 31];
        // (the mix D leaves the pixel as it is: not written)
        for (int b = 0; b < 8; b++)
            f_be[b] = g_be_q[b] && (mm_q[b] ? frgd_mix[3:0] != 4'h3 : bkgd_mix[3:0] != 4'h3);
    end
    // The bits of a mono pattern's row: all of RD_MASK's bits set in the pixel
    logic  [7:0] f_mb;
    always_comb begin
        logic [7:0] y;
        for (int b = 0; b < 8; b++)
            y[b] = &(blt_lo_q[8 * b +: 8] | ~(px16 && (b & 1) != 0 ? rd_mask[15:8] : rd_mask[7:0]));
        f_mb = px16 ? {2{y[7] & y[6], y[5] & y[4], y[3] & y[2], y[1] & y[0]}} : y;
    end

    // ---------------------------------------------------------------------
    // Register writes (a byte at port p)

    // The colours and masks have 32 bits: MULT_MISC bit 9 writes them whole; else, with 32 bits a pixel, bit 4 selects the
    // half and turns with each half written (86Box turns it with 8 and 16 bits a pixel too, where it has no meaning; here
    // the register then stays as the driver wrote it)
    function automatic logic [31:0] col_wr(logic [31:0] o, logic [1:0] l, logic [7:0] v);
        logic hi;
        hi = mf[14][9] ? l[1] : px32 && mf[14][4];
        col_wr = o;
        if (!l[1] || mf[14][9] || px32)
            col_wr[{hi, l[0], 3'd0} +: 8] = v;
    endfunction
    task automatic rsf(logic [1:0] l);
        if (px32 && l[0] && !mf[14][9])
            mf[14][4] <= !mf[14][4];
    endtask

    task automatic reg_write(logic [15:0] p, logic [7:0] v);
        case (p)
        16'h42e8: begin
            subsys_stat <= subsys_stat & ~v;
            subsys_cntl[7:0] <= v;
        end
        16'h42e9: subsys_cntl[15:8] <= v;
        16'h4ae8: advfunc <= v;
        16'h82e8: cur_y[7:0] <= v;
        16'h82e9: cur_y[11:8] <= v[3:0];
        16'h86e8: cur_x[7:0] <= v;
        16'h86e9: cur_x[11:8] <= v[3:0];
        16'h8ae8: desty_axstp[7:0] <= v;
        16'h8ae9: desty_axstp[15:8] <= {{3{v[5]}}, v[4:0]};
        16'h8ee8: destx_distp[7:0] <= v;
        16'h8ee9: destx_distp[15:8] <= {{3{v[5]}}, v[4:0]};
        16'h92e8: err_term[7:0] <= v;
        16'h92e9: err_term[15:8] <= {{3{v[5]}}, v[4:0]};
        16'h96e8: maj_axis[7:0] <= v;
        16'h96e9: maj_axis[11:8] <= v[3:0];
        16'h9ae8: cmd[7:0] <= v;
        16'h9ae9: cmd[15:8] <= v;
        16'h9ee8: short_stroke[7:0] <= v;
        16'h9ee9: short_stroke[15:8] <= v;
        16'ha2e8, 16'ha2e9, 16'ha2ea, 16'ha2eb: begin bkgd_color <= col_wr(bkgd_color, p[1:0], v); rsf(p[1:0]); end
        16'ha6e8, 16'ha6e9, 16'ha6ea, 16'ha6eb: begin frgd_color <= col_wr(frgd_color, p[1:0], v); rsf(p[1:0]); end
        16'haae8, 16'haae9, 16'haaea, 16'haaeb: begin wrt_mask <= col_wr(wrt_mask, p[1:0], v); rsf(p[1:0]); end
        16'haee8, 16'haee9, 16'haeea, 16'haeeb: begin rd_mask <= col_wr(rd_mask, p[1:0], v); rsf(p[1:0]); end
        16'hb2e8, 16'hb2e9, 16'hb2ea, 16'hb2eb: begin color_cmp <= col_wr(color_cmp, p[1:0], v); rsf(p[1:0]); end
        16'hb6e8: bkgd_mix <= v;
        16'hbae8: frgd_mix <= v;
        16'hbee8, 16'hbeea: mf_cntl[7:0] <= v;
        16'hbee9, 16'hbeeb: begin
            mf_cntl[15:8] <= v;
            mf[v[7:4]] <= {v[3:0], mf_cntl[7:0]};
        end
        // The Trio's packed MMIO registers that have no port
        16'h8138, 16'h8139, 16'h813a, 16'h813b, 16'h813c, 16'h813d, 16'h813e, 16'h813f,
        16'h8140, 16'h8141, 16'h8142, 16'h8143, 16'h8144, 16'h8145, 16'h8146, 16'h8147,
        16'h8148, 16'h8149: begin
            logic [3:0] i;
            case (p[7:1])
            7'h1c: i = 4'd1;            // 8138: SCISSORS_T
            7'h1d: i = 4'd2;            // 813A: SCISSORS_L
            7'h1e: i = 4'd3;            // 813C: SCISSORS_B
            7'h1f: i = 4'd4;            // 813E: SCISSORS_R
            7'h20: i = 4'd10;           // 8140: PIX_CNTL
            7'h21: i = 4'd13;           // 8142: MULT_MISC2
            7'h22: i = 4'd14;           // 8144: MULT_MISC
            7'h23: i = 4'd15;           // 8146: READ_SEL
            default: i = 4'd0;          // 8148: MIN_AXIS_PCNT
            endcase
            if (p[0])
                mf[i][11:8] <= v[3:0];
            else
                mf[i][7:0] <= v;
        end
        default: ;
        endcase
    endtask

    // The Trio's packed MMIO (8100h-816Fh) to the ports
    function automatic logic [15:0] packed_port(logic [15:0] p);
        case ({p[15:1], 1'b0})
        16'h8100: return 16'h82e8 | 16'(p[0]);
        16'h8102: return 16'h86e8 | 16'(p[0]);
        16'h8108: return 16'h8ae8 | 16'(p[0]);
        16'h810a: return 16'h8ee8 | 16'(p[0]);
        16'h8110: return 16'h92e8 | 16'(p[0]);
        16'h8118: return 16'h9ae8 | 16'(p[0]);
        16'h811c: return 16'h9ee8 | 16'(p[0]);
        16'h8120: return 16'ha2e8 | 16'(p[0]);
        16'h8122: return 16'ha2ea | 16'(p[0]);
        16'h8124: return 16'ha6e8 | 16'(p[0]);
        16'h8126: return 16'ha6ea | 16'(p[0]);
        16'h8128: return 16'haae8 | 16'(p[0]);
        16'h812a: return 16'haaea | 16'(p[0]);
        16'h812c: return 16'haee8 | 16'(p[0]);
        16'h812e: return 16'haeea | 16'(p[0]);
        16'h8130: return 16'hb2e8 | 16'(p[0]);
        16'h8132: return 16'hb2ea | 16'(p[0]);
        16'h8134: return 16'hb6e8 | 16'(p[0]);
        16'h8136: return 16'hbae8 | 16'(p[0]);
        16'h814a: return 16'h96e8 | 16'(p[0]);
        default: return p;
        endcase
    endfunction

    // ---------------------------------------------------------------------
    // The sequencer

    // The gathered row's write, then back to state r
    `define S3_FLUSH(r) \
        begin \
            m_req <= 1; \
            m_we <= 1; \
            m_a <= {wc_row, 3'd0}; \
            ret <= r; \
            st <= E_FLUSH; \
        end

    // Into the row being gathered: pixel value v at address a
    `define S3_GATHER(a, v) \
        begin \
            if (px32) begin \
                wc_data[32 * (a[2]) +: 32] <= (v); \
                wc_be[4 * (a[2]) +: 4] <= 4'b1111; \
            end else if (px16) begin \
                wc_data[16 * (a[2:1]) +: 16] <= 16'(v); \
                wc_be[2 * (a[2:1]) +: 2] <= 2'b11; \
            end else begin \
                wc_data[8 * (a[2:0]) +: 8] <= 8'(v); \
                wc_be[a[2:0]] <= 1'b1; \
            end \
            wc_valid <= 1; \
            wc_row <= (a[21:3]); \
            px_wr <= 1; \
        end

    // A row step's write. The last one of a line, and every step of the CPU's bits, is posted and E_NEXT moves on;
    // otherwise the position moves on here
    `define S3_FWRITE \
        begin \
            m_req <= 1; \
            m_we <= 1; \
            m_a <= {f_dw, 3'd0}; \
            for (int h = 0; h < 2; h++) \
                if (f_dw == pl_row[h]) \
                    pl_v[h] <= 0; \
            if (g_end_q || f_cpu_q) begin \
                pw_q <= 1; \
                f_grp <= 1; \
                st <= E_NEXT; \
            end else begin \
                sx <= sx - $signed(13'(g_n_q)); \
                cx <= op_pat ? {9'd0, dir_x ? cx[2:0] + g_n_q[2:0] : cx[2:0] - g_n_q[2:0]} : dir_x ? cx + 12'(g_n_q) : cx - 12'(g_n_q); \
                dx <= dir_x ? dx + 12'(g_n_q) : dx - 12'(g_n_q); \
                f_dw <= dir_x ? f_dw + 19'd1 : f_dw - 19'd1; \
                f_sa[21:3] <= f_sa[21:3] + f_si; \
                st <= E_BLT_WR; \
            end \
        end
    `define S3_FREAD(row, s) \
        begin \
            m_req <= 1; \
            m_we <= 0; \
            m_a <= {row, 3'd0}; \
            st <= s; \
        end

    // The pixel at address a of a row; a read the cached row has
    function automatic logic [31:0] row_px(logic [63:0] row, logic [21:0] a);
        return px32 ? row[32 * a[2] +: 32] : px16 ? {16'd0, row[16 * a[2:1] +: 16]} : {24'd0, row[8 * a[2:0] +: 8]};
    endfunction
    function automatic logic rc_hit(logic [21:0] a);
        return rc_valid && rc_row == a[21:3];
    endfunction

    // The mixes that ignore the destination (0, 1, ~S, S): with all of the
    // write mask, no read of it
    wire need_dst = !(mix_f == 4'h1 || mix_f == 4'h2 || mix_f == 4'h4 || mix_f == 4'h7) ||
                    (wrt_mask & pmask) != pmask;

    always_ff @(posedge clk) begin
        f_pop <= 0;
        px_wr <= 0;
        if (pw_q && m_ack) begin
            pw_q <= 0;
            m_req <= 0;
        end
        // (the cached row: the bytes written)
        if (m_req && m_we && rc_row == m_a[21:3])
            for (int i = 0; i < 8; i++)
                if (m_be[i])
                    rc_data[8 * i +: 8] <= m_wd[8 * i +: 8];
        // What is written: loaded in every clock in which no write waits for its acknowledge; it counts only together with m_req and m_we. (S3_FWRITE is
        // used in the five states of the row path, all other writes are the gathered row.)
        if (!(m_req && m_we) || m_ack) begin
            m_be <= st inside {E_BLT_FA, E_BLT_RD0, E_BLT_RD1, E_BLT_RDD, E_BLT_WR} ? f_be : wc_be;
            m_wd <= st inside {E_BLT_FA, E_BLT_RD0, E_BLT_RD1, E_BLT_RDD, E_BLT_WR} ? f_v : wc_data;
        end
        if (rst) begin
            st <= E_IDLE;
            running <= 0;
            cpu_in <= 0;
            m_req <= 0;
            wc_valid <= 0;
            wc_be <= 0;
            rc_valid <= 0;
            blt_lo_q <= 64'd0;
            blt_sh_q <= 3'd0;
            f_skip <= 0;
            f_grp <= 0;
            pw_q <= 0;
            pl_v <= 0;
            cmd <= 0;
            advfunc <= 0;
            subsys_stat <= 0;
            subsys_cntl <= 0;
            frgd_mix <= 0;
            bkgd_mix <= 0;
            wrt_mask <= 32'hffffffff;
            rd_mask <= 32'hffffffff;
            for (int i = 0; i < 16; i++)
                mf[i] <= 0;
            mf[3] <= 12'hfff;
            mf[4] <= 12'hfff;
        end else
            case (st)
            E_IDLE, E_WAIT:
                // (f_pop pulses: the FIFO's head moves the clock after)
                if (pw_hold)
                    ;
                else if (wc_valid)
                    `S3_FLUSH(st)
                else if (!f_empty && !f_pop) begin
                    if (q_pix) begin
                        f_pop <= 1;
                        if (st == E_WAIT) begin
                            tr_n <= q_n;
                            tr_v <= q_v;
                            batch_i <= 0;
                            st <= E_BATCH;
                        end
                    end else begin
                        reg_left <= q_be;
                        st <= E_REG;
                    end
                end
            E_REG: begin
                // A register write's bytes, the lowest first; the
                // command's high byte starts it (a command waiting for CPU
                // data is dropped by the next)
                logic [1:0] l;
                logic [15:0] p;
                l = reg_left[0] ? 2'd0 : reg_left[1] ? 2'd1 : reg_left[2] ? 2'd2 : 2'd3;
                p = packed_port({q_port[15:2], l});
                reg_left[l] <= 0;
                reg_write(p, q_data[8 * l +: 8]);
                if (p == 16'h9ae9) begin
                    f_pop <= 1;         // (the rest of the doubleword is CMD2)
                    st <= E_START;
                end else if ((reg_left & ~(4'b0001 << l)) == 0) begin
                    f_pop <= 1;
                    st <= running ? E_WAIT : E_IDLE;
                end
            end
            E_START: begin
                // The command's set-up (86Box's !cpu_input pass; the CPU
                // may have written the cached row since the last)
                running <= 1;
                rc_valid <= 0;
                pl_v <= 0;
                cpu_in <= 0;
                mix_dat <= 32'hffffffff;
                cpu_dat <= 0;
                hw_v <= 0;
                count <= 0;
                cx <= cur_x;
                cy <= cur_y;
                sx <= 13'(maj_axis);
                sy <= 13'(op == 3'd1 ? maj_axis : mf[0]);
                dx <= destx_distp[11:0];
                dy <= desty_axstp[11:0];
                if (op == 3'd7) begin
                    // (the pattern at the source position, its cell by the
                    // destination's low bits)
                    pattern <= px_addr(cur_x, cur_y);
                    cx <= {9'd0, destx_distp[2:0]};
                    cy <= {9'd0, desty_axstp[2:0]};
                end
                ln_dst <= line_at(two ? desty_axstp[11:0] : cur_y);
                ln_src <= line_at(op == 3'd7 ? {9'd0, desty_axstp[2:0]} : cur_y);
                if (op != 3'd1 && op != 3'd2 && op != 3'd6 && op != 3'd7) begin
                    running <= 0;       // (not done here: nothing)
                    st <= E_IDLE;
                end else if (cmd_cpu)
                    st <= E_WAIT;
                else
                    st <= E_PIX;
            end
            E_BATCH: begin
                // The transfer's next batch (or back for the next transfer)
                if (px32 && !mono && tr_n == 3'd2 && batch_i == 0) begin
                    // (half a pixel)
                    hw_q <= tr_v[15:0];
                    hw_v <= !hw_v;
                    if (hw_v) begin
                        cpu_in <= 1;
                        count <= 6'd1;
                        mix_dat <= 32'hffffffff;
                        cpu_dat <= {tr_v[15:0], hw_q};
                        batch_i <= 3'd1;
                        st <= E_PIX;
                    end else
                        st <= running ? E_WAIT : E_IDLE;
                end else if (bt[39] && batch_i < 3'd4) begin
                    cpu_in <= 1;
                    count <= bt[37:32];
                    mix_dat <= bt[38] ? bt[31:0] : 32'hffffffff;
                    cpu_dat <= bt[38] ? 32'd0 : bt[31:0];
                    batch_i <= batch_i + 1'b1;
                    st <= E_PIX;
                end else
                    st <= running ? E_WAIT : E_IDLE;
            end
            E_PIX: begin
                // A pixel: in the scissors? its source?
                fg <= (mix_dat & mix_mask) != 0;
                if (pw_hold)
                    ;                   // (the posted write first)
                else if (f_cmd_q && !f_skip && !(f_mpat_q && pattern[2:0] != 3'd0) && in_clip(px_x, px_y)) begin
                    if (wc_valid)
                        `S3_FLUSH(E_PIX)
                    else begin
                        logic [21:0] a;
                        a = px_dst;
                        f_dw <= a[21:3];
                        f_sa <= src_a0;
                        st <= E_BLT_FA;
                    end
                end else if (!in_clip(px_x, px_y))
                    st <= E_NEXT;
                else if (op_two && (vram_mask || ((mix_dat & mix_mask) != 0 ? frgd_mix[6:5] : bkgd_mix[6:5]) == 2'd3)) begin
                    if (wc_valid && wc_row == src_a[21:3])
                        `S3_FLUSH(E_PIX)
                    else begin
                    m_req <= !rc_hit(src_a);
                    m_we <= 0;
                    m_a <= src_a;
                    st <= E_SRC;
                    end
                end else
                    st <= E_DST;
            end
            E_SRC:
                // (from the cached row, or read: then cached)
                if (!m_req || m_ack) begin
                    logic [31:0] px;
                    px = row_px(m_req ? m_rd : rc_data, m_a);
                    if (m_req) begin
                        rc_valid <= 1;
                        rc_row <= m_a[21:3];
                        rc_data <= m_rd;
                    end
                    m_req <= 0;
                    src_dat <= px & pmask;
                    // (display memory as the mono bits: all of RD_MASK's)
                    if (vram_mask)
                        fg <= ((px & rd_mask & pmask) == (rd_mask & pmask));
                    st <= E_DST;
                end
            E_DST:
                // The source; the colour compare; the destination's read
                // (the gathered row first, if it is the destination's)
                if (pw_hold)
                    ;
                else if (op_line && !in_clip(px_x, px_y))
                    st <= E_NEXT;
                else if (need_dst && wc_valid && wc_row == 19'(px_dst >> 3))
                    `S3_FLUSH(E_DST)
                else begin
                logic [31:0] s;
                case (src_sel)
                2'd0: s = bkgd_color & pmask;
                2'd1: s = frgd_color & pmask;
                2'd2: s = cpu_px;
                default: s = op_two ? (vram_mask ? 32'(((src_dat & rd_mask & pmask) == (rd_mask & pmask))) : src_dat)
                                 : 32'd0;
                endcase
                src_dat <= s;
                w_a <= px_dst;
                if (mf[14][8] && ((s == (color_cmp & pmask)) != mf[14][7]))
                    st <= E_NEXT;       // (compare: not updated)
                else if (!need_dst) begin
                    // (into the row at once when it is the one gathered)
                    logic [21:0] a;
                    a = px_dst;
                    old_dst <= 0;
                    dst_dat <= mix_fn(mix_f, s, 32'd0);
                    if (draw && !(op_line && cmd[2] && sy == 0)) begin
                        if (wc_valid && wc_row != a[21:3]) begin
                            m_req <= 1;
                            m_we <= 1;
                            m_a <= {wc_row, 3'd0};
                            pw_q <= 1;
                            pl_v <= 0;
                            wc_be <= 0;
                        end
                        `S3_GATHER(a, mix_fn(mix_f, s, 32'd0) & pmask)
                    end
                    st <= E_NEXT;
                end else begin
                    m_req <= !rc_hit(px_dst);
                    m_we <= 0;
                    m_a <= px_dst;
                    st <= E_DSTW;
                end
                end
            E_DSTW:
                if (!m_req || m_ack) begin
                    logic [31:0] px;
                    px = row_px(m_req ? m_rd : rc_data, m_a) & pmask;
                    if (m_req) begin
                        rc_valid <= 1;
                        rc_row <= m_a[21:3];
                        rc_data <= m_rd;
                    end
                    m_req <= 0;
                    old_dst <= px;
                    dst_dat <= mix_fn(mix_f, src_dat, px);
                    st <= E_WR;
                end
            E_WR:
                // The write (with CMD bit 4; the last pixel of a line not with
                // CMD bit 2: LineTo leaves the end point out), into the row
                if (!draw || op_line && cmd[2] && sy == 0)
                    st <= E_NEXT;
                else if (wc_valid && wc_row != w_a[21:3])
                    `S3_FLUSH(E_WR)
                else begin
                    `S3_GATHER(w_a, ((dst_dat & wrt_mask) | (old_dst & ~wrt_mask)) & pmask)
                    st <= E_NEXT;
                end
            E_FLUSH:
                if (m_ack) begin
                    m_req <= 0;
                    wc_valid <= 0;
                    wc_be <= 0;
                    pl_v <= 0;
                    st <= ret;
                end
            E_BLT_FA: begin
                // (pixel by pixel: across the scissors' edge, a source in the destination's own row)
                blt_sh_q <= f_sa[2:0];
                if (!f_go || f_vsrc_q && !f_mpat_q && f_same) begin
                    f_skip <= 1;
                    st <= E_PIX;
                end else if (f_vsrc_q && !f_mpat_q) begin
                    if (f_sa[2:0] != 3'd0 && rc_hit(f_sa)) begin
                        blt_lo_q <= rc_data;
                        `S3_FREAD(f_sa[21:3] + 19'd1, E_BLT_RD1)
                    end else
                        `S3_FREAD(f_sa[21:3], E_BLT_RD0)
                end else if (f_mpat_q && !pl_v[pl_h])
                    `S3_FREAD(f_sa[21:3], E_BLT_RD0)
                else if (f_dst_q)
                    `S3_FREAD(f_dw, E_BLT_RDD)
                else
                    `S3_FWRITE
            end
            E_BLT_RD0:
                if (m_ack) begin
                    rc_valid <= 1;
                    rc_row <= m_a[21:3];
                    rc_data <= m_rd;
                    blt_lo_q <= m_rd;
                    if (f_mpat_q) begin
                        m_req <= 0;
                        st <= E_BLT_MB;
                    end else if (blt_sh_q != 3'd0)
                        `S3_FREAD(m_a[21:3] + 19'd1, E_BLT_RD1)
                    else if (f_dst_q)
                        `S3_FREAD(f_dw, E_BLT_RDD)
                    else
                        `S3_FWRITE
                end
            E_BLT_MB: begin
                if (px16)
                    pl_q[4 * pl_h +: 4] <= f_mb[3:0];
                else
                    pl_q <= f_mb;
                pl_v[pl_h] <= 1;
                pl_row[pl_h] <= f_sa[21:3];
                st <= E_BLT_MC;
            end
            E_BLT_MC:
                st <= E_BLT_FA;
            E_BLT_RD1:
                if (m_ack) begin
                    // (the high row is the next step's low row, going right)
                    rc_valid <= 1;
                    rc_row <= m_a[21:3];
                    rc_data <= m_rd;
                    blt_lo_q <= f_shr;
                    if (f_dst_q)
                        `S3_FREAD(f_dw, E_BLT_RDD)
                    else
                        `S3_FWRITE
                end
            E_BLT_RDD:
                if (m_ack)
                    `S3_FWRITE
            E_BLT_WR:
                if (m_ack) begin
                    if (!f_go) begin
                        m_req <= 0;
                        st <= E_PIX;
                    end else if (op_pat && (!f_mpat_q && f_vsrc_q || f_mpat_q && !pl_v[pl_h])) begin
                        m_req <= 0;     // (the distance to the pattern changes: checked again; or the line's other half)
                        st <= E_BLT_FA;
                    end else if (!f_vsrc_q || f_mpat_q) begin
                        if (f_dst_q)
                            `S3_FREAD(f_dw, E_BLT_RDD)
                        else
                            `S3_FWRITE
                    end else if (blt_sh_q != 3'd0 && rc_hit(f_sa)) begin
                        blt_lo_q <= rc_data;
                        `S3_FREAD(f_sa[21:3] + 19'd1, E_BLT_RD1)
                    end else
                        `S3_FREAD(f_sa[21:3], E_BLT_RD0)
                end
            E_NEXT: begin
                // On: the mono bits, the CPU's pixels, the position
                logic [11:0] ncx, ncy, ndx, ndy;
                logic signed [12:0] nsx, nsy;
                logic signed [15:0] nerr;
                logic        row_end, done;
                logic  [3:0] n;
                n = f_grp ? g_n_q : 4'd1;
                ncx = cx;
                ncy = cy;
                ndx = dx;
                ndy = dy;
                nsx = sx;
                nsy = sy;
                nerr = err_term;
                row_end = 0;
                done = 0;
                f_skip <= 0;
                f_grp <= 0;
                mix_dat <= 32'(({mix_dat, 8'hff} << n) >> 8);
                cpu_dat <= px32 ? 32'd0 : px16 ? cpu_dat >> 16 : cpu_dat >> 8;
                if (op_line) begin
                    if (sy == 0)
                        done = 1;
                    else begin
                        if (cmd[3]) begin
                            // Radial: the direction in CMD bits 7-5
                            case (cmd[7:5])
                            3'd0: ncx = cx + 1'b1;
                            3'd1: begin ncx = cx + 1'b1; ncy = cy - 1'b1; end
                            3'd2: ncy = cy - 1'b1;
                            3'd3: begin ncx = cx - 1'b1; ncy = cy - 1'b1; end
                            3'd4: ncx = cx - 1'b1;
                            3'd5: begin ncx = cx - 1'b1; ncy = cy + 1'b1; end
                            3'd6: ncy = cy + 1'b1;
                            default: begin ncx = cx + 1'b1; ncy = cy + 1'b1; end
                            endcase
                        end else if (cmd[6]) begin
                            // Bresenham, Y the major axis
                            ncy = dir_y ? cy + 1'b1 : cy - 1'b1;
                            if (err_term >= 0) begin
                                nerr = err_term + destx_distp;
                                ncx = dir_x ? cx + 1'b1 : cx - 1'b1;
                            end else
                                nerr = err_term + desty_axstp;
                        end else begin
                            ncx = dir_x ? cx + 1'b1 : cx - 1'b1;
                            if (err_term >= 0) begin
                                nerr = err_term + destx_distp;
                                ncy = dir_y ? cy + 1'b1 : cy - 1'b1;
                            end else
                                nerr = err_term + desty_axstp;
                        end
                        nsy = sy - 1'b1;
                        if (!cmd[3])
                            err_term <= nerr;
                    end
                end else begin
                    // Rectangles, BitBLT, patterns: along the row, then the
                    // next row back at its start
                    if (op_pat)
                        ncx = {9'd0, dir_x ? cx[2:0] + n[2:0] : cx[2:0] - n[2:0]};
                    else
                        ncx = dir_x ? cx + 12'(n) : cx - 12'(n);
                    ndx = dir_x ? dx + 12'(n) : dx - 12'(n);
                    nsx = sx - $signed(13'(n));
                    if (nsx < 0) begin
                        row_end = 1;
                        pl_v <= 0;
                        nsx = 13'(maj_axis);
                        if (op_pat)
                            ncx = {9'd0, dir_x ? ncx[2:0] - 3'(maj_axis + 1'b1) : ncx[2:0] + 3'(maj_axis + 1'b1)};
                        else
                            ncx = dir_x ? ncx - (maj_axis + 1'b1) : ncx + (maj_axis + 1'b1);
                        ndx = dir_x ? ndx - (maj_axis + 1'b1) : ndx + (maj_axis + 1'b1);
                        if (op_pat)
                            ncy = {9'd0, dir_y ? cy[2:0] + 3'd1 : cy[2:0] - 3'd1};
                        else
                            ncy = dir_y ? cy + 1'b1 : cy - 1'b1;
                        ndy = dir_y ? dy + 1'b1 : dy - 1'b1;
                        nsy = sy - 1'b1;
                        if (nsy < 0)
                            done = 1;
                    end
                end
                cx <= ncx;
                cy <= ncy;
                dx <= ndx;
                dy <= ndy;
                ln_dst <= line_at(op_two ? ndy : ncy);
                ln_src <= line_at(ncy);
                sx <= nsx;
                sy <= nsy;
                if (done) begin
                    // The registers left where the command ended
                    if (op_two) begin
                        destx_distp <= 16'(ndx);
                        desty_axstp <= 16'(ndy);
                    end else begin
                        cur_x <= ncx;
                        cur_y <= ncy;
                    end
                    running <= 0;
                    cpu_in <= 0;
                    st <= E_IDLE;
                end else if (cpu_in && (row_end && !op_line || count == 6'(n))) begin
                    // The batch done (a row's end drops the rest of it)
                    if (op_rect && row_end) begin
                        cur_x <= ncx;
                        cur_y <= ncy;
                    end
                    st <= E_BATCH;
                end else begin
                    if (cpu_in)
                        count <= count - 6'(n);
                    st <= op_line && !cpu_in ? E_DST : E_PIX;      // (a line's pixels: E_DST checks the scissors)
                end
            end
            default:                    // a command not done here: none
                begin
                    running <= 0;
                    st <= E_IDLE;
                end
            endcase
        // Outside the enhanced modes MULT_MISC2 and MULT_MISC are cleared
        // (86Box's s3_recalctimings): Windows 95's driver writes EFFFh to
        // the packed 8144h while still in VGA mode
        if (!enh) begin
            mf[13] <= 0;
            mf[14] <= 0;
        end
        // BEE8h's high byte read: READ_SEL moves on (86Box)
        if (r_done && r_port == 16'hbee8 && (w_be[1] || w_be[3]))
            mf[15][3:0] <= mf[15][3:0] + 1'b1;
    end

    // ---------------------------------------------------------------------
    // Debug: commands started, pixels written, pixels clipped (16 bits
    // each), then the registers

    logic [15:0] n_cmd, n_wr, n_clip;
    always_ff @(posedge clk)
        if (rst) begin
            n_cmd <= 0;
            n_wr <= 0;
            n_clip <= 0;
        end else begin
            if (st == E_START)
                n_cmd <= n_cmd + 1'b1;
            if (px_wr)
                n_wr <= n_wr + 1'b1;
            if (st == E_PIX && !in_clip(px_x, px_y))
                n_clip <= n_clip + 1'b1;
        end
    always_comb begin
        logic [15:0] w;
        case (dbg_a[4:1])
        4'd0: w = n_cmd;
        4'd1: w = n_wr;
        4'd2: w = n_clip;
        4'd3: w = cmd;
        4'd4: w = {frgd_mix, bkgd_mix};
        4'd5: w = wrt_mask[15:0];
        4'd6: w = frgd_color[15:0];
        4'd7: w = {4'(st), mf[1]};      // (the state's low bits)
        4'd8: w = {4'd0, mf[2]};
        4'd9: w = {4'd0, mf[3]};
        4'd10: w = {4'd0, mf[4]};
        4'd11: w = {4'd0, mf[10]};
        4'd12: w = {4'd0, mf[14]};
        4'd13: w = {advfunc, cr50};
        4'd14: w = {2'd0, pitch};
        default: w = {4'd0, cur_y};
        endcase
        dbg_q = dbg_a[0] ? w[15:8] : w[7:0];
    end

    // ---------------------------------------------------------------------
    // Reads

    assign busy = running || !f_empty || st != E_IDLE || wc_valid || pw_q;
    // (as written into the FIFO: the card pairs the transfers that follow)
    always_ff @(posedge clk)
        if (rst)
            bus32 <= 0;
        else if (w_valid && w_ready && !w_pix && w_be[1] &&
                 (w_port == 16'h9ae8 || w_port == 16'h8118))
            bus32 <= w_data[10];

    // GP_STAT: the FIFO's free entries (bit 7-n set: fewer than n+1 of 8),
    // busy, all empty
    logic [7:0] fifo_bits;
    always_comb
        for (int b = 0; b < 8; b++)
            fifo_bits[b] = (5'(FD) - f_used) < 5'(8 - b);

    // BEE8h's read: the register READ_SEL (BEE8h index F) selects, its
    // index in bits 15-12
    logic [15:0] rd_sel;
    always_comb
        case (mf[15][3:0])
        4'h0: rd_sel = {4'h0, mf[0]};
        4'h1: rd_sel = {4'h1, mf[1]};
        4'h2: rd_sel = {4'h2, mf[2]};
        4'h3: rd_sel = {4'h3, mf[3]};
        4'h4: rd_sel = {4'h4, mf[4]};
        4'h5: rd_sel = {4'ha, mf[10]};
        4'h6: rd_sel = {4'he, mf[14]};
        4'h7: rd_sel = {3'd0, cmd[12:0]};
        4'h8: rd_sel = {4'h0, subsys_cntl[11:0]};
        4'ha: rd_sel = {4'hd, mf[13]};
        default: rd_sel = 16'h0000;
        endcase

    function automatic logic [7:0] reg_read(logic [15:0] p);
        case (p)
        16'h42e8: return subsys_stat | {enh, 7'd0};
        16'h42e9: return subsys_cntl[15:8];
        16'h4ae8: return advfunc;
        16'h82e8: return cur_y[7:0];
        16'h82e9: return {4'd0, cur_y[11:8]};
        16'h86e8: return cur_x[7:0];
        16'h86e9: return {4'd0, cur_x[11:8]};
        16'h8ae8: return desty_axstp[7:0];
        16'h8ae9: return desty_axstp[15:8];
        16'h8ee8: return destx_distp[7:0];
        16'h8ee9: return destx_distp[15:8];
        16'h92e8: return err_term[7:0];
        16'h92e9: return err_term[15:8];
        16'h96e8: return maj_axis[7:0];
        16'h96e9: return {4'd0, maj_axis[11:8]};
        16'h9ae8: return fifo_bits;
        16'h9ae9: return {5'd0, f_empty, busy, 1'b0};
        16'ha2e8: return bkgd_color[7:0];
        16'ha2e9: return bkgd_color[15:8];
        16'ha2ea: return bkgd_color[23:16];
        16'ha2eb: return bkgd_color[31:24];
        16'ha6e8: return frgd_color[7:0];
        16'ha6e9: return frgd_color[15:8];
        16'ha6ea: return frgd_color[23:16];
        16'ha6eb: return frgd_color[31:24];
        16'haae8: return wrt_mask[7:0];
        16'haae9: return wrt_mask[15:8];
        16'haaea: return wrt_mask[23:16];
        16'haaeb: return wrt_mask[31:24];
        16'haee8: return rd_mask[7:0];
        16'haee9: return rd_mask[15:8];
        16'haeea: return rd_mask[23:16];
        16'haeeb: return rd_mask[31:24];
        16'hb2e8: return color_cmp[7:0];
        16'hb2e9: return color_cmp[15:8];
        16'hb2ea: return color_cmp[23:16];
        16'hb2eb: return color_cmp[31:24];
        16'hb6e8: return bkgd_mix;
        16'hbae8: return frgd_mix;
        16'hbee8, 16'hbeea: return rd_sel[7:0];
        16'hbee9, 16'hbeeb: return rd_sel[15:8];
        default: return 8'hff;
        endcase
    endfunction
    always_comb begin
        for (int l = 0; l < 4; l++)
            r_q[8 * l +: 8] = reg_read(packed_port({r_port[15:2], 2'(l)}));
        // (at once, as they are, but BEE8h once the FIFO's writes are in,
        // as 86Box: the drivers write a register then read it back)
        r_ready = r_port != 16'hbee8 || f_empty && !f_pop && (st == E_IDLE || st == E_WAIT);
    end
endmodule

`default_nettype wire
