// ============================================================================
// ku5_net.sv — the network side of the link to the host (gmii_clk, 125 or 25 MHz): Ethernet with CRC, ARP, IPv4/UDP, version 2 of the protocol.
//
// Every packet: 42 bytes Ethernet/IPv4/UDP, then 'K''U''5''P', type, sub, seq (16), lba (32), flags (32), little-endian; then the data.
//   from the host   05 disk       lba = sectors, flags = number of the disk (another number: everything about the old one is forgotten); sub 1: the host
//                                 has a CD-ROM drive for the PC, too
//                   06 piece      1 KB for the sectors lba, lba + 1; sub 1: may take the place of others; flags = disk number (low half) : writes the host has
//                                 (lba bit 27 set, a sector of the CD-ROM drive: number of the medium in the low half, the other one does not matter)
//                   07 written    the host has all writes before number seq; flags as above
//                   12 input      seq: one more than in the last state; 24 bytes: dx dy (16, right and up) dz buttons (bit 7: these are valid) n x 0 and 16 key bytes
//                   13 CD answer  seq = number of the command, lba = first sector of its data (bit 27 set; clear: the PC sends the data, they are dropped);
//                                 12 bytes: status (0 good, 2 CHECK CONDITION) sense key, ASC, ASCQ, bytes of data (32), number of the medium (16), 0 (16)
//                   40 question   answered with 41
//                   42 look       512 bytes of the DDR4 from line lba
//   to the host     01 wanted     the PC waits for sector lba; sub 2 (the version), flags = disk number : first write the host has not confirmed
//                                 (lba bit 27 set: disk number : number of the medium)
//                   03 write      number seq, sector lba, 512 bytes
//                   20 console    sub characters
//                   21 CD command seq = its number, until the answer is here; sub 2, or 3: the drive was reset since the command before; 16 bytes: the
//                                 packet (12), byte count limit (16), number of the medium in the last answer (16)
//                   41 state      seq = input packet taken last, 64 bytes (ku5_link.sv); after every input packet and every question
//                   43 looked     512 bytes
// The host is whoever sent the last good packet.
// ============================================================================
module cdc_fifo #(parameter int W = 8, parameter int LG = 4) (      // two clocks; the front entry stands at the output (rv) until pop
  input  logic wclk, wrst, push, input logic [W-1:0] wd, output logic full, output logic [LG-1:0] wa,
  input  logic rclk, rrst, pop,  output logic rv = 1'b0, output logic [W-1:0] rd, output logic [LG-1:0] ra
);
  function automatic logic [LG:0] gray(input logic [LG:0] b); return b ^ (b >> 1); endfunction
  (* ram_style = "distributed" *) logic [W-1:0] mem [0:(1<<LG)-1];
  logic [LG:0] wp = '0, wg = '0, rp = '0, rg = '0;
  (* ASYNC_REG = "TRUE" *) logic [LG:0] rg1 = '0, rg2 = '0, wg1 = '0, wg2 = '0;
  assign full = (wg == {~rg2[LG:LG-1], rg2[LG-2:0]});
  assign wa   = wp[LG-1:0];
  assign ra   = rp[LG-1:0];
  always_ff @(posedge wclk) begin
    if (push && !full) mem[wp[LG-1:0]] <= wd;
    rg1 <= rg; rg2 <= rg1;
    if (wrst) begin wp <= '0; wg <= '0; end
    else if (push && !full) begin wp <= wp + 1'b1; wg <= gray(wp + 1'b1); end
  end
  always_ff @(posedge rclk) begin
    wg1 <= wg; wg2 <= wg1;
    if (!rv) rd <= mem[rp[LG-1:0]];
    if (rrst) begin rp <= '0; rg <= '0; rv <= 1'b0; end
    else if (rv) begin if (pop) begin rv <= 1'b0; rp <= rp + 1'b1; rg <= gray(rp + 1'b1); end end
    else rv <= (rg != wg2);
  end
endmodule

module ku5_net #(
  parameter logic [47:0] FPGA_MAC = 48'h02_4B_55_35_50_86,
  parameter logic [31:0] FPGA_IP  = 32'h0A_0A_17_F6,                 // 10.10.23.246
  parameter logic [15:0] UDP_PORT = 16'd8650,
  parameter int          CD_AGAIN = 18                                // the command for the CD-ROM drive is repeated after 2^18 clocks (2 ms)
) (
  input  logic         gmii_clk, gmii_rst,
  input  logic         gmii_rx_dv, gmii_rx_valid, gmii_rx_er, input logic [7:0] gmii_rxd,
  input  logic         gmii_tx_step, output logic gmii_tx_en, output logic [7:0] gmii_txd,

  // ---- packets for the disk store and from it (ui_clk), see ku5_store ----
  input  logic         ui_clk, ui_rst,
  output logic         rx_v, output logic [1:0] rx_kind, output logic rx_rep, output logic [27:0] rx_lba, output logic [15:0] rx_seq, output logic [31:0] rx_fl,
  input  logic         rx_pop, input logic [4:0] rx_ln, output logic [255:0] rx_q,
  output logic         tx_full,
  input  logic         tx_push, input logic [1:0] tx_kind, input logic [27:0] tx_lba, input logic [15:0] tx_seq, input logic [31:0] tx_fl,
  input  logic         tx_we, input logic [3:0] tx_ln, input logic [255:0] tx_d,

  // ---- input packets: a level until in_ack comes back (soc_clk) ----
  output logic         in_req, output logic [191:0] in_d, input logic in_ack_a,
  // ---- state: st_req until st_ack comes back, st_d stands then ----
  output logic         st_req, input logic [1:0] st_ack_a, input logic [479:0] st_d,        // (an answer from each of the two other clocks)
  // ---- CD-ROM drive (pc_atapi_cd.sv): the command stands from cd_req until cd_busy is gone, the answer from cd_ans until cd_req is gone ----
  input  logic         cd_req_a, input logic [120:0] cd_c, output logic cd_busy, cd_ans, output logic [59:0] cd_a, output logic [15:0] cd_med,
  // ---- console characters ----
  input  logic         con_v, input logic [7:0] con_d, output logic con_pop,

  output logic         link,                         // a host has been seen
  output logic [7:0]   n_ok, n_tx, output logic [15:0] n_crc, n_full
);
  function automatic logic [31:0] crc8(input logic [31:0] c, input logic [7:0] d);
    logic [31:0] r; r = c ^ {24'd0, d};
    for (int i = 0; i < 8; i++) r = r[0] ? ((r >> 1) ^ 32'hEDB8_8320) : (r >> 1);
    return r;
  endfunction

  // --------------------------------------------------------------------------
  // Packets in: the data in 16 x 1 KB, the header fields in a FIFO of 16 (its place is the number of the KB)
  // --------------------------------------------------------------------------
  (* ram_style = "block" *) logic [255:0] ring [0:511];
  logic         rg_we; logic [4:0] rg_ln; logic [255:0] rg_d, rg_q0; logic [3:0] rq_wa, rq_ra;
  logic         rq_push, rq_full; logic [78:0] rq_d;
  always_ff @(posedge gmii_clk) if (rg_we) ring[{rq_wa, rg_ln}] <= rg_d;
  always_ff @(posedge ui_clk) begin rg_q0 <= ring[{rq_ra, rx_ln}]; rx_q <= rg_q0; end
  cdc_fifo #(.W(79), .LG(4)) u_rq (.wclk(gmii_clk), .wrst(gmii_rst), .push(rq_push), .wd(rq_d), .full(rq_full), .wa(rq_wa),
                                   .rclk(ui_clk), .rrst(ui_rst), .pop(rx_pop), .rv(rx_v), .rd({rx_kind, rx_rep, rx_lba, rx_seq, rx_fl}), .ra(rq_ra));

  typedef enum logic [1:0] { R_WAIT, R_PRE, R_BODY } rs_t;
  rs_t          rs;
  logic [11:0]  rp;                                  // number of the byte in the frame
  logic [31:0]  rcrc;
  logic         ok, bc_us, is_ip, is_arp;            // everything as it should be so far; for us or for all
  logic [47:0]  r_mac, a_mac;  logic [31:0] r_ip, a_ip;
  logic [7:0]   r_type, r_sub, r_op; logic [15:0] r_seq; logic [31:0] r_lba, r_fl;
  logic         r_store, r_input;                    // the data go to the ring, to the input registers
  logic [255:0] acc;
  logic [47:0]  h_mac; logic [31:0] h_ip;
  logic         arp_due; logic [47:0] arp_mac; logic [31:0] arp_ip;
  logic         q_due;                               // the host wants an answer
  logic [15:0]  in_no;                               // input packet taken last: only the next one is taken
  (* ASYNC_REG = "TRUE" *) logic [1:0] in_ack_s, st_a0, st_a1;
  wire          st_up = st_a1[0] && st_a1[1], st_down = !st_a1[0] && !st_a1[1];
  (* ASYNC_REG = "TRUE" *) logic [2:0] cd_req_s;
  wire          in_busy = in_req || in_ack_s[1];
  wire  [11:0]  po = rp - 12'd58;                    // place in the data

  function automatic logic [7:0] mac_b(input logic [2:0] i); return FPGA_MAC[8*(3'd5 - i) +: 8]; endfunction
  logic us_so_far, bc_so_far;

  wire good = (rs == R_BODY) && !gmii_rx_dv && (rcrc == 32'hDEBB_20E3) && (rp >= 12'd64) && bc_us && ok;
  wire good_ku5 = good && is_ip;
  always_comb begin
    rq_push = 1'b0; rq_d = {2'd0, r_sub[0], r_lba[27:0], r_seq, r_fl};
    if (good_ku5)
      case (r_type)
        8'h05: begin rq_push = 1'b1; rq_d[78:77] = 2'd2; end
        8'h06: begin rq_push = r_store && (rp == 12'd1086); rq_d[78:77] = 2'd0; end
        8'h07: begin rq_push = 1'b1; rq_d[78:77] = 2'd1; end
        8'h42: begin rq_push = 1'b1; rq_d[78:77] = 2'd3; end
        default: ;
      endcase
  end

  always_ff @(posedge gmii_clk) begin
    rg_we <= 1'b0; in_ack_s <= {in_ack_s[0], in_ack_a}; st_a0 <= st_ack_a; st_a1 <= st_a0;
    if (tx_go && tp_nx == P_ARP)   arp_due <= 1'b0;
    if (tx_go && tp_nx == P_STATE) q_due   <= 1'b0;
    cd_req_s <= {cd_req_s[1:0], cd_req_a}; if (!cd_req_s[2]) cd_ans <= 1'b0;
    if (in_req && in_ack_s[1]) begin in_req <= 1'b0; in_no <= in_no + 16'd1; q_due <= 1'b1; end       // taken: tell the host

    if (!gmii_rx_dv) begin
      rs <= R_WAIT;
      if (rs == R_BODY && rp >= 12'd14 && rcrc != 32'hDEBB_20E3) n_crc <= n_crc + 16'd1;
      if (good && is_arp) begin arp_due <= (r_op == 8'd1); arp_mac <= a_mac; arp_ip <= a_ip; end
      if (good_ku5) begin
        n_ok <= n_ok + 8'd1; h_mac <= r_mac; h_ip <= r_ip; link <= 1'b1;
        if (rq_push && rq_full || r_type == 8'h06 && !r_store) n_full <= n_full + 16'd1;
        if (r_type == 8'h40) q_due <= 1'b1;
        if (r_type == 8'h13 && cd_req_s[2] && !cd_ans && r_seq[7:0] == cd_c[119:112] && rp == 12'd74) begin      // (byte n of its data is at acc[128 + 8n])
          cd_ans <= 1'b1; cd_a <= {acc[129], !r_lba[27], acc[139:136], r_lba[26:0], acc[186:160]}; cd_med <= acc[207:192];
        end
        if (r_type == 8'h12) begin
          if (r_seq != in_no + 16'd1) q_due <= 1'b1;                 // (taken already: the answer was lost; or a new host: it learns the number)
          else if (r_input && rp == 12'd86) in_req <= 1'b1;
        end
      end
    end else if (gmii_rx_valid) begin
      if (gmii_rx_er) rs <= R_WAIT;
      else case (rs)
        R_WAIT: if (gmii_rxd == 8'h55) rs <= R_PRE;
        R_PRE:
          if (gmii_rxd == 8'hD5) begin
            rs <= R_BODY; rp <= '0; rcrc <= '1; ok <= 1'b1; us_so_far <= 1'b1; bc_so_far <= 1'b1; bc_us <= 1'b0; is_ip <= 1'b0; is_arp <= 1'b0; r_store <= 1'b0; r_input <= 1'b0;
          end else if (gmii_rxd != 8'h55) rs <= R_WAIT;
        default: begin
          rcrc <= crc8(rcrc, gmii_rxd); if (rp != '1) rp <= rp + 12'd1;
          acc <= {gmii_rxd, acc[255:8]};
          // Ethernet: for us or for all; the sender
          if (rp < 12'd6)  begin us_so_far <= us_so_far && (gmii_rxd == mac_b(rp[2:0])); bc_so_far <= bc_so_far && (gmii_rxd == 8'hFF); end
          if (rp == 12'd6) bc_us <= us_so_far || bc_so_far;
          if (rp >= 12'd6 && rp < 12'd12) r_mac <= {r_mac[39:0], gmii_rxd};
          if (rp == 12'd12 && gmii_rxd != 8'h08) ok <= 1'b0;
          if (rp == 12'd13) begin is_ip <= (gmii_rxd == 8'h00); is_arp <= (gmii_rxd == 8'h06); end
          if (is_arp) begin
            if (rp == 12'd21) r_op <= gmii_rxd;
            if (rp >= 12'd22 && rp < 12'd28) a_mac <= {a_mac[39:0], gmii_rxd};
            if (rp >= 12'd28 && rp < 12'd32) a_ip  <= {a_ip[23:0], gmii_rxd};
            if (rp >= 12'd38 && rp < 12'd42 && gmii_rxd != FPGA_IP[8*2'(2'd1 - rp[1:0]) +: 8]) ok <= 1'b0;             // (38, 39, 40, 41: bytes 3, 2, 1, 0)
          end
          if (is_ip) case (rp)
            12'd14: if (gmii_rxd != 8'h45) ok <= 1'b0;
            12'd23: if (gmii_rxd != 8'd17) ok <= 1'b0;
            12'd26, 12'd27, 12'd28, 12'd29: r_ip <= {r_ip[23:0], gmii_rxd};
            12'd30, 12'd31, 12'd32, 12'd33: if (gmii_rxd != FPGA_IP[8*2'(2'd1 - rp[1:0]) +: 8]) ok <= 1'b0;
            12'd36: if (gmii_rxd != UDP_PORT[15:8]) ok <= 1'b0;
            12'd37: if (gmii_rxd != UDP_PORT[7:0])  ok <= 1'b0;
            12'd42: if (gmii_rxd != "K") ok <= 1'b0;
            12'd43: if (gmii_rxd != "U") ok <= 1'b0;
            12'd44: if (gmii_rxd != "5") ok <= 1'b0;
            12'd45: if (gmii_rxd != "P") ok <= 1'b0;
            12'd46: r_type <= gmii_rxd;
            12'd47: r_sub  <= gmii_rxd;
            12'd48, 12'd49: r_seq <= {gmii_rxd, r_seq[15:8]};
            12'd50, 12'd51, 12'd52, 12'd53: r_lba <= {gmii_rxd, r_lba[31:8]};
            12'd54, 12'd55, 12'd56: r_fl <= {gmii_rxd, r_fl[31:8]};
            12'd57: begin r_fl <= {gmii_rxd, r_fl[31:8]}; r_store <= ok && bc_us && r_type == 8'h06 && !rq_full; r_input <= ok && bc_us && r_type == 8'h12 && !in_busy; end
            default: ;
          endcase
          if (r_store && !po[10] && po[4:0] == 5'd31) begin rg_we <= 1'b1; rg_ln <= po[9:5]; rg_d <= {gmii_rxd, acc[255:8]}; end
          if (r_input && rp >= 12'd58 && rp < 12'd82) in_d <= {gmii_rxd, in_d[191:8]};
        end
      endcase
    end
    if (gmii_rst) begin
      rs <= R_WAIT; link <= 1'b0; arp_due <= 1'b0; q_due <= 1'b0; in_req <= 1'b0; in_no <= '0; cd_ans <= 1'b0; cd_med <= '0; h_mac <= '1; h_ip <= '1; n_ok <= '0; n_crc <= '0; n_full <= '0;
      ok <= 1'b0; bc_us <= 1'b0; is_ip <= 1'b0; is_arp <= 1'b0; r_store <= 1'b0; r_input <= 1'b0; rcrc <= '1; rp <= '0;
    end
  end

  // --------------------------------------------------------------------------
  // Packets out: 8 with 512 bytes each from the disk store, the state, the command for the CD-ROM drive, the console, ARP answers
  // --------------------------------------------------------------------------
  (* ram_style = "block" *) logic [255:0] obuf [0:127];
  logic [2:0]   tq_wa, tq_ra; logic tq_v, tq_pop; logic [1:0] t_kind; logic [27:0] t_lba; logic [15:0] t_seq; logic [31:0] t_fl;
  logic [3:0]   ol; logic [255:0] oq, osh;
  always_ff @(posedge ui_clk) if (tx_we) obuf[{tq_wa, tx_ln}] <= tx_d;
  always_ff @(posedge gmii_clk) oq <= obuf[{tq_ra, ol}];
  cdc_fifo #(.W(78), .LG(3)) u_tq (.wclk(ui_clk), .wrst(ui_rst), .push(tx_push), .wd({tx_kind, tx_lba, tx_seq, tx_fl}), .full(tx_full), .wa(tq_wa),
                                   .rclk(gmii_clk), .rrst(gmii_rst), .pop(tq_pop), .rv(tq_v), .rd({t_kind, t_lba, t_seq, t_fl}), .ra(tq_ra));

  typedef enum logic [2:0] { T_IDLE, T_PRE, T_BODY, T_FCS, T_GAP } ts_t;
  typedef enum logic [2:0] { P_ARP, P_STATE, P_CD, P_DISK, P_CON } tp_t;
  ts_t          ts; tp_t tp, tp_nx;
  logic [10:0]  tn, tend;                            // byte of the frame, its length
  logic [3:0]   tk;
  logic [31:0]  tcrc;
  logic [15:0]  ip_id;
  logic [7:0]   con_buf [0:31]; logic [5:0] con_n; logic [17:0] con_t; logic con_due;
  logic         cd_due; logic [CD_AGAIN-1:0] cd_t;   // the command is to be sent (again)
  wire          cd_go = cd_req_s[2] && cd_due && !cd_ans;
  logic         tx_go;
  assign tx_go = (ts == T_IDLE) && (arp_due || (link && (st_up || cd_go || tq_v || con_due)));
  assign tp_nx = arp_due ? P_ARP : st_up ? P_STATE : cd_go ? P_CD : (tq_v && !(con_due && tp == P_DISK)) ? P_DISK : P_CON;      // (the console after a sector at the latest)

  // state: asked for with a level, the registers stand while the answer is up
  wire          st_free = !st_req && st_down;
  wire [15:0]   udp_len = 16'd24 + ((tp == P_STATE) ? 16'd64 : (tp == P_CD) ? 16'd16 : (tp == P_CON) ? 16'(con_n) : (t_kind == 2'd0) ? 16'd0 : 16'd512);
  wire [15:0]   ip_len  = udp_len + 16'd20;
  logic [15:0]  ip_sum;
  always_comb begin
    logic [19:0] s;
    s = 20'h4500 + 20'(ip_len) + 20'(ip_id) + 20'h4000 + 20'h4011 + 20'(FPGA_IP[31:16]) + 20'(FPGA_IP[15:0]) + 20'(h_ip[31:16]) + 20'(h_ip[15:0]);
    s = 20'(s[15:0]) + 20'(s[19:16]); s = 20'(s[15:0]) + 20'(s[19:16]); ip_sum = ~s[15:0];
  end
  wire [335:0] ip_head  = {h_mac, FPGA_MAC, 16'h0800, 16'h4500, ip_len, ip_id, 16'h4000, 16'h4011, ip_sum, FPGA_IP, h_ip, UDP_PORT, UDP_PORT, udp_len, 16'h0000};
  wire [335:0] arp_head = {arp_mac, FPGA_MAC, 16'h0806, 16'h0001, 16'h0800, 16'h0604, 16'h0002, FPGA_MAC, FPGA_IP, arp_mac, arp_ip};
  wire [7:0]   k_type   = (tp == P_STATE) ? 8'h41 : (tp == P_CD) ? 8'h21 : (tp == P_CON) ? 8'h20 : (t_kind == 2'd0) ? 8'h01 : (t_kind == 2'd1) ? 8'h03 : 8'h43;
  wire [7:0]   k_sub    = (tp == P_CON) ? {2'd0, con_n} : {7'd1, tp == P_CD && cd_c[120]};
  wire [95:0]  k_head   = {(tp == P_DISK) ? t_fl : 32'd0, 4'd0, (tp == P_DISK) ? t_lba : 28'd0, (tp == P_DISK) ? t_seq : (tp == P_CD) ? {8'd0, cd_c[119:112]} : in_no, k_sub, k_type};       // (bytes 46 .. 57, the first one lowest)
  wire [511:0] st_all   = {st_d, n_full, n_crc};                      // (the first bytes lowest)
  wire [127:0] cd_all   = {cd_med, cd_c[111:0]};
  wire [10:0]  dn       = tn - 11'd58;
  logic [7:0]  tb;
  always_comb begin
    tb = 8'h00;
    if (tn < 11'd42)      tb = (tp == P_ARP) ? arp_head[8*(9'd41 - 9'(tn)) +: 8] : ip_head[8*(9'd41 - 9'(tn)) +: 8];
    else if (tp != P_ARP) begin
      if (tn < 11'd46)      case (tn[1:0]) 2'd2: tb = "K"; 2'd3: tb = "U"; 2'd0: tb = "5"; default: tb = "P"; endcase
      else if (tn < 11'd58) tb = k_head[8*4'(4'(tn) - 4'd14) +: 8];
      else case (tp)
        P_STATE: tb = st_all[8*dn[5:0] +: 8];
        P_CD:    tb = cd_all[8*dn[3:0] +: 8];
        P_CON:   tb = (dn < 11'(con_n)) ? con_buf[dn[4:0]] : 8'h00;
        default: tb = (t_kind == 2'd0) ? 8'h00 : osh[7:0];
      endcase
    end
  end

  wire step = gmii_tx_step || !gmii_tx_en;           // the output registers take the next byte (100 Mbit/s: each stands for two clocks)
  assign con_pop = con_v && !con_due && !(ts != T_IDLE && tp == P_CON);
  always_ff @(posedge gmii_clk) begin
    tq_pop <= 1'b0;
    cd_busy <= cd_req_s[2] || (ts != T_IDLE && tp == P_CD); cd_t <= cd_t + 1'b1;
    if (!cd_req_s[2] || (&cd_t)) cd_due <= 1'b1; else if (tx_go && tp_nx == P_CD) begin cd_due <= 1'b0; cd_t <= '0; end
    if (q_due && st_free && !(ts != T_IDLE && tp == P_STATE)) st_req <= 1'b1;
    if (con_pop) begin con_buf[con_n[4:0]] <= con_d; con_n <= con_n + 6'd1; con_t <= '0; con_due <= (con_n == 6'd31) || (con_d == 8'h0A); end
    else if (con_n != 0 && !con_due) begin con_t <= con_t + 18'd1; if (&con_t) con_due <= 1'b1; end            // (2 ms without a character)
    if (step) case (ts)
      T_IDLE: begin
        gmii_tx_en <= 1'b0; gmii_txd <= 8'h00; tk <= '0; ol <= '0;
        if (tx_go) begin
          tp <= tp_nx; ts <= T_PRE; ip_id <= ip_id + 16'd1;
          case (tp_nx) P_ARP: tend <= 11'd60; P_STATE: tend <= 11'd122; P_CD: tend <= 11'd74; P_CON: tend <= (con_n < 6'd2) ? 11'd60 : 11'd58 + 11'(con_n); default: tend <= (t_kind == 2'd0) ? 11'd60 : 11'd570; endcase
        end
      end
      T_PRE: begin
        gmii_tx_en <= 1'b1; gmii_txd <= (tk == 4'd7) ? 8'hD5 : 8'h55;
        if (step) begin
          tk <= tk + 4'd1; if (tk == 4'd7) begin ts <= T_BODY; tn <= '0; tcrc <= '1; osh <= oq; ol <= 4'd1; end
        end
      end
      T_BODY: begin
        gmii_tx_en <= 1'b1; gmii_txd <= tb;
        if (step) begin
          tcrc <= crc8(tcrc, tb); tn <= tn + 11'd1;
          if (tn >= 11'd58) begin if (dn[4:0] == 5'd31) begin osh <= oq; ol <= ol + 4'd1; end else osh <= {8'h00, osh[255:8]}; end
          if (tn + 11'd1 == tend) begin ts <= T_FCS; tk <= '0; end
        end
      end
      T_FCS: begin
        gmii_tx_en <= 1'b1; gmii_txd <= ~tcrc[8*tk[1:0] +: 8];
        if (step) begin
          tk <= tk + 4'd1;
          if (tk == 4'd3) begin
            ts <= T_GAP; tk <= '0; n_tx <= n_tx + 8'd1;
            if (tp == P_DISK)  tq_pop <= 1'b1;
            if (tp == P_STATE) st_req <= 1'b0;
            if (tp == P_CON)   begin con_n <= '0; con_due <= 1'b0; con_t <= '0; end
          end
        end
      end
      default: begin
        gmii_tx_en <= 1'b0; gmii_txd <= 8'h00;
        if (step) begin tk <= tk + 4'd1; if (tk == 4'd15) ts <= T_IDLE; end           // (nothing is sent now, so every clock counts, at 100 Mbit/s half a byte)
      end
    endcase
    if (gmii_rst) begin ts <= T_IDLE; tp <= P_ARP; gmii_tx_en <= 1'b0; gmii_txd <= '0; ip_id <= 16'd1; con_n <= '0; con_due <= 1'b0; con_t <= '0; st_req <= 1'b0; n_tx <= '0; tq_pop <= 1'b0; tk <= '0; tn <= '0; tend <= 11'd60; end
  end
endmodule
