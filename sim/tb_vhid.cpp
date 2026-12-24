// ============================================================================
// tb_vhid.cpp — the virtual keyboard and wheel mouse (ku5_vhid) at the keyboard controller (ps2.v), as a program sees them at the ports 60h and 64h.
//   usage: tb_vhid [test, test, ... or all] [seed=N] [size=N] [trace]        (size: length of the random test in percent; make vhid builds and runs everything)
// Host: packets with key bytes and mouse events, one now and then or as fast as they are taken. Program: interrupts or polling, reads after a few clocks or
// after milliseconds, some things twice, commands at any moment, a DOS mouse driver, the sequences of the BIOS of this PC and of VKD and VMOUSE of Windows 98
// (from their machine code); the PC is reset now and then.
// Model: a controller, a keyboard and a mouse written from the data sheets. From the wires between the two modules it learns only WHEN something happened (a byte
// was handed over, a packet was taken); WHAT the program has to read follows from the packets and commands alone.
// Checked: every byte at port 60h with its source, the status bits, both interrupts, every answer, the way of the mouse (at each change of a button the place has to
// be the one of the host, at the end of each test all of it), the gap between two bytes, and in every clock that nothing waits for ever.
// ============================================================================
#include <algorithm>
#include <cmath>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <initializer_list>
#include <map>
#include <string>
#include <vector>
#include "Vvhid_wrap.h"
#include "verilated.h"

typedef Vvhid_wrap D; static D* d;
static uint64_t rs = 0x9E3779B97F4A7C15ULL;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static bool one_in(uint32_t n) { return n && rnd() % n == 0; }
static uint32_t span(uint32_t a, uint32_t b) { return a >= b ? a : a + rnd() % (b - a + 1); }
static uint32_t logspan(uint32_t a, uint32_t b) { return a >= b ? a : (uint32_t)(a * std::pow((double)b / a, rnd() % 1000 / 999.0)); }          // short times as often as long ones
static uint64_t now = 0;                                                       // clocks
static uint32_t US, GAP, REP, WAIT; static const uint32_t HOLD = 8192;         // clocks: a microsecond, the gap, between two reports, the longest time a packet waits for a mouse that does not report; the controller looks at a closed interface again
static int errors = 0, t_errors = 0; static const char* t_name = ""; static bool tracing = false;
static int few(int fast, int board) { return US > 20 ? board : fast; }            // how often: with the times of the board a millisecond is 164000 clocks
struct Stop {}; static int max_errors = 12; static std::map<const char*, int> kinds;      // the same kind of error is printed twice in a test
static void bad(const char* f, ...) {
  va_list a; va_start(a, f); if (++kinds[f] < 3) { std::printf("ERROR %s @%.2f us (clock %llu): ", t_name, (double)now / US, (unsigned long long)now); std::vprintf(f, a); std::printf("\n"); } va_end(a); errors++; if (++t_errors >= max_errors) throw Stop();
}
#define TR(...) do { if (tracing) { std::printf("  %llu ", (unsigned long long)now); std::printf(__VA_ARGS__); std::printf("\n"); } } while (0)
static struct { uint64_t kb, mb, key, rep, chg, kcmd, mcmd, ccmd, cut, same, dbl, rst, pkt, irq, empty; } n;    // how often things were met

// ---------------------------------------------------------------- model: the controller and the bytes on their way to the program
enum Kind { KEY, ANSWER, REPLY, REPORT }; static const char* KN[] = {"key", "answer", "controller's reply", "report"};
struct Exp { uint64_t t; uint8_t v; Kind k; bool maybe; };                     // handed over at, value, kind; may have been thrown away by the self-test
static std::deque<Exp> qk, qm;                                                 // from the keyboard (and the controller), from the mouse
static uint64_t last_rd; static uint8_t last_v; static bool last_ok;           // the last byte the program has read
static struct Ctl { uint8_t cb = 0x43, want = 0; bool a2 = true, kd = false, md = false, ma = false, esc = false, ib = false, ibm = false; uint64_t dev = 0; } C;     // command byte, command that waits for port 60h, status bit 3, interfaces closed: keyboard, mouse, mouse also for answers; F0 seen; input buffer full (status bit 1): with a byte for the mouse, since
static struct { bool on, mouse; uint8_t v; uint64_t at; } due;                 // the byte a device gets in the next clock
static const uint8_t T7[128] = {                                               // scan code set 2 to set 1 (IBM PC/AT, translation of the 8042)
  0xFF,0x43,0x41,0x3F,0x3D,0x3B,0x3C,0x58,0x64,0x44,0x42,0x40,0x3E,0x0F,0x29,0x59, 0x65,0x38,0x2A,0x70,0x1D,0x10,0x02,0x5A,0x66,0x71,0x2C,0x1F,0x1E,0x11,0x03,0x5B,
  0x67,0x2E,0x2D,0x20,0x12,0x05,0x04,0x5C,0x68,0x39,0x2F,0x21,0x14,0x13,0x06,0x5D, 0x69,0x31,0x30,0x23,0x22,0x15,0x07,0x5E,0x6A,0x72,0x32,0x24,0x16,0x08,0x09,0x5F,
  0x6B,0x33,0x25,0x17,0x18,0x0B,0x0A,0x60,0x6C,0x34,0x35,0x26,0x27,0x19,0x0C,0x61, 0x6D,0x73,0x28,0x74,0x1A,0x0D,0x62,0x6E,0x3A,0x36,0x1C,0x1B,0x75,0x2B,0x63,0x76,
  0x55,0x56,0x77,0x78,0x79,0x7A,0x0E,0x7B,0x7C,0x4F,0x7D,0x4B,0x47,0x7E,0x7F,0x6F, 0x52,0x53,0x50,0x4C,0x4D,0x48,0x01,0x45,0x57,0x4E,0x51,0x4A,0x37,0x49,0x46,0x54};
static uint8_t set1(uint8_t c) { return c < 0x80 ? T7[c] : c == 0x83 ? 0x41 : c == 0x84 ? 0x54 : c; }
struct KeyCode { uint8_t s2, s1; bool e0; };                                   // the keys of a real keyboard: codes of both sets (the table above has to agree)
static const KeyCode KEYS[] = {
  {0x76,0x01,0},{0x05,0x3B,0},{0x06,0x3C,0},{0x04,0x3D,0},{0x0C,0x3E,0},{0x03,0x3F,0},{0x0B,0x40,0},{0x83,0x41,0},{0x0A,0x42,0},{0x01,0x43,0},{0x09,0x44,0},{0x78,0x57,0},{0x07,0x58,0},{0x0E,0x29,0},{0x16,0x02,0},{0x1E,0x03,0},
  {0x26,0x04,0},{0x25,0x05,0},{0x2E,0x06,0},{0x36,0x07,0},{0x3D,0x08,0},{0x3E,0x09,0},{0x46,0x0A,0},{0x45,0x0B,0},{0x4E,0x0C,0},{0x55,0x0D,0},{0x66,0x0E,0},{0x0D,0x0F,0},{0x15,0x10,0},{0x1D,0x11,0},{0x24,0x12,0},{0x2D,0x13,0},
  {0x2C,0x14,0},{0x35,0x15,0},{0x3C,0x16,0},{0x43,0x17,0},{0x44,0x18,0},{0x4D,0x19,0},{0x54,0x1A,0},{0x5B,0x1B,0},{0x5D,0x2B,0},{0x58,0x3A,0},{0x1C,0x1E,0},{0x1B,0x1F,0},{0x23,0x20,0},{0x2B,0x21,0},{0x34,0x22,0},{0x33,0x23,0},
  {0x3B,0x24,0},{0x42,0x25,0},{0x4B,0x26,0},{0x4C,0x27,0},{0x52,0x28,0},{0x5A,0x1C,0},{0x12,0x2A,0},{0x1A,0x2C,0},{0x22,0x2D,0},{0x21,0x2E,0},{0x2A,0x2F,0},{0x32,0x30,0},{0x31,0x31,0},{0x3A,0x32,0},{0x41,0x33,0},{0x49,0x34,0},
  {0x4A,0x35,0},{0x59,0x36,0},{0x14,0x1D,0},{0x11,0x38,0},{0x29,0x39,0},{0x77,0x45,0},{0x7E,0x46,0},{0x6C,0x47,0},{0x75,0x48,0},{0x7D,0x49,0},{0x7B,0x4A,0},{0x6B,0x4B,0},{0x73,0x4C,0},{0x74,0x4D,0},{0x79,0x4E,0},{0x69,0x4F,0},
  {0x72,0x50,0},{0x7A,0x51,0},{0x70,0x52,0},{0x71,0x53,0},{0x7C,0x37,0},{0x61,0x56,0},{0x84,0x54,0},{0x4A,0x35,1},{0x5A,0x1C,1},{0x14,0x1D,1},{0x11,0x38,1},{0x6C,0x47,1},{0x75,0x48,1},{0x7D,0x49,1},{0x6B,0x4B,1},{0x74,0x4D,1},
  {0x69,0x4F,1},{0x72,0x50,1},{0x7A,0x51,1},{0x70,0x52,1},{0x71,0x53,1},{0x1F,0x5B,1},{0x27,0x5C,1},{0x2F,0x5D,1},{0x37,0x5E,1},{0x3F,0x5F,1},{0x5E,0x63,1}};

// ---------------------------------------------------------------- model: the keyboard
struct Byte { uint8_t v; bool key; };                                          // key: a scan code (F0 in front of it becomes bit 7)
static struct Kbd {
  bool on = true; uint8_t par = 0, leds = 0; Byte last = {0, false}; std::deque<Byte> ans; std::deque<uint8_t> keys;
  bool can() const { return !ans.empty() || (on && !par && !keys.empty()); }
  void say(std::initializer_list<int> l) { for (int x : l) ans.push_back({(uint8_t)x, false}); }
  void command(uint8_t v) {
    uint8_t p = par; par = 0; ans.clear(); n.kcmd++;                           // (an answer that is still to come is dropped when the next command is there)
    if (p && v < 0x80) { if (p == 0xED) leds = v & 7; say({0xFA}); if (p == 0xF0 && v == 0) say({2}); return; }        // (a command instead of the parameter is done as a command)
    switch (v) {
      case 0xFF: say({0xFA, 0xAA}); leds = 0; on = true; keys.clear(); C.esc = false; break;
      case 0xF2: say({0xFA, 0xAB, 0x83}); break;
      case 0xEE: say({0xEE}); break;
      case 0xFE: ans.push_back(last); break;
      case 0xED: case 0xF0: case 0xF3: par = v; say({0xFA}); break;
      case 0xF5: on = false; say({0xFA}); break;
      case 0xF4: case 0xF6: on = true; say({0xFA}); break;
      default: say({0xFA});
    }
  }
} K;

