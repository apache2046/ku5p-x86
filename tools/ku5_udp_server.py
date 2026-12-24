#!/usr/bin/env python3
"""
ku5_udp_server.py — Mac Gigabit Ethernet UDP Disk (COW) + HID + Console Server
                    for Standalone ku5p-x86 PC SoC on ALIENTEK ATK-KU5

Protocol (UDP port 8650, magic = b"KU5P", little-endian 16-byte header):
  <4sBBHII  (magic, type, sub, seq, lba, flags)
  Types:
    0x01 RD_REQ  (FPGA -> Mac): read 8 sectors (4096 B) starting at lba
    0x02 RD_DATA (Mac -> FPGA): sub=chunk(0..3), 1024 B payload (2 sectors)
    0x03 WR_REQ  (FPGA -> Mac): write 1 sector (512 B) at lba
    0x04 WR_ACK  (Mac -> FPGA): ack write for seq
    0x05 INFO    (Mac -> FPGA): lba = total disk sectors
    0x10 KBD_HID (Mac -> FPGA): sub = len, PS/2 Set-2 scancode bytes
    0x11 MSE_HID (Mac -> FPGA): sub = len, 3-byte PS/2 mouse packet bytes
    0x20 CONSOLE (FPGA -> Mac): sub = len, BIOS/COM1 console bytes
    0x30 FB_SNAP_REQ (Mac -> FPGA): seq, lba = (y_end<<12)|y_start (0=all)
    0x31 FB_LINE     (FPGA -> Mac): sub=chunk(0..1), seq, y, w, h, cpx + RGB565 LE
    0x32 FB_DONE     (FPGA -> Mac): seq, aud_peak, aud_nz, h, w

Mac Quick Setup (Same Corporate LAN or Direct Ethernet to ATK-KU5 YT8531):
  # FPGA defaults to unused corporate LAN IP 10.10.23.246 (auto-learns Mac IP via INFO!)
  python3 tools/ku5_udp_server.py --disk /path/to/win98-s3check.img [--hid-web]
"""
import argparse
import http.server
import json
import math
import os
import select
import socket
import struct
import sys
import threading
import time
import urllib.parse
import webbrowser
import zlib

MAGIC = b"KU5P"
HDR_FMT = "<4sBBHII"
HDR_SZ = struct.calcsize(HDR_FMT)  # 16 bytes
FB_HDR_FMT = "<4sBBHHHHH"
assert struct.calcsize(FB_HDR_FMT) == HDR_SZ

T_RD_REQ = 0x01
T_RD_DATA = 0x02
T_WR_REQ = 0x03
T_WR_ACK = 0x04
T_INFO = 0x05
T_KBD_HID = 0x10
T_MSE_HID = 0x11
T_CONSOLE = 0x20
T_FB_SNAP_REQ = 0x30
T_FB_LINE = 0x31
T_FB_DONE = 0x32

# Standard PS/2 Set-2 Make Scancodes (Break = 0xF0 + code; Extended = 0xE0 + code)
# Used by --hid-gui (pygame) and --hid-tty
PYGAME_TO_PS2_SET2 = {
    "a": (0x1C,), "b": (0x32,), "c": (0x21,), "d": (0x23,), "e": (0x24,),
    "f": (0x2B,), "g": (0x34,), "h": (0x33,), "i": (0x43,), "j": (0x3B,),
    "k": (0x42,), "l": (0x4B,), "m": (0x3A,), "n": (0x31,), "o": (0x44,),
    "p": (0x4D,), "q": (0x15,), "r": (0x2D,), "s": (0x1B,), "t": (0x2C,),
    "u": (0x3C,), "v": (0x2A,), "w": (0x1D,), "x": (0x22,), "y": (0x35,),
    "z": (0x1A,),
    "0": (0x45,), "1": (0x16,), "2": (0x1E,), "3": (0x26,), "4": (0x25,),
    "5": (0x2E,), "6": (0x36,), "7": (0x3D,), "8": (0x3E,), "9": (0x46,),
    "`": (0x0E,), "-": (0x4E,), "=": (0x55,), "\\": (0x5D,), "[": (0x54,),
    "]": (0x5B,), ";": (0x4C,), "'": (0x52,), ",": (0x41,), ".": (0x49,),
    "/": (0x4A,), "space": (0x29,), "tab": (0x0D,), "backspace": (0x66,),
    "return": (0x5A,), "escape": (0x76,), "caps lock": (0x58,),
    "left shift": (0x12,), "right shift": (0x59,),
    "left ctrl": (0x14,), "right ctrl": (0xE0, 0x14),
    "left alt": (0x11,), "right alt": (0xE0, 0x11),
    "f1": (0x05,), "f2": (0x06,), "f3": (0x04,), "f4": (0x0C,),
    "f5": (0x03,), "f6": (0x0B,), "f7": (0x83,), "f8": (0x0A,),
    "f9": (0x01,), "f10": (0x09,), "f11": (0x78,), "f12": (0x07,),
    "up": (0xE0, 0x75), "down": (0xE0, 0x72),
    "left": (0xE0, 0x6B), "right": (0xE0, 0x74),
    "insert": (0xE0, 0x70), "delete": (0xE0, 0x71),
    "home": (0xE0, 0x6C), "end": (0xE0, 0x69),
    "page up": (0xE0, 0x7D), "page down": (0xE0, 0x7A),
}

