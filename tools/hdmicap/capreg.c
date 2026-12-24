// capreg.c: reads the internal registers (8051 XDATA) of a MacroSilicon HDMI capture chip (MS2130/MS2131 family) through its vendor HID interface, macOS IOKit.
// READ ONLY by construction: the only command this program can send is B5h (read XDATA); no register, EEPROM or flash write exists here.
// Protocol as documented by https://github.com/BertoldVdb/ms-tools (MIT): feature report {B5, addr hi, addr lo, 0...}, then get the report: bytes 3..6 are the data.
//   cc -O2 -o capreg capreg.c -framework IOKit -framework CoreFoundation
//   capreg read <hex addr> <count>      hex dump
//   capreg dump <file>                  all 64 KiB
//   capreg diff <file> [lo hi]          current state against a dump
//   capreg hdmi                         what the HDMI receiver of the card measures: TMDS clock, timing, HDMI/DVI, infoframe (register names: docs/registers.md of https://github.com/libre213x/libre213x)
// The report id must be 1: the stock firmware of the MS2130S/MS2131S takes any other report for a flash write (same source).
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hid/IOHIDManager.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static IOHIDDeviceRef dev; static int vid = 0x2b89, pid = 0x5348, rid = 1;

static int numprop(IOHIDDeviceRef d, CFStringRef k) { int v = -1; CFTypeRef r = IOHIDDeviceGetProperty(d, k); if (r && CFGetTypeID(r) == CFNumberGetTypeID()) CFNumberGetValue(r, kCFNumberIntType, &v); return v; }

static int find(void) {
  IOHIDManagerRef m = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone); CFMutableDictionaryRef q = CFDictionaryCreateMutable(0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  CFNumberRef a = CFNumberCreate(0, kCFNumberIntType, &vid), b = CFNumberCreate(0, kCFNumberIntType, &pid); CFDictionarySetValue(q, CFSTR(kIOHIDVendorIDKey), a); CFDictionarySetValue(q, CFSTR(kIOHIDProductIDKey), b);
  IOHIDManagerSetDeviceMatching(m, q); CFSetRef s = IOHIDManagerCopyDevices(m); if (!s || !CFSetGetCount(s)) { fprintf(stderr, "no device %04x:%04x\n", vid, pid); return 0; }
  const void *v[8]; CFIndex n = CFSetGetCount(s); if (n > 8) n = 8; CFSetGetValues(s, v);
  for (CFIndex i = 0; i < n; i++) if (numprop((IOHIDDeviceRef)v[i], CFSTR(kIOHIDMaxFeatureReportSizeKey)) >= 8) dev = (IOHIDDeviceRef)v[i];
  if (!dev) return 0;
  IOReturn r = IOHIDDeviceOpen(dev, kIOHIDOptionsTypeNone); if (r) { fprintf(stderr, "open: %08x\n", r); return 0; }
  return 1;
}

static int rd(unsigned addr, unsigned char *d) {                 // 4 bytes at addr
  unsigned char o[9] = {(unsigned char)rid, 0xb5, (unsigned char)(addr >> 8), (unsigned char)addr, 0, 0, 0, 0, 0}, in[64] = {0};
  for (int t = 0; t < 5; t++) {
    IOReturn r = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, rid, o, 9); CFIndex l = sizeof in; if (!r) r = IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, rid, in, &l);
    if (!r && in[1] == 0xb5 && in[2] == o[2] && in[3] == o[3]) { memcpy(d, in + 4, 4); return 1; }
    if (t == 4) { fprintf(stderr, "read %04x: %08x, answer %02x %02x %02x %02x %02x %02x %02x %02x %02x (%ld bytes)\n", addr, r, in[0], in[1], in[2], in[3], in[4], in[5], in[6], in[7], in[8], (long)l); return 0; }
    usleep(2000);
  }
  return 0;
}

static unsigned r32(unsigned a) { unsigned char d[4]; if (!rd(a, d)) exit(1); return d[0] | d[1] << 8 | d[2] << 16 | (unsigned)d[3] << 24; }

static void hdmi(void) {
  unsigned k = r32(0xe09c), sts = r32(0xe180), hab = r32(0xe198), hfs = r32(0xe19c), vab = r32(0xe18c), vfs = r32(0xe190), fr = r32(0xe160) & 0xffffff, hp = r32(0xe148) >> 16, pk = r32(0xe360), lk = r32(0xe0bc), av = r32(0xe3a4), av2 = r32(0xe3a8), hd = r32(0xe3a0), id = r32(0xff00);
  printf("chip id %02x %02x %02x (c7 13 0a = MS2130S/MS2131S)\n", id & 255, id >> 8 & 255, id >> 16 & 255);
  printf("TMDS clock %s, %.3f MHz (count %u)\n", k >> 17 & 1 ? "stable" : "NOT stable", (k & 0xffff) * 24.0 / 4095, k & 0xffff);
  printf("timing %s: active %u x %u, blank %u / %u, front porch %u / %u, sync %u / %u, line %.2f kHz, frame %.3f Hz%s, sync polarity %u\n", (sts & 0x1107) == 0x1107 ? "valid" : "NOT valid", hab & 0xffff, vab & 0xffff, hab >> 16, vab >> 16, hfs & 0xffff, vfs & 0xffff, hfs >> 16, vfs >> 16, hp ? 384e3 / hp : 0.0, fr ? 24e6 / fr : 0.0, sts & 8 ? ", interlaced" : "", lk >> 8 & 3);
  printf("%s, AVI infoframe header %08x data %08x %08x\n", pk >> 28 & 1 ? "DVI" : "HDMI", hd, av, av2);
}

int main(int c, char **v) {
  if (c < 2) { fprintf(stderr, "capreg read <hex addr> <count> | dump <file> | diff <file> [lo hi] | hdmi\n"); return 2; }
  if (!find()) return 1;
  static unsigned char m[65536 + 4], old[65536];
  if (!strcmp(v[1], "hdmi")) { hdmi(); return 0; }
  if (!strcmp(v[1], "read") && c >= 4) {
    unsigned a = strtoul(v[2], 0, 16), n = strtoul(v[3], 0, 0); for (unsigned i = 0; i < n; i += 4) if (!rd(a + i, m + i)) return 1;
    for (unsigned i = 0; i < n; i++) printf("%s%02x%s", i % 16 ? " " : "", m[i], i % 16 == 15 || i == n - 1 ? "\n" : ""); return 0;
  }
  int isdiff = !strcmp(v[1], "diff"); if ((isdiff || !strcmp(v[1], "dump")) && c >= 3) {
    unsigned lo = c > 4 ? strtoul(v[3], 0, 16) : 0, hi = c > 4 ? strtoul(v[4], 0, 16) : 0x10000; for (unsigned a = lo; a < hi; a += 4) if (!rd(a, m + a)) return 1;
    FILE *f = fopen(v[2], isdiff ? "rb" : "wb"); if (!f) { perror(v[2]); return 1; }
    if (!isdiff) { fwrite(m, 1, 65536, f); fclose(f); return 0; }
    fread(old, 1, 65536, f); fclose(f); for (unsigned a = lo; a < hi; a++) if (old[a] != m[a]) printf("%04x: %02x -> %02x\n", a, old[a], m[a]); return 0;
  }
  return 2;
}
