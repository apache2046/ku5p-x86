// ============================================================================
// tb_card.cpp — the PC's disk from the microSD card: ku5_link with ku5_card, sd_reader and ku5_store, the DDR4 bridge, a model of the memory controller, a card with
// pins (sd_card_model.h), and a host at the network that is there or not.
//   usage: tb_card <test> [seed] [milliseconds]      tests: boot claim alien fill bad kinds places cable mix wide   (all: every one once)
// What a sector contains depends on the card, on the place on the card and on nothing else, so a sector of another disk, another card or another place is always seen.
// The guest reads and writes runs of sectors anywhere, also behind the end of the disk and in the CD-ROM drive; everything read is compared with what was written last.
// Always checked: the card gets only the ten commands that read; no block outside of the header and the disk in use is ever read; the host gets no sector of the
// card's disk; no line of the memory outside of the store's parts is written; a written sector never comes back in its old state.
// ============================================================================
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "Vcard_wrap.h"
#include "verilated.h"
#include "sd_card_model.h"

typedef Vcard_wrap D; static D* d; typedef std::array<uint8_t, 512> Sec; typedef std::vector<uint8_t> V; typedef std::array<uint8_t, 32> Line;
static uint64_t rs = 0x9E3779B97F4A7C15ULL, t = 0; static int errors = 0; static const char* test = "";
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static bool one_in(uint32_t n) { return n && rnd() % n == 0; }
#define BAD(...) do { std::printf("ERROR %s @%.3f us: ", test, t / 1e6); std::printf(__VA_ARGS__); std::printf("\n"); std::fflush(stdout); if (++errors > 12) std::exit(1); } while (0)
#define CHECK(c, ...) do { if (!(c)) BAD(__VA_ARGS__); } while (0)
static Sec hash(uint64_t a, uint32_t b) { Sec s; uint64_t h = a * 0x9E3779B97F4A7C15ULL ^ (b + 1) * 0xD6E8FEB86659FD93ULL; for (int i = 0; i < 512; i++) { if (i % 8 == 0) { h ^= h >> 31; h *= 0xBF58476D1CE4E5B9ULL; } s[i] = h >> 8 * (i % 8); } return s; }

// ---- cards ----
struct Dsk { uint32_t start, len; };
struct Card {
  SdCard c; uint32_t serial; std::vector<Dsk> disks; uint32_t menu_len = 64; int secs = 10, def = 0; bool now = false; int fault = 0;       // fault of the header: 1 magic, 2 sum, 3 version
  Card(uint32_t s, std::vector<Dsk> l) : serial(s), disks(l) {
    c.serial = s; c.t_ocr = 300000000; c.acc_min = 20000000; c.acc_max = 120000000; c.gap_ns = 100; c.f_ident = 7;
    c.image = [this](uint32_t l) { return l == 1 ? head() : hash(serial, l); };
    c.on_read = [this](uint32_t l) { reads.insert(l); if (l != 1 && !(l >= wa && l < we) && !this->c.deaf) BAD("sector %u of the card was read, the disk is %u .. %u", l, wa, we - 1); };
  }
  uint32_t wa = 1, we = 2; std::unordered_set<uint32_t> reads;                              // the window that may be read
  Sec head() {
    uint32_t w[128] = {}; std::memcpy(w, fault == 1 ? "KU5CARD2" : "KU5CARD1", 8); w[2] = (fault == 3 ? 2 : 1) | disks.size() << 16; w[3] = def | secs << 8 | now << 16; w[4] = serial; w[5] = menu_len;
    for (size_t i = 0; i < disks.size() && i < 16; i++) { std::snprintf((char*)&w[8 + 7 * i], 16, "disk %zu", i); w[12 + 7 * i] = disks[i].start; w[13 + 7 * i] = disks[i].len; }
    uint32_t s = 0; for (int i = 0; i < 127; i++) s += w[i]; w[127] = -s + (fault == 2); Sec r; std::memcpy(r.data(), w, 512); return r;
  }
};
static Card* slot = nullptr;

// ---- memory controller ----
static std::unordered_map<uint32_t, Line> dram;
static Line& mem(uint32_t l) { auto i = dram.find(l); if (i == dram.end()) { Line x; uint32_t h = l * 2654435761u; for (auto& b : x) { h = h * 1664525 + 1013904223; b = h >> 24; } i = dram.emplace(l, x).first; } return i->second; }
struct Rd { Line b; uint64_t at; }; static std::deque<Rd> rq; static bool wd_v = false; static Line wd_b; static uint32_t wd_m; static uint64_t now_ui = 0;
static bool allowed(uint32_t l) { uint32_t mb = l >> 15; return l < 4096 || (mb >= 160 && mb < 224) || (mb >= 224 && mb < 232 && !d->v_keep) || (mb == 240) || mb >= 256; }      // the guest's few lines, the CD-ROM's part, the log of the writes (only for a host: with the card nothing waits), the table, the disk
static void ui_sample() {
  now_ui++; bool en = d->app_en && d->app_rdy, wd = d->app_wdf_wren && d->app_wdf_rdy;
  if (wd) { wd_v = true; wd_m = d->app_wdf_mask; std::memcpy(wd_b.data(), &d->app_wdf_data[0], 32); }
  if (en) {
    uint32_t a = d->app_addr >> 3;
    if (d->app_cmd == 0) { if (!wd_v) BAD("write command without data"); if (!allowed(a)) BAD("line %x of the memory is written", a); Line& m = mem(a); for (int i = 0; i < 32; i++) if (!(wd_m >> i & 1)) m[i] = wd_b[i]; wd_v = false; }
    else { Rd r; r.b = mem(a); r.at = now_ui + 18 + rnd() % 40; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); }
  }
}
static bool blocked = false;                                                                                            // the memory takes nothing for a while (t_stall)
static void ui_drive() { d->app_rd_data_valid = 0; if (!rq.empty() && now_ui >= rq.front().at) { d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b.data(), 32); rq.pop_front(); } d->app_rdy = !one_in(5) && !blocked; d->app_wdf_rdy = !one_in(5) && !blocked; }