# Standard HTML5 KeyboardEvent.code -> PS/2 Set-2 Make Scancodes (for zero-dep --hid-web)
DOM_CODE_TO_PS2_SET2 = {
    "KeyA": (0x1C,), "KeyB": (0x32,), "KeyC": (0x21,), "KeyD": (0x23,), "KeyE": (0x24,),
    "KeyF": (0x2B,), "KeyG": (0x34,), "KeyH": (0x33,), "KeyI": (0x43,), "KeyJ": (0x3B,),
    "KeyK": (0x42,), "KeyL": (0x4B,), "KeyM": (0x3A,), "KeyN": (0x31,), "KeyO": (0x44,),
    "KeyP": (0x4D,), "KeyQ": (0x15,), "KeyR": (0x2D,), "KeyS": (0x1B,), "KeyT": (0x2C,),
    "KeyU": (0x3C,), "KeyV": (0x2A,), "KeyW": (0x1D,), "KeyX": (0x22,), "KeyY": (0x35,),
    "KeyZ": (0x1A,),
    "Digit0": (0x45,), "Digit1": (0x16,), "Digit2": (0x1E,), "Digit3": (0x26,), "Digit4": (0x25,),
    "Digit5": (0x2E,), "Digit6": (0x36,), "Digit7": (0x3D,), "Digit8": (0x3E,), "Digit9": (0x46,),
    "Backquote": (0x0E,), "Minus": (0x4E,), "Equal": (0x55,), "Backslash": (0x5D,),
    "BracketLeft": (0x54,), "BracketRight": (0x5B,), "Semicolon": (0x4C,), "Quote": (0x52,),
    "Comma": (0x41,), "Period": (0x49,), "Slash": (0x4A,),
    "Space": (0x29,), "Tab": (0x0D,), "Backspace": (0x66,), "Enter": (0x5A,),
    "Escape": (0x76,), "CapsLock": (0x58,),
    "ShiftLeft": (0x12,), "ShiftRight": (0x59,),
    "ControlLeft": (0x14,), "ControlRight": (0xE0, 0x14),
    "AltLeft": (0x11,), "AltRight": (0xE0, 0x11),
    "MetaLeft": (0xE0, 0x1F), "MetaRight": (0xE0, 0x27),
    "F1": (0x05,), "F2": (0x06,), "F3": (0x04,), "F4": (0x0C,),
    "F5": (0x03,), "F6": (0x0B,), "F7": (0x83,), "F8": (0x0A,),
    "F9": (0x01,), "F10": (0x09,), "F11": (0x78,), "F12": (0x07,),
    "ArrowUp": (0xE0, 0x75), "ArrowDown": (0xE0, 0x72),
    "ArrowLeft": (0xE0, 0x6B), "ArrowRight": (0xE0, 0x74),
    "Insert": (0xE0, 0x70), "Delete": (0xE0, 0x71),
    "Home": (0xE0, 0x6C), "End": (0xE0, 0x69),
    "PageUp": (0xE0, 0x7D), "PageDown": (0xE0, 0x7A),
    "Numpad0": (0x70,), "Numpad1": (0x69,), "Numpad2": (0x72,), "Numpad3": (0x7A,),
    "Numpad4": (0x6B,), "Numpad5": (0x73,), "Numpad6": (0x74,), "Numpad7": (0x6C,),
    "Numpad8": (0x75,), "Numpad9": (0x7D,), "NumpadAdd": (0x79,), "NumpadSubtract": (0x7B,),
    "NumpadMultiply": (0x7C,), "NumpadDivide": (0xE0, 0x4A), "NumpadEnter": (0xE0, 0x5A),
    "NumpadDecimal": (0x71,),
}


def ps2_make(seq):
    return bytes(seq)


def ps2_break(seq):
    if len(seq) == 2 and seq[0] == 0xE0:
        return bytes((0xE0, 0xF0, seq[1]))
    return bytes((0xF0, seq[0]))


def ps2_mouse_packet(dx, dy, buttons):
    """Build standard 3-byte PS/2 mouse packet (buttons: bit0=L, bit1=R, bit2=M; dy>0 = up)."""
    dx = max(-127, min(127, int(dx)))
    dy = max(-127, min(127, int(dy)))
    b0 = 0x08 | (buttons & 0x07)
    if dx < 0:
        b0 |= 0x10
    if dy < 0:
        b0 |= 0x20
    return bytes((b0, dx & 0xFF, dy & 0xFF))


# Printable ASCII -> (DOM code, need_shift) for automated HID typing
ASCII_TO_DOM = {
    " ": ("Space", False), "\n": ("Enter", False), "\r": ("Enter", False), "\t": ("Tab", False),
    "-": ("Minus", False), "_": ("Minus", True), "=": ("Equal", False), "+": ("Equal", True),
    "[": ("BracketLeft", False), "{": ("BracketLeft", True),
    "]": ("BracketRight", False), "}": ("BracketRight", True),
    "\\": ("Backslash", False), "|": ("Backslash", True),
    ";": ("Semicolon", False), ":": ("Semicolon", True),
    "'": ("Quote", False), "\"": ("Quote", True),
    ",": ("Comma", False), "<": ("Comma", True),
    ".": ("Period", False), ">": ("Period", True),
    "/": ("Slash", False), "?": ("Slash", True),
    "`": ("Backquote", False), "~": ("Backquote", True),
    "!": ("Digit1", True), "@": ("Digit2", True), "#": ("Digit3", True),
    "$": ("Digit4", True), "%": ("Digit5", True), "^": ("Digit6", True),
    "&": ("Digit7", True), "*": ("Digit8", True), "(": ("Digit9", True), ")": ("Digit0", True),
}
for _c in "abcdefghijklmnopqrstuvwxyz":
    ASCII_TO_DOM[_c] = (f"Key{_c.upper()}", False)
    ASCII_TO_DOM[_c.upper()] = (f"Key{_c.upper()}", True)
for _d in "0123456789":
    ASCII_TO_DOM[_d] = (f"Digit{_d}", False)

_RGB565_LUT = None


