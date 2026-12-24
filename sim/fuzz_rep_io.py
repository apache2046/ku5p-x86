#!/usr/bin/env python3
"""
Random REP INS / REP OUTS: every width, count, alignment and direction, 16- and 32-bit addresses, segments with limits (expand-down, read-only, any base),
pages that are missing, read-only or for the supervisor, ports without permission, a port that answers after 0 to 31 clocks, single step; in ring 0,
in ring 3 (IOPL 3 or the I/O permission bitmap), in V86 mode (bitmap) and in real mode; with interrupts at any distance and a DMA master beside it.
Half of the operations in ring 0 are what the disk driver of Windows 98 does: flat 32-bit addresses with paging, 128 to 2048 words or doublewords, pages that
end in the middle of a sector, missing pages, and read-only pages that CR0.WP = 0 lets the supervisor write. Many of those with 16-bit addresses go through
64 KB in a segment that is larger. A run of 40 programs and more without one of the last two fails.
The port (sim/rep_io_port.h) counts its accesses. In every interrupt and fault the handler compares this number with what rCX says is done, and rDI / rSI with
both: an access too many, too early or twice is found where it happens. Memory, the sum of the written data and the list of faults (vector, error code,
page, rCX) are compared with a model in this file.

  python3 sim/fuzz_rep_io.py [--tb sim/tb_k62] [--seeds 60] [--base 1] [--jobs 4] [--mode 0..3] [--no-irq] [--keep DIR] [-v]
"""
import argparse, concurrent.futures as cf, os, random, re, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
M32 = 0xFFFFFFFF
RING0, RING3, V86, REAL = range(4)
NP = 24                                             # pages of the window
PA = 0x100000                                       # where they are in memory (paged modes)
VARS, LOG = 0xE000, 0x8000                          # variables, list of faults: physical = linear, below 64 KB
OK, NP_, RO, SU = range(4)                          # state of a page


def val(n): return (n + 1) * 0x9E3779B1 & M32


