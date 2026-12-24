#!/usr/bin/env python3
"""test_snap.py [--tb <tb_ckpt> [--soc <tb_pc_soc> [--soc-only]]] [--keep <dir>]: the way from a stopped machine to a checkpoint, without Windows and without the board (tools/lab/guest/snap.c, sim/snap_ckpt.py,
sim/tb_ckpt.cpp, tools/lab/board/snap.py).

A small machine is built in memory: page tables, GDT and LDT at addresses that are only 4-byte aligned (as in Windows), a TSS, a program in ring 3 that keeps known values in all registers, in FS, in x87 and MMX,
and the block of SNAP.EXE with the code from snap.c.
  without --tb   the converter: registers and descriptors, the check of the memory, the note, the ROMs of the board; and the host's side: tools/lab/board/snap.py takes snapshots through tools/ku5_server.py from
                 the model of the FPGA in sim/test_ku5_server.py, with this machine as its memory (it answers the keys as snap.c does)
                 And, if there is a QEMU: the machine starts from a disk, is stopped by its own PIT and PIC, memory saved, F5 (the test in snap.c), memory saved, Esc, program to its end
  with --tb      in the RTL: the timer interrupt stops the program, snap.c's code saves, adds up, empties the caches (rtl/l1d_cache.sv, rtl/l2_uram_cache.sv) and says "ready"; the memory of the simulator at that
                 moment has to agree with the sums, and without the emptying it must not; from the checkpoint the program goes on to its end, directly and through the system's timer code
  with --soc     the same disk in the RTL of the whole PC (soc/sim/tb_pc_soc.cpp; make soc-build), in the place of the board: its memory goes through the model of the FPGA, the server and snap.py to the simulator,
                 which runs the test, too, and has to come to the same memory"""
import os, re, shutil, struct, subprocess, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import snap_ckpt as C
ROOT = C.ROOT; T = tempfile.mkdtemp(prefix='snapt'); MB = 1 << 20; NOTE = C.NOTE
PD, PT0, PT1, PTB, GDT, IDT, TSS, LDT, SYS, PROG, STACK0 = 0x200000, 0x201000, 0x202000, 0x203000, 0x204004, 0x205000, 0x206000, 0x20700C, 0x208000, 0x300000, 0x20A000
RESULT = [0x06bb73bb, 0x2cfcf436, 0x40d69471, 0x6de122d7]             # of the test in snap.c, from QEMU
BLK, LIN = 0x400000, 0xC1FE8000                                      # the block: physical; linear, across a border of 4 MB
USER = 0x400000                                                      # linear address of the program

PROGRAM = '''
bits 32
org 0x400000
        mov eax, ring0                  ; as r0() in snap.c: a program writes a gate into the interrupt table and uses it at once
        mov edx, eax
        and eax, 0xffff
        or eax, 0x280000
        and edx, 0xffff0000
        or edx, 0xee00
        mov ebx, [IDTA + 40]
        mov ecx, [IDTA + 44]
        mov [IDTA + 40], eax
        mov [IDTA + 44], edx
        int 5
        mov [IDTA + 40], ebx
        mov [IDTA + 44], ecx
        cmp eax, PDA
        jne bad
        mov ax, cs
        test al, 3
        jz bad
        fninit
        fldpi
        fld1
        mov ax, [sel_fs]
        mov fs, ax
        mov eax, 0x11111111
        mov ebx, 0x22222222
        mov ecx, 0x33333333
        mov edx, 0x44444444
        mov esi, 0x55555555
        mov edi, 0x66666666
        mov ebp, 0x77777777
.l:     cmp eax, 0x11111111
        jne bad
        cmp ebx, 0x22222222
        jne bad
        cmp ecx, 0x33333333
        jne bad
        cmp edx, 0x44444444
        jne bad
        cmp esi, 0x55555555
        jne bad
        cmp edi, 0x66666666
        jne bad
        cmp ebp, 0x77777777
        jne bad
        cmp esp, 0x4ffff0
        jne bad
        cmp dword [fs:4], 0xfeedbeef
        jne bad
        inc dword [count]
        inc dword [lines + 64]
        inc dword [lines + 4096 + 128]
        cmp dword [count], ROUNDS / 2   ; (whole PC: until now an interrupt of the disk was waiting)
        jne .n
        push eax
        mov al, 0xff
        out 0xa1, al
        pop eax
.n:
        cmp dword [count], ROUNDS
        jb .l
        fstp qword [t]
        fstp qword [t + 8]
        cmp dword [t + 4], 0x3ff00000
        jne bad
        cmp dword [t + 12], 0x400921fb
        jne bad
        cmp dword [t + 8], 0x54442d18
        jne bad
        cmp dword [lfb], 0              ; the frame buffer of the S3, if there is one: pages at 0, 2 and 3 MB, and of its registers
        je good
        mov eax, 0xa5a50000
        mov ecx, 1024
.w:     mov [0x600000 + ecx * 4 - 4], eax
        lea ebx, [eax + 0x11110000]
        mov [0x601000 + ecx * 4 - 4], ebx
        inc eax
        dec ecx
        jnz .w
        mov eax, 0xa5a50000
        mov ecx, 1024
.r:     cmp [0x600000 + ecx * 4 - 4], eax
        jne bad
        lea ebx, [eax + 0x11110000]
        cmp [0x601000 + ecx * 4 - 4], ebx
        jne bad
        inc eax
        dec ecx
        jnz .r
        mov eax, [0x602120]             ; from the display memory of the checkpoint
        cmp eax, [lfb]
        jne bad
        cmp dword [0x603118], 0x400     ; the engine is idle
        jne bad
        mov dx, 0x9ae8
        in ax, dx
        cmp ax, 0x400
        jne bad
good:   mov esi, ok
        jmp say
bad:    mov esi, wrong
say:    lodsb
        out 0xe9, al
        cmp al, 10
        jne say
        jmp $
ring0:  mov eax, cr3
        iretd
ok:     db "PROGRAM OK", 10
wrong:  db "PROGRAM WRONG", 10
sel_fs: dw 0x0f
        align 8
t:      dq 0, 0
        times 4088 - ($ - $$) db 0
count:  dd 0
lfb:    dd 0
lines:  times 8192 db 0x5a
'''
SYSTEM = '''
bits 32
org 0x208000
timer:  push eax                    ; the system's own timer code: end of the interrupt, back
        mov al, 0x20
        out 0x20, al
        inc dword [ticks]
        pop eax
        iretd
        times 64 - ($ - $$) db 0
fault:  mov esi, .t                 ; any exception
.l:     lodsb
        out 0xe9, al
        cmp al, 10
        jne .l
        cli
        hlt
.t:     db "FAULT", 10
        align 64
ticks:  dd 0
'''


