#!/usr/bin/env python3
"""
snap_ckpt.py: a checkpoint for sim/tb_ckpt.cpp from the memory of a machine that SNAP.EXE (tools/lab/guest/snap.c) has stopped

  python3 sim/snap_ckpt.py <memory, 128 MB> <out> [--vram <4 MB>] [--board] [--windows] [--test]      writes <out>.ram and <out>.regs
  python3 sim/snap_ckpt.py --compare <memory> <memory>                                                same bytes outside the block of SNAP.EXE, and the same result of its test?

--board    the memory comes from the DDR4 of the FPGA board: A0000-FFFFF is not there (display memory, ROMs in block RAM); the ROMs are filled in from soc/firmware
--windows  the simulator goes on in Windows' timer code, as the machine itself did; otherwise it ends the timer interrupt and returns to the stopped instruction of the program after some 40 instructions
--test     it runs the test of snap.c first and then says "SNAP ready" a second time (tb_ckpt --dump-ram writes the memory at that point); the machine does the same when F5 is pressed

The simulator starts at the label snap_resume, with S in EBX. That code loads x87, control and debug registers and the segment registers of the program itself, so only the registers of ring 0 are in the .regs
file, with the descriptors read from the tables in the memory. Before anything is written the memory is checked: SNAP.EXE has added up every megabyte as the processor saw it.
"""
import argparse, os, re, struct, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); MB = 1 << 20
F = {n: int(o, 16) for n, o in re.findall(r'^    F\((\w+), (0x[0-9a-f]+)\)', open(ROOT + '/tools/lab/guest/snap.c').read(), re.M)}
NOTE = 0x4F0                                                        # physical address of the note "SNAP", address of S, number, state
FR = {n: i for i, n in enumerate('GS FS ES DS EDI ESI EBP ESP_ EBX EDX ECX EAX EIP CS EFLAGS ESP SS VES VDS VFS VGS'.split())}


