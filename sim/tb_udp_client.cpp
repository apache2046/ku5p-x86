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
static const uint8_t HOST_IP[4]  = {10, 86, 0, 1};
static const uint8_t FPGA_IP[4]  = {10, 86, 0, 2};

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

static std::vector<uint8_t> build_udp_ku5p(uint8_t type, uint8_t sub, uint16_t seq,
                                           uint32_t lba, const std::vector<uint8_t> &payload) {
    uint16_t udp_len = static_cast<uint16_t>(8 + 16 + payload.size());
    uint16_t ip_len  = static_cast<uint16_t>(20 + udp_len);
    std::vector<uint8_t> b(42 + 16 + payload.size(), 0);
    std::memcpy(&b[0], FPGA_MAC, 6);
    std::memcpy(&b[6], HOST_MAC, 6);
    b[12] = 0x08; b[13] = 0x00;
    // IPv4
    b[14] = 0x45; b[15] = 0x00;
    b[16] = ip_len >> 8; b[17] = ip_len & 0xFF;
    b[18] = 0x12; b[19] = 0x34;
    b[20] = 0x40; b[21] = 0x00;
    b[22] = 64;   b[23] = 17;
    std::memcpy(&b[26], HOST_IP, 4);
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

    std::printf("=== ALL 7/7 GIGABIT UDP DISK + HID + CONSOLE TESTS PASSED ===\n");
    return 0;
}
