// tb_card_tool.cpp — the card tool's FPGA (card_core) with a card (sd_card_model.h) behind a real UDP port: the program tools/ku5_card.py talks to it as to the board.
//   usage: tb_card_tool <port> [name=value ...]      port 0: any; it is printed. Lines on the standard input: remove, insert, set name=value, get <sector> <number>, fill <seed>, stat, quit
// Started by sim/test_ku5_card.py.
#include <arpa/inet.h>
#include <fcntl.h>
#include <iostream>
#include <string>
#include <sys/socket.h>
#include <unistd.h>
#include "Vcard_core.h"
#include "verilated.h"
#include "sd_card_model.h"
typedef std::vector<uint8_t> V;
static Vcard_core* d; static SdCard card; static uint64_t t = 0; static int loss = 0; static uint64_t c_lost = 0; static int bad_frames = 0;
static uint32_t crc32(const uint8_t* b, size_t n) { uint32_t c = ~0u; for (size_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xEDB88320u : c >> 1; } return ~c; }
static const uint8_t HM[6] = {0xAA, 0xBB, 0xCC, 1, 2, 3}, FM[6] = {2, 0x4B, 0x55, 0x35, 0x50, 0x86}, HI[4] = {192, 168, 246, 1}, FI[4] = {10, 10, 23, 246};
static uint16_t ipsum(const uint8_t* h) { uint32_t s = 0; for (int i = 0; i < 20; i += 2) s += h[i] << 8 | h[i + 1]; while (s >> 16) s = (s & 0xFFFF) + (s >> 16); return ~s; }
static int sk; static sockaddr_in peer; static bool have_peer = false; static std::deque<V> q; static V cur, txf; static size_t pos = 0; static int gap = 0; static bool was = false;