def nasm(src):
    open(T + '/a.asm', 'w').write(src); subprocess.run(['nasm', '-f', 'bin', '-o', T + '/a.bin', T + '/a.asm'], check=True); return open(T + '/a.bin', 'rb').read()


def handler():
    """the code of snap.c between snap_code and snap_end, and the offsets of resume and of the jump"""
    subprocess.run(['i686-w64-mingw32-gcc', '-c', '-O1', '-march=i586', '-fno-stack-protector', '-w', '-o', T + '/s.o', ROOT + '/tools/lab/guest/snap.c'], check=True)
    y = {n: int(a, 16) for a, n in re.findall(r'^([0-9a-f]+) \w _(snap_\w+)', subprocess.run(['i686-w64-mingw32-nm', T + '/s.o'], check=True, capture_output=True, text=True).stdout, re.M)}
    subprocess.run(['i686-w64-mingw32-objcopy', '-O', 'binary', '-j', '.text', T + '/s.o', T + '/s.bin'], check=True); d = open(T + '/s.bin', 'rb').read(); return d[y['snap_code']:y['snap_end']], y['snap_resume'] - y['snap_code'], y['snap_jump'] - y['snap_code']


def seg(base, lim, access, flags): return struct.pack('<HHBBBB', lim & 0xFFFF, base & 0xFFFF, base >> 16 & 255, access, flags << 4 | lim >> 16, base >> 24)