def _get_rgb565_lut():
    global _RGB565_LUT
    if _RGB565_LUT is None:
        lut = [b""] * 65536
        for v in range(65536):
            r5 = (v >> 11) & 0x1F
            g6 = (v >> 5) & 0x3F
            b5 = v & 0x1F
            lut[v] = bytes(((r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2)))
        _RGB565_LUT = lut
    return _RGB565_LUT


def encode_png_rgb(width: int, height: int, rgb24: bytes) -> bytes:
    """Zero-dependency stdlib PNG encoder (24-bit RGB, filter 0)."""
    assert len(rgb24) == width * height * 3

    def chunk(ctype: bytes, body: bytes) -> bytes:
        crc = zlib.crc32(ctype + body) & 0xFFFFFFFF
        return struct.pack(">I", len(body)) + ctype + body + struct.pack(">I", crc)

    stride = width * 3
    raw = bytearray((stride + 1) * height)
    for y in range(height):
        dst = y * (stride + 1)
        raw[dst] = 0
        raw[dst + 1:dst + 1 + stride] = rgb24[y * stride:(y + 1) * stride]
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=6)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


class CowDiskImage:
    """Strictly Read-Only backing disk image with in-memory (and optional file) COW overlay."""
    def __init__(self, path, cow_path=None):
        self.fd = os.open(path, os.O_RDONLY)
        st = os.fstat(self.fd)
        self.total_sectors = st.st_size // 512
        self.dirty = {}  # lba -> bytes(512)
        self.cow_path = cow_path
        self.rd_reqs = 0
        self.rd_bytes = 0
        self.wr_reqs = 0
        self.wr_bytes = 0
        if cow_path and os.path.exists(cow_path):
            self._load_cow(cow_path)
        print(f"[DISK] RO+COW ready: {path} ({self.total_sectors} sectors, "
              f"{st.st_size / (1024*1024):.1f} MiB, dirty={len(self.dirty)})")

    def _load_cow(self, path):
        with open(path, "rb") as f:
            while True:
                hdr = f.read(4)
                if len(hdr) < 4:
                    break
                (lba,) = struct.unpack("<I", hdr)
                data = f.read(512)
                if len(data) < 512:
                    break
                self.dirty[lba] = data

    def save_cow(self):
        if not self.cow_path:
            return
        tmp = self.cow_path + ".tmp"
        with open(tmp, "wb") as f:
            for lba, data in sorted(self.dirty.items()):
                f.write(struct.pack("<I", lba))
                f.write(data)
        os.replace(tmp, self.cow_path)
        print(f"[DISK] Saved {len(self.dirty)} dirty sectors to {self.cow_path}")

    def read_8sectors(self, base_lba):
        """Read 4096 bytes (8 sectors) starting at base_lba."""
        self.rd_reqs += 1
        self.rd_bytes += 4096
        # Fast path: no dirty sectors in [base_lba, base_lba+7]
        has_dirty = any((base_lba + i) in self.dirty for i in range(8))
        raw = os.pread(self.fd, 4096, base_lba * 512)
        if len(raw) < 4096:
            raw = raw + b"\x00" * (4096 - len(raw))
        if not has_dirty:
            return raw
        buf = bytearray(raw)
        for i in range(8):
            d = self.dirty.get(base_lba + i)
            if d is not None:
                buf[i * 512:(i + 1) * 512] = d
        return bytes(buf)

    def patch_win98_msdos(self, logged=False, menu_default=None):
        """In-memory COW patch of C:\\MSDOS.SYS (RO disk untouched): disables splash Logo,
        AutoScan, DoubleBuffer, and optionally auto-selects Logged (2) or Safe Mode (3)."""
        mbr = self.read_8sectors(0)[:512]
        p0 = struct.unpack_from("<I", mbr, 446 + 8)[0]
        if p0 == 0 or p0 >= self.total_sectors:
            return
        bpb = self.read_8sectors(p0)[:512]
        bps, spc, rsvd, nfats, root_ent, _, _, spf16 = struct.unpack_from("<HBHBHHBH", bpb, 11)
        if bps != 512 or root_ent == 0 or spf16 == 0:
            return
        root_lba = p0 + rsvd + nfats * spf16
        root_secs = (root_ent * 32 + 511) // 512
        data_lba = root_lba + root_secs
        for s in range(0, root_secs, 8):
            chunk = self.read_8sectors(root_lba + s)
            for off in range(0, min(4096, (root_secs - s) * 512), 32):
                ent = chunk[off:off + 32]
                if ent[0] == 0:
                    return
                if ent[0:11] == b"MSDOS   SYS":
                    cl = struct.unpack_from("<H", ent, 26)[0]
                    if cl < 2:
                        return
                    lba = data_lba + (cl - 2) * spc
                    sec = self.read_8sectors(lba)[:512]
                    txt = sec.decode("latin1")
                    for k, v in [("AutoScan=1", "AutoScan=0"), ("DoubleBuffer=1", "DoubleBuffer=0"),
                                 ("BootMenu=1", "BootMenu=0")]:
                        txt = txt.replace(k, v)
                    extra = "\r\nLogo=0\r\nBootDelay=0\r\n"
                    if menu_default is not None:
                        extra += f"BootMenu=1\r\nBootMenuDefault={menu_default}\r\nBootMenuDelay=1\r\n"
                    elif logged:
                        extra += "BootMenu=1\r\nBootMenuDefault=2\r\nBootMenuDelay=1\r\n"
                    idx = txt.find("\r\n;\r\n")
                    if idx >= 0 and idx + len(extra) + 5 <= 512:
                        txt = txt[:idx] + extra + txt[idx + 2:]
                        txt = (txt[:512]).ljust(512, "x")
                    self.dirty[lba] = txt.encode("latin1")[:512]
                    mode = f"Logo=0 + MenuDefault={menu_default}" if menu_default is not None else (
                           "Logo=0 + Logged (BOOTLOG.TXT)" if logged else "Logo=0 + FastBoot")
                    print(f"[DISK] In-memory COW patched C:\\MSDOS.SYS @ LBA {lba} ({mode})", flush=True)
                    return

    def write_sector(self, lba, data512):
        assert len(data512) == 512
        self.wr_reqs += 1
        self.wr_bytes += 512
        if lba < self.total_sectors:
            self.dirty[lba] = bytes(data512)
            if getattr(self, "trace_bootlog", False):
                if b"[00" in data512 or b"Loading " in data512 or b"Init" in data512 or b"LoadSuccess" in data512 or b"LoadFail" in data512:
                    txt = data512.rstrip(b"\x00").decode("latin1", errors="replace")
                    for ln in txt.splitlines():
                        if ln.strip():
                            print(f"[BOOTLOG @{lba}] {ln}", flush=True)

    def close(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None


class Ku5UdpServer:
    def __init__(self, disk, bind_ip, fpga_ip, port):
        self.disk = disk
        self.fpga_addr = (fpga_ip, port)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4 * 1024 * 1024)
        self.sock.bind((bind_ip, port))
        self.sock.setblocking(False)
        self.running = True
        self.last_peer = self.fpga_addr
        self.lock = threading.Lock()
        self.t_start = time.monotonic()
        self.trace = None                            # --trace: every disk request, "<dBI": seconds, 1 read / 2 write, sector
        # Live RGB565 Framebuffer + 48 kHz Audio Snapshot State
        self.fb_lock = threading.Lock()
        self.fb_state_lock = threading.Lock()
        self.fb_seq = 0
        self.fb_active_seq = None
        self.fb_done_ev = threading.Event()
        self.fb_lines = {}  # (y, chunk) -> bytes(RGB565 LE)
        self.fb_meta = {"w": 0, "h": 0, "aud_peak": 0, "aud_nz": 0, "missing_lines": 0, "elapsed_ms": 0.0}

    def send_info(self):
        pkt = struct.pack(HDR_FMT, MAGIC, T_INFO, 0, 0, self.disk.total_sectors, 0)
        with self.lock:
            try:
                self.sock.sendto(pkt, self.last_peer)
            except OSError:
                pass

    def send_kbd(self, data: bytes):
        if not data:
            return
        pkt = struct.pack(HDR_FMT, MAGIC, T_KBD_HID, len(data), 0, 0, 0) + data[:32]
        with self.lock:
            try:
                self.sock.sendto(pkt, self.last_peer)
            except OSError:
                pass

    def send_mouse(self, data: bytes):
        if not data:
            return
        pkt = struct.pack(HDR_FMT, MAGIC, T_MSE_HID, len(data), 0, 0, 0) + data[:32]
        with self.lock:
            try:
                self.sock.sendto(pkt, self.last_peer)
            except OSError:
                pass

    def send_hotkey(self, keys, hold_s=0.05):
        seqs = [DOM_CODE_TO_PS2_SET2[k] for k in keys if k in DOM_CODE_TO_PS2_SET2]
        if not seqs:
            return
        for s in seqs:
            self.send_kbd(ps2_make(s))
            time.sleep(0.02)
        time.sleep(hold_s)
        for s in reversed(seqs):
            self.send_kbd(ps2_break(s))
            time.sleep(0.02)

    def type_text(self, text: str, delay_s=0.035):
        shift_seq = DOM_CODE_TO_PS2_SET2["ShiftLeft"]
        for ch in text:
            m = ASCII_TO_DOM.get(ch)
            if not m:
                continue
            code, shift = m
            seq = DOM_CODE_TO_PS2_SET2[code]
            if shift:
                self.send_kbd(ps2_make(shift_seq))
                time.sleep(0.015)
            self.send_kbd(ps2_make(seq))
            time.sleep(delay_s)
            self.send_kbd(ps2_break(seq))
            if shift:
                time.sleep(0.015)
                self.send_kbd(ps2_break(shift_seq))
            time.sleep(delay_s)

    def move_mouse_screen(self, dx: int, dy: int, buttons: int = 0, reset_corner: bool = False):
        """Move mouse using screen coords (dx>0 right, dy>0 down). Optional reset to top-left (0,0)."""
        if reset_corner:
            for _ in range(24):
                self.send_mouse(ps2_mouse_packet(-60, 60, 0))
                time.sleep(0.008)
            time.sleep(0.03)
        rem_x, rem_y = int(dx), int(dy)
        while rem_x != 0 or rem_y != 0:
            sx = max(-40, min(40, rem_x))
            sy = max(-40, min(40, rem_y))
            # PS/2 Y is positive-up, screen Y is positive-down
            self.send_mouse(ps2_mouse_packet(sx, -sy, buttons))
            rem_x -= sx
            rem_y -= sy
            time.sleep(0.012)

    def click_mouse(self, btn: int = 1, double: bool = False):
        for i in range(2 if double else 1):
            self.send_mouse(ps2_mouse_packet(0, 0, btn))
            time.sleep(0.04)
            self.send_mouse(ps2_mouse_packet(0, 0, 0))
            if double and i == 0:
                time.sleep(0.08)

    def _request_fb_pass(self, y_start: int, y_end: int, timeout: float):
        with self.fb_state_lock:
            self.fb_seq = (self.fb_seq % 65535) + 1
            seq = self.fb_seq
            self.fb_active_seq = seq
            self.fb_done_ev.clear()
        lba = ((y_end & 0x7FF) << 12) | (y_start & 0x7FF)
        pkt = struct.pack(HDR_FMT, MAGIC, T_FB_SNAP_REQ, 0, seq, lba, 0)
        try:
            with self.lock:
                self.sock.sendto(pkt, self.last_peer)
        except OSError:                                  # (direct cable: no address while the board is being configured)
            timeout = 0.2
        ok = self.fb_done_ev.wait(timeout)
        with self.fb_state_lock:
            self.fb_active_seq = None
        return ok

    def grab_audio(self, timeout: float = 0.5):
        """Fast 2-line capture solely to sample per-frame 48 kHz audio peak & nonzero count."""
        with self.fb_lock:
            with self.fb_state_lock:
                self.fb_lines.clear()
            ok = self._request_fb_pass(0, 1, timeout)
            with self.fb_state_lock:
                meta = dict(self.fb_meta)
            meta["ok"] = ok
            pk = meta["aud_peak"]
            meta["aud_dbfs"] = round(20.0 * math.log10(pk / 32768.0), 1) if pk > 0 else -96.0
            return meta

    def grab_frame(self, timeout: float = 0.6, retries: int = 3):
        """Capture a lossless live native RGB565 frame from FPGA -> RGB888 + PNG + audio stats."""
        t0 = time.monotonic()
        with self.fb_lock:
            with self.fb_state_lock:
                self.fb_lines.clear()
                self.fb_meta = {"w": 0, "h": 0, "aud_peak": 0, "aud_nz": 0, "missing_lines": 0, "elapsed_ms": 0.0}
            ok = self._request_fb_pass(0, 0, timeout)
            with self.fb_state_lock:
                w = self.fb_meta["w"]
                h = self.fb_meta["h"]
                if not ok or w == 0 or h == 0:
                    return None
                n_chunks = 2 if w > 512 else 1
                missing = [y for y in range(h) if any((y, c) not in self.fb_lines for c in range(n_chunks))]
            for _ in range(retries):
                if not missing:
                    break
                ys = min(missing)
                ye = max(1, max(missing))
                self._request_fb_pass(ys, ye, timeout)
                with self.fb_state_lock:
                    missing = [y for y in range(h) if any((y, c) not in self.fb_lines for c in range(n_chunks))]
            with self.fb_state_lock:
                lines_copy = dict(self.fb_lines)
                meta = dict(self.fb_meta)

        lut = _get_rgb565_lut()
        rgb = bytearray(w * h * 3)
        n_chunks = 2 if w > 512 else 1
        for y in range(h):
            row_off = y * w * 3
            for c in range(n_chunks):
                raw = lines_copy.get((y, c))
                if not raw:
                    continue
                x0 = c * 512
                cpx = min(len(raw) // 2, w - x0)
                vals = struct.unpack_from(f"<{cpx}H", raw, 0)
                rgb[row_off + x0 * 3:row_off + (x0 + cpx) * 3] = b"".join(lut[v] for v in vals)
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        png = encode_png_rgb(w, h, bytes(rgb))
        meta["missing_lines"] = len(missing)
        meta["elapsed_ms"] = round(elapsed_ms, 1)
        pk = meta["aud_peak"]
        meta["aud_dbfs"] = round(20.0 * math.log10(pk / 32768.0), 1) if pk > 0 else -96.0
        return {"png": png, "rgb24": bytes(rgb), **meta}

    @staticmethod
    def _prefer_this_thread():
        """macOS: the guest's disk waits for this thread. With the machine full of batch jobs it came late so often that Windows gave up
        ("Disk Write Error", a blue screen); the quality-of-service class of interactive threads runs before them."""
        if sys.platform == "darwin":
            try:
                import ctypes
                ctypes.CDLL(None).pthread_set_qos_class_self_np(0x21, 0)      # QOS_CLASS_USER_INTERACTIVE
            except (OSError, AttributeError):
                pass

    def serve_loop(self):
        self._prefer_this_thread()
        t_run = time.monotonic()
        print(f"[UDP] Listening on {self.sock.getsockname()} -> FPGA {self.fpga_addr}")
        last_info = 0.0
        last_stat = time.monotonic()
        prev_rd_b = 0
        prev_wr_b = 0
        linked_logged = False

        while self.running:
            now = time.monotonic()
            if now - t_run > 0.5:                    # (select waits 50 ms at most)
                print(f"[LATE] {time.strftime('%H:%M:%S')} the server did not run for {now - t_run:.2f} s", file=sys.stderr, flush=True)
            t_run = now
            info_interval = 0.25 if not linked_logged else 5.0
            if now - last_info >= info_interval:
                self.send_info()
                last_info = now
            if now - last_stat >= 5.0:
                dt = now - last_stat
                dr = (self.disk.rd_bytes - prev_rd_b) / (1024 * 1024 * dt)
                dw = (self.disk.wr_bytes - prev_wr_b) / (1024 * 1024 * dt)
                if dr > 0.001 or dw > 0.001:
                    print(f"[STAT] RD={self.disk.rd_reqs}x4K ({dr:.2f} MB/s) "
                          f"WR={self.disk.wr_reqs}x512B ({dw:.2f} MB/s) dirty={len(self.disk.dirty)}",
                          file=sys.stderr)
                prev_rd_b = self.disk.rd_bytes
                prev_wr_b = self.disk.wr_bytes
                last_stat = now

            try:
                rlist, _, _ = select.select([self.sock], [], [], 0.05)
            except (OSError, ValueError):
                break
            if not rlist:
                continue
            while True:
                try:
                    data, addr = self.sock.recvfrom(2048)
                except BlockingIOError:
                    break
                if len(data) < HDR_SZ:
                    continue
                magic, ptype, sub, seq, lba, flags = struct.unpack_from(HDR_FMT, data, 0)
                if magic != MAGIC:
                    continue
                if addr[0] != self.sock.getsockname()[0]:   # (a local tool may read the disk through this port too)
                    self.last_peer = addr
                if not linked_logged:
                    linked_logged = True
                    print(f"[UDP] Linked with FPGA at {addr}! Streaming disk I/O...", file=sys.stderr)

                if self.trace and ptype in (T_RD_REQ, T_WR_REQ):
                    self.trace.write(struct.pack("<dBI", time.monotonic() - self.t_start, 1 if ptype == T_RD_REQ else 2, lba))
                if ptype == T_RD_REQ:
                    blk4k = self.disk.read_8sectors(lba & ~7)
                    with self.lock:
                        for chunk in range(4):
                            hdr = struct.pack(HDR_FMT, MAGIC, T_RD_DATA, chunk, seq, lba, 0)
                            self.sock.sendto(hdr + blk4k[chunk * 1024:(chunk + 1) * 1024], addr)
                elif ptype == T_WR_REQ and len(data) >= HDR_SZ + 512:
                    self.disk.write_sector(lba, data[HDR_SZ:HDR_SZ + 512])
                    ack = struct.pack(HDR_FMT, MAGIC, T_WR_ACK, 0, seq, lba, 0)
                    with self.lock:
                        self.sock.sendto(ack, addr)
                elif ptype == T_CONSOLE:
                    text = data[HDR_SZ:HDR_SZ + sub].decode("latin1", errors="replace")
                    sys.stdout.write(text)
                    sys.stdout.flush()
                elif ptype == T_FB_LINE and len(data) >= HDR_SZ:
                    _, _, chunk, fseq, y, w, h, cpx = struct.unpack_from(FB_HDR_FMT, data, 0)
                    need_bytes = cpx * 2
                    if len(data) >= HDR_SZ + need_bytes:
                        with self.fb_state_lock:
                            if self.fb_active_seq is not None and fseq == self.fb_active_seq:
                                self.fb_lines[(y, chunk)] = data[HDR_SZ:HDR_SZ + need_bytes]
                                if w > 0:
                                    self.fb_meta["w"] = w
                                if h > 0 and self.fb_meta["h"] == 0:
                                    self.fb_meta["h"] = h
                elif ptype == T_FB_DONE and len(data) >= HDR_SZ:
                    _, _, _, fseq, aud_pk, aud_nz, h, w = struct.unpack_from(FB_HDR_FMT, data, 0)
                    with self.fb_state_lock:
                        if self.fb_active_seq is not None and fseq == self.fb_active_seq:
                            if w > 0:
                                self.fb_meta["w"] = w
                            if h > 0:
                                self.fb_meta["h"] = h
                            self.fb_meta["aud_peak"] = aud_pk
                            self.fb_meta["aud_nz"] = aud_nz
                            self.fb_done_ev.set()

    def close(self):
        self.running = False
        try:
            self.sock.close()
        except OSError:
            pass


HID_WEB_HTML = """<!doctype html>
<html><head><meta charset="utf-8"><title>KU5P-X86 Gigabit HID &amp; Live Video Console</title>
<style>
body{background:#0f172a;color:#e2e8f0;font-family:ui-monospace,monospace;margin:16px;display:flex;flex-direction:column;align-items:center}
#pad{width:640px;height:140px;border:2px solid #38bdf8;border-radius:12px;background:#1e293b;display:flex;flex-direction:column;align-items:center;justify-content:center;cursor:crosshair;user-select:none}
#pad.locked{border-color:#4ade80;background:#0f2920}
#fb{margin-top:12px;border:1px solid #334155;max-width:95vw;background:#000;image-rendering:pixelated}
.row{margin-top:10px;display:flex;gap:10px;align-items:center}
button{background:#1e293b;color:#38bdf8;border:1px solid #38bdf8;border-radius:6px;padding:6px 12px;cursor:pointer;font-family:inherit}
h2{margin:0 0 10px;color:#38bdf8}
#stat{margin-top:8px;color:#94a3b8;font-size:13px}
</style></head><body>
<h2>KU5P-X86 Gigabit UDP Keyboard, Mouse &amp; Live Framebuffer</h2>
<div id="pad"><div id="msg">Click here to lock Mouse + Keyboard (ESC to release)</div><div id="stat">Waiting for stats...</div></div>
<div class="row"><button id="snap">Capture Frame</button><label><input type="checkbox" id="auto"> Live Auto-Refresh (2 fps)</label></div>
<img id="fb" alt="Live S3 Framebuffer">
<script>
const pad=document.getElementById('pad'), msg=document.getElementById('msg'), stat=document.getElementById('stat');
const fb=document.getElementById('fb'), autoCb=document.getElementById('auto');
let btns=0, dx=0, dy=0, timer=null;
function send(obj){fetch('/hid',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(obj)}).catch(()=>{});}
function flushMouse(){timer=null;if(dx||dy){send({t:'m',dx,dy,b:btns});dx=0;dy=0;}}
function refreshFb(){fb.src='/screenshot.png?t='+Date.now();}
document.getElementById('snap').addEventListener('click',refreshFb);
setInterval(()=>{if(autoCb.checked)refreshFb();},500);
pad.addEventListener('click',()=>{if(document.pointerLockElement!==pad)pad.requestPointerLock();});
document.addEventListener('pointerlockchange',()=>{
  const locked=document.pointerLockElement===pad;
  pad.classList.toggle('locked',locked);
  msg.textContent=locked?'CAPTURED — Move/Click/Type for Win98 (ESC releases)':'Click here to lock Mouse + Keyboard';
});
document.addEventListener('mousemove',e=>{
  if(document.pointerLockElement!==pad)return;
  dx+=e.movementX; dy-=e.movementY;
  if(!timer)timer=setTimeout(flushMouse,8);
});
document.addEventListener('mousedown',e=>{
  if(document.pointerLockElement!==pad)return;
  e.preventDefault();
  if(e.button===0)btns|=1; else if(e.button===2)btns|=2; else if(e.button===1)btns|=4;
  send({t:'m',dx:0,dy:0,b:btns});
});
document.addEventListener('mouseup',e=>{
  if(document.pointerLockElement!==pad)return;
  e.preventDefault();
  if(e.button===0)btns&=~1; else if(e.button===2)btns&=~2; else if(e.button===1)btns&=~4;
  send({t:'m',dx:0,dy:0,b:btns});
});
document.addEventListener('contextmenu',e=>{if(document.pointerLockElement===pad)e.preventDefault();});
document.addEventListener('keydown',e=>{
  if(document.pointerLockElement!==pad)return;
  e.preventDefault();
  if(!e.repeat)send({t:'k',d:1,c:e.code});
});
document.addEventListener('keyup',e=>{
  if(document.pointerLockElement!==pad)return;
  e.preventDefault();
  send({t:'k',d:0,c:e.code});
});
setInterval(async()=>{try{const r=await fetch('/stat');const s=await r.json();stat.textContent=`Disk RD: ${s.rd}x4K  WR: ${s.wr}x512B  Dirty: ${s.dirty}  FB: ${s.fb_w}x${s.fb_h}  AudPk: ${s.aud_peak} (nz=${s.aud_nz})`;}catch(e){}},500);
</script></body></html>
"""


def run_hid_web(server: Ku5UdpServer, web_port: int = 8651, open_browser: bool = True):
    """Zero-dependency browser Pointer-Lock HID + Live Framebuffer HTTP server."""
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def _send_json(self, code, obj):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path == "/stat":
                with server.fb_state_lock:
                    meta = dict(server.fb_meta)
                self._send_json(200, {
                    "rd": server.disk.rd_reqs,
                    "wr": server.disk.wr_reqs,
                    "dirty": len(server.disk.dirty),
                    "fb_w": meta["w"],
                    "fb_h": meta["h"],
                    "aud_peak": meta["aud_peak"],
                    "aud_nz": meta["aud_nz"],
                })
            elif parsed.path == "/screenshot.png":
                fr = server.grab_frame()
                if fr is None:
                    self._send_json(504, {"error": "No framebuffer response from FPGA (timeout or blank mode)"})
                    return
                png = fr["png"]
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Content-Length", str(len(png)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-FB-Width", str(fr["w"]))
                self.send_header("X-FB-Height", str(fr["h"]))
                self.send_header("X-FB-Missing", str(fr["missing_lines"]))
                self.send_header("X-Audio-Peak", str(fr["aud_peak"]))
                self.send_header("X-Audio-NZ", str(fr["aud_nz"]))
                self.send_header("X-Audio-dBFS", str(fr["aud_dbfs"]))
                self.send_header("X-Elapsed-Ms", str(fr["elapsed_ms"]))
                self.end_headers()
                self.wfile.write(png)
            elif parsed.path == "/audio":
                self._send_json(200, server.grab_audio())
            else:
                body = HID_WEB_HTML.encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        def do_POST(self):
            parsed = urllib.parse.urlsplit(self.path)
            ln = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(ln)
            try:
                ev = json.loads(raw.decode()) if raw else {}
            except ValueError:
                self._send_json(400, {"error": "invalid json"})
                return
            if parsed.path == "/type":
                server.type_text(str(ev.get("text", "")), delay_s=float(ev.get("delay", 0.035)))
                self._send_json(200, {"ok": True})
            elif parsed.path == "/hotkey":
                server.send_hotkey(ev.get("keys", []), hold_s=float(ev.get("hold", 0.05)))
                self._send_json(200, {"ok": True})
            elif parsed.path == "/mouse":
                server.move_mouse_screen(
                    int(ev.get("dx", 0)), int(ev.get("dy", 0)),
                    buttons=int(ev.get("btn", 0)),
                    reset_corner=bool(ev.get("reset_corner", False)),
                )
                if ev.get("double_click"):
                    server.click_mouse(btn=1, double=True)
                elif ev.get("right_click"):
                    server.click_mouse(btn=2, double=False)
                elif ev.get("click"):
                    server.click_mouse(btn=int(ev.get("click_btn", 1)), double=False)
                self._send_json(200, {"ok": True})
            else:
                if ev.get("t") == "k":
                    seq = DOM_CODE_TO_PS2_SET2.get(ev.get("c", ""))
                    if seq:
                        server.send_kbd(ps2_make(seq) if ev.get("d") else ps2_break(seq))
                elif ev.get("t") == "m":
                    server.send_mouse(ps2_mouse_packet(ev.get("dx", 0), ev.get("dy", 0), ev.get("b", 0)))
                self.send_response(204)
                self.end_headers()

    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", web_port), Handler)
    url = f"http://127.0.0.1:{web_port}/"
    print(f"[HID] Web Pointer-Lock HID bridge listening on {url} (Ctrl+C to stop)")
    if open_browser:
        try:
            webbrowser.open(url)
        except Exception:
            pass
    try:
        while server.running:
            httpd.handle_request()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()


