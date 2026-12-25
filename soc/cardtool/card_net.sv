// ============================================================================
// card_net.sv — the card tool's end of the network cable (gmii_clk): Ethernet with CRC, ARP, IPv4/UDP port 8650, packets of the program tools/ku5_card.py.
//
// A packet: 42 bytes Ethernet/IPv4/UDP, then 'K' 'U' '5' 'C', type, sub, seq (16), addr (32), count (32), little-endian; then the data.
//   51 state                      52 KB addr of the ring, 1024 bytes     53 request: 32 bytes for sd_remote (words 0 .. 6)
//   54 read KB addr, count KBs    55 limit: 4 bytes in the place of word 5 of a request (32 bytes, too)
// Every packet is answered, unless sub is 1: type | 80h, the same seq, addr; 64 bytes of state, for 54 the KB behind them (one answer for each KB).
// Everything may be sent twice: a request is carried out when its number is new (sd_remote), the other ones have the same effect again. The program
// counts what came (words 10 .. 12 of the state) and repeats what got lost.
// ============================================================================
module card_net #(
  parameter logic [47:0] FPGA_MAC = 48'h02_4B_55_35_50_86,
  parameter logic [31:0] FPGA_IP  = 32'h0A_0A_17_F6,                 // 10.10.23.246, the address of the PC
  parameter logic [15:0] UDP_PORT = 16'd8650
) (
  input  logic         gmii_clk, gmii_rst,
  input  logic         gmii_rx_dv, gmii_rx_valid, gmii_rx_er, input logic [7:0] gmii_rxd,
  input  logic         gmii_tx_step, output logic gmii_tx_en, output logic [7:0] gmii_txd,
  // the ring: 256 KB in words of 64 bits, a memory for each direction; q two clocks after a
  output logic         rw_we, output logic [14:0] rw_a, output logic [63:0] rw_d,
  output logic [14:0]  rr_a, input logic [63:0] rr_q,
  // sd_remote
  output logic         go_tog, lim_tog, output logic [223:0] rq, output logic [31:0] lim_d,
  output logic         st_req, input logic st_ack_a, input logic [319:0] st_d,                         // the state stands from st_ack to the end of st_req
  output logic         link, output logic [7:0] n_ok
);
  function automatic logic [31:0] crc8(input logic [31:0] c, input logic [7:0] d);
    logic [31:0] r; r = c ^ {24'd0, d};
    for (int i = 0; i < 8; i++) r = r[0] ? ((r >> 1) ^ 32'hEDB8_8320) : (r >> 1);
    return r;
  endfunction

  // --------------------------------------------------------------------------
  // In. The KB of a packet is kept until its CRC is right, then it is copied into the ring while the next one comes
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [63:0] hold [0:255];
  logic         hb; logic [6:0] cp_n; logic cp_on, cp_b; logic [7:0] cp_k;
  typedef enum logic [1:0] { R_WAIT, R_PRE, R_BODY } rs_t;
  rs_t          rs;
  logic [11:0]  rp; logic [31:0] rcrc;
  logic         ok, bc_us, is_ip, is_arp, us, bc;
  logic [47:0]  r_mac, a_mac, h_mac, arp_mac; logic [31:0] r_ip, a_ip, h_ip, arp_ip;
  logic [7:0]   r_type, r_sub, r_op; logic [15:0] r_seq, r_port, h_port; logic [31:0] r_addr, r_cnt, n_kb;
  logic [255:0] acc, pay;
  logic         arp_due; logic [15:0] n_crc, n_full;
  wire  [11:0]  po = rp - 12'd58;
  function automatic logic [7:0] mac_b(input logic [2:0] i); return FPGA_MAC[8*(3'd5 - i) +: 8]; endfunction
  wire good = (rs == R_BODY) && !gmii_rx_dv && (rcrc == 32'hDEBB_20E3) && (rp >= 12'd64) && bc_us && ok;
  wire mine = good && is_ip && (r_type[7:4] == 4'h5);

  // what has to be answered: 16 deep
  (* ram_style = "distributed" *) logic [72:0] aq [0:15];
  logic [4:0]   aw, ar; wire aq_full = (aw[3:0] == ar[3:0]) && (aw[4] != ar[4]);
  wire  [72:0]  af = aq[ar[3:0]];

  always_ff @(posedge gmii_clk) begin
    if (rs == R_BODY && gmii_rx_dv && gmii_rx_valid && rp >= 12'd58 && !po[10] && po[2:0] == 3'd7) hold[{hb, po[9:3]}] <= {gmii_rxd, acc[255:200]};
    rw_d <= hold[{cp_b, cp_n}];
  end

  always_ff @(posedge gmii_clk) begin
    rw_we <= cp_on; rw_a <= {cp_k, cp_n}; if (cp_on) begin cp_n <= cp_n + 7'd1; if (&cp_n) cp_on <= 1'b0; end

    if (tx_go && tp_nx == P_ARP) arp_due <= 1'b0;
    if (!gmii_rx_dv) begin
      rs <= R_WAIT;
      if (rs == R_BODY && rp >= 12'd14 && rcrc != 32'hDEBB_20E3) n_crc <= n_crc + 16'd1;
      if (good && is_arp) begin arp_due <= (r_op == 8'd1); arp_mac <= a_mac; arp_ip <= a_ip; end
      if (mine) begin
        n_ok <= n_ok + 8'd1; h_mac <= r_mac; h_ip <= r_ip; h_port <= r_port; link <= 1'b1;
        if (r_type == 8'h52 && rp == 12'd1086) begin
          if (cp_on) n_full <= n_full + 16'd1; else begin cp_on <= 1'b1; cp_n <= '0; cp_b <= hb; cp_k <= r_addr[7:0]; hb <= !hb; n_kb <= n_kb + 32'd1; end
        end
        if (r_type == 8'h53) begin rq <= pay[223:0]; go_tog <= !go_tog; end
        if (r_type == 8'h55) begin lim_d <= pay[191:160]; lim_tog <= !lim_tog; end
        if (!r_sub[0]) begin if (aq_full) n_full <= n_full + 16'd1; else begin aq[aw[3:0]] <= {r_type == 8'h54, r_type, r_seq, r_addr, r_cnt[15:0]}; aw <= aw + 5'd1; end end
      end
    end else if (gmii_rx_valid) begin
      if (gmii_rx_er) rs <= R_WAIT;
      else case (rs)
        R_WAIT: if (gmii_rxd == 8'h55) rs <= R_PRE;
        R_PRE:
          if (gmii_rxd == 8'hD5) begin rs <= R_BODY; rp <= '0; rcrc <= '1; ok <= 1'b1; us <= 1'b1; bc <= 1'b1; bc_us <= 1'b0; is_ip <= 1'b0; is_arp <= 1'b0; end
          else if (gmii_rxd != 8'h55) rs <= R_WAIT;
        default: begin
          rcrc <= crc8(rcrc, gmii_rxd); if (rp != '1) rp <= rp + 12'd1;
          acc <= {gmii_rxd, acc[255:8]};
          if (rp < 12'd6)  begin us <= us && (gmii_rxd == mac_b(rp[2:0])); bc <= bc && (gmii_rxd == 8'hFF); end
          if (rp == 12'd6) bc_us <= us || bc;
          if (rp >= 12'd6 && rp < 12'd12) r_mac <= {r_mac[39:0], gmii_rxd};
          if (rp == 12'd12 && gmii_rxd != 8'h08) ok <= 1'b0;
          if (rp == 12'd13) begin is_ip <= (gmii_rxd == 8'h00); is_arp <= (gmii_rxd == 8'h06); end
          if (is_arp) begin
            if (rp == 12'd21) r_op <= gmii_rxd;
            if (rp >= 12'd22 && rp < 12'd28) a_mac <= {a_mac[39:0], gmii_rxd};
            if (rp >= 12'd28 && rp < 12'd32) a_ip  <= {a_ip[23:0], gmii_rxd};
            if (rp >= 12'd38 && rp < 12'd42 && gmii_rxd != FPGA_IP[8*2'(2'd1 - rp[1:0]) +: 8]) ok <= 1'b0;
          end
          if (is_ip) case (rp)
            12'd14: if (gmii_rxd != 8'h45) ok <= 1'b0;
            12'd23: if (gmii_rxd != 8'd17) ok <= 1'b0;
            12'd26, 12'd27, 12'd28, 12'd29: r_ip <= {r_ip[23:0], gmii_rxd};
            12'd30, 12'd31, 12'd32, 12'd33: if (gmii_rxd != FPGA_IP[8*2'(2'd1 - rp[1:0]) +: 8]) ok <= 1'b0;
            12'd34, 12'd35: r_port <= {r_port[7:0], gmii_rxd};
            12'd36: if (gmii_rxd != UDP_PORT[15:8]) ok <= 1'b0;
            12'd37: if (gmii_rxd != UDP_PORT[7:0])  ok <= 1'b0;
            12'd42: if (gmii_rxd != "K") ok <= 1'b0;
            12'd43: if (gmii_rxd != "U") ok <= 1'b0;
            12'd44: if (gmii_rxd != "5") ok <= 1'b0;
            12'd45: if (gmii_rxd != "C") ok <= 1'b0;
            12'd46: r_type <= gmii_rxd;
            12'd47: r_sub  <= gmii_rxd;
            12'd48, 12'd49: r_seq <= {gmii_rxd, r_seq[15:8]};
            12'd50, 12'd51, 12'd52, 12'd53: r_addr <= {gmii_rxd, r_addr[31:8]};
            12'd54, 12'd55, 12'd56, 12'd57: r_cnt <= {gmii_rxd, r_cnt[31:8]};
            12'd89: pay <= {gmii_rxd, acc[255:8]};
            default: ;
          endcase
        end
      endcase
    end
    if (gmii_rst) begin
      rs <= R_WAIT; link <= 1'b0; arp_due <= 1'b0; hb <= 1'b0; cp_on <= 1'b0; cp_n <= '0; aw <= '0; go_tog <= 1'b0; lim_tog <= 1'b0; h_mac <= '1; h_ip <= '1; h_port <= '1; n_ok <= '0; n_crc <= '0; n_full <= '0; n_kb <= '0;
      ok <= 1'b0; bc_us <= 1'b0; is_ip <= 1'b0; is_arp <= 1'b0; rcrc <= '1; rp <= '0; rq <= '0; lim_d <= '0;
    end
  end

  // --------------------------------------------------------------------------
  // Out: ARP answers and answers
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] { T_IDLE, T_STATE, T_PRE, T_BODY, T_FCS, T_GAP } ts_t;
  typedef enum logic { P_ARP, P_ANS } tp_t;
  ts_t          ts; tp_t tp, tp_nx;
  (* ASYNC_REG = "TRUE" *) logic [2:0] sa_s;
  logic [10:0]  tn, tend; logic [3:0] tk; logic [31:0] tcrc; logic [15:0] ip_id, kb;       // kb: number of the KB in this request
  logic [63:0]  sh;
  logic         more;
  assign        tp_nx = arp_due ? P_ARP : P_ANS;
  wire          tx_go = (ts == T_IDLE) && (arp_due || (aw != ar && !sa_s[2]));
  wire          a_rd = af[72]; wire [7:0] a_type = af[71:64]; wire [15:0] a_seq = af[63:48], a_cnt = af[15:0]; wire [31:0] a_addr = af[47:16] + 32'(kb);
  wire [15:0]   udp_len = 16'd24 + 16'd64 + (a_rd ? 16'd1024 : 16'd0), ip_len = udp_len + 16'd20;
  logic [15:0]  ip_sum;
  always_comb begin
    logic [19:0] s;
    s = 20'h4500 + 20'(ip_len) + 20'(ip_id) + 20'h4000 + 20'h4011 + 20'(FPGA_IP[31:16]) + 20'(FPGA_IP[15:0]) + 20'(h_ip[31:16]) + 20'(h_ip[15:0]);
    s = 20'(s[15:0]) + 20'(s[19:16]); s = 20'(s[15:0]) + 20'(s[19:16]); ip_sum = ~s[15:0];
  end
  logic [15:0]  ip_sum_q; always_ff @(posedge gmii_clk) ip_sum_q <= ip_sum;
  wire [335:0]  ip_head  = {h_mac, FPGA_MAC, 16'h0800, 16'h4500, ip_len, ip_id, 16'h4000, 16'h4011, ip_sum_q, FPGA_IP, h_ip, UDP_PORT, h_port, udp_len, 16'h0000};
  wire [335:0]  arp_head = {arp_mac, FPGA_MAC, 16'h0806, 16'h0001, 16'h0800, 16'h0604, 16'h0002, FPGA_MAC, FPGA_IP, arp_mac, arp_ip};
  wire [127:0]  k_head   = {16'd0, kb, a_addr, a_seq, 8'd0, a_type | 8'h80, "C5UK"};      // (the first byte lowest)
  wire [511:0]  st_all   = {96'd0, n_full, n_crc, n_kb, 24'd0, n_ok, st_d};
  wire [10:0]   dn = tn - 11'd58, sn = tn - 11'd122;
  logic [7:0]   tb;
  always_comb begin
    tb = 8'h00;
    if (tn < 11'd42)       tb = (tp == P_ARP) ? arp_head[8*(9'd41 - 9'(tn)) +: 8] : ip_head[8*(9'd41 - 9'(tn)) +: 8];
    else if (tp != P_ARP) begin
      if (tn < 11'd58)       tb = k_head[8*4'(tn - 11'd42) +: 8];
      else if (tn < 11'd122) tb = st_all[8*dn[5:0] +: 8];
      else                   tb = sh[7:0];
    end
  end
  wire step = gmii_tx_step || !gmii_tx_en;
  always_ff @(posedge gmii_clk) begin
    sa_s <= {sa_s[1:0], st_ack_a};
    if (step) case (ts)
      T_IDLE: begin
        gmii_tx_en <= 1'b0; gmii_txd <= 8'h00; tk <= '0;
        if (tx_go) begin
          tp <= tp_nx; ip_id <= ip_id + 16'd1; ts <= (tp_nx == P_ARP) ? T_PRE : T_STATE; st_req <= (tp_nx == P_ANS); tend <= (tp_nx == P_ARP) ? 11'd60 : a_rd ? 11'd1146 : 11'd122;
          rr_a <= {a_addr[7:0], 7'd0}; more <= a_rd && (kb + 16'd1 < a_cnt);
        end
      end
      T_STATE: if (sa_s[2]) ts <= T_PRE;
      T_PRE: begin
        gmii_tx_en <= 1'b1; gmii_txd <= (tk == 4'd7) ? 8'hD5 : 8'h55; tk <= tk + 4'd1;
        if (tk == 4'd7) begin ts <= T_BODY; tn <= '0; tcrc <= '1; end
      end
      T_BODY: begin
        gmii_tx_en <= 1'b1; gmii_txd <= tb; tcrc <= crc8(tcrc, tb); tn <= tn + 11'd1;
        if (tn == 11'd121 || (tn >= 11'd122 && sn[2:0] == 3'd7)) begin sh <= rr_q; rr_a[6:0] <= rr_a[6:0] + 7'd1; end else sh <= {8'h00, sh[63:8]};
        if (tn + 11'd1 == tend) begin ts <= T_FCS; tk <= '0; end
      end
      T_FCS: begin
        gmii_tx_en <= 1'b1; gmii_txd <= ~tcrc[8*tk[1:0] +: 8]; tk <= tk + 4'd1;
        if (tk == 4'd3) begin ts <= T_GAP; tk <= '0; st_req <= 1'b0; if (tp == P_ANS) begin if (more) kb <= kb + 16'd1; else begin kb <= '0; ar <= ar + 5'd1; end end end
      end
      default: begin gmii_tx_en <= 1'b0; gmii_txd <= 8'h00; tk <= tk + 4'd1; if (tk == 4'd15) ts <= T_IDLE; end
    endcase
    if (gmii_rst) begin ts <= T_IDLE; tp <= P_ARP; gmii_tx_en <= 1'b0; gmii_txd <= '0; ip_id <= 16'd1; ar <= '0; kb <= '0; st_req <= 1'b0; tk <= '0; tn <= '0; tend <= 11'd60; rr_a <= '0; more <= 1'b0; end
  end
endmodule
