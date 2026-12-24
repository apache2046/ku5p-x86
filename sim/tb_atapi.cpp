// ============================================================================
// tb_atapi.cpp — the CD-ROM drive at the slave position (pc_ata_ide, pc_atapi_cd) at the real link (ku5_link, DDR4 bridge), with a model of the memory
// controller and a host that answers late, loses, repeats and damages packets in both directions. The PC side is a program that does what a processor
// does: IN and OUT, waiting for IRQ14 or asking for the status.
//   tb_atapi [seed] [commands] [loss in 1/1000]                       the host is a model in here: a command says itself what the answer has to be
//   tb_atapi [seed] [commands] [loss] <image> <image> <program> ...   the host is a program that speaks through pipes (tools/ku5_atapi.py pipe); real images
//
//   Sequences  detection and commands as in the Bochs BIOS, SeaBIOS, atapi.sys/uniata (NT, ReactOS) and libata/ide-cd (Linux)
//   Windows    the way of ESDI_506.PDR (Windows 98): the status port is read back to back with interrupts off, whatever it says, then IRQ14 is waited for.
//              The requests go through the real interrupt controllers (pic.v): one for every block and one for the end, none while the drive is busy,
//              none of an earlier command, also when the disk is selected in between
//   Random     commands with any length, limit, direction, result, 16 and 32 bits, with interrupts and without; between them the disk is read and written
//              (its sectors take the places of the CD's in the store and the other way round); the medium changes: never a sector of the old one
//   Resets     SRST, DEVICE RESET, reset of the PC, a command to the disk, another packet: in every state of the drive
//   Disk       is compared in every clock with the controller as it was before the drive (atapi_wrap.sv)
// ============================================================================
#include <algorithm>
#include <array>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>
#include "Vatapi_wrap.h"
#include "verilated.h"
#include "cd_host.h"

typedef Vatapi_wrap D; static D* d;
static uint64_t rs = 0x9E3779B97F4A7C15ULL;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static bool one_in(uint32_t n) { return n && rnd() % n == 0; }
static uint64_t t = 0;                                                          // picoseconds
static int errors = 0; static std::string where = "start"; static void finish();
static void bad(const char* f, ...) { va_list a; va_start(a, f); std::printf("ERROR @%.3f us, %s: ", t / 1e6, where.c_str()); std::vprintf(f, a); std::printf("\n"); va_end(a); if (++errors > 15) finish(); }
#define EXPECT(c, ...) do { if (!(c)) bad(__VA_ARGS__); } while (0)
typedef std::array<uint8_t, 512> Sec; typedef std::vector<uint8_t> V;
static int loss = 20;

// ---------------------------------------------------------------------------- memory controller
typedef std::array<uint8_t, 32> Line;
static std::unordered_map<uint32_t, Line> dram;
static Line& mem(uint32_t l) { auto i = dram.find(l); if (i == dram.end()) { Line x; uint32_t h = l * 2654435761u; for (auto& b : x) { h = h * 1664525 + 1013904223; b = h >> 24; } i = dram.emplace(l, x).first; } return i->second; }
struct Rd { Line b; uint64_t at; }; static std::deque<Rd> rq; static bool wd_v = false; static Line wd_b; static uint32_t wd_m; static uint64_t now_ui = 0;
static void ui_sample() {
  now_ui++; if (d->app_wdf_wren && d->app_wdf_rdy) { wd_v = true; wd_m = d->app_wdf_mask; std::memcpy(wd_b.data(), &d->app_wdf_data[0], 32); }
  if (d->app_en && d->app_rdy) {
    uint32_t a = d->app_addr >> 3;
    if (d->app_cmd == 0) { if (!wd_v) bad("write command without data"); Line& m = mem(a); for (int i = 0; i < 32; i++) if (!(wd_m >> i & 1)) m[i] = wd_b[i]; wd_v = false; }
    else { Rd r; r.b = mem(a); r.at = now_ui + 18 + rnd() % 40; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); }
  }
}
static void ui_drive() {
  d->app_rd_data_valid = 0; if (!rq.empty() && now_ui >= rq.front().at) { d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b.data(), 32); rq.pop_front(); }
  d->app_rdy = !one_in(4); d->app_wdf_rdy = !one_in(4);
}

// ---------------------------------------------------------------------------- network
static uint32_t crc32(const uint8_t* b, size_t n) { uint32_t c = ~0u; for (size_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xEDB88320u : c >> 1; } return ~c; }
static uint16_t ipsum(const uint8_t* h) { uint32_t s = 0; for (int i = 0; i < 20; i += 2) s += h[i] << 8 | h[i + 1]; while (s >> 16) s = (s & 0xFFFF) + (s >> 16); return ~s; }
static const uint8_t HM[6] = {0xAA, 0xBB, 0xCC, 1, 2, 3}, FM[6] = {2, 0x4B, 0x55, 0x35, 0x50, 0x86}, HI[4] = {192, 168, 246, 1}, FI[4] = {10, 10, 23, 246};
static V payload(uint8_t type, uint8_t sub, uint16_t seq, uint32_t lba, uint32_t fl, const V& pl = {}) { return CdHost::packet(type, sub, seq, lba, fl, pl); }
struct Fr { uint64_t at; V b; bool bad; }; static std::deque<Fr> to_fpga; static V rx_cur, tx_cur; static size_t rx_pos = 0; static int rx_gap = 0; static bool tx_was = false; static uint64_t c_lost = 0, c_dup = 0;
static void send(const V& u, uint64_t delay) {                                  // a UDP payload to the FPGA
  V b(42 + u.size(), 0); std::memcpy(&b[0], FM, 6); std::memcpy(&b[6], HM, 6); b[12] = 8; uint16_t ul = 8 + u.size(), il = ul + 20; b[14] = 0x45; b[16] = il >> 8; b[17] = il; b[20] = 0x40; b[22] = 64; b[23] = 17;
  std::memcpy(&b[26], HI, 4); std::memcpy(&b[30], FI, 4); uint16_t c = ipsum(&b[14]); b[24] = c >> 8; b[25] = c; b[34] = b[36] = 0x21; b[35] = b[37] = 0xCA; b[38] = ul >> 8; b[39] = ul; std::memcpy(&b[42], u.data(), u.size());
  bool dmg = false; if ((int)(rnd() % 1000) < loss) { c_lost++; if (one_in(2)) return; dmg = true; b[14 + rnd() % (b.size() - 14)] ^= 1 << rnd() % 8; }
  uint64_t at = t + delay; if (!to_fpga.empty() && at < to_fpga.back().at) at = to_fpga.back().at; to_fpga.push_back({at, b, dmg});
  if (to_fpga.size() > 1 && (int)(rnd() % 1000) < loss) { std::swap(to_fpga.back().b, to_fpga[to_fpga.size() - 2].b); std::swap(to_fpga.back().bad, to_fpga[to_fpga.size() - 2].bad); }
  if ((int)(rnd() % 1000) < loss) { to_fpga.push_back(to_fpga.back()); c_dup++; }
}

// ---------------------------------------------------------------------------- host: the disk
static Sec image_sector(uint32_t id, uint32_t lba) { Sec s; uint64_t h = (uint64_t)id * 0x9E3779B97F4A7C15ULL ^ (lba * 0xD6E8FEB86659FD93ULL); for (int i = 0; i < 512; i++) { if (i % 8 == 0) { h ^= h >> 31; h *= 0xBF58476D1CE4E5B9ULL; } s[i] = h >> 8 * (i % 8); } return s; }
static const uint32_t DISK = 0x51230007, SECTORS = 0x400000 + 4096, CD = 1u << 27, SMALL = 3u << 26, SMALL_BYTES = SMALL | 1u << 20;
static std::map<uint32_t, Sec> cow; static uint16_t h_next = 0; static int h_tail = -1; static bool cd_there = true; static uint64_t info_at = 0, ack_at = 0;
static Sec disk_get(uint32_t l) { auto i = cow.find(l); return i != cow.end() ? i->second : image_sector(DISK, l); }
static void numbers(uint16_t f) { if (h_tail < 0 || (f != h_tail && ((int16_t)(f - h_next) > 0 || (int16_t)(f - h_tail) < 0))) h_next = f; h_tail = f; }     // of the writes: they begin anywhere (as ku5_server.py)
static uint64_t late() { return one_in(30) ? 60000000 + rnd() % 120000000 : 1000000 + rnd() % 8000000; }
static void disk_piece(uint32_t lba, bool rep, uint64_t dl) { lba &= ~1u; if (lba + 1 >= SECTORS) return; V p(1024); Sec a = disk_get(lba), b = disk_get(lba + 1); std::memcpy(&p[0], a.data(), 512); std::memcpy(&p[512], b.data(), 512); send(payload(6, rep, rnd(), lba, DISK << 16 | h_next, p), dl); }

