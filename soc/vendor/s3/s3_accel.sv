// The S3 Trio64V+'s graphics engine (docs/M7.md): the 8514/A-style
// drawing engine as 86Box has it (vid_s3.c: s3_accel_out_fifo,
// s3_accel_start), in 8- and 16-bit colour, a pixel at a time.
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
// WRT_MASK, the scissors, the colour compare (MULT_MISC bit 8). Not yet:
// short-stroke vectors, polygons, reads through the pixel transfer, 24-
// and 32-bit colour, the source and destination bases (1 MB).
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
    logic [15:0] bkgd_color, frgd_color, wrt_mask, rd_mask, color_cmp;
    logic  [7:0] bkgd_mix, frgd_mix, advfunc, subsys_stat;
    logic [15:0] subsys_cntl;
    logic [11:0] mf [0:15];             // the multifunction registers
    logic [15:0] mf_cntl;               // BEE8h as written

    // The pixel size (bytes), the screen width (CR50, CR31 bit 1)
    // Register quasi-static display-mode px16/pitch locally to cut s3_cr -> DSP48E2 -> m_wd/CE (-1.17 ns!)
    wire         px16_c = cr50[5:4] == 2'd1;
    logic [12:0] pitch_c;
    logic        px16;
    logic [12:0] pitch;                 // bytes a line (registered)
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
        pitch_c = px16_c ? {w, 1'b0} : {1'b0, w};
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            px16  <= 1'b0;
            pitch <= 13'd1024;
        end else begin
            px16  <= px16_c;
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

    typedef enum logic [3:0] {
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
        E_BLT_RD0,      // v6.4: 64-bit BitBLT low source row read
        E_BLT_RD1,      // v6.4: 64-bit BitBLT high source row read (funnel shift)
        E_BLT_WR        // v6.4: 64-bit BitBLT / Solid Fill streaming write
    } estate_t;
    estate_t st;

    logic [63:0] blt_lo_q;              // low 64-bit row for unaligned funnel-shifted BitBLT
    logic  [2:0] blt_sh_q;              // source byte alignment offset (0..7)
    logic        blt_is_fill_q;         // 1 = streaming solid fill, 0 = streaming BitBLT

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
    logic [15:0] src_dat, dst_dat, old_dst;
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
    wire [15:0] pmask = px16 ? 16'hffff : 16'h00ff;

    // The scissors (top, left, bottom, right); MULT_MISC bit 5: outside
    // them instead
    function automatic logic in_clip(logic [11:0] x, logic [11:0] y);
        return (x >= mf[2] && x <= mf[4] && y >= mf[1] && y <= mf[3]) != mf[14][5];
    endfunction

    // A pixel's byte address
    function automatic logic [21:0] px_addr(logic [11:0] x, logic [11:0] y);
        return 22'(y * pitch) + (px16 ? {9'd0, x, 1'b0} : {10'd0, x});
    endfunction

    // The mixes (86Box's MIX_READ)
    function automatic logic [15:0] mix_fn(logic [3:0] f, logic [15:0] s, logic [15:0] d);
        case (f)
        4'h0: return ~d;
        4'h1: return 16'h0000;
        4'h2: return 16'hffff;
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
    wire [15:0] cpu_px = px16 ? cpu_dat[15:0] : {8'd0, cpu_dat[7:0]};
    // (the destination of this pixel: the position for lines and
    // rectangles, the destination for BitBLT and patterns)
    wire        two = op == 3'd6 || op == 3'd7;
    wire [11:0] px_x = two ? dx : cx;
    wire [11:0] px_y = two ? dy : cy;
    // (the source: the position for BitBLT; for patterns, its 8 x 8 cell)
    wire [21:0] src_a = op == 3'd7 ? pattern + px_addr({9'd0, cx[2:0]}, {9'd0, cy[2:0]}) : px_addr(cx, cy);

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
    // Register writes (a byte at port p)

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
        16'ha2e8: bkgd_color[7:0] <= v;
        16'ha2e9: bkgd_color[15:8] <= v;
        16'ha6e8: frgd_color[7:0] <= v;
        16'ha6e9: frgd_color[15:8] <= v;
        16'haae8: wrt_mask[7:0] <= v;
        16'haae9: wrt_mask[15:8] <= v;
        16'haee8: rd_mask[7:0] <= v;
        16'haee9: rd_mask[15:8] <= v;
        16'hb2e8: color_cmp[7:0] <= v;
        16'hb2e9: color_cmp[15:8] <= v;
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
        16'h8124: return 16'ha6e8 | 16'(p[0]);
        16'h8128: return 16'haae8 | 16'(p[0]);
        16'h812c: return 16'haee8 | 16'(p[0]);
        16'h8130: return 16'hb2e8 | 16'(p[0]);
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
            m_be <= wc_be; \
            m_wd <= wc_data; \
            ret <= r; \
            st <= E_FLUSH; \
        end

    // Into the row being gathered: pixel value v at address a
    `define S3_GATHER(a, v) \
        begin \
            if (px16) begin \
                wc_data[16 * (a[2:1]) +: 16] <= (v); \
                wc_be[2 * (a[2:1]) +: 2] <= 2'b11; \
            end else begin \
                wc_data[8 * (a[2:0]) +: 8] <= 8'(v); \
                wc_be[a[2:0]] <= 1'b1; \
            end \
            wc_valid <= 1; \
            wc_row <= (a[21:3]); \
            px_wr <= 1; \
        end

    // The pixel at address a of a row; a read the cached row has
    function automatic logic [15:0] row_px(logic [63:0] row, logic [21:0] a);
        return px16 ? row[16 * a[2:1] +: 16] : {8'd0, row[8 * a[2:0] +: 8]};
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
            blt_is_fill_q <= 1'b0;
            cmd <= 0;
            advfunc <= 0;
            subsys_stat <= 0;
            subsys_cntl <= 0;
            frgd_mix <= 0;
            bkgd_mix <= 0;
            wrt_mask <= 16'hffff;
            rd_mask <= 16'hffff;
            for (int i = 0; i < 16; i++)
                mf[i] <= 0;
            mf[3] <= 12'hfff;
            mf[4] <= 12'hfff;
        end else
            case (st)
            E_IDLE, E_WAIT:
                // (f_pop pulses: the FIFO's head moves the clock after)
                if (wc_valid)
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
                cpu_in <= 0;
                mix_dat <= 32'hffffffff;
                cpu_dat <= 0;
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
                if (bt[39] && batch_i < 3'd4) begin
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
                logic [21:0] fa, dst_a;
                logic [11:0] fstep;
                logic        fill_fast_ok, blt_fast_ok;
                fa    = px_addr(cx, cy);
                dst_a = px_addr(dx, dy);
                fstep = px16 ? 12'd4 : 12'd8;
                fg <= (mix_dat & mix_mask) != 0;
                fill_fast_ok = (op == 3'd2) && !cmd_cpu && !cpu_in && draw && dir_x &&
                               (pix_sel == 2'd0) && !mf[14][8] && !mf[14][5] &&
                               ((wrt_mask & pmask) == pmask) &&
                               (frgd_mix[6:5] == 2'd0 || frgd_mix[6:5] == 2'd1) &&
                               (frgd_mix[3:0] == 4'h1 || frgd_mix[3:0] == 4'h2 ||
                                frgd_mix[3:0] == 4'h4 || frgd_mix[3:0] == 4'h7) &&
                               (fa[2:0] == 3'd0) && (sx >= {1'b0, fstep}) &&
                               in_clip(cx, cy) && (cx <= (12'hFFF - fstep)) &&
                               ((cx + fstep - 12'd1) <= mf[4]);
                // v6.4: 64-bit (8-byte) aligned & funnel-shifted Screen-to-Screen SRCCOPY BitBLT!
                blt_fast_ok  = (op == 3'd6) && !cmd_cpu && !cpu_in && draw && dir_x &&
                               (pix_sel == 2'd0) && !mf[14][8] && !mf[14][5] &&
                               ((wrt_mask & pmask) == pmask) &&
                               (frgd_mix[6:5] == 2'd3) && (frgd_mix[3:0] == 4'h7) &&
                               (dst_a[2:0] == 3'd0) && (sx >= {1'b0, fstep}) &&
                               in_clip(dx, dy) && (cx <= (12'hFFF - fstep)) && (dx <= (12'hFFF - fstep)) &&
                               ((dx + fstep - 12'd1) <= mf[4]) &&
                               !(dst_a[21:3] == fa[21:3]) &&
                               !((fa[2:0] != 3'd0) && (dst_a[21:3] == (fa[21:3] + 19'd1)));
                if (fill_fast_ok) begin
                    if (wc_valid) begin
                        `S3_FLUSH(E_PIX)
                    end else begin
                        logic [15:0] fs, fc;
                        logic [63:0] frow;
                        fs = (frgd_mix[6:5] == 2'd0) ? (bkgd_color & pmask) : (frgd_color & pmask);
                        fc = mix_fn(frgd_mix[3:0], fs, 16'd0) & pmask;
                        frow = px16 ? {4{fc[15:0]}} : {8{fc[7:0]}};
                        m_req         <= 1;
                        m_we          <= 1;
                        m_a           <= {fa[21:3], 3'b000};
                        m_be          <= 8'hFF;
                        m_wd          <= frow;
                        blt_lo_q      <= frow;
                        blt_is_fill_q <= 1'b1;
                        wc_valid      <= 1;
                        wc_row        <= fa[21:3];
                        wc_be         <= 8'hFF;
                        wc_data       <= frow;
                        cx            <= cx + fstep;
                        dx            <= dx + fstep;
                        sx            <= sx - {1'b0, fstep};
                        st            <= E_BLT_WR;
                    end
                end else if (blt_fast_ok) begin
                    if (wc_valid) begin
                        `S3_FLUSH(E_PIX)
                    end else begin
                        blt_sh_q      <= fa[2:0];
                        blt_is_fill_q <= 1'b0;
                        if (rc_hit(fa)) begin
                            if (fa[2:0] == 3'd0) begin
                                m_req    <= 1;
                                m_we     <= 1;
                                m_a      <= {dst_a[21:3], 3'b000};
                                m_be     <= 8'hFF;
                                m_wd     <= rc_data;
                                wc_valid <= 1;
                                wc_row   <= dst_a[21:3];
                                wc_be    <= 8'hFF;
                                wc_data  <= rc_data;
                                cx       <= cx + fstep;
                                dx       <= dx + fstep;
                                sx       <= sx - {1'b0, fstep};
                                st       <= E_BLT_WR;
                            end else begin
                                blt_lo_q <= rc_data;
                                m_req    <= 1;
                                m_we     <= 0;
                                m_a      <= {fa[21:3] + 19'd1, 3'b000};
                                st       <= E_BLT_RD1;
                            end
                        end else begin
                            m_req <= 1;
                            m_we  <= 0;
                            m_a   <= {fa[21:3], 3'b000};
                            st    <= E_BLT_RD0;
                        end
                    end
                end else if (!in_clip(px_x, px_y))
                    st <= E_NEXT;
                else if (two && (vram_mask || ((mix_dat & mix_mask) != 0 ? frgd_mix[6:5] : bkgd_mix[6:5]) == 2'd3)) begin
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
                    logic [15:0] px;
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
                if (need_dst && wc_valid && wc_row == 19'(px_addr(px_x, px_y) >> 3))
                    `S3_FLUSH(E_DST)
                else begin
                logic [15:0] s;
                case (src_sel)
                2'd0: s = bkgd_color & pmask;
                2'd1: s = frgd_color & pmask;
                2'd2: s = cpu_px;
                default: s = two ? (vram_mask ? 16'(((src_dat & rd_mask & pmask) == (rd_mask & pmask))) : src_dat)
                                 : 16'd0;
                endcase
                src_dat <= s;
                w_a <= px_addr(px_x, px_y);
                if (mf[14][8] && ((s == (color_cmp & pmask)) != mf[14][7]))
                    st <= E_NEXT;       // (compare: not updated)
                else if (!need_dst) begin
                    // (into the row at once when it is the one gathered)
                    logic [21:0] a;
                    a = px_addr(px_x, px_y);
                    old_dst <= 0;
                    dst_dat <= mix_fn(mix_f, s, 16'd0);
                    if ((draw || op == 3'd1) && !(op == 3'd1 && cmd[3] && cmd[2] && sy == 0) &&
                        (!wc_valid || wc_row == a[21:3])) begin
                        `S3_GATHER(a, mix_fn(mix_f, s, 16'd0) & pmask)
                        st <= E_NEXT;
                    end else
                        st <= E_WR;
                end else begin
                    m_req <= !rc_hit(px_addr(px_x, px_y));
                    m_we <= 0;
                    m_a <= px_addr(px_x, px_y);
                    st <= E_DSTW;
                end
                end
            E_DSTW:
                if (!m_req || m_ack) begin
                    logic [15:0] px;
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
                // The write (lines always; the others with CMD bit 4; radial
                // lines' last pixel off with CMD bit 2), into the row
                if (!(draw || op == 3'd1) || op == 3'd1 && cmd[3] && cmd[2] && sy == 0)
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
                    // (the cached row: the bytes written)
                    if (rc_row == wc_row)
                        for (int i = 0; i < 8; i++)
                            if (wc_be[i])
                                rc_data[8 * i +: 8] <= wc_data[8 * i +: 8];
                    st <= ret;
                end
            E_BLT_RD0:
                if (m_ack) begin
                    logic [21:0] dst_a;
                    logic [11:0] fstep;
                    dst_a = px_addr(dx, dy);
                    fstep = px16 ? 12'd4 : 12'd8;
                    rc_valid <= 1;
                    rc_row   <= m_a[21:3];
                    rc_data  <= m_rd;
                    if (blt_sh_q == 3'd0) begin
                        m_req    <= 1;
                        m_we     <= 1;
                        m_a      <= {dst_a[21:3], 3'b000};
                        m_be     <= 8'hFF;
                        m_wd     <= m_rd;
                        wc_valid <= 1;
                        wc_row   <= dst_a[21:3];
                        wc_be    <= 8'hFF;
                        wc_data  <= m_rd;
                        cx       <= cx + fstep;
                        dx       <= dx + fstep;
                        sx       <= sx - {1'b0, fstep};
                        st       <= E_BLT_WR;
                    end else begin
                        blt_lo_q <= m_rd;
                        m_req    <= 1;
                        m_we     <= 0;
                        m_a      <= {m_a[21:3] + 19'd1, 3'b000};
                        st       <= E_BLT_RD1;
                    end
                end
            E_BLT_RD1:
                if (m_ack) begin
                    logic [21:0]  dst_a;
                    logic [11:0]  fstep;
                    logic [127:0] pair_v;
                    logic [63:0]  shifted;
                    dst_a   = px_addr(dx, dy);
                    fstep   = px16 ? 12'd4 : 12'd8;
                    pair_v  = {m_rd, blt_lo_q} >> {blt_sh_q, 3'b000};
                    shifted = pair_v[63:0];
                    // Cache high source row -> next 8-byte chunk hits rc_hit in 0 cycles!
                    rc_valid <= 1;
                    rc_row   <= m_a[21:3];
                    rc_data  <= m_rd;
                    m_req    <= 1;
                    m_we     <= 1;
                    m_a      <= {dst_a[21:3], 3'b000};
                    m_be     <= 8'hFF;
                    m_wd     <= shifted;
                    wc_valid <= 1;
                    wc_row   <= dst_a[21:3];
                    wc_be    <= 8'hFF;
                    wc_data  <= shifted;
                    cx       <= cx + fstep;
                    dx       <= dx + fstep;
                    sx       <= sx - {1'b0, fstep};
                    st       <= E_BLT_WR;
                end
            E_BLT_WR:
                if (m_ack) begin
                    logic [21:0] fa, dst_a;
                    logic [11:0] fstep;
                    logic        cont_fill, cont_blt;
                    fa    = px_addr(cx, cy);
                    dst_a = px_addr(dx, dy);
                    fstep = px16 ? 12'd4 : 12'd8;
                    if (rc_valid && (rc_row == wc_row))
                        rc_data <= wc_data;
                    cont_fill = blt_is_fill_q && (fa[2:0] == 3'd0) && (sx >= {1'b0, fstep}) &&
                                in_clip(cx, cy) && (cx <= (12'hFFF - fstep)) && ((cx + fstep - 12'd1) <= mf[4]);
                    cont_blt  = !blt_is_fill_q && (dst_a[2:0] == 3'd0) && (sx >= {1'b0, fstep}) &&
                                in_clip(dx, dy) && (cx <= (12'hFFF - fstep)) && (dx <= (12'hFFF - fstep)) &&
                                ((dx + fstep - 12'd1) <= mf[4]) &&
                                !(dst_a[21:3] == fa[21:3]) &&
                                !((fa[2:0] != 3'd0) && (dst_a[21:3] == (fa[21:3] + 19'd1)));
                    if (cont_fill) begin
                        // Direct back-to-back 64-bit solid fill (skips E_PIX -> 2 cyc / 8B!)
                        m_req    <= 1;
                        m_we     <= 1;
                        m_a      <= {fa[21:3], 3'b000};
                        m_be     <= 8'hFF;
                        m_wd     <= blt_lo_q;
                        wc_valid <= 1;
                        wc_row   <= fa[21:3];
                        wc_be    <= 8'hFF;
                        wc_data  <= blt_lo_q;
                        cx       <= cx + fstep;
                        dx       <= dx + fstep;
                        sx       <= sx - {1'b0, fstep};
                        st       <= E_BLT_WR;
                    end else if (cont_blt) begin
                        // Direct back-to-back 64-bit BitBLT (skips E_PIX -> 1 read + 1 write / 8B!)
                        wc_valid <= 0;
                        wc_be    <= 0;
                        blt_sh_q <= fa[2:0];
                        if ((fa[2:0] != 3'd0) && rc_hit(fa)) begin
                            blt_lo_q <= rc_data;
                            m_req    <= 1;
                            m_we     <= 0;
                            m_a      <= {fa[21:3] + 19'd1, 3'b000};
                            st       <= E_BLT_RD1;
                        end else begin
                            m_req <= 1;
                            m_we  <= 0;
                            m_a   <= {fa[21:3], 3'b000};
                            st    <= E_BLT_RD0;
                        end
                    end else begin
                        m_req    <= 0;
                        wc_valid <= 0;
                        wc_be    <= 0;
                        st       <= E_PIX;
                    end
                end
            E_NEXT: begin
                // On: the mono bits, the CPU's pixels, the position
                logic [11:0] ncx, ncy, ndx, ndy;
                logic signed [12:0] nsx, nsy;
                logic signed [15:0] nerr;
                logic        row_end, done;
                ncx = cx;
                ncy = cy;
                ndx = dx;
                ndy = dy;
                nsx = sx;
                nsy = sy;
                nerr = err_term;
                row_end = 0;
                done = 0;
                mix_dat <= {mix_dat[30:0], 1'b1};
                cpu_dat <= px16 ? cpu_dat >> 16 : cpu_dat >> 8;
                if (op == 3'd1) begin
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
                    if (op == 3'd7)
                        ncx = {9'd0, dir_x ? cx[2:0] + 3'd1 : cx[2:0] - 3'd1};
                    else
                        ncx = dir_x ? cx + 1'b1 : cx - 1'b1;
                    ndx = dir_x ? dx + 1'b1 : dx - 1'b1;
                    nsx = sx - 1'b1;
                    if (nsx < 0) begin
                        row_end = 1;
                        nsx = 13'(maj_axis);
                        if (op == 3'd7)
                            ncx = {9'd0, dir_x ? ncx[2:0] - 3'(maj_axis + 1'b1) : ncx[2:0] + 3'(maj_axis + 1'b1)};
                        else
                            ncx = dir_x ? ncx - (maj_axis + 1'b1) : ncx + (maj_axis + 1'b1);
                        ndx = dir_x ? ndx - (maj_axis + 1'b1) : ndx + (maj_axis + 1'b1);
                        if (op == 3'd7)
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
                sx <= nsx;
                sy <= nsy;
                if (done) begin
                    // The registers left where the command ended
                    if (op == 3'd6 || op == 3'd7) begin
                        destx_distp <= 16'(ndx);
                        desty_axstp <= 16'(ndy);
                    end else begin
                        cur_x <= ncx;
                        cur_y <= ncy;
                    end
                    running <= 0;
                    cpu_in <= 0;
                    st <= E_IDLE;
                end else if (cpu_in && (row_end && op != 3'd1 || count == 6'd1)) begin
                    // The batch done (a row's end drops the rest of it)
                    if (op == 3'd2 && row_end) begin
                        cur_x <= ncx;
                        cur_y <= ncy;
                    end
                    st <= E_BATCH;
                end else begin
                    if (cpu_in)
                        count <= count - 1'b1;
                    st <= E_PIX;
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
        4'd5: w = wrt_mask;
        4'd6: w = frgd_color;
        4'd7: w = {4'(st), mf[1]};
        4'd8: w = {4'd0, mf[2]};
        4'd9: w = {4'd0, mf[3]};
        4'd10: w = {4'd0, mf[4]};
        4'd11: w = {4'd0, mf[10]};
        4'd12: w = {4'd0, mf[14]};
        4'd13: w = {advfunc, cr50};
        4'd14: w = {3'd0, pitch};
        default: w = {4'd0, cur_y};
        endcase
        dbg_q = dbg_a[0] ? w[15:8] : w[7:0];
    end

    // ---------------------------------------------------------------------
    // Reads

    assign busy = running || !f_empty || st != E_IDLE || wc_valid;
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
        16'ha6e8: return frgd_color[7:0];
        16'ha6e9: return frgd_color[15:8];
        16'haae8: return wrt_mask[7:0];
        16'haae9: return wrt_mask[15:8];
        16'haee8: return rd_mask[7:0];
        16'haee9: return rd_mask[15:8];
        16'hb2e8: return color_cmp[7:0];
        16'hb2e9: return color_cmp[15:8];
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
