#!/usr/bin/env python3
"""
test_bios_mouse.py — INT 15h C201h and C205h of the real BIOS image (soc/firmware/boot0_pci.rom) in an emulator (unicorn) with a small model of the keyboard controller: the cases
that the simulated PC (test_mouse_soc.py) cannot reach in a reasonable time: a real mouse that tests itself for half a second, no mouse at all, a mouse that falls silent, a key
that is just on its way. Each time: the registers of the caller, the reset at the mouse, the command byte, and the time.
"""
import collections, os, sys
from unicorn import Uc, UC_ARCH_X86, UC_HOOK_INSN, UC_MODE_16
from unicorn import x86_const as X

ROM = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'soc', 'firmware', 'boot0_pci.rom')
STEP = 5                                                                        # microseconds for each access to a port
CASES = {                                                                       # answer of the mouse to FFh: (after ... us, byte); a key at port 60h when the command comes; time that is allowed
    'the virtual mouse':             ([(300, 0xFA), (300, 0xAA), (300, 0x00)], False, 2e3),
    'a real mouse':                  ([(4e3, 0xFA), (5e5, 0xAA), (1e3, 0x00)], False, 5.1e5),
    'a key on its way':              ([(300, 0xFA), (300, 0xAA), (300, 0x00)], True, 2e3),
    'no mouse':                      ([], False, 1.1e6),
    'no mouse, a key on its way':    ([], True, 1.1e6),
    'silent behind the first byte':  ([(300, 0xFA)], False, 1.1e6)}


class Ports:
    """time, controller and mouse: only what the services use"""
    def __init__(self, answer, key):
        self.t, self.cb, self.want, self.a2, self.q, self.to_mouse, self.bad, self.answer, self.key, self.full = 0, 0x47, 0, 0, collections.deque(), [], [], answer, key, False

    def read(self, port):
        self.t += STEP; obf = bool(self.q) and self.q[0][0] <= self.t
        if port == 0x61: return (self.t // 15 & 1) << 4
        if port == 0x64: return obf | self.full << 1 | self.a2 << 3 | 0x14 | (self.q[0][2] << 5 if obf else 0)
        if port == 0x60:
            if not obf: self.bad.append('port 60h is read without a byte'); return 0
            v = self.q.popleft()[1]
            if self.q and self.q[0][0] < self.t + 300 and self.q[0][2]: self.q[0] = (self.t + 300, *self.q[0][1:])        # (the next byte of the mouse comes after a gap)
            return v
        return 0xFF

    def write(self, port, v):
        self.t += STEP
        if port == 0x64:
            self.a2 = 1; self.want = v if v in (0x60, 0xD4) else 0
            if v == 0x20: self.q.append((self.t, self.cb, 0))
            elif v == 0xD4:
                if self.key: self.q.append((self.t, 0x1E, 0)); self.key = False
            elif v != 0x60: self.bad.append(f'command {v:02X}')
        elif port == 0x60:
            self.a2 = 0; w, self.want = self.want, 0
            if self.full: self.bad.append('a byte is written while the input buffer is full')
            if w == 0x60: self.cb = v
            elif w == 0xD4:
                self.to_mouse.append(v); t = self.t; self.full = not self.answer
                for d, b in self.answer: t += d; self.q.append((t, b, 1))
            else: self.bad.append(f'{v:02X} goes to the keyboard')


def call(rom, ax, bx, p):
    m = Uc(UC_ARCH_X86, UC_MODE_16); m.mem_map(0, 1 << 20); m.mem_write(0xF0000, rom); m.mem_write(0x40E, b'\xC0\x9F'); m.mem_write(0x7000, bytes([0, 5, 0, 0, 2, 2]))      # segment of the EBDA; the stack of INT: back to 0:0500
    m.hook_add(UC_HOOK_INSN, lambda u, port, size, _: p.read(port), None, 1, 0, X.UC_X86_INS_IN); m.hook_add(UC_HOOK_INSN, lambda u, port, size, v, _: p.write(port, v), None, 1, 0, X.UC_X86_INS_OUT)
    R = {X.UC_X86_REG_AX: ax, X.UC_X86_REG_BX: bx, X.UC_X86_REG_CX: 0x1111, X.UC_X86_REG_DX: 0x2222, X.UC_X86_REG_SI: 0x3333, X.UC_X86_REG_DI: 0x4444, X.UC_X86_REG_BP: 0x5555, X.UC_X86_REG_DS: 0x66, X.UC_X86_REG_ES: 0x77, X.UC_X86_REG_SS: 0, X.UC_X86_REG_SP: 0x7000}
    for r, v in R.items(): m.reg_write(r, v)
    m.reg_write(X.UC_X86_REG_CS, 0xF000); m.emu_start(0xFF859, 0x500, 0, 30_000_000); g = m.reg_read                          # F000:F859 is the entry of INT 15h
    same = all(g(r) == v for r, v in R.items() if r not in (X.UC_X86_REG_AX, X.UC_X86_REG_BX, X.UC_X86_REG_SP)); return g(X.UC_X86_REG_CS) * 16 + g(X.UC_X86_REG_IP), g(X.UC_X86_REG_SP), g(X.UC_X86_REG_AX) >> 8, g(X.UC_X86_REG_BX), g(X.UC_X86_REG_EFLAGS) & 1, same


def test_bios_mouse(rom=ROM):
    rom = open(rom, 'rb').read(); bad = 0
    for ax, bx in ((0xC201, 0x0000), (0xC205, 0x0300), (0xC205, 0x0400)):
        for name, (answer, key, limit) in CASES.items():
            p = Ports(answer, key); ip, sp, ah, b, cf, same = call(rom, ax, bx, p); e = list(p.bad)
            if (ip, sp) != (0x500, 0x7006): e.append(f'it does not come back ({ip:05X}, stack {sp:04X})')
            if (ah, b, cf) != (0, 0x00AA, 0): e.append(f'AH {ah:02X} BX {b:04X} carry {cf}')
            if not same: e.append('other registers have changed')
            if p.to_mouse != [0xFF]: e.append('to the mouse: ' + (' '.join(f'{x:02X}' for x in p.to_mouse) or 'nothing'))
            if p.cb != 0x65: e.append(f'command byte {p.cb:02X}')
            if p.q: e.append(f'{len(p.q)} bytes are left')
            if p.t > limit: e.append(f'{p.t / 1000:.1f} ms')
            bad += bool(e); print(f'  {"ok  " if not e else "FAIL"} {ax:04X} BH = {bx >> 8}: {name:30s} {p.t / 1000:7.1f} ms  {"; ".join(e)}')
    if bad: print('!!! test_bios_mouse'); sys.exit(1)
    print('+++ PASSED test_bios_mouse')


if __name__ == '__main__': test_bios_mouse(*sys.argv[1:2])