// ---------------------------------------------------------------- model: the mouse
struct Part { int64_t lo[3], hi[3], end[3]; uint8_t b; uint64_t t; bool closed; };         // a part of the way without a change of the buttons: places passed; the place where they became b
static struct Mouse {
  bool on = false, remote = false, scale = false, more = false; uint8_t res = 2, rate = 100, id = 0, par = 0; uint32_t rates = 0; std::deque<uint8_t> ans;
  int64_t P[3] = {0, 0, 0}, Q[3] = {0, 0, 0}; uint8_t B = 0, Bo = 0, Bq = 0, seen = 0; bool loose = false, tired = false;    // the host: place, buttons, buttons before this clock; the program: place and buttons after the last report
  std::deque<Part> way; uint8_t r[4]; int rn = 0; uint64_t rt = 0;             // report that is being handed over
  bool listening() const { return on || remote; }
  int len() const { return id == 3 ? 4 : 3; }
  void open() { Part p; for (int i = 0; i < 3; i++) p.lo[i] = p.hi[i] = p.end[i] = P[i]; p.b = B; p.t = 0; p.closed = false; way.push_back(p); }
  void restart() { for (int i = 0; i < 3; i++) Q[i] = P[i]; Bq = B; loose = tired = false; way.clear(); open(); }  // what was not reported until now is forgotten
  bool settled() const { return way.size() == 1 && Q[0] == P[0] && Q[1] == P[1] && Q[2] == P[2] && Bq == B; }
  bool can() const { return !ans.empty() || more || (on && !remote && !par && !settled()); }
  void packet(int dx, int dy, int dz, uint8_t b) {
    int v[3] = {dx, dy, id == 3 ? dz : 0}; for (int i = 0; i < 3; i++) P[i] += v[i];
    bool ch = b != B; B = b; seen |= 1 << b; if (!listening()) { restart(); return; }
    if (loose) return; if (way.size() > 9 && tired) { loose = true; way.clear(); open(); return; }    // (9 changes wait and there was no report for a long time: they are added up, only the end has to be right)
    Part& w = way.back(); for (int i = 0; i < 3; i++) { w.lo[i] = std::min(w.lo[i], P[i]); w.hi[i] = std::max(w.hi[i], P[i]); }
    if (ch) { for (int i = 0; i < 3; i++) w.end[i] = P[i]; w.b = b; w.t = now; w.closed = true; open(); }
  }
  void report() {                                                              // a whole report has been handed over
    tired = false;
    int m[3] = {r[1] - (r[0] & 0x10 ? 256 : 0), r[2] - (r[0] & 0x20 ? 256 : 0), rn == 4 ? (int8_t)r[3] : 0}; uint8_t b = r[0] & 7; n.rep++;
    TR("report %+d %+d %+d buttons %d", m[0], m[1], m[2], b);
    if (!(r[0] & 8)) bad("report %02x %02x %02x: bit 3 of the first byte is 0", r[0], r[1], r[2]);
    if (r[0] & 0xC0) bad("report %02x %02x %02x: overflow", r[0], r[1], r[2]);
    if (m[2] < -8 || m[2] > 7) bad("report: wheel %d", m[2]);
    if (!on && !more) bad("report although reporting is off"); else if (remote && !more) bad("report in remote mode although nobody asked");
    if (!m[0] && !m[1] && !m[2] && b == Bq && !more) n.empty++;
    if (!listening()) { if (m[0] || m[1] || m[2] || !(seen >> b & 1)) bad("report %+d %+d %+d buttons %d, asked for while reporting is off", m[0], m[1], m[2], b); more = false; rn = 0; return; }
    Part& w = way.front(); int64_t q[3]; for (int i = 0; i < 3; i++) q[i] = Q[i] + m[i];
    if (loose) { for (int i = 0; i < 3; i++) Q[i] = q[i]; Bq = b; more = false; rn = 0; return; }
    if (b == Bq) { for (int i = 0; i < 3; i++) if (q[i] < std::min(Q[i], w.lo[i]) || q[i] > std::max(Q[i], w.hi[i])) { bad("report %+d %+d %+d (buttons %d): %c of the way is %lld too %s", m[0], m[1], m[2], b, "xyz"[i], (long long)(q[i] < w.lo[i] ? w.lo[i] - q[i] : q[i] - w.hi[i]), q[i] < w.lo[i] ? "small" : "big"); break; } }
    else if (!w.closed || w.t >= rt) bad("report with buttons %d; the program knows %d and there was no change", b, Bq);
    else if (w.b != b) bad("report with buttons %d; the program knows %d, the next state is %d", b, Bq, w.b);
    else {
      n.chg++; if (q[0] != w.end[0] || q[1] != w.end[1] || q[2] != w.end[2]) bad("buttons %d -> %d at the wrong place: off by %lld %lld %lld", Bq, b, (long long)(q[0] - w.end[0]), (long long)(q[1] - w.end[1]), (long long)(q[2] - w.end[2]));
      for (int i = 0; i < 3; i++) q[i] = w.end[i]; way.pop_front();
    }
    for (int i = 0; i < 3; i++) Q[i] = q[i]; Bq = b; more = false; rn = 0;
  }
  void say(std::initializer_list<int> l) { for (int x : l) ans.push_back((uint8_t)x); }
  void command(uint8_t v) {
    uint8_t p = par; par = 0; ans.clear(); more = false; n.mcmd++; if (rn) { n.cut++; rn = 0; }          // (a report that is cut off comes again as a whole)
    if (p && v < 0xE6) { if (p == 0xE8) res = v; else { rate = v; rates = rates << 8 | v; if ((rates & 0xFFFFFF) == 0xC86450) id = 3; } say({0xFA}); return; }
    switch (v) {
      case 0xFF: say({0xFA, 0xAA, 0}); on = remote = scale = false; id = 0; res = 2; rate = 100; rates = 0; restart(); break;
      case 0xF2: say({0xFA, id}); break;
      case 0xE9: say({0xFA, remote << 6 | on << 5 | scale << 4 | (Bo & 1) << 2 | (Bo >> 2 & 1) << 1 | (Bo >> 1 & 1), res, rate}); break;
      case 0xEB: say({0xFA}); more = true; seen = 1 << B | 1 << Bo; break;
      case 0xF4: say({0xFA}); on = true; restart(); break;
      case 0xF5: say({0xFA}); on = false; if (!remote) restart(); break;
      case 0xF6: say({0xFA}); on = remote = scale = false; res = 2; rate = 100; rates = 0; restart(); break;
      case 0xF0: say({0xFA}); remote = true; break;
      case 0xEA: say({0xFA}); remote = false; if (!on) restart(); break;
      case 0xE6: case 0xE7: say({0xFA}); scale = v & 1; break;
      case 0xE8: case 0xF3: say({0xFA}); par = v; break;
      default: say({0xFA});                                                    // (FE, too: this mouse does not repeat)
    }
  }
} M;

// ---------------------------------------------------------------- the host
struct Pkt { uint8_t b[24]; };
static std::deque<Pkt> hq; static std::deque<uint8_t> h_keys; static uint8_t h_btn = 0; static bool h_taken = false, h_stop = false; static uint64_t h_at = 0;
static struct { bool on; uint32_t pause; int keys, moves, btn, big, wheel; } hp;            // random packets: clocks between two, one in ... has keys, a movement, a new state of the buttons, a big movement, the wheel
static void key_bytes(std::initializer_list<int> l) { Pkt p; std::memset(p.b, 0, 24); p.b[6] = l.size(); int i = 8; for (int x : l) p.b[i++] = x; hq.push_back(p); }
static void mouse_event(int dx, int dy, int dz, uint8_t b) { Pkt p; std::memset(p.b, 0, 24); int16_t x = dx, y = dy; std::memcpy(p.b, &x, 2); std::memcpy(p.b + 2, &y, 2); p.b[4] = dz; p.b[5] = 0x80 | b; hq.push_back(p); h_btn = b; }
static void random_key() {                                                     // the bytes of one press, release or both
  auto put = [](std::initializer_list<int> l) { for (int x : l) h_keys.push_back(x); };
  if (one_in(40)) { put({0xE1, 0x14, 0x77, 0xE1, 0xF0, 0x14, 0xF0, 0x77}); return; } if (one_in(40)) { put({0xE0, 0x12, 0xE0, 0x7C, 0xE0, 0xF0, 0x7C, 0xE0, 0xF0, 0x12}); return; }       // pause, print screen
  const KeyCode& k = KEYS[rnd() % (sizeof KEYS / sizeof *KEYS)]; int m = 1 + rnd() % 3; if (one_in(60)) { put({(int)(rnd() % 0xE0)}); return; }
  if (m & 1) { if (k.e0) put({0xE0}); put({k.s2}); } if (m & 2) { if (k.e0) put({0xE0}); put({0xF0, k.s2}); }
}
static int random_move(bool big) {
  static const int E[] = {0, 1, -1, 127, 128, -127, -128, 254, 255, 256, 257, -254, -255, -256, -257, 510, 511, -510, -511, 1000, -1000};
  if (!big) return (int)(rnd() % 15) - 7; if (one_in(3)) return E[rnd() % 21]; if (one_in(30) && few(1, 0)) return one_in(2) ? 32767 : -32768; return (int)(rnd() % 1200) - 600;
}
static Pkt random_packet() {
  Pkt p; for (auto& x : p.b) x = rnd(); int nk = 0; int16_t x = 0, y = 0; p.b[4] = 0;
  bool quiet = !(M.on && !M.remote && !M.par && !C.md); int wait = 0; for (auto& w : M.way) wait += w.closed;          // (a mouse that may not report keeps 8 changes)
  if (one_in(hp.keys)) { nk = one_in(5) ? 16 : 1 + rnd() % 6; while ((int)h_keys.size() < nk) random_key(); for (int i = 0; i < nk; i++) { p.b[8 + i] = h_keys.front(); h_keys.pop_front(); } }
  p.b[6] = nk | (rnd() & 0xE0);
  if (one_in(hp.moves)) { bool big = one_in(hp.big) && !(quiet && std::llabs(M.P[0] - M.Q[0]) + std::llabs(M.P[1] - M.Q[1]) > 20000); x = random_move(big); y = one_in(5) ? x : random_move(big); if (one_in(9)) x = 0; }
  if (one_in(hp.wheel) && !(quiet && std::llabs(M.P[2] - M.Q[2]) > 80)) p.b[4] = one_in(4) ? (int8_t)(rnd() % 41) - 20 : one_in(2) ? 1 : -1;
  if (one_in(hp.btn) && !(quiet && wait > 5)) h_btn = one_in(3) ? rnd() & 7 : h_btn ^ 1 << rnd() % 3;
  std::memcpy(p.b, &x, 2); std::memcpy(p.b + 2, &y, 2); p.b[5] = 0x80 | (rnd() & 0x78) | h_btn; if (one_in(8) || (quiet && wait > 7)) { for (int i = 0; i < 6; i++) p.b[i] = rnd(); p.b[5] &= 0x7F; }             // (sometimes the mouse part is not valid)
  return p;
}
static void show(const Pkt& p) { std::memcpy(&d->in_d[0], p.b, 24); d->in_req = 1; }
static void host_edge() {                                                      // what the host shows in the next clock
  if (h_taken) { h_taken = false; d->in_req = 0; if (hq.empty()) h_at = now + (hp.pause ? rnd() % (2 * hp.pause) : 0); if (one_in(4)) d->in_d[rnd() % 6] = rnd(); }
  if (d->in_req || h_stop) return;
  if (!hq.empty()) { show(hq.front()); hq.pop_front(); } else if (hp.on && now >= h_at) show(random_packet());
}
static void taken() {                                                          // the packet has been taken in this clock
  uint8_t p[24]; std::memcpy(p, &d->in_d[0], 24); int16_t x, y; std::memcpy(&x, p, 2); std::memcpy(&y, p + 2, 2); int nk = p[6] & 31; n.pkt++;
  TR("packet: %d %d %d buttons %02x, %d keys %02x %02x %02x", x, y, (int8_t)p[4], p[5], nk, p[8], p[9], p[10]);
  for (int i = 0; i < nk; i++) K.keys.push_back(p[8 + i]); if (p[5] & 0x80) M.packet(x, y, (int8_t)p[4], p[5] & 7);
}