def run_hid_gui(server: Ku5UdpServer, web_port: int = 8651):
    try:
        import pygame
    except ImportError:
        print("[HID] pygame not installed — automatically falling back to zero-dep Web Pointer-Lock HID!")
        run_hid_web(server, web_port=web_port)
        return

    pygame.init()
    screen = pygame.display.set_mode((480, 200))
    pygame.display.set_caption("KU5P-X86 Gigabit HID Input (Click to Grab, Ctrl+Alt+G to Release)")
    font = pygame.font.SysFont("monospace", 16)
    grabbed = False
    buttons = 0
    clock = pygame.time.Clock()

    while server.running:
        for ev in pygame.event.get():
            if ev.type == pygame.QUIT:
                server.running = False
            elif ev.type == pygame.KEYDOWN:
                mods = pygame.key.get_mods()
                if ev.key == pygame.K_g and (mods & pygame.KMOD_CTRL) and (mods & pygame.KMOD_ALT):
                    grabbed = False
                    pygame.event.set_grab(False)
                    pygame.mouse.set_visible(True)
                    continue
                name = pygame.key.name(ev.key)
                seq = PYGAME_TO_PS2_SET2.get(name)
                if seq:
                    server.send_kbd(ps2_make(seq))
            elif ev.type == pygame.KEYUP:
                name = pygame.key.name(ev.key)
                seq = PYGAME_TO_PS2_SET2.get(name)
                if seq:
                    server.send_kbd(ps2_break(seq))
            elif ev.type == pygame.MOUSEBUTTONDOWN:
                if not grabbed:
                    grabbed = True
                    pygame.event.set_grab(True)
                    pygame.mouse.set_visible(False)
                else:
                    if ev.button == 1: buttons |= 1
                    elif ev.button == 3: buttons |= 2
                    elif ev.button == 2: buttons |= 4
                    server.send_mouse(ps2_mouse_packet(0, 0, buttons))
            elif ev.type == pygame.MOUSEBUTTONUP and grabbed:
                if ev.button == 1: buttons &= ~1
                elif ev.button == 3: buttons &= ~2
                elif ev.button == 2: buttons &= ~4
                server.send_mouse(ps2_mouse_packet(0, 0, buttons))
            elif ev.type == pygame.MOUSEMOTION and grabbed:
                dx, dy = ev.rel
                if dx != 0 or dy != 0:
                    server.send_mouse(ps2_mouse_packet(dx, -dy, buttons))

        screen.fill((20, 28, 38))
        msg1 = "GRABBED (Ctrl+Alt+G release)" if grabbed else "Click window to capture KBD + Mouse"
        msg2 = f"Disk RD: {server.disk.rd_reqs}x4K   WR: {server.disk.wr_reqs}x512B"
        screen.blit(font.render(msg1, True, (220, 240, 255)), (20, 60))
        screen.blit(font.render(msg2, True, (140, 220, 160)), (20, 110))
        pygame.display.flip()
        clock.tick(120)

    pygame.quit()


