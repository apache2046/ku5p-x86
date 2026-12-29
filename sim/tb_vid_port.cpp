// ============================================================================
// tb_vid_port.cpp — vid_mem_port + ku5p_ddr4_bridge against a model of the memory controller (two real clocks, random stalls and latency, byte
// masks) and software copies of the guest memory, the video memory and the frame store.
//   usage: tb_vid_port [seed] [SoC clocks]
// All clients run at the same time: guest reads and writes; rows written and read by the drawing engine (single, runs in both directions, copies
// inside the video memory); display lines with cursor; frame store writes and reads; and resets in the middle of everything.
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
#include "Vvid_port_wrap.h"
#include "verilated.h"

static uint64_t rs = 0x9E3779B97F4A7C15ULL;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static bool one_in(uint32_t n) { return rnd() % n == 0; }
typedef Vvid_port_wrap D;
static D* d;
static uint64_t now_soc = 0, now_ui = 0, t_soc = 3125, t_ui = 2000;   // 160 and 250 MHz
static const uint32_t MEM = 1u << 28;                                 // 256 MB of the controller: guest 0 - 128 MB, video right above
static std::vector<uint8_t> dram(MEM), guest(1 << 22), vram(4 << 20), fstore(16 << 20), store(4 << 20), voo(4 << 20);   // (guest traffic in 4 MB)
static const uint32_t KA = 0x0A000000;                                 // the disk store: 4 MB from 160 MB on; it goes on while the PC is in reset
static const uint32_t GA = 0x08400000;                                 // the Voodoo: 132 MB on, right behind the video memory, the frame store begins 12 MB later; it goes on, too
static int errors = 0;
#define BAD(...) do { std::printf("ERROR @%llu: ", (unsigned long long)now_soc); std::printf(__VA_ARGS__); std::printf("\n"); if (++errors > 20) std::exit(1); } while (0)

