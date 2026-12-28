// ============================================================================
// tb_link_rev.cpp — directed tests of the link to the host (top: link_wrap, as in tb_link.cpp), each aimed at one race. Only the pins are used.
//   usage: tb_link_rev <test> [trials] [seed]
//     ack    the host's answer for all writes comes while the FPGA is sending them again: are numbers sent that the guest never wrote?
//     wake   the answer to a read is lost and another piece is looked at in the clock in which the request is to be repeated: is it repeated? (that clock is looked for, then every one around it is tried)
//     place  a written sector must keep its place until the host has it: else the guest reads what the host still has, the old one
//     late   writes without an answer while a piece is worked on: are they sent again after RETRY?
//     abort  ATA soft reset during a write that waits, then a write of the same sector with other data
//     again  the FPGA starts again (new bitstream, reset key) while the server goes on with the same disk
//     reset  the shortest reset of the PC in every clock of a request (a check, no bug known)
//     look   packets 42 and 43 (a check, no bug known)
//     disk   another disk; pieces of the one before come late (a check of the rule)
//     full   the host is away: as many writes as the queue has places are taken at once, the next one waits; when the host is back it gets all of them in order (trials = places)
//     ver    a few sectors written again and again while the queue waits: every packet, first or repeated, has what was written under its number. The host does not answer; nothing leaves the FPGA; 100 Mbit/s; the answers are lost
//     old    a piece the host read before a write, arriving after the sector's place was taken by others (a check of the rule, no bug known)
// ============================================================================
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>
#include "Vlink_wrap.h"
#include "verilated.h"
typedef std::vector<uint8_t> V; typedef std::array<uint8_t, 512> Sec; typedef std::array<uint8_t, 32> Line;
static Vlink_wrap* d; static uint64_t t = 0, rs = 88172645463325252ULL; static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static const uint64_t US = 1000000, RETRY = 25000 * 4000ULL;                    // picoseconds