def main():
    ap = argparse.ArgumentParser(description="KU5P-X86 Gigabit UDP Disk + HID Server")
    ap.add_argument("--disk", required=True, help="Path to read-only raw Win98 disk image")
    ap.add_argument("--cow", default=None, help="Optional COW overlay file to save/restore writes")
    ap.add_argument("--bind", default="0.0.0.0", help="Bind IP (default 0.0.0.0)")
    ap.add_argument("--fpga-ip", default="10.10.23.246", help="FPGA static IP (default 10.10.23.246)")
    ap.add_argument("--port", type=int, default=8650, help="UDP port (default 8650)")
    ap.add_argument("--hid-gui", action="store_true", help="Capture Mac KBD+Mouse (Pygame, auto-falls back to Web Pointer-Lock)")
    ap.add_argument("--hid-web", action="store_true", help="Zero-dependency browser Pointer-Lock KBD+Mouse bridge")
    ap.add_argument("--no-browser", action="store_true", help="Do not auto-open browser tab for --hid-web")
    ap.add_argument("--web-port", type=int, default=8651, help="HTTP port for --hid-web (default 8651)")
    ap.add_argument("--trace", default=None, help="write every disk request to this file (time, read or write, sector)")
    ap.add_argument("--logo-off", action="store_true", help="In-memory COW patch C:\\MSDOS.SYS with Logo=0 & BootDelay=0")
    ap.add_argument("--win98-log", action="store_true", help="In-memory COW patch for Logged boot + live BOOTLOG.TXT print")
    ap.add_argument("--win98-safe", action="store_true", help="In-memory COW patch for Safe Mode (BootMenuDefault=3) + Logo=0")
    args = ap.parse_args()

    disk = CowDiskImage(args.disk, args.cow)
    if args.win98_safe:
        disk.trace_bootlog = True
        disk.patch_win98_msdos(menu_default=3)
    elif args.win98_log:
        disk.trace_bootlog = True
        disk.patch_win98_msdos(logged=True)
    elif args.logo_off:
        disk.patch_win98_msdos(logged=False)
    srv = Ku5UdpServer(disk, args.bind, args.fpga_ip, args.port)
    if args.trace:
        srv.trace = open(args.trace, "wb", buffering=1 << 16)
        srv.trace.write(struct.pack("<dBI", srv.t_start, 0, 0))     # (first record: the start on the machine's monotonic clock)
    import signal
    def _term(*_a):              # kill / kill -INT of a background server: leave through the finally block below
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, _term)
    signal.signal(signal.SIGINT, _term)
    try:
        if args.hid_web or args.hid_gui:
            t = threading.Thread(target=srv.serve_loop, daemon=True)
            t.start()
            if args.hid_web:
                run_hid_web(srv, web_port=args.web_port, open_browser=not args.no_browser)
            else:
                run_hid_gui(srv, web_port=args.web_port)
            srv.running = False
            t.join(timeout=1.0)
        else:
            srv.serve_loop()
    except KeyboardInterrupt:
        srv.running = False
    finally:
        srv.close()
        if srv.trace:
            srv.trace.close()
        disk.save_cow()
        disk.close()


if __name__ == "__main__":
    main()