// ---- memory controller: commands in order, data of a write before or with its command, read data in order ----
struct Rd { uint8_t b[32]; uint64_t at; };
static std::deque<Rd> rq; static bool wd_v = false; static uint8_t wd_b[32]; static uint32_t wd_m; static int stall = 3, slow = 0, far_ = 0, rgap = 1; static uint64_t rd_next = 0, late_rd[2] = {0, 0}, far_t = 0, far_left = 0, far_worst = 0;      // far_t: last clock in which a read of the far time was still on its way; far_worst: the longest wait of the store or the Voodoo that began before
static uint64_t idle_n = 0, idle_worst = 0;      // (far_: reads take so many clocks more, and their data come only every rgap clocks: all places for reads are taken. late_rd: reads of others that went while a read of the store, of the Voodoo had waited for its time already. idle: clocks in a row in which the memory takes commands and data, a write of the store or the Voodoo waits, and nothing is sent)
static int g_out = 0; static uint64_t n_rd = 0, n_wr = 0, n_room = 0, g_cmd = 0; static std::deque<uint64_t> g_c0;      // (g_out: reads of the processor in the memory, four at most; n_room: commands that went while another one could; g_c0: that number when a read of the processor was taken. slow: write data are taken in every n-th clock only, whoever they are from)
struct Store { bool req = false, wr = false; uint32_t a = 0; uint8_t w[32]; std::deque<std::pair<uint32_t, std::vector<uint8_t>>> rd; uint64_t t0 = 0, worst = 0, n = 0, r0 = 0; int p = 3; uint32_t be = 0; } ks, gs;
static void ui_sample() {
  now_ui++; if (far_) far_left = rq.size(); if (far_ || far_left) far_t = now_ui;
  for (int i = 0; i < 2; i++) { Store& x = i ? gs : ks; uint64_t lim = i ? 20 : 70; if (!x.req || x.wr) continue; if (now_ui - x.t0 == lim) x.r0 = n_rd; else if (now_ui - x.t0 > lim && n_rd - x.r0 > late_rd[i]) late_rd[i] = n_rd - x.r0; }
  if (d->kd_valid) { if (ks.rd.empty()) BAD("store data without a request"); else { if (std::memcmp(&d->kd_data[0], ks.rd.front().second.data(), 32)) BAD("store read %x", ks.rd.front().first); ks.rd.pop_front(); } }
  if (d->k_valid && d->k_ready) { if (ks.wr) std::memcpy(&store[ks.a], ks.w, 32); else ks.rd.push_back({ks.a, std::vector<uint8_t>(&store[ks.a], &store[ks.a] + 32)}); ks.req = false; ks.n++; uint64_t w = now_ui - ks.t0; uint64_t& m = ks.t0 <= far_t ? far_worst : ks.worst; if (!slow && w > m) m = w; }
  if (d->gd_valid) { if (gs.rd.empty()) BAD("Voodoo data without a request"); else { if (std::memcmp(&d->gd_data[0], gs.rd.front().second.data(), 32)) BAD("Voodoo read %x", gs.rd.front().first); gs.rd.pop_front(); } }
  if (d->g_valid && d->g_ready) { if (gs.wr) { for (int i = 0; i < 32; i++) if (gs.be >> i & 1) voo[gs.a + i] = gs.w[i]; } else gs.rd.push_back({gs.a, std::vector<uint8_t>(&voo[gs.a], &voo[gs.a] + 32)}); gs.req = false; gs.n++; uint64_t w = now_ui - gs.t0; uint64_t& m = gs.t0 <= far_t ? far_worst : gs.worst; if (!slow && w > m) m = w; }
  bool en = d->app_en && d->app_rdy, wd = d->app_wdf_wren && d->app_wdf_rdy;
  if (d->app_rdy && d->app_wdf_rdy && !en && !wd && ((ks.req && ks.wr) || (gs.req && gs.wr))) { if (++idle_n > idle_worst) idle_worst = idle_n; } else idle_n = 0;
  if (wd) { if (wd_v) BAD("second write data without a command"); wd_v = true; wd_m = d->app_wdf_mask; std::memcpy(wd_b, &d->app_wdf_data[0], 32); }
  if (en) {
    uint32_t a = (uint32_t)d->app_addr << 2; if (a & 31) BAD("address %x", a); if (a >= MEM) { BAD("address %x beyond the memory", a); a &= MEM - 1; }
    if (d->app_cmd && a < (1u << 27) && !g_c0.empty()) { if (n_room - g_c0.front() > g_cmd) g_cmd = n_room - g_c0.front(); g_c0.pop_front(); g_out++; }
    n_room += rq.size() < 26 && g_out < 4;                                          // (with 28 reads on their way no other can go)
    if (d->app_cmd == 0) { if (!wd_v) BAD("write command without data"); for (int i = 0; i < 32; i++) if (!(wd_m >> i & 1)) dram[a + i] = wd_b[i]; wd_v = false; n_wr++; }
    else { Rd r; std::memcpy(r.b, &dram[a], 32); r.at = now_ui + 18 + far_ + rnd() % 40; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); n_rd++; }
  }
}
static void ui_drive() {
  d->app_rd_data_valid = 0;
  if (!rq.empty() && now_ui >= rq.front().at && now_ui >= rd_next) { rd_next = now_ui + rgap; if (far_left) far_left--; d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b, 32); rq.pop_front(); }
  d->app_rdy = stall == 0 || !one_in(stall); d->app_wdf_rdy = slow ? now_ui % slow == 0 : stall == 0 || !one_in(stall);
  if (d->init_calib_complete && !ks.req && ks.rd.size() < 8 && (slow || far_ || one_in(ks.p))) { if (one_in(500)) ks.p = one_in(3) ? 1 : 1 + rnd() % 40; ks.req = true; ks.wr = rnd() % 5 != 0; ks.a = (rnd() % (store.size() / 32)) * 32; if (one_in(2)) ks.a &= 0xFFF; for (auto& x : ks.w) x = rnd(); ks.t0 = now_ui; }
  if (d->init_calib_complete && !gs.req && gs.rd.size() < 13 && (slow || far_ || one_in(gs.p))) { if (one_in(500)) gs.p = one_in(3) ? 1 : 1 + rnd() % 40; gs.req = true; gs.wr = rnd() % 5 < 2; gs.a = (rnd() % (voo.size() / 32)) * 32; if (one_in(2)) gs.a &= 0xFFF; for (auto& x : gs.w) x = rnd(); gs.be = one_in(3) ? rnd() : one_in(2) ? 0xFFFF0000u : 0xFFFFu; gs.t0 = now_ui; }
  d->g_valid = gs.req; d->g_wr = gs.wr; d->g_addr = (GA + gs.a) >> 5; d->g_be = gs.be; std::memcpy(&d->g_data[0], gs.w, 32); if (gs.req && now_ui - gs.t0 > 20000) { BAD("Voodoo request stuck"); std::exit(1); }
  d->k_valid = ks.req; d->k_wr = ks.wr; d->k_addr = (KA + ks.a) >> 5; std::memcpy(&d->k_data[0], ks.w, 32); if (ks.req && now_ui - ks.t0 > 20000) { BAD("store request stuck"); std::exit(1); }
}