// ---------------------------------------------------------------------------- host: the CD-ROM drive
// The model: command C0 says what the answer is: 1 bit 0 CHECK CONDITION, bit 1 data to the drive; 2-4 bytes; 5 sense key; 6-9 sector; 10-11 any number.
static uint16_t med = 0x1234; static std::vector<uint16_t> med_ans = {0};      // (the FPGA has one of these: the answer to a command that was given up may have come)
static static std::map<std::pair<uint16_t, uint32_t>, V> small_data; static uint32_t small_at = 0; static bool cd_ready = true; static int m_key = 0, m_asc = 0, m_news = 0;
static V last_cmd, last_ans; static uint64_t c_cmd = 0, c_again = 0, c_want = 0; static uint8_t cmd_no = 0; static bool rst_due = false;      // (the drive was reset, the host has not been told)
static V cd_bytes(uint16_t m, uint32_t lba, uint32_t n) { V o; for (uint32_t i = 0; o.size() < n; i++) { Sec s = image_sector(0xCD000000u | m, lba + i); o.insert(o.end(), s.begin(), s.end()); } o.resize(n); return o; }
static void cd_piece(uint16_t m, uint32_t lba, uint64_t dl) {
  lba &= ~1u; V p; auto i = small_data.find({m, lba}); if (i != small_data.end()) p = i->second; else p = cd_bytes(m, lba, 1024); p.resize(1024, 0); send(payload(6, 1, rnd(), lba, (uint32_t)rnd() << 16 | m, p), dl);
}
static V mini(const uint8_t* c) {                                               // the few real commands of a BIOS: the answer in the form of command C0, data in small_data
  auto fail = [&](int k, int a) { m_key = k; m_asc = a; V r(12, 0); r[0] = 0xC0; r[1] = 1; r[5] = k; return r; };
  auto give = [&](V x, uint32_t limit) { if (x.size() > limit) x.resize(limit); V r(12, 0); r[0] = 0xC0; uint32_t n = x.size(), lba = SMALL_BYTES + 2 * small_at++; small_data[{med, lba}] = x; r[2] = n >> 16; r[3] = n >> 8; r[4] = n; for (int i = 0; i < 4; i++) r[6 + i] = lba >> (24 - 8 * i); return r; };
  uint32_t lba = c[2] << 24 | c[3] << 16 | c[4] << 8 | c[5];
  if (c[0] == 0x03) { V s(18, 0); s[0] = 0x70; s[2] = m_key; s[7] = 10; s[12] = m_asc; m_key = m_asc = 0; return give(s, c[4]); }
  if (c[0] == 0x12) { V s(36, ' '); const uint8_t h[8] = {5, 0x80, 0, 0x21, 31, 0, 0, 0}; std::memcpy(&s[0], h, 8); std::memcpy(&s[8], "KU5P    CD-ROM DRIVE    1.0 ", 28); return give(s, c[4]); }
  if (m_news) { m_news--; return m_news ? fail(2, 0x3A) : fail(6, 0x28); }
  if (!cd_ready) return fail(2, 0x3A);
  if (c[0] == 0x00) { V r(12, 0); r[0] = 0xC0; return r; }
  if (c[0] == 0x25) { const uint8_t s[8] = {0, 0, 0x7F, 0xFF, 0, 0, 8, 0}; return give(V(s, s + 8), 8); }
  if (c[0] == 0x28) { V r(12, 0); r[0] = 0xC0; uint32_t n = (c[7] << 8 | c[8]) * 2048, s = CD | lba * 4; r[2] = n >> 16; r[3] = n >> 8; r[4] = n; for (int i = 0; i < 4; i++) r[6 + i] = s >> (24 - 8 * i); return r; }
  return fail(5, 0x20);
}
static CdHost py;                                                               // the program, if there is one
static void cd_command(uint8_t sub, uint16_t seq, const uint8_t* c) {
  uint16_t lim, lm; std::memcpy(&lim, c + 12, 2); std::memcpy(&lm, c + 14, 2); V key(c, c + 12); key.push_back(seq); uint64_t dl = late(); (void)lim;
  if (py.on()) { V q = payload(0x21, sub, seq, 0, 0, V(c, c + 16)); int i = 0; for (auto& x : py.ask(q)) { send(x, dl + 1000000ull * i++ / 100); } c_cmd++; return; }
  EXPECT(std::count(med_ans.begin(), med_ans.end(), lm), "command %d: medium of the last answer %04x, not %04x", seq, lm, med_ans.back());
  if (key == last_cmd) { c_again++; send(last_ans, dl); return; }
  EXPECT((uint8_t)(seq - cmd_no - 1) < 20, "number of the command %d after %d", seq, cmd_no); cmd_no = seq; last_cmd = key; c_cmd++; if (sub & 1) rst_due = false;
  V r = c[0] == 0xC0 ? key : mini(c); uint32_t n = r[2] << 16 | r[3] << 8 | r[4], lba = r[6] << 24 | r[7] << 16 | r[8] << 8 | r[9]; bool chk = r[1] & 1, out = r[1] & 2;
  V a(12, 0); a[0] = chk ? 2 : 0; a[1] = chk ? r[5] : 0; if (!chk) std::memcpy(&a[4], &n, 4); std::memcpy(&a[8], &med, 2); a[2] = 0x5A; a[10] = 0x77; med_ans.push_back(med); last_ans = payload(0x13, rnd(), seq, chk || out || !n ? rnd() % CD : lba, rnd(), a);
  std::vector<uint32_t> P; if (!chk && !out) for (uint32_t l = lba & ~1u; l < lba + (n + 511) / 512; l += 2) P.push_back(l); int how = rnd() % 5; if (how == 1) std::reverse(P.begin(), P.end()); size_t first = how == 2 ? 0 : std::min<size_t>(P.size(), 4);
  if (how != 3) for (size_t i = 0; i < first; i++) cd_piece(med, P[i], dl); send(last_ans, dl); if (how != 3) for (size_t i = first; i < P.size(); i++) cd_piece(med, P[i], dl);
  if (how == 3 && !P.empty() && one_in(2)) cd_piece(med - 1, P[0], dl + 1000000 + rnd() % 4000000);        // (late, from the disc before: the PC asks for this sector now, but of the new one)
}
static void host_frame(const V& f) {
  if (f[13] != 0 || ipsum(&f[14]) || std::memcmp(&f[42], "KU5P", 4)) { bad("IP header"); return; }
  uint16_t ul = f[38] << 8 | f[39]; if ((int)(rnd() % 1000) < loss) { c_lost++; return; }
  uint8_t type = f[46], sub = f[47]; uint16_t seq; uint32_t lba, fl; std::memcpy(&seq, &f[48], 2); std::memcpy(&lba, &f[50], 4); std::memcpy(&fl, &f[54], 4); uint64_t dl = late();
  if (type == 1 && lba & CD) {
    c_want++; EXPECT(fl >> 16 == (DISK & 0xFFFF), "request for the CD: disk number %x", fl >> 16);
    if (py.on()) { int i = 0; for (auto& x : py.ask(V(f.begin() + 42, f.begin() + 58))) send(x, dl + 1000000ull * i++ / 100); }
    else { cd_piece(fl, lba, dl); for (int i = rnd() % 6; i > 0; i--) if (lba < SMALL) cd_piece(fl, lba + 2 * i, dl); }
  } else if (type == 1) { numbers(fl); disk_piece(lba, true, dl); for (int i = rnd() % 8; i > 0; i--) disk_piece(lba + 2 * i, one_in(2), dl); }
  else if (type == 3) { if (lba & CD) bad("a write to the CD"); numbers(fl); if (seq == h_next) { Sec s; std::memcpy(s.data(), &f[58], 512); cow[lba] = s; h_next++; } if (!ack_at) ack_at = t + dl / 4; }
  else if (type == 0x21) { if (ul != 24 + 16) bad("command of %d bytes", ul); EXPECT((sub & 0xFE) == 2 && lba == 0 && fl == 0, "header of a command"); cd_command(sub, seq, &f[58]); }
  else if (type != 0x41 && type != 0x20) bad("packet of type %02x", type);
}
static void host_tick() {
  if (ack_at && t >= ack_at) { ack_at = 0; send(payload(7, 0, h_next, 0, DISK << 16 | h_next), 0); }
  if (t >= info_at) { info_at = t + 200000000; send(payload(5, cd_there, 0, SECTORS, DISK), 0); }
}