// ---------------------------------------------------------------- one clock: what the wires say before the edge
static bool rd_obf, rd_mbf; static uint8_t st_exp, st_mask; static int ek_n, em_n, nk_n, nm_n; static bool k_was, m_was;          // clocks since a key / mouse byte is offered, is not offered
static uint64_t k_idle, m_idle, p_idle, m_full, no_irq; static int k_over, m_over; static uint64_t max_p, kq_ok, irq_ok;          // kq_ok, irq_ok: from then on the number of keys and the interrupts have to be right again
static bool pk = false, pm = false, IF = false; static int in_isr = 0;                     // interrupt controller: edges seen; the processor's flag
static void model_reset() { qk.clear(); qm.clear(); C = Ctl(); K = Kbd(); int64_t p[3]; std::memcpy(p, M.P, sizeof p); M = Mouse(); std::memcpy(M.P, p, sizeof p); M.restart(); due.on = false; last_ok = false; last_rd = now; ek_n = em_n = nk_n = nm_n = 0; k_idle = m_idle = p_idle = no_irq = 0; k_over = m_over = 0; pk = pm = false; kq_ok = irq_ok = now + 40; }
static void to_program(uint8_t v, bool key) {                                  // a byte of the keyboard goes through the controller
  if (!(C.cb & 0x40)) { qk.push_back({now, v, key ? KEY : ANSWER, false}); if (key && v != 0xF0) C.esc = false; return; }
  if (key && v == 0xF0) { C.esc = true; return; }
  uint8_t s = set1(v); if (key) { if (C.esc) s |= 0x80; C.esc = false; } qk.push_back({now, s, key ? KEY : ANSWER, false});
}
static void free_check(const char* who) {                                      // a device may hand over a byte: the last one has been read, and long enough ago
  for (auto* q : {&qk, &qm}) for (auto& e : *q) if (!(e.k == REPLY && now - e.t < 4) && !e.maybe) { bad("a byte from the %s while the program has not read the last one", who); return; }
  if (last_ok && now - last_rd + US < GAP) bad("a byte from the %s %.1f us after the program has read the last one", who, (double)(now - last_rd) / US);
}
static void write_port(int port, uint8_t v);
static bool m_open() { return M.ans.empty() && !M.more ? !C.md : !C.ma; }         // the next byte of the mouse may come
static void sample() {
  if (!d->rst_n) { if (d->in_req && d->in_ack) h_taken = true; model_reset(); return; }      // (a packet that is taken now is lost with the keys that wait)
  // state of the devices as the host sees it
  static uint32_t diff_was = 0; uint32_t diff = (d->leds ^ K.leds) | (d->kb_on != K.on) << 3 | (d->ms_on != M.on) << 4 | (d->ms_id ^ M.id) << 5;
  if (diff && diff != diff_was) bad("state: LEDs %d on %d, mouse on %d id %d; expected %d %d %d %d", d->leds, d->kb_on, d->ms_on, d->ms_id, K.leds, K.on, M.on, M.id); diff_was = diff;
  if (now > kq_ok && d->kq_n != K.keys.size()) { bad("%d keys wait, expected %zu", d->kq_n, K.keys.size()); kq_ok = now + 100000; }
  bool obf = d->obf, mbf = d->mbf, m_a = !M.ans.empty() || M.more; M.Bo = M.B;         // (m_a: the next byte of the mouse belongs to an answer)
  // the output buffer
  for (auto* q : {&qk, &qm}) while (!q->empty() && q->front().maybe && !obf && now > q->front().t + 8 && now > last_rd + 4) q->pop_front();
  for (auto* q : {&qk, &qm}) if (!obf && !q->empty() && !q->front().maybe && now >= q->front().t + 6 && now >= last_rd + 4) bad("a byte waits, but the output buffer is empty");
  if (obf && qk.empty() && qm.empty() && now > last_rd + 1) bad("the output buffer is full, but nobody has sent a byte");
  bool ek = obf && !mbf, em = obf && mbf; ek_n = ek ? ek_n + 1 : 0; em_n = em ? em_n + 1 : 0; nk_n = ek ? 0 : nk_n + 1; nm_n = em ? 0 : nm_n + 1;
  if (ek_n == 1) k_was = false; if (em_n == 1) m_was = false; if (C.cb & 1) k_was = true; if (C.cb & 2) m_was = true;
  if (ek_n > 3 && (C.cb & 1) && !d->irq_keyb && now > irq_ok) bad("a byte of the keyboard waits without IRQ1"); if (em_n > 3 && (C.cb & 2) && !d->irq_mouse && now > irq_ok) bad("a byte of the mouse waits without IRQ12");
  if (d->irq_keyb && (nk_n > 3 || (ek_n > 3 && !k_was))) bad("IRQ1 without a byte of the keyboard"); if (d->irq_mouse && (nm_n > 3 || (em_n > 3 && !m_was))) bad("IRQ12 without a byte of the mouse");
  static bool ib_bad = false; if (d->ibf != C.ib) { if (!ib_bad) bad("status bit 1 (input buffer full) is %d, expected %d", d->ibf, C.ib); ib_bad = true; } else ib_bad = false; bool ib_end = C.ib && now >= C.dev + 2 && (obf || (C.ibm ? C.ma : C.kd));      // free again when a byte waits for the program (as a rule the answer), or when the interface is closed and none can come
  // bytes that are handed over
  if (d->vk_take) {
    if (C.kd) bad("a byte of the keyboard although its interface is closed"); free_check("keyboard"); if (d->vm_take) bad("both devices hand over a byte in the same clock");
    Byte b = {0, false}; bool ok = true, queue = K.ans.empty();
    if (!K.ans.empty()) { b = K.ans.front(); K.ans.pop_front(); } else if (K.on && !K.par && !K.keys.empty()) { b = {K.keys.front(), true}; K.keys.pop_front(); n.key++; } else ok = false;
    TR("keyboard gives %02x (%s)", d->vk_d, b.key ? "key" : "answer");
    if (!ok) bad("byte %02x from the keyboard, which has nothing to send", d->vk_d); else if (d->vk_d != b.v) bad("byte %02x from the keyboard, expected %s %02x", d->vk_d, b.key ? "key" : "answer", b.v);
    n.kb++; if (ok) { K.last = b; to_program(b.v, b.key); } if (queue && m_a && !C.ma) bad("a key between a command to the mouse and its answer"); if (due.on && now == due.at) n.same++; k_idle = 0; k_over = 0; m_over += b.key; p_idle = 0;
  }
  if (d->vm_take) {
    if (m_a ? C.ma : C.md) bad("%s of the mouse although its interface is closed", m_a ? "an answer" : "a report"); free_check("mouse"); TR("mouse gives %02x", d->vm_d); if (due.on && now == due.at) n.same++;
    if (M.ans.empty() && !M.more) k_over++;
    if (!M.ans.empty()) { if (d->vm_d != M.ans.front()) bad("byte %02x from the mouse, expected answer %02x", d->vm_d, M.ans.front()); qm.push_back({now, M.ans.front(), ANSWER, false}); M.ans.pop_front(); }
    else {
      if (!M.rn) M.rt = now; if (M.par) bad("a byte of a report between a command and its parameter"); M.r[M.rn++] = d->vm_d; qm.push_back({now, d->vm_d, REPORT, false});
      if (!K.ans.empty() && !C.kd && !M.more) bad("a report between a command to the keyboard and its answer"); if (M.rn == M.len()) M.report();
    }
    n.mb++; m_idle = 0; m_over = 0; p_idle = 0;
  }
  // the packet; the command written in the last clock
  bool ack = d->in_req && d->in_ack, cmd = due.on && now == due.at; if (d->in_ack && !d->in_req) bad("a packet is taken, but there is none");
  if (d->vk_cmd != (cmd && !due.mouse) || d->vm_cmd != (cmd && due.mouse) || (cmd && d->v_cmd_d != due.v)) bad("command: keyboard %d mouse %d byte %02x; written: %s %02x", d->vk_cmd, d->vm_cmd, d->v_cmd_d, cmd ? due.mouse ? "mouse" : "keyboard" : "nothing", due.v);
  if (cmd && !due.mouse) { TR("command %02x to the keyboard", due.v); K.command(due.v); k_idle = 0; kq_ok = now + 40; }
  if (ack) { taken(); h_taken = true; p_idle = 0; kq_ok = now + 20; }
  if (cmd && due.mouse) { TR("command %02x to the mouse", due.v); M.command(due.v); m_idle = 0; }
  if (cmd) due.on = false;
  // the program
  if (d->io_cs && d->io_read) {
    rd_obf = obf; rd_mbf = mbf; st_exp = obf | C.ib << 1 | (C.cb & 4) | C.a2 << 3 | 0x10 | (em ? 0x20 : 0); st_mask = obf ? 0xFF : 0xDF;
  }
  if (d->io_cs && d->io_write) write_port(d->io_address & 7 ? 0x64 : 0x60, d->io_writedata); if (ib_end) C.ib = false;
  // nothing may wait for ever: counted are the clocks in which the program has read everything
  bool fr = qk.empty() && qm.empty() && !obf; const uint64_t L = 2 * HOLD + 4 * GAP + 300;
  bool k_ans = !K.ans.empty() && !C.kd, m_ans = (!M.ans.empty() || M.more) && !C.ma;      // (a device waits while the other one answers a command)
  if (K.can() && !C.kd) { k_idle += fr && !m_ans; if (k_idle > L) { bad("the keyboard does not send its %s", K.ans.empty() ? "key" : "answer"); k_idle = 0; } if (k_over > 12) { bad("the keyboard never gets its turn"); k_over = 0; } } else k_idle = 0, k_over = 0;
  if (M.can() && m_open()) { m_idle += fr && !k_ans; if (m_idle > L + REP) { bad("the mouse does not send its %s", M.ans.empty() ? "report" : "answer"); m_idle = 0; } if (m_over > 12 && now > last_rd + REP) { bad("the mouse never gets its turn"); m_over = 0; } } else m_idle = 0, m_over = 0;
  if (d->in_req && !ack && M.way.size() > 9) { if (++m_full > WAIT / 2) M.tired = true; } else m_full = 0;
  bool k_full = K.keys.size() > 48, k_stop = C.kd || !K.on || K.par;
  if (d->in_req && !ack && !(k_full && k_stop)) { p_idle += fr || !k_full; max_p = std::max(max_p, p_idle); if (p_idle > WAIT + L + REP) { bad("a packet is not taken: %zu keys wait%s", K.keys.size(), M.can() ? "" : ", the mouse may not report"); p_idle = 0; } } else p_idle = 0;
  static uint64_t ib_n = 0; ib_n = d->ibf && fr ? ib_n + 1 : 0; if (ib_n > L) { bad("the input buffer stays full although the program has read everything"); ib_n = 0; }
  bool irq = (ek && (C.cb & 1)) || (em && (C.cb & 2)); no_irq = irq && IF && !in_isr && !pk && !pm ? no_irq + 1 : 0; if (no_irq > 50) { bad("a byte waits at port 60h, but there was no edge of the interrupt"); no_irq = 0; }
}
static void tick() {
  static bool ik = false, im = false; d->clk = 0; d->eval(); sample(); d->clk = 1; d->eval(); now++;
  if (d->irq_keyb && !ik) pk = true; if (!d->irq_keyb) pk = false; if (d->irq_mouse && !im) pm = true; if (!d->irq_mouse) pm = false; ik = d->irq_keyb; im = d->irq_mouse; host_edge();
}
static void ticks(uint64_t k) { while (k--) tick(); }

// ---------------------------------------------------------------- the controller's part of the model: accesses of the program
static void to_device(bool mouse, uint8_t v) { due = {true, mouse, v, now + 1}; C.ib = true; C.ibm = mouse; C.dev = now; }
static void reply(uint8_t v) { qk.push_back({now, v, REPLY, false}); }
static uint64_t w_bytes = 0;                                                   // bytes the devices had handed over when the program wrote last
static void write_port(int port, uint8_t v) {
  uint8_t w = C.want; C.want = 0; C.a2 = port == 0x64; w_bytes = n.kb + n.mb; TR("program writes %02x to port %02x", v, port);
  if (port == 0x60) {
    if (C.ib) return;                                                          // (the program did not wait for bit 1: its byte is lost)
    if (w == 0x60) { irq_ok = now + 5; C.cb = v & 0x77; C.kd = v & 0x10; C.md = C.ma = v & 0x20; }
    else if (w == 0xD2) reply(v); else if (w == 0xD3) qm.push_back({now, v, REPLY, false});
    else if (w == 0xD4) { C.ma = false; to_device(true, v); }                  // (a command opens the interface for its answer; reports wait for A8 or the command byte, as in Bochs)
    else if (!w) { C.kd = false; C.cb &= ~0x10; to_device(false, v); }
    return;
  }
  n.ccmd++;
  switch (v) {
    case 0x60: case 0xD2: case 0xD3: case 0xD4: C.want = v; break;
    case 0x20: reply(C.cb); break;
    case 0xA7: C.cb |= 0x20; C.md = C.ma = true; break;
    case 0xA8: C.cb &= ~0x20; C.md = C.ma = false; break;
    case 0xA9: case 0xAB: reply(0); break;
    case 0xAA: {                                                               // everything in the buffers is gone; a byte that is being handed over may come behind the 55
      std::deque<Exp> k, m; for (auto& e : qk) if (e.k != REPLY && e.t + 1 >= now) { e.maybe = true; k.push_back(e); } for (auto& e : qm) if (e.k != REPLY && e.t + 1 >= now) { e.maybe = true; m.push_back(e); }
      qk = k; qm = m; qk.push_front({now, 0x55, REPLY, false}); C.cb |= 4; break;
    }
    case 0xAD: C.cb |= 0x10; C.kd = true; break;
    case 0xAE: C.cb &= ~0x10; C.kd = false; break;
  }
}
static uint8_t last_reply = 0; static std::vector<std::pair<int, uint8_t>> heard;                             // the bytes the program has read: 1 keyboard or controller, 2 mouse
static void got(uint8_t v) {
  uint64_t t = now - 1;
  if (!rd_obf) { if (last_ok && qk.empty() && qm.empty()) { n.dbl++; if (v != last_v) { bad("port 60h read again gives %02x, the last byte was %02x", v, last_v); last_v = v; } } return; }
  auto& q = rd_mbf ? qm : qk; heard.push_back({rd_mbf ? 2 : 1, v}); last_rd = t; last_v = v; last_ok = true; TR("program reads %02x (%s)", v, rd_mbf ? "mouse" : "keyboard");
  while (q.size() > 1 && q[0].maybe && q[0].v != v) q.pop_front();
  if (q.empty()) { bad("port 60h: %02x from the %s, which has sent nothing", v, rd_mbf ? "mouse" : "keyboard"); return; }
  size_t i = 0; if (q[0].v != v && q.size() > 1 && q[1].t - q[0].t < 5 && (q[0].k == REPLY) != (q[1].k == REPLY) && q[1].v == v && !q[1].maybe) i = 1;                // (written and handed over at the same time: either may be first)
  if (q[i].k == REPLY) last_reply = v; if (q[i].v != v) bad("port 60h: %02x from the %s, expected %s %02x", v, rd_mbf ? "mouse" : "keyboard", KN[q[i].k], q[i].v); q.erase(q.begin() + i);
}
static uint8_t in8(int port) {
  d->io_address = port & 15; d->io_cs = port == 0x60 || port == 0x64; d->ctl_cs = port >> 4 == 9; d->io_read = 1; tick(); d->io_read = 0; uint8_t v = d->io_readdata;
  if (port == 0x60) got(v); if (port == 0x64 && ((v ^ st_exp) & st_mask)) bad("status %02x, expected %02x (bits %02x)", v, st_exp, (v ^ st_exp) & st_mask); ticks(3); return v;
}
static void out8(int port, uint8_t v) { d->io_address = port & 15; d->io_cs = port == 0x60 || port == 0x64; d->ctl_cs = port >> 4 == 9; d->io_writedata = v; d->io_write = 1; tick(); d->io_write = 0; ticks(3); }