def machine(rounds, mem=8, wash=4, arm=1):
    """the memory (16 MB) and the registers of the program at its beginning"""
    m = bytearray(16 * MB); p32 = lambda a, *v: struct.pack_into(f'<{len(v)}I', m, a, *v)
    for i in range(0x400, 0x600): m[i] = i * 7 & 255
    p32(PD, PT0 | 7, PT1 | 7); p32(PD + 4 * (LIN >> 22), PTB | 3, (PTB + 0x8000) | 3)                                       # (the second table of the block somewhere else)
    for i in range(1024): p32(PT0 + 4 * i, i << 12 | 7)
    for i in range(16): p32(PT1 + 4 * i, PROG + 4096 * i | 7)
    for i in range(0xF0, 0x100): p32(PT1 + 4 * i, 0x320000 + 4096 * (i - 0xF0) | 7)
    for i in range(40): k = (LIN >> 12 & 1023) + i; p32((PTB if k < 1024 else PTB + 0x8000) + 4 * (k & 1023), BLK + 4096 * i | 3)
    g = {0x08: seg(0, 0xFFFFF, 0xFA, 12), 0x10: seg(0, 0xFFFFF, 0xF2, 12), 0x18: seg(TSS, 0x67, 0x8B, 0), 0x28: seg(0, 0xFFFFF, 0x9B, 12), 0x30: seg(0, 0xFFFFF, 0x93, 12), 0xB8: seg(LDT, 0x2F, 0x82, 0)}
    for s, d in g.items(): m[GDT + s:GDT + s + 8] = d
    m[LDT + 8:LDT + 16] = seg(0x305000, 0x37, 0xF3, 4); p32(TSS + 4, STACK0, 0x30)                                           # selector 0Fh: the program's FS, 56 bytes
    c = nasm(SYSTEM); m[SYS:SYS + len(c)] = c; c = nasm(PROGRAM.replace('ROUNDS', str(rounds)).replace('IDTA', hex(IDT)).replace('PDA', hex(PD))); m[PROG:PROG + len(c)] = c; p32(0x305004, 0xFEEDBEEF)
    gate = lambda v, a: p32(IDT + 8 * v, 0x280000 | a & 0xFFFF, a & 0xFFFF0000 | 0x8E00)
    for v in range(32): gate(v, SYS + 64)
    code, res, jmp = handler(); gate(0x50, LIN + 0x2000); code = bytearray(code); struct.pack_into('<I', code, jmp + 1, SYS - (LIN + 0x2000 + jmp + 5) & 0xFFFFFFFF); m[BLK + 0x2000:BLK + 0x2000 + len(code)] = code
    f = lambda n, v: p32(BLK + C.F[n], v); m[BLK:BLK + 16] = b'KU5P-SNAPSHOT-1\0'                                          # as setup0 in snap.c
    for n, v in dict(SELF=LIN, PHYS=BLK, PAGES=40, MEM=mem, LO=0x400000, HI=0x7FFFFFFF, NOTFS=0x243F, WAIT=300, WASH=wash, SUMS=1, ARM=arm, RESUME=LIN + 0x2000 + res, PDIR=BLK + 0x3000, WFROM=80 * MB).items(): f(n, v)
    m[BLK + C.F['PIC'] + 6] = 0x50; p32(BLK + 0x4000, *(i << 12 | 0x63 for i in range(32 * 1024))); p32(BLK + 0x3000, *(BLK + (4 + i) * 4096 | 0x63 for i in range(32)))
    k = LIN >> 12 & 1023; p32(BLK + 36 * 4096 + 4 * k, *(BLK + 4096 * i | 0x63 for i in range(40))); p32(BLK + 0x3000 + 4 * (LIN >> 22), BLK + 36 * 4096 | 0x63, BLK + 37 * 4096 | 0x63)
    flat = lambda n, s, a: f'{n} {s:x} 0 fffff {a:x}\n'
    r = f'eip {USER:x}\nesp 4ffff0\neflags 3202\ncr0 80000013\ncr3 {PD:x}\nfcw 37f\ngdt {GDT:x} bf\nidt {IDT:x} 2ff\n' + flat('cs', 0x0B, 0xAFC0) + ''.join(flat(n, 0x13, 0x2FC0) for n in ('es', 'ss', 'ds')) + f'fs 0 0 0 0\ngs 0 0 0 0\nldt b8 {LDT:x} 2f 2100\ntr 18 {TSS:x} 67 b100\npic0 0 fe 0 50\npic1 0 ff 0 58\npit 200\n'
    return m, r


def expect(s, title):
    """what the converter must have found out about this machine"""
    R = dict(l.split(' ', 1) for l in s.regs().split('\n')[1:] if l); fr = {n: s.reg(n) for n in ('EAX', 'EBX', 'ECX', 'EDX', 'ESI', 'EDI', 'EBP', 'ESP')}
    assert fr == dict(EAX=0x11111111, EBX=0x22222222, ECX=0x33333333, EDX=0x44444444, ESI=0x55555555, EDI=0x66666666, EBP=0x77777777, ESP=0x4FFFF0), fr
    assert s.reg('CS') & 0xFFFF == 0x0B and s.reg('SS') & 0xFFFF == 0x13 and s.reg('DS') & 0xFFFF == 0x13 and s.reg('FS') & 0xFFFF == 0x0F and 0x400000 <= s.reg('EIP') < 0x400200, title
    W = dict(eip=f'{s.u("RESUME"):x}', ebx=f'{LIN:x}', cr3=f'{PD:x}', gdt=f'{GDT:x} bf', idt=f'{IDT:x} 2ff', cs='28 0 fffff b9e0', ss='30 0 fffff 39e0', ds='30 0 fffff 39e0', fs='f 305000 37 3fa0', gs='0 0 0 0', ldt=f'b8 {LDT:x} 2f 2100', tr=f'18 {TSS:x} 67 b120')
    bad = {k: (R[k], v) for k, v in W.items() if R[k] != v}; assert not bad, bad


