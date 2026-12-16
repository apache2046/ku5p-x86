#!/usr/bin/env python3
"""
test_udp_server.py — Unit & Loopback Integration Tests for tools/ku5_udp_server.py

Verifies:
  [U1] CowDiskImage strict RO backing invariant + dirty overlay + COW save/reload
  [U2] Loopback UDP RD_REQ (4x1024B chunked RD_DATA) + WR_REQ/WR_ACK + INFO
  [U3] KBD_HID / MSE_HID PS/2 Set-2 Make/Break & 3-byte mouse packet encoding
"""
import hashlib
import os
import socket
import struct
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import ku5_udp_server as srv_mod


def test_cow_disk():
    with tempfile.TemporaryDirectory() as td:
        img = os.path.join(td, "disk.raw")
        cow = os.path.join(td, "overlay.cow")
        raw = bytes([(i * 37 + (i >> 9)) & 0xFF for i in range(64 * 512)])
        with open(img, "wb") as f:
            f.write(raw)
        orig_sha = hashlib.sha256(raw).hexdigest()

        d = srv_mod.CowDiskImage(img, cow)
        assert d.total_sectors == 64
        blk0 = d.read_8sectors(0)
        assert blk0 == raw[:4096], "Initial 8-sector read mismatch"

        pat = bytes([0xA5 ^ (i & 0xFF) for i in range(512)])
        d.write_sector(3, pat)
        blk0_after = d.read_8sectors(0)
        assert blk0_after[3 * 512:4 * 512] == pat
        assert blk0_after[:3 * 512] == raw[:3 * 512]
        assert blk0_after[4 * 512:] == raw[4 * 512:4096]
        d.save_cow()
        d.close()

        # Backing file MUST be bit-for-bit untouched
        with open(img, "rb") as f:
            assert hashlib.sha256(f.read()).hexdigest() == orig_sha, "Backing disk mutated!"

        # Reload COW overlay
        d2 = srv_mod.CowDiskImage(img, cow)
        assert d2.read_8sectors(0)[3 * 512:4 * 512] == pat
        d2.close()
    print("  [PASS] [U1] CowDiskImage RO invariant + COW save/reload")