// ---------------------------------------------------------------- the program: interrupts, polling, commands
static struct { int isr1, isr12; uint32_t lo, hi; } pf = {0, 0, 10, 100};       // kind of the interrupt routines, clocks until a byte is read
static void other() {                                                          // accesses to other ports (the strobes are there, the chip selects are not), port 92h
  uint8_t a = one_in(2) ? 0 : 4; d->io_address = a; d->io_cs = d->ctl_cs = 0; d->io_writedata = rnd(); (one_in(2) ? d->io_read : d->io_write) = 1; tick(); d->io_read = d->io_write = 0; ticks(3);
  uint8_t g = rnd() & 2; out8(0x92, g); if (in8(0x92) != g || d->a20_enable != g >> 1) bad("port 92h: %02x written", g);
}
static uint32_t lat() { return logspan(pf.lo, pf.hi); }
static void (*x_isr1)() = nullptr, (*x_isr12)() = nullptr;                      // routines of a directed test
static void service() {
  while (IF && (pk || pm)) {
    bool k = pk; (k ? pk : pm) = false; IF = false; in_isr++; n.irq++; ticks(lat());
    if (k ? x_isr1 != nullptr : x_isr12 != nullptr) (k ? x_isr1 : x_isr12)();
    else switch (k ? pf.isr1 : pf.isr12) {
      case 0: { uint8_t s = in8(0x64), e = k ? 0x01 : 0x21; if ((s & 0x21) != e) bad("IRQ%d, but the status is %02x", k ? 1 : 12, s); ticks(lat()); in8(0x60); break; }
      case 1: in8(0x60); break;
      case 2: in8(0x60); ticks(logspan(1, GAP / 2)); in8(0x60); break;         // reads twice
      default: out8(0x64, 0xAD); in8(0x60); ticks(lat()); out8(0x64, 0xAE);    // like the BIOS: the keyboard is closed while a key is worked on
    }
    in_isr--; IF = true;
  }
}
static void cpu(uint64_t k) { service(); while (k--) { tick(); service(); } }
static bool poll() { uint8_t s = in8(0x64); if (!(s & 1)) { ticks(1); return false; } ticks(lat()); in8(0x60); if (one_in(6)) { ticks(logspan(1, GAP / 2)); in8(0x60); } return true; }
template <class F> static bool until(F ok, uint64_t limit, bool read = true) { uint64_t e = now + limit; while (!ok()) { if (now > e) return false; if (IF || !read) cpu(1 + rnd() % 12); else if (!poll()) ticks(rnd() % 12); } return true; }
static void work(uint64_t k) { if (IF) cpu(k); else until([] { return false; }, k); }              // the program works for some time and reads what comes
static uint64_t LONG() { return 40 * (2 * HOLD + 4ull * GAP + REP + 4ull * pf.hi) + 2ull * WAIT; }
static void input_free() { uint64_t e = now + LONG(); while (in8(0x64) & 2) { if (now > e) { bad("the input buffer stays full"); return; } if (IF) cpu(3); } }       // bit 1 of the status is 0: the next byte may be written
struct Cli { bool f; Cli() : f(IF) { service(); IF = false; } ~Cli() { IF = f; } };
static void to_kbd(uint8_t v) { Cli c; input_free(); out8(0x60, v); }
static void to_mouse(uint8_t v) { Cli c; input_free(); out8(0x64, 0xD4); input_free(); out8(0x60, v); }
static bool rude = false;                                                       // a program that does not always wait for bit 1 before a command to the controller, like many interrupt routines (AD, AE)
static void to_ctl(uint8_t v) { Cli c; if (!rude || !one_in(4)) input_free(); out8(0x64, v); }
static void to_ctl(uint8_t v, uint8_t p) { Cli c; input_free(); out8(0x64, v); input_free(); out8(0x60, p); }
static bool k_done() { if (due.on || !K.ans.empty()) return false; for (auto& e : qk) if (e.k == ANSWER) return false; return true; }
static bool m_done() { if (due.on || !M.ans.empty() || M.more) return false; for (auto& e : qm) if (e.k != REPLY) return false; return true; }
static void kbd(uint8_t v) { to_kbd(v); if (!until(k_done, LONG())) bad("command %02x to the keyboard: no complete answer", v); }
static void mouse(uint8_t v) { to_mouse(v); if (!until(m_done, LONG())) bad("command %02x to the mouse: no complete answer", v); }
static uint8_t ctl_ask(uint8_t v) {                                            // a controller command with a reply; polled, interrupts off
  Cli c; input_free(); out8(0x64, v); uint64_t e = now + LONG(); for (;;) { if (now > e) { bad("command %02x to the controller: no reply", v); return 0; } if (poll()) { bool any = false; for (auto& x : qk) any |= x.k == REPLY; if (!any) return last_reply; } }
}
static bool k_blocked() { return d->in_req && K.keys.size() > 48 && (C.kd || !K.on || K.par); }        // (keys wait for a keyboard that is off: the packets, too)
static bool all_read() { return ((hq.empty() && !d->in_req) || k_blocked()) && !h_taken && qk.empty() && qm.empty() && !due.on && !(K.can() && !C.kd) && !(M.can() && m_open()); }
static void settle(const char* when) {                                         // no more input: everything has to arrive
  bool on = hp.on; hp.on = false; uint64_t e = now + LONG(), p = now, k = 0;
  while (!all_read()) { uint64_t r = n.key + n.rep + n.pkt; if (r != k) { k = r; p = now; } if (now > e && now > p + LONG()) { bad("%s: not everything arrives: %zu packets, %zu keys, way %lld %lld %lld, %zu changes", when, hq.size() + d->in_req, K.keys.size(), (long long)(M.P[0] - M.Q[0]), (long long)(M.P[1] - M.Q[1]), (long long)(M.P[2] - M.Q[2]), M.way.size() - 1); break; } if (IF) cpu(20); else if (!poll()) ticks(20); }
  if (M.on && !M.remote && !M.par && !C.md && !M.settled()) bad("%s: the way of the mouse is off by %lld %lld %lld", when, (long long)(M.P[0] - M.Q[0]), (long long)(M.P[1] - M.Q[1]), (long long)(M.P[2] - M.Q[2])); hp.on = on;
}
static void reset_pc(uint32_t k) { d->io_read = d->io_write = 0; IF = false; in_isr = 0; d->rst_n = 0; ticks(k); d->rst_n = 1; n.rst++; ticks(4); }
static void setup(bool irq, bool m_on, bool wheel) {                           // after a reset: what a small operating system would do
  IF = false; to_ctl(0x60, 0x44 | (irq ? 3 : 0)); if (wheel) for (int r : {200, 100, 80}) { mouse(0xF3); mouse(r); } if (m_on) mouse(0xF4); IF = irq;
}
static void start(const char* name) { t_name = name; hq.clear(); h_keys.clear(); hp.on = false; h_stop = false; d->in_req = 0; h_btn = 0; x_isr1 = x_isr12 = nullptr; pf = {0, 0, 10, 100}; rude = false; reset_pc(20); }
static void alive(const char* when) {                                          // a new key and a new movement get through
  uint64_t k = n.key, r = n.rep; uint8_t b = M.B; key_bytes({0x1C}); key_bytes({0xF0, 0x1C}); mouse_event(3, -4, 0, b ^ 1); mouse_event(-3, 4, 0, b); settle(when);
  if (K.on && !K.par && !C.kd && n.key < k + 3) bad("%s: no new key", when); if (M.on && !M.remote && !C.md && n.rep < r + 2) bad("%s: no new report", when);
}
static void revive() {                                                         // whatever the state is: both devices on and open again
  Cli c; for (int i = 0; i < 4; i++) { poll(); } to_ctl(0xAE); to_ctl(0xA8); kbd(0xF4); mouse(0xF4); mouse(0xEA); to_ctl(0x60, 0x47);
}

// ---------------------------------------------------------------- tests: keys, movement, buttons
static void t_keys() {
  t_name = "keys"; for (auto& k : KEYS) if (set1(k.s2) != k.s1) bad("the table of this bench: key %02x gives %02x, not %02x", k.s2, set1(k.s2), k.s1);
  for (int v = 0; v < 10; v++) {                                               // translated or not; four kinds of interrupt routine, polling
    start("keys"); setup(v < 8, false, false); to_ctl(0x60, (v & 1 ? 0x04 : 0x44) | (v < 8 ? 3 : 0)); pf.isr1 = v >> 1; bool slow = pf.isr1 == 3;           // (kind 3 closes the interface: 8192 clocks a byte)
    std::vector<uint8_t> b; for (int c = 0; c < 256; c += slow ? 7 : 1) if (c != 0xF0) { b.push_back(c); b.push_back(0xF0); b.push_back(c); }
    for (size_t i = 0; i < b.size();) { Pkt p; std::memset(p.b, 0, 24); int k = 1 + rnd() % 16; for (p.b[6] = 0; p.b[6] < k && i < b.size(); p.b[6]++) p.b[8 + p.b[6]] = b[i++]; hq.push_back(p); }
    settle("every code"); pf.lo = 4; pf.hi = one_in(2) ? 40 : 40 * GAP; hp = {true, 40 * GAP, 1, 0, 0, 0, 0}; work((slow ? 200 : 600) * GAP); settle("typing"); alive("after typing");
  }
}
static const int EDGE[] = {0, 1, -1, 2, 127, -127, 128, -128, 254, -254, 255, -255, 256, -256, 257, -257, 510, -510, 511, -511, 1000, -1021};
static void t_move() {
  for (int v = 0; v < 4; v++) {                                                // 3 and 4 bytes, interrupts and polling
    bool wheel = v & 1; start("move"); setup(v < 2, true, wheel); pf.isr12 = v ? 0 : 2;
    for (int x : EDGE) for (int y : EDGE) { mouse_event(x, y, 0, 0); if (one_in(6)) settle("one movement"); } settle("sizes of movement"); uint64_t e = n.empty, r = n.rep;
    for (int s = 1; s > -2; s -= 2) { for (int z = 1; z < 129; z++) { mouse_event(one_in(4) ? s * z : 0, 0, s > 0 ? z & 127 : -z, 0); if (one_in(3)) settle("one turn of the wheel"); } settle("wheel"); } if (n.empty != e) bad("%llu of %llu reports without any news", (unsigned long long)(n.empty - e), (unsigned long long)(n.rep - r));
    for (int s = 0; s < 2; s++) for (int i = 0; i < 5; i++) mouse_event(s ? 32767 : -32768, i & 1 ? 32767 : -32768, s ? 127 : -128, 0); settle("more than 16 bits");
  }
}
static void t_buttons() {
  for (int v = 0; v < 6; v++) {
    start("buttons"); setup(v < 4, true, v & 1); pf.isr12 = v & 2; if (v >= 2) pf.hi = 3 * REP;                 // (a slow program: much waits)
    for (int a = 0; a < 8; a++) for (int b = 0; b < 8; b++) for (int m = 0; m < 3; m++) { mouse_event(m * 7, -m, 0, a); mouse_event(m * 300, m * 5, 0, b); if (one_in(8)) settle("a change"); } settle("every change of the buttons");
    for (int i = 0; i < 25; i++) {                                             // drag: press, move, release; double click; a click at the end of a long way: as fast as they are taken
      mouse_event(0, 0, 0, 1); for (int k = 0; k < i % 4; k++) mouse_event(20, 10, 0, 1); mouse_event(0, 0, 0, 0); mouse_event(-900, 700, 0, 2); mouse_event(0, 0, 0, 0); for (int k = 0; k < 4; k++) mouse_event(0, 0, 0, ~k & 1); mouse_event(-3, 1, -1, 0); if (one_in(4)) settle("drag and click");
    }
    settle("drags and clicks");
  }
}