def fake(m, seq=1, res=0):
    """what snap.c's code leaves behind, made here: for the tests without the RTL"""
    f = lambda n, v, k=0: struct.pack_into('<I', m, BLK + C.F[n] + 4 * k, v)
    for i, v in enumerate((0, 0x0F, 0x13, 0x13, 0x66666666, 0x55555555, 0x77777777, 0, 0x22222222, 0x44444444, 0x33333333, 0x11111111, 0x400050, 0x0B, 0x3202, 0x4FFFF0, 0x13)): f('FRAME', v, i)
    for n, v in dict(SEQ=seq, STATE=2, CR0=0x80000013, CR3=PD, CR2=0x1234, RESULT=res).items(): f(n, v)
    struct.pack_into('<HI', m, BLK + C.F['GDTR'], 0xBF, GDT); struct.pack_into('<HI', m, BLK + C.F['IDTR'], 0x2FF, IDT); struct.pack_into('<HHHH', m, BLK + C.F['LDTR'], 0xB8, 0x18, 0x28, 0x30); m[BLK + C.F['PIC']:BLK + C.F['PIC'] + 7] = bytes((1, 1, 0xFE, 0, 0, 0xFF, 0x50))
    f('PIT', 0x4A9, 1); f('VGAID', 0x88115333); f('VGABAR', 0xE0000000)
    for mb in range(8):
        w = [w for p in range(256 * mb, 256 * mb + 256) if not (0xA0 <= p < 0x100 or BLK >> 12 <= p < (BLK >> 12) + 40) for w in struct.unpack_from('<1024I', m, p << 12)]; f('SUM', sum(w[0::2]) & 0xFFFFFFFF, 2 * mb); f('SUM', sum(w[1::2]) & 0xFFFFFFFF, 2 * mb + 1)
    m[BLK + C.F['OLDNOTE']:BLK + C.F['OLDNOTE'] + 16] = m[0x4F0:0x500]; struct.pack_into('<4sIII', m, 0x4F0, b'SNAP', BLK, seq, 2); return m


def converter():
    m, _ = machine(1000); old = bytes(m[0x4F0:0x500]); m = fake(m); s, w = C.convert(bytearray(m), T + '/x', board=True); assert w == []; expect(s, 'converter'); d = open(T + '/x.ram', 'rb').read(); t = open(T + '/x.regs').read()
    assert d[0x4F0:0x500] == old, 'note'; assert d[0xC0000:0xC0002] == b'\x55\xAA' and d[0xFFFF0] == 0xEA and d[0xB0000:0xB0004] == b'\xFF' * 4, 'ROMs'; assert 'lfb e0000000 4\nvga 88115333\n' in t and '\npit 4a9\n' in t and '\npic0 1 fe 1 50\npic1 0 ff 0 58\n' in t, t
    assert C.Snap(bytearray(d), BLK).u('MODE') == 1 and C.Snap(m).u('MODE') == 0; C.convert(bytearray(m), T + '/y', windows=True, test=True); assert C.Snap(bytearray(open(T + '/y.ram', 'rb').read()), BLK).u('MODE') == 2
    for a in (0x500, 0x305010, 8 * MB - 1, BLK - 1, BLK + 40 * 4096):                                  # one wrong bit anywhere
        x = bytearray(m); x[a] ^= 4
        try: C.convert(x, T + '/z'); raise AssertionError(f'a wrong byte at {a:x} was not noticed')
        except ValueError as e: assert f'[{a >> 20}]' in str(e), e
    for a in (0x4F0, BLK):                                                                             # no note, no block
        x = bytearray(m); x[a] ^= 4
        try: C.Snap(x); raise AssertionError('not noticed')
        except ValueError: pass
    x = bytearray(m); g = 0x20FF44; x[g:g + 0xBC] = x[GDT:GDT + 0xBC]; x[0x212000:0x212004] = x[GDT + 0xBC:GDT + 0xC0]                 # selector B8h (LDT) across two pages that do not follow each other in memory
    struct.pack_into('<HI', x, BLK + C.F['GDTR'], 0xBF, g); struct.pack_into('<I', x, PT0 + 4 * 0x210, 0x212007); s = C.Snap(x); assert s.desc(0xB8) == (0xB8, LDT, 0x2F, 0x2100) and s.desc(0x0F)[1] == 0x305000, s.desc(0xB8)
    r, x, y = C.compare(bytearray(m), bytearray(m)); assert r == [] and x == y; x = bytearray(m); x[0x305010] ^= 1; x[BLK + 0x5000] ^= 1; assert C.compare(bytearray(m), x)[0] == [0x305010]
    print('PASS converter: registers, descriptors through page tables (GDT, LDT), note, ROMs, one wrong bit in the memory is noticed')


