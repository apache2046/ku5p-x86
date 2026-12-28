// ============================================================================
// tb_link.cpp — the link to the host (ku5_link: network, disk store, sector port, input packets, console, state) with the DDR4 bridge, a model of the
// memory controller and a host that behaves badly.
//   usage: tb_link [seed] [milliseconds] [loss in 1/1000 per packet] [calm: no resets, no restarts, one disk; the console is compared, too]
// Guest: runs of sectors read and written, many of them in places that belong to several parts of the disk; every sector read is compared with what was
// written last (or with the image). Host: answers late, sends more than was asked for, loses, repeats, damages and overtakes packets in both
// directions, is restarted with the same disk, and brings another disk. The PC is reset in the middle of everything. At the end the host's image has
// to be what the guest has written, sector by sector. Every sector that goes out, the first time or again, has to be what the guest had written under this
// number, also when it has written the sector again since.
// ============================================================================
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <unordered_map>
#include <vector>
#include "Vlink_wrap.h"
#include "verilated.h"

typedef Vlink_wrap D; static D* d;
static uint64_t rs = 0x9E3779B97F4A7C15ULL;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static bool one_in(uint32_t n) { return n && rnd() % n == 0; }
static uint64_t t = 0, t_end;                                                   // picoseconds
static int errors = 0;
#define BAD(...) do { std::printf("ERROR @%.3f us: ", t / 1e6); std::printf(__VA_ARGS__); std::printf("\n"); if (++errors > 15) std::exit(1); } while (0)
typedef std::array<uint8_t, 512> Sec; typedef std::vector<uint8_t> V;
static int loss = 20;                                                           // in 1/1000

// ---- which write has which number: q_head moves when one is in the queue ----
typedef std::pair<uint32_t, Sec> Wr; static std::unordered_map<uint16_t, Wr> w_log; static Wr w_cur; static uint16_t w_head = 0; static bool w_new = true; static uint64_t c_chk = 0, c_rew = 0;      // (w_new: the next change is another disk's first number)
static void number() { if (d->q_head == w_head) return; if (!w_new && (uint16_t)(d->q_head - w_head) == 1) w_log[w_head] = w_cur; else w_log.clear(); w_new = false; w_head = d->q_head; }

// ---- memory controller ----
typedef std::array<uint8_t, 32> Line;
static std::unordered_map<uint32_t, Line> dram;
static Line& mem(uint32_t l) { auto i = dram.find(l); if (i == dram.end()) { Line x; uint32_t h = l * 2654435761u; for (auto& b : x) { h = h * 1664525 + 1013904223; b = h >> 24; } i = dram.emplace(l, x).first; } return i->second; }
struct Rd { Line b; uint64_t at; }; static std::deque<Rd> rq; static bool wd_v = false; static Line wd_b; static uint32_t wd_m; static uint64_t now_ui = 0; static int stall = 4;
static void ui_sample() {
  number(); now_ui++; bool en = d->app_en && d->app_rdy, wd = d->app_wdf_wren && d->app_wdf_rdy;
  if (wd) { if (wd_v) BAD("second write data without a command"); wd_v = true; wd_m = d->app_wdf_mask; std::memcpy(wd_b.data(), &d->app_wdf_data[0], 32); }
  if (en) {
    uint32_t a = d->app_addr; if (a & 7) BAD("address %x", a); a >>= 3; if (a >= (1u << 26)) BAD("line %x beyond 2 GB", a);
    if (d->app_cmd == 0) { if (!wd_v) BAD("write command without data"); Line& m = mem(a); for (int i = 0; i < 32; i++) if (!(wd_m >> i & 1)) m[i] = wd_b[i]; wd_v = false; }
    else { Rd r; r.b = mem(a); r.at = now_ui + 18 + rnd() % 40; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); }
  }
}
static void ui_drive() {
  d->app_rd_data_valid = 0; if (!rq.empty() && now_ui >= rq.front().at) { d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b.data(), 32); rq.pop_front(); }
  d->app_rdy = !one_in(stall); d->app_wdf_rdy = !one_in(stall);
}

