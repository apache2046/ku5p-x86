#!/usr/bin/env python3
"""
ku5_jtag_probe.py — Zero-Dependency macOS JTAG Telemetry & Control Probe for
                    ALIENTEK ATK-KU5 (XCKU5P + Digilent HS2 FT232H/FT2232H)

Uses Homebrew's libftdi1.dylib directly via ctypes (no pyftdi/openocd required!).
Supports:
  --idcode      : Read 32-bit XCKU5P JTAG IDCODE (expect 0x04a62093, non-destructive)
  --dump        : Read 256-bit live telemetry from BSCANE2 USER4 (IR=0x23, 6-bit)
  --watch SEC   : Continuously poll USER4 telemetry every 1s for SEC seconds
  --soft-reset  : Pulse JTAG soft-reset to u_pc_soc via USER4 command word
  --ctrl HEX    : Write raw 16-bit control flags via USER4 (magic 0xA55A_xxxx)
  --profile SEC : Where the running software spends its time (samples of the ROB head's address, ~3000 a second)
  --fps SEC     : Changes of the picture a second, IPC, MIPS, misses, flushes over SEC seconds, with a line every second
  --pmu SEC     : The performance counters over SEC seconds, without the lines in between
"Pictures a second" (avg_uniq_fps, 1s_uniq, "fps") are changes of the SOURCE picture: how often the signature of all dots that the graphics chip sends is another one than that of the picture before. It is
not what the game has counted (half drawn pictures count, two finished ones between two refreshes are one), nor what leaves the HDMI port. Bitstreams up to vd16 have a signature that can miss a change (what
moves up or down over a plain area, plain areas that change their colour): their number is a LOWER BOUND, "fps_least" in PMU_JSON; the next ones have a CRC, which misses one in 2^32. They also copy
all counters in one clock before the banks are read ("snapshot"); before, the banks were read one after the other while they counted: the probe says how far IPC can be off, and refuses more than 1 %.
An interlaced picture (1024x768 of the S3) has two vertical syncs and counts once; up to vd16 each of its fields counted, whether anything moved or not: such a number says nothing.
The last line of --fps and --pmu is for programs: PMU_JSON {...} (tools/lab/board/pmu.py reads it). "IPC" and "MIPS" there count RETIRED EVENTS: an instruction
pair that the CPU has joined (CMP + Jcc ...) and a group of four steps of a REP are one event. The simulator's cnt_retired_insns counts two and four for them:
the numbers of the board and of the simulator cannot be compared one to one.
"""
import argparse
import collections
import ctypes
import datetime
import json
import math
import os
import struct
import sys
import time

# XCKU5P (UltraScale+ Kintex, 6-bit IR) JTAG opcodes
IR_LEN = 6
IR_IDCODE = 0x09  # 6'b001001
IR_USER4  = 0x23  # 6'b100011 -> BSCANE2 #(.JTAG_CHAIN(4))
IR_BYPASS = 0x3F