// ---------------------------------------------------------------- tests: answers
static void talk(const char* what, bool m, std::initializer_list<int> send, std::initializer_list<int> want) {
  heard.clear(); for (int b : send) m ? mouse(b) : kbd(b); std::string a, w; char t[8]; for (auto& h : heard) { std::snprintf(t, 8, "%s%02x ", h.first == (m ? 2 : 1) ? "" : "!", h.second); a += t; } for (int b : want) { std::snprintf(t, 8, "%02x ", b); w += t; } if (a != w) bad("%s: answer %s, expected %s", what, a.c_str(), w.c_str());
}
static void t_answers() {
  for (int v = 0; v < 3; v++) {                                                // interrupts, polling, a slow program with interrupts
    start("answers"); setup(v != 1, false, false); if (v == 2) pf.lo = 100, pf.hi = 20 * GAP; const bool M_ = true, K_ = false;
    for (int t = 1; t >= 0; t--) {
      to_ctl(0x60, (t ? 0x44 : 0x04) | (v != 1 ? 3 : 0));
      talk("keyboard reset", K_, {0xFF}, {0xFA, 0xAA}); talk("keyboard identify", K_, {0xF2}, {0xFA, 0xAB, t ? 0x41 : 0x83}); talk("echo", K_, {0xEE}, {0xEE}); talk("resend", K_, {0xFE}, {0xEE});
      talk("LEDs", K_, {0xED, 0x05}, {0xFA, 0xFA}); if (d->leds != 5) bad("LEDs %d", d->leds); talk("code set", K_, {0xF0, 0x00}, {0xFA, 0xFA, t ? 0x41 : 0x02}); talk("code set 2", K_, {0xF0, 0x02}, {0xFA, 0xFA}); talk("repeat rate", K_, {0xF3, 0x20}, {0xFA, 0xFA});
      talk("keyboard off, on, defaults", K_, {0xF5, 0xF4, 0xF6}, {0xFA, 0xFA, 0xFA}); talk("a command instead of the LEDs", K_, {0xED, 0xF2}, {0xFA, 0xFA, 0xAB, t ? 0x41 : 0x83}); if (d->leds != 5) bad("LEDs %d", d->leds); talk("twice", K_, {0xED, 0xED, 0x02}, {0xFA, 0xFA, 0xFA}); talk("reset instead of a rate", K_, {0xF3, 0xFF}, {0xFA, 0xFA, 0xAA}); alive("after the keyboard's commands");
    }
    to_ctl(0x60, 0x44 | (v != 1 ? 3 : 0));
    talk("mouse reset", M_, {0xFF}, {0xFA, 0xAA, 0x00}); talk("mouse identify", M_, {0xF2}, {0xFA, 0x00}); talk("status", M_, {0xE9}, {0xFA, 0x00, 0x02, 0x64}); talk("rate, resolution, scaling", M_, {0xF3, 0x0A, 0xE8, 0x03, 0xE7}, {0xFA, 0xFA, 0xFA, 0xFA, 0xFA}); talk("status", M_, {0xE9}, {0xFA, 0x10, 0x03, 0x0A});
    talk("scaling off, remote", M_, {0xE6, 0xF0, 0xE9}, {0xFA, 0xFA, 0xFA, 0x40, 0x03, 0x0A}); talk("read, nothing new", M_, {0xEB}, {0xFA, 0x08, 0, 0}); mouse_event(5, -6, 0, 1); until([] { return !d->in_req; }, 1000); talk("read", M_, {0xEB}, {0xFA, 0x29, 0x05, 0xFA}); talk("read again", M_, {0xEB}, {0xFA, 0x09, 0, 0}); mouse_event(300, 0, 0, 4); until([] { return !d->in_req; }, 1000);
    talk("read, a long way", M_, {0xEB, 0xEB, 0xEB}, {0xFA, 0x09, 0xFF, 0, 0xFA, 0x0C, 0x2D, 0, 0xFA, 0x0C, 0, 0}); mouse_event(0, 0, 0, 7); mouse_event(0, 0, 0, 0); until([] { return !d->in_req && hq.empty(); }, 1000); cpu(50);
    talk("buttons one after the other", M_, {0xEB, 0xEB}, {0xFA, 0x0F, 0, 0, 0xFA, 0x08, 0, 0}); talk("stream, on", M_, {0xEA, 0xF4, 0xE9}, {0xFA, 0xFA, 0xFA, 0x20, 0x03, 0x0A}); mouse_event(0, 0, 0, 2); settle("right button"); talk("status, right button", M_, {0xE9}, {0xFA, 0x21, 0x03, 0x0A}); mouse_event(0, 0, 0, 5); settle("two buttons"); talk("status, left and middle", M_, {0xE9}, {0xFA, 0x26, 0x03, 0x0A}); talk("read in stream mode", M_, {0xEB}, {0xFA, 0x0D, 0, 0});
    talk("defaults", M_, {0xF6, 0xE9}, {0xFA, 0xFA, 0x06, 0x02, 0x64}); mouse_event(40, 0, 0, 0); settle("not reported"); talk("read while reporting is off", M_, {0xEB}, {0xFA, 0x08, 0, 0});
    talk("no wheel", M_, {0xF3, 200, 0xF3, 80, 0xF3, 100, 0xF2}, {0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0x00}); talk("wheel", M_, {0xF3, 200, 0xF3, 100, 0xF3, 80, 0xF2}, {0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0x03}); talk("read 4 bytes", M_, {0xEB}, {0xFA, 0x08, 0, 0, 0}); talk("defaults keep the wheel", M_, {0xF6, 0xF2}, {0xFA, 0xFA, 0x03});
    talk("a command instead of a parameter", M_, {0xF3, 0xF4, 0xE9}, {0xFA, 0xFA, 0xFA, 0x20, 0x02, 0x64}); talk("reset instead of a parameter", M_, {0xE8, 0xFF, 0xF2}, {0xFA, 0xFA, 0xAA, 0x00, 0xFA, 0x00}); talk("on", M_, {0xF4}, {0xFA}); alive("after the mouse's commands");
    // the controller
    for (int c : {0x47, 0x65, 0x74, 0x30, 0x00, 0x77, 0x44}) { to_ctl(0x60, c); uint8_t r = ctl_ask(0x20); if (r != c) bad("command byte %02x, written %02x", r, c); } to_ctl(0xA8); to_ctl(0xAE);
    to_ctl(0xA7); if (ctl_ask(0x20) != 0x64) bad("command A7"); to_ctl(0xA8); to_ctl(0xAD); if (ctl_ask(0x20) != 0x54) bad("command AD"); to_ctl(0xAE); if (ctl_ask(0x20) != 0x44) bad("command AE");
    if (ctl_ask(0xAA) != 0x55) bad("self-test"); if (ctl_ask(0xAB) != 0) bad("keyboard interface test"); if (ctl_ask(0xA9) != 0) bad("mouse interface test"); to_ctl(0x60, 0x44 | (v != 1 ? 3 : 0));
    for (int i = 0; i < 12; i++) { heard.clear(); uint8_t b = rnd(); to_ctl(0xD2 + (i & 1), b); until([] { return !heard.empty(); }, LONG()); if (heard.size() != 1 || heard[0].first != 1 + (i & 1) || heard[0].second != b) bad("command %02x: %zu bytes, first %02x", 0xD2 + (i & 1), heard.size(), heard.empty() ? 0 : heard[0].second); }
    alive("after the controller's commands");
    // the next command before the answer has been read
    for (int i = 0; i < 60; i++) { static const uint8_t MC[] = {0xEB, 0xFF, 0xE9, 0xF2, 0xEB}, NC[] = {0xF5, 0xF2, 0xE9, 0xFF, 0xEB, 0xF4}; to_mouse(MC[i % 5]); if (i & 1) until([] { return M.ans.empty(); }, LONG()); cpu(logspan(1, 6 * GAP)); mouse(NC[rnd() % 6]); cpu(5 * GAP); } mouse(0xF4); alive("after answers that were cut off");
  }
}

// ---------------------------------------------------------------- tests: commands in every clock around a byte that is handed over, packets around a command
static void t_race() {
  static const uint8_t KC[] = {0xF4, 0xFE, 0xEE, 0xF2, 0xED, 0xFF}, MC[] = {0xF4, 0xE9, 0xEB, 0xE6, 0xF5, 0xFF, 0xF2}; const uint32_t W = GAP + 4 * US + 12;
  for (uint8_t c : KC) {
    start("race"); setup(true, false, false); pf = {1, 1, 4, 10}; if (c == 0xFE) kbd(0xEE);
    for (uint32_t x = 0; x < W; x += x < 24 || x + 24 > W ? 1 : 3) for (int at = 1; at < 5; at++) {              // x clocks after byte number "at" of E0 F0 75 1C F0 1C
      uint64_t e = n.kb + at; key_bytes({0xE0, 0xF0, 0x75}); key_bytes({0x1C, 0xF0, 0x1C}); while (n.kb < e) cpu(1); cpu(x); Cli i; out8(0x60, c); IF = true; until(k_done, LONG()); if (c == 0xED) kbd(x & 7); settle("command and key");
    }
  }
  for (uint8_t c : MC) for (int w = 0; w < 2; w++) {
    start("race"); setup(true, true, w); pf = {1, 1, 4, 10};
    for (uint32_t x = 0; x < W; x += x < 24 || x + 24 > W ? 1 : 7) for (int at = 1; at <= 3 + w; at++) {
      uint64_t e = n.mb + at; int b = h_btn ^ 1; { Cli i; out8(0x64, 0xD4); } mouse_event(260, -3, w, b); while (n.mb < e) cpu(1); cpu(x); { Cli i; if (n.mb - e < 2) out8(0x60, c); else out8(0x60, 0xE6); } until(m_done, LONG());
      if (c == 0xFF && w) for (int r : {200, 100, 80}) { mouse(0xF3); mouse(r); } if (!M.on) mouse(0xF4); mouse_event(-260, 3, -w, b); settle("command and report");
    }
  }
  start("race"); setup(true, true, false); pf = {1, 1, 4, 10};                  // the next command while the answer to the last one is handed over
  for (int m = 0; m < 2; m++) for (uint32_t x = 0; x < GAP + 50; x += x < 6 || x + 16 > GAP ? 1 : 9) for (int at = 1; at < 4 + m; at++) {
    uint64_t& c = m ? n.mb : n.kb; uint64_t e = c + at; m ? to_mouse(0xE9) : to_kbd(0xF2); while (c < e) cpu(1); cpu(x);
    { uint8_t v = m ? 0xF2 : one_in(2) ? 0xFE : 0xEE; m ? to_mouse(v) : to_kbd(v); } until([] { return k_done() && m_done(); }, LONG()); if (!(x & 7)) alive("command after command");
  }
  start("race"); setup(true, true, false); pf = {1, 1, 4, 10};                  // packets that are taken around a command
  for (int c = 0; c < 6; c++) for (int x = 0; x < 40; x++) for (int k = 0; k < 2; k++) {
    static const uint8_t PC[] = {0xF4, 0xF5, 0xFF, 0xF4, 0xFF, 0xF5}; bool m = c < 3; if (m) { Cli i; out8(0x64, 0xD4); } int b = h_btn; for (int i = 0; i < 1 + k * 3; i++) { mouse_event(5 + i, 7, 0, b ^= 1); key_bytes({0x1C, 0xF0, 0x1C, 0x32, 0xF0, 0x32, 0xE0, 0x75, 0xE0, 0xF0, 0x75, 0x1C, 0xF0, 0x1C, 0x1B, 0x23}); }
    { Cli i; ticks(x); out8(0x60, PC[c]); } until([] { return k_done() && m_done(); }, LONG()); if (!K.on) kbd(0xF4); if (!M.on) mouse(0xF4); alive("packet and command");
  }
  start("race"); setup(true, false, false); pf = {1, 1, 4, 10};                 // "read data" (EB), the interface closed before the answer, a key makes the input buffer free: the next command is answered, the report must not come any more
  for (int x = 0; x < 24; x++) {
    static const uint8_t EC[] = {0xF2, 0xE9, 0xF5, 0xE6}; mouse(0xE6); { Cli i; out8(0x64, 0xD4); out8(0x60, 0xEB); ticks(x); out8(0x64, 0xA7); } uint64_t k = n.key; key_bytes({0x1C});
    until([k] { return n.key > k && qk.empty(); }, LONG()); mouse(EC[x & 3]); cpu(6 * GAP); to_ctl(0xA8); cpu(6 * GAP);
  } alive("EB and the next command");
  for (int m = 0; m < 2; m++) {                                                 // the interface is closed right behind a command, before its answer: bit 1 has to fall, the next byte for the controller must not get lost, the answer comes when the interface is open again
    start("race"); setup(false, m, false); const uint8_t off = m ? 0xA7 : 0xAD, on = m ? 0xA8 : 0xAE, cb = m ? 0x64 : 0x54;
    for (uint32_t x = 0; x < GAP + 30; x += x < 6 || x + 20 > GAP ? 1 : 11) for (int y = 0; y < 5; y++) {
      m ? mouse(0xE6) : kbd(0xF4); ticks(x); if (m) out8(0x64, 0xD4); out8(0x60, m ? 0xE6 : 0xF4); ticks(y < 4 ? y : 9); out8(0x64, off); input_free();
      if (y & 1) { to_ctl(0x60, cb); if (ctl_ask(0x20) != cb) bad("the command byte written behind %02x is lost", off); } heard.clear(); to_ctl(on); until([m] { return m ? m_done() : k_done(); }, LONG());
    } alive("closed behind a command");
  }
  for (int v = 0; v < 4; v++) {                                                 // port 60h is read without a look at the status, in every clock around a byte that is handed over: nothing gets lost
    bool m = v & 1; start("race"); setup(false, m, false); to_ctl(0x60, v & 2 ? 0x04 : 0x44); uint64_t& c = m ? n.mb : n.kb;
    for (int x = 0; x < 20; x++) { if (m) mouse_event(3, 1, 0, 0); else key_bytes({0x1C, 0xF0, 0x1C}); for (int at = 0; at < 3; at++) { uint64_t e = c + 1, w = now + LONG(); while (c < e && now < w) tick(); ticks(x); in8(0x60); ticks(20); while (poll()) {} } } settle("read blindly"); alive("read blindly");
  }
  for (int m = 0; m < 2; m++) { start("race"); setup(false, m, false); to_ctl(0x60, 0x44); for (int x = 0; x < 160; x++) {                                         // the self-test of the controller while a byte comes: 55 is the next byte the program reads
      if (m) mouse_event(1, 1, 0, 0); else key_bytes({0x1C}); uint64_t e = (m ? n.mb : n.kb) + 1; while ((m ? n.mb : n.kb) < e) tick(); if (x >= 60) ticks(x - 60); else { ticks(400 + (x & 7)); in8(0x60); ticks(x / 8); }
      out8(0x64, 0xAA); int k = 0; while (!(in8(0x64) & 1) && ++k < 50) ticks(1); heard.clear(); in8(0x60); if (heard.empty() || heard[0].second != 0x55) bad("self-test: the first byte is not 55"); until([] { return all_read(); }, LONG()); if (m) { mouse(0xF4); }
  } alive("after self-tests"); }
}

