// audio_cdc_wrap.sv — the samples of the sound card on their way into the mixer, with two real clocks (tb_audio_cdc.cpp): sound.v, sound_dsp.v and
// pc_audio_mixer.sv as they are; instead of the OPL3's operators a source of random samples in front of its real last stage (dac_prep.sv). Between
// flip-flops of different clocks every bit has a delay of its own (0 .. 2 ns, as routed wires have): "skew", in steps of fclk (0.25 ns).
module skew #(parameter int W = 16) (input logic fclk, input logic [W-1:0] d, output logic [W-1:0] q);
  logic [W-1:0] h [0:8];
  always_ff @(posedge fclk) begin h[0] <= d; for (int k = 1; k < 9; k++) h[k] <= h[k-1]; end
  for (genvar i = 0; i < W; i++) begin : g
    if ((i * 5) % 9 == 0) assign q[i] = d[i]; else assign q[i] = h[(i * 5) % 9 - 1][i];
  end
endmodule

module opl3 import opl3_pkg::*; (
  input  logic clk, clk_host, clk_dac, ic_n, cs_n, rd_n, wr_n, input logic [1:0] address, input logic [7:0] din,
  output logic [7:0] dout, output logic sample_valid, output logic signed [15:0] sample_l, sample_r, output logic led, irq_n
);
  localparam int N = 41;                       // clocks for a sample (494 in the OPL3)
  logic [5:0]  n = 0;
  logic [31:0] r = 32'h1234_5678;
  logic        channel_valid = 0;
  logic signed [15:0] channel_l = 0, channel_r = 0, raw_l, raw_r;
  always_ff @(posedge clk) begin
    r <= {r[30:0], r[31] ^ r[21] ^ r[1] ^ r[0]};
    n <= (n == 6'(N - 1)) ? 6'd0 : n + 6'd1;
    channel_valid <= (n == 6'd0);              // (as channels.sv: the two channels and "valid" at the same clock)
    if (n == 6'd0) begin channel_l <= r[15:0]; channel_r <= r[31:16]; end
  end
  dac_prep u_dac (.clk, .clk_dac, .channel_valid, .channel_l, .channel_r, .sample_valid, .sample_l(raw_l), .sample_r(raw_r));
  skew #(.W(32)) u_skew (.fclk(audio_cdc_wrap.fclk), .d({raw_l, raw_r}), .q({sample_l, sample_r}));
  assign dout = 8'd0; assign led = 1'b0; assign irq_n = 1'b1;
endmodule

module audio_cdc_wrap (
  input  logic clk, clk_audio, fclk, rst, wr, input logic [3:0] addr, input logic [7:0] wdata,
  output logic valid, output logic signed [23:0] mix_l, mix_r,
  output logic [15:0] src_sb_l, src_sb_r, src_opl_l, src_opl_r,             // the samples at their sources
  output logic [4:0] v_mst, v_sb, v_fm
);
  logic [15:0] sb_l, sb_r, opl_l, opl_r, sb_l_d, sb_r_d;
  logic [4:0]  ml, mr, vl, vr, fl, fr;
  logic [1:0]  vs;
  sound #(.ENABLE_CMS(1'b0)) u_sound (.clk, .clk_audio, .rst_n(!rst), .irq_5(), .irq_7(), .irq_10(), .address(addr), .read(1'b0), .readdata(), .write(wr), .writedata(wdata),
    .sb_cs(1'b1), .fm_cs(1'b0), .fm_mode(1'b1), .cms_en(1'b0), .sbp(), .vol_master_l(ml), .vol_master_r(mr), .vol_voice_l(vl), .vol_voice_r(vr), .vol_midi_l(fl), .vol_midi_r(fr),
    .vol_cd_l(), .vol_cd_r(), .vol_line_l(), .vol_line_r(), .vol_spk(vs), .vol_en(), .dma_req8(), .dma_req16(), .dma_ack(1'b0), .dma_readdata(16'd0), .dma_writedata(),
    .sample_cms_l(), .sample_cms_r(), .sample_sb_l(sb_l), .sample_sb_r(sb_r), .sample_opl_l(opl_l), .sample_opl_r(opl_r), .clock_rate(28'd166666667));
  skew #(.W(32)) u_skew (.fclk, .d({sb_l, sb_r}), .q({sb_l_d, sb_r_d}));
  // (a sample every five clocks instead of 48,000 a second: many more chances to take one in the wrong moment)
  pc_audio_mixer u_mixer (.clk, .rst, .clock_rate(28'd240000), .sample_sb_l(sb_l_d), .sample_sb_r(sb_r_d), .sample_opl_l(opl_l), .sample_opl_r(opl_r), .speaker_out(1'b0),
    .vol_master_l(ml), .vol_master_r(mr), .vol_voice_l(vl), .vol_voice_r(vr), .vol_midi_l(fl), .vol_midi_r(fr), .vol_spk(2'd0), .sample_valid(valid), .sample_l(mix_l), .sample_r(mix_r));
  assign {src_sb_l, src_sb_r} = {u_sound.dsp_value_l, u_sound.dsp_value_r};
  assign {src_opl_l, src_opl_r} = {u_sound.opl.raw_l, u_sound.opl.raw_r};
  assign {v_mst, v_sb, v_fm} = {ml, vl, fl};
endmodule