// ---------------------------------------------------------------------------- clocks
static int irqs = 0; static bool irq_was = false; static uint64_t c_soc = 0;
static int bomb_state = -1, bomb_wait = 0; static bool boom = false;            // something happens when the drive has been in this state for a while
static void gmii_edge() {
  if (rx_gap) { rx_gap--; d->gmii_rx_dv = 0; }
  else if (rx_cur.empty() && !to_fpga.empty() && to_fpga.front().at <= t) {
    V b = to_fpga.front().b; bool dmg = to_fpga.front().bad; to_fpga.pop_front(); if (b.size() < 60) b.resize(60, 0); uint32_t c = crc32(b.data(), b.size()); if (dmg) c ^= 0x1000;
    rx_cur.assign(7, 0x55); rx_cur.push_back(0xD5); rx_cur.insert(rx_cur.end(), b.begin(), b.end()); for (int i = 0; i < 4; i++) rx_cur.push_back(c >> 8 * i); rx_pos = 0;
  }
  if (!rx_cur.empty()) { d->gmii_rx_dv = 1; d->gmii_rxd = rx_cur[rx_pos++]; if (rx_pos == rx_cur.size()) { rx_cur.clear(); rx_gap = 12; } } else d->gmii_rx_dv = 0;
  bool en = d->gmii_tx_en; if (en) tx_cur.push_back(d->gmii_txd);
  else if (tx_was) { V b(tx_cur.begin() + 8, tx_cur.end() - 4); uint32_t c = crc32(b.data(), b.size()), w; std::memcpy(&w, &tx_cur[tx_cur.size() - 4], 4); if (c != w || tx_cur.size() < 72) bad("frame of the FPGA: %zu bytes, CRC %s", tx_cur.size(), c == w ? "right" : "wrong"); tx_cur.clear(); host_frame(b); }
  tx_was = en; host_tick(); d->gmii_clk = 1; d->eval();
}
static void soc_edge() {
  c_soc++; d->soc_clk = 1; d->eval(); if (d->irq && !irq_was) irqs++; irq_was = d->irq;
  if (bomb_state >= 0 && !d->soc_rst && d->cd_st == bomb_state && --bomb_wait <= 0) { bomb_state = -1; boom = true; }
}
static uint64_t nx_s = 3050, nx_u = 2000, nx_g = 4000;
static uint64_t t_max = ~0ull;                                                  // a program that hangs, too, comes to an end
static bool step() {                                                            // true after a rising edge of the PC's clock
  if (t > t_max) { t_max = ~0ull; bad("no end"); finish(); }
  if (nx_u <= nx_s && nx_u <= nx_g) { t = nx_u; nx_u += 2000; if (!d->ui_clk) { if (!d->ui_rst) ui_sample(); d->ui_clk = 1; d->eval(); ui_drive(); d->eval(); } else { d->ui_clk = 0; d->eval(); } }
  else if (nx_s <= nx_g) { t = nx_s; nx_s += 3050; if (!d->soc_clk) { soc_edge(); return true; } d->soc_clk = 0; d->eval(); }
  else { t = nx_g; nx_g += 4000; if (!d->gmii_clk) gmii_edge(); else { d->gmii_clk = 0; d->eval(); } }
  return false;
}
static void tick(int n = 1) { while (n-- > 0) while (!step()) {} }
static void us(double x) { uint64_t e = t + (uint64_t)(x * 1e6); while (t < e) step(); }

// ---------------------------------------------------------------------------- the PC: IN, OUT
enum { DATA = 0x1F0, ERR, SC, SN, CL, CH, DH, STAT, ALT = 0x3F6 }; enum { BSY = 0x80, DRDY = 0x40, DRQ = 8, CHK = 1 };
static int trace = 0;                                                            // KU5_TRACE=1: every access but the data port, 2: these, too
struct Boom {}; static bool boom_hard = false; static int gaps = 20;             // (a reset of the PC does not wait for an instruction, anything else does)
static uint32_t io(bool wr, int port, int w, uint32_t v = 0) {
  if (boom) throw Boom(); d->io_req = 1; d->io_wr = wr; d->io_port = port; d->io_width = w; d->io_wdata = v; uint64_t t0 = t;
  do { tick(); if (boom && boom_hard) { d->io_req = 0; throw Boom(); } if (t - t0 > 40000000000ull) { bad("the PC hangs at port %x, state %d", port, d->cd_st); finish(); } } while (!d->io_ack);
  uint32_t r = d->io_rdata; if (trace && (port != DATA || trace > 1)) std::printf("%.3f %s %03x %0*x  state %d irq %d%s\n", t / 1e6, wr ? "out" : "in ", port, 2 << w, wr ? v : r, d->cd_st, d->irq, d->cd_sel ? "" : " (disk)"); if (one_in(2)) tick(); d->io_req = 0; d->io_wr = 0; if (gaps && !one_in(3)) tick(rnd() % gaps); if (boom) throw Boom(); return w == 2 ? r : w ? r & 0xFFFF : r & 0xFF;
}
static uint8_t inb(int p) { return io(false, p, 0); }
static void outb(int p, int v) { io(true, p, 0, v); if ((p == ALT && v & 4) || (p == STAT && (v & 0xFF) == 8 && d->cd_sel)) rst_due = true; }
static uint8_t wait_for(int mask, int val, int port, double limit_us = 20000) { uint64_t e = t + (uint64_t)(limit_us * 1e6); uint8_t s; while (((s = inb(port)) & mask) != val) if (t > e) { bad("status %02x instead of %02x (mask %02x), state %d", s, val, mask, d->cd_st); finish(); } return s; }
static void wait_irq(double limit_us = 40000) { uint64_t e = t + (uint64_t)(limit_us * 1e6); while (!d->irq) { tick(); if (boom) throw Boom(); if (t > e) { bad("no interrupt, state %d", d->cd_st); finish(); } } if (gaps) tick(rnd() % (gaps * 3)); }
static void put_words(const uint8_t* p, int n, bool w32) { for (int i = 0; i < n;) if (w32 && n - i >= 4) { uint32_t v; std::memcpy(&v, p + i, 4); io(true, DATA, 2, v); i += 4; } else { io(true, DATA, 1, p[i] | p[i + 1] << 8); i += 2; } }
static bool one_only = false;                                                   // the request for this block has been taken: no other one may come
static V get_bytes(int n, bool w32) { V o; while ((int)o.size() < n) { if (one_only && d->pic_int) { bad("a second IRQ14 for the same block"); one_only = false; } int w = w32 && n - (int)o.size() >= 4 ? 2 : 1; uint32_t v = io(false, DATA, w); for (int k = 0; k < (w == 2 ? 4 : 2); k++) o.push_back(v >> 8 * k); } o.resize(n); return o; }

// ---------------------------------------------------------------------------- the interrupt controllers, and how Windows 98 uses them
static uint64_t c_irq14 = 0; static uint8_t disk_drq = 0;                        // (the disk waits for data)
static void pic_out(bool slave, int a0, int v) { d->pic_wr = 1; d->pic_slave = slave; d->pic_a0 = a0; d->pic_d = v; tick(); d->pic_wr = 0; tick(); }
static void pic_init() { for (int s = 0; s < 2; s++) { pic_out(s, 0, 0x11); pic_out(s, 1, s ? 0x70 : 8); pic_out(s, 1, s ? 2 : 4); pic_out(s, 1, 1); pic_out(s, 1, s ? 0xBF : 0xFB); } }
static void eoi() { pic_out(true, 0, 0x20); pic_out(false, 0, 0x20); }
static void quiet(int clocks, const char* what) { for (int i = 0; i < clocks; i++) { if (d->pic_int) { bad("IRQ14 %s", what); return; } tick(); } }
static void irq14(const char* what) {                                           // interrupts are on now: the request has to come, or is there already
  tick(8);                                                                       // (OUT, STI and one instruction more: until then a request that was dropped has gone through both controllers)
  uint64_t e = t + 40000000000ull; while (!d->pic_int) { tick(); if (boom) throw Boom(); if (t > e) { bad("no IRQ14 (%s), state %d, line %d, interrupt controllers %08x", what, d->cd_st, d->irq, d->pic_st); finish(); } }
  EXPECT(d->pic_vec == 0x76, "vector %02x", d->pic_vec); d->pic_ack = 1; tick(); d->pic_ack = 0; c_irq14++; tick(rnd() % 30); uint8_t s = inb(ALT); EXPECT(!(s & BSY), "IRQ14 (%s) while the drive is busy: %02x", what, s);
  eoi();
}
static void back_to_back() { int g = gaps; gaps = 0; for (int n = one_in(4) ? 0 : one_in(3) ? rnd() % 400 : rnd() % 12; n > 0; n--) inb(STAT); gaps = g; }
static void other_and_back() { if (!one_in(3)) return; tick(rnd() % 300); outb(DH, 0xA0); tick(8); EXPECT(!(d->cd_irq && d->pic_int), "a request of a device that is not selected"); for (int i = rnd() % 3; i >= 0; i--) { uint8_t s = inb(one_in(2) ? ALT : STAT); EXPECT((s & (BSY | DRDY | DRQ)) == (DRDY | disk_drq), "the disk says %02x", s); } tick(rnd() % 300); outb(DH, 0xB0); }