// ---- the host ----
static uint32_t crc32(const uint8_t* b, size_t n) { uint32_t c = ~0u; for (size_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xEDB88320u : c >> 1; } return ~c; }
static uint16_t ipsum(const uint8_t* h) { uint32_t s = 0; for (int i = 0; i < 20; i += 2) s += h[i] << 8 | h[i + 1]; while (s >> 16) s = (s & 0xFFFF) + (s >> 16); return ~s; }
static const uint8_t HM[6] = {0xAA, 0xBB, 0xCC, 1, 2, 3}, FM[6] = {2, 0x4B, 0x55, 0x35, 0x50, 0x86}, HI[4] = {192, 168, 246, 1}, FI[4] = {10, 10, 23, 246};
static V ku5(uint8_t type, uint8_t sub, uint16_t seq, uint32_t lba, uint32_t fl, const V& pl = {}) {
  V b(58 + pl.size(), 0); std::memcpy(&b[0], FM, 6); std::memcpy(&b[6], HM, 6); b[12] = 8; uint16_t ul = 24 + pl.size(), il = ul + 20; b[14] = 0x45; b[16] = il >> 8; b[17] = il; b[20] = 0x40; b[22] = 64; b[23] = 17;
  std::memcpy(&b[26], HI, 4); std::memcpy(&b[30], FI, 4); uint16_t c = ipsum(&b[14]); b[24] = c >> 8; b[25] = c; b[34] = b[36] = 0x21; b[35] = b[37] = 0xCA; b[38] = ul >> 8; b[39] = ul;
  std::memcpy(&b[42], "KU5P", 4); b[46] = type; b[47] = sub; std::memcpy(&b[48], &seq, 2); std::memcpy(&b[50], &lba, 4); std::memcpy(&b[54], &fl, 4); if (!pl.empty()) std::memcpy(&b[58], pl.data(), pl.size()); return b;
}
static uint64_t t_power = 0; static bool cable = true;                                                                  // no cable: its clock stands still
struct Host {
  int mode = 0;                                                                            // 0 nobody, 1 with a disk, 2 without
  bool cd = false; uint32_t id = 0x77001, sectors = 0x380000; std::map<uint32_t, Sec> cow; uint16_t next = 0; bool known = false; uint64_t ack_at = 0, info_at = 0, flood_at = 0; int flood = 0; uint64_t wants = 0, writes = 0, cds = 0, states = 0; uint16_t in_no = 0; V state;
  Sec get(uint32_t l) { auto i = cow.find(l); return i != cow.end() ? i->second : hash(id, l); }
} h;
static std::deque<std::pair<uint64_t, V>> to_fpga; static V rx_cur, tx_cur; static size_t rx_pos = 0; static int rx_gap = 0; static bool tx_was = false;
static void to(const V& b, uint64_t delay = 0) { if (cable) to_fpga.push_back({t + delay, b}); }
static Sec cd_sector(uint32_t l) { return hash(0xCDCDCD, l); }
// (two random numbers in one expression: every compiler has its own order, and the same seed was another test on another machine)
static void piece(uint32_t l, bool rep) { l &= ~1u; uint16_t seq = rnd(); uint64_t late = rnd() % 8000000; V p(1024); for (int i = 0; i < 2; i++) { Sec s = l >> 27 ? cd_sector(l + i) : h.get(l + i); std::memcpy(&p[512 * i], s.data(), 512); } to(ku5(6, rep, seq, l, l >> 27 ? 0 : h.id << 16 | h.next, p), late); }
static int src() { return d->card_st[0] & 3; } static int sel() { return d->card_st[0] >> 3 & 31; }
static void host_frame(const V& f) {
  if (f.size() < 60 || f[13] || ipsum(&f[14]) || std::memcmp(&f[42], "KU5P", 4)) { if (!(f.size() >= 60 && f[13] == 6)) BAD("a frame that is none"); return; } if (!h.mode) return;
  uint8_t type = f[46]; uint16_t seq; uint32_t lba, fl; std::memcpy(&seq, &f[48], 2); std::memcpy(&lba, &f[50], 4); std::memcpy(&fl, &f[54], 4);
  if (type == 1 && lba >> 27) { h.cds++; piece(lba, true); if (one_in(3)) for (int i = 1; i < 6; i++) piece(lba + 2 * i, true); }
  else if (type == 1 || type == 3) {
    if (src() == 2) BAD("the host gets a packet of type %d about the card's disk", type); if (h.mode != 1 || (fl >> 16) != (h.id & 0xFFFF)) return;
    if (!h.known || (int16_t)((uint16_t)fl - h.next) > 0) { h.next = fl; h.known = true; }
    if (type == 1) { h.wants++; piece(lba, true); for (int i = 1; i < 4; i++) if (lba + 2 * i + 1 < h.sectors) piece(lba + 2 * i, true); }
    else { h.writes++; if (seq == h.next) { Sec s; std::memcpy(s.data(), &f[58], 512); h.cow[lba] = s; h.next++; } if (!h.ack_at) h.ack_at = t + 3000000; }
  } else if (type == 0x41) { h.states++; h.in_no = seq; h.state.assign(f.begin() + 58, f.begin() + 122); }
}
static void host_tick() {
  if (!h.mode) return;
  if (h.ack_at && t >= h.ack_at) { h.ack_at = 0; to(ku5(7, 0, h.next, 0, h.id << 16 | h.next)); }
  if (t >= h.info_at) { h.info_at = t + 150000000; to(ku5(5, h.cd, 0, h.mode == 1 ? h.sectors : 0, h.mode == 1 ? h.id : 0)); }
  if (h.flood && t >= h.flood_at) { h.flood_at = t + 12000000; piece(1u << 27 | rnd() % (h.flood == 2 ? 1u << 26 : 5000), true); if (h.mode == 1 && src() == 2) piece(rnd() % 100000, true); }      // (sectors of the CD-ROM nobody asked for, of its own disk, too: they must not take the place of anything)
}

