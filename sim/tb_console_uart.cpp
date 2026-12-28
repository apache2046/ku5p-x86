// tb_console_uart.cpp — console_uart (soc/ku5p_pc_top.sv) as COM1 sees it, and a receiver with its own 115200 baud at the other end of the line.
//   tb_console_uart <clock in Hz> <clocks for a bit>
// A program that looks at "full" before every character loses none; one that does not look loses those that do not fit, and nothing else; "busy" lasts until the last stop bit
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "Vconsole_uart.h"
static Vconsole_uart d; static double hz; static int bad = 0; static uint64_t now = 0; static std::vector<int> got; static double at = 0; static int bits = -1, sh = 0; static uint64_t line_end = 0;
static void clk(int c = -1) {
  d.we = c >= 0; d.data = c < 0 ? 0 : c; d.clk = 0; d.eval(); d.clk = 1; d.eval(); now++;
  const double bit = hz / 115200.0;
  if (bits < 0) { if (!d.txd) { bits = 0; sh = 0; at = now + bit * 1.5; } }
  else if (now >= at) { if (bits < 8) sh |= d.txd << bits; else { if (!d.txd) { bad++; printf("no stop bit behind character %zu\n", got.size()); } got.push_back(sh); line_end = now + (uint64_t)(bit * 0.45); } at += bit; if (++bits > 8) bits = -1; }
  if (!d.busy && !d.txd) { bad++; printf("not busy, but the line is low\n"); }
}
static void rest() { uint64_t e = now + (uint64_t)(hz / 115200 * 10 * 80); while (d.busy && now < e) clk(); if (d.busy) { bad++; printf("busy for ever\n"); } if (now < line_end) { bad++; printf("not busy any more in the middle of the last stop bit\n"); } for (int i = 0; i < 40; i++) clk(); }
int main(int, char** v) {
  hz = atof(v[1]); d.bit_clocks = atoi(v[2]); d.rst = 1; for (int i = 0; i < 9; i++) clk(); d.rst = 0; for (int i = 0; i < 9; i++) clk();
  int n = 0; for (int i = 0; i < 260; i++) { uint64_t e = now + (uint64_t)(hz / 1000); while (d.full && now < e) clk(); if (d.full) { bad++; printf("full for ever\n"); break; } clk(i * 7 & 255); clk(); clk(); clk(); n++; }      // (COM1 is read some clocks after it was written)
  rest(); bool ok = (int)got.size() == n; for (size_t i = 0; i < got.size(); i++) ok &= got[i] == (int)(i * 7 & 255); if (!ok) { bad++; printf("a program that waits: %zu of %d characters came, or others\n", got.size(), n); }
  size_t a = got.size(); got.clear(); for (int i = 0; i < 200; i++) { clk(i); clk(); } if (!d.full) { bad++; printf("not full after 200 characters\n"); } rest(); ok = got.size() == 64; for (size_t i = 0; i < got.size(); i++) ok &= got[i] == (int)i; if (!ok) { bad++; printf("a program that does not wait: %zu characters came\n", got.size()); }
  printf("%s: %.6f MHz, %d clocks a bit (%.0f baud): %zu of %d with waiting, %zu of 200 without\n", bad ? "FAIL" : "PASS", hz / 1e6, (int)d.bit_clocks, hz / d.bit_clocks, a, n, got.size()); return bad != 0;
}