// ---------------------------------------------------------------------------- the disk
static std::unordered_map<uint32_t, Sec> truth; static uint64_t c_rd = 0, c_wr = 0;
static Sec disk_truth(uint32_t l) { auto i = truth.find(l); return i != truth.end() ? i->second : image_sector(DISK, l); }
static void disk_io() {
  uint32_t lba = (one_in(3) ? 0 : (one_in(2) ? 4u : 6u) << 19) + rnd() % 3000; int n = one_in(4) ? 1 + rnd() % 16 : 1 + rnd() % 3; bool wr = one_in(3), multi = one_in(2), w32 = one_in(2), ien = one_in(2); where = "disk";
  outb(ALT, ien ? 8 : 10); outb(DH, 0xE0 | lba >> 24); wait_for(BSY | DRQ, 0, ALT); outb(SC, n); outb(SN, lba); outb(CL, lba >> 8); outb(CH, lba >> 16); if (d->irq) inb(STAT); irqs = 0; outb(STAT, wr ? (multi ? 0xC5 : 0x30) : (multi ? 0xC4 : 0x20));
  for (int i = 0; i < n; i++) {
    if (wr) { wait_for(BSY | DRQ, DRQ, STAT); Sec s; for (auto& x : s) x = rnd(); truth[lba + i] = s; put_words(s.data(), 512, w32); c_wr++; }
    else { if (ien && (!multi || i == 0)) wait_irq(); if (!multi || i == 0) { uint8_t s = wait_for(BSY | DRQ, DRQ, STAT); EXPECT(!(s & CHK), "disk: error"); } V b = get_bytes(512, w32); Sec e = disk_truth(lba + i); EXPECT(!std::memcmp(b.data(), e.data(), 512), "disk: sector %x is wrong", lba + i); c_rd++; }
  }
  uint8_t s = wait_for(BSY, 0, STAT); EXPECT((s & (DRQ | CHK | DRDY)) == DRDY, "disk: status %02x at the end", s);
}

// ---------------------------------------------------------------------------- the drive: a packet, everything is checked
static uint64_t c_blocks = 0, c_bytes = 0;
static uint64_t c_peek = 0;
static void peek(int n) { if (!one_in(n)) return; c_peek++; outb(DH, 0xA0); uint8_t s = inb(one_in(2) ? ALT : STAT); EXPECT((s & (BSY | DRDY | DRQ)) == (DRDY | disk_drq), "the disk says %02x", s); outb(DH, 0xB0); irqs = d->irq; }     // a look at the other device in the middle of everything
struct Res { bool chk; int key; V data; int blocks; };
static bool again = false;                                                      // PACKET although the drive waits for the bytes of the last one
struct Cmd { uint8_t c[12]; int limit; bool ien, w32; bool out; int n; };        // n: bytes that have to come (-1: not known)
static Res packet(const Cmd& q, bool win = false) {                             // win: with IRQ14, as described above
  Res r{false, 0, {}, 0}; int lim = q.limit < 2 ? 2048 : std::min(q.limit, 2048), left = q.n;
  outb(ALT, q.ien || win ? 8 : 10); outb(DH, 0xB0 | rnd() % 16 | (one_in(2) ? 0x40 : 0)); if (!again) wait_for(BSY | DRQ, 0, one_in(2) ? ALT : STAT); if (one_in(4)) inb(STAT);
  outb(ERR, 0); outb(SC, rnd()); outb(SN, rnd()); outb(CL, q.limit); outb(CH, q.limit >> 8); irqs = 0; outb(STAT, 0xA0);
  uint8_t s = wait_for(BSY, 0, one_in(2) ? ALT : STAT); EXPECT((s & (DRQ | CHK | DRDY)) == (DRQ | DRDY), "status %02x before the packet", s); EXPECT((inb(SC) & 7) == 1, "interrupt reason before the packet"); EXPECT(irqs == 0, "interrupt before the packet");
  if (win) { tick(8); quiet(one_in(2) ? 1 : 200, "of an earlier command, before the packet"); }
  put_words(q.c, 12, q.w32 && !win);
  for (;;) {
    if (win) { back_to_back(); other_and_back(); if (one_in(4)) back_to_back(); irq14("block or end"); s = inb(STAT); EXPECT(!(s & BSY), "BSY after IRQ14"); }
    else { peek(4); for (uint64_t e = t + 40000000000ull; q.ien ? !d->irq : inb(ALT) & BSY;) { tick(); if (boom) throw Boom(); peek(400); if (t > e) { bad("nothing happens, state %d", d->cd_st); finish(); } } }
    if (win) {} else if (q.ien) { wait_irq(); EXPECT(irqs == 1, "%d interrupts", irqs); if (one_in(3)) { s = inb(ALT); EXPECT(!(s & BSY) && d->irq, "alternate status %02x, interrupt %d", s, d->irq); } s = inb(STAT); EXPECT(!(s & BSY), "BSY after the interrupt"); EXPECT(!d->irq, "the interrupt stays after the status was read"); irqs = 0; }
    else { s = wait_for(BSY, 0, STAT); EXPECT(!d->irq, "interrupt with nIEN"); }
    uint8_t ir = inb(SC) & 7; EXPECT(s & DRDY, "status %02x without DRDY", s);
    if (!(s & DRQ)) { EXPECT(ir == 3, "interrupt reason %d at the end", ir); r.chk = s & CHK; r.key = inb(ERR); EXPECT(r.chk || r.key == 0, "error register %02x without CHK", r.key); r.key >>= 4; break; }
    int n = inb(CL) | inb(CH) << 8; r.blocks++; c_blocks++; c_bytes += n; EXPECT(!(s & CHK), "CHK with data"); EXPECT(ir == (q.out ? 0 : 2), "interrupt reason %d with data", ir); EXPECT(n > 0 && n <= lim, "block of %d bytes, limit %d", n, lim);
    if (left > lim) lim = lim < 4 ? 2 : lim & ~3;                               // (more than one block: whole doublewords)
    if (q.n >= 0) { EXPECT(n == std::min(left, lim), "block of %d bytes, limit %d, left %d", n, lim, left); left -= n; }
    if (!win) peek(8);
    one_only = win;
    if (q.out) { V x(n + 1); for (auto& y : x) y = rnd(); put_words(x.data(), (n + 1) & ~1, q.w32); r.data.insert(r.data.end(), x.begin(), x.begin() + n); } else { V x = get_bytes(n, q.w32); r.data.insert(r.data.end(), x.begin(), x.end()); }
    one_only = false;
    if (one_in(3)) { s = inb(ALT); EXPECT((s & BSY) || (s & DRQ ? left != 0 : 1), "status %02x after a block", s); }
  }
  EXPECT(!rst_due || py.on(), "the host does not know of the reset"); if (q.n >= 0) EXPECT(left == 0, "%d bytes are missing", left); if (win) quiet(300, "after the end of the command"); else { tick(20); EXPECT(irqs == 0 && !d->irq, "one interrupt more"); } return r;
}
static Cmd c_test(int n, uint32_t lba, bool chk, bool out, int key) { Cmd q{}; q.c[0] = 0xC0; q.c[1] = chk | out << 1; q.c[2] = n >> 16; q.c[3] = n >> 8; q.c[4] = n; q.c[5] = key; for (int i = 0; i < 4; i++) q.c[6 + i] = lba >> (24 - 8 * i); q.c[10] = rnd(); q.c[11] = rnd(); q.n = chk ? 0 : n; q.out = out; return q; }
static int any_limit() { static const int L[] = {0xFFFF, 0xFFFE, 0xFFF0, 0x8000, 0x0800, 0x0800, 0x0200, 0, 2, 12, 36, 510, 514, 1000, 1023, 2046, 2047, 2049, 0x0A00}; return one_in(4) ? 2 + rnd() % 3000 : L[rnd() % (sizeof L / sizeof *L)]; }
static void random_packet() {
  where = "packet"; if (one_in(12)) med++;                                      // another disc
  int k = rnd() % 10, n = k < 2 ? 0 : k < 5 ? 1 + rnd() % 100 : k < 9 ? (1 + rnd() % 4) * 2048 : one_in(3) ? 1 + rnd() % 70000 : 1 + rnd() % 9000; bool chk = one_in(6), out = one_in(8); if (out && n > 500) n = 1 + rnd() % 500;
  uint32_t lba = CD | (one_in(5) ? SMALL : 0) | (rnd() % 700 * (one_in(4) ? 1 : 4)); Cmd q = c_test(n, lba, chk, out, 1 + rnd() % 15); q.limit = any_limit(); if (n / (q.limit ? q.limit : 1) > 40) q.limit = 0x800; q.ien = one_in(2); q.w32 = one_in(3);
  uint16_t m = med; Res r = packet(q, one_in(3)); EXPECT(r.chk == chk && r.key == (chk ? q.c[5] : 0), "result %d, key %x instead of %d, %x", r.chk, r.key, chk, q.c[5]); med_ans = {m};
  if (!chk && !out) { V e = cd_bytes(m, lba, n); EXPECT(r.data == e, "wrong data: %d bytes of sector %x, medium %04x, limit %d", n, lba, m, q.limit); }
}

// a command is given up while its packet is on the wire (0.7 us), the next one follows as fast as the bus allows: the host must never see a mixture
static void given_up() {
  where = "given up on the wire"; int g = gaps; gaps = 0; uint16_t m = med; Cmd q = c_test(2048, CD | rnd() % 800 * 4, false, false, 0); outb(ALT, 10); outb(DH, 0xB0); wait_for(BSY | DRQ, 0, STAT); outb(ERR, 0); outb(CL, 0); outb(CH, 8); outb(STAT, 0xA0); wait_for(BSY | DRQ, DRQ, STAT);
  put_words(q.c, 12, true); tick(rnd() % 160); if (one_in(2)) outb(STAT, 8); else { outb(ALT, 14); outb(ALT, 10); outb(DH, 0xB0); } med_ans.push_back(m); random_packet(); gaps = g;
}