// ---- frames ----
static uint32_t crc32(const uint8_t* b, size_t n) { uint32_t c = ~0u; for (size_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xEDB88320u : c >> 1; } return ~c; }
static uint16_t ipsum(const uint8_t* h) { uint32_t s = 0; for (int i = 0; i < 20; i += 2) s += h[i] << 8 | h[i + 1]; while (s >> 16) s = (s & 0xFFFF) + (s >> 16); return ~s; }
static const uint8_t HM[6] = {0xAA, 0xBB, 0xCC, 1, 2, 3}, FM[6] = {2, 0x4B, 0x55, 0x35, 0x50, 0x86}, HI[4] = {192, 168, 246, 1}, FI[4] = {10, 10, 23, 246};
static V ku5(uint8_t type, uint8_t sub, uint16_t seq, uint32_t lba, uint32_t fl, const V& pl = {}) {
  V b(58 + pl.size(), 0); std::memcpy(&b[0], FM, 6); std::memcpy(&b[6], HM, 6); b[12] = 8; uint16_t ul = 24 + pl.size(), il = ul + 20; b[14] = 0x45; b[16] = il >> 8; b[17] = il; b[20] = 0x40; b[22] = 64; b[23] = 17;
  std::memcpy(&b[26], HI, 4); std::memcpy(&b[30], FI, 4); uint16_t c = ipsum(&b[14]); b[24] = c >> 8; b[25] = c; b[34] = b[36] = 0x21; b[35] = b[37] = 0xCA; b[38] = ul >> 8; b[39] = ul;
  std::memcpy(&b[42], "KU5P", 4); b[46] = type; b[47] = sub; std::memcpy(&b[48], &seq, 2); std::memcpy(&b[50], &lba, 4); std::memcpy(&b[54], &fl, 4); if (!pl.empty()) std::memcpy(&b[58], pl.data(), pl.size()); return b;
}
struct Fr { uint64_t at; V b; bool bad; }; struct Net { std::deque<Fr> q; };     // time of arrival, frame without preamble and CRC, damaged on the way
static Net to_fpga; static V rx_cur; static size_t rx_pos = 0; static int rx_gap = 0; static V tx_cur; static bool tx_was = false; static uint64_t c_lost = 0, c_dup = 0, c_ooo = 0, c_bad = 0;
static void send_raw(V b, uint64_t delay) {
  bool bad = false; if ((int)(rnd() % 1000) < loss) { c_lost++; if (one_in(2)) return; c_bad++; bad = true; b[14 + rnd() % (b.size() - 14)] ^= 1 << rnd() % 8; }
  auto& q = to_fpga.q; q.push_back({t + delay, b, bad}); if (q.size() > 1 && (int)(rnd() % 1000) < loss) { std::swap(q.back().b, q[q.size() - 2].b); std::swap(q.back().bad, q[q.size() - 2].bad); c_ooo++; }
  if ((int)(rnd() % 1000) < loss) { q.push_back(q.back()); c_dup++; }
}