class FtdiJtag:
    """Minimal FTDI MPSSE JTAG master for Digilent HS2 (VID=0x0403, PID=0x6014/0x6010)."""

    def __init__(self, freq_hz=6_000_000):
        lib_paths = [
            "/opt/homebrew/lib/libftdi1.dylib",
            "/usr/local/lib/libftdi1.dylib",
            "libftdi1.dylib",
        ]
        self.lib = None
        for p in lib_paths:
            if os.path.exists(p) or p == "libftdi1.dylib":
                try:
                    self.lib = ctypes.CDLL(p)
                    break
                except OSError:
                    pass
        if self.lib is None:
            raise RuntimeError("libftdi1.dylib not found")

        L = self.lib
        L.ftdi_new.restype = ctypes.c_void_p
        L.ftdi_free.argtypes = [ctypes.c_void_p]
        L.ftdi_set_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
        L.ftdi_usb_open.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
        L.ftdi_usb_close.argtypes = [ctypes.c_void_p]
        L.ftdi_usb_reset.argtypes = [ctypes.c_void_p]
        L.ftdi_tcioflush.argtypes = [ctypes.c_void_p]
        L.ftdi_set_latency_timer.argtypes = [ctypes.c_void_p, ctypes.c_ubyte]
        L.ftdi_set_bitmode.argtypes = [ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_ubyte]
        L.ftdi_write_data.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
        L.ftdi_read_data.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
        L.ftdi_get_error_string.argtypes = [ctypes.c_void_p]
        L.ftdi_get_error_string.restype = ctypes.c_char_p

        self.ctx = L.ftdi_new()
        if not self.ctx:
            raise RuntimeError("ftdi_new() failed")

        # Digilent HS2 = FT232H (0x0403:0x6014, iface A=1), HS3/SMT2 = FT2232H (0x0403:0x6010, iface A=1)
        opened = False
        self.pid = 0
        for pid in (0x6014, 0x6010):
            L.ftdi_set_interface(self.ctx, 1)  # INTERFACE_A
            if L.ftdi_usb_open(self.ctx, 0x0403, pid) == 0:
                opened = True
                self.pid = pid
                break
        if not opened:
            err = L.ftdi_get_error_string(self.ctx).decode("utf-8", "replace")
            L.ftdi_free(self.ctx)
            self.ctx = None
            raise RuntimeError(f"Cannot open Digilent HS2 FTDI JTAG: {err}")

        L.ftdi_usb_reset(self.ctx)
        L.ftdi_tcioflush(self.ctx)
        L.ftdi_set_latency_timer(self.ctx, 2)
        L.ftdi_set_bitmode(self.ctx, 0x00, 0x00)  # Reset
        L.ftdi_set_bitmode(self.ctx, 0x00, 0x02)  # BITMODE_MPSSE
        time.sleep(0.02)
        L.ftdi_tcioflush(self.ctx)

        # Configure MPSSE: disable div-by-5 (60 MHz base), no adaptive clk, no 3-phase
        div = max(0, int(round(30_000_000 / freq_hz)) - 1)
        # Digilent HS2 pinout (matches openFPGALoader cables.hpp):
        #   ADBUS0=TCK(out), ADBUS1=TDI(out), ADBUS2=TDO(in), ADBUS3=TMS(out)
        #   ADBUS4..7: Digilent HS2 OE_N/VREF buffer enable = 0xE8 dir, 0xE8 val (bit7=1, bit6=1, bit5=1, bit3=1)
        #   Specifically openFPGALoader digilent_hs2:
        #     low_val = 0xE8 (TMS=1, ADBUS5..7=1), low_dir = 0xEB (TCK/TDI/TMS/ADBUS5..7 out, TDO/ADBUS4 in)
        #     high_val = 0x00, high_dir = 0x60 (ACBUS5/6 out low)
        init_seq = bytes([
            0x8A,                          # Disable /5 divider (60 MHz)
            0x97,                          # Disable adaptive clocking
            0x8D,                          # Disable 3-phase clocking
            0x86, div & 0xFF, (div >> 8) & 0xFF,  # Set TCK divisor
            0x80, 0xE8, 0xEB,              # Set low byte (ADBUS): TMS=1, HS2 buffers enabled
            0x82, 0x00, 0x60,              # Set high byte (ACBUS)
            0x85,                          # Disable loopback
        ])
        self._write(init_seq)
        time.sleep(0.01)

    def close(self):
        if self.ctx:
            self.lib.ftdi_usb_close(self.ctx)
            self.lib.ftdi_free(self.ctx)
            self.ctx = None

    def _write(self, data: bytes):
        n = self.lib.ftdi_write_data(self.ctx, data, len(data))
        if n != len(data):
            raise RuntimeError(f"ftdi_write_data short write: {n}/{len(data)}")

    def _read_exact(self, n: int, timeout=1.0) -> bytes:
        out = bytearray()
        buf = ctypes.create_string_buffer(max(n, 64))
        t0 = time.monotonic()
        while len(out) < n:
            got = self.lib.ftdi_read_data(self.ctx, buf, n - len(out))
            if got > 0:
                out.extend(buf.raw[:got])
            elif time.monotonic() - t0 > timeout:
                raise TimeoutError(f"ftdi_read_data timeout ({len(out)}/{n} bytes)")
            else:
                time.sleep(0.001)
        return bytes(out)

    def tms_bits(self, bits: int, n: int, tdi: int = 0):
        """Clock n TMS bits (1..7, LSB first) with constant TDI bit7."""
        assert 1 <= n <= 7
        val = (bits & 0x7F) | (0x80 if tdi else 0x00)
        self._write(bytes([0x4B, n - 1, val]))

    def reset_to_idle(self):
        # 5x TMS=1 -> Test-Logic-Reset, then 1x TMS=0 -> Run-Test/Idle
        self.tms_bits(0b011111, 6)

    def _shift_bits(self, tdi_bits: int, nbits: int, exit_to_idle: bool = True) -> int:
        """Shift nbits LSB-first in Shift-IR or Shift-DR; returns captured TDO integer."""
        assert nbits >= 1
        # Shift first (nbits - 1) bits with TMS=0, then last 1 bit with TMS=1 (Exit1)
        body_bits = nbits - 1
        cmd = bytearray()
        expected_bytes = 0
        chunks = []  # list of (is_byte, bitlen)

        full_bytes = body_bits // 8
        rem_bits = body_bits % 8

        if full_bytes > 0:
            # 0x39 = Clock Data Bytes Out on -ve edge, In on +ve edge, LSB first
            cmd.extend([0x39, (full_bytes - 1) & 0xFF, ((full_bytes - 1) >> 8) & 0xFF])
            for i in range(full_bytes):
                cmd.append((tdi_bits >> (8 * i)) & 0xFF)
            expected_bytes += full_bytes
            chunks.append(("bytes", full_bytes))

        if rem_bits > 0:
            # 0x3B = Clock Data Bits Out on -ve edge, In on +ve edge, LSB first
            bval = (tdi_bits >> (8 * full_bytes)) & ((1 << rem_bits) - 1)
            cmd.extend([0x3B, rem_bits - 1, bval])
            expected_bytes += 1
            chunks.append(("bits", rem_bits))

        # Final bit with TMS=1 (-> Exit1-IR/DR): 0x6B = Clock TMS + Read TDO, LSB first
        last_tdi = (tdi_bits >> body_bits) & 1
        cmd.extend([0x6B, 0x00, 0x01 | (0x80 if last_tdi else 0x00)])
        expected_bytes += 1
        chunks.append(("last", 1))

        if exit_to_idle:
            # Exit1 -> Update (TMS=1) -> Run-Test/Idle (TMS=0)
            cmd.extend([0x4B, 1, 0b01])

        cmd.append(0x87)  # Send Immediate
        self._write(bytes(cmd))
        raw = self._read_exact(expected_bytes)

        # Reassemble LSB-first TDO integer
        val = 0
        bit_pos = 0
        idx = 0
        for kind, cnt in chunks:
            if kind == "bytes":
                for i in range(cnt):
                    val |= raw[idx] << bit_pos
                    bit_pos += 8
                    idx += 1
            elif kind == "bits":
                # FTDI shifts bits into MSB of returned byte -> shift right by (8 - cnt)
                b = raw[idx] >> (8 - cnt)
                val |= b << bit_pos
                bit_pos += cnt
                idx += 1
            elif kind == "last":
                b = (raw[idx] >> 7) & 1
                val |= b << bit_pos
                bit_pos += 1
                idx += 1
        return val

    def shift_ir(self, ir_val: int, ir_len: int = IR_LEN):
        # From Run-Test/Idle: TMS = 1 (Sel-DR), 1 (Sel-IR), 0 (Cap-IR), 0 (Shift-IR)
        self.tms_bits(0b0011, 4)
        return self._shift_bits(ir_val, ir_len, exit_to_idle=True)

    def shift_dr(self, dr_val: int, dr_len: int):
        # From Run-Test/Idle: TMS = 1 (Sel-DR), 0 (Cap-DR), 0 (Shift-DR)
        self.tms_bits(0b001, 3)
        return self._shift_bits(dr_val, dr_len, exit_to_idle=True)

    def read_idcode(self) -> int:
        self.reset_to_idle()
        self.shift_ir(IR_IDCODE)
        return self.shift_dr(0, 32)

    def user4_xfer(self, cmd32: int = 0) -> list[int]:
        """Shift 256-bit USER4 telemetry register (command in LSB 32 bits)."""
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        raw256 = self.shift_dr(cmd32, 256)
        return [(raw256 >> (32 * i)) & 0xFFFFFFFF for i in range(8)]

    def read_xray_banks(self) -> tuple[list[int], list[int], list[int], list[int]]:
        """Read all 4 JTAG USER4 diagnostic banks (0..3) without pulsing Test-Logic-Reset."""
        def _dr256(cmd: int) -> list[int]:
            raw256 = self.shift_dr(cmd, 256)
            return [(raw256 >> (32 * i)) & 0xFFFFFFFF for i in range(8)]

        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        # Note: reset_to_idle() resets jtag_ctrl_q to 0 (Bank 0), so first DR capture IS Bank 0!
        b0 = _dr256(0xA55A0010)  # capture Bank 0, update jtag_ctrl_q = 0x0010 (Bank 1)
        b1 = _dr256(0xA55A0020)  # capture Bank 1, update jtag_ctrl_q = 0x0020 (Bank 2)
        b2 = _dr256(0xA55A0030)  # capture Bank 2, update jtag_ctrl_q = 0x0030 (Bank 3)
        b3 = _dr256(0xA55A0000)  # capture Bank 3, update jtag_ctrl_q = 0x0000 (Bank 0)
        return b0, b1, b2, b3

    def read_rtc_bank(self, trigger_i2c_read: bool = True) -> list[int]:
        """Trigger a fresh I2C read of onboard PCF8563 and read USER4 Bank 4 (0x55A4)."""
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        if trigger_i2c_read:
            self.shift_dr(0xA55C0000, 256)  # is_wr=0 -> trigger fresh PCF8563 I2C read
            time.sleep(0.015)
        self.shift_dr(0xA55A0040, 256)      # select Bank 4
        raw256 = self.shift_dr(0xA55A0000, 256)  # capture Bank 4, restore Bank 0
        return [(raw256 >> (32 * i)) & 0xFFFFFFFF for i in range(8)]

    def read_pmu_bank(self) -> list[int]:
        """Read USER4 Bank 5 hardware PMU counters (0x55A5)."""
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        self.shift_dr(0xA55A0050, 256)      # select Bank 5
        raw256 = self.shift_dr(0xA55A0000, 256)  # capture Bank 5, restore Bank 0
        return [(raw256 >> (32 * i)) & 0xFFFFFFFF for i in range(8)]

    def read_fps_pmu_snapshot(self) -> tuple[list[int], list[int], list[int], list[int]]:
        """Read Banks 0, 4, 5, 6 back-to-back. The test logic reset makes the circuit copy all counters in one clock, bit 7 of the control word means: the same copy for the next bank (sample_of() tells
        whether it is so). Bitstreams up to vd16 know neither, their banks are from four moments. self.when: seconds (before, after) that the capture of each bank lies between"""
        self.when = []

        def _dr256(cmd: int) -> list[int]:
            t = now()
            raw256 = self.shift_dr(cmd, 256)
            self.when.append((t, now()))
            return [(raw256 >> (32 * i)) & 0xFFFFFFFF for i in range(8)]

        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        b0 = _dr256(0xA55A00C0)  # capture Bank 0, select Bank 4
        b4 = _dr256(0xA55A00D0)  # capture Bank 4, select Bank 5
        b5 = _dr256(0xA55A00E0)  # capture Bank 5, select Bank 6
        b6 = _dr256(0xA55A0000)  # capture Bank 6, restore Bank 0
        return b0, b4, b5, b6

    def read_hdmi_bank(self) -> tuple[list[int], list[int]]:
        """Read Banks 4 (geometry) and 7 (0x55A7: CRC-32 of the last HDMI frame)."""
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        self.shift_dr(0xA55A0040, 256)
        r4 = self.shift_dr(0xA55A0070, 256)
        r7 = self.shift_dr(0xA55A0000, 256)
        return tuple([(r >> (32 * i)) & 0xFFFFFFFF for i in range(8)] for r in (r4, r7))

    def profile(self, seconds: float) -> list[tuple[int, int]]:
        """Samples of (address at the head of the ROB, state) from Bank 7, about 3000 a second."""
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        self.shift_dr(0xA55A0070, 256)
        out, t0 = [], time.time()
        while time.time() - t0 < seconds:
            r = self.shift_dr(0xA55A0070, 256)
            if (r >> 240) & 0xFFFF == 0x55A7:
                out.append(((r >> 32) & 0xFFFFFFFF, (r >> 64) & 0xFFFFFFFF))
        self.shift_dr(0xA55A0000, 256)
        return out

    def card(self, word: int | None = None) -> list[int] | None:
        """State of the card in the slot (Bank 7, soc/net/ku5_card.sv st), after a command word for it. None: this bitstream has no card."""
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        if word is not None:
            self.shift_dr(0xA55D0000 | (word << 32), 256)
            time.sleep(0.3)
        self.shift_dr(0xA55A0070, 256)
        r = self.shift_dr(0xA55A0000, 256)
        return [(r >> (96 + 32 * i)) & 0xFFFFFFFF for i in range(4)] if r >> 224 == 0x55A75344 else None

    def write_rtc(self, dt: datetime.datetime) -> list[int]:
        """Write datetime into onboard battery-backed PCF8563 + live u_rtc, then read back."""
        def _bcd(v: int) -> int:
            return ((v // 10) << 4) | (v % 10)
        # Python weekday(): Mon=0..Sun=6 -> PCF8563 weekday: Sun=0, Mon=1..Sat=6
        pcf_dow = (dt.weekday() + 1) % 7
        c_bit = 0x80 if dt.year < 2000 else 0x00
        sec_b = _bcd(dt.second)
        min_b = _bcd(dt.minute)
        hr_b  = _bcd(dt.hour)
        day_b = _bcd(dt.day)
        dow_b = pcf_dow & 0x07
        cmon_b = c_bit | _bcd(dt.month)
        yr_b  = _bcd(dt.year % 100)
        payload56 = (
            sec_b
            | (min_b << 8)
            | (hr_b << 16)
            | (day_b << 24)
            | (dow_b << 32)
            | (cmon_b << 40)
            | (yr_b << 48)
        )
        cmd256 = 0xA55C0000 | (payload56 << 32) | (1 << 88)
        self.reset_to_idle()
        self.shift_ir(IR_USER4)
        self.shift_dr(cmd256, 256)
        time.sleep(0.025)  # 100 kHz I2C write + automatic chained readback (~2.5 ms)
        return self.read_rtc_bank(trigger_i2c_read=False)


def decode_telemetry(w: list[int]):
    w0, w1, w2, w3, w4, w5, w6, w7 = w
    magic = (w7 >> 16) & 0xFFFF
    calib_done      = (w0 >> 31) & 1
    ui_rst          = (w0 >> 30) & 1
    soc_mmcm_locked = (w0 >> 29) & 1
    hdmi_locked     = (w0 >> 28) & 1
    key1            = (w0 >> 27) & 1
    key0            = (w0 >> 26) & 1
    sys_rst_n       = (w0 >> 25) & 1
    soc_rst         = (w0 >> 24) & 1
    eth_clk_alive   = (w0 >> 23) & 1
    eth_is_1000m    = (w0 >> 22) & 1
    net_link_seen   = (w0 >> 21) & 1
    net_disk_busy   = (w0 >> 20) & 1
    blk_rd_req      = (w0 >> 19) & 1
    blk_wr_req      = (w0 >> 18) & 1
    ram_req         = (w0 >> 17) & 1
    ram_ack         = (w0 >> 16) & 1
    cpu_halted      = (w0 >> 15) & 1
    io_pend         = (w0 >> 14) & 1
    mmio_pend       = (w0 >> 13) & 1
    pic_intr        = (w0 >> 12) & 1
    s3_seen_nz      = (w0 >> 11) & 1
    gmii_rst        = (w0 >> 10) & 1
    eth_rst_n       = (w0 >> 9)  & 1

    rob_cnt         = (w2 >> 25) & 0x7F
    cpl             = (w2 >> 23) & 0x3
    rob_head_op     = (w2 >> 16) & 0x7F
    f1_pc_lo        = w2 & 0xFFFF

    post_code       = (w3 >> 24) & 0xFF
    cs_base_hi      = (w3 & 0x00FFFFFF) << 8

    ram_req_cnt     = (w5 >> 16) & 0xFFFF
    ram_ack_cnt     = w5 & 0xFFFF

    blk_lba_lo      = (w6 >> 16) & 0xFFFF
    udp_rx_ok_cnt   = (w6 >> 8) & 0xFF
    udp_tx_cnt      = w6 & 0xFF

    vid_frame_cnt   = (w7 >> 8) & 0xFF
    io_port_lo      = w7 & 0xFF

    print(f"=== KU5P-X86 Live JTAG USER4 Telemetry (magic=0x{magic:04X} {'OK' if magic == 0x55AA else 'MISMATCH!'}) ===")
    print(f"  Clocks/Rst : calib={calib_done} ui_rst={ui_rst} soc_lock={soc_mmcm_locked} hdmi_lock={hdmi_locked} "
          f"sys_rst_n={sys_rst_n} key=[{key1},{key0}] soc_rst={soc_rst}")
    print(f"  CPU Core   : ret_insns={w4:,}  ret_PC=0x{w1:08X}  CS_BASE=0x{cs_base_hi:08X}  "
          f"F1_lo=0x{f1_pc_lo:04X}  ROB={rob_cnt} (op={rob_head_op}) CPL={cpl} HLT={cpu_halted} POST=0x{post_code:02X}")
    print(f"  Bus/DDR4   : ram_req={ram_req} ram_ack={ram_ack} req_cnt={ram_req_cnt} ack_cnt={ram_ack_cnt} "
          f"io_pend={io_pend}(p_lo=0x{io_port_lo:02X}) mmio_pend={mmio_pend} pic_intr={pic_intr}")
    print(f"  ETH/UDP/IDE: eth_rst_n={eth_rst_n} gmii_rst={gmii_rst} eth_clk={eth_clk_alive} "
          f"speed={'1000M' if eth_is_1000m else '100M'} link={net_link_seen} busy={net_disk_busy} "
          f"blk_rd={blk_rd_req} blk_wr={blk_wr_req} lba_lo={blk_lba_lo} udp_rx={udp_rx_ok_cnt} udp_tx={udp_tx_cnt}")
    print(f"  Video/S3   : s3_seen_nz={s3_seen_nz} vid_frames={vid_frame_cnt}")


EXC_NAMES = {
    0: "#DE", 1: "#DB", 2: "NMI", 3: "#BP", 4: "#OF", 5: "#BR", 6: "#UD", 7: "#NM",
    8: "#DF", 10: "#TS", 11: "#NP", 12: "#SS", 13: "#GP", 14: "#PF", 16: "#MF", 17: "#AC",
}


def _fmt_fault(info: int, eip: int, insns: int, cs_base: int | None = None) -> str:
    vec = (info >> 24) & 0x1F
    cpl = (info >> 22) & 0x3
    err = info & 0xFFFF
    name = EXC_NAMES.get(vec, f"EXC{vec}")
    cs_s = f" CS_BASE=0x{cs_base:08X}" if cs_base is not None else ""
    return f"{name}(vec={vec}) err=0x{err:04X} CPL={cpl}{cs_s} EIP=0x{eip:08X} @insns={insns:,}"


def decode_xray(b0: list[int], b1: list[int], b2: list[int], b3: list[int]):
    decode_telemetry(b0)
    m1 = (b1[7] >> 16) & 0xFFFF
    m2 = (b2[7] >> 16) & 0xFFFF
    m3 = (b3[7] >> 16) & 0xFFFF
    if (m1, m2, m3) != (0x55A1, 0x55A2, 0x55A3):
        print(f"  [X-Ray] Extended banks unavailable or legacy bitstream (magics=0x{m1:04X}/0x{m2:04X}/0x{m3:04X})")
        return

    cr0, cr3, eflags, eax, ebx, esp, cs_ss, b1_w7 = b1
    cs_sel = (cs_ss >> 16) & 0xFFFF
    ss_sel = cs_ss & 0xFFFF
    inta_cnt = b1_w7 & 0xFFFF
    pe = cr0 & 1
    pg = (cr0 >> 31) & 1
    vm = (eflags >> 17) & 1
    ifl = (eflags >> 9) & 1
    iopl = (eflags >> 12) & 3

    f0_info, f0_eip, f0_cs, f0_insns, pf_cr2, pf_eip, cnts, b2_w7 = b2
    fault_cnt = (cnts >> 16) & 0xFFFF
    pf_cnt = cnts & 0xFFFF
    pf_err = b2_w7 & 0xFFFF

    f1_info, f1_eip, f1_insns, inta_hist, live_cr2, edx, udp_h, b3_w7 = b3
    ecx_lo = (udp_h >> 24) & 0xFF
    udp_retry = (udp_h >> 16) & 0xFF
    udp_crc_err = (udp_h >> 8) & 0xFF
    udp_bad_seq = udp_h & 0xFF
    last_sys_eip_lo = b3_w7 & 0xFFFF
    irqs = [(inta_hist >> (8 * i)) & 0xFF for i in (3, 2, 1, 0)]

    print(f"  SysRegs    : CR0=0x{cr0:08X}(PE={pe},PG={pg}) CR2=0x{live_cr2:08X} CR3=0x{cr3:08X} "
          f"EFLAGS=0x{eflags:08X}(VM={vm},IF={ifl},IOPL={iopl}) CS=0x{cs_sel:04X} SS=0x{ss_sel:04X}")
    print(f"  GPRs       : EAX=0x{eax:08X} EBX=0x{ebx:08X} ECX_lo=0x{ecx_lo:02X} EDX=0x{edx:08X} ESP=0x{esp:08X} "
          f"last_sys_eip_lo=0x{last_sys_eip_lo:04X}")
    print(f"  IRQ/UDP    : inta_cnt={inta_cnt} last4_irqs=[{', '.join(f'0x{v:02X}' for v in irqs)}] "
          f"udp_retry={udp_retry} udp_crc_err={udp_crc_err} udp_bad_seq={udp_bad_seq}")
    print(f"  Faults     : non_PF_cnt={fault_cnt}  PF_cnt={pf_cnt}  "
          f"last_#PF=(CR2=0x{pf_cr2:08X} err=0x{pf_err:04X} EIP=0x{pf_eip:08X})")
    if fault_cnt > 0:
        print(f"  Last Fault : {_fmt_fault(f0_info, f0_eip, f0_insns, f0_cs)}")
    if f1_insns > 0 or f1_info != 0:
        print(f"  Last !#UD  : {_fmt_fault(f1_info, f1_eip, f1_insns)}")


def decode_video_fps(b4: list[int]) -> dict | None:
    _, _, _, w3, w4, w5, w6, w7 = b4
    magic = (w7 >> 16) & 0xFFFF
    if magic != 0x55A4:
        return None
    disp_w   = (w3 >> 21) & 0x7FF
    disp_h   = (w3 >> 11) & 0x3FF
    left     = w3 & 0x7FF
    src_w    = (w4 >> 21) & 0x7FF
    src_h    = (w4 >> 11) & 0x3FF
    scale    = (w4 >> 9) & 0x3
    top      = w4 & 0x1FF
    uniq_tot = w5
    vs_fps   = (w6 >> 25) & 0x7F
    uniq_fps = (w6 >> 18) & 0x7F
    vs_tot   = w6 & 0x3FFFF
    return {
        "src_w": src_w, "src_h": src_h, "disp_w": disp_w, "disp_h": disp_h,
        "left": left, "top": top, "scale": scale,
        "vs_fps": vs_fps, "uniq_fps": uniq_fps,
        "uniq_tot": uniq_tot, "vs_tot": vs_tot,
    }


def report_profile(s: list[tuple[int, int]], seconds: float, blocks: int = 40):
    """Where the time goes: share of every module (by address) and of the hottest 64-byte blocks."""
    from collections import Counter
    if not s or not any(p for p, _ in s):
        print("no samples (a bitstream from s17 on is needed)")
        return
    n = len(s)

    def region(p: int) -> str:
        if p < 0x110000:
            return "DOS/BIOS"
        if 0x400000 <= p < 0x1000000:
            return "program"
        if p < 0x80000000:
            return f"{p >> 20:03X}xxxxx"
        return "8xx-BFE" if p < 0xBFF00000 else "KERNEL32/GDI32/USER32" if p < 0xC0000000 else "VMM/VxD"
    pct = lambda c: f"{100.0 * c / n:.1f}%"
    print(f"{n} samples in {seconds:.0f} s; CPL0 {pct(sum((w >> 23) & 3 == 0 for _, w in s))}, halted {pct(sum(w & 1 for _, w in s))}, "
          f"waiting for a device {pct(sum((w >> 1) & 3 != 0 for _, w in s))}, ROB empty {pct(sum(w >> 25 == 0 for _, w in s))}, "
          f"mean ROB entries {sum(w >> 25 for _, w in s) / n:.1f}")
    print("  " + "  ".join(f"{m}: {pct(c)}" for m, c in Counter(region(p) for p, _ in s).most_common(14)))
    top = [f"{b << 6:08x} {pct(c)}" for b, c in Counter(p >> 6 for p, _ in s).most_common(blocks)]
    for i in range(0, len(top), 8):
        print("  " + "   ".join(top[i:i + 8]))


def picture_crc(path: str, scale_x: int, scale_y: int) -> int:
    """CRC-32 the HDMI output must report for this source picture: RGB565, little endian, enlarged, more than 720 rows without every 16th."""
    import zlib
    import numpy as np
    from PIL import Image
    a = np.asarray(Image.open(path).convert("RGB")).astype(np.uint16)
    v = (a[..., 0] >> 3) << 11 | (a[..., 1] >> 2) << 5 | a[..., 2] >> 3
    if v.shape[0] > 720:
        v = v[[r + r // 15 for r in range(720)]]
    return zlib.crc32(np.repeat(np.repeat(v, scale_y, 0), scale_x, 1).astype("<u2").tobytes())


def decode_rtc(b4: list[int]):
    w0, w1, w2, _, _, _, _, w7 = b4
    magic = (w7 >> 16) & 0xFFFF
    if magic != 0x55A4:
        print(f"=== PCF8563 Hardware RTC: Bank 4 unavailable (magic=0x{magic:04X}) ===")
        return
    busy    = (w0 >> 31) & 1
    valid   = (w0 >> 30) & 1
    vl      = (w0 >> 29) & 1
    ack_err = (w0 >> 28) & 1
    done_c  = (w0 >> 16) & 0xFF
    sec  = w1 & 0x7F
    mn   = (w1 >> 8) & 0x7F
    hr   = (w1 >> 16) & 0x3F
    day  = (w1 >> 24) & 0x3F
    dow  = w2 & 0x07
    cmon = (w2 >> 8) & 0xFF
    mon  = cmon & 0x1F
    cent = 19 if (cmon & 0x80) else 20
    yr   = (w2 >> 16) & 0xFF
    dnames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    dn = dnames[dow] if dow < 7 else f"d{dow}"
    print(f"=== Onboard PCF8563 Battery-Backed Hardware RTC (magic=0x{magic:04X} OK) ===")
    print(f"  Date/Time  : {cent:02d}{yr:02X}-{mon:02X}-{day:02X} ({dn}) {hr:02X}:{mn:02X}:{sec:02X}")
    print(f"  Status     : valid={valid}  VL={vl}  ack_err={ack_err}  busy={busy}  done_cnt={done_c}")
    vf = decode_video_fps(b4)
    if vf and (vf["src_w"] or vf["vs_tot"]):
        print(f"  HDMI 720p  : src={vf['src_w']}x{vf['src_h']} -> box={vf['disp_w']}x{vf['disp_h']}@{vf['scale']}x "
              f"offset=({vf['left']},{vf['top']})  S3_vs={vf['vs_fps']}Hz  uniq_fps={vf['uniq_fps']}fps "
              f"(uniq_tot={vf['uniq_tot']:,} vs_tot={vf['vs_tot']:,})")


def decode_pmu(b5: list[int]) -> dict | None:
    cyc, l1d_m, hum_h, l2_m, tlb_w, uc_h, flsh, w7 = b5
    magic = (w7 >> 16) & 0xFFFF
    if magic != 0x55A5:
        return None
    return {
        "mhz": (w7 & 0xFFFF) / 10.0,
        "cyc": cyc, "l1d_miss": l1d_m, "hum_hit": hum_h,
        "l2_miss": l2_m, "tlb_walk": tlb_w, "uc_hit": uc_h, "flush": flsh,
    }


def decode_flush_pmu(b6: list[int]) -> dict | None:
    cond, ret, ind, rep, mmu, viol, sys_fl, w7 = b6
    magic = (w7 >> 16) & 0xFFFF
    if magic != 0x55A6:
        return None
    return {
        "cond": cond, "ret": ret, "ind": ind, "rep": rep,
        "mmu": mmu, "viol": viol, "sys": sys_fl,
    }


def fmt_flush_breakdown(d: dict) -> str | None:
    """d: what the counters have grown by"""
    if "cond" not in d:
        return None
    tot = sum(d[k] for k in FLUSH_KINDS)
    t = max(tot, 1)
    c = max(d["cyc"], 1)
    mpki = 1000.0 * tot / max(d["ins"], 1)
    parts = "  ".join(f"{k}={d[k]:,}({100.0*d[k]/t:.1f}%)" for k in FLUSH_KINDS)
    return f"=== FLUSH 7-WAY (tot={tot:,}, {100.0*tot/c:.2f}%cyc, {mpki:.2f}/1kI): {parts} ==="


# The counters of a measurement as soc/ku5p_pc_top.sv has them: bits, and the most a counter can grow in one clock of the PC. "ins" are the retired events
# (dbg_ret_insn_v, up to three a clock). At 166.7 MHz "ins" can go round after 8.6 s, "cyc" does after 25.8 s
FLUSH_KINDS = ("cond", "ret", "ind", "rep", "mmu", "viol", "sys")
PMU_COUNTERS = {"ins": (32, 3), **{k: (32, 1) for k in ("cyc", "l1d_miss", "hum_hit", "l2_miss", "tlb_walk", "uc_hit", "flush", *FLUSH_KINDS)}}
VID_COUNTERS = {"uniq_tot": 32, "vs_tot": 18}
VS_MOST = 1000                                       # pictures a second: more than any mode has
PMU_ROUND = min((1 << w) / m for w, m in PMU_COUNTERS.values())     # clocks in which the first counter can go round
CLOCK_TOL = 0.005                                    # part by which the clock of the board and that of this computer may differ (seen: 0.0005; bank 5 has the MHz cut to one decimal)
UNREAD = "the counters could not be read (an old bitstream, or the FPGA is not configured)"
OTHER = "another bitstream was loaded"
RESET = "the counters do not fit the time: the PC was reset, or the FPGA was loaded again"
LATE = "the circuit has not copied its counters: the clock of the PC stands still"
MIXED = "the banks are not of the same sample: is another program at the test port?"
QUICK = 0.003                                        # s: an old bitstream, its four banks read within this time are good enough (--profile gets 3000 banks a second, so four need about 0.0013)
MOST_ERR = 0.01                                      # a window whose IPC or pictures a second can be further off is not valid (part of the value; IPC: or 0.005)


def now() -> float:
    """Seconds. Unlike time.monotonic() on macOS this clock goes on while the computer sleeps."""
    return time.clock_gettime(time.CLOCK_MONOTONIC)


def sample_of(b0: list[int], b4: list[int], b5: list[int], b6: list[int]) -> int | None | str:
    """The number of the sample (0..63) that the four banks show; None: a bitstream up to vd16, which has none; a text: why they cannot be used."""
    m = [b0[0] >> 8 & 1 | b0[0] >> 6 & 2 | (b0[0] & 63) << 2] + [x[7] >> 15 & 1 | x[7] >> 13 & 2 | (x[7] & 63) << 2 for x in (b4, b6)]      # bit 0: there are samples, 1: the new one is not there yet
    if [x[7] >> 16 for x in (b0, b4, b5, b6)] != [0x55AA, 0x55A4, 0x55A5, 0x55A6] or not any(x & 1 for x in m):
        return None                                  # (also what cannot be read at all: the marks of the banks say so)
    return LATE if any(x & 2 for x in m) else m[0] >> 2 if m[0] == m[1] == m[2] else MIXED      # (bank 5 has no room for a number: it is read between two banks that have one)


def pmu_delta(a: dict | None, b: dict | None, lo: float, hi: float) -> tuple[dict, str]:
    """What the performance counters have grown by between two snapshots, between lo and hi seconds apart -> (differences, "") or ({}, why nobody can tell)."""
    if not a or not b or a.keys() != b.keys():
        return {}, UNREAD
    if a["mhz"] != b["mhz"]:
        return {}, OTHER
    hz = 1e6 * a["mhz"]
    most = hz * hi * (1 + CLOCK_TOL)                 # clocks
    d = {k: (b[k] - a[k]) % (1 << w) for k, (w, _) in PMU_COUNTERS.items() if k in a}
    # A counter that went round and one that began at 0 again look the same. But "cyc" counts every clock, so it has to fit the time, after so many rounds as the time needs
    rounds = max(0, math.ceil((hz * lo * (1 - CLOCK_TOL) - d["cyc"]) / (1 << 32)))
    if d["cyc"] + (rounds << 32) > most:
        return {}, RESET
    if most >= PMU_ROUND:
        return {}, f"{hi:.1f} s between two snapshots, a counter can go round in {PMU_ROUND / hz:.1f} s"
    if any(d[k] > most * PMU_COUNTERS[k][1] for k in d):
        return {}, RESET                             # (faster than it can: it went back)
    return d, ""


def vid_delta(a: dict | None, b: dict | None, hi: float) -> tuple[dict, str]:
    """The same for the pictures (bank 4)."""
    if not a or not b:
        return {}, UNREAD
    if VS_MOST * hi >= 1 << VID_COUNTERS["vs_tot"]:
        return {}, f"{hi:.0f} s between two snapshots, the counter of the pictures can go round"
    d = {k: (b[k] - a[k]) % (1 << w) for k, w in VID_COUNTERS.items()}
    ok = d["uniq_tot"] <= d["vs_tot"] + 1 and d["vs_tot"] <= VS_MOST * hi + 1      # (+ 1: the bits of the two are not caught in the same instant)
    return (d, "") if ok else ({}, RESET)


Look = collections.namedtuple("Look", "t0 t1 pmu vid n gap at half why")    # one reading: time before and after, counters, pictures, number of the sample, seconds in which the banks were read (0: one sample), when bank 4 was read +- half


class Window:
    """Adds up the counters over a window of time: the differences of neighbouring snapshots, each with the width of its counter. The difference between the first and the last
    snapshot is not enough, the counters go round. What nobody can tell is not guessed: bad (performance counters) and bad_v (pictures) say from where on and why."""

    def __init__(self, jtag):
        self.jtag, self.n, self.gone, self.gone_v, self.dt = jtag, {}, "", "", 0.0
        self.first = self.last = self.snap()
        self.mhz, self.sampled = (self.last.pmu or {}).get("mhz"), self.last.n is not None
        self.errors()

    def snap(self) -> Look:
        """One reading. Again when it cannot be used, or (an old bitstream) when it took so long that the banks do not belong together: the quickest of four"""
        best = None
        for _ in range(4):
            t0 = now()
            b0, b4, b5, b6 = self.jtag.read_fps_pmu_snapshot()
            n, w = sample_of(b0, b4, b5, b6), self.jtag.when
            why = n if isinstance(n, str) else ""
            p = decode_pmu(b5) if b0[7] >> 16 == 0x55AA else None
            if p:
                p.update(decode_flush_pmu(b6) or {}, ins=b0[4])
            i, j = w[1] if n is None else (t0, w[0][1])                  # (a sample is taken at the beginning of the reading, before bank 0 comes)
            x = Look(t0, now(), None if why else p, None if why else decode_video_fps(b4), n, w[3][1] - w[0][0] if n is None else 0.0, (i + j) / 2, (j - i) / 2, why)
            if best is None or (bool(x.why), x.gap) < (bool(best.why), best.gap):
                best = x
            if not best.why and best.gap <= QUICK:
                break
        return best

    def step(self):
        """one more snapshot"""
        a, b = self.last, self.snap()
        self.last, self.dt = b, b.t0 - self.first.t0
        lo, hi, at = max(0.0, b.t0 - a.t1), b.t1 - a.t0, f" (at {self.dt:.0f} s)"
        d, why = pmu_delta(a.pmu, b.pmu, lo, hi)
        e, why_v = vid_delta(a.vid, b.vid, hi)
        if why in (RESET, OTHER):
            why_v = why                              # (the same reset)
        if a.why or b.why:
            why = why_v = a.why or b.why
        self.gone = self.gone or why and why + at
        self.gone_v = self.gone_v or why_v and why_v + at
        for k, x in ((d if not self.gone else {}) | (e if not self.gone_v else {})).items():
            self.n[k] = self.n.get(k, 0) + x
        self.errors()

    def errors(self):
        """How far IPC and the pictures a second can be off up to here. One sample: the clocks of the PC are the time, nothing is off. Banks one after the other: between bank 0 and bank 5 the PC can have
        retired anything from nothing to three events a clock, at the beginning and at the end; and nobody knows when exactly the pictures were read"""
        a, b, n = self.first, self.last, self.n
        self.sec = self.dt                           # seconds between the readings of the events, and of the pictures
        self.sec_v = b.at - a.at
        self.err = self.err_v = 0.0
        self.bad, self.bad_v = self.gone, self.gone_v
        if not n:
            return
        if self.sampled and not self.gone:
            self.dt = self.sec = self.sec_v = n["cyc"] / (1e6 * self.mhz)
        else:
            self.err_v = (a.half + b.half) / max(self.sec_v, 1e-9)
            if not self.gone_v and self.err_v > MOST_ERR:
                self.bad_v = f"nobody knows when the pictures were read, the computer was too busy: {self.sec_v:.1f} s +- {100 * self.err_v:.0f} %; measure longer"
            if not self.gone:
                self.err = PMU_COUNTERS["ins"][1] * max(a.gap, b.gap) / max(self.sec, 1e-9)
                if self.err > max(MOST_ERR * self.ipc(), 0.005):
                    self.bad = f"this bitstream shows its counters one after the other, and they were read {1000 * max(a.gap, b.gap):.0f} ms apart: IPC is off by up to {self.err:.2f}; measure longer, or when the computer is less busy"

    def pct(self, k: str) -> float:
        return 100.0 * self.n[k] / max(self.n["cyc"], 1)

    def rate(self, k: str, form: str, unit: float = 1.0) -> str:
        """a counter a second, or n/a"""
        v = k in VID_COUNTERS
        return format(self.n[k] / (self.sec_v if v else self.sec) / unit, form) if not (self.bad_v if v else self.bad) else "n/a".rjust(int(form.split(".")[0] or 0))

    def text(self) -> str:
        """the shares of the clocks"""
        n = self.n
        return (f"L1D_miss={self.pct('l1d_miss'):.1f}%  L2_DDR4={self.pct('l2_miss'):.1f}%  TLB_walk={self.pct('tlb_walk'):.1f}%  UC_hit={self.pct('uc_hit'):.1f}%  "
                f"Flush={self.pct('flush'):.1f}%  HUM_hits={n['hum_hit']:,} ({self.rate('hum_hit', '.1f', 1e3)}k/s)")

    def ipc(self) -> float:
        return self.n["ins"] / max(self.n["cyc"], 1)

    def fields(self) -> bool:
        """up to vd16: are these perhaps the fields of an interlaced mode, which were always different?"""
        v = self.last.vid
        return not self.sampled and not self.bad_v and v["src_h"] >= 768 and self.n["uniq_tot"] >= self.n["vs_tot"] - 1

    def line(self, mode: str) -> str:
        """The line for programs (tools/lab/board/pmu.py). What is not valid is null, and its counters are not there. ..._error: how far the number can be off at most (up or down)"""
        ok, ok_v = not self.bad, not self.bad_v
        fps = self.n["uniq_tot"] / self.sec_v if ok_v else None
        least = False if self.sampled else None if self.fields() else True
        return "PMU_JSON " + json.dumps({
            "mode": mode, "seconds": round(self.dt, 3), "mhz": self.mhz, "valid": ok, "reason": self.bad,
            "events_per_clock": round(self.ipc(), 3) if ok else None, "mips": round(self.n["ins"] / self.sec / 1e6, 2) if ok else None,
            "fps": round(fps, 2) if ok_v else None, "vs": round(self.n["vs_tot"] / self.sec_v, 2) if ok_v else None, "fps_reason": self.bad_v,
            "snapshot": self.sampled, "fps_least": least, "events_per_clock_error": round(self.err, 4) if ok else None, "fps_error": round(fps * self.err_v, 3) if ok_v else None,
            "counters": {k: x for k, x in self.n.items() if (ok_v if k in VID_COUNTERS else ok)}})


def measure_pmu(jtag, seconds: int):
    w = Window(jtag)
    k = math.ceil(seconds * 1e6 * (w.mhz or 200) / (PMU_ROUND / 2))      # a long window in parts of at most half the time in which a counter can go round: a busy computer may be late
    for _ in range(k):
        time.sleep(seconds / k)
        w.step()
    if w.bad:
        print(f"=== KU5P-X86 Hardware PMU ({w.dt:.2f}s @ {w.mhz or 0:.1f} MHz) ===\n  NOT VALID: {w.bad}")
    else:
        print(f"=== KU5P-X86 Hardware PMU ({w.dt:.2f}s @ {w.mhz:.1f} MHz, cyc={w.n['cyc']:,}) ===")
        print(f"  IPC={w.ipc():.3f}  MIPS={w.rate('ins', '.2f', 1e6)}  {w.text()}")
        fl_line = fmt_flush_breakdown(w.n)
        if fl_line:
            print(f"  {fl_line}")
    print(w.line("pmu"))


def measure_fps(jtag, seconds: int):
    """The lines in between show the whole window up to there, not the last second alone (1s_uniq and 1s_vs do: they are counted in the FPGA)."""
    w = Window(jtag)
    v = None
    for i in range(seconds):
        time.sleep(1.0)
        w.step()
        v = w.last.vid or v
        s = f"src={v['src_w']}x{v['src_h']} -> HDMI={v['disp_w']}x{v['disp_h']}@{v['scale']}x({v['left']},{v['top']}) 1s_uniq={v['uniq_fps']:2d}fps 1s_vs={v['vs_fps']:2d}Hz" if w.last.vid else "no picture data"
        pmu_s = f"NOT VALID: {w.bad}" if w.bad else (f"IPC={w.ipc():.2f} L1Dm={w.pct('l1d_miss'):.1f}% L2m={w.pct('l2_miss'):.1f}% TLBw={w.pct('tlb_walk'):.1f}% "
                                                     f"HUM={w.rate('hum_hit', '.0f', 1e3)}k/s")
        print(f"  [t+{i+1:02d}s] {s} | avg_uniq={w.rate('uniq_tot', '5.2f')}fps avg_vs={w.rate('vs_tot', '5.2f')}Hz mips={w.rate('ins', '6.2f', 1e6)} | {pmu_s}", flush=True)
    box = f"HDMI={v['disp_w']}x{v['disp_h']}@{v['scale']}x+({v['left']},{v['top']})" if v else "HDMI=?"
    print(f"=== SUMMARY ({w.dt:.2f}s): avg_uniq_fps={w.rate('uniq_tot', '.2f')} fps  avg_vs={w.rate('vs_tot', '.2f')} Hz  avg_mips={w.rate('ins', '.2f', 1e6)} MIPS  {box} ===")
    if w.bad_v:
        print(f"=== PICTURES NOT VALID: {w.bad_v} ===")
    elif not w.sampled:
        print("=== (pictures: every field was a new one; up to vd16 that is always so in an interlaced mode, also when nothing moves) ===" if w.fields() else
              "=== (pictures: changes of the source picture's signature; this bitstream can miss some, so this is a lower bound) ===")
    if w.bad:
        print(f"=== PMU ({w.mhz or 0:.1f} MHz): NOT VALID: {w.bad} ===")
    else:
        print(f"=== PMU ({w.mhz:.1f} MHz): IPC={w.ipc():.3f}  {w.text()} ===")
        fl_line = fmt_flush_breakdown(w.n)
        if fl_line:
            print(fl_line)
    print(w.line("fps"))


def card_word(words: list[str]) -> int:
    """What --card is followed by -> command word (ct_d in soc/net/ku5_card.sv). Everything that is not named is as after power on."""
    w = 0
    for x in words:
        if x.isdigit() and 1 <= int(x) <= 16:
            w |= 0x50 | (int(x) - 1)                 # (bit 6: a host with a disk does not take it away again)
        elif x == "menu":
            w |= 0x60
        elif x in ("nohost", "nocard", "slow", "normal"):
            w |= {"nohost": 0x40, "nocard": 0x80, "slow": 0x100, "normal": 0}[x]
        elif x.startswith("tap=") and x[4:].isdigit() and int(x[4:]) < 16:
            w |= 0x200 | int(x[4:]) << 10
        else:
            raise ValueError(f"--card {x}: 1..16, menu, nohost, nocard, slow, tap=0..15 or normal")
    if w & 0x30 == 0x30:
        raise ValueError("--card: a disk or the menu, not both")
    return w


def decode_card(st: list[int]) -> str:
    """The four words of st in soc/net/ku5_card.sv as text."""
    a, b, c, d = st
    bit = lambda n: bool(a >> n & 1)
    disk = a >> 3 & 31
    src = ("nobody", "a host in the network", "the card", "?")[a & 3]
    s = f"The disk comes from {src}"
    if a & 3 == 2:
        s += ": the menu" if disk == 16 else f": disk {disk + 1}" + ("" if bit(2) else " (not used yet)")
        s += ", chosen by a person" if bit(23) else ", nobody has pressed a key: a host with a disk can take over in the menu, and for 30 s after power on"
    s += "\nCard: " + ("none" if not bit(22) and not bit(16) else "in the slot")
    if bit(16):
        s += f", ready, {'50' if bit(18) else '25'} MHz, sampling choice {a >> 20 & 3}, {'SDHC/SDXC' if bit(19) else 'SDSC'}, serial number of the image ..{d >> 16:04x}"
    elif bit(17):
        s += ", does not answer" if bit(22) else ""
    if bit(13):
        s += "\n  THIS IS ANOTHER CARD than the one the PC has started from: put that one back"
    if bit(12):
        s += "\n  the last choice was refused: no such disk, or it is larger than 1792 MB"
    s += f"\nIn the memory: {(c & 0xFFFFFFF) / 2048:.1f} MB from the beginning on" + (" (all of the disk)" if bit(14) else "")
    s += f"\nWanted sectors {d & 0xFFFF}, errors {b & 0xFFFF} (the last one: {a >> 24:02x}), sectors that cannot be read {b >> 16}, step {a >> 8 & 15}"
    return s + (", the PC waits for a sector" if bit(15) else "")


def main():
    ap = argparse.ArgumentParser(description="KU5P-X86 JTAG Live Telemetry Probe (libftdi1)")
    ap.add_argument("--idcode", action="store_true", help="Read XCKU5P JTAG IDCODE")
    ap.add_argument("--dump", action="store_true", help="Read 256-bit USER4 telemetry once")
    ap.add_argument("--xray", action="store_true", help="Read all 4 USER4 X-Ray banks (regs, faults, IRQs, UDP)")
    ap.add_argument("--read-rtc", action="store_true", help="Read onboard battery-backed PCF8563 hardware RTC")
    ap.add_argument("--pmu", type=int, default=0, help="Measure hardware PMU breakdown over N seconds (IPC and MIPS: retired events, not the instructions of the simulator)")
    ap.add_argument("--mode", action="store_true", help="Print columns and rows of the picture on the screen")
    ap.add_argument("--fps", type=int, default=0, help="Changes of the source picture a second (up to vd16: a lower bound), MIPS and performance counters over N seconds (any length; IPC and MIPS as for --pmu)")
    ap.add_argument("--profile", type=int, default=0, metavar="SEC", help="Statistical profile of the running software over SEC seconds (from s17 on)")
    ap.add_argument("--set-rtc", default=None, help="Set onboard PCF8563 RTC ('now' or 'YYYY-MM-DD HH:MM:SS')")
    ap.add_argument("--watch", type=int, default=0, help="Poll USER4 telemetry for N seconds")
    ap.add_argument("--soft-reset", action="store_true", help="Pulse JTAG soft-reset on u_pc_soc")
    ap.add_argument("--hdmi", nargs="?", const="", default=None, metavar="PICTURE",
                    help="CRC-32 of the picture on the HDMI connector; with a screenshot of a still picture: compare them")
    ap.add_argument("--card", nargs="*", default=None, metavar="WORD",
                    help="State of the card in the slot (soc/net/ku5_card.sv). With words first: 1..16 start this disk (the PC is reset, what it has written is gone), menu, "
                         "nohost (a host with a disk is ignored), nocard, slow (25 MHz), tap=N (sampling time), normal")
    ap.add_argument("--ctrl", default=None, help="Write 16-bit hex control word (magic 0xA55A_xxxx)")
    args = ap.parse_args()
    try:
        word = card_word(args.card) if args.card else None
    except ValueError as e:
        ap.error(str(e))

    jtag = FtdiJtag()
    try:
        if args.idcode or (not args.dump and not args.xray and not args.read_rtc and args.fps == 0 and args.pmu == 0
                           and args.set_rtc is None and not args.watch and not args.soft_reset and args.ctrl is None
                           and args.hdmi is None and args.profile == 0 and args.card is None):
            idcode = jtag.read_idcode()
            print(f"JTAG IDCODE = 0x{idcode:08X} (PID=0x{jtag.pid:04X})")
        if args.set_rtc is not None:
            if args.set_rtc.strip().lower() == "now":
                dt = datetime.datetime.now()
            else:
                dt = datetime.datetime.strptime(args.set_rtc.strip(), "%Y-%m-%d %H:%M:%S")
            b4 = jtag.write_rtc(dt)
            print(f"PCF8563 RTC set to {dt.strftime('%Y-%m-%d %H:%M:%S')} -> live hardware readback:")
            decode_rtc(b4)
        if args.read_rtc:
            decode_rtc(jtag.read_rtc_bank(trigger_i2c_read=True))
        if args.card is not None:
            st = jtag.card(word)
            print(decode_card(st) if st else "This bitstream knows no card")
        if args.profile > 0:
            report_profile(jtag.profile(args.profile), args.profile)
        if args.pmu > 0:
            measure_pmu(jtag, args.pmu)
        if args.mode:
            v = decode_video_fps(jtag.read_fps_pmu_snapshot()[1])
            print(v["src_w"], v["src_h"]) if v else print(0, 0)
        if args.fps > 0:
            measure_fps(jtag, args.fps)
        if args.hdmi is not None:
            b4, b7 = jtag.read_hdmi_bank()
            v = decode_video_fps(b4)
            if (b7[7] >> 16) != 0x55A7 or v is None:
                print("HDMI CRC (Bank 7) unavailable (legacy bitstream)")
            else:
                print(f"HDMI: source {v['src_w']}x{v['src_h']}, shown {v['disp_w']}x{v['disp_h']}, CRC-32 {b7[0]:08x}")
                if args.hdmi:
                    e = picture_crc(args.hdmi, max(1, v["disp_w"] // max(1, v["src_w"])), max(1, v["disp_h"] // max(1, v["src_h"])))
                    print(f"      {args.hdmi}: {e:08x} -> {'EQUAL' if e == b7[0] else 'DIFFERENT'}")
        if args.soft_reset:
            jtag.user4_xfer(0xA55A0001)
            time.sleep(0.05)
            jtag.user4_xfer(0xA55A0000)
            print("JTAG soft-reset pulsed (0xA55A0001 -> 0xA55A0000)")
        if args.ctrl is not None:
            v = int(args.ctrl, 0) & 0xFFFF
            jtag.user4_xfer(0xA55A0000 | v)
            print(f"JTAG control written: 0xA55A{v:04X}")
        if args.xray and args.watch == 0:
            decode_xray(*jtag.read_xray_banks())
        elif args.dump and args.watch == 0:
            decode_telemetry(jtag.user4_xfer(0))
        if args.watch > 0:
            for i in range(args.watch):
                if args.xray:
                    decode_xray(*jtag.read_xray_banks())
                else:
                    decode_telemetry(jtag.user4_xfer(0))
                if i + 1 < args.watch:
                    time.sleep(1.0)
    finally:
        jtag.close()


if __name__ == "__main__":
    main()