class Host:
    """snap.py - tools/ku5_server.py - model of the FPGA (sim/test_ku5_server.py), whose memory is that of a machine with SNAP.EXE: on(code) is called for every key it knows that has been released"""
    def __init__(s, vram):
        import test_ku5_server as S
        s.S = S; s.F = S.Fpga(S.P); shutil.rmtree(S.T, ignore_errors=True); S.T = T; s.vram = vram; s.n = 0; s.keys = []; s.on = lambda k: None; open(T + '/disk.img', 'wb').write(bytes(4 * MB)); s.ram(b''); os.environ.setdefault('KU5_LOOKS', '256'); s.p = S.start(T + '/disk.img', '--no-preload'); S.linked(s.F)      # (the model has no queue that could overflow: fewer rounds on a busy computer)
    def ram(s, m): F = s.F; F.ram = bytearray(132 * MB); F.ram[:len(m)] = m; F.ram[128 * MB:] = s.vram
    def snap(s, *a):
        """runs snap.py; returns its exit code and what it says"""
        e = dict(os.environ, KU5_WEB=str(s.S.W), KU5_LAB=T + '/lab'); p = subprocess.Popen([sys.executable, '-B', ROOT + '/tools/lab/board/snap.py', *a], stdout=open(T + '/snap.out', 'w'), stderr=subprocess.STDOUT, env=e)
        while p.poll() is None:
            s.F.poll(0.001); k = b''.join(d[8:8 + d[6]] for d in s.F.input[s.n:]); s.n = len(s.F.input)
            for x in re.findall(rb'\xf0[\x7e\x03\x76]', k): s.keys.append(x[1]); s.on(x[1])
        assert s.p.poll() is None, f'the server has ended ({s.p.returncode}): {open(T + "/log").read()[-3000:]}\n{open(T + "/snap.out").read()}'; return p.returncode, open(T + '/snap.out').read()
    def end(s): s.S.stop(s.p); s.F.k.close()


def host():
    """snapshots of a machine that is only made up"""
    clean, _ = machine(1000); H = Host(vram := os.urandom(4 * MB)); F = H.F; H.ram(clean); m = lambda seq, res=0: fake(bytearray(clean), seq, res)
    try:
        c, o = H.snap('go'); assert c == 0 and 'no machine is waiting' in o, o; H.on = lambda k: H.ram({0x7E: m(1), 3: m(2, 0x1234)}.get(k, clean))
        F.loss = 0.002; t = time.monotonic(); c, o = H.snap('take', 'syn', '--key', '--test'); t = time.monotonic() - t; F.loss = 0; L = T + '/lab/ck/syn'; assert c == 0 and 'PASS every megabyte' in o and 'the machine goes on' in o, o; assert H.keys == [0x7E, 0x03, 0x76], H.keys
        s = C.Snap(bytearray(open(L + '.ram', 'rb').read()), BLK); assert s.wrong() == [] and s.u('MODE') == 1 and open(L + '.vram', 'rb').read() == vram; expect(s, 'host'); assert C.Snap(bytearray(open(L + '_t.ram', 'rb').read()), BLK).u('MODE') == 3
        r, x, y = C.compare(bytearray(m(1)), bytearray(open(L + '_t.after', 'rb').read())); assert r == [] and x == [0] * 4 and y == [0x1234, 0, 0, 0], (r[:5], x, y)
        print(f'PASS host: snap.py through the server with lost packets: key, memory, test, memory, go on, files ({t:.0f} s)')
        H.ram(m(1)); F.ram[0x305011] ^= 8; H.keys.clear(); c, o = H.snap('take', 'bad'); assert c and 'NOT GOOD: megabytes [3]' in o and H.keys == [0x76] and not os.path.exists(T + '/lab/ck/bad.ram'), (H.keys, o)
        H.ram(m(1)); struct.pack_into('<I', F.ram, BLK + C.F['SEQ'], 0); c, o = H.snap('take', 'bad'); assert c and 'did not reach the DDR4' in o and 'the machine goes on' in o, o
        H.ram(m(1)); c, o = H.snap('take', 'hold', '--hold'); assert c == 0 and 'goes on' not in o and bytes(F.ram[NOTE:NOTE + 4]) == b'SNAP', o; c, o = H.snap('go'); assert c == 0 and 'the machine goes on' in o, o
        c, o = H.snap('take', 'none', '--wait', '1'); assert c and 'is SNAP.EXE resident' in o, o; print('PASS host: a wrong byte, a block that is not there yet, --hold, nobody who answers')
    finally: H.end()
    r = subprocess.run([sys.executable, '-B', ROOT + '/tools/lab/board/snap.py', 'go'], capture_output=True, text=True, env=dict(os.environ, KU5_WEB=str(H.S.W))); assert r.returncode and f'no server at port {H.S.W}' in r.stderr, r.stdout + r.stderr