static void to_host(const V& f) {                                                          // a frame of the FPGA without preamble and CRC
  if (f.size() < 60 || std::memcmp(&f[0], HM, 6) || f[13] || ipsum(&f[14]) || std::memcmp(&f[30], HI, 4) || f[36] != 0x15 || f[37] != 0xB3) { bad_frames++; std::printf("ERROR frame of %zu bytes\n", f.size()); return; }
  size_t n = (f[38] << 8 | f[39]) - 8; if (42 + n > f.size()) { bad_frames++; std::printf("ERROR UDP length\n"); return; } if (loss && rand() % loss == 0) { c_lost++; return; }
  if (have_peer) sendto(sk, &f[42], n, 0, (sockaddr*)&peer, sizeof peer);
}
static bool from_host() {
  uint8_t b[2048]; bool any = false; sockaddr_in a; socklen_t l = sizeof a; ssize_t n;
  while (q.size() < 200 && (n = recvfrom(sk, b, sizeof b, MSG_DONTWAIT, (sockaddr*)&a, &l)) > 0) {
    peer = a; have_peer = any = true; l = sizeof a; if (loss && rand() % loss == 0) { c_lost++; continue; }
    V f(42 + n, 0); std::memcpy(&f[0], FM, 6); std::memcpy(&f[6], HM, 6); f[12] = 8; uint16_t ul = 8 + n, il = ul + 20; f[14] = 0x45; f[16] = il >> 8; f[17] = il; f[20] = 0x40; f[22] = 64; f[23] = 17; std::memcpy(&f[26], HI, 4); std::memcpy(&f[30], FI, 4);
    uint16_t c = ipsum(&f[14]); f[24] = c >> 8; f[25] = c; f[34] = 0x15; f[35] = 0xB3; f[36] = 0x21; f[37] = 0xCA; f[38] = ul >> 8; f[39] = ul; std::memcpy(&f[42], b, n); if (f.size() < 60) f.resize(60, 0); q.push_back(f);
  }
  return any;
}
static void gmii() {
  if (gap) { gap--; d->gmii_rx_dv = 0; }
  else if (cur.empty() && !q.empty()) { V b = q.front(); q.pop_front(); uint32_t c = crc32(b.data(), b.size()); cur.assign(7, 0x55); cur.push_back(0xD5); cur.insert(cur.end(), b.begin(), b.end()); for (int i = 0; i < 4; i++) cur.push_back(c >> 8 * i); pos = 0; }
  if (!cur.empty()) { d->gmii_rx_dv = 1; d->gmii_rxd = cur[pos++]; if (pos == cur.size()) { cur.clear(); gap = 12; } } else d->gmii_rx_dv = 0;
  bool en = d->gmii_tx_en; if (en) txf.push_back(d->gmii_txd);
  else if (was) { uint32_t w = 0, c = 1; if (txf.size() > 72) { std::memcpy(&w, &txf[txf.size() - 4], 4); c = crc32(&txf[8], txf.size() - 12); } if (w != c) { bad_frames++; std::printf("ERROR CRC of a frame\n"); } else to_host(V(txf.begin() + 8, txf.end() - 4)); txf.clear(); }
  was = en; d->gmii_clk = 1; d->eval();
}
static uint64_t nu = 2000, ng = 4000;
static void step() {
  if (nu <= ng) {
    t = nu; nu += 2000;
    if (!d->clk) { card.run(t); int c, x; card.line(t, c, x); d->sd_cmd_i = c; d->sd_dat_i = x; d->clk = 1; d->eval(); card.host(t, d->sd_clk, d->sd_cmd_o, d->sd_cmd_t, d->sd_dat_o, d->sd_dat_t); }
    else { d->clk = 0; d->eval(); }
  } else { t = ng; ng += 4000; if (!d->gmii_clk) gmii(); else { d->gmii_clk = 0; d->eval(); } }
}
static bool set(const std::string& s) {
  size_t e = s.find('='); if (e == std::string::npos) return false; std::string n = s.substr(0, e); double v = strtod(s.c_str() + e + 1, 0);
#define P(x) if (n == #x) { card.x = (decltype(card.x))v; return true; }
  P(v2) P(hc) P(xc) P(can_hs) P(cmd6) P(sectors) P(serial) P(au_erased) P(tx_clk) P(tx_cmd) P(rx) P(t_oh) P(t_od) P(t_ocr) P(acc_min) P(acc_max) P(gap_ns) P(busy_min) P(busy_max) P(t_erase) P(ncr) P(long_one) P(t_long) P(flip_data) P(flip_cmd) P(drop_cmd) P(refuse) P(trace)
  if (n == "loss") { loss = v; return true; } return false;
}
int main(int argc, char** argv) {
  sk = socket(AF_INET, SOCK_DGRAM, 0); sockaddr_in a{}; a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); a.sin_port = htons(argc > 1 ? atoi(argv[1]) : 0); int z = 4 << 20; setsockopt(sk, SOL_SOCKET, SO_RCVBUF, &z, sizeof z);
  if (bind(sk, (sockaddr*)&a, sizeof a)) { perror("bind"); return 1; } socklen_t l = sizeof a; getsockname(sk, (sockaddr*)&a, &l); for (int i = 2; i < argc; i++) if (!set(argv[i])) { std::printf("what is %s?\n", argv[i]); return 1; }
  d = new Vcard_core; d->gmii_rx_valid = 1; d->gmii_tx_step = 1; d->rst = 1; d->gmii_rst = 1; d->sd_cd_n = 0; d->eval(); for (int i = 0; i < 100; i++) step(); d->rst = 0; d->gmii_rst = 0;
  std::printf("port %d\n", ntohs(a.sin_port)); std::fflush(stdout); fcntl(0, F_SETFL, O_NONBLOCK); std::string in; char c;
  for (uint64_t k = 0;; k++) {
    bool any = from_host(); for (int i = 0; i < 400; i++) step(); if (!any && q.empty() && !d->busy && cur.empty() && !d->gmii_tx_en && d->sd_clk == 0 && k % 8 == 0) usleep(50);
    ssize_t r = 0; if (k % 64 == 0) while ((r = read(0, &c, 1)) == 1) {
      if (c != '\n') { in += c; continue; }
      if (in == "quit") goto out; else if (in == "remove") { card.remove(); d->sd_cd_n = 1; } else if (in == "insert") { card.insert(); card.hot = true; d->sd_cd_n = 0; }
      else if (in.rfind("set ", 0) == 0) { if (!set(in.substr(4))) std::printf("what? "); }
      else if (in.rfind("fill ", 0) == 0) { uint64_t sd = atoi(in.c_str() + 5); card.image = [sd](uint32_t lba) { SdCard::Sec s; uint64_t x = (lba + 1) * 0x9E3779B97F4A7C15ull ^ sd; for (auto& b : s) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; b = x >> 20; } return s; }; }
      else if (in.rfind("get ", 0) == 0) { unsigned s, n; std::sscanf(in.c_str() + 4, "%u %u", &s, &n); for (unsigned i = 0; i < n; i++) for (auto b : card.get(s + i)) std::printf("%02x", b); }
      else if (in == "stat") { std::printf("{\"errors\": %d, \"read\": %llu, \"written\": %llu, \"faults\": %llu, \"lost\": %llu, \"mhz\": %.2f, \"hs\": %d, \"ms\": %.3f, \"cmd\": {", card.errors + bad_frames, (unsigned long long)card.n_rd, (unsigned long long)card.n_wr, (unsigned long long)card.n_flip, (unsigned long long)c_lost, card.mhz, card.hs, t / 1e9); bool f = true; for (int i = 0; i < 64; i++) if (card.n_cmd[i]) { std::printf("%s\"%d\": %llu", f ? "" : ", ", i, (unsigned long long)card.n_cmd[i]); f = false; } std::printf("}}"); }
      std::printf("\n"); std::fflush(stdout); in.clear();
    }
    if (r == 0 && k % 64 == 0) break;                                                      // (whoever started this has ended)
  }
out: return card.errors + bad_frames ? 1 : 0;
}