// ---- host ----
static Sec image_sector(uint32_t id, uint32_t lba) { Sec s; uint64_t h = (uint64_t)id * 0x9E3779B97F4A7C15ULL ^ (lba * 0xD6E8FEB86659FD93ULL); for (int i = 0; i < 512; i++) { if (i % 8 == 0) { h ^= h >> 31; h *= 0xBF58476D1CE4E5B9ULL; } s[i] = h >> 8 * (i % 8); } return s; }
struct Host {
  uint32_t id = 0; bool up = true; std::map<uint32_t, Sec> cow; bool known = false; uint16_t next = 0; uint64_t ack_at = 0, info_at = 0; uint32_t sectors = 0;
  // the numbers of a packet do not go on from those before (as in ku5_server.py, whose()): the FPGA is asked, by a look into its memory with a number of its own. To believe the packet would be wrong: a new host may get a write
  // again whose answer from the host before is still on its way, and what was written after it is in the image already
  uint16_t tail = 0, run = 0xC000; bool asking = false, low = false; uint64_t ask_at = 0; int64_t held = -1;
  bool strange(uint16_t f) { if (known && (int16_t)(f - next) <= 0 && (int16_t)(f - tail) >= 0) { tail = f; return false; } if (!asking) { asking = true; run++; ask_at = 0; low = known; } return true; }
  void down() { up = known = asking = false; ack_at = 0; held = -1; }
  Sec get(uint32_t l) { auto i = cow.find(l); return i != cow.end() ? i->second : image_sector(id, l); }
} h;
static uint64_t c_want = 0, c_write = 0, c_piece = 0, c_state = 0, c_resent = 0; static uint16_t in_seq = 1000; static bool in_out = false; static uint64_t in_at = 0; static V in_pl; struct In { V p; bool sure; }; static std::deque<In> in_sent; static bool in_synced = false; static uint64_t in_from = 0;
static std::string con_got, con_sent; static uint16_t st_seq = 0; static V st_last;
static void piece(uint32_t lba, bool rep, uint64_t delay) {
  lba &= ~1u; if (lba + 1 >= h.sectors) return; V p(1024); Sec a = h.get(lba), b = h.get(lba + 1); std::memcpy(&p[0], a.data(), 512); std::memcpy(&p[512], b.data(), 512);
  send_raw(ku5(6, rep, rnd(), lba, h.id << 16 | h.next, p), delay); c_piece++;
}
static uint32_t want_last = 0;
static void answer(uint32_t lba, uint64_t dl) { piece(lba, true, dl); int n = one_in(3) ? 0 : rnd() % 12; for (int i = 1; i <= n; i++) piece(lba + 2 * i, true, dl); }
static void host_frame(const V& f) {
  if (f.size() < 60) BAD("frame of %zu bytes", f.size());
  if (std::memcmp(&f[0], HM, 6) || std::memcmp(&f[6], FM, 6)) { BAD("Ethernet addresses"); return; }
  if (f[12] == 8 && f[13] == 6) { if (f[21] != 2 || std::memcmp(&f[22], FM, 6) || std::memcmp(&f[28], FI, 4) || std::memcmp(&f[32], HM, 6) || std::memcmp(&f[38], HI, 4)) BAD("ARP answer"); return; }
  if (f[13] != 0 || ipsum(&f[14]) || f[23] != 17 || std::memcmp(&f[26], FI, 4) || std::memcmp(&f[30], HI, 4) || std::memcmp(&f[42], "KU5P", 4)) { BAD("IP header"); return; }
  uint16_t il = f[16] << 8 | f[17], ul = f[38] << 8 | f[39]; if (il != ul + 20 || (size_t)il + 14 > f.size()) BAD("lengths %d %d %zu", il, ul, f.size());
  uint8_t type = f[46], sub = f[47]; uint16_t seq; uint32_t lba, fl; std::memcpy(&seq, &f[48], 2); std::memcpy(&lba, &f[50], 4); std::memcpy(&fl, &f[54], 4);
  if (type == 3 && (fl >> 16) == (h.id & 0xFFFF)) {
    auto i = w_log.find(seq); c_chk++; if (i == w_log.end()) BAD("write number %d goes out, and the guest never made it", seq); else if (i->second.first != lba || std::memcmp(&f[58], i->second.second.data(), 512)) BAD("write number %d goes out with contents the guest did not write under it (sector %x, %x)", seq, lba, i->second.first);
  }
  if (!h.up) return; if ((int)(rnd() % 1000) < loss) { c_lost++; return; }       // (lost on the way to the host)
  uint64_t dl = one_in(20) ? 60000000 + rnd() % 60000000 : 1000000 + rnd() % 8000000;                                                                    // 1 .. 9 us, sometimes 60 .. 120 (behind it everything waits: the queue keeps its order)
  if (type == 1) {                                                              // sector wanted
    c_want++; if (sub != 2) BAD("version %d", sub); if (il != 44) BAD("request of %d bytes", il); if ((fl >> 16) != (h.id & 0xFFFF)) return; want_last = lba; if (h.strange(fl)) { h.held = lba; return; }
    if (one_in(12)) for (int i = rnd() % 4; i >= 0; i--) piece(rnd() % h.sectors, false, dl);                                                              // something else first
    answer(lba, dl);
  } else if (type == 3) {                                                       // sector written
    if (ul != 24 + 512) BAD("write of %d bytes", ul); if ((fl >> 16) != (h.id & 0xFFFF)) return; c_write++;
    if (h.strange(fl)) return;                                                 // (it comes again)
    if (seq == h.next) { Sec s; std::memcpy(s.data(), &f[58], 512); h.cow[lba] = s; h.next++; } else c_resent++;
    if (!h.ack_at) h.ack_at = t + (one_in(8) ? 70000000 + rnd() % 200000000 : dl / 4);                                                                     // (RETRY is 100 us here)
  } else if (type == 0x43) {                                                    // the first write the FPGA still has
    if (ul != 24 + 512) BAD("look of %d bytes", ul); if ((fl >> 16) != (h.id & 0xFFFF) || !h.asking || seq != h.run) return;
    uint16_t n = fl; h.asking = false; if (!h.low || (int16_t)(n - h.tail) < 0 || (int16_t)(n - h.next) > 0) { h.next = h.tail = n; h.known = true; if (h.held >= 0) answer(h.held, dl); } h.held = -1;
  } else if (type == 0x20) { if (ul != 24 + sub) BAD("console length"); con_got.append((const char*)&f[58], sub); }
  else if (type == 0x41) {
    if (ul != 24 + 64) BAD("state of %d bytes", ul); c_state++; st_seq = seq; st_last.assign(f.begin() + 58, f.begin() + 122);
    if (!in_synced) { if (t >= in_from) { in_synced = true; in_seq = seq + 1; } }              // (not from a report made before the last packet of the host before was taken: it may have waited behind many sectors)
    else if (in_out && seq == in_seq) { in_out = false; in_seq++; }
    uint32_t id; std::memcpy(&id, &st_last[8], 4); if (id != 0 && id != h.id && id != h.id - 1) BAD("state: disk %x", id);
    for (int i = 0; i < 28; i++) if (st_last[36 + i] != (uint8_t)(0x5A + 7 * i)) { BAD("state: byte %d of the PC is %02x", i, st_last[36 + i]); break; }
  } else BAD("packet of type %02x", type);
}
static uint64_t next_pre = 0;
static void host_tick() {
  if (!h.up) return;
  if (h.asking && t >= h.ask_at) { h.ask_at = t + 40000000; send_raw(ku5(0x42, 0, h.run, 0, 0), 0); }
  if (h.ack_at && !h.known) h.ack_at = 0;
  if (h.ack_at && t >= h.ack_at) { h.ack_at = 0; send_raw(ku5(7, 0, h.next, 0, h.id << 16 | h.next), 0); }
  if (t >= h.info_at) { h.info_at = t + 200000000; send_raw(ku5(5, 0, 0, h.sectors, h.id), 0); if (one_in(2)) send_raw(ku5(0x40, 0, 0, 0, 0), 0); }
  if (h.known && t >= next_pre && to_fpga.q.size() < 12) { next_pre = t + 20000000 + rnd() % 60000000; uint32_t l = one_in(2) ? want_last + rnd() % 64 : rnd() % h.sectors; for (int i = rnd() % 10; i >= 0; i--) piece(l + 2 * i, false, 0); }
  if (in_synced && !in_out && one_in(400)) { in_pl.assign(24, 0); for (auto& x : in_pl) x = rnd(); in_out = true; in_at = 0; in_sent.push_back({in_pl, true}); }
  if (in_out && t >= in_at) { in_at = t + 40000000; send_raw(ku5(0x12, 0, in_seq, 0, 0, in_pl), 0); }
  if (one_in(200000)) { V b(60, 0); std::memset(&b[0], 0xFF, 6); std::memcpy(&b[6], HM, 6); const uint8_t a[10] = {8, 6, 0, 1, 8, 0, 6, 4, 0, 1}; std::memcpy(&b[12], a, 10); std::memcpy(&b[22], HM, 6); std::memcpy(&b[28], HI, 4); std::memcpy(&b[38], FI, 4); send_raw(b, 0); }
}