// ---- memory controller, as in tb_link.cpp ----
static std::unordered_map<uint32_t, Line> dram; struct Rd { Line b; uint64_t at; }; static bool calm = false; static uint32_t w_line = ~0u; static int w_lat = 18;      // calm: always ready, 18 clocks for a read, w_lat for the line w_line
static std::deque<Rd> rq; static Line wb; static uint32_t wm; static uint64_t nui = 0;
static Line& mem(uint32_t l) { auto i = dram.find(l); if (i == dram.end()) { Line x; x.fill(0xEE); i = dram.emplace(l, x).first; } return i->second; }
static void ui_edge() {
  nui++; if (!d->ui_rst) {
    if (d->app_wdf_wren && d->app_wdf_rdy) { std::memcpy(wb.data(), &d->app_wdf_data[0], 32); wm = d->app_wdf_mask; }
    if (d->app_en && d->app_rdy) { uint32_t a = d->app_addr >> 3; if (d->app_cmd == 0) { for (int i = 0; i < 32; i++) if (!(wm >> i & 1)) mem(a)[i] = wb[i]; } else { Rd r{mem(a), nui + (calm ? (a == w_line ? w_lat : 18) : 18 + rnd() % 40)}; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); } }
  }
  d->ui_clk = 1; d->eval(); d->app_rd_data_valid = 0; if (!rq.empty() && nui >= rq.front().at) { d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b.data(), 32); rq.pop_front(); }
  d->app_rdy = calm || rnd() % 4 != 0; d->app_wdf_rdy = calm || rnd() % 4 != 0; d->eval();
}
// ---- frames ----
static uint32_t crc32(const uint8_t* b, size_t n) { uint32_t c = ~0u; for (size_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xEDB88320u : c >> 1; } return ~c; }
struct Fr { uint64_t at; V b; }; static std::deque<Fr> net; static V rxc, txc; static size_t rxp = 0; static int gap = 0; static unsigned slow = 1, nslow = 0;         // slow: a byte leaves every so many clocks (10: 100 Mbit/s, 0: none)
static void send(uint8_t type, uint8_t sub, uint16_t seq, uint32_t lba, uint32_t fl, const V& pl = {}, uint64_t delay = 0) {
  static const uint8_t H[42] = {2, 0x4B, 0x55, 0x35, 0x50, 0x86, 0xAA, 0xBB, 0xCC, 1, 2, 3, 8, 0, 0x45, 0, 0, 0, 0, 0, 0x40, 0, 64, 17, 0, 0, 192, 168, 246, 1, 10, 10, 23, 246, 0x21, 0xCA, 0x21, 0xCA, 0, 0, 0, 0};
  V b(58 + pl.size(), 0); std::memcpy(&b[0], H, 42); std::memcpy(&b[42], "KU5P", 4); b[46] = type; b[47] = sub; std::memcpy(&b[48], &seq, 2); std::memcpy(&b[50], &lba, 4); std::memcpy(&b[54], &fl, 4); if (!pl.empty()) std::memcpy(&b[58], pl.data(), pl.size());
  if (b.size() < 60) b.resize(60, 0); net.push_back({t + delay, b});
}
// ---- the host: only what the protocol says ----
struct Wr { uint16_t seq; uint32_t lba; Sec s; uint64_t at; }; struct Host { uint32_t id = 0x5A5A1234, sectors = 0xC00000; std::map<uint32_t, Sec> img; uint16_t next = 0; int tail = -1; bool ack = true, answer = true, away = false, deaf = false; std::vector<Wr> got; std::vector<std::pair<uint32_t, uint64_t>> want; uint64_t again = 0; } h;
static Sec img(uint32_t l) { auto i = h.img.find(l); if (i != h.img.end()) return i->second; Sec s; for (int k = 0; k < 512; k++) s[k] = (l * 31 + k * 7 + (l >> 8)) & 0xFF; return s; }
static V two(uint32_t l) { V p(1024); Sec a = img(l), b = img(l + 1); std::memcpy(&p[0], a.data(), 512); std::memcpy(&p[512], b.data(), 512); return p; }
static void piece(uint32_t l, bool rep, uint64_t delay = 0) { l &= ~1u; send(6, rep, 0, l, h.id << 16 | h.next, two(l), delay); }
static void ack(uint64_t delay = 0) { send(7, 0, h.next, 0, h.id << 16 | h.next, {}, delay); }
static std::vector<V> looked;
static void host_frame(const V& f) {
  if (h.away || (h.deaf && f[46] == 3)) return;                                                             // (deaf: packets with writes are lost on the way)
  uint8_t ty = f[46]; uint16_t seq; uint32_t lba, fl; std::memcpy(&seq, &f[48], 2); std::memcpy(&lba, &f[50], 4); std::memcpy(&fl, &f[54], 4); if (ty == 0x41) return; if (ty == 0x43) { looked.push_back(f); return; } if ((fl >> 16) != (h.id & 0xFFFF)) return;
  uint16_t f0 = fl; if (h.tail < 0 || (f0 != h.tail && ((int16_t)(f0 - h.next) > 0 || (int16_t)(f0 - h.tail) < 0))) h.next = f0; h.tail = f0;     // (as ku5_server.py: a new run of the server, or of the FPGA)
  if (ty == 1) { h.want.push_back({lba, t}); if (h.answer) piece(lba, true, US); }
  if (ty == 3) { Wr w{seq, lba, {}, t}; std::memcpy(w.s.data(), &f[58], 512); h.got.push_back(w); if (seq == h.next) { h.img[lba] = w.s; h.next++; } else h.again++; if (h.ack) ack(US); }
}
static void gmii_edge() {
  if (gap) { gap--; d->gmii_rx_dv = 0; }
  else if (rxc.empty() && !net.empty() && net.front().at <= t) { V& b = net.front().b; uint32_t c = crc32(b.data(), b.size()); rxc.assign(7, 0x55); rxc.push_back(0xD5); rxc.insert(rxc.end(), b.begin(), b.end()); for (int i = 0; i < 4; i++) rxc.push_back(c >> 8 * i); rxp = 0; net.pop_front(); }
  if (!rxc.empty()) { d->gmii_rx_dv = 1; d->gmii_rxd = rxc[rxp++]; if (rxp == rxc.size()) { rxc.clear(); gap = 12; } } else d->gmii_rx_dv = 0;
  d->gmii_tx_step = slow && ++nslow % slow == 0; d->eval();
  if (!d->gmii_tx_step) {} else if (d->gmii_tx_en) txc.push_back(d->gmii_txd); else if (!txc.empty()) { V b(txc.begin() + 8, txc.end() - 4); txc.clear(); host_frame(b); }
  d->gmii_clk = 1; d->eval();
}
// ---- the guest ----
static uint32_t buf[128]; static bool done = false; static uint16_t guest_n = 0, num0 = 0;                 // writes made; number of the first one
static void soc_edge() { d->soc_clk = 1; d->eval(); if (d->blk_buf_we) buf[d->blk_buf_waddr & 127] = d->blk_buf_wdata; if (d->blk_done) { done = true; d->blk_rd_req = d->blk_wr_req = 0; } d->blk_buf_rdata = buf[d->blk_buf_raddr & 127]; d->eval(); }
static uint64_t nu = 2000, ns = 3050, ng = 4000, ng_half = 4001;
static void step() {
  if (nu <= ns && nu <= ng) { t = nu; nu += 2000; if (!d->ui_clk) ui_edge(); else { d->ui_clk = 0; d->eval(); } } else if (ns <= ng) { t = ns; ns += 3050; if (!d->soc_clk) soc_edge(); else { d->soc_clk = 0; d->eval(); } }
  else { t = ng; ng += ng_half; if (!d->gmii_clk) gmii_edge(); else { d->gmii_clk = 0; d->eval(); } }          // (a little slower: every phase to the memory's clock)
}
static void run(uint64_t ps) { uint64_t e = t + ps; while (t < e) step(); }
static bool until(std::function<bool()> f, uint64_t ps) { uint64_t e = t + ps; while (t < e) { if (f()) return true; step(); } return f(); }
static Sec pattern(uint32_t n) { Sec s; for (int i = 0; i < 512; i++) s[i] = (n * 0x9E3779B1u >> (i % 4 * 8)) + i / 4; return s; }
static void rd(uint32_t l) { done = false; std::memset(buf, 0xDD, 512); d->blk_lba = l; d->blk_rd_req = 1; }
static void wr(uint32_t l, const Sec& s) { done = false; std::memcpy(buf, s.data(), 512); d->blk_lba = l; d->blk_wr_req = 1; }
static bool finish(uint64_t ps) { return until([] { return done; }, ps); }
static bool wr_now(uint32_t l, const Sec& s) { wr(l, s); bool r = finish(40 * RETRY); guest_n++; run(50000); return r; }
static Sec rd_now(uint32_t l) { rd(l); Sec s; s.fill(0); if (finish(40 * RETRY)) std::memcpy(s.data(), buf, 512); run(50000); return s; }
static void start() {
  d->soc_rst = d->ui_rst = d->gmii_rst = 1; d->gmii_rx_valid = d->gmii_tx_step = 1; d->app_rdy = d->app_wdf_rdy = 1; d->eval(); run(US); d->ui_rst = d->gmii_rst = 0; run(US); d->init_calib_complete = 1; run(US); d->soc_rst = 0;
  send(5, 0, 0, h.sectors, h.id); run(1500 * US); if (d->disk_sectors != h.sectors) std::printf("the disk is not there\n");
}

