// ============================================================================
// ku5_vhid.sv — a PS/2 keyboard and a PS/2 wheel mouse without wires: the bytes go straight into the keyboard controller (ps2.v, inputs vk_* / vm_*).
//
//   Input      in packets from the host (ku5_net.sv, type 12): up to 16 bytes of key codes (set 2) and one mouse event; taken as a whole when
//              there is room, so nothing is lost or taken twice.
//   Keyboard   keys wait in a queue of 64 bytes, behind the answers to commands. The next byte comes no sooner than GAP after the program has
//              read the last one (a keyboard needs 0.7 ms for a byte): old programs read port 60h twice.
//   Mouse      adds up what it cannot report yet, like a real one: reports of -255 .. 255 a coordinate, every REPORT at most. Each change of a
//              button gets a report of its own, at the place where it was (8 of them can wait; a way too long for one report: in the last one).
//              A packet waits for room, but not longer than WAIT without a report: a mouse that may not report must not stop the keys. Then
//              movement and buttons are added up like in the counters of a real mouse until it reports again.
//              Wheel after the knock of the IntelliMouse driver (sample rates 200, 100, 80): device number 3, 4 bytes a report.
// ============================================================================
module ku5_vhid #(
  parameter int CLK_HZ    = 164_000_000,
  parameter int GAP_US    = 300,
  parameter int REPORT_US = 5000,
  parameter int WAIT_US   = 200000
) (
  input  logic         clk, rst,
  // ---- from the host ----
  input  logic         in_req, input logic [191:0] in_d, output logic in_ack,
  // ---- to the keyboard controller ----
  input  logic         ob_empty,                     // nothing waits for the program at port 60h
  output logic         vk_v, output logic [7:0] vk_d, output logic vk_a, input logic vk_take,       // a byte of the keyboard, until taken; it belongs to an answer
  input  logic         vk_cmd,                       // the program wrote a byte to the keyboard
  output logic         vm_v, output logic [7:0] vm_d, output logic vm_a, input logic vm_take,
  input  logic         vm_cmd,
  input  logic [7:0]   v_cmd_d,
  // ---- state ----
  output logic [2:0]   leds,                         // caps, num, scroll lock
  output logic         kb_on, ms_on, output logic [7:0] ms_id,
  output logic [6:0]   kq_n                          // key bytes that wait
);
  localparam int US = CLK_HZ / 1_000_000;
  logic [$clog2(US)-1:0] us_c; logic us;
  always_ff @(posedge clk) if (rst) begin us_c <= '0; us <= 1'b0; end else begin us <= (us_c == ($bits(us_c))'(US - 1)); us_c <= (us_c == ($bits(us_c))'(US - 1)) ? '0 : us_c + 1'b1; end

  // the parts of an input packet
  wire signed [15:0] i_x = in_d[15:0], i_y = in_d[31:16];  wire signed [7:0] i_z = in_d[39:32];
  wire         [2:0] i_b = in_d[42:40]; wire i_m = in_d[47]; wire [4:0] i_n = in_d[52:48];

  // --------------------------------------------------------------------------
  // Keyboard
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [7:0] kq [0:63];
  logic [6:0]   kw, kr;                              // written, read
  logic [127:0] in_k; always_ff @(posedge clk) if (in_ack) in_k <= in_d[191:64];
  logic [4:0]   fill;                                // bytes of the packet still to put in
  logic [3:0]   fi;
  logic [1:0]   ka_n; logic [23:0] ka;               // answer: up to 3 bytes, the first one lowest
  logic [7:0]   kc;                                  // command that waits for its parameter
  logic [7:0]   klast;
  logic [9:0]   kgap;                                // microseconds since port 60h was read
  assign kq_n = kw - kr;
  wire          kpar = kc[7] && !v_cmd_d[7];         // the parameter; a command in its place is done as a command, the old one is given up
  wire          k_room = (kq_n <= 7'd48 || i_n == 0) && (fill == 0);

  always_ff @(posedge clk) begin
    // a byte is taken: done with it (also when a command comes in the same clock)
    if (vk_v && vk_take) begin
      vk_v <= 1'b0; klast <= vk_d;
      if (ka_n != 0) begin ka_n <= ka_n - 2'd1; ka <= {8'd0, ka[23:8]}; end else kr <= kr + 7'd1;
    end
    else if (!ob_empty) vk_v <= 1'b0;                  // the other device was first: again after the next gap
    // a command
    if (vk_cmd) begin
      kc <= 8'h00; ka_n <= 2'd1; ka <= 24'h0000FA; vk_v <= 1'b0;                       // (a byte that was not taken comes again after the answer)
      if (kpar) begin
        if (kc == 8'hED) leds <= {v_cmd_d[2], v_cmd_d[1], v_cmd_d[0]};
        if (kc == 8'hF0 && v_cmd_d == 8'h00) begin ka_n <= 2'd2; ka <= 24'h0002FA; end
      end else
        case (v_cmd_d)
          8'hFF: begin ka_n <= 2'd2; ka <= 24'h00AAFA; leds <= 3'd0; kb_on <= 1'b1; kr <= kw + 7'(fill); end     // (also what is still to be put in)
          8'hF2: begin ka_n <= 2'd3; ka <= 24'h83ABFA; end
          8'hEE: ka <= 24'h0000EE;
          8'hFE: ka <= {16'd0, vk_take ? vk_d : klast};
          8'hED, 8'hF0, 8'hF3: kc <= v_cmd_d;
          8'hF4: kb_on <= 1'b1;
          8'hF5: kb_on <= 1'b0;
          8'hF6: kb_on <= 1'b1;
          default: ;
        endcase
    end
    // the next byte: answers first; keys only while the keyboard is on
    else if (!vk_v && ob_empty && kgap >= 10'(GAP_US)) begin
      if (ka_n != 0)                    begin vk_v <= 1'b1; vk_d <= ka[7:0]; end
      else if (kb_on && kq_n != 0 && !kc[7]) begin vk_v <= 1'b1; vk_d <= kq[kr[5:0]]; end
    end
    if (!ob_empty || vk_v) kgap <= '0; else if (us && kgap != '1) kgap <= kgap + 10'd1;
    if (!vk_v) vk_a <= (ka_n != 0);                    // the byte that is offered next belongs to an answer
    // keys of a packet, one byte a clock
    if (in_ack) begin fill <= i_n; fi <= '0; end
    else if (fill != 0) begin fill <= fill - 5'd1; fi <= fi + 4'd1; end
    if (fill != 0) begin kq[kw[5:0]] <= in_k[8*fi +: 8]; kw <= kw + 7'd1; end
    if (rst) begin kw <= '0; kr <= '0; fill <= '0; ka_n <= '0; kc <= '0; vk_v <= 1'b0; leds <= '0; kb_on <= 1'b1; kgap <= '0; klast <= '0; end
  end

  // --------------------------------------------------------------------------
  // Mouse: "sum" takes the movement until a button changes. The change ends it: what comes later begins a new sum, the old one goes to the queue
  // --------------------------------------------------------------------------
  typedef struct packed { logic [2:0] b; logic signed [15:0] x, y; logic signed [7:0] z; } ev_t;     // a way and the buttons at its end
  function automatic logic signed [16:0] add17(input logic signed [15:0] a, b); return {a[15], a} + {b[15], b}; endfunction
  function automatic logic signed [8:0]  add9(input logic signed [7:0] a, b);   return {a[7], a} + {b[7], b}; endfunction
  function automatic logic signed [15:0] sat16(input logic signed [16:0] a); return (a[16] != a[15]) ? {a[16], {15{!a[16]}}} : a[15:0]; endfunction
  function automatic logic signed [7:0]  sat8(input logic signed [8:0] a);   return (a[8] != a[7]) ? {a[8], {7{!a[8]}}} : a[7:0]; endfunction
  function automatic logic signed [8:0] part(input logic signed [15:0] a); return (a > 16'sd255) ? 9'sd255 : (a < -16'sd255) ? -9'sd255 : a[8:0]; endfunction
  function automatic logic signed [3:0] part_z(input logic signed [7:0] a); return (a > 8'sd7) ? 4'sd7 : (a < -8'sd7) ? -4'sd7 : a[3:0]; endfunction

  ev_t          sum, cur, ev;  logic sum_v, sum_c, cur_v;   // being added up (sum_c: a button changes at its end); being reported
  logic [2:0]   mb, rb;                              // buttons at the end of all that is known; in the last report
  (* ram_style = "distributed" *) ev_t mq [0:7]; logic [3:0] mw, mr;
  wire          mq_full = (4'(mw - mr) == 4'd8), mq_some = (mw != mr);
  wire          wheel = (ms_id == 8'd3);             // (before the knock there is no wheel)
  assign ev = '{b: i_b, x: i_x, y: i_y, z: wheel ? i_z : 8'sd0};
  wire          e_new = (i_b != mb), e_any = e_new || (i_x != 0) || (i_y != 0) || (ev.z != 0);
  wire signed [16:0] sx = add17(sum.x, ev.x), sy = add17(sum.y, ev.y);  wire signed [8:0] sz = add9(sum.z, ev.z);
  wire          e_big = (sx[16] != sx[15]) || (sy[16] != sy[15]) || (sz[8] != sz[7]);      // too much for one sum
  wire          e_own = sum_v && (sum_c || e_big);   // needs a sum of its own
  logic [17:0]  wt; logic stuck;                     // a packet waits for room since ... us; too long, until the next report nothing waits
  wire          m_room = !i_m || !e_any || !e_own || !mq_full || stuck;
  assign in_ack = in_req && !in_ack_q && k_room && m_room;
  logic         in_ack_q; always_ff @(posedge clk) in_ack_q <= in_ack && !rst;

  logic [2:0]   ma_n; logic [31:0] ma;               // answer or report, the first byte lowest
  logic [7:0]   mc, mres, mrate, mrate1; logic mremote, mscale;
  logic [9:0]   mgap; logic [12:0] mtime;
  logic         m_more;
  wire signed [8:0] px = part(cur.x), py = part(cur.y); wire signed [3:0] pz = part_z(cur.z);
  wire          r_last = (cur.x == 16'(px)) && (cur.y == 16'(py)) && (!wheel || cur.z == 8'(pz));      // nothing is left for another report; before that the buttons are the old ones
  wire  [31:0]  report = {{4{pz[3]}}, pz, py[7:0], px[7:0], 2'b00, py[8], px[8], 1'b1, r_last ? cur.b : rb};
  logic         m_rep;                               // ma is a report of cur
  wire          listen = ms_on || mremote;
  wire          mfree = (ma_n == 0) && !vm_v && !mc[7];
  wire          mpar = mc[7] && (v_cmd_d[7:5] != 3'b111);     // the parameter of E8 or F3 (see kpar)

  always_ff @(posedge clk) begin
    // movement of the host
    if (in_ack && i_m && e_any) begin
      mb <= i_b; sum_v <= 1'b1; sum_c <= e_new;
      if (!sum_v)                 sum <= ev;
      else if (e_own && !mq_full) begin mq[mw[2:0]] <= sum; mw <= mw + 4'd1; sum <= ev; end
      else                        begin sum <= '{b: i_b, x: sat16(sx), y: sat16(sy), z: sat8(sz)}; sum_c <= sum_c || e_new; end
    end else if (!cur_v) begin                       // the oldest one is next (not in the clock in which it is added to)
      if (mq_some)    begin cur <= mq[mr[2:0]]; mr <= mr + 4'd1; cur_v <= 1'b1; end
      else if (sum_v) begin cur <= sum; sum_v <= 1'b0; cur_v <= 1'b1; end
    end

    if (!in_req || m_room) wt <= '0; else if (us) begin wt <= wt + 18'd1; if (wt == 18'(WAIT_US)) stuck <= 1'b1; end

    if (mtime != 0 && us) mtime <= mtime - 13'd1;
    if (vm_v && vm_take) begin                       // a byte is taken (also when a command comes in the same clock); a report counts when its last byte is taken
      vm_v <= 1'b0; ma_n <= ma_n - 3'd1; ma <= {8'd0, ma[31:8]};
      if (m_rep && ma_n == 3'd1) take_part;
    end else if (!ob_empty) vm_v <= 1'b0;
    if (vm_cmd) begin
      mc <= 8'h00; ma_n <= 3'd1; ma <= 32'h000000FA; vm_a <= 1'b1; vm_v <= 1'b0; m_rep <= 1'b0; m_more <= 1'b0;      // (a report that is cut off comes again as a whole)
      if (mpar && mc == 8'hE8) mres <= v_cmd_d;
      else if (mpar) begin
        mrate <= v_cmd_d; mrate1 <= mrate; if (mrate1 == 8'd200 && mrate == 8'd100 && v_cmd_d == 8'd80) ms_id <= 8'd3;
      end else
        case (v_cmd_d)
          8'hFF: begin ma_n <= 3'd3; ma <= 32'h0000AAFA; ms_on <= 1'b0; ms_id <= 8'd0; mres <= 8'd2; mrate <= 8'd100; mrate1 <= 8'd0; mremote <= 1'b0; mscale <= 1'b0; end
          8'hF2: begin ma_n <= 3'd2; ma <= {16'd0, ms_id, 8'hFA}; end
          8'hE9: begin ma_n <= 3'd4; ma <= {mrate, mres, 1'b0, mremote, ms_on, mscale, 1'b0, mb[0], mb[2], mb[1], 8'hFA}; end
          8'hEB: begin ma_n <= 3'd1; m_more <= 1'b1; end             // one report now
          8'hF4: ms_on <= 1'b1;                                      // (what was there before is forgotten: below)
          8'hF5: ms_on <= 1'b0;
          8'hF6: begin ms_on <= 1'b0; mres <= 8'd2; mrate <= 8'd100; mrate1 <= 8'd0; mremote <= 1'b0; mscale <= 1'b0; end
          8'hF0: mremote <= 1'b1;
          8'hEA: mremote <= 1'b0;
          8'hE6: mscale <= 1'b0;
          8'hE7: mscale <= 1'b1;
          8'hE8, 8'hF3: mc <= v_cmd_d;
          default: ;
        endcase
    end else if (ma_n != 0) begin
      if (!vm_v && ob_empty && mgap >= 10'(GAP_US)) begin vm_v <= 1'b1; vm_d <= ma[7:0]; end
    end else if (mfree && m_more) begin              // asked for: a report even without movement (what waits is there after a clock or two)
      if (cur_v || !(sum_v || mq_some)) begin m_more <= 1'b0; ma <= cur_v ? report : {24'd0, 5'b00001, mb}; ma_n <= wheel ? 3'd4 : 3'd3; m_rep <= cur_v; end
    end else if (mfree && cur_v && ms_on && !mremote && mtime == 0) begin
      ma <= report; ma_n <= wheel ? 3'd4 : 3'd3; vm_a <= 1'b0; m_rep <= 1'b1; mtime <= 13'(REPORT_US);
    end
    // nobody listens, or reporting is switched on: what has been until now is forgotten
    if (!listen || (vm_cmd && !mpar && v_cmd_d == 8'hF4)) begin sum_v <= 1'b0; cur_v <= 1'b0; mw <= '0; mr <= '0; rb <= (in_ack && i_m) ? i_b : mb; end
    if (!ob_empty || vm_v) mgap <= '0; else if (us && mgap != '1) mgap <= mgap + 10'd1;
    if (rst) begin
      sum_v <= 1'b0; cur_v <= 1'b0; mb <= '0; mw <= '0; mr <= '0; ma_n <= '0; mc <= '0; vm_v <= 1'b0; ms_on <= 1'b0; ms_id <= '0; mres <= 8'd2; mrate <= 8'd100; mrate1 <= '0; mremote <= 1'b0; mscale <= 1'b0;
      m_more <= 1'b0; m_rep <= 1'b0; rb <= '0; wt <= '0; stuck <= 1'b0; mtime <= '0; mgap <= '0;
    end
  end
  // what the report has told is done; the rest comes in the next one
  task automatic take_part;
    m_rep <= 1'b0; wt <= '0; stuck <= 1'b0; cur.x <= cur.x - 16'(px); cur.y <= cur.y - 16'(py); cur.z <= wheel ? cur.z - 8'(pz) : 8'sd0;
    if (r_last) begin cur_v <= 1'b0; rb <= cur.b; end
  endtask
endmodule
