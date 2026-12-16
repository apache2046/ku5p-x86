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

Mac Quick Setup (Direct Ethernet or Gigabit Switch to ATK-KU5 YT8531):
  sudo ifconfig <enX> 10.86.0.1 netmask 255.255.255.0 up
  python3 tools/ku5_udp_server.py --disk /path/to/win98-s3check.img [--hid-gui]
"""
import argparse
import http.server
import json
import os
import select
import socket
import struct
import sys
import threading
import time
import webbrowser

MAGIC = b"KU5P"
HDR_FMT = "<4sBBHII"
HDR_SZ = struct.calcsize(HDR_FMT)  # 16 bytes

T_RD_REQ = 0x01
T_RD_DATA = 0x02
T_WR_REQ = 0x03
T_WR_ACK = 0x04
T_INFO = 0x05
T_KBD_HID = 0x10
T_MSE_HID = 0x11
T_CONSOLE = 0x20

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

    def write_sector(self, lba, data512):
        assert len(data512) == 512
        self.wr_reqs += 1
        self.wr_bytes += 512
        if lba < self.total_sectors:
            self.dirty[lba] = bytes(data512)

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

    def serve_loop(self):
        print(f"[UDP] Listening on {self.sock.getsockname()} -> FPGA {self.fpga_addr}")
        last_info = 0.0
        last_stat = time.monotonic()
        prev_rd_b = 0
        prev_wr_b = 0

        while self.running:
            now = time.monotonic()
            if now - last_info >= 2.0:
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
                self.last_peer = addr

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

    def close(self):
        self.running = False
        try:
            self.sock.close()
        except OSError:
            pass


HID_WEB_HTML = """<!doctype html>
<html><head><meta charset="utf-8"><title>KU5P-X86 Gigabit HID Console</title>
<style>
body{background:#0f172a;color:#e2e8f0;font-family:ui-monospace,monospace;margin:0;display:flex;flex-direction:column;align-items:center;justify-content:center;height:100vh}
#pad{width:540px;height:260px;border:2px solid #38bdf8;border-radius:12px;background:#1e293b;display:flex;flex-direction:column;align-items:center;justify-content:center;cursor:crosshair;user-select:none}
#pad.locked{border-color:#4ade80;background:#0f2920}
h2{margin:0 0 12px;color:#38bdf8}
#stat{margin-top:16px;color:#94a3b8;font-size:14px}
</style></head><body>
<h2>KU5P-X86 Gigabit UDP Keyboard &amp; Mouse Bridge</h2>
<div id="pad"><div id="msg">Click here to lock Mouse + Keyboard (ESC to release)</div><div id="stat">Waiting for stats...</div></div>
<script>
const pad=document.getElementById('pad'), msg=document.getElementById('msg'), stat=document.getElementById('stat');
let btns=0, dx=0, dy=0, timer=null;
function send(obj){fetch('/hid',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(obj)}).catch(()=>{});}
function flushMouse(){timer=null;if(dx||dy){send({t:'m',dx,dy,b:btns});dx=0;dy=0;}}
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
setInterval(async()=>{try{const r=await fetch('/stat');const s=await r.json();stat.textContent=`Disk RD: ${s.rd}x4K  WR: ${s.wr}x512B  Dirty: ${s.dirty}`;}catch(e){}},500);
</script></body></html>
"""


def run_hid_web(server: Ku5UdpServer, web_port: int = 8651, open_browser: bool = True):
    """Zero-dependency browser Pointer-Lock HID server (works on macOS Python without pygame/tk)."""
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def do_GET(self):
            if self.path == "/stat":
                body = json.dumps({
                    "rd": server.disk.rd_reqs,
                    "wr": server.disk.wr_reqs,
                    "dirty": len(server.disk.dirty),
                }).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                body = HID_WEB_HTML.encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        def do_POST(self):
            ln = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(ln)
            try:
                ev = json.loads(raw.decode())
                if ev.get("t") == "k":
                    seq = DOM_CODE_TO_PS2_SET2.get(ev.get("c", ""))
                    if seq:
                        server.send_kbd(ps2_make(seq) if ev.get("d") else ps2_break(seq))
                elif ev.get("t") == "m":
                    server.send_mouse(ps2_mouse_packet(ev.get("dx", 0), ev.get("dy", 0), ev.get("b", 0)))
            except (ValueError, KeyError):
                pass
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
    ap.add_argument("--fpga-ip", default="10.86.0.2", help="FPGA static IP (default 10.86.0.2)")
    ap.add_argument("--port", type=int, default=8650, help="UDP port (default 8650)")
    ap.add_argument("--hid-gui", action="store_true", help="Capture Mac KBD+Mouse (Pygame, auto-falls back to Web Pointer-Lock)")
    ap.add_argument("--hid-web", action="store_true", help="Zero-dependency browser Pointer-Lock KBD+Mouse bridge")
    ap.add_argument("--web-port", type=int, default=8651, help="HTTP port for --hid-web (default 8651)")
    args = ap.parse_args()

    disk = CowDiskImage(args.disk, args.cow)
    srv = Ku5UdpServer(disk, args.bind, args.fpga_ip, args.port)
    try:
        if args.hid_web or args.hid_gui:
            t = threading.Thread(target=srv.serve_loop, daemon=True)
            t.start()
            if args.hid_web:
                run_hid_web(srv, web_port=args.web_port)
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
        disk.save_cow()
        disk.close()


if __name__ == "__main__":
    main()