// The host is late by about RETRY (it was busy with something else) and then answers for all writes at once.
static int t_ack(int trials) {
  uint32_t lba = 0x1000; int hits = 0;
  h.ack = false; wr_now(lba++, pattern(1)); until([] { return h.got.size() >= 2; }, 4 * RETRY); num0 = h.got[0].seq; uint64_t period = h.got[1].at - h.got[0].at; h.got.clear(); ack(); run(20 * US);
  std::printf("ack: sent again after %.2f us\n", period / 1e6);
  for (int k = 0; k < trials; k++) {
    int n = 2 + k % 5; h.ack = false; h.got.clear(); uint64_t t0 = 0; for (int i = 0; i < n; i++) { wr_now(lba, pattern(lba)); lba++; } until([&] { return (int)h.got.size() >= n; }, 100 * US); t0 = h.got[0].at;
    uint64_t at = t0 + period - 6 * US + rnd() % 4000 * 1000; run(at > t ? at - t : 0); ack(); run(60 * US);
    int bogus = 0; for (auto& w : h.got) if ((int16_t)(w.seq - num0 - guest_n) >= 0) { if (!bogus++) std::printf("  trial %d: the guest has made %u writes, the host gets write number %u: sector %x\n", k, guest_n, (uint16_t)(w.seq - num0), w.lba); }
    h.ack = true; if (!bogus) { until([] { return d->q_tail == d->q_head; }, 10 * RETRY); continue; }
    hits++; std::printf("  %d numbers without a write; the host waits for number %u now, the guest's next one is %u\n", bogus, (uint16_t)(h.next - num0), guest_n);
    // the guest goes on: these writes have the numbers the host believes to have
    uint32_t a = lba; int m = 70; for (int i = 0; i < m; i++) { wr_now(lba, pattern(lba)); lba++; } bool ok = until([] { return d->q_tail == d->q_head; }, 20 * RETRY); int lost = 0; for (uint32_t l = a; l < lba; l++) if (img(l) != pattern(l)) lost++;
    std::printf("  then %d writes: the FPGA has %s; %d of them are not in the host's image\n", m, ok ? "all of them confirmed" : "some never confirmed", lost);
    if (h.img.count(0)) { Sec z = h.img[0]; h.img.erase(0); std::printf("  sector 0 of the host's image (partition table) %s\n", z == img(0) ? "was written again with its own contents" : "was overwritten with something that was never on the disk"); } if (hits >= 2) break;
  }
  std::printf(hits ? "ack: BUG\n" : "ack: ok\n"); return hits;
}

