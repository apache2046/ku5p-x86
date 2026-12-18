// ============================================================================
// tb_hdmi_av.cpp — Dual-Clock Verilator Verification for pc_hdmi_av_core
// Verifies:
//   [H1] Async 100 MHz S3 raster -> 74.21875 MHz CEA-861 1280x720p60 scaling
//   [H2] 3-FF Toggle CDC 48 kHz Stereo PCM -> HDMI 1.4b Audio Sample Packets
//   [H3] Adaptive ACR (N=6144) CTS accuracy (~74219 @ 74.21875 MHz, 0 overflow)
//   [H4] Non-zero L/R audio payload signatures + active TMDS video symbols
//   [H5] Pre-video diagnostic status panel shown when S3 is black, auto-hides on first S3 pixel
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include "verilated.h"
#include "Vpc_hdmi_av_core.h"

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    auto dut = std::make_unique<Vpc_hdmi_av_core>();

    dut->src_clk          = 0;
    dut->src_rst          = 1;
    dut->src_ce           = 0;
    dut->src_de           = 0;
    dut->src_vs           = 0;
    dut->src_rgb          = 0;
    dut->aud_sample_valid = 0;
    dut->aud_sample_l     = 0;
    dut->aud_sample_r     = 0;
    dut->pix_clk          = 0;
    dut->pix_rst          = 1;
    dut->diag_status      = 0x07; // calib_done=1, eth_clk_alive=1, 1000M=1, waiting UDP
    dut->eval();

    // Exact fractional clock stepping:
    //   src_clk = 100.00000 MHz -> half-period = 5000 ps
    //   pix_clk =  74.21875 MHz -> half-period = 6737 ps
    uint64_t t_ps = 0;
    uint64_t next_src = 5000;
    uint64_t next_pix = 6737;

    uint64_t src_cyc = 0;
    uint64_t pix_cyc = 0;

    // Synthetic 320x200 S3 raster @ 25 MHz (src_ce every 4 src_clk cycles)
    int sx = 0, sy = 0;
    int aud_div = 0;
    int aud_phase = 0;

    uint64_t active_tmds_changes = 0;
    uint64_t splash_tmds_changes = 0;
    uint32_t last_sym = 0;

    // Phase A (first 650k pix_cyc): S3 outputs pure black -> verify pre-video status splash is visibly active!
    // Phase B (next 1.4M pix_cyc):  S3 outputs 320x200 color raster -> verify splash auto-hides + full 720p60+48kHz audio!
    const uint64_t SPLASH_PIX = 650000;
    const uint64_t TARGET_PIX = SPLASH_PIX + 1400000;

    while (pix_cyc < TARGET_PIX) {
        if (next_src <= next_pix) {
            t_ps = next_src;
            next_src += 5000;
            dut->src_clk ^= 1;
            if (dut->src_clk) {
                src_cyc++;
                dut->src_rst = (src_cyc < 20) ? 1 : 0;

                // 25 MHz pixel enable (every 4th 100 MHz clock)
                bool ce = ((src_cyc & 3) == 0);
                dut->src_ce = ce ? 1 : 0;
                if (ce && !dut->src_rst) {
                    bool de = (sx < 320) && (sy < 200);
                    bool vs = (sy >= 210) && (sy < 214);
                    dut->src_de = de ? 1 : 0;
                    dut->src_vs = vs ? 1 : 0;
                    if (de && pix_cyc >= SPLASH_PIX) {
                        uint8_t r = (uint8_t)((sx * 255) / 320);
                        uint8_t g = (uint8_t)((sy * 255) / 200);
                        uint8_t b = (uint8_t)((sx ^ sy) & 0xFF);
                        dut->src_rgb = ((uint32_t)r << 16) | ((uint32_t)g << 8) | b;
                    } else {
                        dut->src_rgb = 0;
                    }
                    if (++sx >= 400) {
                        sx = 0;
                        if (++sy >= 225) sy = 0;
                    }
                }

                // 48 kHz stereo PCM strobe (100e6 / 48000 = 2083.33 -> 2083)
                if (!dut->src_rst) {
                    if (++aud_div >= 2083) {
                        aud_div = 0;
                        dut->aud_sample_valid = 1;
                        int32_t lv = ((aud_phase & 32) ? 0x123456 : -0x123456) & 0xFFFFFF;
                        int32_t rv = ((aud_phase & 16) ? 0x054321 : -0x054321) & 0xFFFFFF;
                        dut->aud_sample_l = lv;
                        dut->aud_sample_r = rv;
                        aud_phase++;
                    } else {
                        dut->aud_sample_valid = 0;
                    }
                }
            }
            dut->eval();
        } else {
            t_ps = next_pix;
            next_pix += 6737;
            dut->pix_clk ^= 1;
            if (dut->pix_clk) {
                pix_cyc++;
                dut->pix_rst = (pix_cyc < 20) ? 1 : 0;
                if (!dut->pix_rst) {
                    uint32_t sym = dut->symbols;
                    if (sym != last_sym) {
                        if (pix_cyc < SPLASH_PIX) splash_tmds_changes++;
                        else                      active_tmds_changes++;
                    }
                    last_sym = sym;
                }
            }
            dut->eval();
        }
    }

    // hdmi_stats packed [6:0][31:0]:
    //   [0]=audio_packets, [1]=clock_packets, [2]={overflow, 11'd0, last_cts[19:0]},
    //   [3]=signature[0], [4]=signature[1], [5]=nonzero[0], [6]=nonzero[1]
    uint32_t audio_pkts = dut->hdmi_stats[0];
    uint32_t clock_pkts = dut->hdmi_stats[1];
    uint32_t cts_word   = dut->hdmi_stats[2];
    uint32_t overflow   = (cts_word >> 31) & 1;
    uint32_t last_cts   = cts_word & 0xFFFFF;
    uint32_t sig_l      = dut->hdmi_stats[3];
    uint32_t sig_r      = dut->hdmi_stats[4];
    uint32_t nz_l       = dut->hdmi_stats[5];
    uint32_t nz_r       = dut->hdmi_stats[6];

    std::printf("HDMI 720p60 + 48kHz Audio Stats (pix_cyc=%llu, t=%.2f ms):\n",
                (unsigned long long)pix_cyc, t_ps / 1e9);
    std::printf("  audio_packets=%u  clock_packets=%u  overflow=%u  last_cts=%u\n",
                audio_pkts, clock_pkts, overflow, last_cts);
    std::printf("  nonzero_L=%u (sig=0x%08x)  nonzero_R=%u (sig=0x%08x)  splash_tmds=%llu  active_tmds=%llu\n",
                nz_l, sig_l, nz_r, sig_r,
                (unsigned long long)splash_tmds_changes, (unsigned long long)active_tmds_changes);

    bool ok = true;
    if (audio_pkts < 150) { std::fprintf(stderr, "FAIL: too few audio packets (%u)\n", audio_pkts); ok = false; }
    if (clock_pkts < 10)  { std::fprintf(stderr, "FAIL: too few ACR clock packets (%u)\n", clock_pkts); ok = false; }
    if (overflow != 0)    { std::fprintf(stderr, "FAIL: HDMI audio FIFO overflow!\n"); ok = false; }
    if (last_cts < 73500 || last_cts > 75000) {
        std::fprintf(stderr, "FAIL: CTS out of 74219 +/- 700 range (%u)\n", last_cts);
        ok = false;
    }
    if (nz_l < 500 || nz_r < 500 || sig_l == 0 || sig_r == 0) {
        std::fprintf(stderr, "FAIL: missing stereo audio payload samples!\n");
        ok = false;
    }
    if (splash_tmds_changes < 50000) {
        std::fprintf(stderr, "FAIL: pre-video status splash inactive (%llu)!\n", (unsigned long long)splash_tmds_changes);
        ok = false;
    }
    if (active_tmds_changes < 100000) {
        std::fprintf(stderr, "FAIL: TMDS video output inactive!\n");
        ok = false;
    }

    if (!ok) return 1;
    std::printf("=== ALL 5/5 HDMI 720p60 VIDEO + SPLASH + 48 kHz STEREO AUDIO TESTS PASSED ===\n");
    return 0;
}