// ---- the guest ----
static std::unordered_map<uint32_t, Sec> truth; static std::unordered_map<uint32_t, V> dummy; static std::unordered_map<uint32_t, std::vector<Sec>> maybe; static uint64_t c_rd = 0, c_wr = 0, c_err = 0, c_max = 0, c_over = 0, c_cd = 0;
struct G { int st = 0; bool wr = false; uint32_t lba = 0; int n = 0; uint32_t buf[128]; uint64_t t0 = 0; int gap = 0; } g; static bool guest_on = false, may_fail = false, may_wait = false; static uint32_t disk_len = 0; static Card* disk_card = nullptr; static Dsk disk{0, 0}; static int disk_src = 0; static bool last_err = false;
static std::function<uint32_t()> pick;
static Sec expect(uint32_t l) {
  if (l >> 27) return cd_sector(l); if (disk_src == 2 && l >= disk_len) { Sec z; z.fill(0); return z; } auto i = truth.find(l); if (i != truth.end()) return i->second;
  if (disk_src == 2) return l + disk.start == 1 ? disk_card->head() : hash(disk_card->serial, disk.start + l); return hash(h.id, l);
}
static void guest_after() {
  if (d->blk_buf_we) g.buf[d->blk_buf_waddr & 127] = d->blk_buf_wdata;
  if (d->blk_done) {
    if (g.st != 1) { BAD("done without a request"); return; } uint64_t w = t - g.t0; c_max = std::max(c_max, w); last_err = d->blk_err;
    if (d->blk_err) { c_err++; if (!may_fail || g.wr) BAD("error for sector %x", g.lba); }
    else if (g.wr) { if (g.lba < disk_len || disk_src == 1) { Sec s; std::memcpy(s.data(), g.buf, 512); truth[g.lba] = s; maybe.erase(g.lba); } else c_over++; c_wr++; }
    else {
      c_rd++; if (g.lba >> 27) c_cd++; Sec s; std::memcpy(s.data(), g.buf, 512); auto m = maybe.find(g.lba);
      if (m != maybe.end()) { bool ok = false; for (auto& x : m->second) ok |= x == s; if (!ok) BAD("sector %x is neither the old nor the new one after a reset", g.lba); truth[g.lba] = s; maybe.erase(m); }
      else { Sec e = expect(g.lba); if (e != s) { int k = 0; while (e[k] == s[k]) k++; bool old = truth.count(g.lba) && disk_src == 2 && hash(disk_card->serial, disk.start + g.lba) == s; BAD("sector %x: byte %d is %02x, expected %02x (%s%s)", g.lba, k, s[k], e[k], truth.count(g.lba) ? "written by the guest" : "from the card", old ? "; IT HAS COME BACK IN ITS OLD STATE" : ""); } }
    }
    g.st = 2; g.gap = one_in(3) ? rnd() % 2000 : 1 + rnd() % 40; g.lba++; g.n--; d->blk_rd_req = 0; d->blk_wr_req = 0;
  }
  if (g.st == 1 && !may_wait && t - g.t0 > 60000000000ull) { BAD("the guest waits for %.0f us (%s sector %x), step %d", (t - g.t0) / 1e6, g.wr ? "writing" : "reading", g.lba, d->card_st[0] >> 8 & 15); g.t0 = t; }
  if (g.st == 2 && --g.gap <= 0) g.st = g.n > 0 ? 3 : 0;
  if (g.st == 0 && guest_on) { g.lba = pick(); g.wr = one_in(3) && !(g.lba >> 27); g.n = one_in(4) ? 1 + rnd() % 64 : 1 + rnd() % 8; g.st = 3; }
  if (g.st == 3) { g.st = 1; g.t0 = t; if (g.wr) for (auto& x : g.buf) x = rnd(); d->blk_lba = g.lba; d->blk_rd_req = !g.wr; d->blk_wr_req = g.wr; }
}
static void give_up() {                                                                    // a reset in the middle of a write: both states are right afterwards
  if (g.st == 1 && g.wr && g.lba < disk_len) { Sec s; std::memcpy(s.data(), g.buf, 512); auto& m = maybe[g.lba]; if (m.empty()) m.push_back(expect(g.lba)); m.push_back(s); }
  d->blk_rd_req = 0; d->blk_wr_req = 0; g = G();
}

// ---- clocks; the reset of the PC as in ku5p_pc_top ----
static bool key0 = false, was_hold = true, no_guest_mem = false; static int rst_n = 0; static uint64_t holds = 0; static std::deque<V> in_sent; static uint64_t c_in = 0;
static bool r_out = false, r_wr; static uint32_t r_a; static Line r_w; static std::deque<std::pair<uint32_t, Line>> r_exp; static std::unordered_map<uint32_t, Line> ram;
static void soc_edge() {
  bool cmd = d->ram_req && d->ram_cmd_ack; if (d->ram_rd_valid && !d->soc_rst) { if (r_exp.empty()) BAD("guest memory: data without a request"); else { if (std::memcmp(&d->ram_rdata[0], r_exp.front().second.data(), 32)) BAD("guest memory %x", r_exp.front().first); r_exp.pop_front(); } }
  if (cmd) { if (r_wr) ram[r_a] = r_w; else { auto i = ram.find(r_a); r_exp.push_back({r_a, i != ram.end() ? i->second : mem(r_a)}); } r_out = false; }
  if (d->in_req && d->in_ack) { V p(24); std::memcpy(&p[0], &d->in_d[0], 24); if (in_sent.empty() || p != in_sent.front()) BAD("input packet"); if (!in_sent.empty()) in_sent.pop_front(); c_in++; }
  d->soc_clk = 1; d->eval();
  bool hold = d->hold || key0; if (hold) rst_n = 0; else if (rst_n < 127) rst_n++;
  if (d->hold && !was_hold) holds++; was_hold = d->hold; bool rst = hold || rst_n < 127;
  if (rst && !d->soc_rst) { give_up(); d->ram_req = 0; r_out = false; r_exp.clear(); ram.clear(); }
  if (!rst && d->soc_rst) {                                                                // the PC starts: from which disk?
    static uint64_t seen = 0; int s = src(), n = sel(); if (seen != holds) { truth.clear(); maybe.clear(); seen = holds; }
    disk_src = s; if (s == 2) { disk_card = slot; disk = n == 16 ? Dsk{0, slot->menu_len} : slot->disks[n]; disk_len = disk.len; if (d->disk_sectors != disk.len) BAD("the PC sees %u sectors, disk %d has %u", d->disk_sectors, n, disk.len); } else disk_len = h.sectors;
  }
  d->soc_rst = rst; d->in_ack = d->in_req && !d->in_ack && one_in(20);
  if (!rst) { guest_after(); if (!r_out && r_exp.size() < 6 && one_in(12)) { r_out = true; r_wr = one_in(3); r_a = rnd() % 4096; for (auto& x : r_w) x = rnd(); } d->ram_req = r_out; d->ram_wr = r_wr; d->ram_line_addr = r_a; std::memcpy(&d->ram_wdata[0], r_w.data(), 32); }
  d->blk_buf_rdata = g.buf[d->blk_buf_raddr & 127]; d->eval();
}
static void gmii_edge() {
  if (rx_gap) { rx_gap--; d->gmii_rx_dv = 0; }
  else if (rx_cur.empty() && !to_fpga.empty() && to_fpga.front().first <= t) { V b = to_fpga.front().second; to_fpga.pop_front(); if (b.size() < 60) b.resize(60, 0); uint32_t c = crc32(b.data(), b.size()); rx_cur.assign(7, 0x55); rx_cur.push_back(0xD5); rx_cur.insert(rx_cur.end(), b.begin(), b.end()); for (int i = 0; i < 4; i++) rx_cur.push_back(c >> 8 * i); rx_pos = 0; }
  if (!rx_cur.empty()) { d->gmii_rx_dv = 1; d->gmii_rxd = rx_cur[rx_pos++]; if (rx_pos == rx_cur.size()) { rx_cur.clear(); rx_gap = 12; } } else d->gmii_rx_dv = 0;
  bool en = d->gmii_tx_en; if (en) tx_cur.push_back(d->gmii_txd); else if (tx_was) { if (tx_cur.size() >= 72) host_frame(V(tx_cur.begin() + 8, tx_cur.end() - 4)); else if (t > t_power + 3000000) BAD("frame of %zu bytes", tx_cur.size()); tx_cur.clear(); } tx_was = en; host_tick(); d->gmii_clk = 1; d->eval();
}
static uint64_t nx_s = 3050, nx_u = 2000, nx_g = 4000; static bool trace = false; extern uint64_t t_new;
static void watch() {
  static uint32_t o = ~0u, oa = ~0u; uint32_t v = d->card_st[0]; if ((v ^ o) & 0xFF) t_new = t;
  if (trace && (((v ^ o) & 0x003FFFFF) || oa != d->v_a)) std::printf("  %.3f us: src %d used %d disk %d step %d%s%s%s%s ready %d way %d | arbiter %d store %d pages %x fill %x\n", t / 1e6, v & 3, v >> 2 & 1, v >> 3 & 31, v >> 8 & 15, v >> 12 & 1 ? " refused" : "", v >> 13 & 1 ? " wrong" : "", v >> 14 & 1 ? " full" : "", v >> 15 & 1 ? " want" : "", v >> 16 & 1, v >> 20 & 3, d->v_a & 7, d->v_a >> 3 & 31, d->v_a >> 8 & 3, d->card_st[2]);
  o = v; oa = d->v_a;
}
static void step() {
  if (nx_u <= nx_s && nx_u <= nx_g) {
    t = nx_u; nx_u += 2000;
    if (!d->ui_clk) {
      if (!d->ui_rst) ui_sample(); int c = 1, x = 15; if (slot) { slot->c.run(t); slot->c.line(t, c, x); } d->sd_cmd_i = c; d->sd_dat_i = x; d->ui_clk = 1; d->eval(); ui_drive(); d->eval(); watch();
      if (slot) slot->c.host(t, d->sd_clk, d->sd_cmd_o, d->sd_cmd_t, 15, 15);
    } else { d->ui_clk = 0; d->eval(); }
  } else if (nx_s <= nx_g) { t = nx_s; nx_s += 3050; if (!d->soc_clk) soc_edge(); else { d->soc_clk = 0; d->eval(); } }
  else { t = nx_g; nx_g += 4000; if (!cable) return; if (!d->gmii_clk) gmii_edge(); else { d->gmii_clk = 0; d->eval(); } }
}
static void run(double us) { uint64_t e = t + (uint64_t)(us * 1e6); while (t < e) step(); }
template <class F> static bool until(F f, double us) { uint64_t e = t + (uint64_t)(us * 1e6); while (t < e) { step(); if (f()) return true; } return false; }