// a write to the disk is given up in the middle of a sector, without a reset, and the PC sends packets and data to the drive: nothing of that may reach the
// disk. (The controller before the drive knows only one data port, so it is not compared here; SRST makes both equal again.)
static void write_given_up() {
  where = "write given up"; d->cmp_on = 0; uint32_t lba = 9000 + rnd() % 64; outb(ALT, 10); outb(DH, 0xE0); wait_for(BSY | DRQ, 0, ALT); outb(SC, 1); outb(SN, lba); outb(CL, lba >> 8); outb(CH, 0); outb(STAT, 0x30); wait_for(BSY | DRQ, DRQ, STAT);
  V x(512, 0x5A); put_words(x.data(), 2 * (rnd() % 250), false); disk_drq = DRQ; uint16_t m = med; for (int i = 0; i < 3; i++) { Cmd q = c_test(200 + rnd() % 300, 0, false, true, 0); q.limit = 0x800; q.ien = one_in(2); q.w32 = one_in(2); packet(q, one_in(2)); }
  med_ans = {m}; outb(ALT, 10); outb(DH, 0xE0); uint8_t s = inb(ALT); EXPECT((s & (BSY | DRQ)) == DRQ, "the disk does not wait for its data any more: %02x", s); disk_drq = 0; outb(ALT, 14); outb(ALT, 10); tick(50); d->cmp_on = 1;
}

