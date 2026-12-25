// sd_card_model.h — an SD card at its pins, written from the "Physical Layer Simplified Specification" (states, commands, CRC, times); no code of a card or a host was used.
//   Time counts in picoseconds. The host's lines come with the delay tx, the card's lines are seen with the delay rx. After the edge that changes its lines (falling below, rising at
//   high speed) the old value holds for t_oh, then the line is anything until t_od: a host that samples at the wrong time reads rubbish.
//   Checked at the host's side: 74 clocks before the first command, frequency and pulse width for the state the card is in, setup and hold time of every line, CRC7 and CRC16, no two
//   drivers on a line, nothing sent while the card is busy. What is wrong goes to bad() and counts.
//   Can be switched: kind of card (version 1 without CMD8, 2 GB cards with byte addresses, SDHC, SDXC), high speed or not, times (access, busy, erase), damaged bits, lost answers, removal.
#pragma once
#include <array>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <unordered_map>
#include <vector>

struct SdCard {
  typedef std::array<uint8_t, 512> Sec; typedef std::vector<uint8_t> V;
  enum St { IDLE, READY, IDENT, STBY, TRAN, DATA, RCV, PRG, DIS, INA };
  // ---- what kind of card ----
  bool v2 = true, hc = true, xc = false, can_hs = true, cmd6 = true; uint32_t sectors = 62333952; uint32_t serial = 0x12345678; uint8_t au_erased = 0x00;      // 32 GB
  // ---- times ----
  uint64_t tx_clk = 4800, tx_cmd = 4800, rx = 3000, t_oh = 2500, t_od = 14000, t_od_id = 50000;           // ps (t_od_id: before the card has its address)
  double f_ident = 0.401;                                                                 // MHz, the same time (more only to shorten a simulation)
  uint64_t t_ocr = 2000000000ull, acc_min = 100000000, acc_max = 400000000, gap_ns = 200, busy_min = 5000000, busy_max = 40000000, t_erase = 3000000000ull; // ps (gap: ns)
  uint32_t ncr = 2;                                                                       // clocks to an answer, at least 2 (random up to this)
  int long_one = 0; uint64_t t_long = 0;                                                  // one access (or busy time) in so many takes this long
  // ---- faults ----
  bool deaf = false;                                                                      // it has not heard a CMD12 and goes on sending, whatever the host wants
  int hurt_long = 0;                                                                      // so many answers of 136 bits (CID, CSD) come damaged from now on
  int flip_data = 0, flip_cmd = 0, drop_cmd = 0, refuse = 0;                              // one in so many blocks read, answers, commands, blocks written
  std::function<bool(uint32_t)> unreadable;                                               // sectors that always come damaged
  // ---- contents ----
  std::function<Sec(uint32_t)> image = [](uint32_t) { Sec s; s.fill(0); return s; }; std::unordered_map<uint32_t, Sec> mem; std::map<uint32_t, uint32_t> erased;       // written sectors; erased ranges (first, last)
  Sec get(uint32_t l) { auto i = mem.find(l); if (i != mem.end()) return i->second; auto e = erased.upper_bound(l); if (e != erased.begin() && l <= std::prev(e)->second) { Sec s; s.fill(au_erased); return s; } return image(l); }
  // ---- seen ----
  uint64_t n_cmd[64] = {}, n_acmd[64] = {}, n_rd = 0, n_wr = 0, n_flip = 0; int errors = 0; std::function<void(uint32_t)> on_read; std::vector<uint32_t> starts;      // on_read: a block was sent completely
  bool in = true, hs = false; double mhz = 0; uint8_t width = 1; St st = IDLE; bool trace = false; const char* name = "card";
  void bad(const char* f, ...) { va_list a; va_start(a, f); std::printf("ERROR %s @%.3f us: ", name, now / 1e6); std::vprintf(f, a); std::printf("\n"); va_end(a); errors++; }