class Snap:
    """the memory (bytearray) and the block of SNAP.EXE in it"""
    def __init__(s, mem, phys=None):
        s.m = mem
        if phys is None:
            mg, phys, _, st = struct.unpack_from('<4sIII', mem, NOTE)
            if mg != b'SNAP' or phys & 4095 or phys + 4096 > len(mem): raise ValueError('no note of SNAP.EXE at 4F0h')
        s.p = phys
        if bytes(mem[phys:phys + 16]) != b'KU5P-SNAPSHOT-1\0' or s.u('PHYS') != phys: raise ValueError(f'no block of SNAP.EXE at {phys:x}')

    def u(s, n, k=0): return struct.unpack_from('<I', s.m, s.p + F[n] + 4 * k)[0]
    def h(s, n, k=0): return struct.unpack_from('<H', s.m, s.p + F[n] + 2 * k)[0]
    def b(s, n, k=0): return s.m[s.p + F[n] + k]
    def put(s, n, v): struct.pack_into('<I', s.m, s.p + F[n], v)
    def reg(s, n): return s.u('FRAME', FR[n])

    def undo(s):
        """the 16 bytes that were at the place of the note"""
        if bytes(s.m[NOTE:NOTE + 4]) == b'SNAP': s.m[NOTE:NOTE + 16] = s.m[s.p + F['OLDNOTE']:s.p + F['OLDNOTE'] + 16]

    def wrong(s):
        """megabytes that are not what the processor saw (after undo); None if nothing was added up"""
        if not any(s.u('SUM', k) for k in range(256)): return None
        r = []; pg = s.p >> 12; n = s.u('PAGES'); m = memoryview(s.m)
        for mb in range(min(s.u('MEM'), len(s.m) // MB)):
            e = o = 0; parts = [(256 * mb, 256 * mb + 256)]
            for x, y in ((0xA0, 0x100), (pg, pg + n)): parts = [q for a, b in parts for q in ((a, min(b, x)), (max(a, y), b)) if q[0] < q[1]]
            for a, b in parts: v = m[a << 12:b << 12].cast('I'); e += sum(v[0::2]); o += sum(v[1::2])
            if (e & 0xFFFFFFFF, o & 0xFFFFFFFF) != (s.u('SUM', 2 * mb), s.u('SUM', 2 * mb + 1)): r.append(mb)
        return r

    def lin(s, a):
        """physical address of a linear one"""
        r = lambda p: struct.unpack_from('<I', s.m, p)[0]; d = r((s.u('CR3') & ~4095) + (a >> 22) * 4)
        if not d & 1: raise ValueError(f'{a:x} is not in memory')
        if d & 0x80 and s.u('CR4') & 0x10: return d & 0xFFC00000 | a & 0x3FFFFF
        e = r((d & ~4095) + (a >> 12 & 1023) * 4)
        if not e & 1: raise ValueError(f'{a:x} is not in memory')
        return e & ~4095 | a & 4095

    def table(s, n): return struct.unpack_from('<HI', s.m, s.p + F[n])                  # limit, base

    def desc(s, sel):
        """selector, base, limit (20 bits), flags as tb_ckpt wants them, from the tables in the memory"""
        if not sel & ~3: return sel, 0, 0, 0
        if sel & 4: _, base, lim, fl = s.desc(s.h('LDTR')); lim = lim << 12 | 4095 if fl & 0x40 else lim
        else: lim, base = s.table('GDTR')
        if (sel & ~7) + 7 > lim: raise ValueError(f'selector {sel:x} is beyond its table')
        lo, hi = struct.unpack('<II', bytes(s.m[s.lin(base + (sel & ~7) + k)] for k in range(8))); t = hi >> 8 & 15                    # (a table need not be aligned: it may go on in another page anywhere)
        return sel, lo >> 16 | (hi & 255) << 16 | hi & 0xFF000000, lo & 0xFFFF | hi & 0xF0000, t << 12 | (hi >> 12 & 1) << 11 | (hi >> 13 & 3) << 9 | (hi >> 15 & 1) << 8 | (hi >> 22 & 1) << 7 | (hi >> 23 & 1) << 6 | (t & 1) << 5

    def regs(s):
        L = [f'# SNAP.EXE, number {s.u("SEQ")}: program stopped at {s.reg("CS") & 0xFFFF:x}:{s.reg("EIP"):08x}, EFLAGS {s.reg("EFLAGS"):x}; the simulator begins in the code of snap.c']; a = lambda n, *v: L.append(n + ''.join(f' {x:x}' for x in v))
        S = s.u('SELF'); a('eax', 0); a('ebx', S); a('ecx', 0); a('edx', 0); a('esi', 0); a('edi', 0); a('ebp', 0); a('esp', S + 0x2000); a('eip', s.u('RESUME')); a('eflags', 2); a('cr0', s.u('CR0') & ~8); a('cr2', s.u('CR2')); a('cr3', s.u('CR3')); a('cr4', 0); a('fcw', 0x37F); a('fsw', 0)
        for n in ('gdt', 'idt'): lim, base = s.table(n.upper() + 'R'); a(n, base, lim)
        for n, sel in (('es', s.h('SS0')), ('cs', s.h('CS0')), ('ss', s.h('SS0')), ('ds', s.h('SS0')), ('fs', s.reg('FS') & 0xFFFF), ('gs', s.reg('GS') & 0xFFFF), ('ldt', s.h('LDTR')), ('tr', s.h('TR'))): a(n, *s.desc(sel))
        i0, v0, m0, i1, v1, m1, vec = (s.b('PIC', k) for k in range(7)); a('pic0', i0, m0, v0, vec); a('pic1', i1, m1, v1, vec + 8); a('pit', s.u('PIT', 1) or 65536)
        if s.u('VGABAR'): a('lfb', s.u('VGABAR'), 4); a('vga', s.u('VGAID'))
        a('cmos', *s.m[s.p + F['CMOS']:s.p + F['CMOS'] + 128]); return '\n'.join(L) + '\n'

    def text(s):
        """one line for people"""
        return f'number {s.u("SEQ")}: {s.reg("CS") & 0xFFFF:04x}:{s.reg("EIP"):08x} EFL {s.reg("EFLAGS"):08x} ESP {s.reg("SS") & 0xFFFF:04x}:{s.reg("ESP"):08x}, timer {1193182 / max(1, s.u("PIT", 1)):.0f} Hz, display {s.u("VGAID"):08x} at {s.u("VGABAR"):08x}'


def roms(mem):
    """A0000-FFFFF as the processor of the board sees it: no memory, the two ROMs in block RAM (soc/pc_soc_top.sv)"""
    mem[0xA0000:0x100000] = b'\xFF' * 0x60000; d = open(ROOT + '/soc/firmware/64V1506.ROM', 'rb').read(); mem[0xC0000:0xC0000 + len(d)] = d; d = open(ROOT + '/soc/firmware/boot0_pci.rom', 'rb').read(); mem[0x100000 - len(d):0x100000] = d


def convert(mem, out, board=False, windows=False, test=False, phys=None):
    s = Snap(mem, phys); s.undo(); w = s.wrong()
    if w: raise ValueError(f'{len(w)} MB differ from what the processor saw: {w[:12]}')
    if board: roms(mem)
    t = s.regs(); s.put('MODE', (0 if windows else 1) | (2 if test else 0))
    if test: s.put('SUMS', 0); s.put('WASH', 4)                                          # (4 MB are enough when they are in one piece; the simulator is slow)
    with open(out + '.ram', 'wb') as f: f.write(mem)
    with open(out + '.regs', 'w') as f: f.write(t)
    return s, w


def compare(a, b):
    """bytes that differ outside the block (and the note, which one of the two may not have any more); the results of the test"""
    p = next((struct.unpack_from('<I', m, NOTE + 4)[0] for m in (a, b) if bytes(m[NOTE:NOTE + 4]) == b'SNAP'), None); A, B = Snap(a, p), Snap(b, p); A.undo(); B.undo(); x, y = A.p, A.p + 4096 * A.u('PAGES'); r = []
    for i in range(0, min(len(a), len(b)), 4096):
        if not (x <= i < y or 0xA0000 <= i < 0x100000) and a[i:i + 4096] != b[i:i + 4096]: r += [i + k for k in range(4096) if a[i + k] != b[i + k]]
    return r, [A.u('RESULT', k) for k in range(4)], [B.u('RESULT', k) for k in range(4)]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); a = ap.add_argument; a('mem'); a('out'); a('--vram'); a('--board', action='store_true'); a('--windows', action='store_true'); a('--test', action='store_true'); a('--compare', action='store_true'); o = ap.parse_args()
    if o.compare:
        try: d, x, y = compare(bytearray(open(o.mem, 'rb').read()), bytearray(open(o.out, 'rb').read()))
        except ValueError as e: raise SystemExit(str(e))
        print(f'{len(d)} bytes differ outside the block' + ''.join(f' {i:x}' for i in d[:12])); print('results of the test:', *(f'{v:08x}' for v in x), '' if x == y else 'against ' + ' '.join(f'{v:08x}' for v in y)); sys.exit(bool(d) or x != y)
    try: s, w = convert(bytearray(open(o.mem, 'rb').read()), o.out, o.board, o.windows, o.test)
    except ValueError as e: raise SystemExit(f'{o.mem}: {e}')
    if o.vram: open(o.out + '.vram', 'wb').write(open(o.vram, 'rb').read())
    print(s.text()); print('memory: ' + ('not added up by SNAP.EXE' if w is None else 'every megabyte as the processor saw it') + f'; {o.out}.ram, .regs')


if __name__ == '__main__': main()