// The patience for a wanted sector ends (t_rd = RETRY) in just the clock in which the request is judged again because another piece has come (S_DO). The memory answers without chance here, all clocks keep their phase, and
// the row of the table that this judging needs (line w_line of the memory) comes after w_lat clocks: that moves the judging clock by clock. First the latency is looked for with which it comes just behind the end of the
// patience (the second request is later then), after that every one around it, with the request in both clocks of the memory that a byte of the network lasts.
static uint64_t ask_twice(uint32_t x, uint32_t y, int lat, int phase, uint64_t at) {      // the time between the two requests; 0: there is no second one
  w_line = 0x780000 | (x >> 7 & 0xFFF); w_lat = 18; h.answer = false; h.want.clear(); do step(); while (t % 6100 != 3050 || t % 8000 != phase * 4000u + 1950);        // (a rising edge of the PC's clock)
  rd(x); if (!until([] { return h.want.size() >= 1; }, 20 * US)) return 1; uint64_t t0 = h.want[0].second; w_lat = lat;
  if (y) { run(t0 + at - t); piece(y, false); } bool ok = until([] { return h.want.size() >= 2; }, 4 * RETRY); uint64_t p = ok ? h.want[1].second - t0 : 0; w_lat = 18; h.answer = true; piece(x, true); finish(4 * RETRY); run(5 * US); return p;
}
static int t_wake(int) {
  int hits = 0, n = 0, lo = 18, hi = 1500; uint32_t x = 0x20000, y = 0x60000; calm = true; ng_half = 4000; ng = (t / 8000 + 2) * 8000 + (d->gmii_clk ? 4000 : 0); run(10 * US);
  uint64_t p0 = ask_twice(x, 0, 18, 0, 0), at = p0 - 8752000 - 2000000; std::printf("wake: asked again after %.3f us\n", p0 / 1e6);        // (a piece needs 8.75 us on the wire)
  auto one = [&](int lat, int ph) { x += 2; y += 0x80; n++; uint64_t p = ask_twice(x, y, lat, ph, at); if (!p && hits++ < 3) std::printf("  sector %x wanted once, its answer was lost; the row for another look came after %d clocks: no request again in %.0f us, the PC hangs\n", x, lat, 4 * RETRY / 1e6); return p; };
  while (hi - lo > 1) { int m = (lo + hi) / 2; uint64_t p = one(m, 0); if (!p) break; (p > p0 + 40000 ? hi : lo) = m; }
  int c = hi; if (!hits) for (int l = c - 40; l <= c + 4 && hits < 2; l++) for (int ph = 0; ph < 2; ph++) one(l, ph);
  bool found = lo > 18 && hi < 1500; if (!found && !hits) std::printf("wake: the moment is not in the range that is tried\n");
  calm = false; ng_half = 4001; w_line = ~0u; std::printf("wake: %d requests, the row around %d clocks late\n", n, c); std::printf(hits || !found ? "wake: BUG\n" : "wake: ok\n"); return hits || !found;
}