// ---------------------------------------------------------------------------- sequences of known programs
static void signature(const char* after, bool other = false) {                  // (other: DEVICE RESET leaves the status of the disk alone)
  uint8_t a = inb(SC), b = inb(SN), c = inb(CL), e = inb(CH), s = inb(ALT); EXPECT(a == 1 && b == 1 && c == 0x14 && e == 0xEB, "%s: signature %02x %02x %02x %02x", after, a, b, c, e); EXPECT(other || s == 0, "%s: status %02x", after, s);
}
static void check_identify(const V& b, const char* who) {
  auto w = [&](int i) { return b[2 * i] | b[2 * i + 1] << 8; }; EXPECT(w(0) == 0x85C0, "%s: word 0 is %04x", who, w(0)); std::string m; for (int i = 27; i < 47; i++) { m += (char)b[2 * i + 1]; m += (char)b[2 * i]; }
  EXPECT(m == "KU5P-X86 CD-ROM DRIVE                   ", "%s: model \"%s\"", who, m.c_str()); EXPECT(w(49) & 0x200 && !(w(49) & 0x100) && w(80) & 0x10 && w(1) == 0 && w(60) == 0 && w(63) == 0 && w(88) == 0, "%s: capabilities", who);
}
static bool bochs_await(int what, int limit) {                                   // await_ide() of rombios.c: 0 !BSY, 1 !BSY and DRQ, 2 BSY; false: error or time
  inb(STAT); for (int i = 0; i < limit; i++) { uint8_t s = inb(STAT); if (what == 2 ? s & BSY : !(s & BSY) && (what == 0 || s & DRQ)) return true; if (s & CHK) return false; } return false;
}
static int bochs_detect(int dev, V* id) {                                        // ata_detect(): 0 nobody, 1 unknown, 2 ATA, 3 ATAPI
  int dh = dev ? 0xB0 : 0xA0, type = 0; outb(ALT, 8 | 2); outb(DH, dh); outb(SC, 0x55); outb(SN, 0xAA); outb(SC, 0xAA); outb(SN, 0x55); outb(SC, 0x55); outb(SN, 0xAA);
  if (inb(SC) == 0x55 && inb(SN) == 0xAA) {
    type = 1; outb(ALT, 8 | 2 | 4); EXPECT(bochs_await(2, 10), "BIOS: no BSY while SRST"); outb(ALT, 8 | 2); outb(DH, dh); if (inb(SC) == 1 && inb(SN) == 1) EXPECT(bochs_await(0, 100), "BIOS: BSY after SRST"); outb(ALT, 8); outb(DH, dh);
    if (inb(SC) == 1 && inb(SN) == 1) { int l = inb(CL), h = inb(CH), s = inb(STAT); if (l == 0x14 && h == 0xEB) type = 3; else if (!l && !h && s) type = 2; }
  }
  if (type >= 2) {                                                               // ata_cmd_data_io() with IDENTIFY (PACKET) DEVICE
    EXPECT(!(inb(STAT) & BSY), "BIOS: BSY"); outb(ALT, 8 | 2); outb(ERR, 0); outb(SC, 1); outb(SN, 0); outb(CL, 0); outb(CH, 0); outb(DH, dh); outb(STAT, type == 3 ? 0xA1 : 0xEC); EXPECT(bochs_await(1, 500), "BIOS: IDENTIFY"); uint8_t s = inb(STAT); EXPECT(!(s & CHK) && s & DRQ, "BIOS: IDENTIFY: status %02x", s);
    *id = get_bytes(512, false); bochs_await(0, 100); s = inb(STAT); EXPECT((s & (BSY | DRDY | DRQ | CHK)) == DRDY, "BIOS: status %02x after IDENTIFY", s); outb(ALT, 8);
  }
  return type;
}
static int bochs_packet(const uint8_t* c, uint32_t length, V* data) {            // ata_cmd_packet(): 0 good, 3 error, 4 not ready
  if (inb(STAT) & BSY) return 2; outb(ALT, 8 | 2); outb(ERR, 0); outb(SC, 0); outb(SN, 0); outb(CL, 0xF0); outb(CH, 0xFF); outb(DH, 0xB0); outb(STAT, 0xA0); bochs_await(1, 1000); uint8_t s = inb(STAT); if (s & CHK) return 3; if (!(s & DRQ)) return 4;
  put_words(c, 12, false); data->clear();
  if (!length) { bochs_await(0, 1000000); s = inb(STAT); }
  else for (int loops = 0;; loops++) {
    if (loops > 100) { bad("the BIOS hangs: status %02x", s); return 9; }
    if (!loops) { inb(ALT); bochs_await(1, 1000000); } else bochs_await(0, 1000000); s = inb(STAT); inb(SC); if ((inb(SC) & 7) == 3 && (s & (DRDY | CHK)) == DRDY) break; if (s & CHK) return 3;
    int n = inb(CL) | inb(CH) << 8; V x = get_bytes(n, n % 4 == 0); data->insert(data->end(), x.begin(), x.end());
  }
  if ((s & (BSY | DRDY | 0x20 | DRQ | CHK)) != DRDY) return 4; outb(ALT, 8); return 0;
}
static void seq_bochs() {
  where = "Bochs BIOS"; V id, x; int a = bochs_detect(0, &id), b = 0; EXPECT(a == 2 && id[0] == 0x40, "the disk is not found: %d", a); b = bochs_detect(1, &id); EXPECT(b == (cd_there ? 3 : 0), "the slave: %d", b); if (b != 3) return; check_identify(id, "BIOS");
  if (py.on()) return; const uint8_t cap[12] = {0x25}, sense[12] = {3, 0, 0, 0, 18}, rd[12] = {0x28, 0, 0, 0, 0, 0x11, 0, 0, 1};   // boot from the CD: atapi_is_ready(), the boot record
  cd_ready = false; EXPECT(bochs_packet(cap, 8, &x) == 3, "READ CAPACITY without a disc"); EXPECT(bochs_packet(sense, 18, &x) == 0 && x.size() == 18 && x[2] == 2 && x[12] == 0x3A, "REQUEST SENSE"); cd_ready = true;
  EXPECT(bochs_packet(cap, 8, &x) == 0 && x.size() == 8 && x[6] == 8, "READ CAPACITY"); EXPECT(bochs_packet(rd, 2048, &x) == 0 && x == cd_bytes(med, CD | 0x44, 2048), "READ(10)"); med_ans = {med};
}
static void seq_seabios() {                                                      // ata.c: ata_detect(), ata_atapi_process_op()
  where = "SeaBIOS"; auto idle = [&] { return wait_for(BSY, 0, STAT); };
  for (int s = 0; s < 2; s++) {
    int dh = s ? 0xB0 : 0xA0; idle(); outb(DH, dh); tick(70); idle(); outb(DH, dh); int r = inb(DH); outb(SC, 0x55); outb(SN, 0xAA); bool ok = inb(SC) == 0x55 && inb(SN) == 0xAA && r == dh; EXPECT(ok == (!s || cd_there), "device %d: registers", s); if (!ok) continue;
    if (!s) { outb(ALT, 8 | 2 | 4); us(5); outb(ALT, 8 | 2); idle(); outb(DH, 0xA0); outb(ALT, 8); }
    outb(ALT, 8 | 2); idle(); outb(DH, 0xA0 | s << 4); for (int p : {ERR, SC, SN, CL, CH}) outb(p, 0); outb(STAT, 0xA1); tick(70); uint8_t q = idle(); if (!s) { EXPECT(q & CHK, "the disk took IDENTIFY PACKET DEVICE"); outb(ALT, 8); continue; }
    EXPECT(!(q & CHK) && q & DRQ, "IDENTIFY PACKET DEVICE: %02x", q); V id = get_bytes(512, one_in(2)); inb(ALT); q = idle(); EXPECT(!(q & (DRQ | CHK)), "status %02x at the end", q); check_identify(id, "SeaBIOS"); outb(ALT, 8);
    if (py.on()) continue;
    for (int k = 0; k < 3; k++) {                                                // 2048 bytes a block without a look at the byte count
      int n = 1 + rnd() % 4; uint32_t lba = rnd() % 200; const uint8_t c[12] = {0x28, 0, 0, 0, 0, (uint8_t)lba, 0, 0, (uint8_t)n}; outb(ALT, 8 | 2); idle(); inb(DH); outb(DH, 0xB0); outb(ERR, 0); outb(SC, 0); outb(SN, 0); outb(CL, 0); outb(CH, 8); outb(STAT, 0xA0); tick(70); q = idle(); EXPECT(q & DRQ, "no DRQ for the packet");
      put_words(c, 12, false); inb(ALT); q = idle(); V x; for (int i = 0; i < n; i++) { EXPECT((q & (BSY | DRQ | CHK)) == DRQ, "status %02x before block %d", q, i); V y = get_bytes(2048, one_in(2)); x.insert(x.end(), y.begin(), y.end()); inb(ALT); q = idle(); } EXPECT(!(q & (BSY | DRQ | CHK)), "status %02x at the end", q); EXPECT(x == cd_bytes(med, CD | lba * 4, n * 2048), "data"); med_ans = {med}; outb(ALT, 8);
    }
  }
}
static void soft_reset() { inb(STAT); outb(DH, 0xB0); tick(100); inb(STAT); outb(STAT, 0x08); wait_for(BSY, 0, STAT); outb(DH, 0xB0); wait_for(BSY, 0, ALT); }
static void seq_nt() {                                                           // atapi.sys, uniata: soft reset, signature, IDENTIFY of both kinds, packets with interrupts
  where = "atapi.sys"; outb(ALT, 8); soft_reset(); int l = inb(CL), h = inb(CH); EXPECT((l == 0x14 && h == 0xEB) == cd_there, "signature after DEVICE RESET: %02x %02x", l, h); if (!cd_there) return; signature("DEVICE RESET"); EXPECT(!d->irq, "interrupt after DEVICE RESET");
  outb(CH, 2); outb(CL, 0); outb(STAT, 0xEC); uint8_t s = wait_for(BSY, 0, ALT); EXPECT(s & CHK && !(s & DRQ), "IDENTIFY DEVICE: status %02x", s); EXPECT(inb(ERR) == 4 && inb(CL) == 0x14 && inb(CH) == 0xEB, "IDENTIFY DEVICE: abort with signature"); wait_irq(10); inb(STAT); EXPECT(!d->irq, "interrupt stays");
  outb(CH, 2); outb(CL, 0); irqs = 0; outb(STAT, 0xA1); s = wait_for(BSY | DRQ, DRQ, ALT); wait_irq(10); EXPECT(irqs == 1, "interrupt of IDENTIFY"); inb(STAT); V id = get_bytes(512, false); check_identify(id, "atapi.sys"); s = inb(ALT); EXPECT((s & (BSY | DRQ | CHK)) == 0 && s & DRDY, "status %02x after the data", s); inb(STAT); tick(50); EXPECT(irqs == 1, "interrupt after the data of IDENTIFY");
  if (py.on()) return; const uint8_t inq[12] = {0x12, 0, 0, 0, 36}; Cmd q{}; std::memcpy(q.c, inq, 12); q.limit = 36; q.ien = true; q.n = 36; Res r = packet(q); EXPECT(!r.chk && r.blocks == 1 && !std::memcmp(&r.data[8], "KU5P    CD-ROM DRIVE", 20), "INQUIRY"); med_ans = {med};
  for (int n : {18, 17, 2, 1, 30, 2046}) { Cmd s = c_test(n, SMALL + rnd() % 1000, false, false, 0); s.limit = n; s.ien = true; s.w32 = n & 2; r = packet(s); EXPECT(r.blocks == 1 && r.data == cd_bytes(med, s.c[6] << 24 | s.c[7] << 16 | s.c[8] << 8 | s.c[9], n), "%d bytes with a limit of %d: %d blocks", n, n, r.blocks); med_ans = {med}; }
  std::memset(q.c, 0, 12); q.limit = 0; q.n = 0; r = packet(q); EXPECT(!r.chk && r.blocks == 0, "TEST UNIT READY"); q.c[0] = 0xFE; r = packet(q); EXPECT(r.chk && r.key == 5, "unknown command"); med_ans = {med};
}
static void seq_linux() {                                                        // libata: SRST, registers, classification; ide-probe: DIAGNOSE; hdparm-like commands
  where = "libata"; outb(ALT, 8); for (int s = 0; s < 2; s++) { outb(DH, 0xA0 | s << 4); inb(ALT); tick(70); for (int k = 0; k < 2; k++) { outb(SC, 0x55); outb(SN, 0xAA); outb(SC, 0xAA); outb(SN, 0x55); outb(SC, 0x55); outb(SN, 0xAA); } bool ok = inb(SC) == 0x55 && inb(SN) == 0xAA; EXPECT(ok == (!s || cd_there), "device %d: %d", s, ok); }
  outb(ALT, 8); us(1); outb(ALT, 8 | 4); us(1); outb(ALT, 8); us(3); wait_for(BSY, 0, STAT); if (!cd_there) return; outb(DH, 0xB0); EXPECT(inb(SC) == 1 && inb(SN) == 1, "registers of device 1 after SRST"); wait_for(BSY, 0, STAT); EXPECT(inb(ERR) == 1, "diagnosis after SRST"); signature("SRST");
  outb(DH, 0xA0); EXPECT(inb(CL) == 0 && inb(CH) == 0 && inb(SC) == 1, "signature of the disk");
  where = "DIAGNOSE"; outb(DH, 0xB0); outb(SC, 0x77); outb(CL, 0x66); outb(DH, 0xA0); outb(STAT, 0x90); wait_irq(10); EXPECT(inb(STAT) == 0x50 && inb(ERR) == 1, "the disk"); outb(DH, 0xB0); signature("DIAGNOSE to the disk"); EXPECT(inb(ERR) == 1 && !d->irq, "the drive");
  outb(SC, 0x77); outb(CL, 0x66); outb(STAT, 0x90); wait_irq(10); inb(STAT); signature("DIAGNOSE to the drive"); EXPECT(inb(ERR) == 1, "diagnosis");
  where = "ATA commands"; outb(ERR, 3); outb(SC, 0x0C); outb(STAT, 0xEF); wait_irq(10); EXPECT(inb(STAT) == 0x50, "SET FEATURES"); outb(STAT, 0xE5); wait_irq(10); EXPECT(inb(STAT) == 0x50 && inb(SC) == 0xFF, "CHECK POWER MODE");
  for (int c : {0x00, 0x20, 0x91, 0xC4, 0xC6, 0xC8, 0xCA, 0x30, 0xA2}) { outb(CL, 0x66); outb(STAT, c); wait_irq(10); uint8_t s = inb(STAT); EXPECT(s == 0x51 && inb(ERR) == 4 && inb(CL) == 0x14 && inb(CH) == 0xEB, "command %02x: status %02x", c, s); }
  outb(ERR, 1); outb(STAT, 0xA0); wait_irq(10); EXPECT(inb(STAT) == 0x51 && inb(ERR) == 4, "PACKET with DMA"); outb(ERR, 0); inb(DATA); io(false, DATA, 1); io(true, DATA, 1, 0x1234); EXPECT(inb(STAT) == 0x51, "data port without DRQ");
}

// a sector of the disk is given up by a reset and asked for again while the first request is still under way
static void read_again() {
  where = "SRST during READ"; int g = gaps; gaps = 0; uint32_t lba = rnd() % 5000; outb(ALT, 10); outb(DH, 0xE0); wait_for(BSY | DRQ, 0, ALT); auto rd = [&] { outb(SC, 1); outb(SN, lba); outb(CL, lba >> 8); outb(CH, 0); outb(DH, 0xE0); outb(STAT, 0x20); };
  rd(); tick(rnd() % 400); outb(ALT, 14); outb(ALT, 10); if (one_in(3)) lba ^= 1; rd(); EXPECT(!(wait_for(BSY | DRQ, DRQ, STAT) & CHK), "error"); V b = get_bytes(512, true); Sec e = disk_truth(lba); EXPECT(!std::memcmp(b.data(), e.data(), 512), "sector %x is wrong", lba); c_rd++; gaps = g;
}