def rtl(tb):
    def run(name, dump=None, n=40000000, more=()):
        c = ['nice', '-n', '15', tb, '--ram', f'{T}/{name}.ram', '--regs', f'{T}/{name}.regs', '--warm', '0', '--insns', str(n), '--quiet', *(['--dump-ram', dump] if dump else []), *more]; r = subprocess.run(c, capture_output=True, text=True); return r.stdout + r.stderr
    def put(name, m, r): open(f'{T}/{name}.ram', 'wb').write(m); open(f'{T}/{name}.regs', 'w').write(r)
    put('a', *machine(30000, mem=5)); o = run('a', dump=T + '/a.mem'); assert 'E9: SNAP ready 00000001 00400000' in o, o; d = bytearray(open(T + '/a.mem', 'rb').read()); s2 = C.Snap(bytearray(d)); s2.undo(); w = s2.wrong(); assert w == [], f'megabytes {w} of the memory are not what the processor saw'
    expect(s2, 'RTL'); print('PASS RTL: stopped in the program by the timer interrupt, registers saved, all modified lines in the memory;', re.search(r'after (\d+) instructions, (\d+) cycles', o)[0])
    put('b', *machine(30000, mem=5, wash=0)); o = run('b', dump=T + '/b.mem'); assert 'SNAP ready' in o, o; s2 = C.Snap(bytearray(open(T + '/b.mem', 'rb').read()), BLK); s2.undo(); w = s2.wrong(); assert w != [], 'without emptying the caches nothing is missing: the check is blind'
    print('PASS RTL: without emptying the caches the check says so:', 'not even the sums are there' if w is None else f'megabytes {w}')
    for win in (False, True):
        C.convert(bytearray(d), T + '/c', windows=win); o = run('c', n=1500000); assert 'E9: PROGRAM OK' in o and 'WRONG' not in o and 'FAULT' not in o, o; print('PASS RTL: from the checkpoint the program goes on to its end,', "through the system's timer code" if win else 'directly')
    x = bytearray(d); struct.pack_into('<II', x, BLK + C.F['VGAID'], 0x88115333, 0xE0000000); C.convert(x, T + '/c', board=True); v = bytearray(4 * MB); struct.pack_into('<I', v, 3 * MB + 0x120, 0xFEED1234); open(T + '/v', 'wb').write(v)      # as from the board: S3 with 4 MB
    with open(T + '/c.ram', 'r+b') as f: f.seek(PT1 + 4 * 0x200); f.write(struct.pack('<4I', *(0xE0000007 + i for i in (0, 2 * MB, 3 * MB, 0x1008000)))); f.seek(PROG + 4088); f.write(struct.pack('<II', 30000 - 100, 0xFEED1234))                  # (near the end)
    o = run('c', n=60000, more=['--vram', T + '/v']); assert 'E9: PROGRAM OK' in o, o; o = run('c', n=60000); assert 'E9: PROGRAM WRONG' in o, o; os.rename(T + '/v', T + '/c.vram'); o = run('c', n=60000); assert 'E9: PROGRAM OK' in o, o; print('PASS RTL: frame buffer of 4 MB where the board has it, with the contents of the display memory, engine idle')


