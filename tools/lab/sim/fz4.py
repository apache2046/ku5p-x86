#!/usr/bin/env python3
# Random programs: protected mode + 4 KiB paging + timer interrupts on the simulator, flat run in Unicorn as reference.
# usage: fz.py <tb> <first seed> <count> [key=value ...]
import os, random, re, struct, subprocess, sys
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32
from unicorn.x86_const import *

D = os.path.dirname(os.path.abspath(__file__))
TB, SEED0, COUNT = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
OPT = dict(a.split("=") for a in sys.argv[4:])
DATA, DSIZE = 0x400000, 0x180000
SH, SHSZ = 0x560000, 0x20000
FB, FBSZ = 0x600000, 0x40000
CORE, DONE = 0x2000, 0x1F00
R = ["eax", "ecx", "edx", "esi", "edi", "ebp"]
R8 = {"eax": "al", "ecx": "cl", "edx": "dl"}
UCR = [UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX, UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI]
RN = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]

HEAD = r"""
BITS 16
ORG 0x1000
sectalign off
start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    lgdt [gdtr]
    mov eax, cr0
    or  eax, 1
    mov cr0, eax
    jmp dword 0x0008:pm32
BITS 32
pm32:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x0001F000
    lidt [idtr]
    mov eax, isr
    mov [0x20000+0x20*8], ax
    mov word [0x20000+0x20*8+2], 8
    mov word [0x20000+0x20*8+4], 0x8E00
    shr eax, 16
    mov [0x20000+0x20*8+6], ax
    mov eax, pf
    mov [0x20000+14*8], ax
    mov word [0x20000+14*8+2], 8
    mov word [0x20000+14*8+4], 0x8E00
    shr eax, 16
    mov [0x20000+14*8+6], ax
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
%if PAGING
    or  eax, 0x80000000
%endif
    mov cr0, eax
    jmp .pg
.pg:
%if IRQ
    mov al, 0x80
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti
%endif
%if RING3
    mov eax, tss
    mov [gdt+0x28+2], ax
    shr eax, 16
    mov [gdt+0x28+4], al
    mov [gdt+0x28+7], ah
    mov dword [tss+4], 0x1E000
    mov dword [tss+8], 0x10
    mov ax, 0x28
    ltr ax
%endif
%assign v 0
%rep 4
%assign w 0x30+v
    mov eax, sh %+ v
    mov [0x20000+w*8], ax
    mov word [0x20000+w*8+2], 8
    mov word [0x20000+w*8+4], 0xEE00
    shr eax, 16
    mov [0x20000+w*8+6], ax
%assign v v+1
%endrep
%if RING3
    mov ax, 0x23
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    push dword 0x23
    push dword 0x1F000
    push dword 0x202
    push dword 0x1B
    push dword core
    iretd
%else
    jmp core
%endif
%macro IRT 0
%ifdef UC
    ret
%else
    iretd
%endif
%endmacro
%macro SYSC 1
%ifdef UC
    call sh%1
%else
    int 0x30+%1
%endif
%endmacro
%macro FARC 2
%ifdef UC
    call %2
%elif RING3
    call %1+3:%2
%else
    call %1:%2
%endif
%endmacro
%macro FRET 0
%ifdef UC
    ret
%else
    o32 retf
%endif
%endmacro
%macro B16 0
%ifndef UC
BITS 16
%endif
%endmacro
sh0:
%ifndef UC
    invlpg [0x412000]
%endif
    IRT
sh1:
%ifndef UC
    push eax
    mov eax, cr3
    mov cr3, eax
    pop eax
%endif
    IRT
sh2:
    add dword [0x400200], 7
    mov eax, [0x400204]
    xor edx, eax
    IRT
sh3:
    pushad
%ifndef UC
    push ds
    push es
    mov ax, 0x10
    mov ds, ax
    mov es, ax
%endif
    add [0x4003C0], ecx
    mov eax, [0x4003C4]
    add [0x4013C0], eax
%ifndef UC
    pop es
    pop ds
%endif
    popad
    IRT
pf:
    push eax
    push ecx
    mov eax, cr2
    shr eax, 12
    lea ecx, [eax*4+0x41000]
    or dword [ecx], 1
    inc dword [pfcnt]
    pop ecx
    pop eax
    add esp, 4
    iretd
isr:
    push eax
    inc dword [irqcnt]
    mov eax, [irqcnt]
    cmp eax, 3000
    ja .no
    imul eax, eax, 73
    and eax, 0xFF
    or  al, IRQ_MIN
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
.no: pop eax
    iretd
align 8
irqcnt: dd 0
pfcnt: dd 0
align 4
tss: times 26 dd 0
    dd 0xFFFFFFFF
align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
    dq 0x00CFFA000000FFFF
    dq 0x00CFF2000000FFFF
    dq 0x0000890000000067
    dq 0x008F9A000000FFFF
    dq 0x008FFA000000FFFF
gdtx: times 5 dq 0
gdtr: dw 103
    dd gdt
idtr: dw 0x7FF
    dd 0x20000
%macro INVL 1
%ifdef UC
    nop
%else
    invlpg [0x400000+%1]
%endif
%endmacro
%macro RELOAD_CR3 0
%ifdef UC
    nop
%else
    push eax
    mov eax, cr3
    mov cr3, eax
    pop eax
%endif
%endmacro
%macro SEGLD 1
%ifdef UC
    nop
%elif 0
%else
    push %1
    pop %1
%endif
%endmacro
    times 0xF00-($-$$) db 0
done:
    cli
    out 0xF4, al
    hlt
    times 0x1000-($-$$) db 0
core:
"""