// ---- guest: the disk controller's side ----
static uint32_t hot = 0; static uint64_t c_waitw = 0;                            // (the last run of sectors written: often written again at once)
static std::unordered_map<uint32_t, Sec> truth; static std::unordered_map<uint32_t, std::vector<Sec>> maybe;                                              // written last; after a reset: one of these
struct G { int st = 0; bool wr = false; uint32_t lba = 0; int n = 0; uint32_t buf[128]; uint64_t t0 = 0; int gap = 0; } g; static uint64_t c_rd = 0, c_wr = 0, c_wait = 0, c_max = 0, c_rst = 0;
static uint32_t pick() {
  static const uint32_t part = 7u << 19; uint32_t b = one_in(4) ? rnd() % 4000 : (rnd() % 6) * 0x1234u + rnd() % 200; if (one_in(3)) b += part * (rnd() % 3); if (one_in(6)) b += (1u << 19) * (rnd() % 7); return b % (h.sectors - 300);
}
static bool stop = false; static uint64_t up_since = 0;
static void guest_after() {                                                     // after a clock of the PC
  if (d->blk_buf_we) g.buf[d->blk_buf_waddr & 127] = d->blk_buf_wdata;
  if (d->blk_done) {
    if (g.st != 1) { BAD("done without a request"); return; }
    uint64_t w = t - g.t0; c_wait += w; if (w > c_max) c_max = w;
    if (g.wr) { c_waitw += w; Sec s; std::memcpy(s.data(), g.buf, 512); truth[g.lba] = s; maybe.erase(g.lba); c_wr++; }
    else {
      c_rd++; Sec s; std::memcpy(s.data(), g.buf, 512); auto m = maybe.find(g.lba);
      if (m != maybe.end()) { bool ok = false; for (auto& x : m->second) if (x == s) ok = true; if (!ok) BAD("sector %x is neither the old nor the new one after a reset", g.lba); truth[g.lba] = s; maybe.erase(m); }
      else { auto i = truth.find(g.lba); Sec e = i != truth.end() ? i->second : image_sector(h.id, g.lba); if (e != s) { int k = 0; while (e[k] == s[k]) k++; BAD("sector %x: byte %d is %02x, expected %02x (%s)", g.lba, k, s[k], e[k], i != truth.end() ? "written by the guest" : "from the image"); } }
    }
    g.st = 2; g.gap = one_in(3) ? rnd() % 3000 : 1 + rnd() % 40; g.lba++; g.n--; d->blk_rd_req = 0; d->blk_wr_req = 0;
  }
  if (!h.up) up_since = t; if (g.st == 1 && t - g.t0 > 6000000000ull && t - up_since > 6000000000ull) { BAD("the guest waits for %.0f us (%s sector %x)", (t - g.t0) / 1e6, g.wr ? "writing" : "reading", g.lba); g.t0 = t; }
  if (g.st == 2 && --g.gap <= 0) g.st = g.n > 0 ? 3 : 0;
  if (g.st == 0 && !stop) { g.lba = pick(); g.wr = one_in(3); g.n = one_in(3) ? 1 + rnd() % 64 : g.wr && one_in(40) ? 300 + rnd() % 400 : 1 + rnd() % 8; g.st = 3; if (hot && one_in(3)) { g.lba = hot; g.wr = !one_in(4); g.n = 1 + rnd() % 8; c_rew += g.wr; } else if (g.wr) hot = g.lba; }
  if (g.st == 3) { g.st = 1; g.t0 = t; if (g.wr) { for (auto& x : g.buf) x = rnd(); w_cur.first = g.lba; std::memcpy(w_cur.second.data(), g.buf, 512); } d->blk_lba = g.lba; d->blk_rd_req = !g.wr; d->blk_wr_req = g.wr; }
}