// ---- hands ----
static void out() { if (slot) slot->c.remove(); slot = nullptr; d->sd_cd_n = 1; }
static void put(Card* c) { slot = c; SdCard& s = c->c; s.now = t; s.insert(); int v[5] = {d->sd_clk, d->sd_cmd_o, d->sd_cmd_t, 15, 15}; for (int i = 0; i < 5; i++) { s.h[i] = s.hv[i] = v[i]; s.chg[i] = 0; } s.hq.clear(); s.hl.assign(1, {t, v[2] ? -1 : v[1], -1}); s.hot = !d->ui_rst; d->sd_cd_n = 0; }
static void window(Card* c, int n) { if (n < 0) { c->wa = 0; c->we = c->menu_len; } else { c->wa = c->disks[n].start; c->we = c->wa + c->disks[n].len; } }
static void menu(uint8_t v) { d->bm_d = v; d->bm_tog = !d->bm_tog; }
static void jtag(uint16_t v) { d->ct_d = v; d->ct_tog = !d->ct_tog; }
static void press0(double us) { key0 = true; run(us); key0 = false; }
static bool pc_up() { return !d->soc_rst; }
uint64_t t_new = 0;                                                                 // the last change of source or disk (the reset of the PC follows a little later)
static bool started(int s, int n) { return pc_up() && !d->hold && t > t_new + 300000 && src() == s && (s != 2 || sel() == n); }
static void power(Card* c) {                                                               // everything from the beginning, as after the reset key
  out(); t_power = t; d->ui_rst = 1; d->gmii_rst = 1; key0 = false; guest_on = false; may_fail = may_wait = false; h = Host(); to_fpga.clear(); rx_cur.clear(); tx_cur.clear(); tx_was = false; rx_gap = 0; jtag(0); run(1); rq.clear(); wd_v = false; d->gmii_rst = 0; if (c) put(c); d->ui_rst = 0; run(0.2);
}
static bool one(uint32_t l, bool wr, double us = 60000) { g = G(); g.lba = l; g.wr = wr; g.n = 1; g.st = 3; last_err = false; uint64_t a = c_rd + c_wr + c_err; return until([&] { return c_rd + c_wr + c_err != a; }, us); }
static void rd(uint32_t l) { if (!one(l, false)) BAD("no answer for sector %x; state %08x %08x %08x %08x, misses %u", l, d->card_st[0], d->card_st[1], d->card_st[2], d->card_st[3], d->n_miss); }
static void wr(uint32_t l) { if (!one(l, true)) BAD("writing sector %x does not end", l); }
static void ends(Card& c) {                                                                // what the card has seen
  static const int ok[] = {0, 2, 3, 6, 7, 8, 12, 16, 18, 55}; for (int i = 0; i < 64; i++) { if (c.c.n_cmd[i] && !std::count(ok, ok + 10, i)) BAD("the card got CMD%d", i); if (c.c.n_acmd[i] && i && i != 6 && i != 41 && !(i == 8 && c.c.drop_cmd)) BAD("the card got ACMD%d", i); }          // (8: a CMD0 after CMD55 got lost, on purpose)
  errors += c.c.errors; c.c.errors = 0; if (c.c.n_wr || !c.c.mem.empty()) BAD("the card was written");
}
static Card four(uint32_t serial, uint32_t len) { return Card(serial, {{2048, len}, {2048 + len + 2048, len - 64}, {2 * (len + 2048) + 2048, len / 2 & ~1u}, {3 * (len + 2048) + 2048, len}}); }

