#!/usr/bin/env python3
"""What Windows NT 5.x (2000, XP; ReactOS) does with processor and chipset and Windows 98 never does (docs/research/win2000-xp.md): 4 MB pages switched on while paging is
on, global pages (CR4.PGE), CR0.WP with the IDT in a read-only page, INT 2Eh from ring 3, the calibration of the HAL with the real time clock (IRQ8, 8 Hz).
  python3 sim/test_nt5.py [name ...]      (sim/tb_k62 has to be built: make build)"""
import os, random, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")
if ROOT + '/sim' not in sys.path: sys.path.insert(0, ROOT + '/sim')
from test_paging_m13 import PG_HELPERS                      # memory: PD 40000h, PT0 41000h (identity, 4 MB), PT2 42000h (800000h), IDT 20000h, TSS 21000h

PF = r"""
isr_pf:                             ; no page fault is expected
    mov eax, 0x0BAD000E
    mov ebx, cr2
    mov ecx, [esp]
    EXIT_OK
"""


def run(asm, want, max_cycles=400000):
    """runs a program and compares the registers; returns all of them"""
    with tempfile.TemporaryDirectory() as td:
        a, b = os.path.join(td, 'a.asm'), os.path.join(td, 'a.bin'); open(a, 'w').write(PG_HELPERS + asm + '\nSTD_GDT_DATA\n')
        r = subprocess.run(['nasm', '-f', 'bin', a, '-o', b], capture_output=True, text=True); assert r.returncode == 0, r.stderr[:2000]
        r = subprocess.run([TB, '--sys-mode', '--mode16', '--bin', b, '--load', '1000', '--entry', '1000', '--esp', '7000', '--ddr-lat', '4', '--max-cycles', str(max_cycles)], capture_output=True, text=True)
    o = r.stdout + r.stderr; assert r.returncode == 0 and 'STATUS=HALT' in o, o[-1500:]
    g = {k: int(v, 16) for k, v in (t.split('=') for t in re.search(r'REGS\s+(.*)', o)[1].split())}
    bad = {k: f'{g[k]:08x}, not {v:08x}' for k, v in want.items() if g[k] != v}; assert not bad, f'{bad} (all: { {k: hex(v) for k, v in g.items()} })'
    return g


def test_switch_to_large_pages():
    """the way of the NT kernel to 4 MB pages: an identity map, paging off, CR4.PSE, paging on, back; then it runs from a 4 MB page, with CR0.WP and CR0.NE"""
    run(r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf
    mov dword [0x40000 + 0x200*4], 0x00041003   ; the kernel at 80000000h, still in 4 KB pages
    mov edi, 0x44000
    mov ecx, 1024
    xor eax, eax
    rep stosd
    mov dword [0x44000], 0x00041007
    mov dword [0x44000 + 0x200*4], 0x00041003
    mov eax, cr0
    or  eax, 0x80010022
    mov cr0, eax
    mov eax, 0x80000000 + high
    jmp eax
high:
    pushfd
    cli
    mov edx, cr3
    mov ecx, 0x44000
    mov cr3, ecx
    mov eax, ident
    jmp eax
ident:
    mov eax, cr0
    and eax, 0x7FFFFFFF
    mov cr0, eax
    jmp short $+2
    mov ecx, cr4
    or  ecx, 0x10
    mov cr4, ecx
    or  eax, 0x80000000
    mov cr0, eax
    mov eax, 0x80000000 + virt
    jmp eax
virt:
    mov cr3, edx
    popfd
    mov dword [0x40000 + 0x200*4], 0x00000083   ; the same code from a 4 MB page
    mov eax, cr3
    mov cr3, eax
    mov dword [0x80050000], 0x5A5A1234
    mov ebx, [0x00050000]
    mov ecx, [0x40000 + 0x200*4]
    mov edx, cr4
    mov esi, cr0
    mov eax, 0x600D0001
    EXIT_OK
""" + PF, dict(eax=0x600D0001, ebx=0x5A5A1234, ecx=0xE3, edx=0x10, esi=0x80010033))


def test_global_pages():
    """CR4.PGE, 4 KB pages: CR3 drops the others, INVLPG and the switch of CR4.PGE drop the global ones, too"""
    run(r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf
    mov dword [0x50000], 0x11111111
    mov dword [0x60000], 0x22222222
    mov dword [0x42000], 0x00050103
    mov dword [0x42004], 0x00050003
    ENABLE_PAGING
    mov eax, cr4
    or  eax, 0x80
    mov cr4, eax
    mov eax, [0x800000]
    mov eax, [0x801000]
    mov dword [0x42000], 0x00060103
    mov dword [0x42004], 0x00060003
    mov eax, cr3
    mov cr3, eax
    mov ebx, [0x800000]             ; the old page (kept) or the new one: both are allowed
    mov ecx, [0x801000]
    invlpg [0x800000]
    mov edx, [0x800000]
    mov dword [0x42000], 0x00050103
    mov eax, cr4
    and eax, 0xFFFFFF7F
    mov cr4, eax
    or  eax, 0x80
    mov cr4, eax
    mov esi, [0x800000]
    mov dword [0x42000], 0x00060103 ; the same with a write of CR3 before it
    mov eax, cr3
    mov cr3, eax
    mov eax, cr4
    xor eax, 0x80
    mov cr4, eax
    mov edi, [0x800000]
    mov eax, 0x600D0002
    EXIT_OK
""" + PF, dict(eax=0x600D0002, ecx=0x22222222, edx=0x22222222, esi=0x11111111, edi=0x22222222))