class Gen:
    def __init__(s, rng):
        s.r, s.n, s.o = rng, 0, []
        s.mask = rng.choice([0xFF0FC, 0xFF0FC, 0xFF01C, 0x3FF0C & 0xFFFFC, 0xFFC, 0xFE0FC, 0x7F07C])
        s.w = {k: rng.choice([0, 1, 1, 2, 4]) for k in ("load", "store", "rmw", "alu", "chain", "mul", "div", "shd", "br", "brel", "stk", "call", "rep",
                                                         "fp", "fpt", "cross", "inv", "cr3", "seg", "gdtw", "flags", "ptw", "sub", "fwd", "lock", "clisti", "sysc", "farc", "icall", "smc", "shl", "shs", "fbs", "fbl", "fbr")}
        s.f16 = 0
        for k in ("sysc", "farc", "smc", "icall"): s.w[k] = min(s.w[k], 1)
        s.w["shl"] += 1; s.w["shs"] += 1; s.w["fbs"] += 3; s.w["fbl"] = min(s.w["fbl"], 1) + 1; s.w["fbr"] = min(s.w["fbr"], 2)
        if R3:
            for k in ("inv", "cr3", "clisti", "ptw"): s.w[k] = 0
        s.w["load"] += 3; s.w["store"] += 2; s.w["br"] += 2
        for k in ("cr3", "clisti", "seg", "ptw", "inv", "lock"): s.w[k] = min(s.w[k], 1)
        if "only" in OPT: s.w = {k: (v + 1 if k in OPT["only"].split(",") else 0) for k, v in s.w.items()}
    def e(s, *l): s.o += ["    " + x for x in l]
    def reg(s, *no): return s.r.choice([x for x in R if x not in no])
    def lab(s): s.n += 1; return "L%d" % s.n
    def rnd(s): s.e("imul ebx, ebx, 1103515245", "add ebx, 12345")
    def addr(s, *no):
        a = s.reg(*no)
        if s.r.random() < .6: s.rnd()
        s.e("mov %s, ebx" % a, "shr %s, %d" % (a, s.r.randint(6, 12)), "and %s, 0x%x" % (a, s.mask))
        for _ in range(s.r.choice([0, 0, 0, 1, 2, 3, 5, 8])): s.e("lea %s, [%s+4]" % (a, a))
        d = s.r.choice([0, 0, 4, 8, 16, 28, 32, 60, 1, 2, 3, 30])
        return a, "[0x%x+%s]" % (DATA + d, a)
    def item(s, depth):
        k = s.r.choices(list(s.w), list(s.w.values()))[0]
        r = s.r
        if k == "load":
            a, m = s.addr(); d = s.reg()
            s.e(r.choice(["mov %s, %s", "mov %s, %s", "add %s, %s", "xor %s, %s", "movzx %s, byte %s", "movsx %s, word %s"]) % (d, m))
        elif k == "store":
            a, m = s.addr(); d = s.reg(a)
            s.e(r.choice(["mov %s, %s" % (m, d), "mov %s, %s" % (m, d), "mov byte %s, 0x%x" % (m, r.getrandbits(7)), "mov word %s, 0x%x" % (m, r.getrandbits(15)), "mov %s, bx" % m, "mov %s, bl" % m]))
        elif k == "fwd":
            a, m = s.addr(); d = s.reg(a); d2 = s.reg(a)
            s.e("mov %s, %s" % (m, d), r.choice(["mov %s, %s", "movzx %s, byte %s", "movzx %s, word %s", "add %s, %s"]) % (d2, m))
        elif k == "rmw":
            a, m = s.addr(); d = s.reg(a)
            s.e(r.choice(["add %s, %s" % (m, d), "xor %s, %s" % (m, d), "inc dword %s" % m, "sub dword %s, 5" % m, "not dword %s" % m]))
        elif k == "alu":
            for _ in range(r.randint(1, 4)):
                a, b = s.reg(), s.reg(); s.e("%s %s, %s" % (r.choice(["add", "sub", "xor", "and", "or", "mov"]), a, b))
        elif k == "chain":
            a = s.reg()
            for _ in range(r.randint(2, 12)): s.e(r.choice(["add %s, 3", "lea %s, [" + a + "*2+1]", "ror %s, 3", "xor %s, 0x55"]) % a)
        elif k == "mul":
            for _ in range(r.randint(1, 3)): s.e("imul %s, %s, 0x%x" % (s.reg(), s.reg(), r.getrandbits(16)))
            if r.random() < .3: s.e("mul %s" % s.reg())
        elif k == "div":
            v = r.choice(["ecx", "esi", "edi", "ebp"])
            if r.random() < .5: s.e("or %s, 1" % v, "xor edx, edx", "div %s" % v)
            else: s.e("and %s, 0xFFFF" % v, "or %s, 1" % v, "and eax, 0x7FFFFFFF", "cdq", "idiv %s" % v)
        elif k == "shd":
            for _ in range(r.randint(1, 3)):
                a, b = s.reg("ecx"), s.reg()
                s.e(r.choice(["shld %s, %s, cl", "shrd %s, %s, cl", "shld %s, %s, 7", "shrd %s, %s, 13"]) % (a, b))
                if r.random() < .4: s.e("imul %s, %s, 77" % (s.reg("ecx"), s.reg()))
        elif k in ("br", "brel") and depth < 3:
            l1, l2 = s.lab(), s.lab(); t = r.choice(["ebx", "ebx", s.reg()])
            if r.random() < .5: s.rnd()
            if r.random() < .3:
                a, m = s.addr(); s.e("test dword %s, 0x%x" % (m, 1 << r.randint(0, 30)))
            else: s.e("test %s, 0x%x" % (t, 1 << r.randint(9, 30)))
            s.e("%s %s" % (r.choice(["jz", "jnz"]), l1))
            for _ in range(r.randint(1, 3)): s.item(depth + 1)
            if k == "brel":
                s.e("jmp " + l2); s.o.append(l1 + ":")
                for _ in range(r.randint(1, 3)): s.item(depth + 1)
                s.o.append(l2 + ":")
            else: s.o.append(l1 + ":")
        elif k == "stk":
            a, b = s.reg(), s.reg()
            if r.random() < .15: s.e("pushad", "add dword [esp+28], 3", "popad")
            else: s.e("push %s" % a, "push %s" % b, "pop %s" % s.reg(), "pop %s" % s.reg())
        elif k == "call": s.e("call fn%d" % r.randint(0, NFN - 1)) if not s.f16 else s.rnd()
        elif k == "icall":
            if s.f16: return s.rnd()
            s.rnd(); a = s.reg(); s.e("mov %s, ebx" % a, "shr %s, %d" % (a, r.randint(10, 24)), "and %s, 7" % a)
            if r.random() < .5: s.e("call [ftab+%s*4]" % a)
            else: s.e("lea %s, [%s*4+4]" % (a, a), "call [ftab+%s-4]" % a)     # no code address in a register (they differ, too)
        elif k == "farc":
            if s.f16: return s.rnd()
            if r.random() < .3: s.e("FARC 0x%x, ff%d" % (0x18 if R3 else 8, r.randint(0, 1)))
            else: s.e("FARC 0x%x, fs%d" % (0x38 if R3 else 0x30, r.randint(0, 1)))
        elif k == "sysc": s.e("SYSC %d" % r.randint(0, 3))
        elif k == "smc":
            t = r.choice(["fn%d" % r.randint(0, NFN - 1), "top", "ff0", "fs1", "fn%d+%d" % (r.randint(0, NFN - 1), r.randint(0, 40))])
            s.e("mov al, [%s]" % t, "mov [%s], al" % t, "mov al, 0x5A")   # code bytes differ between the two binaries: do not keep them
        elif k in ("fbs", "fbl"):
            a = s.reg(); s.rnd(); s.e("mov %s, ebx" % a, "shr %s, %d" % (a, r.randint(6, 12)), "and %s, 0x%x" % (a, r.choice([0x3F0FC, 0x3FFFC, 0x00FFC, 0x3F01F])))
            d = s.reg(a)
            for q in range(r.randint(1, 6) if k == "fbs" else r.randint(1, 2)):
                o = FB + r.choice([4 * q, 4 * q, 4 * r.randint(0, 7), r.randint(0, 31)])
                if k == "fbs": s.e(r.choice(["mov [0x%x+%s], %s" % (o, a, d), "mov [0x%x+%s], %s" % (o, a, d), "mov [0x%x+%s], bx" % (o, a), "mov byte [0x%x+%s], %d" % (o, a, q + 1), "add [0x%x+%s], %s" % (o, a, d)]))
                else: s.e(r.choice(["mov %s, [0x%x+%s]", "movzx %s, byte [0x%x+%s]", "add %s, [0x%x+%s]"]) % (d, o, a))
        elif k == "fbr":
            s.rnd(); s.e("mov ecx, ebx", "shr ecx, %d" % r.randint(8, 20), "and ecx, %d" % r.choice([3, 7, 15, 63]))
            s.e("mov edi, ebx", "shr edi, 8", "and edi, 0x3F0FF" if r.random() < .3 else "and edi, 0x3F0FC", "add edi, 0x%x" % FB)
            m = r.random()
            if m < .7: s.e("mov esi, ebx", "shr esi, 7", "and esi, 0xFF0FC", "add esi, 0x%x" % DATA)
            else: s.e("mov esi, ebx", "shr esi, 7", "and esi, 0x3F0FC", "add esi, 0x%x" % FB)      # screen to screen
            s.e(r.choice(["a32 rep movsd", "a32 rep movsd", "a32 rep stosd", "a32 rep stosd", "a32 rep stosb", "a32 rep movsb"]))
        elif k in ("shl", "shs"):
            a = s.reg(); s.rnd(); s.e("mov %s, ebx" % a, "shr %s, %d" % (a, r.randint(6, 12)), "and %s, 0x%x" % (a, SM))
            for _ in range(r.choice([0, 0, 1, 3])): s.e("ror %s, 1" % a, "rol %s, 1" % a)
            d = s.reg(a)
            for q in range(r.randint(1, 3)):
                if k == "shl": s.e(r.choice(["mov %s, [0x%x+%s]", "add %s, [0x%x+%s]", "xor %s, [0x%x+%s]"]) % (d, SH + 4 * r.randint(0, 3), a))
                else: s.e(r.choice(["mov [0x%x+%s], %s", "add [0x%x+%s], %s"]) % (SH + 8 * r.randint(0, 3), a, d))
        elif k == "rep":
            s.rnd()
            s.e("mov ecx, ebx", "shr ecx, %d" % r.randint(8, 20), "and ecx, %d" % r.choice([3, 7, 15, 63, 127]))
            for q in ("esi", "edi"): s.e("mov %s, ebx" % q, "shr %s, %d" % (q, r.randint(6, 12)), "and %s, 0x%x" % (q, s.mask), "add %s, 0x%x" % (q, DATA + r.choice([0, 0, 4, 16, 3])))
            s.e(r.choice(["a32 rep movsd", "a32 rep movsd", "a32 rep stosd", "a32 rep stosd", "a32 rep movsb", "a32 rep stosb", "a32 repe cmpsd", "a32 repne scasd"]))
        elif k == "fp":
            a, m = s.addr(); s.e("fild dword %s" % m); a, m = s.addr(); s.e("fild dword %s" % m)
            for _ in range(r.randint(1, 4)): s.e(r.choice(["fadd st0, st1", "fmul st0, st1", "fdiv st0, st1", "fsqrt", "fsub st0, st1", "fdivr st0, st1", "fxch", "fabs", "fld1\n    faddp"]))
            s.e(r.choice(["fdivp", "faddp", "fmulp", "fdivrp"])); a, m = s.addr(); s.e(r.choice(["fistp dword %s", "fstp qword %s", "fstp tword %s", "fistp qword %s"]) % m)
        elif k == "fpt":
            s.e("fild dword [0x%x]" % (DATA + 4 * r.randint(0, 60)), r.choice(["fsin", "fcos", "f2xm1", "fsqrt", "fdiv st0, st0", "fld1\n    fpatan", "fld1\n    fxch\n    fyl2x"]), "fstp st0")
        elif k == "cross":
            a = s.reg(); s.rnd(); s.e("mov %s, ebx" % a, "shr %s, 9" % a, "and %s, 0xFF000" % a)
            m = "[0x%x+%s]" % (DATA + 0xFFC + r.randint(1, 3), a); d = s.reg(a)
            s.e(r.choice(["mov %s, %s" % (d, m), "mov %s, %s" % (m, d), "add %s, %s" % (m, d), "add %s, %s" % (d, m)]))
        elif k == "inv":
            a, m = s.addr(); s.e("INVL %s" % a)
        elif k == "cr3": s.e("RELOAD_CR3")
        elif k == "ptw":            # clear A/D of a page, INVLPG, use it
            a = s.reg(); b = s.reg(a); s.rnd()
            s.e("mov %s, ebx" % a, "shr %s, 13" % a, "and %s, 0xFF" % a, "and dword [0x42000+%s*4], 0xFFFFFF%s" % (a, r.choice(["9F", "9E", "9E"])), "shl %s, 12" % a, "INVL %s" % a)
            for _ in range(r.randint(1, 3)): s.e(r.choice(["mov %s, [0x%x+%s]" % (b, DATA + 4 * r.randint(0, 15), a), "mov [0x%x+%s], %s" % (DATA + 4 * r.randint(0, 15), a, b)]))
        elif k == "seg": s.e("SEGLD %s" % r.choice(["ds", "es", "fs", "es"]))
        elif k == "gdtw": s.e("mov [gdtx+%d], ebx" % r.choice([4, 12, 20, 36]))
        elif k == "flags": s.e("pushfd", "popfd")
        elif k == "sub": s.e("test ebx, 0x4000", "setz al", "adc edx, 1") if r.random() < .5 else s.e("cmp esi, edi", "cmovb ecx, edx", "sbb ebp, 3")
        elif k == "lock":
            a, m = s.addr("eax"); d = s.reg(a, "eax"); s.e(r.choice(["xchg %s, %s" % (m, d), "lock xadd %s, %s" % (m, d), "lock cmpxchg %s, %s" % (m, d), "bts dword %s, 5" % m]))
        elif k == "clisti": s.e("cli"); s.item(3); s.e("sti") if IRQ else None
        else: s.rnd()