// ---------------------------------------------------------------- tests ----
// four disks, no cable: menu, choice, writing, reset of the PC, another disk after the reset key
static void t_boot() {
  Card c = four(0xABC1230, 6000); cable = false; window(&c, -1); power(&c); CHECK(d->hold, "the PC is not held while the card is looked at");
  if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); CHECK(d->menu_on, "the menu is not on"); rd(0); rd(1); rd(63); CHECK(!std::memcmp(g.buf, g.buf, 1), "x"); menu(0x02); run(1); CHECK(d->show == 2, "disk 2 is not marked");
  menu(0xA7); if (!until([] { return d->refused; }, 5000)) BAD("disk 7 is not refused"); CHECK(started(2, 16) && d->menu_on, "the menu is gone after a refused choice"); rd(5);
  for (int n : {2, 0, 3, 1}) {
    window(&c, n); uint64_t a = holds; menu(0xA0 | n); if (!until([&] { return holds > a && started(2, n); }, 20000)) BAD("disk %d does not start", n); CHECK(!d->menu_on, "the menu is still on");
    rd(0); wr(0); rd(0); wr(5999 / 2 - 60); rd(5999 / 2 - 60); rd(disk.len - 1); rd(disk.len); wr(disk.len + 5); rd(disk.len + 5); wr(100 + (7u << 19)); rd(100); rd(100 + (7u << 19));        // (behind the end: zeros, and nothing of it reaches sector 100, which has the same place)
    menu(0xA1); menu(0x01); run(50); CHECK(started(2, n), "the port of the menu works while disk %d runs", n); press0(3); if (!until(pc_up, 100)) BAD("the PC does not start again"); CHECK(started(2, n), "another disk after a reset of the PC"); rd(0); rd(5999 / 2 - 60); rd(1);
    window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu after the reset key"); rd(0);
  }
  cable = true; ends(c);
}
// who has the disk: the host as long as nobody has used the card
static void t_claim() {
  Card c = four(0xABC1240, 3000); c.def = 1;
  // a host from the beginning; the card has a menu
  window(&c, -1); power(&c); h.mode = 1; if (!until([] { return started(1, 0); }, 40000)) BAD("the host does not get the disk"); rd(0); wr(5); rd(5); run(5000); CHECK(src() == 1, "the card takes over from the host"); until([] { return h.cow.size() == 1; }, 2000); CHECK(h.cow.size() == 1, "the host does not get what is written");
  // it comes while the menu is there
  power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); rd(0); run(500); uint64_t a = holds; h.mode = 1; if (!until([&] { return holds > a && started(1, 0); }, 5000)) BAD("the host does not take over in the menu"); rd(0); rd(9); wr(9); rd(9);
  // a disk has started by itself (nobody has pressed a key), the PC reads and writes: the host still takes over, gets nothing of what was written, and the PC sees only the host's disk
  power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&c, 1); menu(0xA1); if (!until([] { return started(2, 1); }, 20000)) BAD("disk 1 does not start by itself"); rd(1); wr(5); wr(700); pick = [] { return rnd() % 2900; }; guest_on = true; run(200); guest_on = false; a = holds; h.mode = 1;
  if (!until([&] { return holds > a && started(1, 0); }, 5000)) BAD("the host does not take over from a disk that has started by itself"); for (uint32_t l : {5u, 700u, 1u, 0u}) rd(l); run(500); CHECK(h.cow.empty(), "the host got %zu sectors that were written to the card's disk", h.cow.size()); wr(5); rd(5);
  // but not later than TAKE (10 ms here) from the beginning: somebody may be at work by then
  power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&c, 1); menu(0xA1); if (!until([] { return started(2, 1); }, 20000)) BAD("disk 1 does not start by itself"); wr(5); until([] { return t > t_power + 10100000000ull; }, 20000); h.mode = 1; run(1500); CHECK(started(2, 1), "the host has taken the disk away after a long time"); rd(5);
  // a key was pressed in the menu: the menu stays
  power(&c); window(&c, -1); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); menu(0xC0); run(5); h.mode = 1; run(1500); CHECK(started(2, 16), "the host has taken the menu away from somebody who uses it"); rd(3);
  // the card is forbidden while the menu is there, and the menu chooses: that must not keep the host out
  power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); jtag(0x80); run(20); menu(0xA1); run(300); h.mode = 1; if (!until([] { return started(1, 0); }, 5000)) BAD("a choice in the menu keeps the host out although the card is forbidden"); rd(0);
  // it comes after the choice: too late; its CD-ROM drive is there all the same
  power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&c, 2); menu(0xC0); run(2); menu(0xA2); if (!until([] { return started(2, 2); }, 20000)) BAD("disk 2 does not start"); h.mode = 1; h.cd = true; run(1500); CHECK(started(2, 2), "the host has taken the disk away"); CHECK(d->cd_on, "no CD-ROM drive"); wr(1); rd(1); rd(1u << 27 | 77); rd(0); h.cd = false;
  // no menu: the card waits for the host
  Card e = four(0xABC1250, 3000); e.def = 3; e.secs = 0; window(&e, 3); power(&e); uint64_t t0 = t; run(2500); CHECK(d->hold && src() == 0, "the card does not wait for the host"); if (!until([] { return started(2, 3); }, 9000)) BAD("disk 3 does not start by itself"); CHECK((t - t0) / 1e6 > 3900, "it has not waited");
  h.mode = 1; if (!until([] { return started(1, 0); }, 5000)) BAD("the host may take over until the disk is used"); rd(3);
  power(&e); h.mode = 1; if (!until([] { return started(1, 0); }, 40000)) BAD("the host does not get the disk (no menu)"); rd(0);
  power(&e); if (!until([] { return started(2, 3); }, 40000)) BAD("disk 3 does not start by itself"); rd(0); until([] { return t > t_power + 10100000000ull; }, 20000); h.mode = 1; run(1500); CHECK(started(2, 3), "the host has taken a disk that is in use"); rd(1); wr(2); rd(2);
  e.now = true; power(&e); t0 = t; if (!until([] { return started(2, 3); }, 40000)) BAD("disk 3 does not start (at once)"); CHECK((t - t0) / 1e6 < 3000, "it has waited"); rd(0); e.now = false;
  // the key at power on: the menu, also when the card says none
  d->key_a = 1; window(&e, -1); power(&e); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu with the key"); d->key_a = 0; rd(0);
  // JTAG: no card; no disk of a host; choices from outside, also away from the host
  power(&c); jtag(0x80); run(20); h.mode = 0; run(6000); CHECK(src() == 0 && !d->hold, "the card is used although it is forbidden"); h.mode = 1; if (!until([] { return started(1, 0); }, 40000)) BAD("the host does not get the disk (no card)"); rd(0);
  window(&c, 1); a = holds; jtag(0x41 | 0x10); if (!until([&] { return holds > a && started(2, 1); }, 40000)) BAD("JTAG cannot choose disk 1"); rd(0); wr(3); rd(3); run(500); CHECK(started(2, 1), "the host takes over although it is forbidden");
  window(&c, -1); a = holds; jtag(0x60); if (!until([&] { return holds > a && started(2, 16); }, 40000)) BAD("JTAG cannot bring the menu"); rd(0); ends(c); ends(e);
}
// cards that are not ours, or damaged; a card is taken out and another one is put in
static void t_alien() {
  for (int k = 1; k <= 3; k++) { Card c = four(0x1110000 + k, 3000); c.fault = k; window(&c, -1); power(&c); run(9000); CHECK(src() == 0 && !d->hold && (d->card_st[0] >> 8 & 15) == 5, "a card with a wrong header (%d) is used", k); h.mode = 1; if (!until([] { return started(1, 0); }, 5000)) BAD("the host does not get the disk"); rd(0); ends(c); }
  struct { Dsk k; const char* why; } W[] = {{{2048, 3670018}, "more than 1792 MB"}, {{2048, 3001}, "an odd number of sectors"}, {{2048, 0}, "no sectors"}, {{62, 3000}, "in the menu's part"}, {{0xFFFFF000, 0x2000}, "over the end of the numbers"}};
  for (auto& w : W) {
    Card c(0x2220000, {{2048, 3000}, w.k}); window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); uint64_t a = holds; menu(0xA1); if (!until([] { return d->refused; }, 5000)) BAD("a disk with %s is not refused", w.why); run(500); CHECK(holds == a && started(2, 16), "a disk with %s", w.why); rd(3);
    window(&c, 0); menu(0xA0); if (!until([&] { return started(2, 0); }, 20000)) BAD("disk 0 does not start after the wrong one"); rd(9); ends(c);
    c.secs = 0; c.def = 1; window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("a disk with %s starts by itself: the menu should come instead", w.why); rd(3); ends(c);
  }
  Card a = four(0x3330000, 4000), b = four(0x3340000, 4000); window(&a, -1); window(&b, -1); power(&a); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&a, 0); menu(0xA0); if (!until([] { return started(2, 0); }, 20000)) BAD("no disk"); wr(10); rd(3000); out(); rd(10); run(50); b.wa = b.we = 1; put(&b); run(8000);
  CHECK(d->card_st[0] >> 13 & 1, "the other card is not noticed"); rd(10); may_wait = true; one(1500, false, 3000); g = G(); d->blk_rd_req = 0; run(10); may_wait = false; out(); run(50); put(&a); one(1500, false); rd(3999); rd(10); CHECK(started(2, 0), "the PC was reset"); for (auto x : b.reads) if (x != 1) BAD("sector %u of the other card was read", x);
  // in the menu another card is welcome
  window(&a, -1); window(&b, -1); power(&a); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); rd(1); uint64_t q = holds; out(); run(300); put(&b); if (!until([&] { return holds > q && started(2, 16) && disk_card == slot; }, 40000)) BAD("the menu of the new card does not come"); rd(1); rd(2);
  // its identification comes damaged once, at the beginning or when it is put in again (not both: the same damage twice would look like the same card): it is asked again, and not taken for another card.
  // (a card that works with the first sampling time: with another one the second start would hide the damage)
  for (int k = 0; k < 2; k++) { Card m = four(0x3350000 + k, 6000); m.c.t_od = 6000; m.c.tx_clk = m.c.tx_cmd = 2200; m.c.rx = 1500; m.c.hurt_long = k == 0; window(&m, -1); power(&m); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu after a damaged identification"); window(&m, 0); menu(0xA0); if (!until([] { return started(2, 0); }, 20000)) BAD("no disk");
    rd(3); out(); run(50); m.c.hurt_long = k == 1; put(&m); one(5900, false, 30000); CHECK(!m.c.hurt_long && !(d->card_st[0] >> 13 & 1), "the same card is taken for another one after a damaged identification (%s)", k ? "when it was put in again" : "at the beginning"); rd(5901); ends(m); }
  // put in later: found; an empty slot does not hold up the PC
  power(nullptr); run(3000); CHECK(!d->hold && src() == 0, "an empty slot holds the PC"); put(&b); if (!until([] { return started(2, 16); }, 40000)) BAD("a card that is put in later is not found"); rd(2); ends(a); ends(b);
}
// when everything is in the memory the card is not needed any more
static void t_fill() {
  Card c = four(0x4440000, 2000); window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&c, 1); menu(0xA1); if (!until([] { return started(2, 1); }, 20000)) BAD("no disk"); rd(1900); wr(17); uint64_t t0 = t;
  if (!until([] { return d->card_st[0] >> 14 & 1; }, 200000)) BAD("the memory is never full"); double v = 1936 * 512 / ((t - t0) / 1e6); run(200); std::printf("  1 MB filled with %.1f MB/s; clock of the card %s afterwards\n", v, c.c.hv[0] ? "high" : "low"); CHECK(v > 17, "filling is slow"); uint64_t k = c.c.clocks; run(300); CHECK(k == c.c.clocks, "the clock of the card goes on when there is nothing to do");
  for (uint32_t i = 0; i < 1936; i++) if (!c.reads.count(c.disks[1].start + i)) { BAD("sector %u was never read", i); break; } out(); for (int i = 0; i < 400; i++) { uint32_t l = rnd() % 2000; one_in(4) ? wr(l) : rd(l); } ends(c);
  // the same with the next disk, chosen in the menu and by JTAG: what was complete of the disk before says nothing about this one. Only then "everything is in the memory" is true, and the card can go
  for (int n : {3, 0}) {
    if (n == 3) { window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&c, 3); menu(0xA3); } else { put(&c); run(100); window(&c, 0); jtag(0x50); }
    if (!until([&] { return started(2, n); }, 40000)) BAD("disk %d does not start", n); if (!until([] { return d->card_st[0] >> 14 & 1; }, 200000)) BAD("the memory is never full (disk %d)", n);
    uint32_t gone = 0; for (uint32_t i = 0; i < c.disks[n].len; i++) gone += !c.reads.count(c.disks[n].start + i); CHECK(!gone, "disk %d: %u sectors were never read, but everything is said to be in the memory", n, gone); run(200); out(); for (int i = 0; i < 200; i++) rd(rnd() % c.disks[n].len); ends(c);
  }
}
// the memory takes nothing for 250 us, again and again while the disk is copied into it: both pages between card and store are full then, the clock of the card has to stand still, and no sector may be lost.
// (The tests with random numbers come to this state only sometimes)
static void t_stall() {
  Card c = four(0x4450000, 1200); window(&c, 0); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); menu(0xA0); if (!until([] { return started(2, 0); }, 20000)) BAD("no disk");
  int n = 0, stood = 0; uint64_t extra = 0, worst = 0; while (!(d->card_st[0] >> 14 & 1) && n < 200) {
    run(40 + n % 7 * 9); if (d->card_st[0] >> 14 & 1) break; blocked = true; uint64_t b = t, e = t + 250000000, k = c.c.clocks, last = t; bool still = false;
    while (t < e) { step(); if (c.c.clocks != k) { extra += still; k = c.c.clocks; last = t; } else if (!still && t - last > 2000000) { still = true; worst = std::max(worst, last - b); } }          // (2 us without a clock: it has stopped; from then on not one more until the memory takes something again)
    stood += still; blocked = false; n++;
  }
  if (!until([] { return d->card_st[0] >> 14 & 1; }, 200000)) BAD("the memory is never full"); std::printf("  the memory took nothing for 250 us %d times, the clock of the card stopped in %d of them after %.0f us at most, %llu clocks came behind that\n", n, stood, worst / 1e6, (unsigned long long)extra);
  CHECK(n >= 10, "only %d stops", n); CHECK(stood == n, "the clock of the card goes on without room for a sector"); CHECK(!extra, "%llu clocks of the card while there is no room", (unsigned long long)extra);
  run(200); out(); for (uint32_t i = 0; i < c.disks[0].len; i++) rd(i); ends(c);
}
// sectors that cannot be read: an error for the PC, everything else goes on
static void t_bad() {
  Card c = four(0x5550000, 1600); c.c.unreadable = [&](uint32_t l) { return l == c.disks[0].start + 700 || l == c.disks[0].start + 1501; }; window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 40000)) BAD("no menu"); window(&c, 0); menu(0xA0); if (!until([] { return started(2, 0); }, 20000)) BAD("no disk");
  may_fail = true; one(1501, false, 200000); CHECK(last_err, "no error for a sector that cannot be read"); rd(1400); CHECK(!last_err, "x"); one(1501, false, 200000); CHECK(last_err, "no second error"); wr(1501); one(1501, false); CHECK(!last_err, "a sector that was written is read from the card"); rd(1502); rd(1550); one(700, false, 200000); CHECK(last_err, "no error for the other one"); may_fail = false;
  if (!until([] { return d->card_st[0] >> 14 & 1; }, 400000)) BAD("the rest is never filled in"); rd(702); rd(699); rd(1599); ends(c); std::printf("  %llu errors for the PC, %u of the card, %u left out\n", (unsigned long long)c_err, d->card_st[1] & 0xFFFF, d->card_st[1] >> 16);
}
// all kinds of cards, the slowest and the fastest I/O blocks, the time at the beginning as on the board (SLOW = 640 in tb_card_640)
static void t_kinds() {
  for (int k = 0; k < 10; k++) {
    Card c = four(0x6660000 + k, 3000); SdCard& s = c.c; if (k == 0) { s.v2 = s.hc = s.cmd6 = s.can_hs = false; s.sectors = 1984 * 512; } if (k == 1) { s.hc = false; s.sectors = 3911680; } if (k == 2) s.sectors = 249737216; if (k == 3) s.can_hs = false;
    if (k == 4) { s.t_od = 14000; s.tx_clk = s.tx_cmd = 4800; s.rx = 4000; } if (k == 5) { s.t_od = 14000; s.tx_clk = s.tx_cmd = 2200; s.rx = 1500; } if (k == 6) { s.ncr = 60; s.gap_ns = 3000; } if (k == 7) { s.tx_clk = 6500; s.tx_cmd = 7000; s.rx = 5000; } if (k == 8) { s.long_one = 6; s.t_long = 4000000000ull; } if (k == 9) { s.t_od = 6000; s.tx_clk = s.tx_cmd = 2200; s.rx = 1500; }          // 9: as the card on the board
    window(&c, -1); power(&c); if (!until([] { return started(2, 16); }, 120000)) { BAD("no menu, card %d: last error %02x", k, d->card_st[0] >> 24); continue; } window(&c, 2); menu(0xA2); if (!until([] { return started(2, 2); }, 60000)) BAD("no disk, card %d", k); for (int i = 0; i < 12; i++) rd(rnd() % 1500);
    double mhz = s.hs ? 50 : 25; CHECK(k == 7 || s.hs == !(k == 0 || k == 3), "card %d: %s speed", k, s.hs ? "high" : "default"); std::printf("  card %d: %.0f MHz, way %d, %u errors\n", k, mhz, d->card_st[0] >> 20 & 3, d->card_st[1] & 0xFFFF); 
    if (s.hs) { uint64_t c1 = s.tx_clk + s.t_od + s.rx; unsigned w = c1 < 20000 ? 0 : c1 < 24000 ? 1 : 2, e = d->card_st[1] & 0xFFFF; CHECK((d->card_st[0] >> 20 & 3) == w && (w || !e), "card %d: data %.1f ns after the edge, way %d instead of %u, %u errors", k, c1 / 1e3, d->card_st[0] >> 20 & 3, w, e); } ends(c);
  }
}
// no two parts of a disk of 1792 MB have the same place in the memory
static void t_places() {
  std::vector<bool> s(32768); for (uint32_t b = 0; b < 28672; b++) { d->t_lba = b << 7 | rnd() % 128; d->eval(); if (d->t_place >= 28672 || s[d->t_place]) { BAD("64 KB number %u: place %u is out of range or taken", b, d->t_place); break; } s[d->t_place] = true; } std::printf("  28672 places, each one once\n");
}
// the cable is there: input packets, the CD-ROM drive, a host without a disk; it is pulled out: nothing hangs
static void t_cable() {
  Card c = four(0x7770000, 3000); window(&c, -1); power(&c); h.mode = 2; h.cd = true; if (!until([] { return started(2, 16); }, 40000)) BAD("no menu with a host without a disk"); run(300); CHECK(d->cd_on, "no CD-ROM drive in the menu"); window(&c, 0); menu(0xA0); if (!until([] { return started(2, 0); }, 20000)) BAD("no disk");
  to(ku5(0x40, 0, 0, 0, 0)); until([] { return h.states > 0; }, 1000); for (int i = 0; i < 5; i++) { V p(24); for (auto& x : p) x = rnd(); in_sent.push_back(p); uint64_t a = c_in; to(ku5(0x12, 0, h.in_no + 1, 0, 0, p)); if (!until([&] { return c_in > a; }, 500)) BAD("an input packet does not arrive"); until([&] { return false; }, 30); }
  uint32_t id; to(ku5(0x40, 0, 0, 0, 0)); run(50); std::memcpy(&id, &h.state[8], 4); CHECK(!(id & 1) && id, "the number of the disk is %x: even ones are the card's", id);
  rd(1u << 27 | 1000); rd(1u << 27 | 5); wr(1); h.mode = 0; cable = false; for (int i = 0; i < 40; i++) one_in(3) ? wr(rnd() % 3000) : rd(rnd() % 3000);
  may_wait = true; one(1u << 27 | 90000, false, 2000); g = G(); d->blk_rd_req = 0; run(5); may_wait = false; for (int i = 0; i < 40; i++) one_in(3) ? wr(rnd() % 3000) : rd(rnd() % 3000);                    // (a sector of the CD-ROM is wanted and nobody answers; the PC gives up)
  CHECK(d->cd_on, "the drive has vanished while the PC runs"); run(1500); press0(3); until(pc_up, 100); run(10); CHECK(!d->cd_on, "a drive without a host after a reset"); rd(1); cable = true; h.mode = 2; h.info_at = 0; if (!until([] { return d->cd_on; }, 2000)) BAD("the drive does not come back"); rd(1u << 27 | 90000); ends(c);
}
// everything at random
static void t_mix(double ms, bool wide) {
  uint32_t len = wide ? 3670016 : 2000 + rnd() % 3000 * 2; Card c = wide ? Card(0x8880000 + (rnd() << 12), {{2048, len}}) : four(0x8880000 + (rnd() << 12), len); Card other = four(0x9990000, 3000); other.wa = other.we = 1; if (wide) c.c.sectors = 1u << 28 >> 4;
  SdCard& s = c.c; if (!wide) { s.flip_data = one_in(2) ? 0 : 200; s.flip_cmd = one_in(2) ? 0 : 150; s.drop_cmd = one_in(2) ? 0 : 150; s.can_hs = !one_in(4); s.t_od = 6000 + rnd() % 8000; } s.long_one = one_in(3) ? 60 : 0; s.t_long = 2000000000ull; bool net = one_in(2) || wide;
  window(&c, -1); power(&c); h.mode = net ? 2 : 0; h.cd = net; h.flood = net ? wide ? 2 : 1 : 0; if (!until([] { return started(2, 16); }, 300000)) { BAD("no menu"); return; } int n = wide ? 0 : rnd() % 4; window(&c, n); menu(0xC0); run(2); menu(0xA0 | n); if (!until([&] { return started(2, n); }, 300000)) { BAD("no disk"); return; }
  uint32_t L = disk.len; pick = [L, wide]() -> uint32_t {
    if (d->cd_on && one_in(8)) return 1u << 27 | (one_in(3) ? rnd() % (1u << 26) : rnd() % 4000); if (one_in(60)) { uint32_t l = L + rnd() % 1000; return l + (one_in(2) ? (7u << 19) : 0); }
    if (wide) { static std::vector<uint32_t> old; if (!old.empty() && one_in(2)) return old[rnd() % old.size()]; uint32_t l = (rnd() % 7) << 19, m = one_in(2) ? 1u << 19 : 3000; l = std::min(l | rnd() % m, L - 1); old.push_back(l); return l; }
    return one_in(3) ? rnd() % std::min(L, 600u) : one_in(20) ? L - 1 - rnd() % 80 : rnd() % L; };
  guest_on = true; if (net) h.mode = one_in(2) ? 1 : 2; uint64_t e = t + (uint64_t)(ms * 1e9), ev = t + 500000000; int resets = 0, pulls = 0, swaps = 0;      // (with a disk of its own that nobody wants)
  while (t < e) {
    step(); if (t < ev) continue; ev = t + 300000000 + rnd() % 1500000000; int k = rnd() % 10;
    if (k < 3) { press0(1 + rnd() % 3); resets++; } else if (k < 6 && !wide) { out(); run(20 + rnd() % 1500); if (one_in(3)) { put(&other); run(rnd() % 6000); out(); run(20 + rnd() % 300); swaps++; } put(&c); pulls++; }
    else if (k < 7 && net) { h.mode = 0; run(rnd() % 1000); h.mode = 2; h.info_at = 0; } else if (k == 7) menu(rnd());
  }
  guest_on = false; h.flood = 0; if (h.mode == 0 && net) h.mode = 2; if (!until([] { return g.st == 0; }, 80000)) BAD("the guest is still waiting at the end"); CHECK(started(2, n), "it is not disk %d any more", n); std::vector<uint32_t> w; for (auto& x : truth) w.push_back(x.first); std::sort(w.begin(), w.end()); for (auto l : w) rd(l);       // every sector that was ever written
  ends(c); for (auto x : other.reads) if (x != 1) BAD("sector %u of another card was read", x); errors += other.c.errors;
  std::printf("  %s disk of %u sectors, %.0f ms, %s: %llu read (%llu CD-ROM), %llu written (%zu different, all read back), %llu behind the end, longest wait %.0f us; %d resets, card out %d times, %d other cards; card: %u errors, %llu faults planted; %u pieces of the CD-ROM, on the way already %u, near %u\n", wide ? "largest" : "small", L, ms, net ? "host" : "no host",
    (unsigned long long)c_rd, (unsigned long long)c_cd, (unsigned long long)c_wr, w.size(), (unsigned long long)c_over, c_max / 1e6, resets, pulls, swaps, d->card_st[1] & 0xFFFF, (unsigned long long)s.n_flip, d->v_cd, d->v_dup, d->v_near);
}

