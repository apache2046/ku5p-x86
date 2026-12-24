// hdmishm.h: the pictures in shared memory (/ku5hdmi): written by "uvcrgb serve", read by uvcrgb raw/stat/rec and by the window ku5view.m. 3 bytes a dot in the order BLUE, GREEN, RED (as the USB format has it;
// "uvcrgb raw" and "rec" write files in the order red, green, blue), top line first.
#pragma once
#include <stdatomic.h>
#include <stdint.h>
enum { SLOTS = 32, MAXF = 1920 * 1080 * 3 };
typedef struct { _Atomic uint64_t seq, stop; uint32_t w, h, size, on; uint64_t bad, lost, usberr; uint32_t clk, act, fps1000, pad; double beat; struct { _Atomic uint64_t seq; double t; } s[SLOTS]; } Head;
static const size_t DATA = 16384;