// ---- clients (all outputs of the design are sampled before the clock edge, inputs change after it) ----
struct Guest { bool req = false, wr = false; uint32_t a = 0; uint64_t t0 = 0; std::deque<std::pair<uint32_t, std::vector<uint8_t>>> rd; uint8_t w[32]; } g;
static int g_gap = 6, g_wr = 3; static uint64_t g_worst[2] = {0, 0}, g_n[2] = {0, 0};      // (the guest: how often, how many of them writes; the longest wait of reads and writes until the bridge takes them)
struct Eng { int st = 0, n = 0, dir = 1, gap = 0; uint32_t src = 0, dst = 0; uint8_t buf[8]; bool copy = false; uint64_t t0 = 0; } e;
static uint64_t vm_last[1 << 17];                                      // time of the last write of a line
struct Scan { bool on = false, cur = false, cur_seen = false; uint32_t line = 0, cl = 0; int beats = 0, seen = 0, bank = 0; uint64_t t0 = 0, done = 0; std::vector<bool> got; } s, o;                                          // (o: the overlay's line)
struct Fst { bool on = false; uint32_t line = 0; int n = 0, k = 0; uint64_t t0 = 0; std::deque<std::pair<uint32_t, std::vector<uint8_t>>> w; } f;
static uint64_t fs_last[1 << 19], c_vr = 0, c_vrt = 0, c_sc = 0, c_sct = 0, c_ov = 0, c_ovt = 0, c_fr = 0, c_g = 0, c_frt = 0;
static int room_low = 0;