static void disk_windows() {                                                     // a sector of the disk, with IRQ14
  uint32_t lba = rnd() % 5000; outb(ALT, 8); outb(DH, 0xE0); wait_for(BSY | DRQ, 0, STAT); outb(SC, 1); outb(SN, lba); outb(CL, lba >> 8); outb(CH, 0); outb(STAT, 0x20); back_to_back(); irq14("sector of the disk"); uint8_t s = inb(STAT); EXPECT((s & (BSY | DRQ | CHK)) == DRQ, "disk: status %02x", s);
  one_only = true; V b = get_bytes(512, true); one_only = false; Sec e = disk_truth(lba); EXPECT(!std::memcmp(b.data(), e.data(), 512), "sector %x is wrong", lba); c_rd++; quiet(100, "after the sector");
}
static void disk_polled() {                                                      // the same without the interrupt: its request stays in the interrupt controller
  uint32_t lba = rnd() % 5000; outb(ALT, 8); outb(DH, 0xE0); wait_for(BSY | DRQ, 0, STAT); outb(SC, 1); outb(SN, lba); outb(CL, lba >> 8); outb(CH, 0); outb(STAT, 0x20); wait_for(BSY | DRQ, DRQ, STAT); tick(8); EXPECT(d->pic_int, "the request of a command that was polled is lost"); get_bytes(512, true); c_rd++;
}
static void seq_windows() {
  where = "ESDI_506"; if (!cd_there) return; if (one_in(2)) disk_polled(); outb(ALT, 8); outb(DH, 0xB0); wait_for(BSY, 0, STAT); outb(CL, 0); outb(CH, 2); outb(STAT, 0xA1); back_to_back(); other_and_back(); irq14("IDENTIFY PACKET DEVICE"); uint8_t s = inb(STAT); EXPECT((s & (BSY | DRQ | CHK)) == DRQ, "status %02x", s);
  one_only = true; V id = get_bytes(512, false); one_only = false; check_identify(id, "ESDI_506"); s = inb(STAT); EXPECT((s & (BSY | DRDY | DRQ | CHK)) == DRDY, "status %02x after IDENTIFY", s); quiet(300, "after IDENTIFY"); disk_windows(); if (py.on()) return;
  Cmd u{}, r{}; u.ien = r.ien = true; auto sense = [&](int k, int a) { Cmd q{}; q.c[0] = 3; q.c[4] = 18; q.limit = 18; q.ien = true; q.n = 18; Res x = packet(q, true); EXPECT(!x.chk && x.blocks == 1 && x.data[2] == k && x.data[12] == a, "sense %x/%02x instead of %x/%02x", x.data[2], x.data[12], k, a); };
  for (int i = 0; i < 2; i++) {                                                   // TEST UNIT READY while discs are changed
    med++; m_news = 2; Res x = packet(u, true); EXPECT(x.chk && x.key == 2, "no disc first: key %d", x.key); if (one_in(2)) sense(2, 0x3A); if (one_in(3)) { med++; m_news = 2; x = packet(u, true); EXPECT(x.chk && x.key == 2, "changed again: key %d", x.key); }
    if (one_in(2)) disk_windows(); x = packet(u, true); EXPECT(x.chk && x.key == 6, "then another one: key %d", x.key); if (one_in(2)) sense(6, 0x28); x = packet(u, true); EXPECT(!x.chk, "then ready");
    for (int k = 0; k < 3; k++) {                                                // READ(10) with 2048 bytes a block
      int n = 1 + rnd() % 5; uint32_t lba = rnd() % 300; r.c[0] = 0x28; r.c[4] = lba >> 8; r.c[5] = lba; r.c[8] = n; r.limit = one_in(3) ? 0xFFFE : 0x800; r.n = n * 2048; r.w32 = one_in(2); x = packet(r, true); EXPECT(!x.chk && x.blocks == n && x.data == cd_bytes(med, CD | lba * 4, n * 2048), "READ(10): %d blocks of %d, or wrong data", x.blocks, n);
      if (one_in(2)) disk_windows(); if (one_in(3)) disk_polled();
    }
  }
  med_ans = {med};
}

// ---------------------------------------------------------------------------- resets and other surprises in every state
static uint64_t c_met[16][5];
static void surprise() {
  static const char* K[] = {"SRST", "DEVICE RESET", "reset of the PC", "a command to the disk", "another packet"}; int kind = rnd() % 5, st = 2 + rnd() % 8;   // (0 and 1: reset, idle)
  int n = one_in(4) ? 0 : one_in(3) ? 1 + rnd() % 3000 : 2048 * (1 + rnd() % 3); Cmd q = c_test(n, CD | rnd() % 800 * 4, one_in(8), one_in(6), 5); q.limit = any_limit(); if (n / (q.limit ? q.limit : 1) > 40) q.limit = 0x800; q.ien = one_in(2); q.w32 = one_in(2); static const int W[10] = {1, 1, 2, 60, 1500, 1, 150, 1, 6000, 100};
  if (st == 9) { q = c_test(4096, CD | (3000 + rnd() % 800) * 4, false, false, 0); q.limit = 0x800; q.ien = false; }              // (the middle of a block that is not here yet)
  boom = false; boom_hard = kind == 2; bomb_state = st; bomb_wait = 1 + rnd() % W[st]; where = std::string("before ") + K[kind]; uint16_t m = med; bool hit = false;
  one_only = false; try { packet(q, one_in(3)); med_ans = {m}; } catch (Boom&) { hit = true; } one_only = false; d->pic_ack = d->pic_wr = 0; if (d->pic_st & 0x00FF00FF) eoi(); bomb_state = -1; boom = false; if (!hit) return; int at = d->cd_st; c_met[at][kind]++; where = std::string(K[kind]) + " in state " + std::to_string(at); d->io_req = 0;
  switch (kind) {
    case 0: outb(ALT, 8 | 4 | (one_in(2) ? 2 : 0)); if (one_in(2)) us(1); if (one_in(2)) { outb(DH, 0xB0); EXPECT(inb(STAT) & BSY, "no BSY"); } tick(8); EXPECT(!d->pic_int, "a request from before SRST"); outb(ALT, 8); EXPECT(!d->irq, "interrupt"); EXPECT((inb(STAT) & (BSY | DRDY | DRQ)) == DRDY, "the disk"); outb(DH, 0xB0); signature("SRST"); break;
    case 1: outb(DH, 0xB0); outb(STAT, 0x08); wait_for(BSY, 0, STAT); tick(8); EXPECT(!d->irq && !d->pic_int, "interrupt"); signature("DEVICE RESET"); break;
    case 2: rst_due = true; d->soc_rst = 1; tick(3 + rnd() % 100); d->soc_rst = 0; tick(2 + rnd() % 200); for (int i = 0; !d->cd_on && i < 100; i++) tick(10); pic_init(); outb(ALT, 8); outb(DH, 0xB0); EXPECT(!d->irq && !d->pic_int, "interrupt"); signature("reset of the PC"); break;
    case 3: for (int i = 1 + rnd() % 3; i > 0; i--) disk_io(); outb(DH, 0xB0); { uint8_t s = wait_for(BSY, 0, STAT, 100000); EXPECT(at != 8 || q.out || !(s & DRQ), "a block goes on without its buffer"); } outb(STAT, 0x08); wait_for(BSY, 0, STAT); signature("DEVICE RESET"); break;
    default: outb(ALT, 8 | 2); outb(DH, 0xB0); if (d->cd_st == 3 || d->cd_st == 8) { outb(CL, 0); outb(CH, 8); outb(STAT, 0xA0); wait_for(BSY | DRQ, DRQ, STAT); if (one_in(2)) { again = true; random_packet(); again = false; break; } }      // (taken in a DRQ phase)
             else wait_for(BSY, 0, STAT, 100000); outb(STAT, 0x08); wait_for(BSY, 0, STAT); break;
  }
}