BOOT = '''
bits 16
org 0x7c00
        cli
        xor ax, ax
        mov ds, ax
        mov es, ax
        mov ss, ax
        mov sp, 0x7000
        mov ax, 0x0203                  ; the rest of this program
        mov cx, 2
        mov dx, 0x80
        mov bx, 0x7e00
        sti
        int 0x13
        cli
        jc $
        in al, 0x92
        or al, 2
        and al, 0xfe
        out 0x92, al
        lgdt [flat]
        mov eax, cr0
        or al, 1
        mov cr0, eax
        jmp dword 8:pm
gdt:    dq 0, 0x00CF9B000000FFFF, 0x00CF93000000FFFF
flat:   dw 23
        dd gdt
        times 510 - ($ - $$) db 0
        dw 0xaa55
bits 32
pm:     mov ax, 16
        mov ds, ax
        mov es, ax
        mov ss, ax
        mov esp, 0x7000
        cld
        mov esi, table
next:   mov ebx, [esi]                  ; sector, number of sectors (up to 256), address
        mov ecx, [esi + 4]
        mov edi, [esi + 8]
        add esi, 12
        jecxz loaded
        mov dx, 0x1f7
.busy:  in al, dx
        test al, 0x80
        jnz .busy
        mov dl, 0xf2
        mov al, cl
        out dx, al
        inc edx
        mov eax, ebx
        out dx, al
        inc edx
        shr eax, 8
        out dx, al
        inc edx
        shr eax, 8
        out dx, al
        inc edx
        mov al, 0xe0
        out dx, al
        inc edx
        mov al, 0x20
        out dx, al
.sec:   mov dl, 0xf7
.drq:   in al, dx
        and al, 0x88
        cmp al, 8
        jne .drq
        mov dl, 0xf0
        push ecx
        mov ecx, 128
        rep insd
        pop ecx
        dec ecx
        jnz .sec
        jmp next
loaded: mov al, 0x11                    ; both PICs as Windows has them: vectors 50h and 58h; only the timer may come
        out 0x20, al
        out 0xa0, al
        mov al, 0x50
        out 0x21, al
        mov al, 0x58
        out 0xa1, al
        mov al, 4
        out 0x21, al
        mov al, 2
        out 0xa1, al
        mov al, 1
        out 0x21, al
        out 0xa1, al
        mov al, 0xfe
        out 0x21, al
        mov al, 0xff
        out 0xa1, al
        mov dx, 0x1f6                   ; a command whose interrupt nobody takes: its data are read, but not the status that would end it. The first controller does not let it through
        mov al, 0xe0
        out dx, al
        inc edx
        mov al, 0xec
        out dx, al
        mov dx, 0x3f6
.id:    in al, dx
        and al, 0x88
        cmp al, 8
        jne .id
        mov dx, 0x1f0
        mov ecx, 256
.idr:   in ax, dx
        dec ecx
        jnz .idr
        mov al, 0xbf
        out 0xa1, al
        mov al, 0x34
        out 0x43, al
        mov al, PERIOD & 255
        out 0x40, al
        mov al, PERIOD >> 8
        out 0x40, al
        and byte [GDTA + 0x18 + 5], 0xfd        ; LTR wants a TSS that is not busy
        lgdt [gd]
        lidt [id]
        mov eax, PDA
        mov cr3, eax
        mov eax, 0x80000013
        mov cr0, eax
        jmp 0x28:.on
.on:    mov ax, 0x30
        mov ss, ax
        mov esp, STACKA
        mov ax, 0xb8
        lldt ax
        mov ax, 0x18
        ltr ax
        mov ax, 0x13
        mov ds, ax
        mov es, ax
        xor eax, eax
        mov fs, ax
        mov gs, ax
        push dword 0x13
        push dword 0x4ffff0
        push dword 0x3202
        push dword 0x0b
        push dword 0x400000
        iretd
gd:     dw 0xbf
        dd GDTA
id:     dw 0x2ff
        dd IDTA
        align 4
table:  dd TABLE
        times 2048 - ($ - $$) db 0
'''