def test_udp_loopback():
    with tempfile.TemporaryDirectory() as td:
        img = os.path.join(td, "disk.raw")
        raw = bytes([(i * 13 + 7) & 0xFF for i in range(32 * 512)])
        with open(img, "wb") as f:
            f.write(raw)

        # Pick ephemeral UDP port for both server and simulated FPGA client
        cli = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        cli.bind(("127.0.0.1", 0))
        cli.settimeout(2.0)
        cli_port = cli.getsockname()[1]

        disk = srv_mod.CowDiskImage(img)
        srv = srv_mod.Ku5UdpServer(disk, "127.0.0.1", "127.0.0.1", 0)
        srv.fpga_addr = ("127.0.0.1", cli_port)
        srv.last_peer = ("127.0.0.1", cli_port)
        srv_port = srv.sock.getsockname()[1]

        th = threading.Thread(target=srv.serve_loop, daemon=True)
        th.start()
        try:
            # 1. Expect initial T_INFO announcing 32 sectors
            pkt, _ = cli.recvfrom(2048)
            magic, ptype, sub, seq, lba, flags = struct.unpack_from(srv_mod.HDR_FMT, pkt, 0)
            assert magic == srv_mod.MAGIC and ptype == srv_mod.T_INFO and lba == 32

            # 2. Send RD_REQ for LBA 8 (aligned 8-sector block) -> expect 4x 1024B RD_DATA
            req = struct.pack(srv_mod.HDR_FMT, srv_mod.MAGIC, srv_mod.T_RD_REQ, 0, 42, 8, 0)
            cli.sendto(req, ("127.0.0.1", srv_port))
            chunks = {}
            while len(chunks) < 4:
                pkt, _ = cli.recvfrom(2048)
                magic, ptype, sub, seq, lba, flags = struct.unpack_from(srv_mod.HDR_FMT, pkt, 0)
                if ptype == srv_mod.T_RD_DATA:
                    assert seq == 42 and lba == 8 and len(pkt) == srv_mod.HDR_SZ + 1024
                    chunks[sub] = pkt[srv_mod.HDR_SZ:]
            got = b"".join(chunks[i] for i in range(4))
            assert got == raw[8 * 512:16 * 512], "UDP RD_DATA payload mismatch"

            # 3. Send WR_REQ for LBA 10 -> expect WR_ACK, then read back LBA 8 block
            wpat = bytes([0x5A ^ (i & 0xFF) for i in range(512)])
            wreq = struct.pack(srv_mod.HDR_FMT, srv_mod.MAGIC, srv_mod.T_WR_REQ, 0, 77, 10, 0) + wpat
            cli.sendto(wreq, ("127.0.0.1", srv_port))
            while True:
                pkt, _ = cli.recvfrom(2048)
                magic, ptype, sub, seq, lba, flags = struct.unpack_from(srv_mod.HDR_FMT, pkt, 0)
                if ptype == srv_mod.T_WR_ACK:
                    assert seq == 77 and lba == 10
                    break

            req2 = struct.pack(srv_mod.HDR_FMT, srv_mod.MAGIC, srv_mod.T_RD_REQ, 0, 78, 8, 0)
            cli.sendto(req2, ("127.0.0.1", srv_port))
            chunks = {}
            while len(chunks) < 4:
                pkt, _ = cli.recvfrom(2048)
                magic, ptype, sub, seq, lba, flags = struct.unpack_from(srv_mod.HDR_FMT, pkt, 0)
                if ptype == srv_mod.T_RD_DATA and seq == 78:
                    chunks[sub] = pkt[srv_mod.HDR_SZ:]
            got2 = b"".join(chunks[i] for i in range(4))
            assert got2[2 * 512:3 * 512] == wpat, "COW written sector not reflected in UDP readback"

            # 4. HID packets from host -> FPGA
            srv.send_kbd(srv_mod.ps2_make(srv_mod.DOM_CODE_TO_PS2_SET2["ArrowUp"]))
            while True:
                pkt, _ = cli.recvfrom(2048)
                magic, ptype, sub, seq, lba, flags = struct.unpack_from(srv_mod.HDR_FMT, pkt, 0)
                if ptype == srv_mod.T_KBD_HID:
                    assert sub == 2 and pkt[srv_mod.HDR_SZ:srv_mod.HDR_SZ + 2] == bytes((0xE0, 0x75))
                    break

            srv.send_mouse(srv_mod.ps2_mouse_packet(-15, 22, 0x03))
            while True:
                pkt, _ = cli.recvfrom(2048)
                magic, ptype, sub, seq, lba, flags = struct.unpack_from(srv_mod.HDR_FMT, pkt, 0)
                if ptype == srv_mod.T_MSE_HID:
                    assert sub == 3 and pkt[srv_mod.HDR_SZ:srv_mod.HDR_SZ + 3] == bytes((0x1B, (-15) & 0xFF, 22))
                    break
        finally:
            srv.close()
            th.join(timeout=1.0)
            disk.close()
            cli.close()
    print("  [PASS] [U2] Loopback UDP RD_REQ/RD_DATA(4x1KB)/WR_REQ/WR_ACK/INFO/HID")


def test_hid_encoding():
    # Standard key make/break
    assert srv_mod.ps2_make(srv_mod.DOM_CODE_TO_PS2_SET2["KeyA"]) == b"\x1c"
    assert srv_mod.ps2_break(srv_mod.DOM_CODE_TO_PS2_SET2["KeyA"]) == b"\xf0\x1c"
    # Extended key make/break
    assert srv_mod.ps2_make(srv_mod.DOM_CODE_TO_PS2_SET2["ArrowLeft"]) == b"\xe0\x6b"
    assert srv_mod.ps2_break(srv_mod.DOM_CODE_TO_PS2_SET2["ArrowLeft"]) == b"\xe0\xf0\x6b"
    # Mouse clamping + sign bits
    m = srv_mod.ps2_mouse_packet(-200, -5, 1)
    assert m == bytes((0x08 | 0x01 | 0x10 | 0x20, (-127) & 0xFF, (-5) & 0xFF))
    print("  [PASS] [U3] DOM/Pygame -> PS/2 Set-2 Make/Break & Mouse packet encoding")


if __name__ == "__main__":
    print("=== KU5P-X86 Host UDP Disk + HID Server Test Suite ===")
    test_cow_disk()
    test_udp_loopback()
    test_hid_encoding()
    print("ALL 3 HOST UDP SERVER TESTS PASSED!")