  uint64_t now = 0, rs = 88172645463325252ull;
  uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 13); }
  bool one_in(int n) { return n && rnd() % n == 0; }

  // ---- the lines ----
  struct H { uint64_t t; int what; int v; }; std::deque<H> hq;                            // what comes from the host: 0 clock, 1 command, 2 its driver, 3 data, 4 their drivers
  int h[5] = {0, 1, 1, 15, 15}, hv[5] = {0, 1, 1, 15, 15}; uint64_t chg[5] = {0, 0, 0, 0, 0}, t_rise = 0, t_fall = 0; bool had_rise = false;
  struct O { uint64_t t0, t1; bool cd, dd; uint8_t c, d; }; std::deque<O> oq; O cur{0, 0, false, false, 1, 15}; O nxt{0, 0, false, false, 1, 15};
  struct L { uint64_t t; int c, d; }; std::deque<L> hl{{0, -1, -1}};                       // what the host drives, as seen on the board (-1: nothing)

  void host(uint64_t t, int clk, int cmd_o, int cmd_t, int dat_o, int dat_t) {            // the FPGA's outputs from time t on
    int v[5] = {clk, cmd_o, cmd_t, dat_o, dat_t};
    for (int i = 0; i < 5; i++) if (v[i] != h[i]) { h[i] = v[i]; hq.push_back({t + (i ? tx_cmd : tx_clk), i, v[i]}); }
  }
  void run(uint64_t t) {                                                                  // everything up to time t
    while (true) {
      size_t b = hq.size(); for (size_t i = 0; i < hq.size(); i++) if (hq[i].t <= t && (b == hq.size() || hq[i].t < hq[b].t)) b = i;
      if (b == hq.size()) break; H e = hq[b]; hq.erase(hq.begin() + b); now = e.t;
      if (e.what) {
        hv[e.what] = e.v; chg[e.what] = e.t; hl.push_back({e.t, hv[2] ? -1 : hv[1], (hv[4] & 1) ? -1 : hv[3]}); while (hl.size() > 40) hl.pop_front();
        if (in && had_rise && e.t - t_rise < (hs ? 2000u : 5000u) && (e.what < 3 || !hv[4])) bad("hold time: line %d changes %.1f ns after the clock", e.what, (e.t - t_rise) / 1e3);
        if (e.what == 4 && e.v != 0 && e.v != 15) bad("only some of the data lines are driven");
      } else if (e.v) rise(); else fall();
    }
    if (t > now) now = t;
  }
  uint8_t noise() { return rnd() & 15; }
  void line(uint64_t t, int& c, int& d) {                                                 // the lines at the FPGA's input registers at time t
    t = t > rx ? t - rx : 0; O o = cur; for (auto& x : oq) if (x.t0 <= t) o = x; bool wild = t < o.t1;
    L l = hl.front(); for (auto& x : hl) if (x.t <= t) l = x;
    c = l.c >= 0 ? l.c : in && o.cd ? (wild ? noise() & 1 : o.c) : 1; d = l.d >= 0 ? l.d : in && o.dd ? (wild ? noise() : o.d) : 15;
  }
  void put(uint64_t edge) { nxt.t0 = edge + t_oh; nxt.t1 = edge + (st < STBY ? t_od_id : t_od); oq.push_back(nxt); while (oq.size() > 6) { cur = oq.front(); oq.pop_front(); } }

  // ---- clock ----
  bool hot = false;                                                                       // put in while the host was at work: what it sees first may be half a command, with the clock of the card before
  uint64_t clocks = 0; bool fresh = true; int hs_in = -1;
  void fall() {
    if (!in) return; if (t_fall > t_rise) return;
    uint64_t w = now - t_rise; if (!hot && had_rise && w < (hs ? 7000u : 10000u)) bad("the clock is high for only %.1f ns", w / 1e3);
    t_fall = now; if (!hs) put(now);
  }
  void rise() {
    if (!in) return;
    if (had_rise) {
      uint64_t p = now - t_rise, lo = now - t_fall; mhz = 1e6 / p; double lim = st < STBY ? f_ident : hs ? 50.01 : 25.01;
      if (!hot) { if (mhz > lim) bad("%.2f MHz in state %d (%s speed), %.2f allowed", mhz, st, hs ? "high" : "default", lim); if (lo < (hs ? 7000u : 10000u)) bad("the clock is low for only %.1f ns", lo / 1e3); }
    }
    for (int i = 1; i < 5; i++) if (now - chg[i] < (hs ? 6000u : 5000u) && (i < 3 || !hv[4]) && chg[i]) { bad("setup time: line %d changed %.1f ns before the clock", i, (now - chg[i]) / 1e3); chg[i] = 0; }
    t_rise = now; had_rise = true; clocks++;
    if (hs_in > 0 && --hs_in == 0) hs = true;
    step(); if (hs) put(now);
  }

  // ---- commands ----
  uint64_t sh = 0; int nb = 0; bool acmd = false, illegal = false, crc_err = false, oor = false; uint16_t rca = 0; uint64_t pw_at = 0; bool busy_ocr = true;
  std::deque<int> ans; int ans_wait = 0;                                                  // bits of an answer, clocks until it begins
  static uint8_t crc7(const uint8_t* b, size_t n) { uint8_t c = 0; for (size_t i = 0; i < n; i++) for (int k = 7; k >= 0; k--) { bool x = ((c >> 6) ^ (b[i] >> k)) & 1; c = (c << 1 & 0x7F) ^ (x ? 9 : 0); } return c; }
  uint32_t status() { uint32_t s = (uint32_t)st << 9 | (st == TRAN || st == RCV ? 0x100 : 0) | (illegal ? 1u << 22 : 0) | (crc_err ? 1u << 23 : 0) | (oor ? 1u << 31 : 0) | (acmd ? 0x20 : 0); illegal = crc_err = oor = false; return s; }
  void send(V b, bool crc = true) {
    if (crc) b.push_back(crc7(b.data() + (b.size() > 6 ? 1 : 0), b.size() - (b.size() > 6 ? 1 : 0)) << 1 | 1);
    ans.clear(); for (auto x : b) for (int k = 7; k >= 0; k--) ans.push_back(x >> k & 1); ans_wait = 2 + (ncr > 2 ? rnd() % (ncr - 1) : 0);
    if (b.size() > 6 && hurt_long > 0) { ans[8 + 40] ^= 1; hurt_long--; n_flip++; }
    if (one_in(flip_cmd)) { ans[8 + rnd() % (ans.size() - 9)] ^= 1; n_flip++; }
  }
  void r1(int c) { uint32_t s = status(); send({(uint8_t)c, (uint8_t)(s >> 24), (uint8_t)(s >> 16), (uint8_t)(s >> 8), (uint8_t)s}); }
  V cid() { V b = {0x3F, 0x9F, 'K', 'M', 'T', 'E', 'S', 'T', '1', 0x21, (uint8_t)(serial >> 24), (uint8_t)(serial >> 16), (uint8_t)(serial >> 8), (uint8_t)serial, 0x01, 0xAC}; return b; }
  static void bits(V& b, int hi, int lo, uint32_t v) { for (int k = lo; k <= hi; k++) { int B = 1 + (127 - k) / 8; if (v >> (k - lo) & 1) b[B] |= 1 << (k & 7); else b[B] &= ~(1 << (k & 7)); } }      // (behind the first byte 3F)
  V csd() {
    V b(16, 0); b[0] = 0x3F; bits(b, 103, 96, hs ? 0x5A : 0x32); bits(b, 95, 84, cmd6 ? 0x5B5 : 0x1B5); bits(b, 46, 46, 1); bits(b, 45, 39, 127); bits(b, 28, 26, 2);
    if (hc) { bits(b, 127, 126, 1); bits(b, 119, 112, 0x0E); bits(b, 83, 80, 9); bits(b, 69, 48, sectors / 1024 - 1); bits(b, 25, 22, 9); }
    else { uint32_t l = sectors > 2097152 ? 10 : 9; bits(b, 119, 112, 0x26); bits(b, 83, 80, l); bits(b, 73, 62, sectors / 512 / (l == 10 ? 2 : 1) - 1); bits(b, 49, 47, 7); bits(b, 25, 22, l); }      // (C_SIZE + 1) * 512 * 2^READ_BL_LEN
    return b;
  }
  uint32_t er_a = 0, er_b = 0; bool er_1 = false, er_2 = false;
  void command() {
    uint8_t b[6]; for (int i = 0; i < 6; i++) b[i] = sh >> 8 * (5 - i); int c = b[0] & 63; uint32_t a = b[1] << 24 | b[2] << 16 | b[3] << 8 | b[4];
    if (hot) { if (c || (crc7(b, 5) << 1 | 1) != b[5] || clocks < 74 + 48) return; hot = fresh = false; }          // (it does not listen to anything before a whole CMD0)
    if (fresh && clocks < 74 + 48) bad("the first command after %llu clocks", (unsigned long long)clocks - 48); fresh = false;
    if ((crc7(b, 5) << 1 | 1) != b[5]) { bad("CRC7 of CMD%d", c); crc_err = true; return; }
    if (one_in(drop_cmd)) { n_flip++; if (c == 12) deaf = true; return; }
    if (c == 12 || c == 0) deaf = false;
    bool app = acmd; acmd = false; (app ? n_acmd : n_cmd)[c]++; if (trace) std::printf("[%s] %.1f us %sCMD%d %08x state %d\n", name, now / 1e6, app ? "A" : "", c, a, st);
    uint32_t lba = hc ? a : a >> 9; if (!ans.empty()) bad("CMD%d during the answer before", c);
    if (st == PRG && c != 13 && c != 0) bad("CMD%d while the card is busy", c);
    if (c == 0) { st = IDLE; hs = false; hs_in = -1; width = 1; rca = 0; dq.clear(); d_on = false; w_st = 0; busy = false; er_1 = er_2 = false; busy_ocr = true; pw_at = 0; return; }
    if (app) switch (c) {
      case 41: if (st != IDLE) break; if (!pw_at) pw_at = now; if (now - pw_at >= t_ocr && (a & 0xFF8000) && (!hc || (a >> 30 & 1))) busy_ocr = false;
        { uint32_t o = 0x00FF8000 | (busy_ocr ? 0 : 0x80000000u | (hc ? 0x40000000u : 0)); send({0x3F, (uint8_t)(o >> 24), (uint8_t)(o >> 16), (uint8_t)(o >> 8), (uint8_t)o, 0xFF}, false); if (!busy_ocr) st = READY; } return;
      case 6:  if (st != TRAN) break; width = (a & 3) == 2 ? 4 : 1; r1(6); return;
      case 13: if (st != TRAN) break; { V s(64, 0); s[0] = width == 4 ? 0x80 : 0; s[8] = 0x04; s[10] = 0x90; s[11] = 0; s[12] = 8; s[13] = 0x0A; s[14] = 0x30; r1(13); reg_out(s); } return;     // class 10, AU 4 MB, UHS grade 3
      case 51: if (st != TRAN) break; { V s = {0x02, (uint8_t)((au_erased ? 0x80 : 0) | 0x35), 0x80, 0x00, 0, 0, 0, 0}; r1(51); reg_out(s); } return;
      case 23: if (st != TRAN) break; r1(23); return;
      case 42: if (st != TRAN) break; r1(42); return;
      default: break;
    } else switch (c) {
      case 8:  if (!v2 || st != IDLE) { illegal = true; return; } send({8, 0, 0, (uint8_t)(a >> 8 & 15), (uint8_t)a}); return;
      case 55: if (st != IDLE && a >> 16 != rca) return; acmd = true; r1(55); return;
      case 2:  if (st != READY) break; send(cid()); st = IDENT; return;
      case 3:  if (st != IDENT && st != STBY) break; { rca = 0x1234 + rnd() % 5000; uint32_t s = status(); send({3, (uint8_t)(rca >> 8), (uint8_t)rca, (uint8_t)((s >> 22 & 3) << 6 | (s >> 19 & 1) << 5 | (s >> 8 & 0x1F)), (uint8_t)s}); st = STBY; } return;
      case 9:  if (st != STBY || a >> 16 != rca) break; send(csd()); return;
      case 10: if (st != STBY || a >> 16 != rca) break; send(cid()); return;
      case 7:  if (a >> 16 == rca && st == STBY) { r1(7); st = TRAN; busy = true; busy_to = now + 3000000; } else if (st == TRAN) st = STBY; return;
      case 13: if (a >> 16 != rca) return; r1(13); return;
      case 16: if (st != TRAN) break; r1(16); return;
      case 6:  if (st != TRAN || !cmd6) break; {
        V s(64, 0); s[1] = 100; s[12] = 0x80; s[13] = can_hs ? 3 : 1; int f = a & 15; uint8_t g = f == 15 ? (hs ? 1 : 0) : f == 1 && can_hs ? 1 : f == 0 ? 0 : 15; s[16] = 0xF0 | g; s[15] = s[14] = 0xFF; r1(6); reg_out(s); if (a >> 31 && g == 1) hs_after = true; } return;
      case 17: case 18: if (st != TRAN) break; if (lba >= sectors || (!hc && (a & 511))) { oor = true; r1(c); return; } r1(c); st = DATA; rd_lba = lba; rd_multi = c == 18; starts.push_back(lba); d_on = true; next_block(true); return;
      case 24: case 25: if (st != TRAN) break; if (lba >= sectors) { oor = true; r1(c); return; } r1(c); st = RCV; wr_lba = lba; wr_multi = c == 25; w_st = 1; return;
      case 12: if (st == DATA) { r1(12); st = TRAN; d_stop = 2; } else if (st == RCV || st == PRG) { r1(12); w_st = 0; busy = true; busy_to = now + busy_time(); st = PRG; } else break; return;
      case 32: if (st != TRAN) break; er_a = lba; er_1 = true; r1(32); return;
      case 33: if (st != TRAN || !er_1) break; er_b = lba; er_2 = true; r1(33); return;
      case 38: if (st != TRAN || !er_2) break; if (er_b < er_a || er_b >= sectors) bad("erase from %u to %u", er_a, er_b); for (auto i = mem.begin(); i != mem.end();) i = i->first >= er_a && i->first <= er_b ? mem.erase(i) : std::next(i); erased[er_a] = er_b; r1(38); er_1 = er_2 = false; st = PRG; busy = true; busy_to = now + t_erase; return;
      default: break;
    }
    illegal = true; if (trace) std::printf("[%s] CMD%d is not allowed in state %d\n", name, c, st);
  }

  // ---- data out ----
  std::deque<uint8_t> dq; bool d_on = false, rd_multi = false, hs_after = false; int d_stop = 0, d_min = 0; uint64_t d_at = 0; uint32_t rd_lba = 0; bool blk_real = false;
  static uint16_t c16(uint16_t c, int b) { return (c << 1) ^ (((c >> 15 ^ b) & 1) ? 0x1021 : 0); }
  void block_out(const V& b, bool damage) {
    dq.push_back(0x10); uint16_t c[4] = {}; std::vector<uint8_t> n; if (width != 4) bad("data on one line only: this model has no use for that");
    for (auto x : b) { n.push_back(x >> 4); n.push_back(x & 15); } for (auto x : n) for (int i = 0; i < 4; i++) c[i] = c16(c[i], x >> i & 1);
    for (int k = 15; k >= 0; k--) { uint8_t x = 0; for (int i = 0; i < 4; i++) x |= (c[i] >> k & 1) << i; n.push_back(x); }
    if (damage) { n[rnd() % n.size()] ^= 1 << rnd() % 4; n_flip++; } for (auto x : n) dq.push_back(0x20 | x); dq.push_back(0x40 | 15);
  }
  void reg_out(const V& b) { st = DATA; rd_multi = false; blk_real = false; d_on = true; d_min = 3 + rnd() % 60; d_at = now; block_out(b, one_in(flip_data)); }
  void next_block(bool first) {
    if (rd_lba >= sectors) { d_on = false; oor = true; return; } Sec s = get(rd_lba); d_min = 2; d_at = now + (first ? acc_min + (acc_max > acc_min ? ((uint64_t)rnd() << 20) % (acc_max - acc_min) : 0) : gap_ns * 1000ull * (rnd() % 3)); if (one_in(long_one)) d_at = now + t_long;
    block_out(V(s.begin(), s.end()), one_in(flip_data) || (unreadable && unreadable(rd_lba))); blk_real = true;
  }

  // ---- data in ----
  int w_st = 0, w_n = 0; uint32_t wr_lba = 0; bool wr_multi = false, busy = false; uint64_t busy_to = 0; V w_nib; std::deque<int> tok; int tok_wait = 0;
  uint64_t busy_time() { return one_in(long_one) ? t_long : busy_min + (busy_max > busy_min ? ((uint64_t)rnd() << 20) % (busy_max - busy_min) : 0); }
  void data_in() {
    int v = hv[4] ? 15 : hv[3];
    if (w_st == 1) { if (v != 15 && v != 0) bad("start bits %x", v); if (v == 0) { if (busy || !tok.empty()) bad("a block while the card is busy"); w_st = 2; w_nib.clear(); } }
    else if (w_st == 2) {
      if (hv[4]) { bad("the host stops driving in the middle of a block"); w_st = 1; return; } w_nib.push_back(v);
      if (w_nib.size() == 1041) {
        uint16_t c[4] = {}; for (int i = 0; i < 1040; i++) for (int k = 0; k < 4; k++) c[k] = c16(c[k], w_nib[i] >> k & 1); bool ok = !(c[0] | c[1] | c[2] | c[3]); if (!ok) bad("CRC16 of a block to write"); if (w_nib[1040] != 15) bad("no end bits");
        bool no = one_in(refuse) || !ok; tok = no ? std::deque<int>{0, 1, 0, 1, 1} : std::deque<int>{0, 0, 1, 0, 1}; tok_wait = 2; w_st = 1;
        if (!no) { if (wr_lba >= sectors) bad("write behind the end"); Sec s; for (int i = 0; i < 512; i++) s[i] = w_nib[2 * i] << 4 | w_nib[2 * i + 1]; mem[wr_lba++] = s; n_wr++; busy_to = 0; } else { n_flip++; w_st = 0; }
        if (!wr_multi) w_st = 0;
      }
    }
  }

  void step() {                                                                           // a rising edge: the lines are sampled, the next bits are decided
    bool hc_ = !hv[2]; if (hc_ && nxt.cd) bad("two drivers on the command line");
    if (hc_ ? nb || !hv[1] : nb) { sh = sh << 1 | (hc_ ? hv[1] : 1); if (++nb == 48) { nb = 0; command(); } } else sh = 0;
    // answer
    nxt.cd = false; nxt.c = 1; if (!ans.empty()) { if (ans_wait > 0) ans_wait--; else { nxt.cd = true; nxt.c = ans.front(); ans.pop_front(); } }
    // data
    nxt.dd = false; nxt.d = 15;
    if (d_stop > 0 && --d_stop == 0) { dq.clear(); d_on = false; }
    if (d_on) {
      if (d_min > 0) d_min--;
      if (!dq.empty() && ((dq.front() & 0x70) != 0x10 || (d_min == 0 && now >= d_at))) {
        uint8_t x = dq.front(); dq.pop_front(); nxt.dd = true; nxt.d = x & 15;
        if (dq.empty()) { // the end bits
          if (blk_real) { n_rd++; if (on_read) on_read(rd_lba); rd_lba++; } if (rd_multi) next_block(false); else { d_on = false; st = TRAN; if (hs_after) { hs_after = false; hs_in = 8; } }
        }
      }
    }
    if (w_st) data_in();
    if (!tok.empty()) { if (tok_wait > 0) tok_wait--; else { if (!hv[4]) bad("two drivers on the data lines"); nxt.dd = true; nxt.d = 14 | tok.front(); tok.pop_front(); if (tok.empty()) { busy = true; busy_to = now + busy_time(); if (st == RCV && !wr_multi) st = PRG; } } }
    else if (busy) { if (now >= busy_to) { busy = false; if (st == PRG) st = TRAN; } else { nxt.dd = true; nxt.d = 14; } }
    if (nxt.dd && !hv[4]) bad("two drivers on the data lines");
  }
 
  void remove() { in = false; oq.clear(); cur = nxt = O{0, 0, false, false, 1, 15}; }
  void insert() { in = true; st = IDLE; hs = false; hs_in = -1; hs_after = false; width = 1; ans.clear(); dq.clear(); tok.clear(); d_on = false; w_st = 0; busy = false; nb = 0; acmd = illegal = crc_err = oor = false; clocks = 0; fresh = true; had_rise = false; pw_at = 0; busy_ocr = true; rca = 0; d_stop = 0; oq.clear(); cur = nxt = O{0, 0, false, false, 1, 15}; }
};