// ---------------------------------------------------------------- tests: nothing stops the other device or the host
static void t_hang() {
  static const char* W[] = {"mouse never enabled", "mouse on, interface closed with A7", "mouse on, interface closed with the command byte (int 15h C200, BH = 0)", "mouse in remote mode", "mouse waits for a parameter", "mouse switched off", "keyboard waits for a parameter", "keyboard closed with AD", "keyboard switched off"};
  for (int s = 0; s < 9; s++) for (int irq = 0; irq < 2; irq++) {
    start("hang"); setup(irq, s != 0, s & 1); pf.isr1 = irq; mouse_event(20, 0, 0, 0); settle("start"); cpu(rnd() % REP); mouse_event(2, 2, 0, 1); cpu(rnd() % 100);
    switch (s) { case 1: to_ctl(0xA7); break; case 2: to_ctl(0x60, irq ? 0x65 : 0x64); break; case 3: mouse(0xF0); break; case 4: mouse(0xE8); break; case 5: mouse(0xF5); break; case 6: kbd(0xED); break; case 7: to_ctl(0xAD); break; case 8: kbd(0xF5); break; }
    bool m = s < 6; for (int i = 0; i < 40; i++) { if (m) { mouse_event(3, -1, 1, i & 1); key_bytes({0x1C, 0xF0, 0x1C}); } else { if (i < 17) key_bytes({0x1C, 0xF0, 0x1C}); mouse_event(3, -1, 1, i & 1); } }                     // (17 x 3 key bytes: more than the queue has room for)
    uint64_t k = n.key, r = n.rep; uint64_t e = now + 160 * (GAP + 200) + 40 * REP + LONG(); while (now < e && (m ? n.key < k + 120 : n.rep < r + 40)) if (IF) cpu(10); else if (!poll()) ticks(10);
    if (m && n.key < k + 120) bad("%s: %llu of 120 key bytes arrive", W[s], (unsigned long long)(n.key - k)); if (!m && n.rep < r + 40) bad("%s: %llu of 40 reports arrive", W[s], (unsigned long long)(n.rep - r));
    M.restart(); revive(); alive(W[s]);                                         // (what a mouse that may not report has kept is not compared: mouse on again)
  }
  start("hang"); setup(true, true, false);                                     // both interfaces closed and opened for ever new keys and reports
  for (int i = 0; i < 12; i++) { hp = {true, GAP, 2, 2, 5, 0, 0}; cpu(REP); to_ctl(i & 1 ? 0xAD : 0xA7); cpu(3 * REP); to_ctl(i & 1 ? 0xAE : 0xA8); cpu(3 * REP); hp.on = false; } settle("interfaces closed and opened"); alive("interfaces closed and opened");
  for (int i = 0; i < 3; i++) { Cli c; hp = {true, GAP, 4, 2, 4, 0, 0}; ticks(i ? WAIT + WAIT / 2 : WAIT / 4); hp.on = false; IF = c.f; settle("the program reads nothing for a long time"); alive("the program reads nothing for a long time"); }
}

// ---------------------------------------------------------------- tests: resets, a fast host
static void t_reset() {
  start("reset"); for (int i = 0; i < 400; i++) {
    setup(one_in(2), !one_in(4), one_in(2)); pf = {(int)(rnd() % 3), (int)(rnd() % 3), 4, one_in(3) ? 10 * GAP : 60}; hp = {true, one_in(3) ? 0 : rnd() % 1000, 3, 2, 6, 4, 6}; work(logspan(1, 6000));
    if (one_in(3)) { Cli c; input_free(); if (one_in(2)) out8(0x64, 0xD4); out8(0x60, 0xF2); } if (one_in(4)) { Cli c; input_free(); out8(0x64, 0xFE); if (d->output_reset_n) bad("command FE does not reset the PC"); } reset_pc(one_in(3) ? 1 + rnd() % 3 : 16); if (!d->output_reset_n) bad("still in reset"); if (in8(0x64) != 0x18) bad("status after a reset"); if (one_in(4)) { hp.on = false; settle("after a reset"); alive("after a reset"); }
  }
}
static void t_fast() {
  for (int v = 0; v < 5; v += few(1, 3)) {                                     // packets as fast as they are taken
    start("fast"); setup(v != 4, true, v & 1); pf = {v & 3, v & 3 ? 2 : 0, 4, v == 1 ? 10 * GAP : 30}; if (pf.isr1 == 3) pf.isr1 = 1; hp = {true, 0, v == 2 ? 30 : 4, 1, v == 3 ? 100 : 5, few(6, 0), 8}; const uint64_t T = (uint64_t)few(120, 10) * REP; uint64_t t0 = now, p0 = n.pkt, k0 = n.key, r0 = n.rep; max_p = 0;
    work(T); double ms = (now - t0) / 1000.0 / US; std::printf("  fast %d: %.1f ms, a millisecond: %.0f packets taken, %.1f key bytes, %.2f reports; longest wait of a packet without any progress %.0f us\n", v, ms, (n.pkt - p0) / ms, (n.key - k0) / ms, (n.rep - r0) / ms, (double)max_p / US);
    if ((n.rep - r0) > (now - t0) / REP + 2) bad("more than one report in the report time"); if (v != 1 && (n.rep - r0) < (now - t0) / REP / 3) bad("only %llu reports", (unsigned long long)(n.rep - r0)); settle("as fast as possible"); alive("as fast as possible");
  }
}