// ---- other traffic ----
static bool r_out = false; static std::unordered_map<uint32_t, Line> ram; static std::deque<std::pair<uint32_t, Line>> r_exp; static uint32_t r_a; static bool r_wr; static Line r_w;
static int in_wait = 0; static bool in_ackd = false; static uint64_t c_in = 0;
static void soc_edge() {
  bool cmd = d->ram_req && d->ram_cmd_ack; if (d->ram_rd_valid) { if (r_exp.empty()) BAD("guest memory: data without a request"); else { if (std::memcmp(&d->ram_rdata[0], r_exp.front().second.data(), 32)) BAD("guest memory %x", r_exp.front().first); r_exp.pop_front(); } }
  if (cmd) { if (r_wr) ram[r_a] = r_w; else { auto i = ram.find(r_a); r_exp.push_back({r_a, i != ram.end() ? i->second : mem(r_a)}); } r_out = false; }
  if (d->in_req && d->in_ack) { V p(24); std::memcpy(&p[0], &d->in_d[0], 24); while (in_sent.size() > 1 && !in_sent.front().sure && p != in_sent.front().p) in_sent.pop_front(); if (in_sent.empty() || p != in_sent.front().p) BAD("input packet %llu is not the one sent (%zu known)", (unsigned long long)c_in, in_sent.size()); if (!in_sent.empty()) in_sent.pop_front(); c_in++; }
  d->soc_clk = 1; d->eval();
  if (d->soc_rst) { r_out = false; r_exp.clear(); return; }
  guest_after();
  if (!r_out && r_exp.size() < 6 && one_in(10)) { r_out = true; r_wr = one_in(3); r_a = rnd() % 4096; for (auto& x : r_w) x = rnd(); } d->ram_req = r_out; d->ram_wr = r_wr; d->ram_line_addr = r_a; std::memcpy(&d->ram_wdata[0], r_w.data(), 32);
  if (d->in_req && !d->in_ack && one_in(30)) d->in_ack = 1; else d->in_ack = 0;
  d->con_we = 0; if (!stop && one_in(1500)) { d->con_we = 1; d->con_data = one_in(20) ? '\n' : 'a' + rnd() % 26; con_sent += (char)d->con_data; }
  d->blk_buf_rdata = g.buf[d->blk_buf_raddr & 127]; d->eval();
}
static void gmii_edge() {
  // into the FPGA
  auto& q = to_fpga.q;
  if (rx_gap) { rx_gap--; d->gmii_rx_dv = 0; }
  else if (rx_cur.empty() && !q.empty() && q.front().at <= t) {
    V b = q.front().b; bool bad = q.front().bad; q.pop_front();
    if (b.size() < 60) b.resize(60, 0); uint32_t c = crc32(b.data(), b.size()); if (bad) c ^= 0x1000; rx_cur.assign(7, 0x55); rx_cur.push_back(0xD5); rx_cur.insert(rx_cur.end(), b.begin(), b.end()); for (int i = 0; i < 4; i++) rx_cur.push_back(c >> 8 * i); rx_pos = 0;
  }
  if (!rx_cur.empty()) { d->gmii_rx_dv = 1; d->gmii_rxd = rx_cur[rx_pos++]; if (rx_pos == rx_cur.size()) { rx_cur.clear(); rx_gap = 12; } } else d->gmii_rx_dv = 0;
  bool en = d->gmii_tx_en; if (en) tx_cur.push_back(d->gmii_txd);
  else if (tx_was) {
    if (tx_cur.size() < 72) BAD("frame of %zu bytes on the wire", tx_cur.size()); for (int i = 0; i < 8; i++) if (tx_cur[i] != (i == 7 ? 0xD5 : 0x55)) { BAD("preamble"); break; }
    V b(tx_cur.begin() + 8, tx_cur.end() - 4); uint32_t c = crc32(b.data(), b.size()), w; std::memcpy(&w, &tx_cur[tx_cur.size() - 4], 4); if (c != w) BAD("CRC of a frame"); tx_cur.clear(); host_frame(b);
  }
  tx_was = en; host_tick();
  d->gmii_clk = 1; d->eval();
}
static uint64_t nx_s = 3050, nx_u = 2000, nx_g = 4000;
static void step() {
  if (nx_u <= nx_s && nx_u <= nx_g) { t = nx_u; nx_u += 2000; if (!d->ui_clk) { if (!d->ui_rst) ui_sample(); d->ui_clk = 1; d->eval(); ui_drive(); d->eval(); } else { d->ui_clk = 0; d->eval(); } }
  else if (nx_s <= nx_g) { t = nx_s; nx_s += 3050; if (!d->soc_clk) soc_edge(); else { d->soc_clk = 0; d->eval(); } }
  else { t = nx_g; nx_g += 4000; if (!d->gmii_clk) gmii_edge(); else { d->gmii_clk = 0; d->eval(); } }
}
static void run(uint64_t us) { uint64_t e = t + us * 1000000; while (t < e) step(); }
static bool drained() { return d->q_tail == d->q_head; }
static void compare_image(const char* when) {
  size_t n = 0; for (auto& x : truth) { if (maybe.count(x.first)) continue; Sec s = h.get(x.first); if (s != x.second) { if (n++ < 3) BAD("%s: sector %x at the host is not what the guest has written", when, x.first); } }
}
static void reset_pc(uint64_t us) {
  // a write on its way may or may not have been taken: both are right afterwards
  if (g.st == 1 && g.wr) { Sec s; std::memcpy(s.data(), g.buf, 512); auto& m = maybe[g.lba]; if (m.empty()) { auto i = truth.find(g.lba); m.push_back(i != truth.end() ? i->second : image_sector(h.id, g.lba)); } m.push_back(s); }
  d->soc_rst = 1; d->in_ack = 0; d->blk_rd_req = 0; d->blk_wr_req = 0; d->ram_req = 0; d->con_we = 0; g = G(); run(us); ram.clear(); d->soc_rst = 0; c_rst++;
}

