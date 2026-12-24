// caches.cpp - L1I + L1D + L2 (caches_wrap.sv) against a reference memory: random loads, stores, instruction fetches and DMA on a few sets that conflict in
// the first-level caches (in a third of the time in the L2 too), streams, stores next to loads of the same bytes, bursts and pauses; memory with random latency, simple or pipelined, which may refuse a command for some clocks.
//   caches <clocks> <seed> [verbose]
// Loads and DMA reads must return exactly the committed data. A fetched line may be up to STALE clocks old while its line is being written; in the pauses
// every line must be current (a lost invalidation stays visible there). No request may wait for more than HANG clocks.
#include "Vcaches_wrap.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
static uint64_t rs = 88172645463325252ull;
static inline uint32_t R() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return uint32_t((rs * 0x2545F4914F6CDD1Dull) >> 32); }
static inline uint32_t R(uint32_t n) { return R() % n; }
static const uint32_t MEM = 8u << 20; static const uint64_t STALE = 300, HANG = 6000;
struct Old { uint64_t until; uint8_t d[32]; };
struct Line { uint32_t a; std::deque<Old> old; };
// predecode bits that the L1I keeps with every byte: 1 prefix, 2 0Fh, 4 opcode with ModRM (one-byte map)
static int pd_of(uint8_t x) { bool p = x == 0x66 || x == 0x67 || x == 0xF0 || x == 0xF2 || x == 0xF3 || x == 0x64 || x == 0x65 || (x & 0xE7) == 0x26; bool m = (x & 0xC4) == 0 || (x >> 4) == 8 || (x >> 3) == 0x1B || x == 0x62 || x == 0x63 || x == 0x69 || x == 0x6B || x == 0xC0 || x == 0xC1 || (x >= 0xC4 && x <= 0xC7) || (x >= 0xD0 && x <= 0xD3) || x == 0xF6 || x == 0xF7 || x >= 0xFE; return p | (x == 0x0F) << 1 | m << 2; }
struct Store { bool v = false; uint32_t a = 0, lo = 0, hi = 0; uint8_t be = 0, hbe = 0; uint64_t since = 0; };
int main(int argc, char** argv) {
  uint64_t N = argc > 1 ? std::strtoull(argv[1], 0, 0) : 2000000, seed = argc > 2 ? std::strtoull(argv[2], 0, 0) : 1; bool vb = argc > 3; rs ^= (seed + 1) * 0x9E3779B97F4A7C15ull; for (int i = 0; i < 8; i++) R();
  auto* d = new Vcaches_wrap; std::vector<uint8_t> G(MEM), D; for (auto& x : G) x = uint8_t(R()); D = G;
  bool pipe = R(3) != 0; uint32_t lat = 3 + R(60), jit = R(3) ? R(20) : 0, rdy = R(2) ? 8 : 1 + R(7); uint64_t t = 0, bad = 0;
  std::vector<Line> pool; Line extra{1, {}}; auto find = [&](uint32_t a) -> Line* { for (auto& l : pool) if (l.a == (a & ~31u)) return &l; return extra.a == (a & ~31u) ? &extra : nullptr; };   // (extra: the line of script 2)
  uint64_t n_ld = 0, n_st = 0, n_if = 0, n_dma = 0, n_cur = 0, n_old = 0, last_ld = 0, last_if = 0, dma_since = 0;
  auto fail = [&](const char* w, uint32_t a, const uint8_t* got, const uint8_t* want, int n) {
    if (bad++ < 6) { std::printf("  WRONG at clock %llu: %s %06x:", (unsigned long long)t, w, a); for (int i = 0; i < n; i++) std::printf(" %02x", got[i]); std::printf(" expected"); for (int i = 0; i < n; i++) std::printf(" %02x", want[i]); std::printf("\n"); } };
  auto commit = [&](uint32_t a, uint32_t lo, uint8_t be, uint32_t hi, uint8_t hbe) {
    if (Line* l = find(a)) { Old o; o.until = t; std::memcpy(o.d, &G[l->a], 32); l->old.push_back(o); while (l->old.size() > 1 && l->old.front().until + STALE + 50 < t) l->old.pop_front(); }
    for (int i = 0; i < 4; i++) { if (be >> i & 1) G[a + i] = uint8_t(lo >> 8 * i); if (hbe >> i & 1) G[a + 4 + i] = uint8_t(hi >> 8 * i); } };
  // memory model: simple (one request, one answer) or pipelined (command answers, up to 4 reads on the way, data in order)
  struct Rd { uint64_t at; uint8_t d[32]; }; std::deque<Rd> q; bool cack = false, busy = false, bwr = false; uint64_t bat = 0; uint32_t baddr = 0; uint8_t bbuf[32];
  // phases
  enum { RUN, DRAIN, STRICT } ph = RUN; uint64_t ph_end = 0; size_t chk = 0; bool chk_wait = false; int kind = 0; uint32_t sa = 0, la = 0; int sdir = 1, ldir = 1; int pst = 4, pld = 1, pif = 2, pdma = 200;
  auto newpool = [&]() { pool.clear(); int ns = R(2) ? 1 : 1 + R(3), l2 = R(5) < 3 ? -1 : int(R(8)); bool same = R(2); uint32_t tl[13]; for (auto& x : tl) x = R(256); for (int s = 0; s < ns; s++) { uint32_t set = R(1024); int nt = 5 + R(8); for (int k = 0; k < nt; k++) { uint32_t tg = same ? tl[k] : R(256); if (l2 >= 0) tg = (tg & 0xF8) | l2; uint32_t a = ((tg << 10) | set) << 5; if (!find(a)) pool.push_back({a, {}}); } }   // l2 >= 0: one set of the L2
    kind = R(4); sa = R(MEM / 4096 - 4) * 4096 + (R(2) ? 0 : R(1024) * 4); la = R(3) ? sa : R(MEM / 4096 - 4) * 4096; sdir = R(3) ? 1 : -1; ldir = R(3) ? 1 : -1; pst = 1 + R(6); pld = 1 + R(3); pif = 1 + R(5); pdma = R(3) ? 30 + R(400) : 2 + R(12); };                       // (in a third of the time dense DMA)
  newpool(); ph_end = 500; Store st; uint32_t pl = 0; bool plv = false; bool hold = false; bool hum1 = false; uint32_t lasta = 0; bool act1 = false, act2 = false;
  struct { bool v = false, w = false; uint32_t a = 0, d = 0; uint8_t be = 0; } dma;
  // Script: three lines are written completely behind a load that misses (they fill the store-gather buffer), then a DMA store misses: it is replayed when the first
  // of the three has been installed, in the clock in which the tags of the second one are read. The line of the DMA store has the tag of a line in that set.
  struct Cmd { char k; uint32_t a; }; std::deque<Cmd> scr; uint64_t n_scr = 0;    // l: load, wait for it;  m: load, go on;  s: store of 8 bytes;  d: DMA store;  f: fetch, go on;  w: a clocks
  bool lw = false, ff = false;                                                       // an 'l' is under way; the fetch of an 'f' is under way
  auto script = [&]() { uint32_t tg = R(256), sB = R(1024), sD = (sB + 1 + R(1000)) & 1023, sA = (sB + 7 + R(900)) & 1023, sC = (sB + 13 + R(900)) & 1023, x; auto la = [&](uint32_t t1, uint32_t s1) { return ((t1 << 10) | s1) << 5; };
    scr.push_back({'l', la(tg, sB)}); scr.push_back({'m', la(R(256), (sB + 501) & 1023)}); uint32_t L[3] = {la(R(256), sA), la((tg + 1 + R(200)) & 255, sB), la(R(256), sC)}; for (uint32_t l : L) for (x = 0; x < 32; x += 8) scr.push_back({'s', l + x});
    scr.push_back({'d', la(tg, sD) + R(8) * 4}); uint32_t dl = scr.back().a; scr.push_back({'l', dl & ~7u}); scr.push_back({'l', la(tg, sB)}); scr.push_back({'l', L[1]}); ++n_scr; };
  // Script 2: a modified line x is written back into the L2, then lines of the same set of the L2 follow. One of them, asked for by one side (load or fetch), pushes x out;
  // the other side reads x while its new version still waits for the memory.
  auto script2 = [&]() { uint32_t set = R(8192), t0 = R(32), k; auto la = [&](uint32_t tg) { return (((tg & 31) << 13) | set) << 5; }; uint32_t x = la(t0); bool fx = R(2);
    if (x < 8192) return; if (extra.a != x) extra = {x, {}}; scr.push_back({'s', x + R(4) * 8}); for (k = 1; k < 5; k++) scr.push_back({'l', la(t0 + k)}); uint32_t n = R(4);
    for (k = 0; k < 4; k++) { uint32_t y = la(t0 + 5 + k); bool hit = k == n; scr.push_back({hit ? (fx ? 'm' : 'f') : 'l', y}); if (hit) { scr.push_back({'w', R(14)}); scr.push_back({fx ? 'f' : 'l', x}); } }
    scr.push_back({'l', x}); ++n_scr; };
  // Script 3: w is modified in the L1D and gone from the L2, x is modified in the L2 and the oldest line of the same set. The write-back of w pushes x out, then x is read.
  // (a fetch miss at the same time keeps the port to the memory busy)  y: lines of this set of the L2; z: lines of the same set of the L1D, but of other sets of the L2.
  auto script3 = [&]() { uint32_t set = R(8192), t0 = R(32), k, zi = 0; auto la = [&](uint32_t tg, uint32_t s) { return (((tg & 31) << 13) | s) << 5; }; uint32_t w = la(t0, set), x = la(t0 + 1, set); if (w < 8192 || x < 8192) return;
    auto L = [&](uint32_t a) { scr.push_back({'l', a}); }; auto y = [&](uint32_t i) { return la(t0 + 2 + i, set); }; auto z = [&]() { ++zi; return la(t0 + zi, set ^ ((1 + zi % 7) << 10)); };
    if (extra.a != x) extra = {x, {}}; scr.push_back({'s', w + R(4) * 8}); for (k = 0; k < 4; k++) { L(y(k)); L(w); } scr.push_back({'s', x + R(4) * 8}); for (k = 0; k < 4; k++) { L(z()); L(w); }
    for (k = 0; k < 3; k++) { L(y(4 + k)); L(w); } uint32_t n = R(4); for (k = 0; k <= n; k++) L(z()); scr.push_back({'f', la(t0 + 9 + R(20), R(8192)) | 8192}); scr.push_back({'w', R(12)}); L(x); L(w); ++n_scr; };
  d->clk = 0; d->rst = 1; d->mem_pipe_en = pipe; for (int i = 0; i < 4; i++) { d->clk = 0; d->eval(); d->clk = 1; d->eval(); } d->rst = 0;
  uint32_t fa = 0; bool fv = false; struct { bool v; uint32_t a; uint8_t d[8]; } el{false, 0, {0}};
  for (; t < N && bad < 6; t++) {
    d->clk = 0;
    // ---- memory
    d->mem_ack = d->mem_cmd_ack = d->mem_rd_valid = 0;
    if (!pipe) { if (busy && t >= bat) { if (bwr) std::memcpy(&D[baddr], bbuf, 32); else std::memcpy(&d->mem_rdata[0], &D[baddr], 32); d->mem_ack = 1; } }
    else { d->mem_cmd_ack = cack; if (!q.empty() && t >= q.front().at) { std::memcpy(&d->mem_rdata[0], q.front().d, 32); d->mem_rd_valid = 1; } }
    // ---- phases: random traffic; stores stop; every line of the pool is fetched and must be current
    if (ph == RUN && t >= ph_end && scr.empty()) { ph = DRAIN; ph_end = t + STALE; }
    if (ph == DRAIN && (st.v || dma.v)) ph_end = t + STALE;
    if (ph == DRAIN && t >= ph_end) { ph = STRICT; chk = 0; chk_wait = false; }
    if (ph == STRICT && chk >= pool.size()) { if (R(2)) newpool(); ph = RUN; ph_end = t + 100 + R(2500); }
    // ---- store
    bool idle = d->lsu_busy == 0;
    if (ph == RUN && scr.empty() && !st.v && !dma.v && !plv && !ff && R(80) == 0) { uint32_t k = R(8); if (k < 4) script(); else if (k == 4) script2(); else script3(); }
    if (!plv) lw = false;
    if (!scr.empty() && scr.front().k == 'w') { if (scr.front().a == 0) scr.pop_front(); else --scr.front().a; }
    bool scripted = !scr.empty(), sgo = scripted && !lw;
    if (scripted) {
      if (sgo && !st.v && !dma.v && scr.front().k == 's') { st = {true, scr.front().a, R(), R(), 15, 15, t}; scr.pop_front(); }
      else if (sgo && !st.v && !dma.v && scr.front().k == 'd') { dma.v = dma.w = true; dma.a = scr.front().a; dma.d = R(); dma.be = 15; dma_since = t; scr.pop_front(); }
    } else if (!st.v && !dma.v && ph == RUN && R(8) < uint32_t(pst)) {
      uint32_t a; int sz = 1 << R(4);
      if (kind == 1 || (kind == 2 && R(2))) { sz = R(3) ? 8 : 4; a = sa & ~uint32_t(sz - 1); sa += sdir * sz; if ((sa & 4095) < 16 && R(4) == 0) sa = R(MEM / 4096 - 4) * 4096; if (sa >= MEM - 8192 || sa < 4096) sa = 4096 * (2 + R(1000)); }
      else { a = pool[R(pool.size())].a + R(32); if (R(3) == 0) a = (lasta & ~31u) + R(32); a &= MEM - 1; if ((a & 31) + sz > 32) a = (a & ~31u) + 32 - sz; }
      uint64_t m = (sz == 8 ? 0xFFull : (1ull << sz) - 1) << (a & 3); if (m >> 8) { a &= ~3u; m = 0xFF; if ((a & 31) == 28) a -= 4; }
      st = {true, a & ~3u, R(), R(), uint8_t(m & 15), uint8_t(m >> 4), t}; if ((st.a & 31) == 28) st.hbe = 0;
    }
    if (!scripted && !dma.v && !st.v && (ph == RUN || (ph == DRAIN && pdma >= 30)) && R(uint32_t(pdma)) == 0 && (!d->quiet_busy || R(2))) { dma.v = true; dma.w = ph == RUN && R(2); dma.a = R(4) ? pool[R(pool.size())].a + R(8) * 4 : (lasta & ~3u); dma.d = R(); dma.be = R(3) ? 15 : uint8_t(1 << R(4)); dma_since = t; }
    hold = dma.v;
    d->st_req = st.v; d->st_addr = st.a; d->st_lo = st.lo; d->st_hi = st.hi; d->st_be = st.be; d->st_hbe = st.hbe;
    d->b_req = dma.v; d->b_wr = dma.w; d->b_addr = dma.a; d->b_wdata = dma.d; d->b_be = dma.be;
    d->sq_hits_ic = (act1 && !act2) || (act1 && st.v && d->miss_line == st.a >> 5); d->ld_req = 0; d->f1_req = 0; d->eval();
    // ---- load: as the LSU does, when the cache is free, or under a miss to another set
    bool hum = d->hum_ready && hum1; bool ok = !hold && !d->b_use && (!d->lsu_busy || hum); hum1 = d->hum_ready; bool lr = false; uint32_t a = 0;
    bool sl = sgo && !plv && !scr.empty() && (scr.front().k == 'l' || scr.front().k == 'm') && !st.v && !dma.v;
    if (ok && (scripted ? (plv || sl) : R(4) < uint32_t(pld + 1))) {
      if (sl) { a = scr.front().a; lw = scr.front().k == 'l'; scr.pop_front(); } else if (plv && (scripted || R(3))) a = pl; else if (kind == 3 || (kind == 2 && R(2))) { a = la & ~3u; la += ldir * 4; if (la >= MEM - 8192 || la < 4096) la = 4096 * (2 + R(1000)); } else if (R(3) == 0) a = (lasta & ~31u) + R(8) * 4; else a = pool[R(pool.size())].a + R(8) * 4;
      a &= MEM - 1; if (!plv) { pl = a; plv = true; last_ld = t; } lr = d->lsu_busy == 0 || ((a >> 5 & 1023) != d->hum_set);
    }
    d->ld_req = lr; d->ld_addr = a;
    // ---- fetch
    if (sgo && !ff && !scr.empty() && scr.front().k == 'f') { fa = scr.front().a; fv = ff = true; scr.pop_front(); }
    bool fr = false; if (!d->miss_busy) { if (ff) fr = true; else if (ph == STRICT) { if (chk < pool.size()) { fr = true; fa = pool[chk].a; } } else if (R(8) < uint32_t(pif) + 2) { fr = true; if (!fv || R(4) == 0) fa = pool[R(pool.size())].a + R(8) * 4; fv = true; } }
    d->f1_req = fr; d->f1_addr = fa; d->eval();
    // ---- what happens in this clock
    bool sack = d->st_req && d->st_ack; if (sack) { commit(st.a, st.lo, st.be, st.hi, st.hbe); lasta = st.a; }
    bool back = dma.v && d->b_ack; if (back) { ++n_dma; if (dma.w) commit(dma.a, dma.d, dma.be, 0, 0); else if (std::memcmp(&d->b_rdata, &G[dma.a], 4)) fail("DMA read", dma.a, (uint8_t*)&d->b_rdata, &G[dma.a], 4); lasta = dma.a; }
    el.v = lr; el.a = a; if (lr) std::memcpy(el.d, &G[a], 8);
    bool mr = d->mem_req, mw = d->mem_wr; uint32_t ma = uint32_t(d->mem_addr) << 5; uint8_t mwd[32]; std::memcpy(mwd, &d->mem_wdata[0], 32); bool acc = pipe && mr && !cack && (mw || q.size() < 4) && R(8) < rdy; act2 = act1; act1 = d->miss_act;
    if (st.v && t > st.since + HANG) { std::printf("  HANG: store %06x since clock %llu\n", st.a, (unsigned long long)st.since); bad++; break; }
    if (plv && t > last_ld + HANG && ph != STRICT) { std::printf("  HANG: load %06x\n", pl); bad++; break; } if (dma.v && t > dma_since + HANG) { std::printf("  HANG: DMA %06x\n", dma.a); bad++; break; }
    if (t > last_if + HANG) { std::printf("  HANG: fetch %06x\n", fa); bad++; break; }
    bool rdv = d->mem_rd_valid, mak = d->mem_ack;
    d->clk = 1; d->eval();
    // ---- answers
    if (sack) { st.v = false; ++n_st; } if (back) dma.v = false; if (dma.v || hold) last_ld = t;
    if (el.v && d->ld_v) { if (d->ld_hit) { int n = (el.a & 31) == 28 ? 4 : 8; if (std::memcmp(&d->ld_data, el.d, n)) fail("load", el.a, (uint8_t*)&d->ld_data, el.d, n); ++n_ld; if (plv && el.a == pl) plv = false; } }
    if (d->f2_v && d->f2_hit) { uint32_t fl = d->f2_addr & ~31u; const uint8_t* g = (uint8_t*)&d->f2_line[0]; last_if = t; ++n_if; fv = false; for (int i = 0; i < 32; i++) { int p = 0; for (int k = 0; k < 3; k++) p |= int(d->f2_pd[k] >> i & 1) << k; if (p != pd_of(g[i])) { uint8_t w[2] = {g[i], uint8_t(pd_of(g[i]))}, h[2] = {g[i], uint8_t(p)}; fail("byte and its predecode bits", fl + i, h, w, 2); break; } } if (ff && fl == (fa & ~31u)) ff = false; if (ph == STRICT) last_ld = t;
      if (!std::memcmp(g, &G[fl], 32)) { ++n_cur; } else { bool o = false; if (ph != STRICT) if (Line* l = find(fl)) for (auto& v : l->old) if (v.until + STALE >= t && !std::memcmp(g, v.d, 32)) o = true; if (o) ++n_old; else fail(ph == STRICT ? "stale instruction line" : "instruction line", fl, g, &G[fl], 32); }
      if (ph == STRICT && chk < pool.size() && fl == pool[chk].a) ++chk; }
    // ---- memory model, registered side
    if (!pipe) { if (mak) busy = false; else if (!busy && mr) { busy = true; bwr = mw; baddr = ma & (MEM - 1); std::memcpy(bbuf, mwd, 32); bat = t + 1 + lat + (jit ? R(jit) : 0); } }
    else { if (rdv) q.pop_front(); cack = acc; if (acc) { if (mw) std::memcpy(&D[ma & (MEM - 1)], mwd, 32); else { Rd r; r.at = t + lat + (jit ? R(jit) : 0); if (!q.empty() && r.at < q.back().at + 4) r.at = q.back().at + 4; std::memcpy(r.d, &D[ma & (MEM - 1)], 32); q.push_back(r); } } }
  }
  std::printf("%s seed %llu: %llu clocks (%s memory, %u clocks): %llu loads, %llu stores, %llu fetches (%llu of a line just written), %llu DMA; misses: data %u, instructions %u, L2 %u; %llu wrong\n", bad ? "FAIL" : "PASS", (unsigned long long)seed,
    (unsigned long long)t, pipe ? "pipelined" : "simple", lat, (unsigned long long)n_ld, (unsigned long long)n_st, (unsigned long long)n_if, (unsigned long long)n_old, (unsigned long long)n_dma, d->n_ld_miss, d->n_ic_miss, d->n_l2_miss, (unsigned long long)bad);
  if (vb) std::printf("current lines %llu, scripts %llu\n", (unsigned long long)n_cur, (unsigned long long)n_scr); return bad != 0;
}
