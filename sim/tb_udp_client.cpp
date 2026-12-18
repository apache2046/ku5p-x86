// ============================================================================
// tb_udp_client.cpp — End-to-End GMII Frame-Level Verilator Testbench for
//                     udp_disk_hid_client.sv (ARP + UDP Disk + 4K Cache + HID + CON)
// ============================================================================
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

#include "Vudp_disk_hid_client.h"
#include "verilated.h"

static uint32_t crc32_eth(const uint8_t *buf, size_t len) {
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; i++) {
        c ^= buf[i];
        for (int b = 0; b < 8; b++)
            c = (c & 1) ? ((c >> 1) ^ 0xEDB88320u) : (c >> 1);
    }
    return ~c;
}

static uint16_t ip_csum(const uint8_t *hdr20) {
    uint32_t s = 0;
    for (int i = 0; i < 20; i += 2) {
        s += (uint32_t(hdr20[i]) << 8) | hdr20[i + 1];
    }
    while (s >> 16) s = (s & 0xFFFFu) + (s >> 16);
    return static_cast<uint16_t>(~s);
}

static std::vector<uint8_t> wrap_eth_frame(const std::vector<uint8_t> &body_in) {
    std::vector<uint8_t> body = body_in;
    if (body.size() < 60) body.resize(60, 0);
    uint32_t fcs = crc32_eth(body.data(), body.size());
    std::vector<uint8_t> wire;
    for (int i = 0; i < 7; i++) wire.push_back(0x55);
    wire.push_back(0xD5);
    wire.insert(wire.end(), body.begin(), body.end());
    wire.push_back((fcs >> 0) & 0xFF);
    wire.push_back((fcs >> 8) & 0xFF);
    wire.push_back((fcs >> 16) & 0xFF);
    wire.push_back((fcs >> 24) & 0xFF);
    return wire;
}

static const uint8_t HOST_MAC[6] = {0xAA, 0xBB, 0xCC, 0x11, 0x22, 0x33};
static const uint8_t FPGA_MAC[6] = {0x02, 0x4B, 0x55, 0x35, 0x50, 0x86};
static const uint8_t HOST_IP[4]  = {10, 10, 21, 99};
static const uint8_t FPGA_IP[4]  = {10, 10, 23, 246};
static const uint8_t ALT_MAC[6]  = {0xDE, 0xAD, 0xBE, 0xEF, 0x12, 0x34};
static const uint8_t ALT_IP[4]   = {10, 10, 22, 55};

static std::vector<uint8_t> build_arp_req() {
    std::vector<uint8_t> b(42, 0);
    std::memset(&b[0], 0xFF, 6);
    std::memcpy(&b[6], HOST_MAC, 6);
    b[12] = 0x08; b[13] = 0x06;
    b[14] = 0x00; b[15] = 0x01; // Eth
    b[16] = 0x08; b[17] = 0x00; // IPv4
    b[18] = 6; b[19] = 4;
    b[20] = 0x00; b[21] = 0x01; // Request
    std::memcpy(&b[22], HOST_MAC, 6);
    std::memcpy(&b[28], HOST_IP, 4);
    std::memcpy(&b[38], FPGA_IP, 4);
    return wrap_eth_frame(b);
}

static std::vector<uint8_t> build_udp_ku5p_from(const uint8_t src_mac[6], const uint8_t src_ip[4],
                                                uint8_t type, uint8_t sub, uint16_t seq,
                                                uint32_t lba, const std::vector<uint8_t> &payload,
                                                uint8_t ip_ver_ihl = 0x45) {
    uint16_t udp_len = static_cast<uint16_t>(8 + 16 + payload.size());
    uint16_t ip_len  = static_cast<uint16_t>(20 + udp_len);
    std::vector<uint8_t> b(42 + 16 + payload.size(), 0);
    std::memcpy(&b[0], FPGA_MAC, 6);
    std::memcpy(&b[6], src_mac, 6);
    b[12] = 0x08; b[13] = 0x00;
    // IPv4
    b[14] = ip_ver_ihl; b[15] = 0x00;
    b[16] = ip_len >> 8; b[17] = ip_len & 0xFF;
    b[18] = 0x12; b[19] = 0x34;
    b[20] = 0x40; b[21] = 0x00;
    b[22] = 64;   b[23] = 17;
    std::memcpy(&b[26], src_ip, 4);
    std::memcpy(&b[30], FPGA_IP, 4);
    uint16_t cs = ip_csum(&b[14]);
    b[24] = cs >> 8; b[25] = cs & 0xFF;
    // UDP (port 8650 = 0x21CA)
    b[34] = 0x21; b[35] = 0xCA;
    b[36] = 0x21; b[37] = 0xCA;
    b[38] = udp_len >> 8; b[39] = udp_len & 0xFF;
    // KU5P App Header
    b[42] = 'K'; b[43] = 'U'; b[44] = '5'; b[45] = 'P';
    b[46] = type; b[47] = sub;
    b[48] = seq & 0xFF; b[49] = seq >> 8;
    b[50] = (lba >> 0) & 0xFF; b[51] = (lba >> 8) & 0xFF;
    b[52] = (lba >> 16) & 0xFF; b[53] = (lba >> 24) & 0xFF;
    if (!payload.empty()) std::memcpy(&b[58], payload.data(), payload.size());
    return wrap_eth_frame(b);
}

