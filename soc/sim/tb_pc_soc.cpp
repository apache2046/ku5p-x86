// ============================================================================
// tb_pc_soc.cpp — Verilator Harness for Standalone ku5p-x86 PC SoC
// Features:
//   - 128 MiB guest RAM (256-bit cache-line interface)
//   - Read-only disk image + in-memory Copy-On-Write (COW) sector overlay
//   - Live Bochs 0xE9/0x402 + COM1 0x3F8 console output & POST 0x80 trace
//   - Native S3 Trio64V+ raster frame capture -> PPM snapshots
//   - 48 kHz 16-bit stereo WAV audio recorder (SB16 + OPL3 + PC Speaker)
//   - Scripted PS/2 Set-2 keyboard & mouse injection; --mouse-on text:x,y,wheel,buttons moves the mouse after this line on the debug port
//   - CD-ROM drive (--cd image): its commands go to tools/ku5_atapi.py; --cd-on text:image puts in another disc after this line on the debug port
// ============================================================================
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_map>
#include <vector>

#include "Vpc_soc_top.h"
#include "verilated.h"
#include "../../sim/cd_host.h"

static constexpr size_t RAM_BYTES = 128ull * 1024ull * 1024ull;
static constexpr size_t RAM_LINES = RAM_BYTES / 32;

struct CowDisk {
    int fd = -1;
    uint32_t total_sectors = 0;
    std::unordered_map<uint32_t, std::array<uint8_t, 512>> dirty;
    uint64_t rd_cnt = 0;
    uint64_t wr_cnt = 0;

    bool open_ro(const std::string &path) {
        fd = ::open(path.c_str(), O_RDONLY);
        if (fd < 0) {
            std::perror(("open disk " + path).c_str());
            return false;
        }
        struct stat st {};
        if (::fstat(fd, &st) != 0) {
            std::perror("fstat disk");
            ::close(fd);
            fd = -1;
            return false;
        }
        total_sectors = static_cast<uint32_t>(st.st_size / 512);
        std::fprintf(stderr, "[DISK] Opened RO+COW: %s (%u sectors, %.1f MiB)\n",
                     path.c_str(), total_sectors,
                     static_cast<double>(st.st_size) / (1024.0 * 1024.0));
        return true;
    }

    ~CowDisk() {
        if (fd >= 0) ::close(fd);
    }

    bool read_sector(uint32_t lba, uint8_t dst[512]) {
        if (lba >= total_sectors) {
            std::memset(dst, 0, 512);
            return false;
        }
        rd_cnt++;
        auto it = dirty.find(lba);
        if (it != dirty.end()) {
            std::memcpy(dst, it->second.data(), 512);
            return true;
        }
        if (fd < 0) {
            std::memset(dst, 0, 512);
            return false;
        }
        ssize_t n = ::pread(fd, dst, 512, static_cast<off_t>(lba) * 512);
        if (n < 512) {
            if (n > 0) std::memset(dst + n, 0, 512 - n);
            else std::memset(dst, 0, 512);
        }
        return true;
    }

    bool write_sector(uint32_t lba, const uint8_t src[512]) {
        if (lba >= total_sectors) return false;
        wr_cnt++;
        std::array<uint8_t, 512> blk;
        std::memcpy(blk.data(), src, 512);
        dirty[lba] = blk;
        return true;
    }
};

struct FrameCapture {
    static constexpr int MAX_W = 1024;
    static constexpr int MAX_H = 768;
    std::vector<uint8_t> fb;
    int sx = 0, sy = 0, width = 0, height = 0;
    int last_w = 0, last_h = 0;
    bool prev_vs = false, in_line = false;
    uint64_t frames = 0;
    uint64_t nonzero_pixels = 0;
    std::string dump_dir;
    int snap_every = 10;

    FrameCapture() : fb(MAX_W * MAX_H * 3, 0) {}

    void save_ppm(const std::string &path, int w, int h) const {
        if (w <= 0 || h <= 0 || w > MAX_W || h > MAX_H) return;
        FILE *f = std::fopen(path.c_str(), "wb");
        if (!f) return;
        std::fprintf(f, "P6\n%d %d\n255\n", w, h);
        for (int y = 0; y < h; y++) {
            std::fwrite(&fb[(y * MAX_W) * 3], 1, static_cast<size_t>(w) * 3, f);
        }
        std::fclose(f);
    }

    // (interlaced: rows 2n + field, a picture is two fields)
    bool field_seen = false;
    void tick(bool ce, bool de, bool vs, uint32_t rgb, uint64_t cyc, bool ilace = false, bool field = false) {
        if (!ce) return;
        if (vs && !prev_vs && ilace && !field_seen) {
            field_seen = true;
            sx = 0; sy = 0; in_line = false; prev_vs = vs;
            return;
        }
        if (vs && !prev_vs) field_seen = false;
        if (vs && !prev_vs) {
            if (width > 0 && sy > 0) {
                height = ilace ? 2 * sy : sy;
                frames++;
                bool mode_chg = (width != last_w || height != last_h);
                if (mode_chg || (frames % 10 == 0) || (snap_every > 0 && (frames % snap_every == 0))) {
                    std::fprintf(stderr,
                                 "[VIDEO] Frame #%llu @ cyc %llu: %dx%d (nonzero=%llu)\n",
                                 (unsigned long long)frames, (unsigned long long)cyc,
                                 width, height, (unsigned long long)nonzero_pixels);
                }
                if (!dump_dir.empty() &&
                    (mode_chg || frames == 1 || (snap_every > 0 && (frames % snap_every == 0)))) {
                    char buf[512];
                    std::snprintf(buf, sizeof(buf), "%s/frame_%05llu_%dx%d.ppm",
                                  dump_dir.c_str(), (unsigned long long)frames, width, height);
                    save_ppm(buf, width, height);
                }
                last_w = width;
                last_h = height;
            }
            sx = 0;
            sy = 0;
            width = 0;
            in_line = false;
            nonzero_pixels = 0;
        } else if (de) {
            int row = ilace ? 2 * sy + field : sy;
            if (sx < MAX_W && row < MAX_H) {
                size_t idx = (static_cast<size_t>(row) * MAX_W + sx) * 3;
                uint8_t r = (rgb >> 16) & 0xFF;
                uint8_t g = (rgb >> 8) & 0xFF;
                uint8_t b = rgb & 0xFF;
                fb[idx + 0] = r;
                fb[idx + 1] = g;
                fb[idx + 2] = b;
                if (rgb != 0) nonzero_pixels++;
            }
            sx++;
            in_line = true;
        } else if (in_line) {
            if (sx > width) width = sx;
            sx = 0;
            sy++;
            in_line = false;
        }
        prev_vs = vs;
    }
};