int main(int argc, char** argv) {
  std::string w = argc > 1 ? argv[1] : "all"; uint64_t seed = argc > 2 ? strtoull(argv[2], 0, 0) : 1; double ms = argc > 3 ? atof(argv[3]) : 60; trace = argc > 4; rs ^= seed * 0xD1342543DE82EF95ULL; for (int i = 0; i < 20; i++) rnd(); d = new D; d->soc_rst = d->ui_rst = d->gmii_rst = 1; d->sd_cmd_i = 1; d->sd_dat_i = 15; d->sd_cd_n = 1; d->app_rdy = d->app_wdf_rdy = 1; d->eval(); run(1); d->init_calib_complete = 1;
  struct { const char* n; std::function<void()> f; } T[] = {{"places", t_places}, {"boot", t_boot}, {"claim", t_claim}, {"alien", t_alien}, {"fill", t_fill}, {"stall", t_stall}, {"bad", t_bad}, {"kinds", t_kinds}, {"cable", t_cable}, {"mix", [&] { t_mix(ms, false); }}, {"wide", [&] { t_mix(ms, true); }}}; bool any = false;
  for (auto& x : T) if (w == "all" || w == x.n) { any = true; test = x.n; int e = errors; x.f(); if (d->v_lost) BAD("%u times a place was taken from sectors of the disk", d->v_lost); if (d->q_len && src() == 2) BAD("the queue for the host is not empty"); std::printf("%s %s (seed %llu, %.0f ms)\n", errors == e ? "ok   " : "WRONG", x.n, (unsigned long long)seed, t / 1e9); std::fflush(stdout); }
  if (!any) { std::printf("no test %s\n", w.c_str()); return 1; } std::printf(errors ? "tb_card: FAILED (%d)\n" : "tb_card: PASS\n", errors); return errors ? 1 : 0;
}
