// ============================================================================
// pc_atapi_cd.sv — the registers of an ATAPI CD-ROM drive at the slave position of the primary channel (a part of pc_ata_ide.sv).
//
// Only the ATA side is here (ATA/ATAPI-4, PIO): signature, IDENTIFY PACKET DEVICE, PACKET with its phases. What a packet means is known to the host
// program (tools/ku5_atapi.py): the 12 bytes go to it as they are (ku5_net.sv, type 21). Its answer (type 13) says whether the command was good or the
// sense key, how many bytes follow, and the sector of the disk store where they begin; they are fetched like sectors of the disk.
//
//   Packet      BSY until the last one is off the wire; DRQ, 12 bytes; BSY, the host works; the blocks of data; INTRQ, status.
//   Block       BSY until its first sector is here; INTRQ, DRQ, data. All bytes if the PC allows so many (byte count registers) and they are not more than
//               2048; otherwise as many as it allows, in whole doublewords, so that no 32-bit access goes over the end of a block. For the sectors in
//               the middle of a block the PC waits in its IN instruction, as with READ MULTIPLE of the disk.
//   Data out    (MODE SELECT; the answer names no sector) is taken and dropped.
//   One buffer  serves both devices: sectors are fetched only while the drive is selected, and a command to the disk ends a block of data.
// ============================================================================
module pc_atapi_cd (
  input  logic         clk, rst,
  input  logic         on,                           // the host program has a drive; 0: nobody is at this position

  // ---- the PC: an access, one clock after it was answered ----
  input  logic         srst, sel,                    // software reset (both devices); this device is selected
  input  logic         av, awr, aalt, adw,           // access, write, port 3F6, 32 bits
  input  logic [2:0]   areg, input logic [31:0] ad,
  input  logic [1:0]   feat,                         // features register: overlapped, DMA
  input  logic         astat,                        // the status register is read in this clock: no interrupt any more
  input  logic [2:0]   rreg, output logic [7:0] rq,  // a register to be read, its value one clock later
  output logic         irq,                          // rises with DRQ, or with the end of the command
  output logic         pkt,                          // the last bytes of a packet are here

  // ---- data port and sector buffer ----
  output logic         din, id,                      // the PC reads data; they are the words of IDENTIFY
  output logic         hold,                         // the data port has to wait
  output logic         pos0, input logic pos_z,      // set the position in the buffer to 0; it is 0
  output logic         rd_req, output logic [26:0] rd_sec, input logic rd_done,         // sector of the store (bit 27 is set outside)

  // ---- the host program (through ku5_net.sv) ----
  output logic         cd_req,                       // a command stands in cd_c, until cd_ans
  output logic [120:0] cd_c,                         // {the drive was reset since the last one, number, byte count limit, 12 bytes (the first one lowest)}
  input  logic         cd_busy,                      // cd_c is still being sent
  input  logic         cd_ans,
  input  logic [59:0]  cd_a                          // {CHECK CONDITION, data go to the drive, sense key, first sector, bytes}
);
  typedef enum logic [3:0] { A_RST, A_IDLE, A_FREE, A_CDB, A_HOST, A_NEXT, A_GET, A_GO, A_DATA, A_MORE } st_t;
  st_t          st;
  logic [7:0]   sc, sn, cl, ch, err;                 // sector count (interrupt reason), sector number, cylinder (byte count), error
  logic         rdy, chk;                            // status: DRDY and DSC, CHK
  logic         blk, out, have;                      // a block of data comes next; to the drive; the buffer holds the sector at work
  logic [11:0]  lim, cnt;                            // most bytes of a block; bytes the PC has still to move
  logic [26:0]  left;                                // bytes after this block
  logic         rs, fresh; logic [15:0] raw; logic [95:0] cdb;
  /* verilator lint_off PROCASSINIT */
  logic [7:0]   no = 8'd0;                           // number of the last command; goes on after a reset of the PC: the host must see a new one
  /* verilator lint_on PROCASSINIT */

  wire          busy   = st inside {A_RST, A_FREE, A_HOST, A_NEXT, A_GET, A_GO};
  wire          drq    = st inside {A_CDB, A_DATA, A_MORE};
  wire  [7:0]   status = {busy, rdy, 1'b0, rdy, drq, 2'b00, chk};
  wire          cmd    = av && awr && !aalt && areg == 3'd7;
  wire          dat    = av && !aalt && areg == 3'd0 && sel;
  wire  [2:0]   step   = adw ? 3'd4 : 3'd2;
  wire          last   = (cnt <= 12'(step));
  wire  [27:0]  rest   = {1'b0, left} - 28'(lim);    // after a full block; negative: the last block is a smaller one
  wire  [11:0]  n      = rest[27] ? left[11:0] : lim;

  assign din    = (st == A_DATA) && !out;
  assign hold   = (st == A_MORE);
  assign rd_req = (st == A_GET) || (st == A_MORE);
  assign pos0   = rd_done || (st == A_GO && id);
  assign cd_c   = {fresh, no, raw, cdb};
  assign pkt    = (st == A_CDB) && dat && awr && last;

  always_ff @(posedge clk) begin
    logic sig;                                       // the registers get the signature of a packet device
    sig = 1'b0;

    case (rreg)
      3'd1: rq <= err;  3'd2: rq <= sc;  3'd3: rq <= sn;  3'd4: rq <= cl;  3'd5: rq <= ch;
      default: rq <= status;                         // (7, and 6 of port 3F6)
    endcase
    if (!sel) rq <= 8'h00;

    if (astat) irq <= 1'b0;
    if (av && awr && !aalt)                          // both devices take what is written into the registers
      case (areg)
        3'd2: sc <= ad[7:0];  3'd3: sn <= ad[7:0];  3'd4: cl <= ad[7:0];  3'd5: ch <= ad[7:0];
        default: ;
      endcase

    case (st)
      A_RST:  begin sig = 1'b1; err <= 8'h01; rdy <= 1'b0; chk <= 1'b0; rs <= 1'b1; have <= 1'b0; id <= 1'b0; st <= A_IDLE; end

      A_FREE: if (!cd_busy) begin sc <= 8'h01; cnt <= 12'd12; st <= A_CDB; end
      A_CDB:  if (dat && awr) begin
        cnt <= cnt - 12'(step);
        for (int i = 0; i < 6; i++)
          if (cnt[3:1] == 3'(6 - i)) cdb[16*i +: 16] <= ad[15:0]; else if (adw && cnt[3:1] == 3'(7 - i)) cdb[16*i +: 16] <= ad[31:16];
        if (pkt) begin no <= no + 8'd1; fresh <= rs; rs <= 1'b0; cd_req <= 1'b1; st <= A_HOST; end
      end
      A_HOST: if (cd_ans) begin cd_req <= 1'b0; {chk, out, err[7:4], rd_sec, left} <= cd_a; st <= A_NEXT; end

      A_NEXT:
        if (left == 27'd0 || chk) begin sc <= 8'h03; blk <= 1'b0; st <= A_GO; end                  // the end: C/D, I/O
        else if (!have && !out)   st <= A_GET;
        else if (!rest[27] && rest[26:0] != 27'd0 && (lim[0] || lim[1] && lim[11:2] != 10'd0)) lim[1:0] <= {lim[11:2] == 10'd0, 1'b0};      // (more than one block)
        else begin
          {ch, cl} <= {4'd0, n}; cnt <= n; left <= rest[27] ? 27'd0 : rest[26:0];
          sc <= out ? 8'h00 : 8'h02; blk <= 1'b1; st <= A_GO;
        end
      A_GET:  if (rd_done) begin have <= 1'b1; rd_sec <= rd_sec + 27'd1; st <= A_NEXT; end
      A_GO:   begin irq <= 1'b1; st <= blk ? A_DATA : A_IDLE; end
      A_DATA: if (dat && awr == out) begin
        cnt <= cnt - 12'(step); if (din && pos_z) have <= 1'b0;                                    // (the position after this access)
        if (last)              st <= id ? A_IDLE : A_NEXT;
        else if (din && pos_z) st <= A_MORE;
      end
      A_MORE: if (rd_done) begin have <= 1'b1; rd_sec <= rd_sec + 27'd1; st <= A_DATA; end
      default: ;
    endcase

    // a command: DEVICE RESET at any time, DIAGNOSE also when the disk gets it
    if (cmd && (sel ? (!busy || ad[7:0] == 8'h08) : (ad[7:0] == 8'h90))) begin
      irq <= 1'b0; cd_req <= 1'b0; chk <= 1'b0; err <= 8'h00; rdy <= 1'b1; blk <= 1'b0; have <= 1'b0; id <= 1'b0; st <= A_GO;
      case (ad[7:0])
        8'hA0: if (feat == 2'd0) begin               // PACKET (no DMA, not overlapped); a limit of 0 is none
          raw <= {ch, cl}; lim <= (ch[7:3] != 5'd0 || {ch[2:0], cl[7:1]} == 10'd0) ? 12'd2048 : {1'b0, ch[2:0], cl}; st <= A_FREE;
        end else begin sig = 1'b1; err <= 8'h04; chk <= 1'b1; end
        8'hA1: begin id <= 1'b1; have <= 1'b1; out <= 1'b0; blk <= 1'b1; cnt <= 12'd512; sc <= 8'h02; end
        8'h08: begin sig = 1'b1; err <= 8'h01; rdy <= 1'b0; rs <= 1'b1; st <= A_IDLE; end          // DEVICE RESET: no interrupt
        8'h90: begin sig = 1'b1; err <= 8'h01; rdy <= 1'b0; if (!sel) st <= A_IDLE; end            // DIAGNOSE: the selected device answers
        8'hE5: sc <= 8'hFF;                          // CHECK POWER MODE: active
        8'hE0, 8'hE1, 8'hE2, 8'hE3, 8'hE6, 8'hE7, 8'hEF: ;                                         // power, SET FEATURES
        default: begin sig = 1'b1; err <= 8'h04; chk <= 1'b1; end                                  // aborted; IDENTIFY DEVICE and READ want the signature
      endcase
    end else if (cmd && !sel && have) begin have <= 1'b0; st <= A_IDLE; end                        // the disk needs the buffer

    if (sig) begin sc <= 8'h01; sn <= 8'h01; cl <= 8'h14; ch <= 8'hEB; end
    if (rst || srst || !on) begin st <= A_RST; cd_req <= 1'b0; irq <= 1'b0; end
  end
endmodule