static void clear_models() {
  // after a reset: everything that was on the way may or may not be in memory: take the memory as it is
  g = Guest(); g_c0.clear(); g_out = 0; e = Eng(); s = Scan(); o = Scan(); f = Fst();
  std::memcpy(guest.data(), &dram[0], guest.size()); std::memcpy(vram.data(), &dram[1u << 27], vram.size()); std::memcpy(fstore.data(), &dram[(1u << 27) + (16u << 20)], fstore.size());
}
static void check_soc() {                                              // before the edge
  if (d->ram_rd_valid) { if (g.rd.empty()) BAD("guest data without a request"); else { if (std::memcmp(&d->ram_rdata[0], g.rd.front().second.data(), 32)) BAD("guest read %x", g.rd.front().first); g.rd.pop_front(); c_g++; g_out--; } }
  if (d->ram_cmd_ack && g.req) { g_n[g.wr]++; if (!slow && !far_ && now_soc - g.t0 > g_worst[g.wr]) g_worst[g.wr] = now_soc - g.t0; if (!g.wr) g_c0.push_back(n_room); if (g.wr) std::memcpy(&guest[g.a], g.w, 32); else g.rd.push_back({g.a, std::vector<uint8_t>(&guest[g.a], &guest[g.a] + 32)}); g.req = false; }
  if (d->vr_done) {
    if (!d->vr_req) BAD("vr_done without a request");
    else { uint64_t q = d->vr_q; if (std::memcmp(&q, &vram[d->vr_row * 8u], 8)) BAD("video read row %x: %016llx, expected %016llx", d->vr_row, (unsigned long long)q, (unsigned long long)*(uint64_t*)&vram[d->vr_row * 8u]); }
  }
  if (d->sc_wr) {
    int b = d->sc_a & 255; if (!s.on) BAD("display data without a request"); else { if ((d->sc_a >> 8) != (uint32_t)s.bank) BAD("display bank"); if (b >= s.beats) BAD("display beat %d of %d", b, s.beats);
      else { if (s.got[b]) BAD("display beat %d twice", b); s.got[b] = true; s.seen++; if (vm_last[((s.line + b) & 0x3FFFF) >> 1] < s.t0 && std::memcmp(&d->sc_d[0], &vram[((s.line + b) & 0x3FFFF) * 16u], 16)) BAD("display line %x beat %d", s.line, b); } }
  }
  if (d->ov_wr) {
    int b = d->sc_a & 255; if (!o.on) BAD("overlay data without a request"); else { if ((d->sc_a >> 8) != (uint32_t)o.bank) BAD("overlay bank"); if (b >= o.beats) BAD("overlay beat %d of %d", b, o.beats);
      else { if (o.got[b]) BAD("overlay beat %d twice", b); o.got[b] = true; o.seen++; if (vm_last[((o.line + b) & 0x3FFFF) >> 1] < o.t0 && std::memcmp(&d->sc_d[0], &vram[((o.line + b) & 0x3FFFF) * 16u], 16)) BAD("overlay line %x beat %d", o.line, b); } }
  }
  if (d->sc_cur_wr) { if (!s.on || !s.cur) BAD("cursor data without a request"); s.cur_seen = true; if (vm_last[s.cl >> 1] < s.t0 && std::memcmp(&d->sc_d[0], &vram[s.cl * 16u], 16)) BAD("cursor row %x", s.cl); }
  if (d->fr_v && d->fr_rdy) { if (!f.on) BAD("frame store data without a request"); else { if (d->fr_i != (uint32_t)f.k) BAD("frame store line %d, expected %d", d->fr_i, f.k);
      if (std::memcmp(&d->fr_d[0], &fstore[((f.line + f.k) & 0x7FFFF) * 32u], 32)) BAD("frame store line %x", f.line + f.k); if (++f.k == f.n) { f.on = false; c_fr++; c_frt += now_soc - f.t0; } } }
  if (d->fw_v && d->fw_rdy) { uint32_t l = f.w.front().first; std::memcpy(&fstore[l * 32u], f.w.front().second.data(), 32); fs_last[l] = now_soc; f.w.pop_front(); }
}
static uint64_t slow_end = 0;                                          // (what was written while the memory was slow may take long)
static const uint64_t QUIET = 5000;                                    // (after so many clocks a write of the video side has reached the memory, whatever the others do)
static bool quiet(const uint64_t* t, uint32_t l0, int n, uint32_t m = 0x1FFFF) { for (int i = 0; i < n; i++) if (now_soc - t[(l0 + i) & m] < QUIET || (t[(l0 + i) & m] <= slow_end && now_soc < slow_end + 40000)) return false; return true; }
static void write_row(uint32_t row, const uint8_t* b, uint8_t be) {
  d->vm_go = 1; d->vm_row = row; d->vm_be = be; std::memcpy(&d->vm_wd, b, 8); for (int i = 0; i < 8; i++) if (be >> i & 1) vram[row * 8u + i] = b[i]; vm_last[row >> 2] = now_soc;
}
static void drive_soc() {                                              // after the edge
  // guest
  if (one_in(3000)) { g_gap = 1 + rnd() % 8; g_wr = 1 + rnd() % 5; }
  if (!g.req && g.rd.size() < 8 && one_in(g_gap)) { g.req = true; g.t0 = now_soc; g.wr = one_in(g_wr); g.a = (rnd() % (guest.size() / 32)) * 32; if (one_in(2)) g.a &= 0xFFF; for (auto& x : g.w) x = rnd(); }
  d->ram_req = g.req && !d->ram_cmd_ack; d->ram_wr = g.wr; d->ram_line_addr = g.a >> 5; std::memcpy(&d->ram_wdata[0], g.w, 32);
  // drawing engine: runs of rows written, read or copied; it stops when there is no room (but finishes up to 4 writes)
  d->vm_go = 0; room_low = d->vm_room ? 0 : room_low + 1;
  if (e.gap) e.gap--;
  else if (e.st == 0) {                                                // new job
    if (one_in(20)) { e.st = 1 + rnd() % 3; e.n = one_in(3) ? 1 + rnd() % 200 : 1 + rnd() % 12; e.dir = one_in(3) ? -1 : 1; e.src = rnd() & 0x7FFFF; e.dst = one_in(2) ? (e.src + (rnd() % 64) - 32) & 0x7FFFF : rnd() & 0x7FFFF; if (one_in(2)) { e.src &= 0x3FF; e.dst &= 0x3FF; } e.copy = false; }
  } else if (e.st == 1) {                                              // write
    if (room_low < 4) { uint8_t b[8]; for (auto& x : b) x = rnd(); write_row(e.dst, b, one_in(4) ? rnd() : 0xFF); e.dst = (e.dst + e.dir) & 0x7FFFF; if (--e.n <= 0) e.st = 0; if (one_in(8)) e.gap = rnd() % 40; }
  } else if (e.st == 2 || e.st == 3) {                                 // read, or read then write
    if (!d->vr_req && !e.copy) { d->vr_req = 1; d->vr_row = e.src; e.t0 = now_soc; }
    else if (d->vr_req && d->vr_done) { }
    else if (e.copy) { if (room_low < 4) { write_row(e.dst, e.buf, 0xFF); e.copy = false; e.dst = (e.dst + e.dir) & 0x7FFFF; if (--e.n <= 0) e.st = 0; } }
  }
  // display lines of places that have not been written for a while
  if (d->sc_go) d->sc_go = 0;
  else if (!s.on && one_in(300)) {
    s = Scan(); s.beats = one_in(8) ? 0 : 1 + rnd() % (one_in(3) ? 256 : 64); s.line = rnd() & 0x3FFFF; if (s.line + s.beats > 0x3FFFF) s.line -= 300; s.cur = one_in(2); s.cl = rnd() & 0x3FFFF; s.bank = rnd() & 1; s.got.assign(256, false);
    if (quiet(vm_last, s.line >> 1, s.beats / 2 + 2) && quiet(vm_last, s.cl >> 1, 1)) { s.on = true; s.t0 = now_soc; d->sc_go = 1; d->sc_line = s.line; d->sc_beats = s.beats; d->sc_cur = s.cur; d->sc_cur_line = s.cl; d->sc_bank = s.bank; }
  }
  // overlay lines, often right behind a display line
  if (d->ov_go) d->ov_go = 0;
  else if (!o.on && !d->sc_go && one_in(s.on ? 12 : 400)) {
    o = Scan(); o.beats = 1 + rnd() % 100; o.line = rnd() & 0x3FFFF; if (o.line + o.beats > 0x3FFFF) o.line -= 300; o.bank = rnd() & 1; o.got.assign(256, false);
    if (quiet(vm_last, o.line >> 1, o.beats / 2 + 2)) { o.on = true; o.t0 = now_soc; d->ov_go = 1; d->ov_line = o.line; d->ov_beats = o.beats; d->ov_bank = o.bank; }
  }
  // frame store
  if (f.w.size() < 6 && one_in(slow ? 3 : 30)) { uint32_t l = rnd() & 0x7FFFF; if (!f.on || l < f.line || l >= f.line + f.n) { std::vector<uint8_t> b(32); for (auto& x : b) x = rnd(); f.w.push_back({l, b}); } }
  d->fw_v = !f.w.empty(); if (d->fw_v) { d->fw_line = f.w.front().first; std::memcpy(&d->fw_d[0], f.w.front().second.data(), 32); }
  d->fr_rdy = !one_in(3);
  if (d->fr_go) d->fr_go = 0;
  else if (!f.on && one_in(400)) { uint32_t l = rnd() % 0x7FF00; int n = 1 + rnd() % 128; bool ok = quiet(fs_last, l, n, 0x7FFFF); for (auto& w : f.w) if (w.first >= l && w.first < l + n) ok = false; if (ok) { f.on = true; f.line = l; f.n = n; f.k = 0; f.t0 = now_soc; d->fr_go = 1; d->fr_line = l; d->fr_n = n; } }
}
static void after_done() {                                             // the engine takes the data in the clock of vr_done
  if (d->vr_req && d->vr_done) { uint64_t q = d->vr_q; std::memcpy(e.buf, &q, 8); c_vr++; c_vrt += now_soc - e.t0; }
}
static void soc_edge(bool rst) {
  bool done = d->vr_req && d->vr_done; if (!rst) { check_soc(); after_done(); }
  d->soc_clk = 1; d->eval(); now_soc++;
  if (rst) return;
  if (done) { d->vr_req = 0; if (e.st == 3) e.copy = true; else { e.src = (e.src + e.dir) & 0x7FFFF; if (--e.n <= 0) e.st = 0; } if (e.st == 3) e.src = (e.src + e.dir) & 0x7FFFF; }
  drive_soc(); d->eval();
  if (s.on && !d->sc_go && s.seen == s.beats && (!s.cur || s.cur_seen)) { s.on = false; c_sc++; c_sct += now_soc - s.t0; }
  if (o.on && !d->ov_go && o.seen == o.beats) { o.on = false; c_ov++; c_ovt += now_soc - o.t0; }
  if (o.on && now_soc - o.t0 > 20000) { BAD("overlay line stuck: %d of %d", o.seen, o.beats); o.on = false; }
  if (s.on && now_soc - s.t0 > 20000) { BAD("display line stuck: %d of %d", s.seen, s.beats); s.on = false; }
  if (f.on && now_soc - f.t0 > 20000) { BAD("frame store stuck"); f.on = false; }
  if (d->vr_req && now_soc - e.t0 > 20000) { BAD("video read stuck"); std::exit(1); }
}
static uint64_t nx_s = 3125, nx_u = 2000;
static void run(uint64_t clocks, bool rst) {
  uint64_t end = now_soc + clocks;
  while (now_soc < end) {
    if (nx_u <= nx_s) { nx_u += t_ui; if (!d->ui_clk) { if (!d->ui_rst) ui_sample(); d->ui_clk = 1; d->eval(); ui_drive(); d->eval(); } else { d->ui_clk = 0; d->eval(); } }
    else { nx_s += t_soc; if (!d->soc_clk) soc_edge(rst); else { d->soc_clk = 0; d->eval(); } }
  }
}
static void quiesce() { d->ram_req = d->vm_go = d->vr_req = d->sc_go = d->ov_go = d->fw_v = d->fr_go = 0; d->fr_rdy = 1; }
int main(int argc, char** argv) {
  uint64_t seed = argc > 1 ? strtoull(argv[1], 0, 0) : 1, N = argc > 2 ? strtoull(argv[2], 0, 0) : 2000000; rs ^= seed * 0x2545F4914F6CDD1DULL; for (int i = 0; i < 10; i++) rnd();
  d = new D; for (auto& b : dram) b = 0; for (uint32_t i = 0; i < (16u << 20); i++) dram[(1u << 27) + i] = rnd(); for (uint32_t i = 0; i < (4u << 20); i++) dram[i] = rnd();
  for (uint32_t i = 0; i < voo.size(); i++) voo[i] = dram[GA + i];                        // (its place already has a random contents)
  quiesce(); d->soc_rst = d->ui_rst = 1; d->init_calib_complete = 0; d->eval(); run(40, true); d->ui_rst = 0; run(20, true); d->init_calib_complete = 1; run(200, true); clear_models(); d->soc_rst = 0; run(10, true);
  int resets = 0; uint64_t left = N;
  while (left) {
    uint64_t n = left > 200000 ? 60000 + rnd() % 120000 : left; stall = rnd() % 4 ? 2 + rnd() % 6 : 0;
    if (left > 60000 && one_in(2)) { (one_in(2) ? slow : far_) = 8 + rnd() % 57; if (far_) far_ *= 12, stall = 0, rgap = 1 + rnd() % 8; run(10000, false); slow = far_ = 0; rgap = 1; slow_end = now_soc; run(5000, false); left -= 15000; n = left < n ? left : n; }
    run(n, false); left -= n; if (!left) { if (d->fw_v && d->fw_rdy) std::memcpy(&fstore[f.w.front().first * 32u], f.w.front().second.data(), 32); run(1, true); break; }   // (one more clock: the inputs set last)
    if (one_in(2)) { run(1, true); quiesce(); d->soc_rst = 1; d->eval(); run(400, true); clear_models(); d->soc_rst = 0; d->eval(); run(4, true); resets++; }
  }
  // drain and compare all of the memory
  e.st = 0; for (int i = 0; i < 3000; i++) { quiesce(); if (g.req) { d->ram_req = 1; } nx_s += t_soc; }
  quiesce(); d->soc_clk = 0; d->eval(); run(3000, true);
  uint64_t dv = 0, df = 0; for (uint32_t i = 0; i < vram.size(); i++) dv += vram[i] != dram[(1u << 27) + i]; for (uint32_t i = 0; i < fstore.size(); i++) df += fstore[i] != dram[(1u << 27) + (16u << 20) + i];
  ks.p = gs.p = 1 << 30; uint64_t dk = 0; for (uint32_t i = 0; i < store.size(); i++) dk += store[i] != dram[KA + i]; if (dk > (ks.req && ks.wr ? 32 : 0)) BAD("%llu bytes of the disk store differ", (unsigned long long)dk); if (ks.n < N / 100) BAD("only %llu accesses of the store", (unsigned long long)ks.n);
  uint64_t dg = 0; for (uint32_t i = 0; i < voo.size(); i++) dg += voo[i] != dram[GA + i]; if (dg > (gs.req && gs.wr ? 32 : 0)) BAD("%llu bytes of the Voodoo's memory differ", (unsigned long long)dg); if (gs.n < N / 100) BAD("only %llu accesses of the Voodoo", (unsigned long long)gs.n);
  if (gs.worst > 300) BAD("the Voodoo waited %llu clocks", (unsigned long long)gs.worst); std::printf("Voodoo: %llu accesses, the longest wait %llu clocks\n", (unsigned long long)gs.n, (unsigned long long)gs.worst);
  if (idle_worst > 90) BAD("the memory was idle for %llu clocks while a write waited", (unsigned long long)idle_worst); std::printf("memory idle while a write waits: at most %llu clocks\n", (unsigned long long)idle_worst);
  std::printf("with all places for reads taken: the store and the Voodoo wait %llu clocks at most\n", (unsigned long long)far_worst); if (far_worst > 1400) BAD("the store or the Voodoo waited %llu clocks while the memory was far", (unsigned long long)far_worst);
  std::printf("reads of others behind the time of a read of the store: %llu, of the Voodoo: %llu\n", (unsigned long long)late_rd[0], (unsigned long long)late_rd[1]); if (late_rd[0] > 12 || late_rd[1] > 12) BAD("a late read is overtaken again and again");
  if (g_cmd > 40) BAD("%llu commands of others went before a read of the processor that had room", (unsigned long long)g_cmd); std::printf("reads of the processor: at most %llu commands of others go before one\n", (unsigned long long)g_cmd);
  // (four writes go first after 1,024 clocks of the memory, 655 of these; one more waits for a place in the queue. To vd15: 8,776 and 2,949)
  if (g_worst[1] > 1100) BAD("a write of the processor waited %llu clocks", (unsigned long long)g_worst[1]); if (g_worst[0] > 2400) BAD("a read of the processor waited %llu clocks", (unsigned long long)g_worst[0]); std::printf("processor: %llu reads, the longest wait %llu clocks, %llu writes, the longest wait %llu clocks\n", (unsigned long long)g_n[0], (unsigned long long)g_worst[0], (unsigned long long)g_n[1], (unsigned long long)g_worst[1]);
  std::printf("disk store: %llu accesses, the longest wait %llu clocks\n", (unsigned long long)ks.n, (unsigned long long)ks.worst);
  if (dv) BAD("%llu bytes of the video memory differ", (unsigned long long)dv); if (df) BAD("%llu bytes of the frame store differ", (unsigned long long)df); if (df) for (uint32_t i = 0; i < fstore.size(); i += 32) if (std::memcmp(&fstore[i], &dram[(1u << 27) + (16u << 20) + i], 32)) std::printf("  frame store line %x: written last at %llu, still waiting %zu\n", i / 32, (unsigned long long)fs_last[i / 32], f.w.size());
  std::printf("%s seed %llu: %llu clocks, %d resets, controller %llu reads %llu writes | guest reads %llu | video rows read %llu, avg %.1f clocks | display lines %llu, avg %.0f clocks | overlay lines %llu, avg %.0f clocks | frame store rows %llu, avg %.0f clocks\n", errors ? "FAIL" : "PASS",
              (unsigned long long)seed, (unsigned long long)N, resets, (unsigned long long)n_rd, (unsigned long long)n_wr, (unsigned long long)c_g, (unsigned long long)c_vr, c_vr ? (double)c_vrt / c_vr : 0, (unsigned long long)c_sc, c_sc ? (double)c_sct / c_sc : 0, (unsigned long long)c_ov, c_ov ? (double)c_ovt / c_ov : 0, (unsigned long long)c_fr, c_fr ? (double)c_frt / c_fr : 0);
  return errors != 0;
}