// A sector (a) is written, its packet is lost; the same place is wanted for another one (b), then for its neighbour (a + 2) again; the host confirms the write before all these and is asked for a: it has the old one.
// The place has to stay a's until the host has a. (When it is lost, the number that keeps old pieces out is ahead of the queue, and the next confirmation puts it back.)
static int t_place() {
  const uint32_t part = 7u << 19; int bad = 0, early = 0;
  for (int k = 0; k < 8; k++) {
    uint32_t a = 0x8000 + 0x200 * k, b = a + part, z = 0x9A00 + k; Sec n = pattern(7000 + k), m = pattern(7100 + k), q = pattern(7200 + k); until([] { return d->q_tail == d->q_head; }, 10 * RETRY);
    h.ack = false; h.got.clear(); wr_now(z, pattern(7300 + k)); until([] { return h.got.size() >= 1; }, 40 * US); h.deaf = true; wr_now(a, n); wr(b, m); guest_n++; bool e = finish(30 * US); early += e; if (e) { run(50000); wr_now(a + 2, q); }
    ack(); run(5 * US); if (!e) { h.deaf = false; h.ack = true; if (!finish(10 * RETRY)) { std::printf("  %d: the write that waits for the place never ends\n", k); return 1; } run(50000); wr_now(a + 2, q); }
    Sec s = rd_now(a); if (s != n) { bad++; std::printf("  sector %x: written, not yet with the host, its place taken by %x: the guest reads %s data\n", a, b, s == img(a) ? "OLD" : "wrong"); }
    h.deaf = false; h.ack = true; if (!until([] { return d->q_tail == d->q_head; }, 20 * RETRY)) { bad++; std::printf("  %d: not all confirmed\n", k); } if (img(a) != n || img(b) != m || img(a + 2) != q) { bad++; std::printf("  %d: the image of the host is wrong\n", k); }
  }
  std::printf("place: %d of 8 places were taken before the host had what was in them, %d errors\n", early, bad); std::printf(bad ? "place: BUG\n" : "place: ok\n"); return bad;
}

static int t_late(int trials) {
  uint32_t lba = 0x3000; int hits = 0; double worst = 0;
  for (int k = 0; k < trials; k++) {
    h.ack = false; h.got.clear(); wr_now(lba, pattern(lba)); lba++; until([] { return h.got.size() >= 1; }, 20 * US); uint64_t t0 = h.got[0].at; uint64_t at = t0 + RETRY - 13 * US - rnd() % 1000 * 1000; run(at > t ? at - t : 0); for (int i = 0; i < 3; i++) piece(0x40000 + 8 * k + 2 * i, false);
    until([] { return h.got.size() >= 2; }, 10 * RETRY); double u = (h.got.back().at - t0) / 1e6; if (u > worst) worst = u; if (u > 1.2 * RETRY / 1e6) hits++; h.ack = true; ack(); until([] { return d->q_tail == d->q_head; }, 10 * RETRY); run(5 * US);
  }
  std::printf("late: RETRY is %.0f us; %d of %d writes were sent again much later, the worst after %.0f us\n", RETRY / 1e6, hits, trials, worst); std::printf(hits ? "late: BUG\n" : "late: ok\n"); return hits;
}