// ---------------------------------------------------------------- tests: the start sequences of real programs
// The BIOS of this PC (soc/firmware/boot0_pci.rom), call for call as in its machine code. It waits without a time limit, with interrupts off, and takes the next byte for the
// answer: a key or a report between a command and its answer stops the PC or loses the answer.
struct Unlucky {}; static uint64_t b_bytes, b_calls, b_again;                 // a byte came after the call had begun and before its command was written: that stops this BIOS on every PC; the call is repeated
static void b_mark() { b_bytes = n.kb + n.mb; }
static void b_sent() { if (w_bytes != b_bytes) throw Unlucky(); }
static uint8_t inb(int p) { ticks(span(1, GAP / 60)); return in8(p); }          // (a call of a function for every access: on the board some microseconds, the gap is 300)
static void outb(int p, uint8_t v) { ticks(span(1, GAP / 60)); out8(p, v); }
template <class F> static void b_wait(const char* w, F f) { uint64_t e = now + LONG(); while (!f()) if (now > e) { bad("the BIOS waits for ever: %s", w); throw Stop(); } }
static void b_free(const char* w) { b_wait(w, [] { return !(inb(0x64) & 2); }); }
static uint8_t b_getmouse() { b_wait("byte of the mouse (status 21h)", [] { return (inb(0x64) & 0x21) == 0x21; }); uint8_t v = inb(0x60); b_mark(); return v; }
static uint8_t b_cmdbyte(uint8_t off, uint8_t on) {                            // 493Fh and 4A20h: read the command byte, change it, write it
  b_free("command byte"); outb(0x64, 0x20); b_sent(); b_wait("command byte", [] { return inb(0x64) & 1; }); uint8_t x = C.cb, c = inb(0x60); b_mark(); if (c != x) bad("the BIOS takes %02x for the command byte %02x", c, x); b_free("command byte"); outb(0x64, 0x60); outb(0x60, (c & ~off) | on); return c;
}
static uint8_t b_inhibit() { return b_cmdbyte(0x02, 0x20); }
static void b_enable() { b_cmdbyte(0x20, 0x02); }
static uint8_t b_ask(uint8_t v) { b_free("command to the mouse"); outb(0x64, 0xD4); outb(0x60, v); b_sent(); uint8_t a = b_getmouse(); if (a != 0xFA) bad("the BIOS sends %02x to the mouse and reads %02x", v, a); return a; }
template <class F> static void b_call(F f) {                                    // a call: the interrupts that wait are served before it, then they are off
  Cli c; for (int k = 0;; k++) {
    until([] { return qk.empty() && qm.empty() && !d->obf; }, LONG()); b_mark(); b_calls++; try { f(); return; } catch (Unlucky&) { b_again++; }
    uint8_t cb = C.cb; until([] { return k_done() && m_done(); }, LONG()); if (K.par) kbd(0); if (M.par) mouse(100); to_ctl(0x60, cb); if (k > 30) { bad("the BIOS never gets through"); return; }
  }
}
static struct { int size, at, dx, dy, dz; uint8_t btn; uint32_t clicks; uint8_t b[4]; } drv;       // the driver behind int 74h: what it makes of the packets
static void b_int74() {
  uint8_t s = inb(0x64); if ((s & 0x21) != 0x21) return; drv.b[drv.at++] = inb(0x60); if (drv.at < drv.size) return; drv.at = 0; uint8_t f = drv.b[0];
  drv.dx += drv.b[1] - (f & 0x10 ? 256 : 0); drv.dy += drv.b[2] - (f & 0x20 ? 256 : 0); if (drv.size == 4) drv.dz += (int8_t)drv.b[3]; if (f & ~drv.btn & 7) drv.clicks++; drv.btn = f & 7;
}
static void b_int09() { out8(0x64, 0xAD); ticks(20); in8(0x60); in_isr--; IF = true; cpu(span(100, 400)); IF = false; in_isr++; out8(0x64, 0xAE); }
static void b_reset() {                                                        // CB00h, our own part of the BIOS (soc/firmware/patch_bios_pci.py): D4 FF, then the three bytes of the answer; a key that was on its way is thrown away
  static const uint8_t R[] = {0xFA, 0xAA, 0x00}; b_free("reset of the mouse"); outb(0x64, 0xD4); b_free("reset of the mouse"); outb(0x60, 0xFF);
  for (int i = 0; i < 3;) { uint8_t s = 0; b_wait("answer to the reset of the mouse", [&] { return (s = inb(0x64)) & 1; }); uint8_t v = inb(0x60); if (!(s & 0x20)) continue; if (v != R[i]) bad("the BIOS resets the mouse: byte %d of the answer is %02x", i, v); i++; } b_mark();
}
static uint8_t b_int15(int ax, int bh) {                                       // int 15h, AH = C2h; returns BH (or the answer)
  uint8_t r = 0; b_call([&] { switch (ax & 0xFF) {
    case 0: b_inhibit(); if (bh) { b_ask(0xF4); b_enable(); } break;
    case 1: case 5: if ((ax & 0xFF) == 5) { drv.size = bh; drv.at = 0; } b_inhibit(); b_reset(); r = 0xAA; break;
    case 2: { static const uint8_t R[] = {10, 20, 40, 60, 80, 100, 200}; b_ask(0xF3); b_ask(R[bh]); break; }
    case 3: { uint8_t o = b_inhibit(); b_free("command byte"); outb(0x64, 0x60); outb(0x60, o); break; }
    case 4: b_inhibit(); b_ask(0xF2); r = b_getmouse(); break;
    case 6: { uint8_t o = b_inhibit(); b_ask(bh == 1 ? 0xE6 : 0xE7); b_free("command byte"); outb(0x64, 0x60); outb(0x60, o); break; }
  } });
  return r;
}
static void b_leds(uint8_t l) {                                                // 450Ah: Caps Lock and the like have changed; interrupts off, the next byte is taken for the answer
  b_call([&] {
    outb(0x60, 0xED); b_sent(); b_wait("answer to ED", [] { return inb(0x64) & 1; }); uint8_t a = inb(0x60); b_mark(); if (a != 0xFA) { bad("the BIOS sets the LEDs and reads %02x: it gives up", a); return; }
    outb(0x60, l); b_sent(); b_wait("answer to the LEDs", [] { return inb(0x64) & 1; }); a = inb(0x60); if (a != 0xFA) bad("the BIOS sets the LEDs and reads %02x at the end", a);
  });
}
static void b_post() {                                                         // 0C1Eh: read everything, then command byte 65h: keys as set 1 with IRQ1, mouse closed
  IF = false; b_free("start"); for (int k = 0; k < 40; k++) if (inb(0x64) & 1) { inb(0x60); k = 0; } outb(0x64, 0x60); b_free("start"); outb(0x60, 0x65); b_free("start"); x_isr1 = b_int09; x_isr12 = b_int74; IF = true;
}
static void t_bios() {
  // the BIOS of Bochs as it is distributed: self-tests, reset of the keyboard
  start("bios"); hp = {true, 20 * GAP, 2, 2, 9, 0, 0}; for (int i = 0; i < 6; i++) {
    reset_pc(16); for (int k = 0; k < 60; k++) if (inb(0x64) & 1) { inb(0x60); k = 0; h_stop = true; } h_stop = i & 1;                    // (keys are typed while it starts)
    auto say = [](int port, uint8_t v, std::initializer_list<int> w) { outb(port, v); b_free("start"); for (int x : w) { b_wait("start", [] { return inb(0x64) & 1; }); uint8_t a = inb(0x60); if (a != x) bad("start of the BIOS: %02x to port %02x gives %02x, expected %02x", v, port, a, x); } };
    if (d->obf) continue; say(0x64, 0xAA, {0x55}); say(0x64, 0xAB, {0x00}); outb(0x64, 0xAE); outb(0x64, 0xA8); say(0x60, 0xFF, {0xFA, 0xAA}); say(0x60, 0xF5, {0xFA}); outb(0x64, 0x60); b_free("start"); outb(0x60, 0x61); b_free("start"); say(0x60, 0xF4, {0xFA}); h_stop = false; x_isr1 = b_int09; IF = true; cpu(20 * GAP); IF = false; until([] { return all_read(); }, 200 * GAP);
  }
  // the BIOS of this PC: LEDs while the mouse moves, services for the mouse while keys are typed
  start("bios"); b_post(); if (b_int15(0xC205, 3) != 0xAA) bad("int 15h C205"); b_int15(0xC203, 3); if (b_int15(0xC204, 0) != 0) bad("int 15h C204: not a mouse with 3 bytes"); b_int15(0xC200, 1);
  const int N = few(60, 25); hp = {true, 3 * GAP, 2, 1, 12, 0, 0}; for (int i = 0; i < N; i++) { cpu(rnd() % (2 * REP)); b_leds(i & 7); if (d->leds != (i & 7)) bad("LEDs %d", d->leds); }
  for (int i = 0; i < N; i++) { cpu(rnd() % (2 * REP)); switch (i % 5) { case 0: b_int15(0xC203, 2); break; case 1: b_int15(0xC206, 1 + (i & 1)); break; case 2: b_int15(0xC202, i % 7); break; case 3: if (b_int15(0xC204, 0) != 0) bad("int 15h C204"); cpu(rnd() % (2 * REP)); b_int15(0xC200, 1); break; default: b_int15(0xC200, 0); cpu(rnd() % REP); b_int15(0xC200, 1); } }
  settle("BIOS services"); alive("BIOS services"); std::printf("  bios: %llu calls, %llu of them again because a byte came just before their command\n", (unsigned long long)b_calls, (unsigned long long)b_again); if (b_again * 2 > b_calls) bad("too many calls are spoiled");
}
static void t_dos() {                                                          // a mouse driver for DOS on top of int 15h, without and with the wheel; games that read port 60h twice
  for (int w = 0; w < 2; w++) for (int again = 0; again < 2; again++) {
    start("dos"); b_post(); std::memset(&drv, 0, sizeof drv); hp = {true, 30 * GAP, 3, 0, 0, 0, 0}; if (again) { hp.moves = 2; hp.btn = 7; }           // (the mouse moves while the driver starts)
    if (b_int15(0xC205, 3) != 0xAA) bad("int 15h C205"); b_int15(0xC203, 3); b_int15(0xC206, 1);
    if (w) { b_int15(0xC205, 4); b_int15(0xC202, 6); b_int15(0xC202, 5); b_int15(0xC202, 4); if (b_int15(0xC204, 0) != 3) bad("the driver does not find the wheel"); } else if (b_int15(0xC204, 0) != 0) bad("kind of mouse");
    b_int15(0xC202, 5); hp.moves = hp.btn = 0; if (d->in_req) until([] { return !d->in_req; }, LONG()); b_int15(0xC200, 1); int64_t s[3]; std::memcpy(s, M.P, sizeof s); drv.btn = M.B; drv.at = 0; drv.dx = drv.dy = drv.dz = 0; drv.clicks = 0; if (again) { x_isr1 = nullptr; pf.isr1 = 2; }
    hp = {true, 5 * GAP, 4, 1, 0, 5, 3}; cpu(few(50, 8) * REP); hp.on = false; settle("movement"); const int N = few(20, 5); mouse_event(0, 0, 0, 0); settle("no button"); uint32_t c0 = drv.clicks; for (int i = 0; i < N; i++) { mouse_event(9, 9, 0, 1); mouse_event(0, 0, 0, 0); } settle("clicks");
    if (drv.dx != M.P[0] - s[0] || drv.dy != M.P[1] - s[1] || (w && drv.dz != M.P[2] - s[2]) || drv.clicks != c0 + N) bad("the driver has %d %d %d and %u clicks, the host has sent %lld %lld %lld and %d", drv.dx, drv.dy, drv.dz, drv.clicks - c0, (long long)(M.P[0] - s[0]), (long long)(M.P[1] - s[1]), (long long)(M.P[2] - s[2]), N);
    b_int15(0xC200, 0); for (int i = 0; i < few(30, 8); i++) mouse_event(1, 1, 0, i & 1); key_bytes({0x1C, 0xF0, 0x1C}); uint64_t k = n.key; until([k] { return n.key >= k + 3; }, 2 * LONG()); if (n.key < k + 3) bad("the driver has closed the mouse, the user clicks: the keyboard is dead"); M.restart(); b_int15(0xC200, 1); alive("driver on again");
  }
}
static int w_step; static uint8_t w_leds;                                      // Windows sets the LEDs from its interrupt routine: ED, answer, LEDs, answer
static void w_isr1() {
  uint8_t s = in8(0x64); if ((s & 0x21) != 0x01) { bad("IRQ1, but the status is %02x", s); return; } uint8_t v = in8(0x60);
  if (v == 0x3A && !w_step) { w_step = 1; input_free(); out8(0x60, 0xED); } else if (v == 0xFA && w_step == 1) { w_step = 2; input_free(); out8(0x60, w_leds ^= 4); } else if (v == 0xFA && w_step == 2) w_step = 0;
}
// VKD and VMOUSE of Windows 98, from their machine code (VMM32.VXD). VKD changes nothing at the keyboard; VMOUSE sets up the mouse with calls of the BIOS only and then reads the port itself.
static struct { uint8_t b[4]; int at, dx, dy, dz; } vm;
static void w_isr12() {
  uint8_t s = in8(0x64); if ((s & 0x21) != 0x21) { bad("IRQ12, but the status is %02x", s); return; } vm.b[vm.at++] = in8(0x60); if (vm.at < 4) return; vm.at = 0; const uint8_t* b = vm.b;
  if (!(b[0] & 8) || (b[3] > 7 && b[3] < 0xF8) || (b[0] == 0xAA && !b[1])) bad("VMOUSE does not believe %02x %02x %02x %02x and sets up the mouse again", b[0], b[1], b[2], b[3]);
  vm.dx += b[1] - (b[0] & 0x10 ? 256 : 0); vm.dy += b[2] - (b[0] & 0x20 ? 256 : 0); vm.dz += (int8_t)b[3];
}
static void w_start() {
  { Cli c; to_ctl(0xAD); while (poll()) {} uint8_t e = C.cb, b = ctl_ask(0x20); if (b != e) bad("VKD reads command byte %02x, expected %02x", b, e); to_ctl(0xAE); }
  b_int15(0xC205, 3); b_int15(0xC201, 0); for (int r : {6, 5, 4}) b_int15(0xC202, r); if (b_int15(0xC204, 0) != 3) bad("VMOUSE does not find the wheel"); b_int15(0xC203, 3); b_int15(0xC206, 1); b_int15(0xC202, 2);
}
static void t_win98() {
  for (int v = 0; v < 6; v++) {                                                 // a DOS driver has left the mouse switched on; the user moves it and types while Windows starts; twice, as after "restart Windows"
    start("win98"); b_post(); b_int15(0xC205, 3); b_int15(0xC200, 1); hp = {true, (v & 1 ? 2 : 20) * GAP, v < 2 ? 0 : 3, 1, 6, 9, 9}; cpu(rnd() % (4 * REP));
    for (int k = 0; k < 2; k++) {
      uint64_t c0 = b_calls, a0 = b_again; w_start(); if (v < 2 && b_again - a0 > 1) bad("%llu of %llu calls of VMOUSE are spoiled by reports", (unsigned long long)(b_again - a0), (unsigned long long)(b_calls - c0));       // (the first one can be: the mouse is still open)
      bool on = hp.on; hp.on = false; if (d->in_req) until([] { return !d->in_req; }, LONG()); b_int15(0xC200, 1); int64_t s[3]; std::memcpy(s, M.P, sizeof s); vm = {}; x_isr1 = w_isr1; x_isr12 = w_isr12; w_step = w_leds = 0; hp.on = on; cpu(few(12, 5) * REP); hp.on = false; settle("VMOUSE"); alive("VMOUSE");
      if (vm.at || vm.dx != M.P[0] - s[0] || vm.dy != M.P[1] - s[1] || vm.dz != M.P[2] - s[2]) bad("VMOUSE has %d %d %d and %d bytes, the host has sent %lld %lld %lld", vm.dx, vm.dy, vm.dz, vm.at, (long long)(M.P[0] - s[0]), (long long)(M.P[1] - s[1]), (long long)(M.P[2] - s[2])); hp.on = true;
    }
    // Windows ends ("restart in MS-DOS mode"): VMOUSE calls C201, C207 and C200; the DOS driver from before has the mouse again and knows packets of 3 bytes only
    hp.on = false; settle("the end of Windows"); x_isr1 = b_int09; x_isr12 = b_int74; std::memset(&drv, 0, sizeof drv); drv.size = 3; b_int15(0xC201, 0); if (b_int15(0xC204, 0) != 0) bad("the mouse still has its wheel in DOS"); b_int15(0xC200, 1);
    int64_t s[3]; std::memcpy(s, M.P, sizeof s); drv.btn = M.B; uint8_t b = M.B; for (int i = 0; i < 5; i++) { mouse_event(10, -3 * i, 1, b); if (i & 1) settle("DOS again"); } mouse_event(0, 0, 0, b ^ 1); mouse_event(0, 0, 0, b); settle("DOS again");
    if (drv.at || drv.dx != 50 || drv.dy != -30 || drv.dx != M.P[0] - s[0] || drv.dy != M.P[1] - s[1] || drv.clicks != 1) bad("back in DOS the driver has %d %d, %u clicks and %d bytes, the host has sent 50 -30 and a click", drv.dx, drv.dy, drv.clicks, drv.at);
  }
  for (int v = 0; v < 2; v++) {
    start("win98"); hp = {true, 40 * GAP, 3, v ? 2 : 0, v ? 9 : 0, 0, 0}; b_post(); cpu(3 * REP); { Cli c; until([] { return all_read(); }, LONG()); }       // Windows starts from DOS; the user already moves the mouse and types
    { // keyboard: closed while the command byte is changed, reset, identify, LEDs, repeat rate
      Cli c; to_ctl(0xAD); to_ctl(0xA7); while (poll()) {} uint8_t b = ctl_ask(0x20); if (b != 0x75) bad("Windows reads command byte %02x", b); to_ctl(0x60, 0x44); to_ctl(0xAE);
      talk("keyboard: reset", false, {0xFF}, {0xFA, 0xAA}); talk("keyboard: identify", false, {0xF5, 0xF2}, {0xFA, 0xFA, 0xAB, 0x41}); talk("keyboard: LEDs, rate, on", false, {0xED, 0x00, 0xF3, 0x20, 0xF4}, {0xFA, 0xFA, 0xFA, 0xFA, 0xFA});
      // mouse: reset, identify, knock for the wheel, identify, resolution, rate, on
      kbd(0xF5); to_ctl(0xA8); talk("mouse: reset", true, {0xFF}, {0xFA, 0xAA, 0x00}); talk("mouse: identify", true, {0xF2}, {0xFA, 0x00}); talk("mouse: knock", true, {0xF3, 200, 0xF3, 100, 0xF3, 80}, {0xFA, 0xFA, 0xFA, 0xFA, 0xFA, 0xFA}); talk("mouse: identify", true, {0xF2}, {0xFA, 0x03});
      talk("mouse: resolution, rate, scaling", true, {0xE8, 0x03, 0xF3, 60, 0xE6}, {0xFA, 0xFA, 0xFA, 0xFA, 0xFA}); hp.on = false; until([] { return !d->in_req; }, LONG()); talk("mouse: status", true, {0xE9}, {0xFA, (M.B & 1) << 2 | (M.B >> 2 & 1) << 1 | (M.B >> 1 & 1), 0x03, 60}); talk("mouse: on", true, {0xF4}, {0xFA}); kbd(0xF4); to_ctl(0x60, 0x47);
    }
    x_isr1 = w_isr1; x_isr12 = nullptr; w_step = w_leds = 0; pf = {0, 0, 10, GAP}; IF = true; hp = {true, 6 * GAP, 3, 1, 9, 7, 5}; int caps = 0;
    for (int i = 0; i < few(25, 7); i++) { cpu(3 * REP); key_bytes({0x58, 0xF0, 0x58}); caps++; } hp.on = false; settle("Windows"); if (w_step || d->leds != w_leds) bad("LEDs %d, Windows has set %d (step %d)", d->leds, w_leds, w_step); x_isr1 = nullptr; alive("Windows");
    // back to DOS and to Windows again: the BIOS closes the mouse, the next start finds everything as it was left
    mouse_event(5, 5, 1, 1); mouse_event(5, 5, 1, 0); if (v) settle("before the next start"); talk("mouse: reset", true, {0xFF, 0xF2}, {0xFA, 0xAA, 0x00, 0xFA, 0x00}); mouse(0xF4); alive("second start");
  }
}

