"""lerun.py: 32-bit DOS/4GW programs (LE executables of the Watcom compiler) under Unicorn: loader, the few services of DOS that a benchmark needs, a clock that the caller moves.
As a module: Prog(path, args) - .run(until=...) - used by livsim.py to take single loops out of the Livermore and Whetstone programs. lerun.py [tick=seconds that pass between two questions for the time] <program> [arguments]: run it, print its output"""
import struct, sys
import unicorn as U, unicorn.x86_const as X

CS, DS, PSP, ENV = 0x08, 0x10, 0x18, 0x20


class Prog:
    def __init__(self, path, args='', mem=0x2000000, files=None):
        self.path, self.out, self.t, self.n, self.files, self.fh, self.stop, self.brk = path, '', 0.0, 0, files or {}, {}, None, 0x800000
        b = open(path, 'rb').read(); le = struct.unpack_from('<I', b, 0x3C)[0]
        assert b[le:le + 2] == b'LE', b[le:le + 2]
        f = lambda o: struct.unpack_from('<I', b, le + o)[0]
        npages, eobj, eip, sobj, esp, psz, last = f(0x14), f(0x18), f(0x1C), f(0x20), f(0x24), f(0x28), f(0x2C); otab, nobj, opm, fpt, frt, dpo = f(0x40), f(0x44), f(0x48), f(0x68), f(0x6C), f(0x80)
        self.obj = []; img = bytearray(mem); base = 0x100000
        for i in range(nobj):
            vs, rb, fl, pi, pc, _ = struct.unpack_from('<6I', b, le + otab + 24 * i); self.obj.append((base, vs, fl, pi, pc)); base = (base + vs + 0xFFFF) & ~0xFFFF
        for (a, vs, fl, pi, pc) in self.obj:
            for p in range(pc):
                m = b[le + opm + 4 * (pi - 1 + p):][:4]; no = (m[0] << 16) | (m[1] << 8) | m[2]; o = dpo + (no - 1) * psz; k = psz if no != npages else last; img[a + p * psz:a + p * psz + k] = b[o:o + k]
        # fix-ups: only internal references (type 0)
        for (a, vs, fl, pi, pc) in self.obj:
            for p in range(pc):
                o, e = struct.unpack_from('<2I', b, le + fpt + 4 * (pi - 1 + p)); o += le + frt; e += le + frt
                while o < e:
                    st, tf = b[o], b[o + 1]; assert (tf & 3) == 0 and not (st & 0x20), (hex(st), hex(tf)); so = struct.unpack_from('<h', b, o + 2)[0]; o += 4
                    if tf & 0x40: ob = struct.unpack_from('<H', b, o)[0]; o += 2
                    else: ob = b[o]; o += 1
                    ty = st & 15; to = 0
                    if ty != 2:
                        if tf & 0x10: to = struct.unpack_from('<I', b, o)[0]; o += 4
                        else: to = struct.unpack_from('<H', b, o)[0]; o += 2
                    q = a + p * psz + so; v = self.obj[ob - 1][0] + to
                    if ty == 7: img[q:q + 4] = struct.pack('<I', v)
                    elif ty == 8: img[q:q + 4] = struct.pack('<I', (v - (q + 4)) & 0xFFFFFFFF)
                    elif ty == 2: img[q:q + 2] = struct.pack('<H', CS if self.obj[ob - 1][2] & 4 else DS)
                    elif ty == 6: img[q:q + 6] = struct.pack('<IH', v, CS if self.obj[ob - 1][2] & 4 else DS)
                    else: raise ValueError(f'fix-up type {ty}')
        self.entry, self.esp = self.obj[eobj - 1][0] + eip, self.obj[sobj - 1][0] + esp
        # PSP at 90000h, environment at 91000h, descriptor table at 92000h
        cmd = (' ' + args if args else '').encode(); img[0x90080] = len(cmd); img[0x90081:0x90081 + len(cmd) + 1] = cmd + b'\r'; img[0x9002C:0x9002E] = struct.pack('<H', ENV)
        env = b'PATH=C:\\\0\0\1\0C:\\PROG.EXE\0'; img[0x91000:0x91000 + len(env)] = env
        d = lambda base, code: struct.pack('<Q', 0x00CF000000000000 | (0x9B if code else 0x93) << 40 | 0xFFFF | (base & 0xFFFFFF) << 16 | (base >> 24) << 56)
        img[0x92000:0x92028] = bytes(8) + d(0, 1) + d(0, 0) + d(0x90000, 0) + d(0x91000, 0)
        u = self.u = U.Uc(U.UC_ARCH_X86, U.UC_MODE_32); u.mem_map(0, mem); u.mem_write(0, bytes(img)); u.reg_write(X.UC_X86_REG_GDTR, (0, 0x92000, 0x27, 0))
        u.reg_write(X.UC_X86_REG_CS, CS)
        for r in (X.UC_X86_REG_DS, X.UC_X86_REG_SS): u.reg_write(r, DS)
        u.reg_write(X.UC_X86_REG_ES, PSP); u.reg_write(X.UC_X86_REG_ESP, self.esp); u.reg_write(X.UC_X86_REG_FPCW, 0x37F)
        u.hook_add(U.UC_HOOK_INTR, self._int)

    def r(self, n): return self.u.reg_read(getattr(X, 'UC_X86_REG_' + n))
    def w(self, n, v): self.u.reg_write(getattr(X, 'UC_X86_REG_' + n), v & 0xFFFFFFFF)
    def str(self, a): return bytes(self.u.mem_read(a, 256)).split(b'\0')[0].decode('latin1')

    def _int(self, u, no, _):
        ax = self.r('EAX') & 0xFFFF; ah, al = ax >> 8, ax & 255; ebx, ecx, edx = self.r('EBX'), self.r('ECX'), self.r('EDX'); cf = 0; self.n += 1
        if no == 0x21:
            if ah == 0x30: self.w('EAX', 0x0005)
            elif ah == 0x2C: t = self.t; s = int(t); self.w('ECX', (s // 3600 % 24) << 8 | s // 60 % 60); self.w('EDX', (s % 60) << 8 | int(t * 100) % 100)
            elif ah == 0x2A: self.w('ECX', 1997); self.w('EDX', 0x0201); self.w('EAX', 6)
            elif ah == 0x4C: self.stop = 'end'; u.emu_stop()
            elif ah == 0x40:
                s = bytes(u.mem_read(edx, ecx)); self.w('EAX', ecx)
                if ebx in (1, 2): self.out += s.decode('latin1')
                elif ebx in self.fh: self.files[self.fh[ebx][0]] = self.files.get(self.fh[ebx][0], b'') + s
            elif ah == 0x3F: self.w('EAX', 0)
            elif ah in (0x3C, 0x3D):
                nm = self.str(edx); h = 5 + len(self.fh)
                if ah == 0x3D and nm not in self.files: cf = 1; self.w('EAX', 2)
                else: self.files.setdefault(nm, b''); self.fh[h] = [nm, 0]; self.w('EAX', h)
            elif ah == 0x3E: pass
            elif ah == 0x42: self.w('EAX', 0); self.w('EDX', 0)
            elif ah == 0x44: self.w('EDX', 0x80D3 if ebx < 5 else 2)
            elif ah == 0x4A: self.w('EAX', 0)
            elif ah == 0x48: self.w('EAX', 8); cf = 1
            elif ah == 0x62: self.w('EBX', PSP)
            elif ah == 0x35: self.w('EBX', 0)
            elif ah in (0x25, 0x1A, 0x33, 0x0B, 0x43, 0x57, 0x41): self.w('EAX', 0)
            elif ah == 0xFF: self.w('EAX', 0x4734FFFF)                      # (DOS/4G is here)
            else: self.stop = f'int 21h ah={ah:02x}'; u.emu_stop()
        elif no == 0x31:
            if ax == 0x0006: self.w('ECX', 0); self.w('EDX', 0)
            elif ax == 0x0501:
                sz = (ebx & 0xFFFF) << 16 | (ecx & 0xFFFF); a = self.brk; self.brk = (self.brk + sz + 0xFFF) & ~0xFFF
                for n, v in (('EBX', a >> 16), ('ECX', a & 0xFFFF), ('ESI', a >> 16), ('EDI', a & 0xFFFF)): self.w(n, v)
            elif ax == 0x0500: u.mem_write(edx if False else self.r('EDI'), struct.pack('<12I', *([0x1000000] * 12)))
            elif ax in (0x0204, 0x0202): self.w('ECX', CS); self.w('EDX', 0)
            elif ax in (0x0205, 0x0203, 0x0900, 0x0901, 0x0902, 0x0600, 0x0601): pass
            else: self.stop = f'int 31h ax={ax:04x}'; u.emu_stop()
        elif no == 0x10: self.w('EAX', 0x5003)
        elif no in (0x16, 0x1A, 0x33, 0x2F, 0x11, 0x12): self.w('EAX', 0)
        else: self.stop = f'interrupt {no:02x}h at {self.r("EIP"):x}'; u.emu_stop()
        fl = self.r('EFLAGS'); self.w('EFLAGS', (fl & ~1) | cf)

    def run(self, start=None, until=0xFFFFFFF0, count=0):
        self.stop = None
        try: self.u.emu_start(self.entry if start is None else start, until, count=count)
        except U.UcError as e: self.stop = f'{e} at {self.r("EIP"):x}'
        return self.stop


def main():
    tk = 0.0549254
    if sys.argv[1].startswith('tick='): tk = float(sys.argv.pop(1)[5:])
    p = Prog(sys.argv[1], ' '.join(sys.argv[2:])); print([(hex(o[0]), hex(o[1]), hex(o[2])) for o in p.obj], 'entry', hex(p.entry), 'esp', hex(p.esp))
    # the clock runs with the program: every question for the time takes it forward by a tick of the timer
    st = {'n': 0}
    def tick(u, no, _): p.t += tk * (no == 0x21 and (p.r('EAX') >> 8 & 255) == 0x2C)
    p.u.hook_add(U.UC_HOOK_INTR, tick)
    print(p.run(), 'eip', hex(p.r('EIP')), 'interrupts', p.n); print(p.out[-6000:])
    for k, v in p.files.items(): print('-----', k); print(v.decode('latin1')[-6000:])


if __name__ == '__main__': main()