static int t_abort() {
  // a write of a sector whose place belongs to others waits until the host has everything; the driver gives up, resets the controller and writes the same sector again, with newer data
  const uint32_t part = 7u << 19, a = 0x5000, b = a + part; Sec o = pattern(1), n = pattern(2); h.ack = false; wr_now(a, pattern(3)); wr(b, o); run(30 * US); d->blk_wr_req = 0; run(20 * US); wr(b, n); run(20 * US); h.ack = true; ack(); bool f = finish(4 * RETRY); guest_n += 2; run(50 * US);
  Sec s = rd_now(b); bool bug = s != n; std::printf("abort: the second write was %s, the sector holds the %s data\n", f ? "confirmed" : "not confirmed", s == n ? "new" : s == o ? "OLD" : "wrong");
  // a read is given up while its words are copied; the next command wants the same sector
  uint32_t l = 0x6000; rd_now(l); rd(l); until([] { return d->blk_buf_we; }, 20 * US); run(400000); d->blk_rd_req = 0; run(30000); rd(l); bool g = finish(20 * US); std::memcpy(s.data(), buf, 512); int k = 0; Sec e = img(l); while (k < 512 && s[k] == e[k]) k++;
  if (g && s != e) { bug = true; std::printf("abort: read given up during the copy, same sector again: confirmed with a wrong byte at %d (%02x)\n", k, s[k]); } std::printf(bug ? "abort: BUG\n" : "abort: ok\n"); return bug;
}

static int t_again() {
  const uint32_t a = 0x9000; int n = 3; for (int i = 0; i < n; i++) wr_now(a + i, pattern(i)); until([] { return d->q_tail == d->q_head; }, 4 * RETRY); run(50 * US);
  std::printf("again: %d writes, all confirmed; now the FPGA starts again\n", n); d->soc_rst = d->ui_rst = d->gmii_rst = 1; d->init_calib_complete = 0; rq.clear(); run(5 * US); net.clear(); rxc.clear(); d->ui_rst = d->gmii_rst = 0; run(US); d->init_calib_complete = 1; run(US); d->soc_rst = 0;
  send(5, 0, 0, h.sectors, h.id); run(1500 * US); for (int i = 0; i < n; i++) wr_now(a + 16 + i, pattern(50 + i)); bool ok = until([] { return d->q_tail == d->q_head; }, 4 * RETRY); int lost = 0; for (int i = 0; i < n; i++) lost += img(a + 16 + i) != pattern(50 + i);
  std::printf("again: %d new writes, %s; %d of them are not in the host's image\n", n, ok ? "all confirmed" : "not confirmed", lost); std::printf(lost ? "again: BUG\n" : "again: ok\n"); return lost;
}

static int t_reset() {       // the PC is reset for the shortest time (128 clocks) in every clock of a request, then asks for another sector after a moment
  int bad = 0, n = 0; std::map<uint32_t, Sec> w; uint32_t x = 0x10000;
  for (int gap = 0; gap < 3; gap++) for (int k = 0; k < 420; k++) {
    bool wrt = k & 1; uint32_t a = x + 2 * (rnd() % 40), b = x + 2 * (rnd() % 40) + 1; if (rnd() % 8 == 0) x += 0x100; Sec na = pattern(rnd()), oa = w.count(a) ? w[a] : img(a);
    if (wrt) wr(a, na); else rd(a); run(k * 6100); bool was = done; d->soc_rst = 1; d->blk_rd_req = d->blk_wr_req = 0; run(128 * 6100); d->soc_rst = 0; run(gap * 300000 + 20000); n++;
    Sec sb = rd_now(b); if (sb != (w.count(b) ? w[b] : img(b))) { if (bad++ < 5) std::printf("  gap %d clock %d %s: sector %x wrong after the reset\n", gap, k, wrt ? "write" : "read", b); }
    Sec sa = rd_now(a); if (wrt ? (was ? sa != na : sa != na && sa != oa) : sa != oa) { if (bad++ < 5) std::printf("  gap %d clock %d %s: sector %x itself is wrong\n", gap, k, wrt ? "write" : "read", a); } if (wrt) w[a] = sa;
  }
  until([] { return d->q_tail == d->q_head; }, 10 * RETRY); for (auto& q : w) if (img(q.first) != q.second) bad++; std::printf("reset: %d resets, %d errors\n", n, bad); return bad;
}