// ---------------------------------------------------------------- tests: anything at any moment
static int size_pc = 100;
static void t_random() {
  int phases = std::max(1, few(4000, 200) * size_pc / 10000);
  for (int p = 0; p < phases; p++) {
    start("random"); rude = one_in(2); bool irq = !one_in(3); setup(irq, !one_in(6), one_in(2)); pf = {one_in(8) ? 3 : (int)(rnd() % 3), (int)(rnd() % 3), 4, (uint32_t)(one_in(3) ? 40 * GAP : one_in(2) ? 3 * GAP : 40)};
    hp = {true, one_in(4) ? 0 : logspan(20, 8 * GAP), one_in(4) ? 1 : 3, one_in(6) ? 0 : 2, 4 + (int)(rnd() % 30), 2 + (int)(rnd() % 20), one_in(2) ? 6 : 0};
    int many = few(120, 40); bool cmds = !one_in(5);
    for (int i = 0; i < many; i++) {
      if (IF) cpu(logspan(1, 10 * GAP)); else { uint64_t e = now + logspan(1, 10 * GAP); while (now < e) if (!poll()) ticks(rnd() % 20); }
      if (!cmds) continue; int a = rnd() % 100; bool wait = !one_in(4);
      if (one_in(12)) { Cli c; bool m = one_in(2); m ? to_mouse(one_in(2) ? 0xF2 : 0xE9) : to_kbd(one_in(2) ? 0xF2 : 0xEE); ticks(logspan(1, 2 * GAP)); out8(0x64, m ? 0xA7 : 0xAD); if (one_in(2)) ticks(logspan(1, 4 * GAP)); to_ctl(m ? 0xA8 : 0xAE); continue; }       // (closed behind a command, perhaps before its answer)
      if (a < 22) { static const uint8_t KC[] = {0xFF, 0xF2, 0xEE, 0xED, 0xF0, 0xF3, 0xF4, 0xF5, 0xF6, 0xFE, 0xED, 0xED, 0xF2, 0xF4}; uint8_t c = KC[rnd() % 14]; if (c == 0xFE && !K.last.v) c = 0xEE; to_kbd(c); if (wait) until(k_done, LONG());
        if (K.par || due.on) { if (!wait) cpu(logspan(1, 2 * GAP)); if (!one_in(8)) { to_kbd(c == 0xF0 ? (one_in(2) ? 0 : 2) : rnd() & 7); if (wait) until(k_done, LONG()); } } if (c == 0xF5 && !one_in(4)) { cpu(rnd() % (4 * GAP)); kbd(0xF4); } }
      else if (a < 48) { static const uint8_t MC[] = {0xFF, 0xF2, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xEB, 0xF0, 0xF3, 0xF4, 0xF5, 0xF6, 0xFE, 0xE9, 0xEB, 0xF2, 0xF4, 0xE8, 0xF3, 0xEB}; uint8_t c = MC[rnd() % 21]; if (c == 0xF0 && !M.on) { h_stop = true; until([] { return !d->in_req; }, LONG()); ticks(12); } to_mouse(c); if (wait) until(m_done, LONG()); h_stop = false;
        if (c == 0xE8 || c == 0xF3) { if (!wait) cpu(logspan(1, 2 * GAP)); if (!one_in(8)) { static const uint8_t R[] = {10, 20, 40, 60, 80, 100, 200}; to_mouse(c == 0xE8 ? rnd() & 3 : R[rnd() % 7]); if (wait) until(m_done, LONG()); } }
        if (!M.on && !one_in(4)) { if (M.par) mouse(1); mouse(0xF4); } if (M.remote && !one_in(3)) { for (int k = rnd() % 4; k; k--) { cpu(rnd() % REP); mouse(0xEB); } if (!one_in(3)) mouse(0xEA); } }
      else if (a < 66) switch (rnd() % 9) {
        case 0: { uint8_t v = ctl_ask(0x20); if (v != C.cb) bad("command byte %02x, expected %02x", v, C.cb); break; }
        case 1: ctl_ask(0xA9); break; case 2: ctl_ask(0xAB); break;
        case 3: to_ctl(0xAD); if (IF) cpu(logspan(1, 6 * GAP)); if (one_in(3)) { ticks(20); to_ctl(0x60, C.cb ^ 0x40); } to_ctl(0xAE); break;      // (the translation is changed while the keyboard is closed)
        case 4: to_ctl(0xA7); if (IF) cpu(logspan(1, 6 * GAP)); to_ctl(0xA8); break;
        case 5: to_ctl(0x60, C.cb); break; case 6: to_ctl(0xD2, rnd()); break; case 7: to_ctl(0xD3, rnd()); break;
        case 8: if (one_in(3)) ctl_ask(0xAA); break; }
      else if (a < 69) { for (int r : {200, 100, 80}) { mouse(0xF3); mouse(r); } mouse(0xF2); if (last_v != 3) bad("the knock gives %02x", last_v); if (!M.on) mouse(0xF4); }
      else if (a < 70) { reset_pc(16); setup(irq, true, one_in(2)); }
      else if (a < 74) { Cli c; ticks(logspan(1, 4 * GAP)); }
      else if (a < 88) { Cli c; other(); }
    }
    hp.on = false; bool as_is = !M.par && !K.par && !((C.kd || !K.on) && K.keys.size() > 40); settle("random program"); if (as_is) alive("random program"); revive(); alive("both on again");
  }
}

// ----------------------------------------------------------------
struct Test { const char* name; void (*f)(); };
static const Test TESTS[] = {{"keys", t_keys}, {"move", t_move}, {"buttons", t_buttons}, {"answers", t_answers}, {"race", t_race}, {"hang", t_hang}, {"reset", t_reset}, {"fast", t_fast}, {"bios", t_bios}, {"dos", t_dos}, {"win98", t_win98}, {"random", t_random}};
int main(int argc, char** argv) {
  uint64_t seed = 1; std::vector<std::string> want; for (int i = 1; i < argc; i++) { std::string a = argv[i]; if (a.rfind("seed=", 0) == 0) seed = strtoull(a.c_str() + 5, 0, 0); else if (a.rfind("size=", 0) == 0) size_pc = atoi(a.c_str() + 5); else if (a == "trace") tracing = true; else if (a.rfind("errors=", 0) == 0) max_errors = atoi(a.c_str() + 7); else if (a != "all") want.push_back(a); }
  for (auto& w : want) if (std::none_of(std::begin(TESTS), std::end(TESTS), [&](const Test& t) { return w == t.name; })) { std::printf("tb_vhid: there is no test \"%s\"\n", w.c_str()); return 2; }
  VerilatedContext* cx = new VerilatedContext; cx->threads(1); cx->randReset(2); cx->randSeed((int)(seed & 0x7FFFFFFF)); d = new D(cx); d->rst_n = 0; d->in_req = 0; d->io_read = d->io_write = d->io_cs = d->ctl_cs = 0; d->clk = 0; d->eval(); US = d->p_us; GAP = d->p_gap; REP = d->p_report; WAIT = 200000 * US; std::string failed; int bad_tests = 0;
  std::printf("tb_vhid: seed %llu, %u clocks a microsecond, gap %u us, report %u us\n", (unsigned long long)seed, US, GAP / US, REP / US);
  for (auto& t : TESTS) {
    if (!want.empty() && std::find(want.begin(), want.end(), t.name) == want.end()) continue; rs = 0x9E3779B97F4A7C15ULL ^ (seed * 0xD1342543DE82EF95ULL); for (int i = 0; i < 20; i++) rnd(); uint64_t t0 = now; int e0 = errors; t_errors = 0; kinds.clear(); std::memset(&n, 0, sizeof n);
    try { t.f(); } catch (Stop&) {}
    std::printf("%s %-8s %8.1f ms: %llu packets, %llu key bytes, %llu reports, %llu changes of buttons, commands %llu/%llu/%llu, %llu interrupts, %llu resets; met: %llu cut-off reports, %llu commands in the clock of a byte, %llu second reads\n",
      errors == e0 ? "ok  " : "FAIL", t.name, (now - t0) / 1000.0 / US, (unsigned long long)n.pkt, (unsigned long long)n.key, (unsigned long long)n.rep, (unsigned long long)n.chg, (unsigned long long)n.kcmd, (unsigned long long)n.mcmd, (unsigned long long)n.ccmd, (unsigned long long)n.irq, (unsigned long long)n.rst, (unsigned long long)n.cut, (unsigned long long)n.same, (unsigned long long)n.dbl);
    if (errors != e0) { bad_tests++; failed += std::string(" ") + t.name; }
  }
  if (errors) std::printf("tb_vhid: FAILED (%d errors in%s)\n", errors, failed.c_str()); else std::printf("tb_vhid: PASS\n");
  return errors ? 1 : 0;
}