static std::vector<uint8_t> build_udp_ku5p(uint8_t type, uint8_t sub, uint16_t seq,
                                           uint32_t lba, const std::vector<uint8_t> &payload) {
    return build_udp_ku5p_from(HOST_MAC, HOST_IP, type, sub, seq, lba, payload);
}

struct SimEnv {
    Vudp_disk_hid_client *dut;
    std::vector<std::vector<uint8_t>> rx_queue;
    size_t rx_pos = 0;
    int rx_ifg = 0;

    std::vector<std::vector<uint8_t>> tx_frames;
    std::vector<uint8_t> cur_tx;
    bool prev_tx_en = false;

    uint32_t ide_rd_buf[128] = {0};
    uint32_t ide_wr_buf[128] = {0};
    std::vector<uint8_t> kbd_got, mse_got;
    uint64_t ticks = 0;

    SimEnv() {
        dut = new Vudp_disk_hid_client;
        dut->soc_clk = 0; dut->soc_rst = 1;
        dut->gmii_clk = 0; dut->gmii_rst = 1;
        dut->blk_rd_req = 0; dut->blk_wr_req = 0; dut->blk_lba = 0;
        dut->blk_buf_rdata = 0;
        dut->kbd_inj_ready = 1; dut->mouse_inj_ready = 1;
        dut->dbg_char_we = 0; dut->dbg_char_data = 0;
        dut->vid_ce = 0; dut->vid_de = 0; dut->vid_vs = 0; dut->vid_rgb = 0;
        dut->aud_sample_valid = 0; dut->aud_sample_l = 0; dut->aud_sample_r = 0;
        dut->gmii_rx_dv = 0; dut->gmii_rx_valid = 1; dut->gmii_rx_er = 0; dut->gmii_rxd = 0;
        dut->gmii_tx_step = 1;
        for (int i = 0; i < 16; i++) step();
        dut->soc_rst = 0;
        dut->gmii_rst = 0;
        for (int i = 0; i < 16; i++) step();
    }
    ~SimEnv() { delete dut; }

    void send_frame(const std::vector<uint8_t> &wire) {
        rx_queue.push_back(wire);
    }

    void step() {
        // Drive combinational IDE wr buffer read
        dut->blk_buf_rdata = ide_wr_buf[dut->blk_buf_raddr & 127];

        // Feed GMII RX
        if (rx_ifg > 0) {
            dut->gmii_rx_dv = 0;
            dut->gmii_rxd = 0;
            rx_ifg--;
        } else if (!rx_queue.empty()) {
            const auto &f = rx_queue.front();
            if (rx_pos < f.size()) {
                dut->gmii_rx_dv = 1;
                dut->gmii_rxd = f[rx_pos++];
            } else {
                dut->gmii_rx_dv = 0;
                dut->gmii_rxd = 0;
                rx_queue.erase(rx_queue.begin());
                rx_pos = 0;
                rx_ifg = 16;
            }
        } else {
            dut->gmii_rx_dv = 0;
            dut->gmii_rxd = 0;
        }

        // Toggle both clocks (asynchronous ratio: soc_clk every step, gmii_clk slight phase offset)
        dut->soc_clk = 1;
        dut->gmii_clk = 1;
        dut->eval();

        // Capture GMII TX
        if (dut->gmii_tx_en) {
            cur_tx.push_back(dut->gmii_txd);
        } else if (prev_tx_en) {
            // Strip preamble+SFD and verify CRC-32!
            assert(cur_tx.size() >= 8 + 64);
            for (int i = 0; i < 7; i++) assert(cur_tx[i] == 0x55);
            assert(cur_tx[7] == 0xD5);
            std::vector<uint8_t> body(cur_tx.begin() + 8, cur_tx.end() - 4);
            uint32_t exp_fcs = crc32_eth(body.data(), body.size());
            uint32_t got_fcs = uint32_t(cur_tx[cur_tx.size() - 4]) |
                               (uint32_t(cur_tx[cur_tx.size() - 3]) << 8) |
                               (uint32_t(cur_tx[cur_tx.size() - 2]) << 16) |
                               (uint32_t(cur_tx[cur_tx.size() - 1]) << 24);
            if (exp_fcs != got_fcs) {
                std::fprintf(stderr, "TX FCS MISMATCH! exp=0x%08x got=0x%08x len=%zu\n",
                             exp_fcs, got_fcs, body.size());
                std::abort();
            }
            tx_frames.push_back(body);
            cur_tx.clear();
        }
        prev_tx_en = dut->gmii_tx_en;

        // Capture IDE read fill & HID injections
        if (dut->blk_buf_we) ide_rd_buf[dut->blk_buf_waddr & 127] = dut->blk_buf_wdata;
        if (dut->kbd_inj_we) kbd_got.push_back(dut->kbd_inj_data);
        if (dut->mouse_inj_we) mse_got.push_back(dut->mouse_inj_data);

        dut->soc_clk = 0;
        dut->gmii_clk = 0;
        dut->eval();
        ticks++;
    }