static int t_look() {
  int bad = 0; for (int k = 0; k < 30; k++) { uint32_t l = 0xA000 + 3 * k, line = (l / (1u << 19) % 7 + 1) << 23 | (l & 0x7FFFF) << 4; Sec n = pattern(900 + k); wr_now(l, n); looked.clear(); send(0x42, 0, 700 + k, line, 0); until([] { return looked.size() >= 1; }, 50 * US); uint16_t q = 0; if (!looked.empty()) std::memcpy(&q, &looked[0][48], 2);
    if (looked.empty() || looked[0].size() != 570 || q != 700 + k || std::memcmp(&looked[0][58], n.data(), 512)) bad++; }
  std::printf(bad ? "look: BUG (%d of 30)\n" : "look: ok\n", bad); return bad;
}

static int t_old() {
  const uint32_t part = 7u << 19, a = 0x7000, b = a + part; int bad = 0;
  for (int k = 0; k < 40; k++) { uint32_t l = a + 2 * k; Sec n = pattern(100 + k); V stale = two(l); uint32_t fl = h.id << 16 | h.next; wr_now(l, n); until([] { return d->q_tail == d->q_head; }, 4 * RETRY); rd_now(b + 2 * k); send(6, 1, 0, l, fl, stale); run(20 * US); if (rd_now(l) != n) bad++; }
  std::printf("old: %d of 40 sectors with old data, %u pieces refused\n", bad, d->n_drop); std::printf(bad ? "old: BUG\n" : "old: ok\n"); return bad;
}

static int t_disk() {        // another disk: pieces of the one before that come late must not be taken, whatever number of writes they carry
  const uint32_t a = 0xB000; int bad = 0; for (int i = 0; i < 5; i++) wr_now(0x9F00 + i, pattern(i)); until([] { return d->q_tail == d->q_head; }, 4 * RETRY); uint32_t before = h.id << 16; uint16_t n = h.next; std::vector<V> stale; for (int k = 0; k < 64; k++) stale.push_back(two(a + 2 * k));
  h.id = 0x5A5A4321; h.img.clear(); h.tail = -1; for (int k = 0; k < 128; k++) h.img[a + k] = pattern(5000 + k); send(5, 0, 0, h.sectors, h.id); run(1500 * US);
  for (int k = 0; k < 64; k++) { uint32_t l = a + 2 * k; send(6, k & 1, 0, l, before | (uint16_t)(n + 0x2000 * (k >> 1 & 7)), stale[k]); run(20 * US); if (rd_now(l) != img(l) || rd_now(l + 1) != img(l + 1)) bad++; }
  std::printf("disk: %d of 64 pairs of sectors with the data of the disk before\n", bad); std::printf(bad ? "disk: BUG\n" : "disk: ok\n"); return bad;
}

static const int T_WRITE = 1070000, T_READ = 1330000;      // ps
static int t_ver(int trials) {
  std::map<uint16_t, std::pair<uint32_t, Sec>> w; uint16_t no = d->q_head; int bad = 0, stuck = 0; const uint32_t a = 0xE000; std::map<uint32_t, Sec> last; h.got.clear();
  for (int k = 0; k < trials; k++) {
    int how = k % 4, m = 3 + rnd() % 6; h.ack = how != 0; slow = how == 1 ? 0 : how == 2 ? 10 : 1; h.away = false;
    for (int i = 0; i < m; i++) { uint32_t l = a + rnd() % 3; Sec s = pattern(rnd()); w[no++] = {l, s}; last[l] = s; wr_now(l, s); if (how == 0 || how == 3) run(rnd() % 12 * US); if (how == 3) h.ack = rnd() % 3 == 0; }
    if (how == 0) until([&] { return h.got.size() && h.got.back().seq == (uint16_t)(no - 1) && d->q_tail != d->q_head && h.again > 0; }, 3 * RETRY);
    if (how == 1) run(rnd() % 40 * US); if (how != 2) slow = 1; h.ack = true; if (how == 0) ack(); if (!until([] { return d->q_tail == d->q_head; }, 60 * RETRY)) stuck++; slow = 1; run(20 * US);
    for (auto& x : last) if (rd_now(x.first) != x.second || img(x.first) != x.second) { if (bad++ < 5) std::printf("  trial %d: sector %x is not what was written last\n", k, x.first); }
  }
  uint64_t rep = 0; std::map<uint16_t, int> seen; for (auto& g : h.got) { rep += seen[g.seq]++ > 0; auto i = w.find(g.seq); if (i == w.end() || i->second.first != g.lba || i->second.second != g.s) { if (bad++ < 5) std::printf("  number %u (sector %x): packet %d of this number has contents the guest did not write under it\n", g.seq, g.lba, seen[g.seq]); } }
  std::printf("ver: %zu writes of 3 sectors, %zu packets, %llu of them repeats; %d wrong, %d trials not finished\n", w.size(), h.got.size(), (unsigned long long)rep, bad, stuck); bad += stuck; std::printf(bad ? "ver: BUG\n" : "ver: ok\n"); return bad;
}

