// cd_host.h — the host side of the CD-ROM drive in a simulation: tools/ku5_atapi.py as a process, its packets through pipes ("pipe" mode there)
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <unistd.h>
#include <utility>
#include <vector>

struct CdHost {
  typedef std::vector<uint8_t> V;
  int in = -1, out = -1;

  // program and arguments; false if there are no pipes (a program that cannot be started shows up as a closed pipe)
  bool start(std::vector<std::string> cmd) {
    int a[2], b[2]; if (pipe(a) || pipe(b)) return false;
    if (!fork()) {
      dup2(a[0], 0); dup2(b[1], 1); for (int x : {a[0], a[1], b[0], b[1]}) close(x);
      std::vector<char*> v; for (auto& s : cmd) v.push_back(&s[0]); v.push_back(nullptr); execvp(v[0], v.data()); std::perror(v[0]); std::_Exit(1);
    }
    close(a[0]); close(b[1]); in = a[1]; out = b[0]; return true;
  }
  bool on() const { return in >= 0; }

  static V packet(uint8_t type, uint8_t sub, uint16_t seq, uint32_t lba, uint32_t flags, const V& data = {}) {
    V b(16 + data.size()); std::memcpy(&b[0], "KU5P", 4); b[4] = type; b[5] = sub; std::memcpy(&b[6], &seq, 2); std::memcpy(&b[8], &lba, 4); std::memcpy(&b[12], &flags, 4);
    if (!data.empty()) std::memcpy(&b[16], data.data(), data.size()); return b;
  }
  // a packet to the program: the packets it sends back
  std::vector<V> ask(const V& q) {
    uint8_t h[2] = {(uint8_t)q.size(), (uint8_t)(q.size() >> 8)}; move(false, h, 2); move(false, (uint8_t*)q.data(), q.size()); move(true, h, 2); std::vector<V> L(h[0] | h[1] << 8);
    for (auto& x : L) { move(true, h, 2); x.resize(h[0] | h[1] << 8); move(true, x.data(), x.size()); } return L;
  }
  void insert(const std::string& path) { ask(packet(0xF0, 0, 0, 0, 0, V(path.begin(), path.end()))); }
  void eject() { ask(packet(0xF0, 0, 0, 0, 0)); }

  // ---- without the network: what the link does between the registers of the drive (pc_atapi_cd.sv: cd_c, cd_a) and the packets
  std::map<std::pair<uint16_t, uint32_t>, V> store; uint16_t med = 0;             // {(medium, sector): 1 KB}
  void keep(const V& x) { uint32_t lba, fl; std::memcpy(&lba, &x[8], 4); std::memcpy(&fl, &x[12], 4); if (x[4] == 6) store[{(uint16_t)fl, lba}] = V(x.begin() + 16, x.end()); }
  // cd_c as words, the lowest first -> cd_a as words
  void command(const uint32_t* c, uint32_t* a) {
    V d(16); std::memcpy(&d[0], c, 14); std::memcpy(&d[14], &med, 2); uint8_t no = c[3] >> 16; uint64_t r = 0;
    for (auto& x : ask(packet(0x21, 2 | (c[3] >> 24 & 1), no, 0, 0, d)))
      if (x[4] == 0x13) { uint32_t lba, n; std::memcpy(&lba, &x[8], 4); std::memcpy(&n, &x[20], 4); std::memcpy(&med, &x[24], 2); r = (uint64_t)(x[16] >> 1 & 1) << 59 | (uint64_t)!(lba >> 27 & 1) << 58 | (uint64_t)(x[17] & 15) << 54 | (uint64_t)(lba & 0x7FFFFFF) << 27 | (n & 0x7FFFFFF); }
      else keep(x);
    a[0] = r; a[1] = r >> 32;
  }
  const uint8_t* sector(uint32_t lba) {
    auto i = store.find({med, lba & ~1u}); if (i == store.end()) { for (auto& x : ask(packet(1, 2, 0, lba, med))) keep(x); i = store.find({med, lba & ~1u}); }
    return i == store.end() ? nullptr : i->second.data() + (lba & 1) * 512;
  }

private:
  void move(bool rd, uint8_t* p, size_t n) {
    while (n) { ssize_t k = rd ? read(out, p, n) : write(in, p, n); if (k <= 0) { std::fprintf(stderr, "the program behind the CD-ROM drive has ended\n"); std::_Exit(1); } p += k; n -= k; }
  }
};