struct WavWriter {
    FILE *f = nullptr;
    uint32_t samples = 0;
    uint64_t nonzero = 0;

    bool open(const std::string &path) {
        f = std::fopen(path.c_str(), "wb");
        if (!f) return false;
        uint8_t hdr[44] = {0};
        std::fwrite(hdr, 1, 44, f);
        return true;
    }

    void push(int32_t l24, int32_t r24) {
        // Sign-extend 24-bit to 32-bit, take top 16 bits for PCM16 WAV
        if (l24 & 0x800000) l24 |= ~0xFFFFFF;
        if (r24 & 0x800000) r24 |= ~0xFFFFFF;
        int16_t s[2] = {
            static_cast<int16_t>(l24 >> 8),
            static_cast<int16_t>(r24 >> 8),
        };
        if (s[0] != 0 || s[1] != 0) nonzero++;
        if (f) {
            std::fwrite(s, sizeof(int16_t), 2, f);
            samples++;
        }
    }

    void close() {
        if (!f) return;
        uint32_t data_bytes = samples * 4;
        uint32_t riff_size = 36 + data_bytes;
        uint8_t hdr[44];
        std::memcpy(hdr + 0, "RIFF", 4);
        std::memcpy(hdr + 4, &riff_size, 4);
        std::memcpy(hdr + 8, "WAVEfmt ", 8);
        uint32_t fmt_sz = 16;
        uint16_t pcm = 1, ch = 2, align = 4, bits = 16;
        uint32_t sr = 48000, br = 48000 * 4;
        std::memcpy(hdr + 16, &fmt_sz, 4);
        std::memcpy(hdr + 20, &pcm, 2);
        std::memcpy(hdr + 22, &ch, 2);
        std::memcpy(hdr + 24, &sr, 4);
        std::memcpy(hdr + 28, &br, 4);
        std::memcpy(hdr + 32, &align, 2);
        std::memcpy(hdr + 34, &bits, 2);
        std::memcpy(hdr + 36, "data", 4);
        std::memcpy(hdr + 40, &data_bytes, 4);
        std::fseek(f, 0, SEEK_SET);
        std::fwrite(hdr, 1, 44, f);
        std::fclose(f);
        f = nullptr;
        std::fprintf(stderr, "[AUDIO] Saved WAV: %u stereo frames (%.2fs, nonzero=%llu)\n",
                     samples, static_cast<double>(samples) / 48000.0,
                     (unsigned long long)nonzero);
    }
};

struct ScheduledKey {
    uint64_t cycle;
    uint8_t byte;
};

// When a line with this text comes out of the debug port: write the RAM (not what is still in the caches) into the file, then press keys
struct AtLine {
    std::string line, file;
    std::vector<uint8_t> keys;
};

