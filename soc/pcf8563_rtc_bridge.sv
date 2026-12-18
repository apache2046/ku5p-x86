// ============================================================================
// pcf8563_rtc_bridge.sv — Pure-RTL 100 kHz Open-Drain I2C Master for Onboard
//                         NXP PCF8563 Battery-Backed RTC (ALIENTEK ATK-KU5)
//
// Hardware on ATK-KU5 (Bank 84 LVCMOS33, ku5_pin.xdc):
//   - AC13 = iic_scl (open-drain IOBUF)
//   - AC14 = iic_sda (open-drain IOBUF)
//   - PCF8563 7-bit I2C slave address = 0x51 (Write=0xA2, Read=0xA3)
//   - Registers 0x00..0x08:
//       0x00 Control_status_1 (0x00 = normal running, STOP=0)
//       0x01 Control_status_2 (0x00 = alarms/timers off)
//       0x02 VL_seconds       ([7]=VL voltage-low flag, [6:0]=BCD sec 00..59)
//       0x03 Minutes          ([6:0]=BCD min 00..59)
//       0x04 Hours            ([5:0]=BCD hour 00..23)
//       0x05 Days             ([5:0]=BCD day 01..31)
//       0x06 Weekdays         ([2:0]=0..6 Sun..Sat -> CMOS 0x06 = dow + 1)
//       0x07 Century_months   ([7]=C: 0=20xx, 1=19xx; [4:0]=BCD month 01..12)
//       0x08 Years            ([7:0]=BCD year 00..99)
//
// Behavior:
//   - Auto-reads PCF8563 after reset release (with 9-clock SDA bus recovery).
//   - On write_req: writes 0x00..0x08 (clears VL & STOP), then auto-reads back
//     0x02..0x08 to verify chip storage and asserts sync_pulse if valid!
//   - If I2C NACK, VL=1 (dead/uninitialized coin cell), or invalid BCD:
//     rtc_valid stays 0 so pc_soc_top cleanly keeps default 1998-06-15 12:00:00.
// ============================================================================
module pcf8563_rtc_bridge #(
  parameter int CLK_HZ    = 50_000_000,
  parameter int I2C_HZ    = 100_000,
  parameter int BOOT_WAIT = 5000
) (
  input  logic        clk,
  input  logic        rst,

  // Open-drain I2C pads (0 = pull low, 1 = Hi-Z)
  input  logic        scl_in,
  input  logic        sda_in,
  output logic        scl_oe_n,
  output logic        sda_oe_n,

  // Control pulses (clk domain)
  input  logic        read_req,
  input  logic        write_req,
  input  logic [55:0] wr_bcd_time, // {yr[7:0], c_mon[7:0], dow[7:0], day[7:0], hr[7:0], min[7:0], sec[7:0]}

  // Live Readback & Status
  output logic        busy,
  output logic        rtc_valid,
  output logic        rtc_vl,
  output logic        rtc_ack_err,
  output logic [7:0]  done_cnt,
  output logic        sync_pulse,
  output logic [55:0] rd_bcd_time  // {yr[7:0], c_mon[7:0], dow[7:0], day[7:0], hr[7:0], min[7:0], sec[7:0]}
);
  localparam int Q_DIV = (CLK_HZ / (4 * I2C_HZ) > 2) ? (CLK_HZ / (4 * I2C_HZ)) : 2;
  localparam logic [7:0] PCF_ADDR_W = 8'hA2; // 7'h51 << 1 | 0
  localparam logic [7:0] PCF_ADDR_R = 8'hA3; // 7'h51 << 1 | 1

  // 2-FF input synchronizer for async I2C pads
  (* ASYNC_REG = "TRUE" *) logic [1:0] scl_sync;
  (* ASYNC_REG = "TRUE" *) logic [1:0] sda_sync;
  always_ff @(posedge clk) begin
    if (rst) begin
      scl_sync <= 2'b11;
      sda_sync <= 2'b11;
    end else begin
      scl_sync <= {scl_sync[0], scl_in};
      sda_sync <= {sda_sync[0], sda_in};
    end
  end
  wire sda_s = sda_sync[1];

  // Quarter-bit tick generator
  logic [15:0] q_cnt_q;
  wire         q_tick = (q_cnt_q == 16'(Q_DIV - 1));

  // BCD validity helper
  function automatic logic bcd_valid(input logic [7:0] v, input logic [7:0] lo_v, input logic [7:0] hi_v);
    return (v[3:0] <= 4'd9) && (v[7:4] <= 4'd9) && (v >= lo_v) && (v <= hi_v);
  endfunction

  // High-level FSM + low-level I2C byte engine
  typedef enum logic [3:0] {
    ST_BOOT_WAIT = 4'd0,
    ST_RECOVER   = 4'd1,
    ST_IDLE      = 4'd2,
    ST_START     = 4'd3,
    ST_TX_BYTE   = 4'd4,
    ST_TX_ACK    = 4'd5,
    ST_RX_BYTE   = 4'd6,
    ST_RX_ACK    = 4'd7,
    ST_STOP      = 4'd8,
    ST_NEXT      = 4'd9
  } st_t;

  // Operation phases:
  //   Write op (is_wr_q=1):
  //     phase 0..10: START, 0xA2, 0x00, ctrl1(0), ctrl2(0), sec..yr (9 bytes), STOP -> chain to read!
  //   Read op (is_wr_q=0):
  //     phase 0..2 : START, 0xA2, 0x02, STOP
  //     phase 3..10: START, 0xA3, RX 7 bytes (0x02..0x08), STOP -> validate & commit!
  st_t         st_q;
  logic [15:0] wait_cnt_q;
  logic [1:0]  q_ph_q;     // 0..3 quarter phase within bit/start/stop
  logic [2:0]  bit_idx_q;  // 7..0 bit counter
  logic [3:0]  rec_cnt_q;  // 9 recovery clocks
  logic [3:0]  step_q;     // byte step inside current op
  logic        is_wr_q;
  logic        chain_rd_q; // 1 -> after write completes, immediately perform readback
  logic        pend_rd_q, pend_wr_q;
  logic [55:0] wr_lat_q, pend_wr_data_q;
  logic [7:0]  tx_shf_q, rx_shf_q;
  logic        rx_send_nack_q;
  logic        err_q;
  logic [7:0]  rd_buf_q [0:6]; // raw regs 0x02..0x08

  // Initial slave address byte sent right after START
  wire [7:0] start_addr_byte = (!is_wr_q && (step_q == 4'd3)) ? PCF_ADDR_R : PCF_ADDR_W;

  assign busy = (st_q != ST_IDLE);

  always_ff @(posedge clk) begin
    sync_pulse <= 1'b0;
    if (rst) begin
      st_q           <= ST_BOOT_WAIT;
      wait_cnt_q     <= 16'd0;
      q_cnt_q        <= 16'd0;
      q_ph_q         <= 2'd0;
      bit_idx_q      <= 3'd0;
      rec_cnt_q      <= 4'd0;
      step_q         <= 4'd0;
      is_wr_q        <= 1'b0;
      chain_rd_q     <= 1'b0;
      pend_rd_q      <= 1'b0;
      pend_wr_q      <= 1'b0;
      wr_lat_q       <= 56'd0;
      pend_wr_data_q <= 56'd0;
      tx_shf_q       <= 8'd0;
      rx_shf_q       <= 8'd0;
      rx_send_nack_q <= 1'b0;
      err_q          <= 1'b0;
      scl_oe_n       <= 1'b1;
      sda_oe_n       <= 1'b1;
      rtc_valid      <= 1'b0;
      rtc_vl         <= 1'b1;
      rtc_ack_err    <= 1'b0;
      done_cnt       <= 8'd0;
      rd_bcd_time    <= 56'd0;
      for (int i = 0; i < 7; i++) rd_buf_q[i] <= 8'd0;
    end else begin
      // Capture incoming requests even while busy (write has priority over read)
      if (write_req) begin
        pend_wr_q      <= 1'b1;
        pend_wr_data_q <= wr_bcd_time;
      end
      if (read_req) begin
        pend_rd_q <= 1'b1;
      end

      // Quarter-bit baud counter
      if (q_tick) q_cnt_q <= 16'd0;
      else        q_cnt_q <= q_cnt_q + 16'd1;

      case (st_q)
        ST_BOOT_WAIT: begin
          scl_oe_n <= 1'b1;
          sda_oe_n <= 1'b1;
          if (wait_cnt_q >= 16'(BOOT_WAIT)) begin
            // Always run 9-clock bus recovery on cold boot in case SDA was held low
            rec_cnt_q <= 4'd0;
            q_ph_q    <= 2'd0;
            q_cnt_q   <= 16'd0;
            st_q      <= ST_RECOVER;
          end else begin
            wait_cnt_q <= wait_cnt_q + 16'd1;
          end
        end

        ST_RECOVER: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b0; sda_oe_n <= 1'b1; q_ph_q <= 2'd1; end
              2'd1: begin scl_oe_n <= 1'b1; sda_oe_n <= 1'b1; q_ph_q <= 2'd2; end
              2'd2: begin scl_oe_n <= 1'b1; sda_oe_n <= 1'b1; q_ph_q <= 2'd3; end
              default: begin
                scl_oe_n <= 1'b0;
                q_ph_q   <= 2'd0;
                if (rec_cnt_q == 4'd8) begin
                  // Finish recovery with clean STOP, then auto-read PCF8563!
                  pend_rd_q <= 1'b1;
                  err_q     <= 1'b0;
                  step_q    <= 4'd15; // sentinel: recovery STOP -> go ST_IDLE
                  st_q      <= ST_STOP;
                end else begin
                  rec_cnt_q <= rec_cnt_q + 4'd1;
                end
              end
            endcase
          end
        end

        ST_IDLE: begin
          scl_oe_n <= 1'b1;
          sda_oe_n <= 1'b1;
          if (pend_wr_q) begin
            pend_wr_q  <= 1'b0;
            pend_rd_q  <= 1'b0;
            wr_lat_q   <= pend_wr_data_q;
            is_wr_q    <= 1'b1;
            chain_rd_q <= 1'b1;
            step_q     <= 4'd0;
            err_q      <= 1'b0;
            q_ph_q     <= 2'd0;
            q_cnt_q    <= 16'd0;
            st_q       <= ST_START;
          end else if (pend_rd_q || chain_rd_q) begin
            pend_rd_q  <= 1'b0;
            chain_rd_q <= 1'b0;
            is_wr_q    <= 1'b0;
            step_q     <= 4'd0;
            err_q      <= 1'b0;
            q_ph_q     <= 2'd0;
            q_cnt_q    <= 16'd0;
            st_q       <= ST_START;
          end
        end

        ST_START: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b1; sda_oe_n <= 1'b1; q_ph_q <= 2'd1; end // bus idle high
              2'd1: begin scl_oe_n <= 1'b1; sda_oe_n <= 1'b0; q_ph_q <= 2'd2; end // START: SDA falls while SCL high
              2'd2: begin scl_oe_n <= 1'b0; sda_oe_n <= 1'b0; q_ph_q <= 2'd3; end // pull SCL low
              default: begin
                tx_shf_q  <= start_addr_byte;
                bit_idx_q <= 3'd7;
                q_ph_q    <= 2'd0;
                st_q      <= ST_TX_BYTE;
              end
            endcase
          end
        end

        ST_TX_BYTE: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b0; sda_oe_n <= tx_shf_q[7]; q_ph_q <= 2'd1; end // setup SDA
              2'd1: begin scl_oe_n <= 1'b1; q_ph_q <= 2'd2; end                          // SCL rises
              2'd2: begin scl_oe_n <= 1'b1; q_ph_q <= 2'd3; end                          // SCL high hold
              default: begin
                scl_oe_n <= 1'b0;
                q_ph_q   <= 2'd0;
                if (bit_idx_q == 3'd0) begin
                  st_q <= ST_TX_ACK;
                end else begin
                  tx_shf_q  <= {tx_shf_q[6:0], 1'b0};
                  bit_idx_q <= bit_idx_q - 3'd1;
                end
              end
            endcase
          end
        end

        ST_TX_ACK: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b0; sda_oe_n <= 1'b1; q_ph_q <= 2'd1; end // release SDA for slave ACK
              2'd1: begin scl_oe_n <= 1'b1; q_ph_q <= 2'd2; end                   // SCL rises
              2'd2: begin
                if (sda_s) err_q <= 1'b1; // SDA=1 -> NACK!
                q_ph_q <= 2'd3;
              end
              default: begin
                scl_oe_n <= 1'b0;
                q_ph_q   <= 2'd0;
                st_q     <= ST_NEXT;
              end
            endcase
          end
        end

        ST_RX_BYTE: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b0; sda_oe_n <= 1'b1; q_ph_q <= 2'd1; end // release SDA
              2'd1: begin scl_oe_n <= 1'b1; q_ph_q <= 2'd2; end                   // SCL rises
              2'd2: begin
                rx_shf_q <= {rx_shf_q[6:0], sda_s};
                q_ph_q   <= 2'd3;
              end
              default: begin
                scl_oe_n <= 1'b0;
                q_ph_q   <= 2'd0;
                if (bit_idx_q == 3'd0) begin
                  st_q <= ST_RX_ACK;
                end else begin
                  bit_idx_q <= bit_idx_q - 3'd1;
                end
              end
            endcase
          end
        end

        ST_RX_ACK: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b0; sda_oe_n <= rx_send_nack_q; q_ph_q <= 2'd1; end // 0=ACK, 1=NACK
              2'd1: begin scl_oe_n <= 1'b1; q_ph_q <= 2'd2; end
              2'd2: begin scl_oe_n <= 1'b1; q_ph_q <= 2'd3; end
              default: begin
                scl_oe_n <= 1'b0;
                q_ph_q   <= 2'd0;
                // Store captured byte into rd_buf_q[step_q - 4] (step_q = 4..10 -> idx 0..6)
                begin
                  logic [3:0] rx_off;
                  rx_off = step_q - 4'd4;
                  rd_buf_q[rx_off[2:0]] <= rx_shf_q;
                end
                st_q <= ST_NEXT;
              end
            endcase
          end
        end

        ST_NEXT: begin
          if (err_q) begin
            q_ph_q <= 2'd0;
            st_q   <= ST_STOP;
          end else if (is_wr_q) begin
            // Write steps 0..10 (11 bytes total: A2, 00, ctrl1, ctrl2, sec..yr)
            if (step_q == 4'd10) begin
              q_ph_q <= 2'd0;
              st_q   <= ST_STOP;
            end else begin
              step_q    <= step_q + 4'd1;
              bit_idx_q <= 3'd7;
              q_ph_q    <= 2'd0;
              case (step_q + 4'd1)
                4'd1:    tx_shf_q <= 8'h00;
                4'd2:    tx_shf_q <= 8'h00;
                4'd3:    tx_shf_q <= 8'h00;
                4'd4:    tx_shf_q <= {1'b0, wr_lat_q[6:0]};
                4'd5:    tx_shf_q <= {1'b0, wr_lat_q[14:8]};
                4'd6:    tx_shf_q <= {2'b00, wr_lat_q[21:16]};
                4'd7:    tx_shf_q <= {2'b00, wr_lat_q[29:24]};
                4'd8:    tx_shf_q <= {5'd0, wr_lat_q[34:32]};
                4'd9:    tx_shf_q <= {wr_lat_q[47], 2'b00, wr_lat_q[44:40]};
                default: tx_shf_q <= wr_lat_q[55:48];
              endcase
              st_q <= ST_TX_BYTE;
            end
          end else begin
            // Read op:
            //   step 0: sent 0xA2 -> step 1: send 0x02
            //   step 1: sent 0x02 -> STOP, then step 3: START + 0xA3
            //   step 3: sent 0xA3 -> step 4..10: RX bytes 0..6 (NACK on step 10!)
            if (step_q == 4'd0) begin
              step_q    <= 4'd1;
              tx_shf_q  <= 8'h02;
              bit_idx_q <= 3'd7;
              q_ph_q    <= 2'd0;
              st_q      <= ST_TX_BYTE;
            end else if (step_q == 4'd1) begin
              step_q <= 4'd2; // STOP between pointer write and read phase
              q_ph_q <= 2'd0;
              st_q   <= ST_STOP;
            end else if (step_q == 4'd10) begin
              q_ph_q <= 2'd0;
              st_q   <= ST_STOP;
            end else begin
              // step 3..9 -> RX next byte (step 4..10)
              step_q         <= step_q + 4'd1;
              rx_send_nack_q <= (step_q == 4'd9); // step 10 is last byte (byte 6 = year) -> send NACK
              rx_shf_q       <= 8'd0;
              bit_idx_q      <= 3'd7;
              q_ph_q         <= 2'd0;
              st_q           <= ST_RX_BYTE;
            end
          end
        end

        ST_STOP: begin
          if (q_tick) begin
            case (q_ph_q)
              2'd0: begin scl_oe_n <= 1'b0; sda_oe_n <= 1'b0; q_ph_q <= 2'd1; end // SDA low while SCL low
              2'd1: begin scl_oe_n <= 1'b1; sda_oe_n <= 1'b0; q_ph_q <= 2'd2; end // SCL rises
              2'd2: begin scl_oe_n <= 1'b1; sda_oe_n <= 1'b1; q_ph_q <= 2'd3; end // STOP: SDA rises while SCL high
              default: begin
                q_ph_q <= 2'd0;
                if (step_q == 4'd15) begin
                  // Bus recovery finished
                  st_q <= ST_IDLE;
                end else if (!is_wr_q && !err_q && (step_q == 4'd2)) begin
                  // Finished pointer write (0xA2, 0x02) -> now START + 0xA3 to read 7 bytes!
                  step_q <= 4'd3;
                  st_q   <= ST_START;
                end else begin
                  // Transaction complete!
                  rtc_ack_err <= err_q;
                  done_cnt    <= done_cnt + 8'd1;
                  if (is_wr_q) begin
                    if (err_q) begin
                      chain_rd_q <= 1'b0;
                      rtc_valid  <= 1'b0;
                    end
                    st_q <= ST_IDLE;
                  end else begin
                    logic        raw_vl, ok_all;
                    logic [7:0]  v_sec, v_min, v_hr, v_day, v_dow, v_mon, v_yr, v_cmon;
                    raw_vl = rd_buf_q[0][7];
                    v_sec  = {1'b0, rd_buf_q[0][6:0]};
                    v_min  = {1'b0, rd_buf_q[1][6:0]};
                    v_hr   = {2'b00, rd_buf_q[2][5:0]};
                    v_day  = {2'b00, rd_buf_q[3][5:0]};
                    v_dow  = {5'd0, rd_buf_q[4][2:0]};
                    v_mon  = {3'd0, rd_buf_q[5][4:0]};
                    v_cmon = {rd_buf_q[5][7], 2'b00, rd_buf_q[5][4:0]};
                    v_yr   = rd_buf_q[6];
                    ok_all = !err_q && !raw_vl &&
                             bcd_valid(v_sec, 8'h00, 8'h59) &&
                             bcd_valid(v_min, 8'h00, 8'h59) &&
                             bcd_valid(v_hr,  8'h00, 8'h23) &&
                             bcd_valid(v_day, 8'h01, 8'h31) &&
                             (v_dow <= 8'd6) &&
                             bcd_valid(v_mon, 8'h01, 8'h12) &&
                             bcd_valid(v_yr,  8'h00, 8'h99);
                    rtc_vl      <= raw_vl;
                    rtc_valid   <= ok_all;
                    rd_bcd_time <= {v_yr, v_cmon, v_dow, v_day, v_hr, v_min, v_sec};
                    sync_pulse  <= ok_all;
                    st_q        <= ST_IDLE;
                  end
                end
              end
            endcase
          end
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end
endmodule