static int t_full(int n) {
  const uint32_t a = 0xC000; int bad = 0, slow = 0; h.away = true;
  for (int i = 0; i < n; i++) { uint64_t t0 = t; if (!wr_now(a + i, pattern(i))) { std::printf("full: write %d of %d is not taken\n", i, n); bad++; break; } if (t - t0 > 60 * US) slow++; }
  wr(a + n, pattern(n)); if (finish(3 * RETRY)) { std::printf("full: a write more than the queue has places is taken\n"); bad++; }
  h.away = false; if (!finish(20 * RETRY)) { std::printf("full: the last write never ends\n"); bad++; } guest_n++; if (!until([] { return d->q_tail == d->q_head; }, 40 * RETRY + n * 10 * US)) { std::printf("full: not all confirmed\n"); bad++; }      // (a sector takes 4.7 us on the wire)
  int wrong = 0; for (int i = 0; i <= n; i++) if (img(a + i) != pattern(i)) wrong++; for (int i = 0; i <= n; i += 1 + n / 200) if (rd_now(a + i) != pattern(i)) wrong++;
  std::printf("full: %d writes without a host, %d of them slow, %d sectors wrong afterwards\n", n, slow, wrong); bad += wrong + slow; std::printf(bad ? "full: BUG\n" : "full: ok\n"); return bad;
}

// how long the guest waits for a sector that is here, with the copy through the 32-bit window: the limits are a tenth above what it was on December 28th, 2026 (967 and 1,207 ns)
static int t_time() {
  uint64_t w = 0, r = 0, x; const uint32_t a = 0xA000; for (int i = 0; i < 16; i++) wr_now(a + i, pattern(i)); run(200 * US);
  for (int i = 0; i < 64; i++) { x = t; wr(a + i % 16, pattern(i)); finish(RETRY); w += t - x; guest_n++; run(2 * US + rnd() % 8 * 1000); x = t; rd(a + (i + 5) % 16); finish(RETRY); r += t - x; run(2 * US + rnd() % 8 * 1000); }
  int bad = w / 64 > T_WRITE || r / 64 > T_READ; std::printf("time: a write %llu ns (at most %d), a read %llu ns (at most %d)\n", (unsigned long long)(w / 64000), T_WRITE / 1000, (unsigned long long)(r / 64000), T_READ / 1000); std::printf(bad ? "time: BUG\n" : "time: ok\n"); return bad;
}

int main(int argc, char** argv) {
  std::string w = argc > 1 ? argv[1] : ""; int n = argc > 2 ? atoi(argv[2]) : 400; if (argc > 3) rs ^= strtoull(argv[3], 0, 0) * 0xD1342543DE82EF95ULL; d = new Vlink_wrap; start();
  int r = w == "ack" ? t_ack(n) : w == "wake" ? t_wake(n) : w == "late" ? t_late(n > 60 ? 60 : n) : w == "abort" ? t_abort() : w == "reset" ? t_reset() : w == "look" ? t_look() : w == "again" ? t_again() : w == "old" ? t_old() : w == "disk" ? t_disk() : w == "ver" ? t_ver(n) : w == "full" ? t_full(n) : w == "time" ? t_time() : w == "place" ? t_place() : (std::printf("ack | wake | late | abort | again | reset | look | old | disk | place | ver | full | time\n"), 2); return r ? 1 : 0;
}
