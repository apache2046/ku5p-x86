// SPDX-License-Identifier: GPL-3.0-or-later. From kr260-pc (github.com/the-parts-bin/kr260-pc, rtl/video/s3/s3_trio64.sv), changed here. The S3 Trio64V+ (86C765) as a PCI card (docs/M7.md of kr260-pc): its VGA core
// (with the S3's extended registers) is ega.sv with S3 = 1, S3_MB megabytes of
// video memory (4 on the board); here its PCI function, its decode of memory, the CPU's accesses
// a doubleword at a time.
//
// Configuration space (as 86Box's s3_pci_read/write for the Trio64V+):
// 5333:8811, revision 40h, class 030000h (a VGA); the command register's
// I/O, memory and palette snoop bits; BAR0 64 MB of memory, its top byte
// CR59 (one register: writes of either set both); the expansion ROM BAR,
// 64K (the machine's option ROM answers it: rom_hit); interrupt pin A.
//
// The memory it decodes (with the command register's memory bit):
//   A0000-BFFFF  the VGA's window (as the graphics controller maps it;
//                not while the linear framebuffer is on at more than 64K)
//   BAR0         the linear framebuffer (CR58 bit 4; its size CR58 bits
//                0-1: 64K (none: the window), 1, 2, 4 MB; 1 MB of memory
//                repeats in it), at the BAR's base
// A cycle (req until done) is up to four bytes (be), each through the
// VGA's graphics controller in turn; its I/O ports (3B0-3DF, with the I/O
// bit) are the board's byte sub-cycles, as for the ISA VGA.
`default_nettype none

module s3_trio64 #(
    parameter real CLK_HZ = 57.272727e6,
    parameter int S3_MB = 1             // 4: the memory past 1 MB in DDR (vr_*)
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         dce25,
    input  wire         dce28,

    // I/O: the board's byte sub-cycles (3B0-3DF)
    input  wire         io_wr,
    input  wire         io_rd,
    input  wire   [9:0] io_a,
    input  wire   [7:0] io_wdata,
    output logic  [7:0] io_rdata,
    output logic        io_sel,

    // Configuration space: the chipset's accesses of this function, a byte
    // each (cfg_wr a pulse)
    input  wire         cfg_wr,
    input  wire   [7:0] cfg_a,
    input  wire   [7:0] cfg_wdata,
    output logic  [7:0] cfg_q,

    // Memory or I/O (is_io: the engine's ports): the cycle's address
    // (mem_hit: the card's), the access
    input  wire         is_io,
    input  wire  [31:0] mem_addr,
    output logic        mem_hit,
    output logic        rom_hit,        // the expansion ROM's
    input  wire         req,            // held until done
    input  wire         we,
    input  wire   [3:0] be,
    input  wire  [31:0] wdata,
    output logic        done,
    output logic [31:0] rdata,

    output logic        irq,

    // Every write of video memory, for the DDR's copy (s3_vram_mirror):
    // nothing that writes starts without vm_room
    output logic        vm_go,
    output logic [18:0] vm_row,
    output logic  [7:0] vm_be,
    output logic [63:0] vm_wd,
    input  wire         vm_room,
    // A read past 1 MB, by row, the CPU's or the engine's (vr_req until
    // vr_done, after the writes before it)
    output logic        vr_req,
    output logic [18:0] vr_row,
    input  wire  [63:0] vr_q,
    input  wire         vr_done,
    // S3: the display past 1 MB (s3_scanout)
    output logic        sc_go,
    output logic        sc_cur,
    output logic [21:4] sc_cur_line,
    output logic [21:4] sc_line,
    output logic  [8:0] sc_beats,
    output logic        sc_bank,
    output logic        sc_start,
    input  wire         sc_wr,
    input  wire   [8:0] sc_a,
    input  wire         sc_cur_wr,
    input  wire [127:0] sc_d,
    // The overlay's lines (the data on sc_a, sc_d)
    output logic        ov_go,
    output logic [21:4] ov_line,
    output logic  [8:0] ov_beats,
    output logic        ov_bank,
    input  wire         ov_wr,

    // The raster
    output logic        il_on, il_field,
    output logic [24:0] cur_pos,          // hardware cursor: on, column, row
    output logic        ce,
    output logic        hs,
    output logic        vs,
    output logic        blank, active,
    output logic [23:0] rgb,

    input  wire   [7:0] dbg_a,
    output logic  [7:0] dbg_q,

    // v6.3: Pure-FF 64-bit Write-Combining Posted LFB Drain Port
    output logic        lfb_wc_en_q,
    output logic  [5:0] lfb_wc_bar_hi_q,
    input  wire         wc_req,
    input  wire  [18:0] wc_row,
    input  wire   [7:0] wc_be,
    input  wire  [63:0] wc_data,
    output logic        wc_ack,
    // Posted writes into the window at A0000-BFFFF. win_post: they may be posted (the VGA's memory, no engine registers there); win_lin: the
    // window is the 64K bank win_bank of video memory (then wc_row, wc_be are the linear ones). wc_vga: a write as the CPU made it, for the VGA to
    // do byte by byte: wc_row[14:0] the address bits 16-2, wc_be[3:0], wc_data[31:0]; wc_busy: it is not finished yet.
    // eng_post: writes to the engine's registers behind the linear frame buffer may be posted; wc_eng: such a write, wc_row[13:0] its address bits 15-2
    output logic        win_post, win_lin,
    output logic  [5:0] win_bank,
    output logic        eng_post,
    input  wire         wc_vga = 1'b0,
    input  wire         wc_eng = 1'b0,
    output logic        wc_busy,

    // Line reads of the frame buffer: lr_go is held until lr_ack; then 4 rows of 8 bytes, beginning with lr_row, ascending modulo 4
    input  wire         lr_go = 1'b0,
    input  wire  [18:0] lr_row = 19'd0,
    output logic        lr_ack,
    output logic        lr_v,
    output logic [63:0] lr_q
);
    // ---------------------------------------------------------------------
    // Configuration space

    logic  [7:0] cmd;                   // command: I/O, memory, palette snoop
    logic [31:0] rom_bar;               // bit 0 enable, 31:16 the address
    logic  [7:0] int_line;
    logic [31:0] s3_map;                // CR59, CR5A, CR58, CR53
    wire   [7:0] cr59 = s3_map[31:24];

    always_comb
        case (cfg_a)
        8'h00: cfg_q = 8'h33;
        8'h01: cfg_q = 8'h53;
        8'h02: cfg_q = 8'h11;
        8'h03: cfg_q = 8'h88;
        8'h04: cfg_q = cmd;
        8'h06: cfg_q = 8'h00;
        8'h07: cfg_q = 8'h02;           // medium DEVSEL timing
        8'h08: cfg_q = 8'h40;
        8'h0b: cfg_q = 8'h03;           // display controller, VGA
        8'h13: cfg_q = cr59 & 8'hfc;    // BAR0: 64 MB, memory
        8'h30: cfg_q = {7'd0, rom_bar[0]};
        8'h32: cfg_q = rom_bar[23:16];
        8'h33: cfg_q = rom_bar[31:24];
        8'h3c: cfg_q = int_line;
        8'h3d: cfg_q = 8'h01;           // INTA#
        default: cfg_q = 8'h00;
        endcase

    always_ff @(posedge clk)
        if (rst) begin
            cmd <= 8'h00;
            rom_bar <= 0;
            int_line <= 0;
        end else if (cfg_wr)
            case (cfg_a)
            8'h04: cmd <= cfg_wdata & 8'h27;
            8'h30: rom_bar[0] <= cfg_wdata[0];
            8'h32: rom_bar[23:16] <= cfg_wdata;
            8'h33: rom_bar[31:24] <= cfg_wdata;
            8'h3c: int_line <= cfg_wdata;
            default: ;
            endcase

    // ---------------------------------------------------------------------
    // Decode

    wire  [7:0] cr58 = s3_map[15:8];
    wire        io_on = cmd[0];
    wire        mem_on = cmd[1];
    // The linear framebuffer: on at more than 64K, at the BAR's base
    wire        lfb_on = cr58[4] && cr58[1:0] != 0;
    logic [31:20] lfb_mask;
    always_comb
        case (cr58[1:0])
        2'd1:    lfb_mask = 12'hfff;    // 1 MB
        2'd2:    lfb_mask = 12'hffe;    // 2 MB
        default: lfb_mask = 12'hffc;    // 4 MB
        endcase
    wire        lfb_hit = mem_on && lfb_on && cr59[7:2] != 0 &&
                          (mem_addr[31:20] & lfb_mask) == {cr59[7:2], 6'd0};
    // The engine's MMIO: CR53 bit 4 at A0000 (64K; bit 5: B8000, 32K), CR53
    // bit 3 (the new MMIO) at the BAR's base + 16 MB (128K); the offsets
    // below 8000h its pixel transfer, from 8000h its registers by port
    wire  [7:0] cr53 = s3_map[7:0];
    wire        old_mmio = mem_on && cr53[4] &&
                           (cr53[5] ? mem_addr[31:15] == 17'h00017 : mem_addr[31:16] == 16'h000a);
    wire        new_mmio = mem_on && cr53[3] && cr59[7:2] != 0 &&
                           mem_addr[31:17] == {cr59[7:2], 9'h080};
    wire        mmio_hit = !is_io && (old_mmio || new_mmio && !mem_addr[16]);
    // With the new MMIO, the VGA's ports at 83B0h-83DFh (the DirectDraw
    // driver waits for the retrace at 83DAh, and writes 83C4h and 83D4h)
    wire        vio_hit = mmio_hit && cr53[3] && mem_addr[15:8] == 8'h83 &&
                          (mem_addr[7:4] == 4'hb || mem_addr[7:4] == 4'hc || mem_addr[7:4] == 4'hd);
    logic       win_sel;                // the VGA decodes the window's address
    wire        win_hit = mem_on && !lfb_on && !(cr53[4] && !cr53[5]) && mem_addr[31:20] == 0 && win_sel;
    // Its ports: 82E8h-FEEBh (CR40 bit 0 on), 42E8h, 4AE8h
    logic [7:0] cr40;
    wire        eng_io = is_io && io_on &&
                         (mem_addr[15] && mem_addr[9:2] == 8'hba && cr40[0] ||
                          mem_addr[15:2] == 14'(16'h42e8 >> 2) || mem_addr[15:2] == 14'(16'h4ae8 >> 2));
    assign mem_hit = !is_io && (lfb_hit || win_hit) || mmio_hit || eng_io;
    assign rom_hit = !is_io && mem_on && rom_bar[0] && mem_addr[31:16] == rom_bar[31:16];

    // ---------------------------------------------------------------------
    // The graphics engine (rtl/video/s3/s3_accel.sv)

    logic [31:0] s3_cfg;                // CR50, CR40, CR31, CR3A
    logic  [7:0] v_dbg, e_dbg;          // the VGA's debug peek, the engine's
    logic        e_wvalid, e_wready, e_wpix, e_rready, e_rdone;
    logic [15:0] e_port;
    logic  [3:0] e_be;
    logic [31:0] e_wdata, e_rq;
    logic        em_req, em_we, em_ack, e_busy, e_bus32;
    logic [21:0] em_a;
    wire  [21:0] em_m = S3_MB > 1 ? em_a : {2'd0, em_a[19:0]};
    logic [63:0] em_rd;
    logic  [7:0] em_be;
    logic [63:0] em_wd;
    s3_accel accel (
        .clk(clk), .rst(rst),
        .cr50(s3_cfg[31:24]), .cr31_b1(s3_cfg[9]), .cr53_b3(cr53[3]), .enh(s3_cfg[4]),
        .w_valid(e_wvalid), .w_ready(e_wready), .w_pix(e_wpix), .w_port(e_port), .w_be(e_be),
        .w_data(e_wdata),
        .r_port(e_port), .r_ready(e_rready), .r_q(e_rq), .r_done(e_rdone),
        .m_req(em_req), .m_we(em_we), .m_a(em_a), .m_be(em_be), .m_wd(em_wd), .m_ack(em_ack), .m_rd(em_rd),
        .busy(e_busy), .bus32(e_bus32), .dbg_a(dbg_a[4:0]), .dbg_q(e_dbg)
    );
    assign cr40 = s3_cfg[23:16];

    // ---------------------------------------------------------------------
    typedef enum logic [3:0] { S_IDLE, S_BYTE, S_READ, S_DONE, S_ENG, S_VIO, S_VRD, S_LFB_RD1, S_LFB_RD2, S_LFB_VR, S_LR, S_LRV, S_POST } state_t;
    state_t     st;

    // The streams processor's registers (MMIO 8180h-81FFh): written at once, not through the engine's FIFO. sp_ram has
    // them all for reads
    wire         sp_hit = mmio_hit && mem_addr[15:7] == 9'h103;
    wire         sp_we = st == S_IDLE && req && !done && sp_hit && we;
    wire   [4:0] sp_i = mem_addr[6:2];
    (* ram_style = "distributed" *) logic [31:0] sp_ram [0:31];
    logic  [2:0] sp_fmt;                // 8180h bits 26-24: the primary stream's format
    logic [21:0] sp_fb0, sp_fb1;        // 81C0h, 81C4h: its two buffers
    logic [11:0] sp_stride;             // 81C8h
    logic        sp_sel;                // 81CCh bit 0: the one shown
    // The secondary stream's (s3_overlay)
    logic        sp_ssel;               // 81CCh bit 1
    logic [31:0] sp_sctl, sp_shs, sp_key;
    logic  [2:0] sp_mode;
    logic [21:0] sp_sfb0, sp_sfb1;
    logic [11:0] sp_sstr, sp_vacc;
    logic [10:0] sp_k1v, sp_k2v;
    logic [31:0] sp_ppos, sp_spos, sp_ssiz;
    function automatic logic [31:0] sp_mrg(logic [31:0] o);
        for (int b = 0; b < 4; b++)
            sp_mrg[8 * b +: 8] = be[b] ? wdata[8 * b +: 8] : o[8 * b +: 8];
    endfunction
    always_ff @(posedge clk) begin
        if (sp_we)
            for (int b = 0; b < 4; b++)
                if (be[b])
                    sp_ram[sp_i][8 * b +: 8] <= wdata[8 * b +: 8];
        if (rst) begin
            sp_fmt <= 0;
            sp_fb0 <= 0;
            sp_fb1 <= 0;
            sp_stride <= 0;
            sp_sel <= 0;
            sp_ssel <= 0;
            sp_sctl <= 0;
            sp_shs <= 0;
            sp_key <= 0;
            sp_mode <= 3'd1;            // (nothing over the picture)
            sp_sfb0 <= 0;
            sp_sfb1 <= 0;
            sp_sstr <= 0;
            sp_vacc <= 0;
            sp_k1v <= 0;
            sp_k2v <= 0;
            sp_ppos <= 0;
            sp_spos <= 0;
            sp_ssiz <= 0;
        end else if (sp_we)
            case (sp_i)
            5'h00: if (be[3]) sp_fmt <= wdata[26:24];
            5'h10: sp_fb0 <= 22'(sp_mrg(32'(sp_fb0)));
            5'h11: sp_fb1 <= 22'(sp_mrg(32'(sp_fb1)));
            5'h12: sp_stride <= 12'(sp_mrg(32'(sp_stride)));
            5'h13: if (be[0]) {sp_ssel, sp_sel} <= wdata[1:0];
            5'h01: sp_key <= sp_mrg(sp_key);
            5'h04: sp_sctl <= sp_mrg(sp_sctl);
            5'h06: sp_shs <= sp_mrg(sp_shs);
            5'h08: if (be[3]) sp_mode <= wdata[26:24];
            5'h14: sp_sfb0 <= 22'(sp_mrg(32'(sp_sfb0)));
            5'h15: sp_sfb1 <= 22'(sp_mrg(32'(sp_sfb1)));
            5'h16: sp_sstr <= 12'(sp_mrg(32'(sp_sstr)));
            5'h18: sp_k1v <= 11'(sp_mrg(32'(sp_k1v)));
            5'h19: sp_k2v <= 11'(sp_mrg(32'(sp_k2v)));
            5'h1a: sp_vacc <= 12'(sp_mrg(32'(sp_vacc)));
            5'h1c: sp_ppos <= sp_mrg(sp_ppos);
            5'h1e: sp_spos <= sp_mrg(sp_spos);
            5'h1f: sp_ssiz <= sp_mrg(sp_ssiz);
            default: ;
            endcase
    end

    // ---------------------------------------------------------------------
    // The access: to the VGA a byte at a time (a write a clock; a read held
    // three clocks, the VGA's latency, then a clock off); to the engine
    // whole (a write into its FIFO when it has room, a read when ready)

    logic [1:0] lane;
    logic [3:0] left;                   // the bytes still to do
    logic       c_we, c_lin;
    assign e_rdone = st == S_ENG && !c_we && e_rready;
    logic [31:0] c_wdata;
    logic [19:2] c_a;
    logic [1:0] c_ah;                   // (linear: bits 21-20)
    logic [2:0] rd_cnt;
    logic       v_wr, v_rd;
    logic       p_wr, p_rd;             // the VGA's ports through the MMIO
    logic [9:0] p_a;
    logic [7:0] p_wdata;
    logic       v_io_sel;
    logic [7:0] v_q;
    logic       lfb_fast_ok;
    logic       lfb_eng_go;
    logic [18:0] lfb_eng_row;
    logic  [7:0] lfb_eng_be;
    logic [63:0] lfb_eng_wd;
    localparam bit BIG = S3_MB > 1;
    wire        lfb_fast_req = lfb_hit && lfb_fast_ok && !mmio_hit && !eng_io && (BIG || (mem_addr[21:20] == 2'd0));
    wire [18:0] lfb_row = {BIG ? mem_addr[21:20] : 2'd0, mem_addr[19:3]};
    // The engine's video memory accesses (between the CPU's): em_st 1 the
    // RAM's read or write, 2 the data, 3 a clock off
    logic [1:0] em_st;
    logic       eng_go;
    logic [63:0] eng_q;
    logic [21:0] em_a_r;
    logic        em_vr;                 // a read past 1 MB
    logic        v_vr_req, v_wait;
    logic [18:0] v_vr_row;
    logic        lf_vr;                 // a direct read past 1 MB
    assign vr_req = em_vr || v_vr_req || lf_vr;
    assign vr_row = em_vr ? em_a_r[21:3] : lf_vr ? lfb_eng_row : v_vr_row;
    // A doubleword pixel transfer through the 16-bit I/O port: its low
    // half kept for its high one (on the engine's 32-bit bus)
    logic        pt_half;
    logic [15:0] pt_lo;

    assign wc_ack = wc_req && (wc_eng ? (st == S_IDLE) && !req || (st == S_POST) :
                               ((st == S_IDLE) && !req && (em_st == 2'd0) && !eng_go || (st == S_POST) && wc_vga && !em_req) && vm_room);
    logic        c_post;                // the access is a posted write
    assign wc_busy = c_post;
    // (its registers only: not the VGA's ports and the streams processor's registers there)
    wire         lr_take = (st == S_IDLE) && !req && lr_go && !wc_req && (em_st == 2'd0) && !eng_go && !lfb_eng_go;
    task automatic take_post();
        c_we <= 1;
        c_lin <= 0;
        c_wdata <= wc_data[31:0];
        c_a <= {3'b101, wc_row[14:0]};
        c_ah <= 0;
        left <= wc_be[3:0];
        c_post <= 1;
        if (wc_eng) begin
            e_port <= {wc_row[13:0], 2'b00};
            e_be <= wc_be[3:0];
            e_wpix <= !wc_row[13];
            e_wdata <= wc_data[31:0];
            e_wvalid <= 1;
            pt_half <= 0;
            st <= S_ENG;
        end else
            st <= S_BYTE;
    endtask
    logic [18:0] lr_r;                  // the row asked for next
    logic  [2:0] lr_n;                  // rows still to ask for
    logic        lr_d1;                 // the RAM's row comes with the next clock

    always_ff @(posedge clk) begin
        done <= 0;
        v_wr <= 0;
        p_wr <= 0;
        em_ack <= 0;
        eng_go <= 0;
        lfb_eng_go <= 0;
        e_wvalid <= 0;
        lr_ack <= 0;
        lr_v <= 0;
        lr_d1 <= 0;
        if (lr_d1) begin
            lr_v <= 1;
            lr_q <= eng_q;
        end
        if (rst) begin
            lr_n <= 0;
            lr_r <= 0;
            st <= S_IDLE;
            v_rd <= 0;
            p_rd <= 0;
            em_st <= 0;
            em_vr <= 0;
            lf_vr <= 0;
            pt_half <= 0;
            lfb_eng_row <= 0;
            lfb_eng_be <= 0;
            lfb_eng_wd <= 0;
            lfb_wc_en_q <= 1'b0;
            lfb_wc_bar_hi_q <= 6'd0;
            win_post <= 1'b0;
            eng_post <= 1'b0;
            c_post <= 1'b0;
        end else begin
            win_post <= mem_on && !lfb_on && !cr53[4];
            eng_post <= mem_on && cr53[3] && cr59[7:2] != 0;
            lfb_wc_en_q <= mem_on && lfb_on && lfb_fast_ok && (cr59[7:2] != 6'd0) && (!BIG || cr58[1:0] == 2'd3);
            lfb_wc_bar_hi_q <= cr59[7:2];
            case (st)
            S_IDLE:
                if (wc_ack && (wc_vga || wc_eng))
                    take_post();
                else if (wc_ack) begin
                    // 1-cycle 64-bit Write-Combining LFB drain directly into 64b URAM!
                    lfb_eng_go  <= 1'b1;
                    lfb_eng_row <= wc_row;
                    lfb_eng_be  <= wc_be;
                    lfb_eng_wd  <= wc_data;
                end else if (lr_take) begin
                    lr_ack <= 1;
                    lr_r <= lr_row;
                    lr_n <= 3'd4;
                    st <= S_LR;
                end else
                // (the VGA's memory when the engine is not in an access of
                // its own, it waiting meanwhile; the engine's registers any
                // time)
                if (req && !done && (mmio_hit || eng_io || em_st == 0 && !eng_go && !lfb_eng_go && (!we || vm_room))) begin
                    c_we <= we;
                    c_lin <= lfb_hit;
                    c_wdata <= wdata;
                    c_a <= mem_addr[19:2];
                    c_ah <= mem_addr[21:20];
                    left <= be;
                    if (vio_hit)
                        st <= be == 0 ? S_DONE : S_VIO;
                    else if (sp_hit) begin
                        rdata <= sp_ram[sp_i];
                        st <= S_DONE;
                    end else if (mmio_hit || eng_io) begin
                        // The engine: its port (MMIO: the offset), a pixel
                        // transfer below 8000h or at E2E8h-E2EBh
                        logic [15:0] port;
                        logic        pix;
                        port = {mem_addr[15:2], 2'b00};
                        pix = (mmio_hit && !port[15]) || port[15:2] == 14'(16'he2e8 >> 2);
                        e_port <= port;
                        e_be <= be;
                        e_wpix <= pix;
                        e_wdata <= wdata;
                        if (we && pix && eng_io && e_bus32 && be == 4'b0011) begin
                            // (an I/O doubleword's low half: kept)
                            pt_lo <= wdata[15:0];
                            pt_half <= 1;
                            st <= S_DONE;
                        end else begin
                            if (we && pix && eng_io && be == 4'b1100 && pt_half) begin
                                e_be <= 4'hf;
                                e_wdata <= {wdata[31:16], pt_lo};
                            end
                            pt_half <= 0;
                            st <= S_ENG;
                        end
                    end else if (lfb_fast_req) begin
                        // Direct 32-bit LFB Fast Path onto 64-bit URAM port (1c WR / 3c RD!)
                        if (be == 4'd0) begin
                            done <= 1'b1;
                            st   <= S_IDLE;
                        end else if (we) begin
                            lfb_eng_go  <= 1'b1;
                            lfb_eng_row <= lfb_row;
                            lfb_eng_be  <= mem_addr[2] ? {be, 4'b0000} : {4'b0000, be};
                            lfb_eng_wd  <= {wdata, wdata};
                            done        <= 1'b1;
                            st          <= S_IDLE;
                        end else begin
                            lfb_eng_row <= lfb_row;
                            lfb_eng_be  <= 8'h00;
                            if (lfb_row[18:17] != 2'd0) begin
                                lf_vr <= 1'b1;
                                st    <= S_LFB_VR;
                            end else begin
                                lfb_eng_go <= 1'b1;
                                st         <= S_LFB_RD1;
                            end
                        end
                    end else
                        st <= be == 0 ? S_DONE : S_BYTE;
                end
            S_ENG:
                if (c_we) begin
                    if (e_wvalid && e_wready) begin
                        done <= !c_post;
                        st <= c_post ? S_POST : S_IDLE;
                    end else
                        e_wvalid <= 1;
                end else if (e_rready) begin
                    rdata <= e_rq;
                    done <= 1;
                    st <= S_IDLE;
                end
            S_BYTE: begin
                // The lowest byte left
                logic [1:0] l;
                l = left[0] ? 2'd0 : left[1] ? 2'd1 : left[2] ? 2'd2 : 2'd3;
                lane <= l;
                left[l] <= 0;
                if (c_we) begin
                    v_wr <= 1;
                    if ((left & ~(4'b0001 << l)) == 0)
                        st <= c_post ? S_POST : S_DONE;
                end else begin
                    v_rd <= 1;
                    rd_cnt <= 0;
                    st <= S_READ;
                end
            end
            // (a posted write's last byte is in the RAM's port: the next one follows at once)
            S_POST:
                if (wc_ack)
                    take_post();
                else begin
                    c_post <= 0;
                    st <= S_IDLE;
                end
            // The VGA's ports, the lowest byte first: a write a clock (the
            // index, then its data), a read held as the board's, then a
            // clock off (its side effects are on its first clock)
            S_VIO: begin
                logic [1:0] l;
                l = left[0] ? 2'd0 : left[1] ? 2'd1 : left[2] ? 2'd2 : 2'd3;
                lane <= l;
                left[l] <= 0;
                p_a <= {c_a[9:2], l};
                p_wdata <= c_wdata[8 * l +: 8];
                rd_cnt <= 0;
                if (c_we) begin
                    p_wr <= 1;
                    if ((left & ~(4'b0001 << l)) == 0)
                        st <= S_DONE;
                end else begin
                    p_rd <= 1;
                    st <= S_VRD;
                end
            end
            S_VRD: begin
                rd_cnt <= rd_cnt + 1'b1;
                if (rd_cnt == 3'd4) begin
                    rdata[8 * lane +: 8] <= v_io_sel ? io_rdata : 8'hff;
                    p_rd <= 0;
                    st <= left == 0 ? S_DONE : S_VIO;
                end
            end
            S_READ: begin
                if (!v_wait)
                    rd_cnt <= rd_cnt + 1'b1;
                if (rd_cnt == 3'd3 && !v_wait) begin
                    rdata[8 * lane +: 8] <= v_q;
                    v_rd <= 0;
                    st <= left == 0 ? S_DONE : S_BYTE;
                end
            end
            S_LFB_VR:
                if (vr_done) begin
                    lf_vr <= 1'b0;
                    rdata <= c_a[2] ? vr_q[63:32] : vr_q[31:0];
                    done  <= 1'b1;
                    st    <= S_IDLE;
                end
            S_LR:                       // (a line read: the next row)
                if (lr_n == 0) begin
                    if (!lfb_eng_go && !lr_d1)
                        st <= S_IDLE;
                end else begin
                    lfb_eng_row <= lr_r;
                    lfb_eng_be <= 8'h00;
                    if (lr_r[18:17] != 2'd0) begin
                        lf_vr <= 1'b1;
                        st <= S_LRV;
                    end else begin
                        lfb_eng_go <= 1'b1;
                        lr_r[1:0] <= lr_r[1:0] + 2'd1;
                        lr_n <= lr_n - 3'd1;
                    end
                end
            S_LRV:                      // (... past 1 MB)
                if (vr_done) begin
                    lf_vr <= 1'b0;
                    lr_v <= 1;
                    lr_q <= vr_q;
                    lr_r[1:0] <= lr_r[1:0] + 2'd1;
                    lr_n <= lr_n - 3'd1;
                    st <= S_LR;
                end
            S_LFB_RD1: begin
                // Cycle T+1: ega.sv latches cpu_row <= vram[lfb_eng_row] on posedge
                st <= S_LFB_RD2;
            end
            S_LFB_RD2: begin
                // Cycle T+2: eng_q holds valid 64-bit URAM row
                rdata <= c_a[2] ? eng_q[63:32] : eng_q[31:0];
                done  <= 1'b1;
                st    <= S_IDLE;
            end
            default: begin
                done <= 1;
                st <= S_IDLE;
            end
            endcase

            if (st == S_LR && lfb_eng_go)
                lr_d1 <= 1;

            // The engine's memory: while the CPU's accesses are not at the
            // VGA (idle, or at the engine itself)
            case (em_st)
            2'd0:
                if (em_req && (!em_we || vm_room) && !lfb_eng_go && !wc_ack && !lr_take && (st == S_ENG || st == S_IDLE && !(req && !done && !mmio_hit && !eng_io))) begin
                    em_a_r <= em_m;
                    if (!em_we && em_m[21:20] != 0) begin
                        em_vr <= 1;
                        em_st <= 2'd1;
                    end else if (em_we) begin
                        eng_go <= 1;
                        em_ack <= 1;
                        em_st  <= 2'd3;
                    end else begin
                        eng_go <= 1;
                        em_st  <= 2'd1;
                    end
                end
            2'd1:                       // (the RAM's row out)
                if (!em_vr) begin
                    if (em_we) begin
                        em_ack <= 1;
                        em_st <= 2'd3;
                    end else
                        em_st <= 2'd2;
                end else if (vr_done) begin
                    em_vr <= 0;
                    em_rd <= vr_q;
                    em_ack <= 1;
                    em_st <= 2'd3;
                end
            2'd2: begin
                em_rd <= eng_q;
                em_ack <= 1;
                em_st <= 2'd3;
            end
            default: em_st <= 2'd0;     // (the engine's request down)
            endcase
        end
    end
    // The engine's access as the RAM's row: a write's bytes (the engine's
    // gathered pixels), none for a read
    wire [7:0]  eng_be      = em_we ? em_be : 8'h00;
    wire        vga_eng_go  = eng_go || lfb_eng_go;
    wire [18:0] vga_eng_row = lfb_eng_go ? lfb_eng_row : em_a_r[21:3];
    wire [7:0]  vga_eng_be  = lfb_eng_go ? lfb_eng_be  : eng_be;
    wire [63:0] vga_eng_wd  = lfb_eng_go ? lfb_eng_wd  : em_wd;

    assign io_sel = v_io_sel && io_on;

    // The VGA's address: the cycle's while idle (its decode), then the byte's
    wire [19:0] v_a = st == S_IDLE ? mem_addr[19:0] : {c_a, lane};

    ega #(.VGA(1), .S3(1), .S3_MB(S3_MB), .CLK_HZ(CLK_HZ)) vga (
        .clk(clk), .rst(rst), .dce14(1'b0), .dce16(1'b0), .dce25(dce25), .dce28(dce28),
        .io_wr(io_wr && io_on || p_wr), .io_rd(io_rd && io_on || p_rd),
        .io_a(p_wr || p_rd ? p_a : io_a), .io_wdata(p_wr ? p_wdata : io_wdata),
        .io_rdata(io_rdata), .io_sel(v_io_sel), .vse46_wr(1'b0),
        .mem_wr(v_wr), .mem_rd(v_rd), .mem_lin(st == S_IDLE ? 1'b0 : c_lin), .mem_a(v_a), .mem_a_hi(c_lin ? c_ah : 2'd0),
        .mem_wdata(c_wdata[8 * lane +: 8]), .mem_rdata(v_q), .mem_sel(win_sel),
        .irq(), .s3_map(s3_map), .s3_cfg(s3_cfg), .lfb_fast_ok(lfb_fast_ok), .win_lin(win_lin), .win_bank(win_bank), .s3_bar_wr(cfg_wr && cfg_a == 8'h13), .s3_bar_d(cfg_wdata),
        .eng_go(vga_eng_go), .eng_row(vga_eng_row), .eng_be(vga_eng_be), .eng_wd(vga_eng_wd), .eng_q(eng_q),
        .vm_go(vm_go), .vm_row(vm_row), .vm_be(vm_be), .vm_wd(vm_wd),
        .vr_req(v_vr_req), .vr_row(v_vr_row), .vr_q(vr_q), .vr_done(vr_done), .vr_wait(v_wait),
        .sc_go(sc_go), .sc_cur(sc_cur), .sc_cur_line(sc_cur_line), .sc_line(sc_line), .sc_beats(sc_beats),
        .sc_bank(sc_bank), .sc_start(sc_start), .sc_wr(sc_wr), .sc_a(sc_a), .sc_cur_wr(sc_cur_wr), .sc_d(sc_d),
        .il_on(il_on), .il_field(il_field), .cur_pos(cur_pos), .sp_fb(sp_sel ? sp_fb1 : sp_fb0), .sp_stride(sp_stride), .sp_fmt(sp_fmt), .sp_on(sp_on),
        .ov_ln_go(ov_ln_go), .ov_ln_first(ov_ln_first), .ov_ln_start(ov_ln_start), .ov_dot(ov_dot), .ov_de(ov_de), .ov_ln_y(ov_ln_y), .ov_x(ov_x),
        .ov_v(ov_v), .ov_rgb(ov_rgb), .ov_keyed(sp_mode == 3'd5), .ov_key(sp_key),
        .ce(ce), .hs(hs), .vs(vs), .blank(blank), .active(active), .rgb(rgb),
        .test_en(1'b0), .test_a(16'd0), .test_q(),
        .dbg_a(dbg_a), .dbg_q(v_dbg)
    );
    // (the debug peek: E0h-FFh the engine's)
    assign dbg_q = dbg_a[7:5] == 3'b111 ? e_dbg : v_dbg;
    assign irq = 0;

    // ---------------------------------------------------------------------
    // The overlay (its lines come from the DDR: with more than 1 MB)
    logic        sp_on, ov_ln_go, ov_ln_first, ov_ln_start, ov_dot, ov_de, ov_v;
    logic [10:0] ov_ln_y, ov_x;
    logic [23:0] ov_rgb;
    generate
    if (BIG) begin : g_ov
        s3_overlay ovl (
            .clk(clk), .rst(rst), .on(sp_on), .r_ctrl(sp_sctl), .r_hscale(sp_shs), .r_mode(sp_mode), .r_fb(sp_ssel ? sp_sfb1 : sp_sfb0),
            .r_stride(sp_sstr), .r_k1v(sp_k1v), .r_k2v(sp_k2v), .r_vacc(sp_vacc), .r_px(sp_ppos[26:16]), .r_py(sp_ppos[10:0]),
            .r_sx(sp_spos[26:16]), .r_sy(sp_spos[10:0]), .r_sw(sp_ssiz[26:16]), .r_sh(sp_ssiz[10:0]),
            .ln_go(ov_ln_go), .ln_y(ov_ln_y), .ln_first(ov_ln_first), .ln_start(ov_ln_start), .dot(ov_dot), .de(ov_de), .x(ov_x), .v(ov_v), .rgb(ov_rgb),
            .go(ov_go), .line(ov_line), .beats(ov_beats), .bank(ov_bank), .wr(ov_wr), .wa(sc_a), .wd(sc_d)
        );
    end else begin : g_no_ov
        assign {ov_v, ov_rgb, ov_go, ov_line, ov_beats, ov_bank} = '0;
    end
    endgenerate
endmodule

`default_nettype wire