// ---------------------------------------------------------------------------- the host is tools/ku5_atapi.py
static std::vector<V> images; static int img = 0; static std::vector<std::string> paths;
static Res scsi(std::initializer_list<int> c, int n, int limit = 0xFFFE) { Cmd q{}; int i = 0; for (int x : c) q.c[i++] = x; q.limit = limit; q.ien = one_in(2); q.w32 = one_in(2); q.n = n; return packet(q, one_in(3)); }
static void sense(int k, int a, int q) { Res r = scsi({3, 0, 0, 0, 18}, 18); EXPECT(!r.chk && r.data[2] == k && r.data[12] == a && r.data[13] == q, "sense %x/%02x/%02x instead of %x/%02x/%02x", r.data[2], r.data[12], r.data[13], k, a, q); }
static void change(int i) { py.insert(paths[i]); img = i; }
static void news() { Res r = scsi({0}, 0, 0); EXPECT(r.chk && r.key == 2, "TEST UNIT READY: no disc first (key %d)", r.key); sense(2, 0x3A, 1); r = scsi({0}, 0, 0); EXPECT(r.chk && r.key == 6, "then a new one (key %d)", r.key); sense(6, 0x28, 0); EXPECT(!scsi({0}, 0, 0).chk, "then ready"); }
static void session(int commands) {
  where = "first commands"; Res r = scsi({0x12, 0, 0, 0, 36}, 36, 36); EXPECT(!r.chk && !std::memcmp(&r.data[8], "KU5P    CD-ROM DRIVE    1.0 ", 28), "INQUIRY"); EXPECT(!scsi({0}, 0, 0).chk, "ready"); uint32_t at = 0;
  for (int i = 0; i < commands; i++) {
    const V& im = images[img]; uint32_t blocks = im.size() / 2048; int k = rnd() % 20; if (one_in(3)) disk_io();
    if (k < 14) { where = "READ"; uint32_t n = one_in(3) ? 1 + rnd() % 16 : 1 + rnd() % 3; if (at + n > blocks || one_in(4)) at = rnd() % (blocks - n); int c = rnd() % 3; int L = one_in(3) ? any_limit() : 0x800; if (L && L < 200) L = 0xFFFF;
      r = c == 0 ? scsi({0x28, 0, (int)(at >> 24), (int)(at >> 16 & 255), (int)(at >> 8 & 255), (int)(at & 255), 0, 0, (int)n}, n * 2048, L) : c == 1 ? scsi({0xA8, 0, (int)(at >> 24), (int)(at >> 16 & 255), (int)(at >> 8 & 255), (int)(at & 255), 0, 0, 0, (int)n}, n * 2048, L) : scsi({0xBE, 0, (int)(at >> 24), (int)(at >> 16 & 255), (int)(at >> 8 & 255), (int)(at & 255), 0, 0, (int)n, 0x10}, n * 2048, L);
      EXPECT(!r.chk && !std::memcmp(r.data.data(), &im[at * 2048], n * 2048), "blocks %u + %u of image %d are wrong", at, n, img); at += n; }
    else if (k == 14) { where = "READ TOC"; r = scsi({0x43, 0, 0, 0, 0, 0, 0, 3, 0x24}, 20); EXPECT(!r.chk && (uint32_t)(r.data[16] << 24 | r.data[17] << 16 | r.data[18] << 8 | r.data[19]) == blocks, "end of the disc"); }
    else if (k == 15) { where = "READ CAPACITY"; r = scsi({0x25}, 8, 8); EXPECT(!r.chk && (uint32_t)(r.data[0] << 24 | r.data[1] << 16 | r.data[2] << 8 | r.data[3]) == blocks - 1, "size"); }
    else if (k == 16) { where = "MODE SENSE, MODE SELECT"; r = scsi({0x5A, 0, 0x2A, 0, 0, 0, 0, 0, 28}, 28); EXPECT(!r.chk && r.data[8] == 0x2A, "page 2A"); Cmd q{}; q.c[0] = 0x55; q.c[1] = 0x10; q.c[8] = 16; q.limit = any_limit(); q.ien = one_in(2); q.out = true; q.n = 16; r = packet(q); EXPECT(!r.chk, "MODE SELECT"); }
    else if (k == 17) { where = "error"; r = scsi({0x28, 0, 0, 0x7F, 0, 0, 0, 0, 1}, 0); EXPECT(r.chk && r.key == 5, "READ behind the end"); sense(5, 0x21, 0); }
    else if (k == 18) { where = "events"; r = scsi({0x4A, 1, 0, 0, 0x10, 0, 0, 0, 8}, 8); EXPECT(!r.chk && r.data[5] == 2, "disc is there"); }
    else if (one_in(2)) { where = "change of the disc"; change(img ^ 1); at = 0; news(); }
    else { where = "eject"; r = scsi({0x1B, 0, 0, 0, 2}, 0, 0); EXPECT(!r.chk, "eject"); r = scsi({0}, 0, 0); EXPECT(r.chk && r.key == 2, "tray open"); sense(2, 0x3A, 2); if (one_in(2)) { scsi({0x1B, 0, 0, 0, 3}, 0, 0); } else change(rnd() % 2); at = 0; news(); }
  }
}

static uint64_t seed = 1;
static void finish() {
  if (d->early) { std::printf("ERROR: the interrupt of the drive came while it was busy\n"); errors++; }
  if (d->n_diff) { std::printf("ERROR: the disk was different in %u clocks (%02x)\n", d->n_diff, d->diff); errors++; }
  std::printf("seed %llu, loss %d/1000, %.1f ms: %llu commands (%llu repeated), %llu blocks of data, %.0f KB, %llu sectors asked for; disk: %llu sectors read, %llu written; %llu packets lost, %llu twice; %u pieces refused, %u requests given up and made again, %llu looks at the other device, %llu times IRQ14\n",
    (unsigned long long)seed, loss, t / 1e9, (unsigned long long)c_cmd, (unsigned long long)c_again, (unsigned long long)c_blocks, c_bytes / 1024.0, (unsigned long long)c_want, (unsigned long long)c_rd, (unsigned long long)c_wr, (unsigned long long)c_lost, (unsigned long long)c_dup, d->n_drop, d->n_kept, (unsigned long long)c_peek, (unsigned long long)c_irq14);
  std::printf(errors ? "tb_atapi: FAILED (%d)\n" : "tb_atapi: PASS\n", errors); std::fflush(stdout); std::_Exit(errors ? 1 : 0);
}
int main(int argc, char** argv) {
  seed = argc > 1 ? strtoull(argv[1], 0, 0) : 1; int commands = argc > 2 ? atoi(argv[2]) : 150; if (argc > 3) loss = atoi(argv[3]); rs ^= seed * 0xD1342543DE82EF95ULL; for (int i = 0; i < 20; i++) rnd();
  if (argc > 6) {
    for (int i = 4; i < 6; i++) { paths.push_back(argv[i]); FILE* f = std::fopen(argv[i], "rb"); if (!f) { std::perror(argv[i]); return 1; } V x; int c; while ((c = std::fgetc(f)) != EOF) x.push_back(c); std::fclose(f); images.push_back(x); }
    std::vector<std::string> c(argv + 6, argv + argc); c.push_back(argv[4]); if (!py.start(c)) return 1;
  }
  if (getenv("KU5_TRACE")) trace = atoi(getenv("KU5_TRACE"));
  t_max = 100000000000ull + commands * 2000000000ull;
  d = new D; d->soc_rst = d->ui_rst = d->gmii_rst = 1; d->gmii_rx_valid = 1; d->gmii_tx_step = 1; d->app_rdy = d->app_wdf_rdy = 1; d->cmp_on = 1; d->eval(); us(1); d->ui_rst = 0; d->gmii_rst = 0; us(1); d->init_calib_complete = 1; us(1); d->soc_rst = 0; tick(4); pic_init();
  cd_there = false; where = "without a drive"; us(500); tick(40); seq_bochs(); seq_seabios(); seq_nt(); seq_linux(); for (int i = 0; i < 5; i++) disk_io(); EXPECT(!d->cd_on, "a drive that nobody has");
  outb(ALT, 8); outb(DH, 0xB0); for (int p : {ERR, SC, SN, CL, CH, STAT, ALT}) EXPECT(inb(p) == 0, "port %x: somebody is there", p); outb(STAT, 0xA0); outb(STAT, 0xA1); outb(STAT, 0x08); tick(100); EXPECT(inb(STAT) == 0 && !d->irq, "the empty position answers"); outb(DH, 0xA0);
  cd_there = true; info_at = t; for (int i = 0; i < 1000 && !d->cd_on; i++) us(2); EXPECT(d->cd_on, "the drive does not come"); tick(5); outb(DH, 0xB0); signature("a new drive");
  if (py.on()) { seq_bochs(); seq_seabios(); seq_nt(); seq_linux(); for (int i = 0; i < 5; i++) seq_windows(); outb(ALT, 8); outb(DH, 0xB0); outb(STAT, 0x08); session(commands); }
  else for (int i = 0; i < commands; i++) {
    if (i % 40 == 3) seq_bochs(); if (i % 40 == 13) seq_seabios(); if (i % 40 == 23) seq_nt(); if (i % 40 == 33) seq_linux(); if (i % 20 == 8) seq_windows(); gaps = i % 7 == 0 ? 0 : i % 7 == 1 ? 100 : 20;
    if (one_in(3)) disk_io(); if (one_in(8)) read_again(); if (one_in(10)) given_up(); if (one_in(20)) write_given_up(); if (one_in(3)) surprise(); else random_packet();
  }
  where = "end"; for (int i = 0; i < 4000 && d->q_tail != d->q_head; i++) us(5); EXPECT(d->q_tail == d->q_head, "writes that the host did not get"); for (auto& x : truth) if (disk_get(x.first) != x.second) { bad("sector %x at the host", x.first); break; }
  for (auto& x : cow) if (!truth.count(x.first)) { bad("sector %x was written by nobody", x.first); break; }
  if (!py.on() && commands >= 1000) { static const char* S[] = {"RST", "IDLE", "FREE", "CDB", "HOST", "NEXT", "GET", "GO", "DATA", "MORE"}; for (int s = 2; s < 10; s++) { std::printf("  %-5s", S[s]); for (int k = 0; k < 5; k++) std::printf(" %5llu", (unsigned long long)c_met[s][k]); std::printf("\n"); } }
  finish();
}