    void run(int n) {
        for (int i = 0; i < n; i++) step();
    }
};

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    SimEnv env;

    // 1. ARP Request -> ARP Reply + Host MAC Learn
    env.send_frame(build_arp_req());
    env.run(400);
    assert(env.dut->net_link_seen == 1);
    assert(env.tx_frames.size() == 1);
    const auto &arp = env.tx_frames[0];
    assert(arp[12] == 0x08 && arp[13] == 0x06 && arp[20] == 0x00 && arp[21] == 0x02);
    assert(std::memcmp(&arp[0], HOST_MAC, 6) == 0);
    assert(std::memcmp(&arp[22], FPGA_MAC, 6) == 0);
    std::printf("PASS [U1] ARP Request -> Valid CRC-32 ARP Reply & Host MAC learned\n");
    env.tx_frames.clear();

    // 2. INFO Geometry Packet -> disk_sectors update
    env.send_frame(build_udp_ku5p(0x05, 0, 0, 3670016, {}));
    env.run(300);
    assert(env.dut->disk_sectors == 3670016);
    std::printf("PASS [U2] UDP INFO geometry update (disk_sectors=3670016)\n");

    // 3. Cache-Miss Disk Read (LBA = 0x1239 -> aligned 8-sector fetch 0x1238..0x123F)
    env.dut->blk_lba = 0x1239;
    env.dut->blk_rd_req = 1;
    env.run(300);
    assert(env.tx_frames.size() == 1);
    const auto &rd_req = env.tx_frames[0];
    assert(rd_req[12] == 0x08 && rd_req[13] == 0x00 && rd_req[23] == 17);
    assert(ip_csum(&rd_req[14]) == 0); // Valid IPv4 header checksum!
    assert(rd_req[42] == 'K' && rd_req[43] == 'U' && rd_req[44] == '5' && rd_req[45] == 'P');
    assert(rd_req[46] == 0x01); // RD_REQ
    uint16_t seq = uint16_t(rd_req[48]) | (uint16_t(rd_req[49]) << 8);
    uint32_t req_lba = uint32_t(rd_req[50]) | (uint32_t(rd_req[51]) << 8) |
                       (uint32_t(rd_req[52]) << 16) | (uint32_t(rd_req[53]) << 24);
    assert(req_lba == 0x1238);
    env.tx_frames.clear();

    // Feed 4 x 1024B RD_DATA chunks (each dword uniquely tagged with (sec<<16)|word)
    for (int ch = 0; ch < 4; ch++) {
        std::vector<uint8_t> pl(1024);
        for (int s = 0; s < 2; s++) {
            uint32_t sec = 0x1238 + ch * 2 + s;
            for (int w = 0; w < 128; w++) {
                uint32_t val = (sec << 12) ^ (w * 0x010101u + 0xA5A5u);
                std::memcpy(&pl[(s * 128 + w) * 4], &val, 4);
            }
        }
        env.send_frame(build_udp_ku5p(0x02, ch, seq, 0x1238, pl));
    }
    bool done_seen = false;
    for (int i = 0; i < 6000; i++) {
        env.step();
        if (env.dut->blk_done) { done_seen = true; env.dut->blk_rd_req = 0; break; }
    }
    assert(done_seen);
    for (int w = 0; w < 128; w++) {
        uint32_t exp = (0x1239u << 12) ^ (w * 0x010101u + 0xA5A5u);
        assert(env.ide_rd_buf[w] == exp);
    }
    std::printf("PASS [U3] UDP 4 KiB Cache-Miss Read (4x1024B bursts) bit-exact!\n");

    // 4. Cache-Hit Disk Read (LBA = 0x123E, same 8-sector block -> ZERO UDP packets!)
    env.run(10);
    env.dut->blk_lba = 0x123E;
    env.dut->blk_rd_req = 1;
    uint64_t t0 = env.ticks;
    done_seen = false;
    for (int i = 0; i < 200; i++) {
        env.step();
        if (env.dut->blk_done) { done_seen = true; env.dut->blk_rd_req = 0; break; }
    }
    assert(done_seen);
    assert(env.tx_frames.empty()); // Zero network traffic!
    for (int w = 0; w < 128; w++) {
        uint32_t exp = (0x123Eu << 12) ^ (w * 0x010101u + 0xA5A5u);
        assert(env.ide_rd_buf[w] == exp);
    }
    std::printf("PASS [U4] 4 KiB Read-Ahead Cache Hit in %llu cycles (0 network packets)!\n",
                (unsigned long long)(env.ticks - t0));

    // 5. Sector Write (LBA = 0x123A) -> UDP WR_REQ + WR_ACK + Cache Coherency Invalidation
    env.run(10);
    for (int w = 0; w < 128; w++) env.ide_wr_buf[w] = 0xBEEF0000u | w;
    env.dut->blk_lba = 0x123A;
    env.dut->blk_wr_req = 1;
    env.run(1000);
    assert(env.tx_frames.size() == 1);
    const auto &wr_req = env.tx_frames[0];
    assert(ip_csum(&wr_req[14]) == 0);
    assert(wr_req[46] == 0x03); // WR_REQ
    uint16_t wseq = uint16_t(wr_req[48]) | (uint16_t(wr_req[49]) << 8);
    uint32_t wlba = uint32_t(wr_req[50]) | (uint32_t(wr_req[51]) << 8) |
                    (uint32_t(wr_req[52]) << 16) | (uint32_t(wr_req[53]) << 24);
    assert(wlba == 0x123A);
    for (int w = 0; w < 128; w++) {
        uint32_t got = 0;
        std::memcpy(&got, &wr_req[58 + w * 4], 4);
        assert(got == (0xBEEF0000u | w));
    }
    env.tx_frames.clear();
    env.send_frame(build_udp_ku5p(0x04, 0, wseq, 0x123A, {})); // WR_ACK
    done_seen = false;
    for (int i = 0; i < 400; i++) {
        env.step();
        if (env.dut->blk_done) { done_seen = true; env.dut->blk_wr_req = 0; break; }
    }
    assert(done_seen);
    std::printf("PASS [U5] UDP 512B Write + Valid IPv4/CRC-32 + WR_ACK bit-exact!\n");

    // 6. UDP HID Keyboard + Mouse Injection
    env.send_frame(build_udp_ku5p(0x10, 3, 0, 0, {0x1C, 0xF0, 0x1C})); // Key 'A' press+release
    env.send_frame(build_udp_ku5p(0x11, 3, 0, 0, {0x09, 0x05, 0xFB})); // Mouse L-click + move
    env.run(600);
    assert(env.kbd_got == (std::vector<uint8_t>{0x1C, 0xF0, 0x1C}));
    assert(env.mse_got == (std::vector<uint8_t>{0x09, 0x05, 0xFB}));
    std::printf("PASS [U6] UDP HID Keyboard & PS/2 Mouse byte injection bit-exact!\n");

    // 7. Boot Console Telemetry (soc_clk -> UDP CONSOLE packet)
    const char *msg = "KU5P-X86 OK\n";
    for (size_t i = 0; msg[i]; i++) {
        env.dut->dbg_char_we = 1;
        env.dut->dbg_char_data = static_cast<uint8_t>(msg[i]);
        env.step();
    }
    env.dut->dbg_char_we = 0;
    env.run(1000);
    assert(env.tx_frames.size() == 1);
    const auto &con = env.tx_frames[0];
    assert(ip_csum(&con[14]) == 0);
    assert(con[46] == 0x20 && con[47] == 12);
    assert(std::memcmp(&con[58], msg, 12) == 0);
    std::printf("PASS [U7] UDP Boot Console Telemetry packet bit-exact!\n");
    env.tx_frames.clear();

    // 8. Malformed IPv4 (IHL != 5, e.g. 0x46) MUST be ignored (no host hijack, no disk_sectors corruption!)
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x05, 0, 0, 123456, {}, 0x46));
    env.run(300);
    assert(env.dut->disk_sectors == 3670016);
    std::printf("PASS [U8] Malformed IPv4 IHL!=5 cleanly rejected!\n");

    // 9. Dynamic Host IP + MAC Migration via valid INFO packet (Mac DHCP IP change without rebuild!)
    env.dut->blk_lba = 0x2000;
    env.dut->blk_rd_req = 1;
    env.run(200);
    env.tx_frames.clear();
    // New host sends valid KU5P INFO -> FPGA dynamically migrates host_ip_q/host_mac_q & re-emits pending RD_REQ!
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x05, 0, 0, 4194304, {}));
    env.run(400);
    assert(env.dut->disk_sectors == 4194304);
    assert(env.tx_frames.size() >= 1);
    const auto &mig_req = env.tx_frames.back();
    assert(std::memcmp(&mig_req[0], ALT_MAC, 6) == 0);
    assert(std::memcmp(&mig_req[30], ALT_IP, 4) == 0);
    assert(ip_csum(&mig_req[14]) == 0);
    assert(mig_req[46] == 0x01);
    uint16_t mseq = uint16_t(mig_req[48]) | (uint16_t(mig_req[49]) << 8);
    env.tx_frames.clear();
    for (int ch = 0; ch < 4; ch++) {
        std::vector<uint8_t> pl(1024, static_cast<uint8_t>(0x30 + ch));
        env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x02, ch, mseq, 0x2000, pl));
    }
    done_seen = false;
    for (int i = 0; i < 6000; i++) {
        env.step();
        if (env.dut->blk_done) { done_seen = true; env.dut->blk_rd_req = 0; break; }
    }
    assert(done_seen);
    assert(env.ide_rd_buf[0] == 0x30303030u);
    std::printf("PASS [U9] Dynamic Host IP+MAC migration via INFO (10.10.22.55) + pending read recovery!\n");

    // 10. Live Framebuffer RGB565 Scanline Capture (640x4 -> 2 chunks/line: 512 + 128 px) + 48kHz Audio Peak
    env.tx_frames.clear();
    auto drive_video_frame = [&](int w, int h, int frame_tag, bool inject_audio) {
        // VSYNC pulse (4 pixels)
        env.dut->vid_ce = 1; env.dut->vid_de = 0; env.dut->vid_vs = 1; env.dut->vid_rgb = 0;
        env.run(4);
        env.dut->vid_vs = 0;
        env.run(40); // V back porch
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                uint8_t r = uint8_t(((x * 3 + y * 17 + frame_tag * 31) & 0x1F) << 3);
                uint8_t g = uint8_t(((x + y * 9 + frame_tag * 7) & 0x3F) << 2);
                uint8_t b = uint8_t(((x * 5 + y * 3 + frame_tag * 13) & 0x1F) << 3);
                env.dut->vid_de = 1;
                env.dut->vid_rgb = (uint32_t(r) << 16) | (uint32_t(g) << 8) | uint32_t(b);
                if (inject_audio && y == 1 && x == 10) {
                    env.dut->aud_sample_valid = 1;
                    env.dut->aud_sample_l = 0x123400;             // +0x1234
                    env.dut->aud_sample_r = (-0x345600) & 0xFFFFFF; // -0x3456 (peak!)
                } else if (inject_audio && y == 2 && x == 20) {
                    env.dut->aud_sample_valid = 1;
                    env.dut->aud_sample_l = 0;
                    env.dut->aud_sample_r = 0; // silent sample: must NOT increment aud_nz_cnt
                } else if (inject_audio && y == 3 && x == 30) {
                    env.dut->aud_sample_valid = 1;
                    env.dut->aud_sample_l = 0x050000;
                    env.dut->aud_sample_r = 0x020000;
                } else {
                    env.dut->aud_sample_valid = 0;
                }
                env.step();
            }
            env.dut->vid_de = 0;
            env.dut->vid_rgb = 0;
            env.dut->aud_sample_valid = 0;
            // HBLANK >= 2000 cycles so Gigabit TX finishes both 512px + 128px chunks before next line ends
            env.run(2200);
        }
        env.dut->vid_ce = 0;
        env.run(200);
    };

    // Request full-frame capture (seq=0x1234, y_start=0, y_end=0)
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x30, 0, 0x1234, 0, {}));
    env.run(250);
    // Frame 1: captured (starts on VSYNC rising edge, ends on Frame 2's VSYNC rising edge!)
    drive_video_frame(640, 4, 1, true);
    // Next VSYNC closes Frame 1 and emits FB_DONE
    env.dut->vid_ce = 1; env.dut->vid_vs = 1; env.run(4);
    env.dut->vid_vs = 0; env.run(4); env.dut->vid_ce = 0;
    env.run(500);

    // Expect 4 lines x 2 chunks (8 FB_LINE packets) + 1 FB_DONE packet = 9 frames!
    assert(env.tx_frames.size() == 9);
    int line_chunks_seen[4] = {0, 0, 0, 0};
    bool fb_done_seen = false;
    for (const auto &f : env.tx_frames) {
        assert(ip_csum(&f[14]) == 0);
        assert(f[42] == 'K' && f[43] == 'U' && f[44] == '5' && f[45] == 'P');
        uint16_t fseq = uint16_t(f[48]) | (uint16_t(f[49]) << 8);
        assert(fseq == 0x1234);
        if (f[46] == 0x31) {
            uint8_t chunk = f[47];
            uint16_t y = uint16_t(f[50]) | (uint16_t(f[51]) << 8);
            uint16_t w = uint16_t(f[52]) | (uint16_t(f[53]) << 8);
            uint16_t cpx = uint16_t(f[56]) | (uint16_t(f[57]) << 8);
            assert(y < 4 && w == 640);
            assert((chunk == 0 && cpx == 512) || (chunk == 1 && cpx == 128));
            assert(f.size() == size_t(58 + cpx * 2));
            line_chunks_seen[y] |= (1 << chunk);
            int x0 = chunk * 512;
            for (int i = 0; i < cpx; i++) {
                int x = x0 + i;
                uint16_t exp = uint16_t((((x * 3 + y * 17 + 31) & 0x1F) << 11) |
                                        (((x + y * 9 + 7) & 0x3F) << 5) |
                                        (((x * 5 + y * 3 + 13) & 0x1F)));
                uint16_t got = uint16_t(f[58 + i * 2]) | (uint16_t(f[58 + i * 2 + 1]) << 8);
                assert(got == exp);
            }
        } else if (f[46] == 0x32) {
            uint16_t aud_pk = uint16_t(f[50]) | (uint16_t(f[51]) << 8);
            uint16_t aud_nz = uint16_t(f[52]) | (uint16_t(f[53]) << 8);
            uint16_t h = uint16_t(f[54]) | (uint16_t(f[55]) << 8);
            uint16_t w = uint16_t(f[56]) | (uint16_t(f[57]) << 8);
            assert(w == 640 && h == 4);
            assert(aud_pk == 0x3456);
            assert(aud_nz == 2);
            fb_done_seen = true;
        } else {
            assert(false && "Unexpected packet type during FB capture");
        }
    }
    for (int y = 0; y < 4; y++) assert(line_chunks_seen[y] == 0x3);
    assert(fb_done_seen);

    // Partial-band retry test: request only y in [1..2] (seq=0x5678, lba = (2<<12) | 1)
    env.tx_frames.clear();
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x30, 0, 0x5678, (2u << 12) | 1u, {}));
    env.run(250);
    drive_video_frame(640, 4, 2, false);
    env.dut->vid_ce = 1; env.dut->vid_vs = 1; env.run(4);
    env.dut->vid_vs = 0; env.dut->vid_ce = 0;
    env.run(500);
    assert(env.tx_frames.size() == 5); // 2 lines x 2 chunks + 1 FB_DONE
    int band_mask = 0;
    for (const auto &f : env.tx_frames) {
        if (f[46] == 0x31) {
            uint16_t y = uint16_t(f[50]) | (uint16_t(f[51]) << 8);
            assert(y == 1 || y == 2);
            band_mask |= (1 << y);
        }
    }
    assert(band_mask == 0x6);
    std::printf("PASS [U10] Live RGB565 Framebuffer (640x4 full + partial band) & 48kHz Audio Peak bit-exact!\n");

    // 11. Same-cycle WR_ACK vs retried PKT_WR_REQ race (compiled w/ RETRY_TICKS=2000!)
    //     Verify retried Sector N packet is NEVER torn by immediate Sector N+1 S_WR_COPY!
    env.tx_frames.clear();
    for (int i = 0; i < 128; i++) env.ide_wr_buf[i] = 0xAA000000u | uint32_t(i);
    env.dut->blk_lba = 0x3000;
    env.dut->blk_wr_req = 1;
    // Wait for initial WR_REQ frame
    for (int i = 0; i < 1500 && env.tx_frames.empty(); i++) env.step();
    assert(env.tx_frames.size() == 1 && env.tx_frames[0][46] == 0x03);
    uint16_t wseq_n = uint16_t(env.tx_frames[0][48]) | (uint16_t(env.tx_frames[0][49]) << 8);
    env.tx_frames.clear();
    // Sweep offsets around RETRY_TICKS=2000 so WR_ACK lands right on tx_accept_disk & mid-TX_PRE!
    // Wait until retry timer is ~1930 cycles in, then queue WR_ACK (72 wire bytes) so CRC check lands right at retry launch!
    for (int offset = 0; offset < 4; offset++) {
        // Re-test clean sector N write with WR_ACK colliding right at retry launch
        if (offset > 0) {
            for (int i = 0; i < 128; i++) env.ide_wr_buf[i] = 0xAA000000u | uint32_t(offset << 16) | uint32_t(i);
            env.dut->blk_lba = 0x3000 + uint32_t(offset * 2);
            env.dut->blk_wr_req = 1;
            env.tx_frames.clear();
            for (int i = 0; i < 1500 && env.tx_frames.empty(); i++) env.step();
            assert(env.tx_frames.size() == 1 && env.tx_frames[0][46] == 0x03);
            wseq_n = uint16_t(env.tx_frames[0][48]) | (uint16_t(env.tx_frames[0][49]) << 8);
            env.tx_frames.clear();
        }
        uint32_t expected_tag = 0xAA000000u | uint32_t(offset << 16);
        // Advance to just before retry fires (RETRY_TICKS=2000; TX_IFG ~12 cycles)
        env.run(1920 + offset * 4);
        env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x04, 0, wseq_n, 0x3000 + uint32_t(offset * 2), {}));
        // The instant blk_done pulses, IMMEDIATELY launch Sector N+1 with inverted 0x55xxxxxx pattern!
        bool wr_n_done = false;
        for (int i = 0; i < 4000; i++) {
            env.step();
            if (env.dut->blk_done) {
                wr_n_done = true;
                for (int k = 0; k < 128; k++) env.ide_wr_buf[k] = 0x55FF0000u | uint32_t(k);
                env.dut->blk_lba = 0x3001 + uint32_t(offset * 2);
                break;
            }
        }
        assert(wr_n_done);
        // Wait for Sector N+1 WR_REQ to be emitted and verify ANY retried Sector N packet is 100% untorn!
        for (int i = 0; i < 2000; i++) {
            env.step();
            if (!env.tx_frames.empty() && env.tx_frames.back()[46] == 0x03) {
                uint16_t s = uint16_t(env.tx_frames.back()[48]) | (uint16_t(env.tx_frames.back()[49]) << 8);
                if (s != wseq_n) break;
            }
        }
        uint16_t wseq_n1 = 0;
        for (const auto &f : env.tx_frames) {
            if (f[46] != 0x03) continue;
            uint16_t s = uint16_t(f[48]) | (uint16_t(f[49]) << 8);
            if (s == wseq_n) {
                // Retried Sector N packet: EVERY single dword MUST match expected_tag | k (ZERO 0x55FFxxxx bytes!)
                for (int k = 0; k < 128; k++) {
                    uint32_t got = uint32_t(f[58 + k*4]) | (uint32_t(f[59 + k*4]) << 8) |
                                   (uint32_t(f[60 + k*4]) << 16) | (uint32_t(f[61 + k*4]) << 24);
                    assert(got == (expected_tag | uint32_t(k)));
                }
            } else {
                wseq_n1 = s;
                for (int k = 0; k < 128; k++) {
                    uint32_t got = uint32_t(f[58 + k*4]) | (uint32_t(f[59 + k*4]) << 8) |
                                   (uint32_t(f[60 + k*4]) << 16) | (uint32_t(f[61 + k*4]) << 24);
                    assert(got == (0x55FF0000u | uint32_t(k)));
                }
            }
        }
        assert(wseq_n1 != 0);
        env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x04, 0, wseq_n1, 0x3001 + uint32_t(offset * 2), {}));
        bool wr_n1_done = false;
        for (int i = 0; i < 2000; i++) {
            env.step();
            if (env.dut->blk_done) { wr_n1_done = true; env.dut->blk_wr_req = 0; break; }
        }
        assert(wr_n1_done);
        env.run(30);
    }
    std::printf("PASS [U11] Same-cycle WR_ACK vs retried PKT_WR_REQ race (0 torn wr_ram bytes)!\n");

    // 12. Mid-flight IDE SRST abort: drop blk_rd_req & assert NEW blk_lba BEFORE stale RD_DATA returns!
    env.tx_frames.clear();
    env.dut->blk_lba = 0x4000;
    env.dut->blk_rd_req = 1;
    for (int i = 0; i < 1000 && env.tx_frames.empty(); i++) env.step();
    assert(env.tx_frames.size() == 1 && env.tx_frames[0][46] == 0x01);
    uint16_t seq_old = uint16_t(env.tx_frames[0][48]) | (uint16_t(env.tx_frames[0][49]) << 8);
    env.tx_frames.clear();
    // Simulate IDE SRST: drop blk_rd_req for 4 cycles, then assert NEW read for LBA 0x4010!
    env.dut->blk_rd_req = 0;
    env.run(4);
    env.dut->blk_lba = 0x4010;
    env.dut->blk_rd_req = 1;
    // Now stale RD_DATA (0xEE) for seq_old (LBA 0x4000) arrives!
    for (int ch = 0; ch < 4; ch++) {
        std::vector<uint8_t> pl(1024, 0xEE);
        env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x02, ch, seq_old, 0x4000, pl));
    }
    // MUST NOT assert blk_done with 0xEE! Instead must issue a fresh RD_REQ for LBA 0x4010!
    uint16_t seq_new = 0;
    for (int i = 0; i < 6000; i++) {
        env.step();
        assert(!env.dut->blk_done && "Stale aborted read wrongly asserted blk_done for new LBA!");
        if (!env.tx_frames.empty() && env.tx_frames.back()[46] == 0x01) {
            uint32_t lba_got = uint32_t(env.tx_frames.back()[50]) | (uint32_t(env.tx_frames.back()[51]) << 8) |
                               (uint32_t(env.tx_frames.back()[52]) << 16) | (uint32_t(env.tx_frames.back()[53]) << 24);
            if (lba_got == 0x4010) {
                seq_new = uint16_t(env.tx_frames.back()[48]) | (uint16_t(env.tx_frames.back()[49]) << 8);
                break;
            }
        }
    }
    assert(seq_new != 0 && seq_new != seq_old);
    for (int ch = 0; ch < 4; ch++) {
        std::vector<uint8_t> pl(1024, static_cast<uint8_t>(0x70 + ch));
        env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x02, ch, seq_new, 0x4010, pl));
    }
    done_seen = false;
    for (int i = 0; i < 6000; i++) {
        env.step();
        if (env.dut->blk_done) { done_seen = true; env.dut->blk_rd_req = 0; break; }
    }
    assert(done_seen && env.ide_rd_buf[0] == 0x70707070u);
    std::printf("PASS [U12] Mid-flight IDE SRST abort cleanly rejects stale LBA & completes new LBA!\n");

    // 13. Soft soc_rst CDC toggle hygiene for HID (kbd/mse) & Console + con_buf_g TX protection!
    env.kbd_got.clear();
    env.mse_got.clear();
    env.tx_frames.clear();
    // Kick HID + Console right before pulsing soc_rst (without resetting gmii_rst!)
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x10, 2, 0, 0, {0x2D, 0x2E}));
    env.dut->dbg_char_we = 1; env.dut->dbg_char_data = 'X'; env.step();
    env.dut->dbg_char_we = 0;
    env.run(20);
    // Pulse soft soc_rst ONLY (gmii_rst stays 0, just like ku5_jtag_probe --soft-reset!)
    env.dut->soc_rst = 1;
    env.run(40);
    env.dut->soc_rst = 0;
    env.run(40);
    env.kbd_got.clear();
    env.mse_got.clear();
    env.tx_frames.clear();
    // Send fresh HID keyboard, mouse, and back-to-back console lines (exercises con_buf_g during TX!)
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x10, 2, 0, 0, {0x1B, 0xF0}));
    env.send_frame(build_udp_ku5p_from(ALT_MAC, ALT_IP, 0x11, 3, 0, 0, {0x08, 0x01, 0x02}));
    const char *c1 = "LINE1-OK\nLINE2-OK\n";
    for (size_t i = 0; c1[i]; i++) {
        env.dut->dbg_char_we = 1;
        env.dut->dbg_char_data = static_cast<uint8_t>(c1[i]);
        env.step();
    }
    env.dut->dbg_char_we = 0;
    env.run(1500);
    assert(env.kbd_got == (std::vector<uint8_t>{0x1B, 0xF0}));
    assert(env.mse_got == (std::vector<uint8_t>{0x08, 0x01, 0x02}));
    std::string con_all;
    for (const auto &f : env.tx_frames) {
        if (f[46] == 0x20) con_all.append(reinterpret_cast<const char *>(&f[58]), f[47]);
    }
    assert(con_all == "LINE1-OK\nLINE2-OK\n");
    std::printf("PASS [U13] Soft soc_rst HID/Console CDC resync + back-to-back con_buf_g TX protection!\n");

    std::printf("=== ALL 13/13 GIGABIT UDP DISK + HID + CONSOLE + FB TESTS PASSED ===\n");
    return 0;
}