def gen(rng):
    g = Gen(rng); g.o = []
    for r in R + ["ebx"]: g.e("mov %s, 0x%x" % (r, rng.getrandbits(32)))
    g.e("fninit", "cld", "mov dword [0x30000], %d" % int(OPT.get("loops", 25)), "jmp near top")
    g.o.append("align 4\nftab: dd " + ", ".join("fn%d" % rng.randint(0, NFN - 1) for _ in range(8)))
    for nm in ("ff0", "ff1", "fs0", "fs1"):
        g.o.append("align 16\n%s:" % nm); g.f16 = 1
        if nm[1] == "s": g.o.append("B16")
        for _ in range(rng.randint(1, 5)): g.item(1)
        g.e("FRET"); g.f16 = 0; g.o.append("BITS 32")
    for f in range(NFN):
        g.o.append("align %d\nfn%d:" % (FAL, f))
        w = dict(g.w); g.w["call"] = g.w["icall"] = g.w["farc"] = 0
        for _ in range(rng.randint(1, 4)): g.item(1)
        g.w = w; g.e("ret")
    g.o.append("align 16\ntop:")
    for _ in range(rng.randint(10, int(OPT.get("items", 45)))): g.rnd() if rng.random() < .15 else g.item(0)
    g.e("dec dword [0x30000]", "jz near fin", "jmp top"); g.o.append("fin:"); g.e("jmp done")
    return "\n".join(g.o) + "\n"