def test_idt_read_only():
    """the IDT in a read-only page of the supervisor (what NT does for a Pentium), CR0.WP = 1; from ring 3: INT 2Eh, and #UD for C4 C4 (its call into the monitor),
    SYSENTER, LOCK CMPXCHG8B EAX, FXSAVE"""
    run(r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_end
    SET_IDT 6, isr_ud
    SET_IDT 0x2E, isr_2e
    mov word [0x20000 + 0x2E*8 + 4], 0xEE00
    mov dword [0x21004], 0x00027000
    mov word  [0x21008], 0x0010
    mov dword [0x41000 + 0x20*4], 0x00020001
    mov ax, 0x28
    ltr ax
    mov eax, cr0
    or  eax, 0x80010020
    mov cr0, eax
    xor esi, esi
    xor edi, edi
    push dword 0x23
    push dword 0x2B000
    push dword 0x202
    push dword 0x1B
    push dword ring3
    iretd
ring3:
    mov ax, 0x23
    mov ds, ax
    mov es, ax
    mov ecx, 100
.l: mov eax, 0x1234
    int 0x2E
    add edi, eax
    dec ecx
    jnz .l
    db 0xC4, 0xC4, 0x12, 0x90
    db 0x0F, 0x34, 0x90, 0x90
    db 0xF0, 0x0F, 0xC7, 0xC8
    db 0x0F, 0xAE, 0x04, 0x24
    mov eax, [0x00B03000]           ; not present: the end
    jmp $
isr_2e:
    inc eax
    iretd
isr_ud:
    inc esi
    add dword [esp], 4
    iretd
isr_end:
    mov ebx, cr2
    mov ecx, [esp]
    mov eax, 0x600D0004
    EXIT_OK
""", dict(eax=0x600D0004, ebx=0xB03000, ecx=4, esi=4, edi=0x1235 * 100))


def test_large_page_invalidation():
    """one INVLPG for any address of a 4 MB page drops all of it, global or not, although it lies in many sets of the TLB. When a range goes from 4 KB pages to a 4 MB page,
    the first access to the page of the INVLPG retires the other small pages, too (more than the manual promises; test_w18), also with another 4 MB page in use already"""
    T = []; A = (0, 1, 2, 77, 512, 1023)
    def pages(base, v): T.extend(f'    cmp dword [{base + p * 4096 + 16:#x}], {v(p):#x}\n    mov edx, {len(T) + i}\n    jne near fail' for i, p in enumerate(A))
    for L in (1, 2, 3): T.extend(f'    mov dword [{L * 0x400000 + p * 4096 + 16:#x}], {0x7E000000 + (L << 12) + p:#x}' for p in A)
    T.extend(f'    mov dword [{0x100000 + i * 4096 + 16:#x}], {0x5A000000 + i:#x}' for i in range(len(A)))
    T.append('    mov eax, cr4\n    or eax, 0x90\n    mov cr4, eax\n    mov eax, cr0\n    or eax, 0x80010000\n    mov cr0, eax')
    big = lambda L: lambda p: 0x7E000000 + (L << 12) + p
    small = lambda p: 0x5A000000 + A.index(p)
    for g in (0, 0x100):                                                                             # two ranges: 10000000h (PDE 64), 10400000h (PDE 65, page table 44000h)
        T.append(f'    mov dword [0x40000 + 64*4], {0x400083 + g:#x}\n    invlpg [0x10000000]'); pages(0x10000000, big(1))
        for i, p in enumerate(A): T.append(f'    mov dword [{0x44000 + p * 4:#x}], {0x100003 + g + i * 4096:#x}')
        T.append(f'    mov dword [0x40000 + 65*4], 0x44003\n    mov eax, cr4\n    xor eax, 0x80\n    mov cr4, eax\n    xor eax, 0x80\n    mov cr4, eax'); pages(0x10400000, small); pages(0x10000000, big(1))
        T.append(f'    mov dword [0x40000 + 65*4], {0x800083 + g:#x}\n    invlpg [0x10400000]'); pages(0x10400000, big(2)); pages(0x10000000, big(1))      # small -> large
        T.append(f'    mov dword [0x40000 + 64*4], {0xC00083 + g:#x}\n    invlpg [0x1004D123]'); pages(0x10000000, big(3)); pages(0x10400000, big(2))      # large -> large
        T.append(f'    mov dword [0x40000 + 65*4], 0x44003\n    invlpg [0x107FF000]'); pages(0x10400000, small); pages(0x10000000, big(3))                # large -> small
        T.append(f'    mov dword [0x40000 + 65*4], {0x400083 + g:#x}\n    invlpg [0x10400010]'); pages(0x10400000, big(1)); pages(0x10000000, big(3))      # and large again
        T.append('    mov eax, cr4\n    xor eax, 0x80\n    mov cr4, eax\n    xor eax, 0x80\n    mov cr4, eax')
    run('start:\n    ENTER_PM32_AND_INIT_PT\n    SET_IDT 14, isr_pf\n' + '\n'.join(T) + '\n    mov eax, 0x600D0005\n    EXIT_OK\nfail:\n    mov eax, 0x0BAD0005\n    EXIT_OK\n' + PF, dict(eax=0x600D0005))


def random_program(seed, steps=320):
    """random changes of the page tables (4 KB and 4 MB pages, global or not), each made valid by the least the processor manual asks for, with reads and writes between"""
    R = random.Random(seed); A = (0, 1, 7, 63, 64, 511, 512, 1023); RG = (0x10000000, 0x10400000, 0x20000000, 0x2F800000); mem = {}; T = []; k = 0
    o = lambda p: 16 * A.index(p) + 4; va = lambda r, p: RG[r] + p * 4096 + o(p)
    for f in range(24):
        for p in A: mem[0x100000 + f * 4096 + o(p)] = 0x5A000000 | f << 8 | A.index(p)
    for L in range(1, 7):
        for p in A: mem[L * 0x400000 + p * 4096 + o(p)] = 0x7E000000 | L << 12 | p
    T += [f'    mov dword [{a:#x}], {v:#x}' for a, v in mem.items()]
    pde = lambda r: 0x40000 + (RG[r] >> 22) * 4; pte = lambda r, p: 0x44000 + r * 4096 + p * 4
    G = lambda: 0x100 if R.random() < 0.5 else 0
    small = [{p: (R.randrange(24), G()) for p in A} for _ in RG]; large = [None if R.random() < 0.5 else (R.randrange(1, 7), G()) for _ in RG]; pge = 0x80
    w4 = lambda r, p: f'    mov dword [{pte(r, p):#x}], {0x100003 + small[r][p][0] * 4096 + small[r][p][1]:#x}'
    wd = lambda r: f'    mov dword [{pde(r):#x}], {(large[r][0] * 0x400000 + 0x83 + large[r][1]) if large[r] else 0x44003 + r * 4096:#x}'
    pa = lambda r, p: (large[r][0] * 0x400000 + p * 4096 if large[r] else 0x100000 + small[r][p][0] * 4096) + o(p)
    for r in range(4): T += [w4(r, p) for p in A] + [wd(r)]
    cr3 = '    mov eax, cr3\n    mov cr3, eax'; cr4 = lambda: f'    mov eax, {0x10 + pge:#x}\n    mov cr4, eax'
    T += [cr4(), '    mov eax, cr0\n    or eax, 0x80010000\n    mov cr0, eax']
    glob = lambda r, p=None: pge and (large[r][1] if large[r] else any(small[r][q][1] for q in (A if p is None else (p,))))

    def read(r, p):
        nonlocal k; k += 1; T.append(f'    mov edx, {k}\n    cmp dword [{va(r, p):#x}], {mem[pa(r, p)]:#x}\n    jne near fail')

    def flush(r, p, was_global):                                                                     # after a change: INVLPG, or CR3 if nothing global was there, or CR4.PGE
        w = R.random()
        if w < 0.6: T.append(f'    invlpg [{RG[r] + (p if p is not None else R.randrange(1024)) * 4096:#x}]')
        elif w < 0.8 and not was_global: T.append(cr3)
        elif pge: T.append(f'    mov eax, 0x10\n    mov cr4, eax\n    mov eax, 0x90\n    mov cr4, eax')
        else: T.append(cr3)
    while k < steps:
        w = R.random(); r = R.randrange(4); p = R.choice(A)
        if w < 0.50: read(r, p)
        elif w < 0.60: mem[pa(r, p)] = v = R.getrandbits(32); T.append(f'    mov dword [{va(r, p):#x}], {v:#x}'); read(r, p)
        elif w < 0.70 and not large[r]: g = glob(r, p); small[r][p] = (R.randrange(24), G()); T.append(w4(r, p)); flush(r, p, g); read(r, p)
        elif w < 0.76 and large[r]: g = glob(r); large[r] = (R.randrange(1, 7), G()); T.append(wd(r)); flush(r, None, g); read(r, p)
        elif w < 0.82:
            g = glob(r); large[r] = None if large[r] else (R.randrange(1, 7), G()); T.append(wd(r))
            if not large[r]: flush(r, None, g)                                                       # large -> small: any address will do
            elif R.random() < 0.4: T.extend(f'    invlpg [{va(r, q):#x}]' for q in R.sample(A, 8))   # small -> large: every small page ...
            elif R.random() < 0.5: T.append(f'    invlpg [{va(r, p):#x}]'); read(r, p)               # ... or one, if it is used first (test_large_page_invalidation)
            elif not g: T.append(cr3)
            else: T.append(f'    mov eax, {0x90 - pge:#x}\n    mov cr4, eax\n    mov eax, {0x10 + pge:#x}\n    mov cr4, eax')
            for q in R.sample(A, 3): read(r, q)
        elif w < 0.87: T.append(f'    invlpg [{va(r, p):#x}]')
        elif w < 0.90: T.append(cr3)
        elif w < 0.92: T.append('    mov eax, cr0\n    mov cr0, eax')
        elif w < 0.94: pge ^= 0x80; T.append(cr4())
        else: [read(q, a) for q in range(4) for a in R.sample(A, 5)]                                 # fill the TLB
    return 'start:\n    ENTER_PM32_AND_INIT_PT\n    SET_IDT 14, isr_pf\n' + '\n'.join(T) + f'\n    mov eax, 0x600D0006\n    EXIT_OK\nfail:\n    mov eax, 0x0BAD0006\n    EXIT_OK\n' + PF


def test_random_page_sizes():
    for s in range(12):
        try: run(random_program(s), dict(eax=0x600D0006))
        except AssertionError as e: raise AssertionError(f'seed {s} (edx: number of the comparison): {e}')


CLOCKS = r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf
    mov edi, 0x42000                ; 800000h: 4 KB pages
    mov eax, 0x00100000 | %(attr)s
    mov ecx, 1024
.f: stosd
    add eax, 0x1000
    dec ecx
    jnz .f
    mov dword [0x40000 + 16*4], %(pde)s
    mov eax, cr4
    or  eax, %(cr4)s
    mov cr4, eax
    mov eax, cr0
    or  eax, 0x80010000
    mov cr0, eax
    mov ebp, 2                      ; the first time warms the caches
.r: mov esi, %(rounds)d
    rdtsc
    mov edi, eax
.l: mov edx, 0x00800000
    mov ecx, %(small)d
.a: mov ebx, [edx]
    add edx, 0x1040
    dec ecx
    jnz .a
    mov edx, 0x04000000
    mov ecx, %(large)d
.b: mov ebx, [edx]
    add edx, 0x1040
    dec ecx
    jnz .b
    %(op)s
    dec esi
    jnz .l
    rdtsc
    sub eax, edi
    dec ebp
    jnz .r
    mov ecx, eax
    mov eax, 0x600D0007
    EXIT_OK
""" + PF


def clocks(small, large, pge, op='nop', is_large=True, rounds=12):
    """clocks for one access"""
    d = dict(attr='0x103' if pge else '0x003', cr4='0x90' if pge else '0x10', small=small, large=large, rounds=rounds, op=op, pde=('0x00400183' if pge else '0x00400083') if is_large else '0x00042003')
    return run(CLOCKS % d, dict(eax=0x600D0007), 4000000)['ecx'] / rounds / (small + large)


def test_large_page_clocks():
    """4 MB pages must not make the TLB useless: INVLPG of a small page leaves the rest alone (it dropped everything, 30 clocks an access instead of 6), and small global
    pages next to a 4 MB page do not empty the TLB again and again (31 instead of 6)"""
    for small, large, pge in ((150, 50, 1), (190, 10, 1), (190, 10, 0), (100, 100, 1)):
        a = clocks(small, large, pge); b = clocks(small, large, pge, 'invlpg [0x00BF0000]'); c = clocks(small, large, pge, 'invlpg [0x00BF0000]', is_large=False)
        print(f'  {small} small + {large} large pages, {"global" if pge else "not global"}: {a:.1f} clocks an access, with an INVLPG in every round {b:.1f} (without 4 MB pages {c:.1f})')
        assert a < 9 and b < 9 and c < 9, 'the second level TLB is lost'


HAL_TOP = """
module top (input logic clk, input logic rst, input logic rd, input logic wr, input logic [15:0] port, input logic [7:0] wdata, output logic [7:0] rdata,
            input logic inta, output logic intr, output logic [7:0] vec, input logic mg_we, input logic [7:0] mg_a, input logic [7:0] mg_d);
  wire m = port[15:1] == 15'h0010, s = port[15:1] == 15'h0050, r = port[15:1] == 15'h0038;
  logic [7:0] pd, rtd; logic irq8;
  pic u_pic (.clk, .rst_n(!rst), .io_address(port[0]), .io_read(rd), .io_readdata(pd), .io_write(wr), .io_writedata(wdata), .io_master_cs(m), .io_slave_cs(s),
             .interrupt_input({7'd0, irq8, 8'd0}), .irq14_drop(1'b0), .interrupt_do(intr), .interrupt_vector(vec), .interrupt_done(inta));
  rtc #(.FPU_PRESENT(1'b1)) u_rtc (.clk, .rst_n(!rst), .irq(irq8), .io_address(port[0]), .io_read(rd & r), .io_readdata(rtd), .io_write(wr & r), .io_writedata(wdata),
             .bootcfg(6'b000010), .ram_size(2'd3), .mgmt_address(mg_a), .mgmt_write(mg_we), .mgmt_writedata(mg_d), .clock_rate(28'd20_000_000));
  assign rdata = r ? rtd : pd;
endmodule
"""
HAL_CPP = r"""
#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
static Vtop* d; static uint64_t t = 0;
static void tick() { d->clk = 0; d->eval(); d->clk = 1; d->eval(); ++t; }
static void idle() { for (int i = 0; i < 20; ++i) tick(); }
static void out(int p, int v) { d->port = p; d->wdata = v; d->wr = 1; tick(); d->wr = 0; idle(); }
static int in(int p) { d->port = p; d->rd = 1; tick(); d->rd = 0; d->eval(); int v = d->rdata; idle(); return v; }     // (the bus takes the data in the clock after the strobe)
static int cmos(int r) { out(0x70, r); return in(0x71); }
static void cmosw(int r, int v) { out(0x70, r); out(0x71, v); }
int main(int c, char** v) {
  Verilated::commandArgs(c, v); d = new Vtop; d->rst = 1; d->rd = d->wr = d->inta = d->mg_we = 0; idle(); d->rst = 0; idle();
  for (int i = 0; i < 2; ++i) { d->mg_a = 0x0A + i; d->mg_d = i ? 0x02 : 0x26; d->mg_we = 1; tick(); d->mg_we = 0; tick(); }
  int w[8][2] = {{0x20, 0x11}, {0x21, 0x30}, {0x21, 0x04}, {0x21, 0x01}, {0xA0, 0x11}, {0xA1, 0x38}, {0xA1, 0x02}, {0xA1, 0x01}}; for (auto& x : w) out(x[0], x[1]);
  out(0x21, 0xFB); out(0xA1, 0xFE);                                 // only the cascade and the clock
  cmosw(0x0A, 0x2D); cmosw(0x0B, (cmos(0x0B) & 1) | 0x42); cmos(0x0C); cmos(0x0D);
  for (int i = 0; i < 3; ++i) {
    uint64_t s = t; while (!d->intr && t - s < 10'000'000) tick();
    if (!d->intr) { std::printf("no interrupt within 500 ms\n"); return 1; }
    double ms = (t - s) / 2e4; int vec = d->vec; d->inta = 1; tick(); d->inta = 0; idle();
    if (i == 0) { cmosw(0x0A, 0x2D); cmosw(0x0B, (cmos(0x0B) & 1) | 0x42); }
    int cc = cmos(0x0C); cmos(0x0D); out(0xA0, 0x20); out(0x20, 0x62); out(0x20, 0x0B); int m = in(0x20); out(0xA0, 0x0B); int sl = in(0xA0);
    std::printf("vector %02X after %.3f ms, register C %02X, in service %02X %02X\n", vec, ms, cc, m, sl);
    if (vec != 0x38 || (cc & 0xC0) != 0xC0 || m || sl || (i && (ms < 124.5 || ms > 125.5))) return 1;
  }
  return 0;
}
"""


def test_rtc_calibration():
    """the HAL measures its delay loop with the periodic interrupt of the clock (rate 13, 8 Hz, vector 38h) and waits for it without a limit"""
    P = ROOT + '/soc/vendor/pc_chipset/'
    with tempfile.TemporaryDirectory() as t:
        open(t + '/top.sv', 'w').write(HAL_TOP); open(t + '/main.cpp', 'w').write(HAL_CPP)
        r = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', '1', '-O2', '-Wno-fatal', '-Wno-lint', '--timescale-override', '1ns/1ps', '--top-module', 'top', '-Mdir', t + '/obj', '-o', t + '/hal',
                            t + '/top.sv', P + 'pic.v', P + 'rtc.v', P + 'common/simple_ram.v', t + '/main.cpp'], capture_output=True, text=True); assert r.returncode == 0, (r.stdout + r.stderr)[-2000:]
        r = subprocess.run([t + '/hal'], capture_output=True, text=True); print(r.stdout.rstrip()); assert r.returncode == 0, 'calibration'


def main():
    bad = 0
    for n in sys.argv[1:] or re.findall(r'^def (test_\w+)\(\)', open(__file__).read(), re.M):
        try: globals()[n](); print(f'  PASS  {n}', flush=True)
        except AssertionError as e: bad += 1; print(f'  FAIL  {n}: {e}', flush=True)
    sys.exit(bool(bad))


if __name__ == '__main__':
    main()