int main(int argc, char **argv) {
    std::string stop_on;
    bool        stop = false;
    Verilated::commandArgs(argc, argv);

    std::string disk_path;
    std::string dump_dir;
    std::string wav_path;
    uint64_t max_cycles = 50'000'000;
    int ram_lat = 1;
    int snap_every = 10;
    bool trace_disk = false;
    bool trace_io_sum = false;
    bool trace_post = true;
    bool trace_s3_io = false;
    bool trace_pci = false;
    bool fast_win98 = false;
    bool pipe_ram = true;
    uint64_t report_every = 5'000'000;
    std::vector<ScheduledKey> kbd_events;
    std::vector<ScheduledKey> mouse_events;
    CdHost cd;
    std::vector<std::pair<std::string, std::string>> cd_events;
    struct MouseMove { std::string line; int x, y, wheel, buttons; };
    std::vector<MouseMove> mouse_on;
    std::deque<MouseMove> mouse_moves;                 // to be sent
    std::vector<AtLine> at_lines;
    int com_clocks = 0, com_n = 0, com_t = 0; unsigned com_lost = 0; std::string com_line;       // --com: the serial line sends a character in so many clocks, eight can wait

    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--disk" && i + 1 < argc) disk_path = argv[++i];
        else if (a == "--com" && i + 1 < argc) com_clocks = std::atoi(argv[++i]);
        else if (a == "--dump-dir" && i + 1 < argc) dump_dir = argv[++i];
        else if (a == "--dump-wav" && i + 1 < argc) wav_path = argv[++i];
        else if (a == "--max-cycles" && i + 1 < argc) max_cycles = std::strtoull(argv[++i], nullptr, 0);
        else if (a == "--ram-lat" && i + 1 < argc) ram_lat = std::atoi(argv[++i]);
        else if (a == "--snap-every" && i + 1 < argc) snap_every = std::atoi(argv[++i]);
        else if (a == "--report-every" && i + 1 < argc) report_every = std::strtoull(argv[++i], nullptr, 0);
        else if (a == "--trace-disk") trace_disk = true;
        else if (a == "--trace-io-sum") trace_io_sum = true;
        else if (a == "--trace-s3-io") trace_s3_io = true;
        else if (a == "--trace-pci") trace_pci = true;
        else if (a == "--no-post") trace_post = false;
        else if (a == "--stop-on" && i + 1 < argc) stop_on = argv[++i];   // end after this line on the debug port
        else if (a == "--at" && i + 3 < argc) {                            // <text of a line> <file for the RAM, or -> <PS/2 set 2 bytes in hex, or ->
            AtLine e{argv[i + 1], argv[i + 2], {}};
            std::string k = argv[i + 3];
            for (size_t j = 0; k != "-" && j + 1 < k.size(); j += 2) e.keys.push_back(uint8_t(std::strtoul(k.substr(j, 2).c_str(), nullptr, 16)));
            at_lines.push_back(e);
            i += 3;
        }
        else if (a == "--fast-win98") fast_win98 = true;
        else if (a == "--no-pipe") pipe_ram = false;
        else if (a == "--cd" && i + 1 < argc) {        // (this program is soc/sim/tb_pc_soc)
            std::string me = argv[0], root = me.find('/') == std::string::npos ? "../.." : me.substr(0, me.rfind('/')) + "/../..";
            if (!cd.start({"python3", "-B", root + "/tools/ku5_atapi.py", "pipe", argv[++i]})) return 1;
        } else if (a == "--cd-on" && i + 1 < argc) {
            std::string spec = argv[++i]; auto sep = spec.find(':'); cd_events.push_back({spec.substr(0, sep), spec.substr(sep + 1)});
        } else if (a == "--mouse-on" && i + 1 < argc) {
            std::string spec = argv[++i]; auto sep = spec.find(':'); MouseMove m{spec.substr(0, sep), 0, 0, 0, 0};
            if (sep != std::string::npos) std::sscanf(spec.c_str() + sep + 1, "%d,%d,%d,%d", &m.x, &m.y, &m.wheel, &m.buttons);
            mouse_on.push_back(m);
        }
        else if (a == "--key" && i + 1 < argc) {
            // Format: cycle:hexbyte (PS/2 Set 2 byte)
            std::string spec = argv[++i];
            auto sep = spec.find(':');
            if (sep != std::string::npos) {
                uint64_t c = std::strtoull(spec.substr(0, sep).c_str(), nullptr, 0);
                uint8_t b = static_cast<uint8_t>(std::strtoul(spec.substr(sep + 1).c_str(), nullptr, 16));
                kbd_events.push_back({c, b});
            }
        } else if (a == "--mouse" && i + 1 < argc) {
            // Format: cycle:hexbyte (PS/2 Mouse byte)
            std::string spec = argv[++i];
            auto sep = spec.find(':');
            if (sep != std::string::npos) {
                uint64_t c = std::strtoull(spec.substr(0, sep).c_str(), nullptr, 0);
                uint8_t b = static_cast<uint8_t>(std::strtoul(spec.substr(sep + 1).c_str(), nullptr, 16));
                mouse_events.push_back({c, b});
            }
        }
    }

    CowDisk disk;
    if (!disk_path.empty()) {
        if (!disk.open_ro(disk_path)) return 1;
        if (fast_win98) {
            // Pure in-memory COW patch of C:\MSDOS.SYS (BootDelay=0, Logo=0, AutoScan=0,
            // BootMenu=0, DoubleBuffer=0) and C:\WINDOWS\SCANREG.INI (Backup=0, Optimize=0)
            // so Verilator skips slow real-mode CAB compression & boot logo delays.
            uint8_t mbr[512], bpb[512], dir[512], sec[512];
            if (disk.read_sector(0, mbr)) {
                uint32_t p0_lba = 0;
                std::memcpy(&p0_lba, mbr + 446 + 8, 4);
                if (p0_lba > 0 && disk.read_sector(p0_lba, bpb)) {
                    uint16_t bps = 0, rsvd = 0, root_ent = 0, spf16 = 0;
                    uint8_t spc = bpb[13], nfats = bpb[16];
                    uint32_t spf32 = 0;
                    std::memcpy(&bps, bpb + 11, 2);
                    std::memcpy(&rsvd, bpb + 14, 2);
                    std::memcpy(&root_ent, bpb + 17, 2);
                    std::memcpy(&spf16, bpb + 22, 2);
                    std::memcpy(&spf32, bpb + 36, 4);
                    uint32_t spf = spf16 ? spf16 : spf32;
                    uint32_t fat_lba = p0_lba + rsvd;
                    uint32_t root_lba = fat_lba + nfats * spf;
                    uint32_t root_secs = (root_ent * 32 + 511) / 512;
                    uint32_t data_lba = root_lba + root_secs;
                    bool patched_msdos = false;
                    uint32_t win_clus = 0;
                    for (uint32_t s = 0; s < root_secs; s++) {
                        if (!disk.read_sector(root_lba + s, dir)) break;
                        for (int e = 0; e < 512; e += 32) {
                            if (!patched_msdos && std::memcmp(dir + e, "MSDOS   SYS", 11) == 0) {
                                uint16_t clo = 0, chi = 0;
                                std::memcpy(&chi, dir + e + 20, 2);
                                std::memcpy(&clo, dir + e + 26, 2);
                                uint32_t clus = ((uint32_t)chi << 16) | clo;
                                uint32_t lba = data_lba + (clus - 2) * spc;
                                if (disk.read_sector(lba, sec)) {
                                    std::string txt(reinterpret_cast<char *>(sec), 512);
                                    auto rep_one = [&](const char *from, const char *to) {
                                        auto pos = txt.find(from);
                                        if (pos != std::string::npos) txt.replace(pos, std::strlen(from), to);
                                    };
                                    rep_one("AutoScan=1", "AutoScan=0");
                                    rep_one("BootMenu=1", "BootMenu=0");
                                    rep_one("DoubleBuffer=1", "DoubleBuffer=0");
                                    auto q = txt.find("\r\n;\r\n");
                                    if (q != std::string::npos) {
                                        std::string ins = "\r\nBootDelay=0\r\nLogo=0\r\n;";
                                        if (q + ins.size() <= 512) {
                                            txt.replace(q, ins.size(), ins);
                                        }
                                    }
                                    std::memcpy(sec, txt.data(), 512);
                                    disk.write_sector(lba, sec);
                                    std::fprintf(stderr, "[DISK] COW-patched C:\\MSDOS.SYS @ LBA %u (BootDelay=0, Logo=0, AutoScan=0, DoubleBuffer=0)\n", lba);
                                    patched_msdos = true;
                                }
                            } else if (win_clus == 0 && std::memcmp(dir + e, "WINDOWS    ", 11) == 0) {
                                uint16_t clo = 0, chi = 0;
                                std::memcpy(&chi, dir + e + 20, 2);
                                std::memcpy(&clo, dir + e + 26, 2);
                                win_clus = ((uint32_t)chi << 16) | clo;
                            }
                        }
                    }
                    // Walk C:\WINDOWS directory cluster chain to patch SCANREG.INI
                    if (win_clus >= 2 && spf16 > 0) {
                        uint32_t c = win_clus;
                        bool patched_sr = false;
                        int max_hops = 256;
                        while (c >= 2 && c < 0xFFF8 && !patched_sr && max_hops-- > 0) {
                            uint32_t clba = data_lba + (c - 2) * spc;
                            for (uint32_t s = 0; s < spc && !patched_sr; s++) {
                                if (!disk.read_sector(clba + s, dir)) break;
                                for (int e = 0; e < 512; e += 32) {
                                    if (std::memcmp(dir + e, "SCANREG INI", 11) == 0) {
                                        uint16_t clo = 0, chi = 0;
                                        std::memcpy(&chi, dir + e + 20, 2);
                                        std::memcpy(&clo, dir + e + 26, 2);
                                        uint32_t fc = ((uint32_t)chi << 16) | clo;
                                        uint32_t lba = data_lba + (fc - 2) * spc;
                                        if (disk.read_sector(lba, sec)) {
                                            std::string txt(reinterpret_cast<char *>(sec), 512);
                                            auto p1 = txt.find("Backup=1");
                                            if (p1 != std::string::npos) txt.replace(p1, 8, "Backup=0");
                                            auto p2 = txt.find("Optimize=1");
                                            if (p2 != std::string::npos) txt.replace(p2, 10, "Optimize=0");
                                            std::memcpy(sec, txt.data(), 512);
                                            disk.write_sector(lba, sec);
                                            std::fprintf(stderr, "[DISK] COW-patched C:\\WINDOWS\\SCANREG.INI @ LBA %u (Backup=0, Optimize=0)\n", lba);
                                            patched_sr = true;
                                        }
                                        break;
                                    }
                                }
                            }
                            uint8_t fsec[512];
                            uint32_t fat_off = c * 2;
                            if (!disk.read_sector(fat_lba + fat_off / 512, fsec)) break;
                            uint16_t nxt = 0;
                            std::memcpy(&nxt, fsec + (fat_off % 512), 2);
                            c = nxt;
                        }
                    }
                    disk.wr_cnt = 0;
                    disk.rd_cnt = 0;
                }
            }
        }
    } else {
        disk.total_sectors = 2048; // 1 MiB blank fallback
    }

    if (!dump_dir.empty()) {
        ::mkdir(dump_dir.c_str(), 0755);
    }

    FrameCapture video;
    video.dump_dir = dump_dir;
    video.snap_every = snap_every;

    WavWriter wav;
    if (!wav_path.empty()) wav.open(wav_path);

    // Allocate 128 MiB guest RAM (aligned, zero-initialized)
    std::vector<uint32_t> ram(RAM_BYTES / 4, 0);

    auto *dut = new Vpc_soc_top;
    dut->clk = 0;
    dut->clk_audio = 0;
    dut->rst = 1;
    dut->ram_ack = 0;
    dut->ram_pipe_en = pipe_ram ? 1 : 0;
    dut->ram_cmd_ack = 0;
    dut->ram_rd_valid = 0;
    for (int w = 0; w < 8; w++) dut->ram_rdata[w] = 0;
    dut->disk_sectors = disk.total_sectors;
    dut->blk_buf_we = 0;
    dut->blk_buf_waddr = 0;
    dut->blk_buf_wdata = 0;
    dut->blk_buf_raddr = 0;
    dut->blk_done = 0;
    dut->blk_err = 0;
    dut->cd_busy = 0;
    dut->cd_ans = 0;
    int cd_wait = 0;                                   // clocks until the answer
    dut->in_req = 0;
    std::memset(&dut->in_d[0], 0, sizeof dut->in_d);
    dut->phys_ps2_kbclk_in = 1;
    dut->phys_ps2_kbdat_in = 1;
    dut->phys_ps2_mouseclk_in = 1;
    dut->phys_ps2_mousedat_in = 1;
    dut->phys_ps2_kbd_present = 0;
    dut->phys_ps2_mouse_present = 0;
    dut->vm_room = 1;

    // Video memory in DDR4 (the S3 with 4 MB; not used by the 1 MB version)
    std::vector<uint8_t> vmem(4u << 20, 0);
    int vr_wait = 0, sc_i = -1000, sc_n = 0;
    uint32_t sc_ln = 0, sc_cl = 0;
    bool sc_bk = false, sc_cu = false;
    int ov_i = -1000, ov_n = 0;
    uint32_t ov_ln = 0;
    bool ov_bk = false;

    bool in_done = false;                              // the input packet is taken in this clock
    auto step_clk = [&](uint64_t cyc) {
        if (dut->in_req) { dut->eval(); if (dut->in_ack) in_done = true; }
        dut->clk = 1;
        if ((cyc & 3) == 0) dut->clk_audio = 1;
        dut->eval();
        dut->clk = 0;
        if ((cyc & 3) == 2) dut->clk_audio = 0;
        dut->eval();
    };

    // Hold reset for 16 cycles
    for (uint64_t i = 0; i < 16; i++) step_clk(i);
    dut->rst = 0;

    // External RAM latency FSM (legacy + pipelined ku5p_ddr4_bridge model)
    int ram_wait = 0;
    bool ram_active = false;
    bool ram_wr_q = false;
    uint32_t ram_line_q = 0;
    uint32_t ram_wbuf[8] = {0};
    struct PipeRd {
        uint64_t ret_cyc;
        uint32_t data[8];
    };
    std::deque<PipeRd> pipe_rd_q;
    bool pipe_cmd_ack_q = false;

    // Block Disk Transfer FSM (128 dwords = 512 bytes)
    enum { BLK_IDLE, BLK_RD_FILL, BLK_WR_DRAIN } blk_st = BLK_IDLE;
    uint8_t blk_sec[512] = {0};
    int blk_idx = 0;
    uint32_t blk_lba_q = 0;
    uint32_t last_rd_lba = 0xFFFFFFFFu;
    uint32_t rd_run_len = 0;

    size_t kbd_pos = 0;
    size_t mouse_pos = 0;
    uint64_t total_insns = 0;
    uint64_t last_ret_cyc = 0;
    bool stall_dumped = false;
    uint32_t last_cr0 = 0xFFFFFFFF;
    uint8_t last_cpl = 0xFF;
    uint32_t last_pc = 0;
    std::string console_line;

    auto t0 = std::chrono::steady_clock::now();

    uint64_t actual_cyc = 0;
    for (uint64_t cyc = 0; !stop && cyc < max_cycles; cyc++) {
        actual_cyc = cyc + 1;
        // ---- Sample DUT outputs BEFORE rising edge ----
        // 1. RAM 256-bit cache-line interface
        dut->ram_ack = 0;
        dut->ram_pipe_en = pipe_ram ? 1 : 0;
        dut->ram_cmd_ack = 0;
        dut->ram_rd_valid = 0;
        bool pipe_accept_now = false;
        bool pipe_wr_now = false;
        uint32_t pipe_line_now = 0;
        uint32_t pipe_wbuf_now[8] = {0};
        if (!pipe_ram) {
            if (!ram_active) {
                if (dut->ram_req) {
                    ram_active = true;
                    ram_wr_q = dut->ram_wr;
                    ram_line_q = dut->ram_addr; // [26:5] -> line index 0..4M-1
                    for (int w = 0; w < 8; w++) ram_wbuf[w] = dut->ram_wdata[w];
                    ram_wait = (ram_lat > 1) ? (ram_lat - 1) : 0;
                }
            }
            if (ram_active) {
                if (ram_wait > 0) {
                    ram_wait--;
                } else {
                    if (ram_line_q < RAM_LINES) {
                        size_t base = static_cast<size_t>(ram_line_q) * 8;
                        if (ram_wr_q) {
                            for (int w = 0; w < 8; w++) ram[base + w] = ram_wbuf[w];
                        } else {
                            for (int w = 0; w < 8; w++) dut->ram_rdata[w] = ram[base + w];
                        }
                    } else {
                        for (int w = 0; w < 8; w++) dut->ram_rdata[w] = 0xFFFFFFFFu;
                    }
                    dut->ram_ack = 1;
                    ram_active = false;
                }
            }
        } else {
            dut->ram_cmd_ack = pipe_cmd_ack_q ? 1 : 0;
            if (!pipe_rd_q.empty() && cyc >= pipe_rd_q.front().ret_cyc) {
                for (int w = 0; w < 8; w++) dut->ram_rdata[w] = pipe_rd_q.front().data[w];
                dut->ram_rd_valid = 1;
            }
            if (dut->ram_req && !pipe_cmd_ack_q && (dut->ram_wr || pipe_rd_q.size() < 4)) {
                pipe_accept_now = true;
                pipe_wr_now = (dut->ram_wr != 0);
                pipe_line_now = dut->ram_addr;
                for (int w = 0; w < 8; w++) pipe_wbuf_now[w] = dut->ram_wdata[w];
            }
        }

        // 2. Block Disk Backend (IDE 512B buffer fill / drain)
        dut->blk_buf_we = 0;
        dut->blk_done = 0;
        dut->blk_err = 0;
        if (blk_st == BLK_IDLE) {
            if (dut->blk_rd_req) {
                blk_lba_q = dut->blk_lba;
                const uint8_t *cd_sec = (blk_lba_q >> 27) ? cd.sector(blk_lba_q) : nullptr;
                if (cd_sec) std::memcpy(blk_sec, cd_sec, 512);
                bool ok = (blk_lba_q >> 27) ? cd_sec != nullptr : disk.read_sector(blk_lba_q, blk_sec);
                if (trace_disk) {
                    std::fprintf(stderr, "[IDE] RD LBA=%u (ok=%d) @ cyc %llu\n",
                                 blk_lba_q, ok ? 1 : 0, (unsigned long long)cyc);
                } else if (trace_io_sum) {
                    if (last_rd_lba == 0xFFFFFFFFu || blk_lba_q != last_rd_lba + 1) {
                        if (rd_run_len > 1) {
                            std::fprintf(stderr, "[IDE]   ... +%u seq sectors (end LBA=%u)\n",
                                         rd_run_len - 1, last_rd_lba);
                        }
                        std::fprintf(stderr, "[IDE] RD LBA=%u @ cyc %llu\n",
                                     blk_lba_q, (unsigned long long)cyc);
                        rd_run_len = 1;
                    } else {
                        rd_run_len++;
                    }
                    last_rd_lba = blk_lba_q;
                }
                if (!ok) {
                    dut->blk_err = 1;
                    dut->blk_done = 1;
                } else {
                    blk_idx = 0;
                    blk_st = BLK_RD_FILL;
                }
            } else if (dut->blk_wr_req) {
                blk_lba_q = dut->blk_lba;
                blk_idx = 0;
                dut->blk_buf_raddr = 0;
                blk_st = BLK_WR_DRAIN;
            }
        } else if (blk_st == BLK_RD_FILL) {
            uint32_t dw = 0;
            std::memcpy(&dw, &blk_sec[blk_idx * 4], 4);
            dut->blk_buf_we = 1;
            dut->blk_buf_waddr = blk_idx;
            dut->blk_buf_wdata = dw;
            if (blk_idx == 127) {
                dut->blk_done = 1;
                blk_st = BLK_IDLE;
            } else {
                blk_idx++;
            }
        } else if (blk_st == BLK_WR_DRAIN) {
            // blk_buf_rdata is combinational from blk_buf_raddr
            uint32_t dw = dut->blk_buf_rdata;
            std::memcpy(&blk_sec[blk_idx * 4], &dw, 4);
            if (blk_idx == 127) {
                bool ok = disk.write_sector(blk_lba_q, blk_sec);
                if (trace_disk || trace_io_sum) {
                    std::fprintf(stderr, "[IDE] WR LBA=%u (ok=%d) @ cyc %llu data=%02x%02x%02x%02x%02x%02x%02x%02x\n",
                                 blk_lba_q, ok ? 1 : 0, (unsigned long long)cyc,
                                 blk_sec[0], blk_sec[1], blk_sec[2], blk_sec[3],
                                 blk_sec[4], blk_sec[5], blk_sec[6], blk_sec[7]);
                }
                dut->blk_err = ok ? 0 : 1;
                dut->blk_done = 1;
                blk_st = BLK_IDLE;
            } else {
                blk_idx++;
                dut->blk_buf_raddr = blk_idx;
            }
        }

        // 2b. CD-ROM drive: the answer of the host program after about 100 us
        dut->cd_on = cd.on();                          // (every time: the first eval() writes the default value into the port)
        if (!dut->cd_req) { dut->cd_ans = 0; dut->cd_busy = 0; cd_wait = 16000; }
        else if (!dut->cd_ans && --cd_wait <= 0) {
            uint32_t c[4], a[2];
            for (int w = 0; w < 4; w++) c[w] = dut->cd_c[w];
            cd.command(c, a);
            dut->cd_a = a[0] | (uint64_t)a[1] << 32;
            dut->cd_ans = 1;
            if (trace_disk || trace_io_sum)
                std::fprintf(stderr, "[CD] command %02x @ cyc %llu: %s, sector %x, %u bytes\n", c[0] & 255, (unsigned long long)cyc, a[1] >> 27 & 1 ? "CHECK CONDITION" : "good",
                             (a[1] & 0x3FFFFF) << 5 | a[0] >> 27, a[0] & 0x7FFFFFF);
        } else dut->cd_busy = 1;

        // 3. Scripted Keyboard & Mouse Injection
        // (input packets of ku5_vhid: 0 dx, 2 dy, 4 wheel, 5 buttons and "valid", 6 number of key bytes, 8 key bytes; three bytes of the mouse script are one event)
        if (in_done) { dut->in_req = 0; in_done = false; }
        if (!dut->in_req) {
            uint8_t p[24] = {0};
            if (kbd_pos < kbd_events.size() && cyc >= kbd_events[kbd_pos].cycle) { p[6] = 1; p[8] = kbd_events[kbd_pos++].byte; dut->in_req = 1; }
            else if (mouse_pos + 2 < mouse_events.size() && cyc >= mouse_events[mouse_pos + 2].cycle) {
                uint8_t f = mouse_events[mouse_pos].byte; int16_t dx = int16_t(mouse_events[mouse_pos + 1].byte - ((f & 0x10) ? 256 : 0)), dy = int16_t(mouse_events[mouse_pos + 2].byte - ((f & 0x20) ? 256 : 0));
                std::memcpy(p, &dx, 2); std::memcpy(p + 2, &dy, 2); p[5] = 0x80 | (f & 7); mouse_pos += 3; dut->in_req = 1;
            } else if (!mouse_moves.empty()) {
                MouseMove m = mouse_moves.front(); mouse_moves.pop_front(); int16_t dx = int16_t(m.x), dy = int16_t(m.y);
                std::memcpy(p, &dx, 2); std::memcpy(p + 2, &dy, 2); p[4] = uint8_t(m.wheel); p[5] = 0x80 | (m.buttons & 7); dut->in_req = 1;
            }
            if (dut->in_req) std::memcpy(&dut->in_d[0], p, 24);
        }

        // 4. Video side of the DDR4: writes, row reads (8 clocks), display line and cursor row after 60 clocks, a beat a clock
        dut->vr_done = 0; dut->sc_wr = 0; dut->sc_cur_wr = 0; dut->ov_wr = 0;
        if (dut->vm_go) {
            uint64_t d = dut->vm_wd;
            for (int b = 0; b < 8; b++)
                if (dut->vm_be >> b & 1) vmem[dut->vm_row * 8u + b] = uint8_t(d >> (8 * b));
        }
        if (dut->vr_req && ++vr_wait >= 8) {
            uint64_t d;
            std::memcpy(&d, &vmem[dut->vr_row * 8u], 8);
            dut->vr_q = d; dut->vr_done = 1; vr_wait = 0;
        }
        if (dut->sc_go) {
            sc_ln = dut->sc_line; sc_cl = dut->sc_cur_line; sc_n = dut->sc_beats; sc_bk = dut->sc_bank; sc_cu = dut->sc_cur; sc_i = -60;
        } else if (sc_i > -1000) {
            if (sc_i >= 0 && sc_i < sc_n) {
                dut->sc_wr = 1; dut->sc_a = (sc_bk ? 256 : 0) | sc_i; std::memcpy(&dut->sc_d[0], &vmem[((sc_ln + sc_i) & 0x3FFFF) * 16u], 16);
            } else if (sc_i == sc_n) {
                if (sc_cu) { dut->sc_cur_wr = 1; std::memcpy(&dut->sc_d[0], &vmem[(sc_cl & 0x3FFFF) * 16u], 16); }
                sc_i = -1001;
            }
            sc_i++;
        }
        if (dut->ov_go) {
            ov_ln = dut->ov_line; ov_n = dut->ov_beats; ov_bk = dut->ov_bank; ov_i = -60;
        } else if (ov_i > -1000 && sc_i <= -1000) {
            if (ov_i >= 0 && ov_i < ov_n) {
                dut->ov_wr = 1; dut->sc_a = (ov_bk ? 256 : 0) | ov_i; std::memcpy(&dut->sc_d[0], &vmem[((ov_ln + ov_i) & 0x3FFFF) * 16u], 16);
            } else if (ov_i == ov_n) ov_i = -1001;
            ov_i++;
        }

        // ---- Rising + Falling Clock Edge ----
        step_clk(cyc);

        if (pipe_ram) {
            pipe_cmd_ack_q = false;
            if (dut->ram_rd_valid && !pipe_rd_q.empty()) pipe_rd_q.pop_front();
            if (pipe_accept_now) {
                pipe_cmd_ack_q = true;
                if (pipe_wr_now) {
                    if (pipe_line_now < RAM_LINES) {
                        size_t base = static_cast<size_t>(pipe_line_now) * 8;
                        for (int w = 0; w < 8; w++) ram[base + w] = pipe_wbuf_now[w];
                    }
                } else {
                    PipeRd pr{};
                    uint64_t lat = (ram_lat > 1) ? static_cast<uint64_t>(ram_lat) : 2ULL;
                    uint64_t target = cyc + lat;
                    if (!pipe_rd_q.empty() && target < pipe_rd_q.back().ret_cyc + 2)
                        target = pipe_rd_q.back().ret_cyc + 2;
                    pr.ret_cyc = target;
                    if (pipe_line_now < RAM_LINES) {
                        size_t base = static_cast<size_t>(pipe_line_now) * 8;
                        for (int w = 0; w < 8; w++) pr.data[w] = ram[base + w];
                    } else {
                        for (int w = 0; w < 8; w++) pr.data[w] = 0xFFFFFFFFu;
                    }
                    pipe_rd_q.push_back(pr);
                }
            }
        }

        // ---- Observe DUT outputs AFTER clock edge ----
        uint8_t rv = dut->dbg_ret_insn_v;
        if (rv) {
            total_insns += ((rv & 1) ? 1 : 0) + ((rv & 2) ? 1 : 0) + ((rv & 4) ? 1 : 0);
            last_pc = dut->dbg_cpu_pc;
            last_ret_cyc = cyc;
            stall_dumped = false;
        } else if (dut->dbg_cpu_halted && ((dut->dbg_eflags >> 9) & 1)) {
            last_ret_cyc = cyc;                                                     // (HLT with interrupts on: an idle system waits up to 10 ms for its clock)
        } else if (!stall_dumped && cyc > 1000 && (cyc - last_ret_cyc) == 500000) {
            stall_dumped = true;
            uint32_t lin_pc = dut->dbg_cs_base + last_pc;
            std::fprintf(stderr,
                "[STALL] 500k cyc no retire @ cyc=%llu insns=%llu halted=%d CS_BASE=0x%08x last_PC=0x%08x (lin=0x%08x)\n"
                "        F1_PC=0x%08x ROB_CNT=%u ROB_HEAD_PC=0x%08x ROB_HEAD_OP=%u CR0=0x%08x EFLAGS=0x%08x (IF=%d)\n"
                "        PIC_INTR=%d vec=0x%02x IO_PEND=%d port=0x%04x MMIO_PEND=%d addr=0x%08x\n",
                (unsigned long long)cyc, (unsigned long long)total_insns, dut->dbg_cpu_halted,
                dut->dbg_cs_base, last_pc, lin_pc,
                dut->dbg_f1_pc, dut->dbg_rob_cnt, dut->dbg_rob_head_pc, dut->dbg_rob_head_op,
                dut->dbg_cr0, dut->dbg_eflags, (dut->dbg_eflags >> 9) & 1,
                dut->dbg_pic_intr, dut->dbg_pic_vec,
                dut->dbg_io_pending, dut->dbg_io_port,
                dut->dbg_mmio_pending, dut->dbg_mmio_addr);
            if (lin_pc + 32 < RAM_BYTES) {
                std::fprintf(stderr, "        BYTES @ 0x%08x:", lin_pc);
                const uint8_t *rb = reinterpret_cast<const uint8_t *>(ram.data());
                for (int b = 0; b < 32; b++) std::fprintf(stderr, " %02x", rb[lin_pc + b]);
                std::fprintf(stderr, "\n");
            }
            break;
        }
        if (trace_pci && dut->dbg_io_v &&
            dut->dbg_io_port >= 0x0CF8 && dut->dbg_io_port <= 0x0CFF) {
            std::fprintf(stderr, "[PCI] cyc=%llu %s 0x%04x = 0x%08x (CS_BASE=0x%08x PC=0x%08x)\n",
                         (unsigned long long)cyc, dut->dbg_io_wr ? "WR" : "RD",
                         dut->dbg_io_port, dut->dbg_io_data, dut->dbg_cs_base, last_pc);
        }
        if (trace_pci && rv && dut->dbg_cs_base == 0xF0000 && dut->dbg_cpu_pc == 0xC850) {
            std::fprintf(stderr, "[INT1A_B1] cyc=%llu PC=0xC850\n", (unsigned long long)cyc);
        }
        if (trace_pci && rv) {
            uint32_t lin_pc = dut->dbg_cs_base + dut->dbg_cpu_pc;
            if (lin_pc == 0x000FD820u || lin_pc == 0x000FD900u || lin_pc == 0x000FDC40u) {
                std::fprintf(stderr, "[BIOS32/PNP] cyc=%llu lin=0x%08x CS_BASE=0x%08x PC=0x%08x CR0=0x%08x CPL=%d\n",
                             (unsigned long long)cyc, lin_pc, dut->dbg_cs_base, dut->dbg_cpu_pc, dut->dbg_cr0, dut->dbg_cpl);
            }
        }
        if (dut->dbg_cr0 != last_cr0 || dut->dbg_cpl != last_cpl) {
            static int mode_log_cnt = 0;
            static bool logged_pg = false, logged_cpl3 = false;
            bool pg_now = ((dut->dbg_cr0 >> 31) & 1) != 0;
            bool cpl3_now = (dut->dbg_cpl == 3);
            bool milestone = (pg_now && !logged_pg) || (cpl3_now && !logged_cpl3);
            if (last_cr0 != 0xFFFFFFFF && (mode_log_cnt < 100 || milestone)) {
                std::fprintf(stderr,
                             "[CPU] Mode change #%d @ cyc %llu (insns=%llu): CR0=0x%08x (PE=%d PG=%d) CPL=%d PC=0x%08x\n",
                             mode_log_cnt, (unsigned long long)cyc, (unsigned long long)total_insns,
                             dut->dbg_cr0, (dut->dbg_cr0 & 1), (dut->dbg_cr0 >> 31) & 1,
                             dut->dbg_cpl, last_pc);
                if (pg_now) logged_pg = true;
                if (cpl3_now) logged_cpl3 = true;
            }
            if (last_cr0 != 0xFFFFFFFF) mode_log_cnt++;
            last_cr0 = dut->dbg_cr0;
            last_cpl = dut->dbg_cpl;
        }
        if (dut->dbg_post_we && trace_post) {
            std::fprintf(stderr, "[POST] 0x%02x @ cyc %llu (PC=0x%08x)\n",
                         dut->dbg_post_code, (unsigned long long)cyc, last_pc);
        }
        if (trace_s3_io && dut->dbg_io_v && (dut->dbg_io_port >= 0x4000 || (dut->dbg_io_port >= 0x0CF8 && dut->dbg_io_port <= 0x0CFF))) {
            static int s3_io_cnt = 0;
            if (s3_io_cnt < 120) {
                std::fprintf(stderr, "[S3IO] %s port=0x%04x data=0x%08x @ cyc %llu (PC=0x%08x)\n",
                             dut->dbg_io_wr ? "OUT" : "IN ",
                             dut->dbg_io_port, dut->dbg_io_data,
                             (unsigned long long)cyc, last_pc);
                s3_io_cnt++;
            }
        }
        if (com_clocks) {
            if (com_n && --com_t == 0) { com_n--; com_t = com_clocks; }
            if (dut->dbg_char_we) {
                if (com_n == 8) com_lost++;
                else {
                    if (com_n++ == 0) com_t = com_clocks;
                    if (dut->dbg_char_data == '\n') { std::fprintf(stdout, "[COM] %s (%u lost so far)\n", com_line.c_str(), com_lost); com_line.clear(); }
                    else com_line.push_back(static_cast<char>(dut->dbg_char_data));
                }
            }
            dut->dbg_char_full = com_n >= 5; dut->dbg_char_busy = com_n != 0;
        }
        if (dut->dbg_char_we) {
            char ch = static_cast<char>(dut->dbg_char_data);
            if (ch == '\n') {
                std::fprintf(stdout, "[CON] %s\n", console_line.c_str());
                std::fflush(stdout);
                if (!stop_on.empty() && console_line == stop_on) stop = true;
                for (auto &e : cd_events) if (console_line == e.first) cd.insert(e.second);
                for (auto &m : mouse_on) if (console_line == m.line) mouse_moves.push_back(m);
                for (auto &e : at_lines) {
                    if (console_line.find(e.line) == std::string::npos) continue;
                    if (e.file != "-") {
                        FILE *f = std::fopen(e.file.c_str(), "wb");
                        if (!f || std::fwrite(ram.data(), 1, RAM_BYTES, f) != RAM_BYTES) { std::perror(e.file.c_str()); return 1; }
                        std::fclose(f);
                        std::fprintf(stderr, "[RAM] written to %s @ cyc %llu\n", e.file.c_str(), (unsigned long long)cyc);
                    }
                    for (size_t j = 0; j < e.keys.size(); j++) kbd_events.push_back({cyc + 20000 * (j + 1), e.keys[j]});
                }
                console_line.clear();
            } else if (ch != '\r') {
                console_line.push_back(ch);
                if (console_line.size() >= 120) {
                    std::fprintf(stdout, "[CON] %s\n", console_line.c_str());
                    std::fflush(stdout);
                    console_line.clear();
                }
            }
        }

        video.tick(dut->vid_ce, dut->vid_de, dut->vid_vs, dut->vid_rgb, cyc, dut->vid_ilace, dut->vid_field);

        if (dut->aud_sample_valid) {
            wav.push(static_cast<int32_t>(dut->aud_sample_l),
                     static_cast<int32_t>(dut->aud_sample_r));
        }

        if (report_every > 0 && cyc > 0 && (cyc % report_every == 0)) {
            auto now = std::chrono::steady_clock::now();
            double sec = std::chrono::duration<double>(now - t0).count();
            double khz = (static_cast<double>(cyc) / 1000.0) / (sec > 1e-6 ? sec : 1e-6);
            std::fprintf(stderr,
                         "[STAT] cyc=%lluM insns=%lluM IPC=%.2f speed=%.1f kHz PC=0x%08x CR0=0x%08x CPL=%d disk(R=%llu W=%llu) vid=%lluf\n",
                         (unsigned long long)(cyc / 1'000'000),
                         (unsigned long long)(total_insns / 1'000'000),
                         cyc ? static_cast<double>(total_insns) / static_cast<double>(cyc) : 0.0,
                         khz, last_pc, dut->dbg_cr0, dut->dbg_cpl,
                         (unsigned long long)disk.rd_cnt, (unsigned long long)disk.wr_cnt,
                         (unsigned long long)video.frames);
        }
    }

    if (!console_line.empty()) {
        std::fprintf(stdout, "[CON] %s\n", console_line.c_str());
        std::fflush(stdout);
    }

    // Save final captured frame if available
    if (!dump_dir.empty() && video.last_w > 0 && video.last_h > 0) {
        video.save_ppm(dump_dir + "/final.ppm", video.last_w, video.last_h);
    }
    wav.close();

    auto t1 = std::chrono::steady_clock::now();
    double elapsed = std::chrono::duration<double>(t1 - t0).count();
    std::fprintf(stderr,
                 "[DONE] cycles=%llu insns=%llu elapsed=%.2fs (%.1f kHz) disk(R=%llu W=%llu) vid_frames=%llu (%dx%d)\n",
                 (unsigned long long)actual_cyc, (unsigned long long)total_insns,
                 elapsed, (static_cast<double>(actual_cyc) / 1000.0) / (elapsed > 1e-6 ? elapsed : 1e-6),
                 (unsigned long long)disk.rd_cnt, (unsigned long long)disk.wr_cnt,
                 (unsigned long long)video.frames, video.last_w, video.last_h);

    delete dut;
    return 0;
}