int main(int argc, char** argv) {
  uint64_t seed = argc > 1 ? strtoull(argv[1], 0, 0) : 1; double ms = argc > 2 ? atof(argv[2]) : 10; if (argc > 3) loss = atoi(argv[3]); bool calm = argc > 4; rs ^= seed * 0xD1342543DE82EF95ULL; for (int i = 0; i < 20; i++) rnd();
  d = new D; h.id = 0x51230000 + seed; h.sectors = 0xC00000 + rnd() % 1000 * 8; for (int i = 0; i < 7; i++) { uint32_t w = 0; for (int k = 0; k < 4; k++) w |= (uint32_t)(uint8_t)(0x5A + 7 * (4 * i + k)) << 8 * k; d->pc_state[i] = w; }
  d->soc_rst = d->ui_rst = d->gmii_rst = 1; d->gmii_rx_valid = 1; d->gmii_tx_step = 1; d->app_rdy = d->app_wdf_rdy = 1; d->eval(); run(1); d->ui_rst = 0; d->gmii_rst = 0; run(1); d->init_calib_complete = 1; run(1); d->soc_rst = 0;
  t_end = t + (uint64_t)(ms * 1e9); uint64_t ev = t + 300000000; int disks = 0, restarts = 0;
  while (t < t_end) {
    step();
    if (t > ev && !calm) {
      ev = t + 200000000 + rnd() % 900000000; int k = rnd() % 10;
      if (k < 4) reset_pc(1 + rnd() % 4);
      else if (k < 7) { h.down(); run(one_in(4) ? rnd() % 2500 : rnd() % 400); h.up = true; h.info_at = 0; restarts++; if (one_in(2)) { in_synced = false; in_from = t + 1000000000; in_out = false; for (auto& x : in_sent) x.sure = false; for (auto& x : to_fpga.q) if (x.b.size() > 46 && x.b[46] == 0x12) x.bad = true; run(5); send_raw(ku5(0x40, 0, 0, 0, 0), 0); } }
      else if (k < 8 && t < t_end - 2000000000ull) {                             // another disk: the PC is reset, the old host gone; writes it did not get are lost
        d->soc_rst = 1; d->in_ack = 0; d->blk_rd_req = 0; d->blk_wr_req = 0; d->ram_req = 0; d->con_we = 0; g = G(); run(1); bool was = drained(); if (was) compare_image("before the disk is changed"); to_fpga.q.clear();
        truth.clear(); maybe.clear(); h.cow.clear(); hot = 0; w_new = true; h.id++; h.sectors = 0x900000 + rnd() % 1000 * 8; h.down(); h.up = true; h.info_at = 0; run(rnd() % 300); ram.clear();
        for (int i = 0; i < 40 && !(st_last.size() == 64 && !std::memcmp(&st_last[8], &h.id, 4)); i++) { send_raw(ku5(5, 0, 0, h.sectors, h.id), 0); send_raw(ku5(0x40, 0, 0, 0, 0), 0); run(100); }
        run(400); d->soc_rst = 0; disks++;
      }
    }
  }
  stop = true; for (int i = 0; i < 400 && !(g.st == 0 && drained()); i++) run(100);
  if (g.st || !drained()) BAD("still busy at the end: request %d, writes %d", g.st, (uint16_t)(d->q_head - d->q_tail));
  compare_image("at the end"); for (int i = 0; i < 50 && con_got.size() != con_sent.size(); i++) run(100);
  if (loss == 0 && calm) { if (con_got != con_sent) { size_t k = 0; while (k < con_got.size() && con_got[k] == con_sent[k]) k++; BAD("console: %zu characters of %zu; the first difference at %zu: got %.20s, sent %.20s", con_got.size(), con_sent.size(), k, con_got.c_str() + k, con_sent.c_str() + k); } if (d->disk_sectors != h.sectors) BAD("size of the disk"); }
  std::printf("seed %llu, %.0f ms, loss %d/1000: %llu sectors read, %llu written, wait %.1f us mean, %.0f us longest; host: %llu requests, %llu writes (%llu again), %llu pieces (%u refused), %llu states, %llu input packets; %llu lost, %llu damaged, %llu twice, %llu overtaken; %llu resets, %d restarts, %d disks\n",
    (unsigned long long)seed, ms, loss, (unsigned long long)c_rd, (unsigned long long)c_wr, c_wait / 1e6 / (c_rd + c_wr + 1), c_max / 1e6, (unsigned long long)c_want, (unsigned long long)c_write, (unsigned long long)c_resent, (unsigned long long)c_piece, d->n_drop,
    (unsigned long long)c_state, (unsigned long long)c_in, (unsigned long long)c_lost, (unsigned long long)c_bad, (unsigned long long)c_dup, (unsigned long long)c_ooo, (unsigned long long)c_rst, restarts, disks);
  std::printf("  %llu sectors on the wire compared with what was written under their number, %llu runs written again at once; a write takes %.2f us on average\n", (unsigned long long)c_chk, (unsigned long long)c_rew, c_waitw / 1e6 / (c_wr + 1));
  std::printf("  met: %u waits for the queue before a place is taken, %u places taken, %u old pieces, %u times the queue full, %u answers ahead of the sender, %u pieces half known, %u times no room for a packet\n", d->v_block, d->v_taken, d->v_old, d->v_full, d->v_ahead, d->v_half, d->v_ring);
  std::printf(errors ? "tb_link: FAILED (%d)\n" : "tb_link: PASS\n", errors); return errors ? 1 : 0;
}