def disk(per, rounds):
    """the machine on a disk, behind BOOT; per: period of the timer"""
    m, _ = machine(rounds, mem=5); used = [0x400] + [a for a in range(0x100000, len(m), 512) if any(m[a:a + 512])]; R = []; d = bytearray(); t = []
    for a in used:                                                       # runs of sectors
        if R and a == R[-1][0] + 512 * R[-1][1] and R[-1][1] < 256: R[-1][1] += 1
        else: R.append([a, 1])
    for a, n in R: t += [4 + len(d) // 512, n, a]; d += m[a:a + 512 * n]
    b = nasm(BOOT.replace('PERIOD', str(per)).replace('GDTA', hex(GDT)).replace('IDTA', hex(IDT)).replace('PDA', hex(PD)).replace('STACKA', hex(STACK0)).replace('TABLE', ', '.join(map(str, t + [0, 0, 0])))); assert len(b) == 2048
    open(T + '/disk.img', 'wb').write((b + d).ljust(4 * MB, b'\0'))


def pc(title, per, rounds, vga):
    """what has to be in the memory of a whole PC at its two stops (files s1.mem, s2.mem)"""
    m = [bytearray(open(f'{T}/s{i}.mem', 'rb').read()) for i in (1, 2)]; S = [C.Snap(bytearray(x)) for x in m]; [x.undo() for x in S]; s = S[0]; assert [x.wrong() for x in S] == [[], []], [x.wrong() for x in S]; assert [x.u('SEQ') for x in S] == [1, 2]
    expect(s, title); v = [s.b('PIC', i) for i in range(7)]; n, = struct.unpack_from('<I', s.m, PROG + 4088); assert v[1:] == [1, 0xFE, 0x40, 0, 0xFF, 0x50] and n >= rounds // 2 and s.u('TRIES') > 1, (v, n, s.u('TRIES'))        # not before the program had masked the disk's interrupt
    assert s.b('PIT') & 0x3F == 0x34 and abs(s.u('PIT', 1) - per) < 16, (s.b('PIT'), s.u('PIT', 1)); assert s.u('VGAID') == vga and s.u('VGABAR') >= 0x80000000, (hex(s.u('VGAID')), hex(s.u('VGABAR')))
    assert s.m[s.p + C.F['CMOS'] + 0x0D] & 0x80 and s.reg('EFLAGS') & 0x200; r = [S[1].u('RESULT', i) for i in range(4)]; assert r == RESULT, [hex(x) for x in r]; print(f'PASS {title}: stopped by its own timer at interrupt {s.u("TRIES")}, after the disk\'s, F5, Esc, program to its end; {s.text()}'); return m


def qemu():
    """the whole PC in QEMU"""
    import json, socket
    per, rounds = 2469, 6000000; disk(per, rounds); p = subprocess.Popen(['nice', '-n', '15', 'qemu-system-i386', '-name', 'snapt', '-cpu', 'pentium2,-apic', '-m', '128', '-drive', f'file={T}/disk.img,format=raw,if=ide', '-vga', 'std', '-nic', 'none', '-display', 'none', '-debugcon', f'file:{T}/e9.txt', '-qmp', f'unix:{T}/q,server,nowait'],
                                                stdout=subprocess.DEVNULL, stderr=open(T + '/qemu.log', 'w')); e9 = lambda: open(T + '/e9.txt', errors='replace').read() if os.path.exists(T + '/e9.txt') else ''

    def upto(f, what):
        e = time.monotonic() + 900                                       # (a busy computer)
        while not f(): assert time.monotonic() < e and p.poll() is None, f'{what} did not come: {e9()} {open(T + "/qemu.log").read()}'; time.sleep(0.1)

    def q(ex, **a):
        k.write((json.dumps({'execute': ex, 'arguments': a}) + '\n').encode())
        while True:
            r = json.loads(k.readline())
            if 'return' in r: return r['return']
            assert 'error' not in r, r
    try:
        upto(lambda: os.path.exists(T + '/q'), 'QEMU'); c = socket.socket(socket.AF_UNIX); c.connect(T + '/q'); k = c.makefile('rwb', buffering=0); k.readline(); q('qmp_capabilities')
        for i, key in ((1, 'f5'), (2, 'esc')): upto(lambda: f'SNAP ready {i:08x} 00400000\n' in e9(), f'snapshot {i}'); q('pmemsave', val=0, size=128 * MB, filename=f'{T}/s{i}.mem'); q('human-monitor-command', **{'command-line': f'sendkey {key} 100'})
        upto(lambda: 'PROGRAM' in e9(), 'the end of the program'); time.sleep(0.2); assert 'PROGRAM OK\n' in e9() and 'FAULT' not in e9(), e9()
    finally: p.kill(); p.wait(); [os.unlink(T + '/q') for _ in (1,) if os.path.exists(T + '/q')]
    pc('whole PC in QEMU', per, rounds, 0x11111234)


def soc(tb_soc, tb):
    """the whole PC in the RTL, in the place of the board"""
    per, rounds = 2469, 100000; disk(per, rounds)
    with open(T + '/soc.log', 'w') as f:
        subprocess.run(['nice', '-n', '15', tb_soc, '--disk', T + '/disk.img', '--max-cycles', '60000000', '--no-post', '--report-every', '2000000', '--at', 'SNAP ready 00000001 00400000', T + '/s1.mem', '03f003',
                        '--at', 'SNAP ready 00000002 00400000', T + '/s2.mem', '76f076', '--stop-on', 'PROGRAM OK'], stdout=f, stderr=subprocess.STDOUT)
    o = open(T + '/soc.log').read(); assert '[CON] PROGRAM OK' in o and 'FAULT' not in o and o.count('[RAM] written') == 2, o[-3000:]; m1, m2 = pc('whole PC in the RTL', per, rounds, 0x88115333)
    H = Host(bytes(4 * MB)); m0 = bytearray(m1); C.Snap(m0).undo(); H.ram(m0); H.on = lambda k: H.ram({0x7E: m1, 3: m2}.get(k, m0))                          # and now as with the board: through the server
    try: c, o = H.snap('take', 'pc', '--key', '--sim', tb)
    finally: H.end()
    assert c == 0 and 'PASS after the test board and simulator have the same memory' in o, o; print('PASS whole PC in the RTL - server - snap.py - tb_ckpt:', o.strip().split('\n')[-1][5:])
    C.convert(bytearray(m1), T + '/v', board=True); r = subprocess.run(['nice', '-n', '15', tb, '--ram', T + '/v.ram', '--regs', T + '/v.regs', '--warm', '0', '--insns', '3000000', '--quiet'], capture_output=True, text=True); assert 'E9: PROGRAM OK' in r.stdout, r.stdout; print('PASS whole PC in the RTL: from its memory the program goes on to its end in tb_ckpt')


if __name__ == '__main__':
    sys.stdout.reconfigure(line_buffering=True)
    try:
        if '--soc-only' not in sys.argv:
            converter(); host()
            if shutil.which('qemu-system-i386'): qemu()
        arg = lambda n: os.path.abspath(sys.argv[sys.argv.index(n) + 1]) if n in sys.argv else None
        if arg('--tb') and '--soc-only' not in sys.argv: rtl(arg('--tb'))
        if arg('--soc'): soc(arg('--soc'), arg('--tb'))
    finally:
        if '--keep' in sys.argv: shutil.copytree(T, sys.argv[sys.argv.index('--keep') + 1], dirs_exist_ok=True)
        shutil.rmtree(T)
    print('test_snap: PASS')