PT = bytearray(0x3000)
struct.pack_into("<II", PT, 0, 0x41007, 0x42007)
for i in range(2048): struct.pack_into("<I", PT, 0x1000 + 4 * i, (((i - 0x600 + 0xE0000) if 0x600 <= i < 0x640 else i) << 12) | 7)
fails = 0
PID = os.getpid()
for seed in range(SEED0, SEED0 + COUNT):
    rng = random.Random(seed)
    IRQ = int(OPT.get("irq", rng.choice([0, 1, 1]))); PG = int(OPT.get("pg", 1))
    R3 = int(OPT.get("r3", rng.choice([0, 1]))); NFN = rng.choice([4, 6, 8]); FAL = rng.choice([16, 4096, 8192])
    SM = rng.choice([0x1F0E0, 0x1F000, 0x001E0, 0x1FFE0]); DMA = int(OPT.get("dma", rng.choice([0, 30, 200, 1000])))
    body = gen(rng)
    cfg = "%%define RING3 %d\n" % R3 + "%%define PAGING %d\n%%define IRQ %d\n%%define IRQ_MIN 0x%x\n" % (PG, IRQ, rng.choice([0x40, 0x60, 0xA0]))
    b = "%s/w%d" % (D, PID)
    open(b + ".asm", "w").write(cfg + HEAD + body)
    for fl, ext in (([], ".bin"), (["-DUC"], ".uc")):
        a = subprocess.run(["nasm", "-w-all", "-f", "bin", *fl, b + ".asm", "-o", b + ext], capture_output=True, text=True)
        if a.returncode: print("nasm", seed, a.stderr[:400]); sys.exit(2)
    data = bytearray(rng.randbytes(DSIZE))
    open(b + ".dat", "wb").write(data); PTX = bytearray(PT); pnp = rng.choice([.2, .6, 1])
    for i in list(range(0x400, 0x580)) + list(range(0x600, 0x640)):
        if rng.random() < pnp: PTX[0x1000 + 4 * i] &= 0xFE
    open(b + ".pt", "wb").write(PTX)
    uc = Uc(UC_ARCH_X86, UC_MODE_32); uc.mem_map(0, 0x800000)
    uc.mem_write(0x1000, open(b + ".uc", "rb").read()); uc.mem_write(DATA, bytes(data)); uc.reg_write(UC_X86_REG_ESP, 0x1F000)
    try: uc.emu_start(CORE, DONE, count=4000000)
    except Exception as ex: print("seed", seed, "unicorn:", ex, hex(uc.reg_read(UC_X86_REG_EIP)), uc.mem_read(uc.reg_read(UC_X86_REG_EIP), 8).hex(), [hex(uc.reg_read(x)) for x in UCR]); continue
    if uc.reg_read(UC_X86_REG_EIP) != DONE: print("seed", seed, "unicorn did not finish"); continue
    lat = str(rng.choice([4, 12, 30, 60]))
    cmd = [TB, "--sys-mode", "--mode16", "--bin", b + ".bin", "--load", "1000", "--entry", "1000", "--esp", "7000", "--ddr-lat", lat,
           "--max-cycles", "6000000", "--extra", "400000:" + b + ".dat", "--extra", "40000:" + b + ".pt", "--st-log", b + ".st"]
    if rng.random() < .5: cmd.append("--pipe")
    cmd += ["--mmio-test", "--lfb", "E0000000", "--lfb-out", b + ".fb"]
    if DMA: cmd += ["--dma", "%x:%x:%d" % (SH, SHSZ, DMA)]
    p = subprocess.run(cmd, capture_output=True, text=True); out = p.stdout + p.stderr
    why = ""
    if "STATUS=HALT" not in out: why = " ".join(l for l in out.splitlines() if l.startswith(("STATUS", "DEADLOCK", "DMA")) or "atal" in l or "rror" in l)[:300] or "rc=%d %s" % (p.returncode, out[-200:])
    else:
        rg = dict(t.split("=") for t in re.search(r"REGS\s+(.*)", out).group(1).split())
        d = ["%s=%s/%08x" % (n, rg[n], uc.reg_read(u)) for n, u in zip(RN, UCR) if int(rg[n], 16) != uc.reg_read(u)]
        for l in open(b + ".st"):
            c, ad, be, lo, hi = l.split(); ad = int(ad, 16); v = (int(hi, 16) << 32) | int(lo, 16); be = int(be, 16)
            for i in range(8):
                if (be >> i) & 1 and DATA <= ad + i < DATA + DSIZE: data[ad + i - DATA] = (v >> (8 * i)) & 255
        ref = uc.mem_read(DATA, DSIZE)
        if ref != data:
            bad = [i for i in range(DSIZE) if ref[i] != data[i]]; d.append("mem %d bytes, first %x" % (len(bad), DATA + bad[0]))
        fb = open(b + ".fb", "rb").read()[:FBSZ]; rf = bytes(uc.mem_read(FB, FBSZ))
        if fb != rf:
            bad = [i for i in range(FBSZ) if fb[i] != rf[i]]; d.append("frame buffer %d bytes, first %x" % (len(bad), bad[0]))
        why = " ".join(d)
    m = re.search(r"CYCLES=(\d+) INSNS=(\d+)", out)
    if why:
        fails += 1; k = "%s/fail_%d" % (D, seed)
        for ext in (".asm", ".bin", ".uc", ".dat", ".pt"): os.replace(b + ext, k + ext)
        open(k + ".cmd", "w").write(" ".join(cmd).replace(b, k) + "\n")
        print("FAIL seed", seed, "irq", IRQ, "r3", R3, "dma", DMA, "lat", lat, "pipe" in " ".join(cmd), why, flush=True)
        if fails >= int(OPT.get("maxfail", 8)): break
    elif OPT.get("v"): print("ok", seed, m.groups() if m else "", "irq", IRQ, "r3", R3, "fal", FAL, "dma", [l for l in out.splitlines() if l.startswith(("DMA", "LFB"))], flush=True)
print("done", SEED0, COUNT, "fails", fails, flush=True)
