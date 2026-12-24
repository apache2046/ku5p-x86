// ============================================================================
// pc_audio_mixer.sv — Saturating 24-bit 48 kHz Stereo Audio Mixer
// Combines Sound Blaster 16 (PCM), OPL3 (FM Synth), and PC Speaker (PIT ch2)
// into 24-bit signed 48 kHz stereo PCM frames for HDMI Audio Packets & Sim WAV.
// ============================================================================
module pc_audio_mixer (
  input  logic               clk,
  input  logic               rst,
  input  logic [27:0]        clock_rate,

  // Raw audio sources (clk domain; OPL3 samples latched cleanly on 48kHz strobe)
  input  logic signed [15:0] sample_sb_l,
  input  logic signed [15:0] sample_sb_r,
  input  logic signed [15:0] sample_opl_l,
  input  logic signed [15:0] sample_opl_r,
  input  logic               speaker_out,

  // SB16 mixer volume controls (5-bit linear-ish attenuation, 0..31)
  input  logic [4:0]         vol_master_l,
  input  logic [4:0]         vol_master_r,
  input  logic [4:0]         vol_voice_l,
  input  logic [4:0]         vol_voice_r,
  input  logic [4:0]         vol_midi_l,
  input  logic [4:0]         vol_midi_r,
  input  logic [1:0]         vol_spk,

  // 48 kHz stereo 24-bit output (clk domain)
  output logic               sample_valid,
  output logic signed [23:0] sample_l,
  output logic signed [23:0] sample_r
);
  // Exact NCO for 48,000 Hz sample tick from clock_rate
  logic [28:0] nco_acc_q;
  wire  [28:0] nco_next = nco_acc_q + 29'd48000;
  wire         tick_48k = (nco_next >= {1'b0, clock_rate}) && (clock_rate != 28'd0);

  // Simple shift-based volume gain (0..31 -> 5-bit unsigned multiplier into signed 16b)
  function automatic logic signed [21:0] scale_ch(
    input logic signed [15:0] s,
    input logic [4:0]         vol
  );
    logic signed [21:0] prod;
    prod = $signed(s) * $signed({1'b0, vol});
    return prod; // range approx +/- 32768 * 31 = +/- 1,015,808 (fits 21 bits signed)
  endfunction

  function automatic logic signed [23:0] sat24(input logic signed [25:0] x);
    if (x > 26'sd8388607)       return 24'sd8388607;
    else if (x < -26'sd8388608) return -24'sd8388608;
    else                        return x[23:0];
  endfunction

  // PC Speaker DC-centered square wave (+/- 4096 scaled by vol_spk)
  wire signed [15:0] spk_raw = speaker_out ? 16'sd4096 : -16'sd4096;
  wire signed [21:0] spk_scaled = (vol_spk == 2'd0) ? 22'sd0 :
                                  (vol_spk == 2'd1) ? ($signed({{6{spk_raw[15]}}, spk_raw}) <<< 2) :
                                  (vol_spk == 2'd2) ? ($signed({{6{spk_raw[15]}}, spk_raw}) <<< 3) :
                                                      ($signed({{6{spk_raw[15]}}, spk_raw}) <<< 4);

  // The products with the channel volumes have registers (those of the DSP blocks), and the master volume follows them: two multiplications and two
  // additions in one clock took 3.9 ns of logic. The 48 kHz tick takes what the sources showed one clock earlier.
  logic signed [21:0] sb_l, sb_r, fm_l, fm_r, spk;
  logic [4:0]         mst_l, mst_r;
  always_ff @(posedge clk) begin
    sb_l  <= scale_ch(sample_sb_l,  vol_voice_l);
    sb_r  <= scale_ch(sample_sb_r,  vol_voice_r);
    fm_l  <= scale_ch(sample_opl_l, vol_midi_l);
    fm_r  <= scale_ch(sample_opl_r, vol_midi_r);
    spk   <= spk_scaled;
    mst_l <= vol_master_l;
    mst_r <= vol_master_r;
  end

  logic signed [23:0] mix_l_c, mix_r_c;
  always_comb begin
    logic signed [23:0] sum_l, sum_r;
    logic signed [29:0] m_l, m_r;
    // Sum channels (22b + 22b + 22b -> 24b signed)
    sum_l = {{2{sb_l[21]}}, sb_l} + {{2{fm_l[21]}}, fm_l} + {{2{spk[21]}}, spk};
    sum_r = {{2{sb_r[21]}}, sb_r} + {{2{fm_r[21]}}, fm_r} + {{2{spk[21]}}, spk};
    // Apply master volume (0..31) and shift into 24-bit full scale
    m_l   = ($signed(sum_l) * $signed({1'b0, mst_l})) >>> 3;
    m_r   = ($signed(sum_r) * $signed({1'b0, mst_r})) >>> 3;
    mix_l_c = sat24(m_l[25:0]);
    mix_r_c = sat24(m_r[25:0]);
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      nco_acc_q    <= 29'd0;
      sample_valid <= 1'b0;
      sample_l     <= 24'sd0;
      sample_r     <= 24'sd0;
    end else begin
      sample_valid <= 1'b0;
      if (tick_48k) begin
        nco_acc_q    <= nco_next - {1'b0, clock_rate};
        sample_valid <= 1'b1;
        sample_l     <= mix_l_c;
        sample_r     <= mix_r_c;
      end else if (clock_rate != 28'd0) begin
        nco_acc_q <= nco_next;
      end
    end
  end
endmodule