class Prog:
    def __init__(s, seed, mode=None, irq=None):
        s.r = r = random.Random(seed); s.mode = r.choice([RING0, RING0, RING3, V86, REAL]) if mode is None else mode; s.irq = (r.random() < 0.7) if irq is None else irq
        s.paged = s.mode != REAL; s.wb = 0xC00000 if s.mode in (RING0, RING3) else 0x60000; s.cpl3 = s.mode in (RING3, V86); s.iopl3 = s.mode == RING3 and r.random() < 0.4
        s.perm = r.sample(range(NP), NP) if s.paged else list(range(NP)); s.phys = PA if s.paged else s.wb; s.page = [OK] * NP
        s.mem = bytearray(NP * 4096); s.n = s.wn = s.sum = 0; s.log = []; s.code = []; s.op = 0; s.nel = 0
        s.irqmask = r.choice([63, 255, 255]); s.irqadd = {RING0: 0, REAL: 0, RING3: 40, V86: 90}[s.mode]; s.lfsr = r.getrandbits(31) | 1; s.wp = r.random() < (0.3 if s.mode == RING0 else 0.5); s.wp0 = s.wraps = 0
        # segments of the 32-bit modes: base and limit somewhere in the window. (kind, base, limit, B): 0 data, 1 read-only, 2 expand-down
        s.desc = []
        for i in range(8):
            k = r.choice([0, 0, 0, 0, 1, 2]); b = s.wb + r.randrange(0, (NP - 18) * 4096, r.choice([1, 2, 4, 4096])); lim = r.choice([0xFFFF, 0xFFFFF, r.randrange(0x100, 0xFFFF), r.randrange(1, 17) * 4096 - 1]); db = r.randrange(2)
            if k == 2: lim = r.randrange(0, 0xF000); db = 0 if i % 2 else db
            s.desc.append((k, b, lim, db) if i else (0, b & ~3 | 4, 0xFFFFF, db))      # (the first one larger than 64 KB and not at a page boundary, for 16-bit addresses that come back to 0)

    # ---- memory as the program sees it
    def pa(s, lin): o = lin - s.wb; return s.perm[o >> 12] << 12 | o & 0xFFF

    def access(s, lin, w, wr, left):
        """page faults of one element: the handler repairs one page at a time"""
        for p in dict.fromkeys(((lin - s.wb) >> 12, (lin + w - 1 - s.wb) >> 12)):
            st = s.page[p]; bad = st == NP_ or (st == RO and wr and (s.cpl3 or s.wp)) or (st == SU and s.cpl3); s.wp0 += st == RO and wr and not bad
            if bad: s.log.append((14, (st != NP_) | wr << 1 | s.cpl3 << 2, (s.wb >> 12) + p, left)); s.page[p] = OK

    def seglim(s, seg, off, w, wr):
        """does the segment allow it?"""
        if seg is None: return True
        k, b, lim, db = seg
        if k == 1 and wr: return False
        if k == 2: return off > lim and off + w - 1 <= (M32 if db else 0xFFFF)
        return off + w - 1 <= lim

    # ---- one operation
    def rep(s):
        r = s.r; w = r.choice([1, 2, 2, 4, 4]); ins = r.random() < 0.55; df = r.random() < 0.12; pm = s.mode in (RING0, RING3); tf = r.random() < 0.05; i = s.op; s.op += 1
        n = r.choice([0, 1, 2, 3, r.randrange(1, 40), r.randrange(1, 40), r.randrange(40, 300), r.randrange(256 // w, 2048 // w + 1), r.choice([512, 1024, 2048, 4096, 8192]) // w, r.randrange(1, 9000) // w])
        if tf: n = min(n, 20)
        a16 = r.random() < (0.4 if pm else 0.85); deny = s.cpl3 and not s.iopl3 and r.random() < 0.06; port = 0x180 if deny else 0x160; seg = None; sreg = None
        big = NP * 4096; disk = s.mode == RING0 and r.random() < 0.5; wrap = a16 and not disk and not tf and r.random() < (0.5 if pm else 0.2)      # (16-bit addresses through 64 KB)
        if disk: w = r.choice([2, 4, 4]); df = tf = a16 = False; n = r.choice([128, 256, 256, 512, 1024, 2048, r.randrange(128, 2049)])
        elif pm and (a16 or r.random() < 0.45): sreg = r.randrange(8); seg = s.desc[sreg]
        if wrap and pm:
            c = [i for i, d in enumerate(s.desc) if d[2] > 0xFFFF and (d[0] == 0 or d[0] == 1 and not ins)]; sreg = r.choice(c); seg = s.desc[sreg]
        if not pm: para = (s.wb >> 4) + r.randrange(0, (NP - 17) * 256); seg = (0, para << 4, 0xFFFF, 0)
        # start: often at a page or line boundary, often aligned
        lo, hi = (s.wb, s.wb + big) if seg is None else (seg[1], min(s.wb + big, seg[1] + 0x10000))
        al = r.choice([1, w, w, w, 4, 16, 4096]); k = r.random()
        if k < 0.25: lin = (r.randrange(lo, hi) & ~0xFFF) + r.choice([-8, -4, -2, -1, 0, 0, 0, 1, 2, 4, 8, 0xFF0]) + (0 if not df else -w)
        elif k < 0.33 and seg: lin = seg[1] + min(seg[2], 0xFFFF) - r.choice([0, 1, 3, 7, r.randrange(1, 600)])
        else: lin = r.randrange(lo, hi) // al * al
        if disk: lin = r.randrange(lo, hi - n * w, r.choice([w, w, 4, 16, 512]))       # (kernel buffers and locked pages of a program: at any element)
        if wrap: m = r.choice([1, 2, 3, r.randrange(1, 40), r.randrange(1, 400)]); n = m + r.choice([1, 2, r.randrange(1, 40), r.randrange(1, 400)]); lin = seg[1] + ((m - 1) * w if df else 0x10000 - m * w)
        lin = max(lo, min(lin, hi - w)); base = 0 if seg is None else seg[1]; off = lin - base
        if not wrap and (seg is None or (seg[0] == 2 and seg[3]) or seg[2] > 0xFFFF or not a16):           # stay inside the window: no wrap
            room = (lin - lo) // w + 1 if df else (s.wb + big - lin) // w
            if seg is not None: room = min(room, (off // w + 1) if df else (0x10000 + 64 - off) // w)
            n = min(n, max(0, room))
        ptr = off if not a16 or r.random() < 0.3 else off | r.getrandbits(16) << 16; cx = n if not a16 else n | r.getrandbits(16) << 16
        if a16 and not pm and r.random() < 0.7: ptr &= 0xFFFF; cx &= 0xFFFF
        if a16: n = cx & 0xFFFF
        # pages that will fault: mostly some of those the transfer goes through
        attr = []
        if s.paged and not deny and r.random() < 0.45:
            x = base + off + (n - 1) * (-w if df else w); a, b = min(base + off, x), max(base + off, x) + w - 1; pool = [p for p in range(NP) if a - s.wb >> 12 <= p <= b - s.wb >> 12]
            if not n or not pool or r.random() < 0.25: pool = list(range(NP))
            for p in r.sample(pool, min(len(pool), r.randrange(1, 6))): st = r.choice([NP_, NP_, RO] + ([SU] if s.cpl3 else [])); s.page[p] = st; attr.append((p, st))
        if disk and ins and not s.wp and r.random() < 0.6:                                      # a read-only page that the supervisor may write
            p = r.randrange(lin - s.wb >> 12, (lin + n * w - 1 - s.wb >> 12) + 1)
            if s.page[p] == OK: s.page[p] = RO; attr.append((p, RO))
        # the model
        left = n; o = off; step = -w if df else w; m16 = lambda x: x & 0xFFFF if a16 else x; gp = False
        if deny and n: s.log.append((13, 0, 0, left)); gp = True
        while left and not gp:
            if not s.seglim(seg, o, w, ins): s.log.append((13, 0, 0, left)); gp = True; break
            s.access(base + o, w, ins, left)
            A = [s.pa(base + o + b) for b in range(w)]
            if ins:
                v = val(s.n); s.n += 1
                for b in range(w): s.mem[A[b]] = v >> 8 * b & 255
            else:
                v = sum(s.mem[A[b]] << 8 * b for b in range(w)); s.sum = ((s.sum << 5 | s.sum >> 27) & M32) ^ (v + w & M32); s.wn += 1
            s.wraps += a16 and not df and not tf and o + step > 0xFFFF and seg[2] > 0xFFFF and (base + o + w) & 0xFFF != 0 and (base + o) % w == 0      # (only rio_wrap_c keeps a block from going on behind 64 KB)
            o = m16(o + step); left -= 1; s.nel += 1
        e_ptr = (ptr & ~0xFFFF | o & 0xFFFF) if a16 else o & M32; e_cx = cx & ~0xFFFF | left if a16 else left
        # the code
        q = 'edi' if ins else 'esi'; V = 'ss:' if pm else 'fs:'; c = s.code; name = f"rep {'ins' if ins else 'outs'}{ {1: 'b', 2: 'w', 4: 'd'}[w]}"
        c.append(f"; ---- {i}: {name} n={n} linear {base + off:x} {'a16 ' if a16 else ''}{'down ' if df else ''}{'segment %d ' % sreg if sreg is not None else ''}{'no permission ' if deny else ''}{'disk driver ' if disk else ''}{'faults ' + str(attr) if attr else ''}")
        for p, st in attr: c += [f"mov eax, {p}", f"mov ebx, {st}", "call setpage"]
        wt = r.choice([None, None, 0, 1, 1, 1, 2, 5, 0x107, 0x11F])
        if wt is not None: c += ["mov dx, 0x170", f"mov eax, {wt}", "out dx, eax"]
        c += [f"mov dx, {0x164 if ins else 0x168}", "in eax, dx", f"mov [{V}v_dev], eax", f"mov dword [{V}v_cx], 0x{cx:x}", f"mov dword [{V}v_ptr], 0x{ptr & M32:x}", f"mov dword [{V}v_step], {step}", f"mov dword [{V}v_a16], {int(a16)}", f"mov dword [{V}v_kind], {1 if ins else 2}", f"mov dword [{V}v_next], .n{i}"]
        ov = ''
        if pm and sreg is not None:
            sel = (0x40 + 8 * sreg) | (3 if s.cpl3 else 0); sr = 'es' if ins else r.choice(['ds', 'fs', 'gs', 'es']); c += [f"mov ax, 0x{sel:x}", f"mov {sr}, ax"]; ov = '' if ins or sr == 'ds' else sr + ' '
        elif not pm: sr = 'es' if ins else r.choice(['ds', 'gs', 'es']); c += [f"mov ax, 0x{para:x}", f"mov {sr}, ax"]; ov = '' if ins or sr == 'ds' else sr + ' '
        elif not ins and r.random() < (0.5 if disk else 0.2): ov = r.choice(['ss ', 'cs ', 'es ', 'ds ']) if s.mode == RING0 else 'ss '
        c += ["std" if df else "cld", f"mov edx, 0x{r.getrandbits(16) << 16 | port:x}", f"mov ecx, 0x{cx:x}", f"mov {q}, 0x{ptr & M32:x}"]
        pre = ('a16 ' if a16 else 'a32 ') + ov
        if tf: c += [f"mov dword [{V}v_last], 0", "pushfd", "or dword [esp], 0x100" if pm else "or word [esp], 0x100"] if s.mode != V86 else []
        c += [f"mov dword [{V}v_eip], .r{i}"]
        if tf and s.mode != V86: c += ["popfd"]
        c += [f".r{i}: {pre}{name}", f".n{i}:", f"mov dword [{V}v_eip], 0", "cld", f"cmp ecx, 0x{e_cx & M32:x}", "jne near bad", f"cmp {q}, 0x{e_ptr & M32:x}", "jne near bad"]
        if pm and ins and n and not left:                                                  # the last element, at once and by its address
            last = base + m16(o - step); c += [f"cmp {({1: 'byte', 2: 'word', 4: 'dword'}[w])} [ss:0x{last:x}], 0x{v & (1 << 8 * w) - 1:x}", "jne near bad"]
        if pm and sreg is not None: c += [f"mov ax, {'0x23' if s.cpl3 else '0x10'}", "mov ds, ax", "mov es, ax"]
        if r.random() < 0.15: c += [f"mov eax, [{V}v_ptr]", "imul eax, eax, 77", f"mov [{V}v_junk], eax"]
        s.page_reset(attr, c)

    def page_reset(s, attr, c):
        """pages of this operation that nobody touched: usable again"""
        for p, st in attr:
            if s.page[p] != OK: s.page[p] = OK; c += [f"mov eax, {p}", "mov ebx, 0", "call setpage"]

    # ---- the program around the operations
    def text(s, nops):
        r = s.r
        for i in range(0, len(s.mem), 4): s.mem[i:i + 4] = ((i * 0x01000193 ^ 0x5bd1e995) & M32).to_bytes(4, 'little')
        for _ in range(nops): s.rep()
        pm = s.mode in (RING0, RING3); V = 'ss:' if pm else 'fs:'; bits = 32 if pm else 16
        body = '\n'.join(s.code); fl = lambda st: {OK: 7, NP_: 6, RO: 5, SU: 3}[st]
        L = [f"; mode {s.mode} irq {s.irq} wp {s.wp}", "BITS 16", "ORG 0x1000", "cli", "xor ax, ax", "mov ds, ax", "mov es, ax", "mov ss, ax", "mov sp, 0x7000"]
        L += ["%define v_dev 0xE000", "%define v_cx 0xE004", "%define v_ptr 0xE008", "%define v_step 0xE00C", "%define v_a16 0xE010", "%define v_kind 0xE014", "%define v_next 0xE018", "%define v_eip 0xE01C", "%define v_last 0xE020", "%define v_junk 0xE024",
              "%define v_irqs 0xE028", "%define v_chk 0xE02C", "%define v_lfsr 0xE030", "%define v_nlog 0xE034", "%define v_dbs 0xE038", "%define v_bad 0xE03C"]
        L += [f"%define IRQMASK {s.irqmask}", f"%define IRQADD {s.irqadd + 1}", f"%define FRAME32 {int(s.mode != REAL)}", """
; rCX, rDI / rSI and the counter of the port must agree. %1 = place of EIP in the stack frame above PUSHAD. DS = 0
%macro CHECK 1
%if FRAME32
    mov eax, [ss:esp+%1]
%else
    movzx eax, word [ss:esp+%1]
%endif
    cmp eax, [v_eip]
    jne near %%out
    inc dword [v_chk]
    mov ebx, [v_cx]
    mov ecx, [ss:esp+24]
    cmp dword [v_a16], 0
    je %%w
    mov edx, ebx
    xor edx, ecx
    shr edx, 16
    jnz near bad_h
    and ebx, 0xFFFF
    and ecx, 0xFFFF
%%w: sub ebx, ecx                    ; elements that rCX says are done
    jc near bad_h
    mov dx, 0x164
    mov esi, [ss:esp+0]
    cmp dword [v_kind], 1
    je %%i
    mov dx, 0x168
    mov esi, [ss:esp+4]
%%i: in eax, dx
    sub eax, [v_dev]
    cmp eax, ebx                     ; elements that the port has seen
    jne near bad_h
    imul eax, [v_step]
    add eax, [v_ptr]
    cmp dword [v_a16], 0
    je %%l
    mov edx, eax
    mov eax, [v_ptr]
    mov ax, dx
%%l: cmp eax, esi
    jne near bad_h
%%out:
%endmacro
%macro REARM 0
    mov eax, [v_lfsr]
    imul eax, eax, 1103515245
    add eax, 12345
    mov [v_lfsr], eax
    shr eax, 16
    and eax, IRQMASK
    add eax, IRQADD
    out 0xF3, al
    mov al, 0x50
    out 0xF0, al
%endmacro
; one more entry in the list: vector, error code, page, count
%macro LOGIT 4
    mov ebx, [v_nlog]
    inc dword [v_nlog]
    shl ebx, 4
    mov dword [ebx+0x8000], %1
    mov eax, %2
    mov [ebx+0x8004], eax
    mov eax, %3
    mov [ebx+0x8008], eax
    mov eax, [ss:esp+24]
    cmp dword [v_a16], 0
    je %%k
    and eax, 0xFFFF
%%k: mov [ebx+0x800C], eax
%endmacro
"""]
        step = """
%macro STEP 0                        ; single step: one element since the last time
    mov ebx, [v_cx]
    sub ebx, [ss:esp+24]
    cmp dword [v_a16], 0
    je %%s
    and ebx, 0xFFFF
%%s: mov eax, ebx
    sub eax, [v_last]
    cmp eax, 1
    jne near bad_h
    mov [v_last], ebx
%endmacro
"""
        L += [step]
        start = ["mov dx, 0x164", "xor eax, eax", "out dx, eax", "mov dx, 0x168", "out dx, eax"]
        if s.irq: start += [f"mov al, {r.randrange(20, 200)}", "out 0xF3, al", "mov al, 0x50", "out 0xF0, al"]
        clear = ["xor eax, eax", f"mov edi, 0x{VARS:x}", "mov ecx, 64", "a32 rep stosd", f"mov dword [v_lfsr], 0x{s.lfsr:x}"]
        fin = ["cli" if s.mode == RING0 or s.mode == REAL or s.iopl3 else "nop", "mov eax, 0x600D600D", f"mov [{V}v_bad], eax", "out 0xF4, al", "jmp $", "bad:", f"mov dword [{V}v_bad], 0xBAD0BAD0", "out 0xF4, al", "jmp $"]
        if s.mode == REAL:
            L += ["%macro IVT 2", "mov word [%1*4], %2", "mov word [%1*4+2], 0", "%endmacro"] + clear + ["IVT 0x50, h_irq", "IVT 13, h_gp", "IVT 12, h_gp", "IVT 1, h_db", "mov ax, 0", "mov fs, ax"] + start + ["call fill"] + (["sti"] if s.irq else []) + ["body:", body] + fin
            L += ["""
setpage: ret
h_irq: pushad
    push ds
    push word 0
    pop ds
    add sp, 2
    CHECK 32
    sub sp, 2
    inc dword [v_irqs]
    REARM
    pop ds
    popad
    iret
h_gp: pushad
    push word 0
    pop ds
    CHECK 32
    LOGIT 13, 0, 0, 0
    mov eax, [v_next]
    mov [ss:esp+32], ax
    popad
    iret
h_db: pushad
    push ds
    push word 0
    pop ds
    add sp, 2
    CHECK 32
    inc dword [v_dbs]
    movzx eax, word [ss:esp+32]
    cmp eax, [v_eip]
    je .m
    and word [ss:esp+36], 0xFEFF
    jmp .e
.m: STEP
.e: sub sp, 2
    pop ds
    popad
    iret
bad_h: mov dword [v_bad], 0xBAD1BAD1
    out 0xF4, al
    jmp $
"""]
            L += ["fill: xor ebx, ebx", f"mov ax, 0x{s.wb >> 4:x}", "mov es, ax", ".l: mov eax, ebx", "imul eax, eax, 0x01000193", "xor eax, 0x5bd1e995", "mov [es:bx], eax", "add ebx, 4", "test bx, bx", "jnz .m", "mov ax, es", "add ax, 0x1000", "mov es, ax", f".m: cmp ebx, {NP * 4096}", "jb .l", "ret"]
        else:
            L += ["lgdt [gdtr]", "mov eax, cr0", "or al, 1", "mov cr0, eax", "jmp dword 8:pm", "BITS 32", "pm: mov ax, 0x10", "mov ds, ax", "mov es, ax", "mov ss, ax", "mov esp, 0x1E000"] + clear
            L += ["mov edi, 0x20000", "mov ecx, 512", "xor eax, eax", "rep stosd", "%macro GATE 2", "mov eax, %2", "mov [0x20000+%1*8], ax", "mov word [0x20000+%1*8+2], 8", "mov word [0x20000+%1*8+4], 0x8E00", "shr eax, 16", "mov [0x20000+%1*8+6], ax", "%endmacro",
                  "GATE 0x50, h_irq", "GATE 13, h_gp", "GATE 12, h_gp", "GATE 14, h_pf", "GATE 1, h_db", "lidt [idtr]",
                  "mov edi, 0x22000", "mov ecx, 0x40", "xor eax, eax", "rep stosd", "mov dword [0x22004], 0x1D000", "mov word [0x22008], 0x10", "mov word [0x22066], 0x68",
                  "mov edi, 0x22068", "mov al, 0xFF", "mov ecx, 0x60", "rep stosb", "mov dword [0x22068+0x2C], 0xFFF00000", "mov byte [0x22068+0x1E], 0xE6", "mov ax, 0x28", "ltr ax",
                  # pages: 4 MB one to one, the window
                  "mov edi, 0x40000", "mov ecx, 1024", "xor eax, eax", "rep stosd", "mov edi, 0x41000", "mov eax, 7", ".p: stosd", "add eax, 0x1000", "cmp eax, 0x400007", "jb .p", "mov dword [0x40000], 0x41007", "mov dword [0x4000C], 0x42007", "mov edi, 0x42000", "mov ecx, 1024", "xor eax, eax", "rep stosd"]
            pt = (0x42000 if s.wb >= 0xC00000 else 0x41000) + 4 * (s.wb >> 12 & 1023)
            for p in range(NP): L += [f"mov dword [0x{pt + 4 * p:x}], 0x{PA + (s.perm[p] << 12) | 7:x}"]
            L += [f"mov edi, 0x{PA:x}", "xor ebx, ebx", ".f: mov eax, ebx", "imul eax, eax, 0x01000193", "xor eax, 0x5bd1e995", "mov [edi+ebx], eax", "add ebx, 4", f"cmp ebx, {NP * 4096}", "jb .f"]
            L += ["mov eax, 0x40000", "mov cr3, eax", "mov eax, cr0", f"or eax, 0x{0x80010000 if s.wp else 0x80000000:x}", "mov cr0, eax", "jmp .q", ".q:"]
            ifl = 0x200 if s.irq else 0
            if s.mode == RING0: L += start + (["sti"] if s.irq else []) + ["jmp body"]
            elif s.mode == RING3: L += start + ["push dword 0x23", "push dword 0x1C000", f"push dword 0x{ifl | (0x3000 if s.iopl3 else 0) | 2:x}", "push dword 0x1B", "push dword body", "mov ax, 0x23", "mov ds, ax", "mov es, ax", "mov fs, ax", "mov gs, ax", "iretd"]
            else: L += start + ["push dword 0"] * 4 + ["push dword 0", "push dword 0x7000", f"push dword 0x{ifl | 0x20002:x}", "push dword 0", "push dword body", "iretd"]
            seg = lambda q: (["push ds", "push es", "mov ax, 0x10", "mov ds, ax", "mov es, ax"] if q else ["pop es", "pop ds"])
            sv, rs = '\n'.join(seg(1)), '\n'.join(seg(0))
            L += [f"""
%macro CHK8 1                        ; (behind two more words on the stack)
    add esp, 8
    CHECK %1
    sub esp, 8
%endmacro
h_irq: pushad
{sv}
    CHK8 32
    inc dword [v_irqs]
    REARM
{rs}
    popad
    iretd
h_gp: pushad
{sv}
    CHK8 36
    add esp, 8
    LOGIT 13, [ss:esp+32], 0, 0
    sub esp, 8
    mov eax, [v_next]
    mov [ss:esp+44], eax
{rs}
    popad
    add esp, 4
    iretd
h_pf: pushad
{sv}
    CHK8 36
    add esp, 8
    mov ecx, cr2
    shr ecx, 12
    LOGIT 14, [ss:esp+32], ecx, 0
    sub esp, 8
    mov eax, cr2
    shr eax, 12
    and eax, 1023
    or dword [eax*4+0x{0x42000 if s.wb >= 0xC00000 else 0x41000:x}], 7
    mov eax, cr2
    invlpg [eax]
{rs}
    popad
    add esp, 4
    iretd
h_db: pushad
{sv}
    CHK8 32
    inc dword [v_dbs]
    mov eax, [ss:esp+40]
    cmp eax, [v_eip]
    je .m
    and dword [ss:esp+48], 0xFFFFFEFF
    jmp .e
.m: add esp, 8
    STEP
    sub esp, 8
.e:
{rs}
    popad
    iretd
bad_h: mov dword [v_bad], 0xBAD1BAD1
    out 0xF4, al
    jmp $
; page EAX of the window gets the state EBX: 0 usable, 1 missing, 2 read-only, 3 supervisor (through a gate: the program may be in ring 3)
h_page: push ds
    push dword 0x10
    pop ds
    movzx ebx, byte [ebx+.t]
    and dword [eax*4+0x{pt:x}], 0xFFFFF000
    or [eax*4+0x{pt:x}], ebx
    shl eax, 12
    add eax, 0x{s.wb:x}
    invlpg [eax]
    pop ds
    iretd
.t: db 7, 6, 5, 3
"""]
            L[L.index("lidt [idtr]")] = "GATE 0x51, h_page\nmov word [0x20000+0x51*8+4], 0xEE00\nlidt [idtr]"
            if s.mode == V86: # INT n needs IOPL 3 in V86 mode: the page service sits behind #GP there
                L = [x.replace("h_gp: pushad", "h_gp: cmp dword [ss:esp+4], v86svc\nje near .svc\npushad").replace("h_pf: pushad", ".svc: add esp, 4\nadd dword [ss:esp], 2\njmp h_page\nh_pf: pushad") for x in L]
            L += [f"BITS {bits}", "body:"] + (["mov ax, 0", "mov fs, ax"] if s.mode == V86 else []) + [body] + fin
            L += ["setpage:", "v86svc: int 0x51", "ret"]
            g = [0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF, 0x00CFFA000000FFFF, 0x00CFF2000000FFFF, 0x00008900 << 32 | 0x22 << 32 | 0x2000 << 16 | 0xC7, 0, 0]
            g[5] = 0xC7 | 0x2000 << 16 | 0x02 << 32 | 0x89 << 40
            for k, b, lim, db in s.desc:
                tp = {0: 3, 1: 1, 2: 7}[k]; g.append(lim & 0xFFFF | (b & 0xFFFFFF) << 16 | (tp | 0x90 | (0x60 if s.cpl3 else 0)) << 40 | (lim >> 16 & 15) << 48 | db << 54 | (b >> 24) << 56)
            L += ["align 8", "gdt:"] + [f"dq 0x{x:016x}" for x in g] + ["gdtr: dw $-gdt-1", "dd gdt", "idtr: dw 0x7FF", "dd 0x20000"]
        return '\n'.join(L)


def run(a):
    tb, seed, mode, irq, keep, nops = a; s = Prog(seed, mode, irq); r = random.Random(seed ^ 0x5A5A); t = s.text(nops or r.randint(4, 14))
    with tempfile.TemporaryDirectory() as td:
        td = keep or td; f = f'{td}/rep_io_{seed}'; open(f + '.asm', 'w').write(t); p = subprocess.run(['nasm', '-f', 'bin', f + '.asm', '-o', f + '.bin'], capture_output=True, text=True)
        if p.returncode: return seed, s.mode, 'nasm: ' + p.stderr[:400], {}
        if os.path.getsize(f + '.bin') > 0x5000: return seed, s.mode, 'the program is too long', {}
        dma = r.choice([0, 0, 40, 150, 700]); lat = r.choice([1, 4, 25, 40]); D = {}
        cmd = [tb, '--sys-mode', '--mode16', '--bin', f + '.bin', '--load', '1000', '--entry', '1000', '--esp', '7000', '--ddr-lat', str(lat), '--max-cycles', '6000000', '--dump-mem', f'{LOG:x}:{0x7000}', '--dump-mem2', f'{s.phys:x}:{NP * 4096}'] + (['--dma', str(dma)] if dma else []) + (['--pipe'] if seed % 3 else [])
        q = subprocess.run(cmd, capture_output=True, text=True, errors='replace'); o = q.stdout + q.stderr
    st = re.search(r'STATUS=(\w+) CYCLES=(\d+)', o)
    if not st or st[1] != 'HALT': return seed, s.mode, 'no clean end: ' + ' '.join(l for l in o.split('\n') if re.search('STATUS|DEADLOCK|ERROR|atal|REGS', l))[:400], {}
    ms = re.findall(r'^MEM \w+:(.*)$', o, re.M); low, win = (bytes.fromhex(x) for x in ms); v = lambda x: int.from_bytes(low[x - LOG:x - LOG + 4], 'little')
    n = v(0xE034); log = [tuple(v(LOG + 16 * i + 4 * j) for j in range(4)) for i in range(min(n, 1500))]; info = dict(cycles=int(st[2]), irqs=v(0xE028), checks=v(0xE02C), dbs=v(0xE038), faults=n, elements=s.nel, ops=s.op, wp0=s.wp0, wraps=s.wraps)
    d = re.search(r'DMA n=(\d+) bad=(\d+) maxwait=(\d+)', o)
    if d: info['dma'] = int(d[1]); info['dmawait'] = int(d[3])
    if v(0xE03C) != 0x600D600D: return seed, s.mode, f"the program found an error: {v(0xE03C):08x}, " + ' '.join(l for l in o.split('\n') if 'REGS' in l) + f" at {v(0xE01C):x}, {n} faults", info
    if log != s.log: i = next((i for i, (x, y) in enumerate(zip(log, s.log)) if x != y), min(n, len(s.log))); return seed, s.mode, f"fault {i}: {[hex(x) for x in log[i]] if i < n else None} expected {[hex(x) for x in s.log[i]] if i < len(s.log) else None} ({n} faults, expected {len(s.log)})", info
    if win != bytes(s.mem): i = next(i for i in range(len(win)) if win[i] != s.mem[i]); return seed, s.mode, f"memory at {s.phys + i:x}: {win[i:i + 8].hex()} expected {bytes(s.mem[i:i + 8]).hex()} ({sum(a != b for a, b in zip(win, s.mem))} bytes)", info
    x = re.search(r'REPIO reads=(\d+) writes=(\d+) sum=(\w+)', o)
    if ((int(x[1]), int(x[2]), int(x[3], 16)) if x else (0, 0, 0)) != (s.n, s.wn, s.sum): return seed, s.mode, f"the port: {x and x[0]}, expected {s.n} {s.wn} {s.sum:08x}", info
    if d and int(d[2]): return seed, s.mode, 'DMA data: ' + d[0], info
    return seed, s.mode, '', info


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('--tb', default=ROOT + '/sim/tb_k62'); ap.add_argument('--seeds', type=int, default=60); ap.add_argument('--base', type=int, default=1); ap.add_argument('--jobs', type=int, default=4)
    ap.add_argument('--mode', type=int); ap.add_argument('--no-irq', action='store_true'); ap.add_argument('--keep'); ap.add_argument('--ops', type=int); ap.add_argument('-v', action='store_true'); a = ap.parse_args(); bad = 0; T = {}
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for seed, mode, e, info in ex.map(run, [(a.tb, s, a.mode, False if a.no_irq else None, a.keep, a.ops) for s in range(a.base, a.base + a.seeds)]):
            for k, x in info.items(): T[k] = max(T.get(k, 0), x) if k == 'dmawait' else T.get(k, 0) + x
            if e: bad += 1; print(f'  FAIL seed {seed} mode {mode}: {e}', flush=True) if bad <= 12 else None
            elif a.v: print(f'  ok   seed {seed} mode {mode} {info}', flush=True)
    if a.seeds >= 40 and a.mode is None:                                                          # (in 13 and 9 of 40 programs, median of 60 days; by chance in none at all: about once in 25,000 runs)
        for k, x in (('wraps', 'block through 64 KB'), ('wp0', 'write to a read-only page with CR0.WP = 0')):
            if not T.get(k): bad += 1; print(f'  FAIL no {x} in all these programs')
    print(f"=== REP INS / OUTS: {a.seeds - bad}/{a.seeds} programs right; " + ', '.join(f'{v:,} {k}' for k, v in T.items()) + ' ==='); sys.exit(bad != 0)
