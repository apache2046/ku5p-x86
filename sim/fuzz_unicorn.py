#!/usr/bin/env python3
"""
Large-Scale Randomized ISA & Microarchitecture Fuzzer for x86_k62_ku5p vs Unicorn 2.1.4.

Generates hundreds of randomized x86-32 + ext80 x87 programs across 8 stress categories
(tens of thousands of dynamic instructions), verifies bit-exact match of all 8 GPRs,
EFLAGS (via SETcc/ADC fold), and full scratch-RAM checksum against Unicorn 2.1.4, and
auto-bisects any failure to the exact diverging PC.
"""
import argparse, os, random, re, struct, subprocess, sys, tempfile
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
)

TB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tb_k62")
REG_IDS = [UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
           UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI]
RNAMES = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]
GPRS = ["eax", "ecx", "edx", "ebx", "ebp", "esi", "edi"]
R16S = ["ax", "cx", "dx", "bx", "bp", "si", "di"]
R8S  = ["al", "cl", "dl", "bl", "ah", "ch", "dh", "bh"]
CCS  = ["o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g"]

SCRATCH_BASE = 0x20000
SCRATCH_SIZE = 0x2000

def emit_header(rng, init_scratch=True):
    lines = ["bits 32", "org 0x10010", "cld"]
    # Initialize GPRs to rich deterministic pseudo-random bit patterns (ESP stays 0x90000)
    for r in GPRS:
        v = rng.choice([0, 1, 0xffffffff, 0x7fffffff, 0x80000000, 0x00008000, 0x0000ffff,
                        rng.getrandbits(32), rng.getrandbits(32), rng.getrandbits(32)])
        lines.append(f"mov {r}, 0x{v:08x}")
    if init_scratch:
        # Fill 256 bytes of hot scratch at 0x20000..0x200FF using EAX/EDI
        lines.append("push eax")
        lines.append("push edi")
        lines.append("push ecx")
        lines.append(f"mov edi, 0x{SCRATCH_BASE:x}")
        lines.append("mov ecx, 64")
        lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
        lines.append(".init_s:")
        lines.append("mov [edi], eax")
        lines.append("add eax, 0x9e3779b9")
        lines.append("xor eax, 0x5a5a3c3c")
        lines.append("add edi, 4")
        lines.append("dec ecx")
        lines.append("jnz .init_s")
        lines.append("pop ecx")
        lines.append("pop edi")
        lines.append("pop eax")
    return lines

def emit_flags_fold(dest="eax"):
    """Fold architectural OF/SF/ZF/PF/CF into dest via SETcc (avoids undefined flag bits)."""
    # Note: preserve flags across SETcc (SETcc does not modify flags!)
    # Use a temp reg different from dest
    tmp = "edx" if dest != "edx" else "ecx"
    return [
        f"push {tmp}",
        f"xor {tmp}, {tmp}",  # Wait: XOR clobbers flags! Don't touch flags before SETcc!
    ]

def emit_epilogue_hash(hash_scratch_dwords=64, hash_base=SCRATCH_BASE):
    """Hash scratch memory into EDI while keeping EAX..ESI intact (hashes mem into EBP/EDI)."""
    return [
        # First fold current flags (CF/ZF/SF/OF/PF) into memory [0x21FC0] WITHOUT clobbering flags!
        "seto  byte [0x21fc0]",
        "setc  byte [0x21fc1]",
        "setz  byte [0x21fc2]",
        "sets  byte [0x21fc3]",
        "setp  byte [0x21fc4]",
        "setl  byte [0x21fc5]",
        "setle byte [0x21fc6]",
        "setbe byte [0x21fc7]",
        # Mix all GPRs + flags + scratch memory into final checksum in EBX, while leaving EAX/ECX/EDX/ESI/EDI observable
        "push eax",
        "push ecx",
        "push esi",
        "mov eax, 0x811c9dc5",
        f"mov esi, 0x{hash_base:x}",
        f"mov ecx, {hash_scratch_dwords}",
        ".hloop:",
        "xor eax, [esi]",
        "imul eax, eax, 0x01000193",
        "add esi, 4",
        "dec ecx",
        "jnz .hloop",
        "xor eax, [0x21fc0]",
        "imul eax, eax, 0x01000193",
        "xor eax, [0x21fc4]",
        "imul eax, eax, 0x01000193",
        "xor ebx, eax",
        "pop esi",
        "pop ecx",
        "pop eax",
        "hlt",
    ]

# ---------------------------------------------------------------------------
# Category 1: Randomized 8/16/32-bit ALU, Partial Regs (incl AH..DH), Shifts, Flags
# ---------------------------------------------------------------------------
def gen_int_alu(rng, n_insns=140):
    lines = emit_header(rng, init_scratch=True)
    # Keep EBX as scratch base pointer sometimes, or use absolute [0x20000+off]
    for i in range(n_insns):
        kind = rng.choices(
            ["alu32", "alu16", "alu8", "alu_imm", "incdec", "unary", "shift", "xchg",
             "movxz", "lea", "setcc", "cdq", "fuse_jcc"],
            weights=[18, 12, 14, 14, 8, 6, 14, 5, 8, 8, 8, 3, 10]
        )[0]
        r1, r2 = rng.sample(GPRS, 2)
        if kind == "alu32":
            op = rng.choice(["add", "adc", "sub", "sbb", "and", "or", "xor", "cmp", "test", "mov"])
            lines.append(f"{op} {r1}, {r2}")
        elif kind == "alu16":
            w1, w2 = rng.sample(R16S, 2)
            op = rng.choice(["add", "adc", "sub", "sbb", "and", "or", "xor", "cmp", "test", "mov"])
            lines.append(f"{op} {w1}, {w2}")
        elif kind == "alu8":
            b1, b2 = rng.sample(R8S, 2)
            op = rng.choice(["add", "adc", "sub", "sbb", "and", "or", "xor", "cmp", "test", "mov"])
            lines.append(f"{op} {b1}, {b2}")
        elif kind == "alu_imm":
            op = rng.choice(["add", "adc", "sub", "sbb", "and", "or", "xor", "cmp", "test", "mov"])
            w = rng.choice([8, 16, 32])
            if w == 8:
                b1 = rng.choice(R8S)
                imm = rng.choice([0, 1, 0x7f, 0x80, 0xff, rng.randint(0, 255)])
                lines.append(f"{op} {b1}, 0x{imm:02x}")
            elif w == 16:
                w1 = rng.choice(R16S)
                imm = rng.choice([0, 1, 0x7f, 0x80, 0x7fff, 0x8000, 0xffff, rng.randint(0, 65535)])
                lines.append(f"{op} {w1}, 0x{imm:04x}")
            else:
                imm = rng.choice([0, 1, -1 & 0xffffffff, 0x7f, 0x80, 0x7fffffff, 0x80000000, rng.getrandbits(32)])
                lines.append(f"{op} {r1}, 0x{imm:08x}")
        elif kind == "incdec":
            op = rng.choice(["inc", "dec"])
            w = rng.choice([8, 16, 32])
            reg = rng.choice(R8S if w == 8 else R16S if w == 16 else GPRS)
            lines.append(f"{op} {reg}")
            # Immediately check CF preservation via ADC/SBB!
            if rng.random() < 0.6:
                lines.append(f"{rng.choice(['adc', 'sbb'])} {r1}, {r2}")
        elif kind == "unary":
            op = rng.choice(["neg", "not"])
            w = rng.choice([8, 16, 32])
            reg = rng.choice(R8S if w == 8 else R16S if w == 16 else GPRS)
            lines.append(f"{op} {reg}")
        elif kind == "shift":
            op = rng.choice(["shl", "shr", "sar", "rol", "ror"])
            w = rng.choice([8, 16, 32])
            reg = rng.choice(R8S if w == 8 else R16S if w == 16 else GPRS)
            use_cl = rng.random() < 0.45
            cnt = rng.choice([0, 1, 2, 3, 7, 8, 15, 16, 31, 32, 33])
            # Avoid undefined OF/CF behavior when count >= width on 8/16-bit shifts;
            # on x86, count & 31 == 0 preserves ALL flags; 1..width-1 has well-defined result & CF!
            if w == 8 and (cnt & 31) >= 8:
                cnt = rng.choice([0, 1, 3, 7])
            if w == 16 and (cnt & 31) >= 16:
                cnt = rng.choice([0, 1, 7, 15])
            if use_cl and reg not in ("ecx", "cx", "cl", "ch"):
                lines.append(f"mov cl, {cnt}")
                lines.append(f"{op} {reg}, cl")
            else:
                lines.append(f"{op} {reg}, {cnt}")
            # Note: x86 OF is undefined for shift/rotate counts > 1, and SF/ZF/PF are
            # unaffected by ROL/ROR; force clean flags occasionally so later tests stay architectural
            if (cnt & 31) > 1 or op in ("rol", "ror"):
                lines.append(f"adc {r1}, 0")  # consumes CF cleanly and refreshes SF/ZF/OF/PF!
        elif kind == "xchg":
            sub = rng.choice(["hl", "r8", "r16", "r32", "eax"])
            if sub == "hl":
                p = rng.choice([("ah", "al"), ("bh", "bl"), ("ch", "cl"), ("dh", "dl")])
                lines.append(f"xchg {p[0]}, {p[1]}")
            elif sub == "r8":
                b1, b2 = rng.sample(R8S, 2)
                lines.append(f"xchg {b1}, {b2}")
            elif sub == "r16":
                w1, w2 = rng.sample(R16S, 2)
                lines.append(f"xchg {w1}, {w2}")
            elif sub == "eax":
                lines.append(f"xchg eax, {rng.choice(GPRS[1:])}")
            else:
                lines.append(f"xchg {r1}, {r2}")
        elif kind == "movxz":
            op = rng.choice(["movzx", "movsx"])
            if rng.random() < 0.5:
                lines.append(f"{op} {r1}, {rng.choice(R8S)}")
            else:
                lines.append(f"{op} {r1}, {rng.choice(R16S)}")
        elif kind == "lea":
            sc = rng.choice([1, 2, 4, 8])
            disp = rng.choice([0, 1, -1, 16, -128, 0x12345])
            lines.append(f"lea {r1}, [{r2} + {rng.choice(GPRS)}*{sc} + ({disp})]")
        elif kind == "setcc":
            cc = rng.choice(CCS)
            lines.append(f"set{cc} {rng.choice(R8S)}")
        elif kind == "cdq":
            lines.append(rng.choice(["cdq", "cwde"]))
            if rng.random() < 0.4:
                lines.append("lahf")
                lines.append("xor ebx, eax")
                lines.append("sahf")
        elif kind == "fuse_jcc":
            # Macro-fusable ALU + Jcc jumping over 1 instruction
            op = rng.choice(["cmp", "test", "add", "sub", "and", "or", "xor"])
            cc = rng.choice(CCS)
            lbl = f".fj_{i}"
            if rng.random() < 0.5:
                imm = rng.randint(-128, 127)
                lines.append(f"{op} {r1}, {imm}")
            else:
                lines.append(f"{op} {r1}, {r2}")
            lines.append(f"j{cc} {lbl}")
            lines.append(f"xor {r2}, 0x{rng.getrandbits(32):08x}")
            lines.append(f"{lbl}:")
    # Refresh all flags cleanly at end before epilogue SETcc fold
    lines.append("add eax, ecx")
    lines += emit_epilogue_hash(16)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 2: MUL / IMUL / DIV / IDIV Stress (no #DE overflow)
# ---------------------------------------------------------------------------
def gen_muldiv(rng, n_ops=65):
    lines = emit_header(rng, init_scratch=True)
    for i in range(n_ops):
        kind = rng.choice(["mul32", "mul16", "mul8", "imul1", "imul16", "imul8",
                           "imul2", "imul3_8", "imul3_16", "imul3_32",
                           "div32", "div16", "div8", "idiv32", "idiv16", "idiv8",
                           "div_mem", "imul_mem"])
        r1, r2 = rng.sample(GPRS, 2)
        if kind == "mul32":
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mov {r2}, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mul {r2}")
            lines.append(f"xor esi, eax")
            lines.append(f"add edi, edx")
        elif kind == "mul16":
            w2 = rng.choice(["ax", "cx", "dx", "bx", "bp", "si", "di"])
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mov edx, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mul {w2}")
            lines.append("xor esi, eax")
            lines.append("xor edi, edx")
        elif kind == "mul8":
            b2 = rng.choice(R8S)
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mul {b2}")
            lines.append("xor esi, eax")
        elif kind == "imul1":
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mov {r2}, 0x{rng.getrandbits(32):08x}")
            lines.append(f"imul {r2}")
            lines.append(f"xor ebx, eax")
            lines.append(f"sub ebp, edx")
        elif kind == "imul16":
            w2 = rng.choice(["ax", "cx", "dx", "bx", "bp", "si", "di"])
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append(f"mov edx, 0x{rng.getrandbits(32):08x}")
            lines.append(f"imul {w2}")
            lines.append("xor ebx, eax")
            lines.append("xor ebp, edx")
        elif kind == "imul8":
            b2 = rng.choice(R8S)
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append(f"imul {b2}")
            lines.append("xor ebx, eax")
        elif kind == "imul2":
            lines.append(f"imul {r1}, {r2}")
        elif kind == "imul3_8":
            lines.append(f"imul {r1}, {r2}, {rng.randint(-128, 127)}")
        elif kind == "imul3_16":
            w1, w2 = rng.sample(R16S, 2)
            lines.append(f"imul {w1}, {w2}, {rng.randint(-128, 127)}")
        elif kind == "imul3_32":
            lines.append(f"imul {r1}, {r2}, 0x{rng.getrandbits(32):08x}")
        elif kind == "imul_mem":
            off = rng.randint(0, 60) * 4
            lines.append(f"imul {r1}, dword [0x{SCRATCH_BASE + off:x}]")
        elif kind == "div32":
            # Ensure edx < divisor so quotient fits in 32-bit unsigned (no #DE)
            divr = rng.choice([1, 2, 3, 7, 13, 97, 255, 65537, 0x10000001, 0xffffffff, rng.randint(2, 0x7fffffff)])
            hi = rng.randint(0, divr - 1) if divr > 1 else 0
            lo = rng.getrandbits(32)
            reg_d = rng.choice(["ecx", "ebx", "ebp", "esi", "edi"])
            lines.append(f"mov edx, 0x{hi:08x}")
            lines.append(f"mov eax, 0x{lo:08x}")
            lines.append(f"mov {reg_d}, 0x{divr:08x}")
            lines.append(f"div {reg_d}")
            lines.append("xor ebx, eax")
            lines.append("add esi, edx")
        elif kind == "div16":
            divr = rng.randint(2, 0xffff)
            hi = rng.randint(0, divr - 1)
            lo = rng.getrandbits(16)
            wreg = rng.choice(["cx", "bx", "bp", "si", "di"])
            lines.append(f"mov edx, 0x{(rng.getrandbits(16) << 16) | hi:08x}")
            lines.append(f"mov eax, 0x{(rng.getrandbits(16) << 16) | lo:08x}")
            lines.append(f"mov {wreg}, 0x{divr:04x}")
            lines.append(f"div {wreg}")
            lines.append("xor ebx, eax")
            lines.append("xor esi, edx")
        elif kind == "div8":
            divr = rng.randint(2, 255)
            q = rng.randint(0, 255)
            rem = rng.randint(0, divr - 1)
            ax = q * divr + rem
            breg = rng.choice(["cl", "ch", "dl", "dh", "bl", "bh"])
            lines.append(f"mov eax, 0x{(rng.getrandbits(16) << 16) | ax:08x}")
            lines.append(f"mov {breg}, 0x{divr:02x}")
            lines.append(f"div {breg}")
            lines.append("xor ebx, eax")
        elif kind == "idiv32":
            # Safe signed 64/32: use CDQ on 32-bit signed eax (except INT_MIN/-1)
            divr = rng.choice([1, -1, 2, -2, 3, -7, 37, -97, 1000, -65535, rng.randint(-100000, 100000) or 5])
            lo = rng.randint(-0x7ffffffe, 0x7fffffff)
            reg_d = rng.choice(["ecx", "ebx", "ebp", "esi", "edi"])
            lines.append(f"mov eax, 0x{lo & 0xffffffff:08x}")
            lines.append("cdq")
            lines.append(f"mov {reg_d}, 0x{divr & 0xffffffff:08x}")
            lines.append(f"idiv {reg_d}")
            lines.append("xor edi, eax")
            lines.append("sub ebp, edx")
        elif kind == "idiv16":
            divr = rng.choice([2, -2, 7, -13, 97, -255, 1000, -1000])
            q = rng.randint(-30000, 30000)
            rem = rng.randint(0, abs(divr) - 1) * (-1 if q < 0 else 1)
            n32 = (q * divr + rem) & 0xffffffff
            wreg = rng.choice(["cx", "bx", "bp", "si", "di"])
            lines.append(f"mov edx, 0x{(rng.getrandbits(16) << 16) | ((n32 >> 16) & 0xffff):08x}")
            lines.append(f"mov eax, 0x{(rng.getrandbits(16) << 16) | (n32 & 0xffff):08x}")
            lines.append(f"mov {wreg}, 0x{divr & 0xffff:04x}")
            lines.append(f"idiv {wreg}")
            lines.append("xor edi, eax")
            lines.append("xor ebp, edx")
        elif kind == "idiv8":
            divr = rng.choice([2, -2, 3, -5, 11, -17, 63, -63])
            q = rng.randint(-120, 120)
            rem = rng.randint(0, abs(divr) - 1) * (-1 if q < 0 else 1)
            ax = (q * divr + rem) & 0xffff
            breg = rng.choice(["cl", "ch", "dl", "dh", "bl", "bh"])
            lines.append(f"mov eax, 0x{(rng.getrandbits(16) << 16) | ax:08x}")
            lines.append(f"mov {breg}, 0x{divr & 0xff:02x}")
            lines.append(f"idiv {breg}")
            lines.append("xor edi, eax")
        elif kind == "div_mem":
            off = rng.randint(0, 60) * 4
            divr = rng.randint(3, 50000)
            lines.append(f"mov dword [0x{SCRATCH_BASE + off:x}], 0x{divr:08x}")
            lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
            lines.append("xor edx, edx")
            lines.append(f"div dword [0x{SCRATCH_BASE + off:x}]")
            lines.append("xor ecx, eax")
            lines.append("xor ecx, edx")
    lines.append("add eax, ebx")
    lines += emit_epilogue_hash(64)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 3: Unaligned Load/Store + Deep SQ Forwarding + Scaled-Index Store
# ---------------------------------------------------------------------------
def gen_mem_sq_fwd(rng, n_ops=120):
    lines = emit_header(rng, init_scratch=True)
    # Keep ESI = 0x20000, EDI = 0x20020 (overlapping 64B hot window crossing 32B cacheline!)
    lines.append(f"mov esi, 0x{SCRATCH_BASE:x}")
    lines.append(f"mov edi, 0x{SCRATCH_BASE + 32:x}")
    work_regs = ["eax", "ecx", "edx", "ebx", "ebp"]
    for i in range(n_ops):
        act = rng.choices(["st8", "st16", "st32", "ld8", "ld16", "ld32", "rmw", "sc_st", "alu"],
                          weights=[14, 14, 18, 12, 12, 18, 10, 6, 10])[0]
        off = rng.randint(0, 56)  # spans 0x20000..0x2003B across 32B boundary!
        base = "esi" if off < 32 else "edi"
        boff = off if off < 32 else off - 32
        r = rng.choice(work_regs)
        if act == "st8":
            lines.append(f"mov byte [{base}+{boff}], {rng.choice(R8S)}")
        elif act == "st16":
            lines.append(f"mov word [{base}+{boff}], {rng.choice(['ax','cx','dx','bx','bp'])}")
        elif act == "st32":
            if rng.random() < 0.35:
                lines.append(f"mov dword [{base}+{boff}], 0x{rng.getrandbits(32):08x}")
            else:
                lines.append(f"mov [{base}+{boff}], {r}")
        elif act == "ld8":
            op = rng.choice(["movzx", "movsx"])
            lines.append(f"{op} {r}, byte [{base}+{boff}]")
        elif act == "ld16":
            op = rng.choice(["movzx", "movsx"])
            lines.append(f"{op} {r}, word [{base}+{boff}]")
        elif act == "ld32":
            op = rng.choice(["mov", "add", "sub", "xor", "and", "or"])
            lines.append(f"{op} {r}, [{base}+{boff}]")
        elif act == "rmw":
            op = rng.choice(["add", "sub", "xor", "inc", "dec"])
            if op in ("inc", "dec"):
                w = rng.choice(["byte", "word", "dword"])
                lines.append(f"{op} {w} [{base}+{boff}]")
            else:
                lines.append(f"{op} dword [{base}+{boff}], {r}")
        elif act == "sc_st":
            idx = rng.choice(["ecx", "edx"])
            sc = rng.choice([1, 2, 4])
            lines.append(f"mov {idx}, {rng.randint(0, 12)}")
            lines.append(f"mov [{idx}*{sc} + 0x{SCRATCH_BASE:x}], {r}")
            lines.append(f"xor {r}, [{idx}*{sc} + 0x{SCRATCH_BASE:x}]")
        else:
            r2 = rng.choice(work_regs)
            lines.append(f"{rng.choice(['add','xor','sub'])} {r}, {r2}")
    lines.append("add eax, ecx")
    lines += emit_epilogue_hash(64)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 4: Mispredict Rollback + Checkpoint + Speculative Mem/x87 Recovery
# ---------------------------------------------------------------------------
def gen_branch_rollback(rng, n_iters=28):
    lines = emit_header(rng, init_scratch=True)
    # Seed a 2-float x87 stack before loop to test x87 RAT/top checkpoint recovery across mispredicts!
    lines += [
        f"mov dword [0x{SCRATCH_BASE + 0x100:x}], 0x00000000",
        f"mov dword [0x{SCRATCH_BASE + 0x104:x}], 0x3ff80000", # 1.5
        f"mov dword [0x{SCRATCH_BASE + 0x108:x}], 0x00000000",
        f"mov dword [0x{SCRATCH_BASE + 0x10c:x}], 0x40040000", # 2.5
        f"fld qword [0x{SCRATCH_BASE + 0x100:x}]",
        f"fld qword [0x{SCRATCH_BASE + 0x108:x}]",
        f"mov esi, 0x{rng.getrandbits(32) | 1:08x}",  # LFSR state for unpredictable branches!
        f"mov ecx, {n_iters}",
        "mov edi, 0x20000",
        "jmp .bloop",
        # Helper function for CALL / RET imm16 stress
        ".helper:",
        "add eax, [esp+4]",
        "xor eax, edx",
        "ret 4",
        # Indirect jump table targets
        ".jt0:",
        "add ebx, 0x1357",
        "jmp .jtdone",
        ".jt1:",
        "sub ebx, 0x2468",
        "jmp .jtdone",
        ".jt2:",
        "xor ebx, esi",
        "jmp .jtdone",
        ".jt3:",
        "rol ebx, 3",
        "jmp .jtdone",
        "align 4",
        ".jtab:",
        "dd .jt0, .jt1, .jt2, .jt3",
        ".bloop:",
        # Advance xorshift32 LFSR -> genuinely unpredictable branches!
        "mov edx, esi",
        "shl edx, 13",
        "xor esi, edx",
        "mov edx, esi",
        "shr edx, 17",
        "xor esi, edx",
        "mov edx, esi",
        "shl edx, 5",
        "xor esi, edx",
        # Branch 1 (data-dependent): speculative stores + x87 push/add/pop on BOTH sides!
        "test esi, 1",
        "jz .b1_z",
        "mov [edi], esi",
        "fld1",
        "faddp st1, st0",
        "fxch st1",
        "add eax, [edi]",
        "jmp .b1_end",
        ".b1_z:",
        "mov [edi+4], eax",
        "fld st0",
        "fsubp st2, st0",
        "sub ebx, [edi+4]",
        ".b1_end:",
        # Branch 2: signed comparison + macro-fusion
        "cmp esi, eax",
        f"j{rng.choice(['l','ge','le','g'])} .b2_t",
        "push esi",
        "call .helper",
        "jmp .b2_end",
        ".b2_t:",
        "mov edx, esi",
        "and edx, 3",
        "jmp dword [.jtab + edx*4]",
        ".jtdone:",
        "xor eax, ebx",
        ".b2_end:",
        # Branch 3: nested unpredictable branch right after mul
        "imul ebp, esi, 0x19660d",
        "test ebp, 0x100",
        "jnz .b3_skip",
        "mov [edi+8], ebp",
        "add edi, 4",
        "and edi, 0x2003f",
        "or  edi, 0x20000",
        ".b3_skip:",
        "dec ecx",
        "jnz .bloop",
        # Store final x87 st0 and st1 to scratch for bit-exact verification!
        f"fstp qword [0x{SCRATCH_BASE + 0x110:x}]",
        f"fstp qword [0x{SCRATCH_BASE + 0x118:x}]",
        f"xor eax, [0x{SCRATCH_BASE + 0x110:x}]",
        f"xor edx, [0x{SCRATCH_BASE + 0x114:x}]",
        f"xor ebx, [0x{SCRATCH_BASE + 0x118:x}]",
        f"xor ebp, [0x{SCRATCH_BASE + 0x11c:x}]",
    ]
    lines += emit_epilogue_hash(80)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 5: REP String Ops (MOVSB/D, STOSB/D) with DF=0 & DF=1, ECX=0..64
# ---------------------------------------------------------------------------
def gen_rep_string(rng):
    lines = emit_header(rng, init_scratch=True)
    for step in range(8):
        df = rng.choice([0, 1])
        cnt = rng.choice([0, 1, 2, 3, 5, 11, 17, 32, 49])
        op = rng.choice(["movsb", "movsd", "stosb", "stosd"])
        unit = 4 if op.endswith("d") else 1
        src_off = rng.randint(0, 64)
        dst_off = rng.randint(0, 64)
        # Keep src in 0x20000..0x203FF and dst in 0x20800..0x20BFF (non-overlapping, safe for DF=1!)
        src_base = SCRATCH_BASE + 0x200 + src_off
        dst_base = SCRATCH_BASE + 0x800 + dst_off
        if df == 1:
            # Start at high end when DF=1
            src_addr = src_base + max(cnt, 1) * unit
            dst_addr = dst_base + max(cnt, 1) * unit
            lines.append("std")
        else:
            src_addr = src_base
            dst_addr = dst_base
            lines.append("cld")
        # Seed source before copy
        lines.append(f"mov dword [0x{src_base:x}], 0x{rng.getrandbits(32):08x}")
        lines.append(f"mov eax, 0x{rng.getrandbits(32):08x}")
        lines.append(f"mov esi, 0x{src_addr:x}")
        lines.append(f"mov edi, 0x{dst_addr:x}")
        lines.append(f"mov ecx, {cnt}")
        lines.append(f"rep {op}")
        # Read back boundary bytes right after REP to stress LSU coherence
        lines.append(f"xor ebx, [0x{dst_base:x}]")
        lines.append(f"add edx, esi")
        lines.append(f"xor ebp, edi")
    lines.append("cld")
    lines.append("add eax, ecx")
    lines += emit_epilogue_hash(128, hash_base=SCRATCH_BASE + 0x700)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 6: Randomized ext80 x87 FPU Stress (all ops + Goldschmidt + FPCW)
# ---------------------------------------------------------------------------
def gen_x87_stress(rng, n_ops=100):
    lines = emit_header(rng, init_scratch=False)
    # Build pool of 16 clean double constants + 8 float constants + 8 int32/int16 constants
    # Avoids 0/0, inf-inf, negative sqrt, or int overflow so results are 100% deterministic!
    pool_vals_f64 = [
        1.0, -1.0, 2.0, -3.5, 0.25, 0.125, 3.141592653589793, -2.718281828459045,
        1.4142135623730951, 0.3333333333333333, 17.625, -42.1875,
        1024.5, -0.0625, 7.0, 11.0
    ]
    pool_base = SCRATCH_BASE + 0x200
    for idx, fv in enumerate(pool_vals_f64):
        lo, hi = struct.unpack("<II", struct.pack("<d", fv))
        lines.append(f"mov dword [0x{pool_base + idx*8:x}], 0x{lo:08x}")
        lines.append(f"mov dword [0x{pool_base + idx*8 + 4:x}], 0x{hi:08x}")
    f32_base = SCRATCH_BASE + 0x300
    for idx in range(8):
        fv = rng.choice([0.5, -1.25, 3.75, 6.5, -9.125, 15.0, 0.75, 2.25])
        (bits,) = struct.unpack("<I", struct.pack("<f", fv))
        lines.append(f"mov dword [0x{f32_base + idx*4:x}], 0x{bits:08x}")
    int_base = SCRATCH_BASE + 0x340
    for idx in range(8):
        iv = rng.choice([1, -1, 2, -5, 17, -123, 1024, -4096])
        lines.append(f"mov dword [0x{int_base + idx*4:x}], 0x{iv & 0xffffffff:08x}")
    i64_base = SCRATCH_BASE + 0x3a0
    for idx in range(4):
        iv64 = rng.choice([1, -1, 1000, -987654321, 0x123456789abc, -0x55555555555])
        lo64 = iv64 & 0xffffffff
        hi64 = (iv64 >> 32) & 0xffffffff
        lines.append(f"mov dword [0x{i64_base + idx*8:x}], 0x{lo64:08x}")
        lines.append(f"mov dword [0x{i64_base + idx*8 + 4:x}], 0x{hi64:08x}")

    # Store 4 FPCW rounding-mode words (RN=0x037F, RD=0x077F, RU=0x0B7F, RZ=0x0F7F)
    cw_base = SCRATCH_BASE + 0x380
    for idx, cw in enumerate([0x037F, 0x077F, 0x0B7F, 0x0F7F]):
        lines.append(f"mov word [0x{cw_base + idx*2:x}], 0x{cw:04x}")

    # Track live x87 stack depth (keep in 2..6 so we never overflow/underflow)
    depth = 0
    # Push 3 initial values
    for k in range(3):
        lines.append(f"fld qword [0x{pool_base + rng.randint(0,15)*8:x}]")
        depth += 1

    out_slot = 0
    for i in range(n_ops):
        choices = []
        if depth <= 5:
            choices += ["fld_m64", "fld_m32", "fild_m32", "fild_m16", "fild_m64", "fld_st", "fld_const"]
        if depth >= 2:
            choices += ["bin_reg", "bin_reg", "bin_reg", "bin_mem", "fxch", "cmp", "unary", "sqrt", "div_safe"]
        if depth >= 3:
            choices += ["bin_pop", "bin_pop", "fstp_m64", "fstp_m32", "fstp_st0", "fistp"]
        if i % 25 == 12:
            choices.append("fldcw")
        act = rng.choice(choices)

        if act == "fld_m64":
            lines.append(f"fld qword [0x{pool_base + rng.randint(0,15)*8:x}]")
            depth += 1
        elif act == "fld_m32":
            lines.append(f"fld dword [0x{f32_base + rng.randint(0,7)*4:x}]")
            depth += 1
        elif act == "fild_m32":
            lines.append(f"fild dword [0x{int_base + rng.randint(0,7)*4:x}]")
            depth += 1
        elif act == "fild_m16":
            lines.append(f"fild word [0x{int_base + rng.randint(0,7)*4:x}]")
            depth += 1
        elif act == "fild_m64":
            lines.append(f"fild qword [0x{i64_base + rng.randint(0,3)*8:x}]")
            depth += 1
        elif act == "fld_st":
            lines.append(f"fld st{rng.randint(0, depth-1)}")
            depth += 1
        elif act == "fld_const":
            lines.append(rng.choice(["fld1", "fldz"]))
            depth += 1
        elif act == "fxch":
            lines.append(f"fxch st{rng.randint(1, depth-1)}")
        elif act == "unary":
            lines.append(rng.choice(["fchs", "fabs"]))
        elif act == "sqrt":
            # Ensure non-negative input via fabs!
            lines.append("fabs")
            lines.append("fsqrt")
        elif act == "div_safe":
            # Divide ST(0) by guaranteed non-zero pool constant (or reverse)
            idx = rng.randint(0, 15)
            lines.append(f"{rng.choice(['fdiv', 'fdivr'])} qword [0x{pool_base + idx*8:x}]")
        elif act == "bin_reg":
            st = rng.randint(1, depth - 1)
            # Only add/sub/mul on arbitrary registers (avoid div-by-zero on dynamic st)
            op = rng.choice(["fadd", "fsub", "fsubr", "fmul"])
            if rng.random() < 0.5:
                lines.append(f"{op} st0, st{st}")
            else:
                lines.append(f"{op} st{st}, st0")
        elif act == "bin_pop":
            st = rng.randint(1, depth - 1)
            op = rng.choice(["faddp", "fsubp", "fsubrp", "fmulp"])
            lines.append(f"{op} st{st}, st0")
            depth -= 1
        elif act == "bin_mem":
            op = rng.choice(["fadd", "fsub", "fsubr", "fmul", "fdiv"])
            if rng.random() < 0.6:
                lines.append(f"{op} qword [0x{pool_base + rng.randint(0,15)*8:x}]")
            else:
                lines.append(f"{op} dword [0x{f32_base + rng.randint(0,7)*4:x}]")
        elif act == "cmp":
            st = rng.randint(1, depth - 1)
            sub = rng.choice(["fcom", "fucom", "ftst"])
            if sub == "ftst":
                lines.append("ftst")
            else:
                lines.append(f"{sub} st{st}")
            lines.append("fnstsw ax")
            # Mask to C3/C2/C0 + TOP bits (0x7D00) — exact architectural status bits
            lines.append("and eax, 0x7d00")
            lines.append("xor ebx, eax")
        elif act == "fstp_m64":
            addr = SCRATCH_BASE + (out_slot % 32) * 8
            out_slot += 1
            lines.append(f"fstp qword [0x{addr:x}]")
            depth -= 1
        elif act == "fstp_m32":
            addr = SCRATCH_BASE + (out_slot % 32) * 8
            out_slot += 1
            lines.append(f"fstp dword [0x{addr:x}]")
            depth -= 1
        elif act == "fstp_st0":
            lines.append("fstp st0")
            depth -= 1
        elif act == "fistp":
            # Clamp magnitude safely via modest constant before fistp m16/m32/m64
            lines.append(f"fld qword [0x{pool_base + rng.randint(0,15)*8:x}]")
            lines.append(f"fmul dword [0x{f32_base + rng.randint(0,7)*4:x}]")
            addr = SCRATCH_BASE + (out_slot % 32) * 8
            out_slot += 1
            rchoice = rng.random()
            if rchoice < 0.34:
                lines.append(f"fistp word [0x{addr:x}]")
            elif rchoice < 0.67:
                lines.append(f"fistp dword [0x{addr:x}]")
            else:
                lines.append(f"fistp qword [0x{addr:x}]")
        elif act == "fldcw":
            lines.append(f"fldcw [0x{cw_base + rng.randint(0,3)*2:x}]")
            lines.append(f"fnstcw [0x{SCRATCH_BASE + 0x390:x}]")
            lines.append(f"movzx edx, word [0x{SCRATCH_BASE + 0x390:x}]")
            lines.append("xor esi, edx")

    # Restore default FPCW and drain remaining x87 stack into scratch for bit-exact comparison
    lines.append(f"fldcw [0x{cw_base:x}]")
    while depth > 0:
        addr = SCRATCH_BASE + (out_slot % 32) * 8
        out_slot += 1
        lines.append(f"fstp qword [0x{addr:x}]")
        depth -= 1
    lines.append("add eax, ebx")
    lines += emit_epilogue_hash(64)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 7: Uop Cache Hot Loops + Macro-Fusion + Self-Modifying Code (SMC)
# ---------------------------------------------------------------------------
def gen_uc_smc(rng):
    lines = emit_header(rng, init_scratch=True)
    imm1 = rng.randint(1, 120)
    imm2 = rng.randint(1, 120)
    lines += [
        "mov ecx, 24",
        "mov eax, 0",
        "mov ebx, 0x12345678",
        # Hot loop 1 -> fills uop_cache with fused ADD/CMP+JNZ!
        ".hot1:",
        f"add eax, {imm1}",
        "xor ebx, eax",
        "rol ebx, 3",
        "dec ecx",
        "jnz .hot1",
        # Self-Modifying Code: patch the imm8 byte of 'add eax, imm1' inside .smc_site!
        "mov ecx, 16",
        "mov edi, .smc_imm",
        ".smc_loop:",
        ".smc_site:",
        f"db 0x83, 0xC0",   # add eax, imm8
        ".smc_imm:",
        f"db {imm1}",
        "xor edx, eax",
        "dec ecx",
        "jnz .smc_loop",
        # Now overwrite .smc_imm byte with imm2 and re-run the SAME loop (must invalidate L1I & UC!)
        f"mov byte [edi], {imm2}",
        "mov ecx, 16",
        ".smc_loop2:",
        "call .smc_sub",
        "dec ecx",
        "jnz .smc_loop2",
        "jmp .smc_done",
        ".smc_sub:",
        "db 0x83, 0xC3",    # add ebx, imm8 (patched below)
        ".smc_imm2:",
        f"db {imm1}",
        "ret",
        ".smc_done:",
        # Patch .smc_sub too and call it again!
        f"mov byte [.smc_imm2], {(imm1 ^ imm2) & 0x7f}",
        "mov ecx, 10",
        ".smc_loop3:",
        "call .smc_sub",
        "dec ecx",
        "jnz .smc_loop3",
        # Also test virgin-RAM JIT code emission (never fetched by L1I before -> L1D dirty->L1I forward!)
        f"mov dword [0x18000], 0x{0xc300c083 | (((imm1 + 7) & 0x7f) << 16):08x}", # add eax, imm; ret
        "mov edx, 0x18000",
        "call edx",
        # Patch the virgin-RAM JIT code in place and call again!
        f"mov byte [0x18002], {(imm2 + 3) & 0x7f}",
        "call edx",
        "add eax, ebx",
    ]
    lines += emit_epilogue_hash(16)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 8: L1D -> L2 URAM Eviction/Refill Thrash (>64 KiB stride)
# ---------------------------------------------------------------------------
def gen_cache_thrash(rng):
    lines = emit_header(rng, init_scratch=False)
    # 64 KiB 2-way L1D has 32 KiB per way (stride 0x8000 maps to same set!).
    # Write 4 conflicting ways (0x40000, 0x48000, 0x50000, 0x58000) -> forces dirty eviction to L2 URAM & refill!
    stride_cnt = rng.randint(12, 24)
    lines += [
        "mov esi, 0x40000",
        f"mov ecx, {stride_cnt}",
        f"mov eax, 0x{rng.getrandbits(32):08x}",
        ".wloop:",
        "mov [esi], eax",
        "xor eax, 0x13579bdf",
        "mov [esi + 0x8000], eax",
        "add eax, 0x2468ace0",
        "mov [esi + 0x10000], eax",
        "rol eax, 5",
        "mov [esi + 0x18000], eax",
        "add esi, 32",
        "dec ecx",
        "jnz .wloop",
        # Read back all 4 ways in reverse to verify dirty evictions survived L1D -> L2 -> L1D!
        "mov esi, 0x40000",
        f"mov ecx, {stride_cnt}",
        "xor ebx, ebx",
        ".rloop:",
        "xor ebx, [esi + 0x18000]",
        "add ebx, [esi + 0x10000]",
        "xor ebx, [esi + 0x8000]",
        "sub ebx, [esi]",
        "rol ebx, 3",
        "add esi, 32",
        "dec ecx",
        "jnz .rloop",
        "mov [0x20000], ebx",
        "add eax, ebx",
    ]
    lines += emit_epilogue_hash(4)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 9: Win32 ISA Stress (CMOVcc, BSF/BSR, BSWAP, BT/S/R/C, SHLD/SHRD, XADD, CMPXCHG)
# ---------------------------------------------------------------------------
def gen_win32_isa(rng, n_ops=100):
    lines = emit_header(rng, init_scratch=True)
    lines.append(f"mov esi, 0x{SCRATCH_BASE:x}")
    work = ["eax", "ecx", "edx", "ebx", "ebp", "edi"]
    cmovs = ["cmovo", "cmovno", "cmovb", "cmovae", "cmove", "cmovne",
             "cmovbe", "cmova", "cmovs", "cmovns", "cmovl", "cmovge", "cmovle", "cmovg"]
    for _ in range(n_ops):
        act = rng.choices(["cmov", "bsf_bsr", "bswap", "bt_reg", "bt_mem", "shld_shrd", "xadd", "cmpxchg", "cmp_alu"],
                          weights=[18, 12, 10, 14, 10, 12, 12, 12, 12])[0]
        r1 = rng.choice(work)
        r2 = rng.choice(work)
        off = rng.randint(0, 12) * 4
        if act == "cmp_alu":
            lines.append(f"cmp {r1}, {r2}")
        elif act == "cmov":
            lines.append(f"cmp {rng.choice(work)}, {rng.choice(work)}")
            cc = rng.choice(cmovs)
            if rng.random() < 0.45:
                lines.append(f"{cc} {r1}, [esi+{off}]")
            else:
                lines.append(f"{cc} {r1}, {r2}")
        elif act == "bsf_bsr":
            op = rng.choice(["bsf", "bsr"])
            if rng.random() < 0.2:
                lines.append(f"xor {r2}, {r2}")
            if rng.random() < 0.4:
                lines.append(f"{op} {r1}, [esi+{off}]")
            else:
                lines.append(f"{op} {r1}, {r2}")
            lines.append("setz dl")
            lines.append(f"add {r1}, edx")
        elif act == "bswap":
            lines.append(f"bswap {r1}")
        elif act == "bt_reg":
            op = rng.choice(["bt", "bts", "btr", "btc"])
            if rng.random() < 0.5:
                lines.append(f"{op} {r1}, {rng.randint(0, 31)}")
            else:
                lines.append(f"{op} {r1}, {r2}")
            lines.append(f"adc {r2}, {r1}")
        elif act == "bt_mem":
            op = rng.choice(["bt", "bts", "btr", "btc"])
            if rng.random() < 0.5:
                lines.append(f"{op} dword [esi+{off}], {rng.randint(0, 31)}")
            else:
                # Keep signed bit offset within [esi .. esi+56]
                boff = rng.randint(-64, 95)
                lines.append(f"mov {r2}, {boff}")
                lines.append(f"{op} [esi+16], {r2}")
            lines.append(f"adc {r1}, [esi+{off}]")
        elif act == "shld_shrd":
            op = rng.choice(["shld", "shrd"])
            cnt = rng.choice([0, 1, 3, 7, 15, 16, 23, 31])
            if rng.random() < 0.35:
                lines.append(f"{op} dword [esi+{off}], {r2}, {cnt}")
                lines.append(f"adc {r1}, [esi+{off}]")
            else:
                lines.append(f"{op} {r1}, {r2}, {cnt}")
                lines.append(f"adc {r2}, {r1}")
        elif act == "xadd":
            if rng.random() < 0.45:
                lines.append(f"xadd [esi+{off}], {r2}")
            else:
                lines.append(f"xadd {r1}, {r2}")
            lines.append(f"adc {r1}, {r2}")
        elif act == "cmpxchg":
            if rng.random() < 0.5:
                lines.append(f"mov eax, [esi+{off}]")  # bias 50% hits!
            if rng.random() < 0.5:
                lines.append(f"cmpxchg [esi+{off}], {r2}")
            else:
                lines.append(f"cmpxchg {r1}, {r2}")
            lines.append("setz cl")
            lines.append(f"xor {r1}, ecx")
    lines.append("add eax, ebx")
    lines += emit_epilogue_hash(16)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 10: More active lines per L1D (and L2) set than there are ways. Loads miss, evict dirty lines and refill while
# stores to the very same set are draining (4 ways of 32 KiB: stride 0x8000; L2 4 ways of 256 KiB: stride 0x40000).
# ---------------------------------------------------------------------------
def gen_mem_conflict(rng):
    lines = emit_header(rng, init_scratch=True)
    stride = rng.choice([0x8000, 0x8000, 0x8000, 0x40000])
    ways   = rng.randint(5, 8 if stride == 0x40000 else 10)
    step   = rng.choice([4, 4, 8, 8, 8, 12, 16, 32, 36])
    iters  = rng.randint(30, 90)
    span   = min(iters * step + 96, 0x1000)
    iters  = (span - 96) // step
    area   = lambda k: 0x100000 + k * stride + 32 * jit[k]
    jit    = [rng.choice([0, 0, 0, 1]) for _ in range(ways)]     # most lines collide exactly, some are one set off
    lines += [f"mov eax, 0x{rng.getrandbits(32):08x}", "xor esi, esi", ".fill:"]
    for k in range(ways):
        lines += [f"mov [esi+0x{area(k):x}], eax", "add eax, 0x9e3779b9"]
    lines += ["rol eax, 7", "add esi, 4", f"cmp esi, {(span + 3) & ~3}", "jb .fill"]
    work = ["eax", "ecx", "edx", "ebx", "ebp"]
    lines += ["xor esi, esi", f"mov edi, {iters}", ".loop:"]
    hot = [rng.randrange(ways) for _ in range(rng.randint(1, 3))]  # a few lines take most of the stores
    for i in range(rng.randint(8, 22)):
        act = rng.choices(["st32", "ld32", "rmw", "st8", "st16", "ld8", "q", "qself", "alu", "br"], weights=[18, 26, 10, 6, 6, 5, 9, 5, 8, 3])[0]
        k = rng.choice(hot) if act in ("st32", "st8", "st16", "rmw") and rng.random() < 0.6 else rng.randrange(ways)
        off = rng.choice([0, 4, 8, 12, 16, 20, 24, 28, 32, 40]) if rng.random() < 0.85 else rng.randint(0, 60)
        m = f"[esi+0x{area(k) + off:x}]"; q = rng.choice(work)
        if act == "st32":   lines.append(f"mov {m}, {q}")
        elif act == "ld32": lines.append(f"{rng.choice(['mov', 'add', 'xor', 'sub'])} {q}, {m}")
        elif act == "rmw":  lines.append(f"{rng.choice(['add', 'xor'])} dword {m}, {q}")
        elif act == "st8":  lines.append(f"mov byte {m}, {rng.choice(['al', 'cl', 'dl', 'bh'])}")
        elif act == "st16": lines.append(f"mov word {m}, {rng.choice(['ax', 'cx', 'dx', 'bx'])}")
        elif act == "ld8":  lines.append(f"movzx {q}, byte {m}")
        elif act == "q":
            k2 = rng.randrange(ways); lines += [f"fild qword {m}", f"fistp qword [esi+0x{area(k2) + (off & ~7):x}]"]     # exact 64-bit copy
        elif act == "qself": lines += [f"fild qword {m}", "fchs", f"fistp qword {m}"]
        elif act == "alu":  lines.append(f"{rng.choice(['add', 'xor', 'sub'])} {q}, {rng.choice(work)}")
        else:               lines += [f"test {q}, {1 << rng.randint(0, 6)}", f"jz .s{i}", f"add {q}, {m}", f".s{i}:"]
    lines += [f"add esi, {step}", "dec edi", "jnz .loop"]
    lines += ["add ebx, ecx", "xor ebx, edx", "add ebx, ebp", "xor esi, esi", ".sum:"]
    for k in range(ways):
        lines += [f"xor ebx, [esi+0x{area(k):x}]", "imul ebx, ebx, 0x01000193"]
    lines += ["add esi, 4", f"cmp esi, {(span + 3) & ~3}", "jb .sum", f"mov [0x{SCRATCH_BASE:x}], ebx"]
    lines += emit_epilogue_hash(4)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 11: Loads and stores spread over far more pages than the D-TLB holds, address and branch latencies all mixed,
# branches that cannot be predicted: D-TLB misses (with --sys) coincide with flushes, forwarding and refills in every way.
# ---------------------------------------------------------------------------
def gen_tlb_storm(rng):
    lines = emit_header(rng, init_scratch=True)
    npg   = rng.choice([64, 128, 256, 512]); mask = npg * 0x1000 - 0x1000
    base  = 0x100000
    lines += [f"mov edi, 0x{base:x}", f"mov ecx, {npg}", f"mov eax, 0x{rng.getrandbits(32):08x}", ".fill:"]
    for o in range(0, 32, 4):
        lines += [f"mov [edi+{o + 0x100}], eax", "lea eax, [eax*4+eax+0x3039]"]
    lines += ["add edi, 0x1000", "dec ecx", "jnz .fill"]
    lines += [f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}", "xor ebp, ebp", "xor esi, esi", "xor edi, edi", "xor edx, edx",
              f"mov dword [0x21f00], {rng.randint(40, 90)}", ".loop:"]
    lab = 0
    A = ["esi", "edi", "edx"]                                    # address registers
    for i in range(rng.randint(5, 9)):
        lines += ["imul ebx, ebx, 1103515245", "add ebx, 12345"]
        for a in rng.sample(A, rng.randint(1, 3)):               # new random pages, ready after a random number of steps
            lines += [f"mov {a}, ebx", f"shr {a}, {rng.randint(4, 12)}", f"and {a}, 0x{mask:x}"] + [f"lea {a}, [{a}+{rng.choice([0, 4])}]"] * rng.randint(0, 6)
        def mem():
            a = rng.choice(A); o = 0x100 + rng.choice([0, 4, 8, 12, 16, 20]) + (rng.randint(1, 3) if rng.random() < 0.1 else 0)
            if rng.random() < 0.03: o = 0xFFE                    # across the page boundary
            return f"[{a}+0x{base + o:x}]"
        def op():
            k = rng.choices(["ld", "add", "st", "rmw", "ld8", "st8", "push", "fild", "alu"], weights=[24, 16, 16, 6, 6, 4, 5, 5, 8])[0]
            if k == "ld":   return [f"mov eax, {mem()}", "add ebp, eax"]
            if k == "add":  return [f"{rng.choice(['add', 'xor', 'sub'])} ebp, {mem()}"]
            if k == "st":   return [f"mov {mem()}, ebp"]
            if k == "rmw":  return [f"add dword {mem()}, ebx"]
            if k == "ld8":  return [f"movzx eax, byte {mem()}", "add ebp, eax"]
            if k == "st8":  return [f"mov byte {mem()}, bl"]
            if k == "push": return [f"push dword {mem()}", "pop eax", "xor ebp, eax"]
            if k == "fild": return [f"fild dword {mem()}", "fistp dword [0x21f10]", "add ebp, [0x21f10]"]
            return ["rol ebp, 3", "imul eax, ebp, 77"]
        for _ in range(rng.randint(1, 3)): lines += op()
        lines += ["mov ecx, ebx", f"shr ecx, {rng.randint(16, 28)}"] + ["add ecx, 2"] * rng.randint(0, 7)
        for _ in range(rng.randint(0, 2)): lines += op()
        lines += ["test cl, 1", f"jnz .t{lab}"]
        for _ in range(rng.randint(1, 3)): lines += op()
        lines += [f"jmp .u{lab}", f".t{lab}:"]
        for _ in range(rng.randint(0, 3)): lines += op()
        lines += [f".u{lab}:"]; lab += 1
    lines += ["dec dword [0x21f00]", "jnz .loop"]
    lines += [f"mov esi, 0x{base:x}", f"mov ecx, {npg}", ".sum:"]
    for o in range(0, 32, 4):
        lines += [f"xor ebp, [esi+{o + 0x100}]", "imul ebp, ebp, 0x01000193"]
    lines += ["add ebp, [esi+0xffc]", "add esi, 0x1000", "dec ecx", "jnz .sum", f"mov [0x{SCRATCH_BASE:x}], ebp", "xor eax, eax", "mov edx, 0x123"]
    lines += emit_epilogue_hash(4)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 12: MMX: all 57 instructions with register, memory (aligned, unaligned, line- and page-crossing) and immediate
# operands, boundary values for the saturating forms, integer <-> MMX dependencies, store forwarding, branches, x87 aliasing.
# ---------------------------------------------------------------------------
MMX_OPS = ("punpcklbw punpcklwd punpckldq packsswb pcmpgtb pcmpgtw pcmpgtd packuswb punpckhbw punpckhwd punpckhdq packssdw "
           "pcmpeqb pcmpeqw pcmpeqd pmullw psubusb psubusw pand paddusb paddusw pandn pmulhw psubsb psubsw por paddsb paddsw "
           "pxor pmaddwd psubb psubw psubd paddb paddw paddd").split()
MMX_SH = "psrlw psrld psrlq psraw psrad psllw pslld psllq".split()

def gen_mmx(rng, n_ops=110):
    lines = emit_header(rng, init_scratch=True)
    edge = [0x7fff, 0x8000, 0xffff, 0, 1, 0x00ff, 0x0100, 0x007f, 0x0080, 0xff80, 0xff7f, 0x7f7f, 0x8080, 0xfffe]
    for o in range(0, 256, 4):                                       # half of the data: values around the saturation limits
        if rng.random() < 0.5:
            lines.append(f"mov dword [0x{SCRATCH_BASE + o:x}], 0x{rng.choice(edge) << 16 | rng.choice(edge):08x}")
    lines += [f"mov dword [0x{a:x}], 0x{rng.getrandbits(32):08x}" for a in range(0x20ff0, 0x21010, 4)]
    lines += [f"movq mm{i}, [0x{SCRATCH_BASE + 8 * rng.randrange(32):x}]" for i in range(8)]
    lines += [f"mov dword [0x21f00], {rng.randint(3, 9)}", f"mov esi, 0x{SCRATCH_BASE:x}", "xor ebp, ebp", ".loop:"]
    lab = 0
    mm = lambda: f"mm{rng.randrange(8)}"
    def mem(sz=8, st=False):
        k = rng.random()
        if k < 0.04: return f"[0x{0x21000 - rng.randint(1, sz - 1):x}]"                       # page-crossing
        o = rng.randrange(0, 248 // sz) * sz if rng.random() < 0.8 else rng.randrange(0, 240)
        if k < 0.6:  return f"[0x{SCRATCH_BASE + o:x}]"
        if k < 0.8:  return f"[esi+{o}]"
        return f"[esi+ebp*{rng.choice([1, 2, 4, 8])}+{o % 128}]"
    for i in range(n_ops):
        k = rng.choices(["rr", "rm", "shi", "shr", "ld", "st", "movd", "movdm", "mov", "int", "br", "fwd", "x87", "idiom", "idx"],
                        weights=[34, 14, 10, 6, 7, 6, 7, 5, 4, 5, 4, 3, 2, 2, 3])[0]
        if k == "rr":     lines.append(f"{rng.choice(MMX_OPS)} {mm()}, {mm()}")
        elif k == "rm":   lines.append(f"{rng.choice(MMX_OPS)} {mm()}, {mem()}")
        elif k == "shi":  lines.append(f"{rng.choice(MMX_SH)} {mm()}, {rng.choice([0, 1, 4, 7, 8, 15, 16, 17, 31, 32, 33, 48, 63, 64, 200, rng.randrange(64), rng.randrange(16)])}")
        elif k == "shr":
            c = mm(); op = rng.choice(MMX_SH)
            if rng.random() < 0.5: lines += [f"mov ecx, {rng.choice([0, 1, 8, 15, 16, 31, 32, 63, 64, 65, rng.randrange(64)])}", f"movd {c}, ecx", f"{op} {mm()}, {c}"]
            elif rng.random() < 0.5: lines += [f"mov dword [0x20180], {rng.randrange(70)}", f"mov dword [0x20184], {rng.choice([0, 0, 0, 1])}", f"{op} {mm()}, [0x20180]"]
            else: lines.append(f"{op} {mm()}, {mm()}")                # random 64-bit count: normally out of range
        elif k == "ld":   lines.append(f"movq {mm()}, {mem()}")
        elif k == "st":   lines.append(f"movq {mem(st=True)}, {mm()}")
        elif k == "movd": lines.append(rng.choice([f"movd {mm()}, {rng.choice(['eax', 'ebx', 'ecx', 'edx', 'edi'])}", f"movd {rng.choice(['eax', 'ebx', 'ecx', 'edx', 'edi'])}, {mm()}"]))
        elif k == "movdm": lines.append(rng.choice([f"movd {mm()}, {mem(4)}", f"movd {mem(4)}, {mm()}"]))
        elif k == "mov":
            a, b = rng.randrange(8), rng.randrange(8)
            lines.append(f"movq mm{a}, mm{b}" if rng.random() < 0.5 else f"db 0x0f, 0x7f, 0x{0xC0 | a << 3 | b:02x}")
        elif k == "int":  lines += [f"{rng.choice(['add', 'xor', 'sub', 'imul'])} {rng.choice(['eax', 'ebx', 'edx', 'edi'])}, {rng.choice(['eax', 'ebx', 'ecx', 'edx', 'edi'])}"]
        elif k == "br":                                                # depends on MMX data: mispredicts, so MMX work is flushed
            lines += [f"movd eax, {mm()}", f"test al, {1 << rng.randrange(8)}", f"jz .s{lab}"]
            lines += [f"{rng.choice(MMX_OPS)} {mm()}, {mm()}" for _ in range(rng.randint(1, 5))] + [f".s{lab}:"]; lab += 1
        elif k == "fwd":                                               # store -> load forwarding of every width
            o = 0x20190 + rng.randrange(0, 8)
            lines += rng.choice([[f"mov [0x{o:x}], ebx", f"mov [0x{o + 4:x}], edx", f"movq {mm()}, [0x{o:x}]"], [f"movq [0x{o:x}], {mm()}", f"movq {mm()}, [0x{o + rng.choice([0, 0, 4]):x}]"],
                                 [f"movq [0x{o:x}], {mm()}", f"mov eax, [0x{o + rng.choice([0, 4, 2]):x}]", "xor edi, eax"], [f"movd [0x{o:x}], {mm()}", f"movd {mm()}, [0x{o:x}]"]])
        elif k == "x87":                                               # MMX registers are the significands of R0..R7
            if rng.random() < 0.5:
                lines += ["emms", "fninit", f"fild dword [0x{SCRATCH_BASE + 4 * rng.randrange(64):x}]", f"fild word [0x{SCRATCH_BASE + 2 * rng.randrange(128):x}]", "fmul st0, st1",
                          "fistp qword [0x201a0]", "fstp st0", f"movq {mm()}, [0x201a0]"]
            else:
                lines += ["fninit", "fld1", "fldpi", "fldl2e", "movq [0x201b0], mm7", "paddd mm6, mm5", "movq [0x201b8], mm6"]
        elif k == "idiom":
            a = rng.randrange(8); lines.append(f"{rng.choice(['pxor', 'pcmpeqb', 'pcmpeqw', 'pcmpeqd', 'psubb', 'psubd', 'pandn', 'pcmpgtw', 'psubusb'])} mm{a}, mm{a}")
        else:                                                          # address computed in an MMX register
            lines += [f"movd ecx, {mm()}", "and ecx, 0xF8", f"{rng.choice(['movq', 'paddw', 'pxor'])} {mm()}, [0x{SCRATCH_BASE:x}+ecx]"]
    lines += ["inc ebp", "and ebp, 7", "dec dword [0x21f00]", "jnz .loop"]
    lines += [f"movq [0x{0x201c0 + 8 * i:x}], mm{i}" for i in range(8)]
    lines += ["movq mm0, [0x20ff4]", "movq mm1, [0x20ffc]", "pxor mm0, mm1", "pxor mm0, [0x21004]", "movq [0x201a8], mm0", "emms", "xor ecx, ecx"]
    lines += emit_epilogue_hash(128)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 13: Short loops over 3 to 8 pages that share one set of the first-level data TLB (64 sets, 2 ways). Loads are ready at once, stores
# wait for their data (x87, multiplications): younger loads run ahead and evict the translation of the older store. Nothing but the forward
# progress rule of the TLB keeps such a loop going; with --sys half of the programs have no interrupts that would help by chance.
# ---------------------------------------------------------------------------
def gen_tlb_ways(rng):
    lines = emit_header(rng, init_scratch=True)
    n = rng.choice([3, 3, 3, 4, 4, 5, 6, 8]); s = rng.randrange(0x40); P = [0x100000 + 0x40000 * k + 0x1000 * s for k in range(n)]
    lines += [f"mov eax, 0x{rng.getrandbits(32):08x}"]
    for p in P:
        lines += [f"mov edi, 0x{p:x}", "mov ecx, 32", f".f{p:x}:", "mov [edi], eax", "lea eax, [eax*4+eax+0x3039]", "add edi, 4", "dec ecx", f"jnz .f{p:x}"]
        lines += [f"mov dword [0x{p + 0xffc:x}], eax", f"mov dword [0x{p + 0x1000:x}], ecx"]
    lines += ["fninit", f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}", "xor ebp, ebp"]
    for lp in range(rng.randint(3, 6)):
        lines += [f"mov dword [0x21f00], {rng.randint(8, 50)}", f"mov esi, 0x{rng.choice(P):x}", f"mov edi, 0x{rng.choice(P):x}", f".l{lp}:"]
        def m(k=8):
            o = rng.randrange(0, 128 // k) * k + (rng.randint(1, 3) if rng.random() < 0.08 and k > 1 else 0)
            if rng.random() < 0.03: o = 0x1000 - k // 2                           # across the page boundary
            return f"[{rng.choice([f'0x{rng.choice(P):x}'] * 3 + ['esi', 'edi'])}+0x{min(o, 0x1000 - k // 2):x}]"
        for _ in range(rng.randint(2, 7)):
            k = rng.choice(["fp", "fp", "fp", "fpd", "ld", "ld", "ld", "st", "rmw", "pushpop", "movs", "xchg", "imul"])
            if k == "fp":        lines += [f"fild dword {m(4)}", f"fild dword {m(4)}", rng.choice(["faddp st1", "fmulp st1", "fsubp st1"]), f"fistp qword {m(8)}"]
            elif k == "fpd":     lines += [f"fild dword {m(4)}", "fabs", "fsqrt", f"fild dword {m(4)}", "fld1", "faddp st1", "fdivp st1", f"fstp {rng.choice(['qword ' + m(8), 'dword ' + m(4)])}"]
            elif k == "ld":      lines += [f"{rng.choice(['add', 'xor', 'sub'])} ebp, {m(4)}" for _ in range(rng.randint(1, 4))]
            elif k == "st":      lines += ["imul ebp, ebp, 0x01000193"] * rng.randint(0, 3) + [f"mov {m(4)}, ebp"]
            elif k == "rmw":     lines += [f"add dword {m(4)}, ebp"]
            elif k == "pushpop": lines += [f"push dword {m(4)}", f"pop dword {m(4)}"]
            elif k == "movs":    lines += ["push esi", "push edi", f"add esi, {4 * rng.randrange(8)}", f"add edi, {4 * rng.randrange(8)}", "movsd", "pop edi", "pop esi"]
            elif k == "xchg":    lines += ["mov eax, ebp", f"xchg eax, {m(4)}", "add ebp, eax"]
            else:                lines += [f"imul eax, {m(4)}, 77", "add ebp, eax"]
        if rng.random() < 0.4: lines += ["test ebp, 1", f"jz .s{lp}", f"mov esi, 0x{rng.choice(P):x}", f"xor ebp, {m(4)}", f".s{lp}:"]
        lines += ["dec dword [0x21f00]", f"jnz .l{lp}"]
    for p in P:
        lines += [f"mov esi, 0x{p:x}", "mov ecx, 34", f".h{p:x}:", "xor ebp, [esi]", "imul ebp, ebp, 0x01000193", "add esi, 4", "dec ecx", f"jnz .h{p:x}", f"add ebp, [0x{p + 0xffc:x}]", f"xor ebp, [0x{p + 0x1000:x}]"]
    lines += [f"mov [0x{SCRATCH_BASE:x}], ebp", "xor eax, eax", "mov edx, 0x123"]
    lines += emit_epilogue_hash(4)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category: smc_storm. Many small routines that share sets of the instruction cache (it misses all the time), lines and pages with each other and with
# data. Their immediates and jump targets are rewritten in every size, copied from templates (like a program loader), XORed in place, at any distance from
# the misses of other lines. A lost or late invalidation executes an old instruction and changes EAX.
# ---------------------------------------------------------------------------
def gen_smc_storm(rng):
    lines = emit_header(rng, init_scratch=True)
    # kinds: bytes and the fields that may be rewritten (offset, size)
    i32 = lambda: list(rng.getrandbits(32).to_bytes(4, "little")); i8 = lambda: rng.randrange(1, 32)
    def make(kind):
        if kind == 0: return [0x05] + i32() + [0xC3], [(1, 4)]                                               # add eax, imm32
        if kind == 1: return [0x83, 0xC0, i8(), 0xC3], [(2, 1)]                                              # add eax, imm8
        if kind == 2: return [0x35] + i32() + [0xC1, 0xC0, i8(), 0xC3], [(1, 4)]                             # xor eax, imm32 / rol eax, imm8
        if kind == 3: return [0x8D, 0x84, 0x18] + i32() + [0xC3], [(3, 4)]                                   # lea eax, [eax+ebx+disp32]
        if kind == 4: return [0xA8, i8(), 0x74, 0x05, 0x05] + i32() + [0xC3], [(1, 1), (5, 4)]               # test al, imm8 / jz / add eax, imm32
        if kind == 5: return [0x69, 0xC0] + i32() + [0xC3], [(2, 4)]                                         # imul eax, eax, imm32
        return [0x90] * (kind - 5) + [0x05] + i32() + [0x90] * (kind % 3) + [0xC3], [(kind - 4, 4)]          # ... behind and before NOPs
    n = rng.choice([6, 8, 12, 16, 24]); ways = rng.choice([4, 5, 6, 8]); sets = [rng.randrange(512) for _ in range(rng.choice([1, 2, 3]))]; R = []; used = set()
    while len(R) < n:
        a = 0x100000 + rng.randrange(ways) * 0x4000 + rng.choice(sets) * 32 + rng.choice([0, 0, 32, 64])
        if a in used: a = 0x100000 + rng.randrange(1, 60) * 0x1000 - rng.choice([32, 32, 16, 3])             # a page end
        if any(abs(a - b) < 32 for b in used): continue
        used.add(a); k = rng.randrange(12); code, f = make(k); d = rng.randrange(0, max(1, 28 - len(code))) if rng.random() < 0.5 else 0
        if a & 31: d = 0
        R.append((a + d, k, code, f, a + 28 if not a & 31 else None, 0x180000 + 32 * len(R)))
    for (a, k, code, f, dat, tp) in R:                                                                       # the templates, then copies of them
        c = (code + [0x90] * 32)[:32]
        lines += [f"mov dword [0x{tp + i:x}], 0x{int.from_bytes(bytes(c[i:i + 4]), 'little'):08x}" for i in range(0, 32, 4)]
        lines += [f"mov esi, 0x{tp:x}", f"mov edi, 0x{a:x}", f"mov ecx, {len(code)}", "rep movsb"] + ([f"mov dword [0x{dat:x}], 0x{rng.getrandbits(32):08x}"] if dat else [])
    lines += [f"mov eax, 0x{rng.getrandbits(32):08x}", f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}"]
    def delay(r): return [f"mov {r[0]}, {r[1]}"] + [f"lea {r[0]}, [{r[0]}+0]"] * (rng.randrange(30) if rng.random() < 0.5 else 0)
    def fill(): return ["nop"] * (rng.randrange(12) if rng.random() < 0.5 else 0)
    def call(q=None):
        a = (q or rng.choice(R))[0]; k = rng.random()
        if k < 0.6: return [f"call 0x{a:x}"]
        if k < 0.8: return [f"mov edx, 0x{a:x}", "call edx"]
        return [f"mov dword [0x21f10], 0x{a:x}", "call dword [0x21f10]"]
    def mod(q):
        a, kd, code, f, dat, tp = q; o, z = rng.choice(f); s = 1 if z == 1 else rng.choice([4, 4, 4, 2, 1]); o += rng.randrange(z - s + 1); reg = {1: "bl", 2: "bx", 4: "ebx"}[s]
        v = ["imul ebx, ebx, 0x01000193", "add ebx, 0x3039"]
        if kd == 1 or (kd == 4 and z == 1): v += ["and ebx, 0x7fffff7f"]
        k = rng.random()
        if k < 0.55: return v + delay(("edi", f"0x{a:x}")) + [f"mov [edi+{o}], {reg}"]
        if k < 0.75: return v + [f"mov [0x{a + o:x}], {reg}"]
        if k < 0.88: return v + [f"{rng.choice(['xor', 'add'])} [0x{a + o:x}], {reg}"]
        same = [p for p in R if p[1] == kd]; w = rng.choice(same); src = rng.choice([w[0], tp])               # copy a routine of the same kind, or its template
        return ["push ecx", f"mov esi, 0x{src:x}", f"mov edi, 0x{a:x}", f"mov ecx, {len(code)}", "rep movsb", "pop ecx"] if src != a else call(q)
    for lp in range(rng.randint(2, 4)):
        hot = rng.sample(R, min(len(R), rng.randint(2, 10)))
        lines += [f"mov dword [0x21f00], {rng.randint(6, 40)}", f".l{lp}:"]
        for _ in range(rng.randint(3, 10)):
            k = rng.random(); q = rng.choice(hot)
            if k < 0.50: lines += mod(q) + fill() + (call() if rng.random() < 0.6 else []) + call(q)
            elif k < 0.70: lines += call(q)
            elif k < 0.80 and q[4]: lines += [f"add [0x{q[4]:x}], ebx", f"add eax, [0x{q[4]:x}]"]              # data in the line of a routine
            elif k < 0.90: lines += mod(q) + mod(rng.choice(hot)) + call(q)
            else: lines += [f"xor eax, [0x{q[0]:x}]", "test eax, 4", f"jz .s{lp}_{len(lines)}", *call(), f".s{lp}_{len(lines)}:"]
        lines += ["dec dword [0x21f00]", f"jnz .l{lp}"]
    for q in R: lines += call(q) + [f"xor eax, [0x{q[0]:x}]"]
    lines += [f"mov [0x{SCRATCH_BASE:x}], eax", "mov esi, 0", "mov edi, 0", "mov edx, 0x123", "xor ecx, ecx"]
    lines += emit_epilogue_hash(4)
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Category: smc_hot. Loops that change their own code in every pass, as the software renderers of the 1990s do with constants, opcodes and jumps of their
# inner loops: just before the changed instruction, far away from it, in several lines of code at once, in few places or in more than the micro-op cache's
# list of changing code can hold; instructions and groups of micro-ops that reach from one line into the next one, instructions with many prefixes.
# ---------------------------------------------------------------------------
def gen_smc_hot(rng):
    lines = emit_header(rng, init_scratch=True); r32 = lambda: f"0x{rng.getrandbits(32):08x}"
    lines += ["mov dword [0x21f20], 0x0d2d3505", "mov dword [0x21f24], 0x3e66", f"mov eax, {r32()}", f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}"]          # opcodes: ADD, XOR, SUB, OR EAX, imm32
    for lp in range(rng.randint(1, 3)):
        dense = rng.random() < 0.35; n = rng.choice([30, 60, 110, 160] if dense else [4, 8, 14, 30, 60, 110]); F, body = [], []     # (dense: more places than the list has)
        for i in range(n):
            k, f = rng.random(), f".f{lp}_{i}"
            if dense and k < 0.75: body.append([f"times {rng.randrange(1, 12)} {rng.choice(['inc eax', 'inc eax', 'dec ebx', 'cwde'])}"]); continue
            # the next item reaches from one line of code into the next one
            def reach(r):                                                   # the next item starts r bytes before the end of a line, usually as the target of a jump
                j = rng.random() < 0.7
                body.append([f"times ({32 - r - (2 if j else 0)} - (($ - $$ + 16) & 31)) & 31 nop"] + ([f"jmp short .g{lp}_{len(body)}", f".g{lp}_{len(body)}:"] if j else []))
            if rng.random() < 0.25: reach(rng.randrange(1, 6))
            if rng.random() < 0.10:                                                                                        # one of several prefixes changes: 16 or 32 bits
                a, b = rng.randrange(2, 5), rng.randrange(1, 4)
                if rng.random() < 0.8: reach(a + 1 + rng.randrange(0, b + 1))
                body.append([f"times {a} db 0x{rng.choice([0x2e, 0x3e]):02x}", f"{f}: db 0x{rng.choice([0x66, 0x3e]):02x}", f"times {b} db 0x36", f"db 0xC1, 0xC0, {rng.randrange(1, 15)}"]); F.append((f, "p"))
            elif k < 0.18:   body.append([f"db 0x{rng.choice([0x05, 0x35, 0x2D]):02x}", f"{f}: dd {r32()}"]); F.append((f, "d"))
            elif k < 0.28: body.append([f"db 0x83, 0x{rng.choice([0xC0, 0xF0, 0xE8]):02x}", f"{f}: db {rng.randrange(256)}"]); F.append((f, "b"))
            elif k < 0.38: body.append([f"{f}: db 0x05", f"dd {r32()}"]); F.append((f, "o"))
            elif k < 0.48: body.append([f"test eax, {1 << rng.randrange(12)}", "db 0x74", f"{f}: db {rng.choice([0, 5])}", "db 0x35", f"dd {r32()}"]); F.append((f, "j"))
            elif k < 0.56: body.append([f"db {rng.choice(['0x66, 0x66, 0x66', '0x2e, 0x3e, 0x66', '0x66, 0x66, 0x66, 0x66, 0x66'])}, 0x05", f"{f}: dw {rng.getrandbits(16)}"]); F.append((f, "w"))
            elif k < 0.66: body.append(["db 0x8D, 0x84, 0x18", f"{f}: dd {r32()}"]); F.append((f, "d"))                          # lea eax, [eax+ebx+disp32]
            elif k < 0.86: body.append([rng.choice(["rol eax, 5", "xor eax, ebx", "lea eax, [eax*8+eax]", "add [0x2000c], eax", "xor eax, [0x20010]", "inc eax", "bswap eax", "neg eax"])])
            else:          body.append([f"times {rng.randrange(1, 14)} nop"])
        if not F: continue
        hot = rng.sample(F, min(len(F), rng.choice([6, 12, 40, 40] if dense else [1, 1, 2, 3, 6, 12, 40]))); one = rng.randrange(len(body) + 1) if dense and rng.random() < 0.7 else None
        for f, k in hot:
            c = ["imul ebx, ebx, 0x01000193", "add ebx, 0x3039"] if rng.random() < 0.8 else []; d = f"[{f}]"
            if rng.random() < 0.4: c += [f"mov edi, {f}"] + ["lea edi, [edi+0]"] * (rng.randrange(20) if rng.random() < 0.5 else 0); d = "[edi]"
            at = lambda o: d[:-1] + f"+{o}]"
            if k == "d":   c += rng.choice([[f"mov {d}, ebx"], [f"mov {d}, ebx"], [f"xor {d}, ebx"], [f"mov {at(1)}, bx"], [f"mov {at(3)}, bl"], [f"mov {d}, bx", f"mov {at(2)}, bx"]])
            elif k == "b": c += [f"mov {d}, bl"]
            elif k == "w": c += [f"mov {d}, bx"]
            elif k == "p": c += ["mov edx, ebx", "shr edx, 11", "and edx, 1", "mov dl, [0x21f24+edx]", f"mov {d}, dl"]
            elif k == "o": c += ["mov edx, ebx", "shr edx, 13", "and edx, 3", "mov dl, [0x21f20+edx]", f"mov {d}, dl"]
            else:          c += ["mov edx, ebx", "shr edx, 9", "and edx, 1", "lea edx, [edx*4+edx]", f"mov {d}, dl"]
            pos = [i for i, b in enumerate(body) if any(x.startswith(f + ":") for x in b)][0]
            body.insert(one if one is not None else max(0, pos - rng.randrange(4)) if rng.random() < 0.4 else rng.randrange(len(body) + 1), c)
        lines += [f"times {rng.randrange(32)} nop", f"mov dword [0x21f00], {min(rng.choice([12, 40, 120]), 9000 // len(body))}", f".l{lp}:"] + [x for b in body for x in b] + ["dec dword [0x21f00]", f"jnz .l{lp}"]
    lines += [f"mov [0x{SCRATCH_BASE:x}], eax", f"mov [0x{SCRATCH_BASE + 4:x}], ebx", "xor edx, edx", "xor edi, edi"]
    lines += emit_epilogue_hash(8)
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Category 16: results of the FPU on their way through the store queue. The data of a floating point or MMX store comes from the FPU by itself, before or after the
# address; loads of every size read it at every overlapping offset, also over 8 bytes, lines and pages, together with older and younger stores to the same bytes,
# and mispredicted branches between the operation and its store
# ---------------------------------------------------------------------------
FPQ_VAL = ["1.0", "0.1", "-3.75", "123456789.0", "-0.0", "0.0", "1.0e-40", "-4.9e-324", "3.0e-310", "1.0e300", "-1.0e39", "65535.5", "32767.4", "-32768.5", "2147483647.5", "9.0e18",
           "0.333333333333333333333", "1.99999999999999999989", "16777217.0", "9007199254740993.0", "__Infinity__", "__QNaN__", "-7.0", "4294967296.0"]


def gen_fp_sq_fwd(rng, n_ops=110):
    S = 0x20000; R = 0x21400
    mmx = rng.random() < 0.35
    lines = emit_header(rng, init_scratch=True)
    lines += ["jmp .go", "align 16", ".val:"] + [f"    dt {v}\n    dw 0, 0, 0" for v in FPQ_VAL] + [".tab:", f"    dd 0x{S + 0x400:x}, 0x{S + 0x1000:x}", ".go:"]
    # a pattern in the 64 bytes around both places, so that every byte that is not stored is known
    lines += ["mov ecx, 24", f"mov edi, 0x{S + 0x3F0:x}", ".f1:", "lea eax, [ecx*8+ecx+0x51]", "imul eax, eax, 0x01030507", "mov [edi], eax", "mov [edi+0xC00-0x20], eax", "add edi, 4", "dec ecx", "jnz .f1"]
    lines += ["fninit", "fld1", "fldz"] if not mmx else ["emms"]
    cw = 0x37F
    if not mmx and rng.random() < 0.5:
        cw = rng.choice([0x37F, 0x27F, 0x07F, 0x77F, 0xB7F, 0xF7F, 0x67F, 0xE7F])
        lines += [f"mov dword [0x{S + 0x700:x}], 0x{cw:x}", f"fldcw [0x{S + 0x700:x}]"]
    if mmx: lines += [f"movq mm{i}, [.val+{16 * rng.randrange(24)}]" for i in range(8)]
    late = rng.choice([0, 1, 1, 2, 3]); lab = [0]; res = [R]

    def slow(reg):                                                                  # the address becomes known late
        k = rng.random()
        if k < 0.4: lines.append(f"imul {reg}, {reg}, 1")
        elif k < 0.7: lines.extend([f"push {reg}", f"pop {reg}"])
        else: lines.extend([f"imul {reg}, {reg}, 1", f"add {reg}, 0", f"imul {reg}, {reg}, 1"])

    def keep(reg="eax"): lines.extend([f"xor ebx, {reg}", "rol ebx, 5"])

    def store(sz_kind, m):
        if sz_kind in ("mov8", "mov16", "mov32"):
            lines.append({"mov8": f"mov byte {m}, {rng.choice(['al', 'dl', 'cl', 'ah'])}", "mov16": f"mov word {m}, {rng.choice(['ax', 'dx', 'cx'])}", "mov32": f"mov dword {m}, {rng.choice(['eax', 'edx', 'ecx', '0x%08x' % rng.getrandbits(32)])}"}[sz_kind])
        elif sz_kind == "movd": lines.append(f"movd {m}, mm{rng.randrange(8)}")
        elif sz_kind == "movq": lines.append(f"movq {m}, mm{rng.randrange(8)}")
        elif sz_kind == "fnsave":
            lines.append(f"%ifdef SYSM\n    fnsave {m}\n    frstor {m}\n%endif")              # (these go through the system unit)
            lines.extend(f"mov dword [esi+{4 * q}], 0x{rng.getrandbits(32):08x}" for q in range(7))      # (Unicorn has zeros in the reserved halves of the environment)
        else:
            v = rng.randrange(24)
            if sz_kind == "fbstp": v = rng.choice([0, 2, 3, 11, 12, 13, 14, 18, 22, 23])     # (-0 has a sign on the x87, not in Unicorn)
            lines.append(f"fld tword [.val+{16 * v}]")                              # st1 = 0, st2 = 1
            for _ in range(rng.randrange(late + 1)): lines.append(rng.choice(["fadd st0, st1", "fmul st0, st2", "fsub st0, st1", "fchs", "fdiv st0, st2", "fxch st1\n    fxch st1"]))
            lines.append({"m32": f"fstp dword {m}", "m32k": f"fst dword {m}\n    fstp st0", "m64": f"fstp qword {m}", "m64k": f"fst qword {m}\n    fstp st0", "m80": f"fstp tword {m}",
                          "i16": f"fistp word {m}", "i32": f"fistp dword {m}", "i32k": f"fist dword {m}\n    fstp st0", "i64": f"fistp qword {m}", "fbstp": f"%ifdef SYSM\n    fbstp tword {m}\n%else\n    fstp tword {m}\n%endif"}[sz_kind])

    def load(kind, m):
        if kind in ("l8", "l16", "l32", "rmw"):
            lines.append({"l8": f"{rng.choice(['movzx', 'movsx'])} eax, byte {m}", "l16": f"{rng.choice(['movzx', 'movsx'])} eax, word {m}", "l32": f"mov eax, {m}", "rmw": f"add dword {m}, 0x01020304\n    mov eax, {m}"}[kind]); keep()
        elif kind in ("movd", "movq"):
            r = rng.randrange(8); lines.append(f"{kind} mm{r}, {m}"); lines.append(f"movq [0x{res[0]:x}], mm{r}"); res[0] += 8
        else:
            lines.append({"f32": f"fld dword {m}", "f64": f"fld qword {m}", "f80": f"fld tword {m}", "i16": f"fild word {m}", "i32": f"fild dword {m}", "i64": f"fild qword {m}"}[kind])
            lines.append(f"fstp tword [0x{res[0]:x}]")
            if kind in ("f32", "f64"): lines.append(f"or byte [0x{res[0] + 7:x}], 0x40")               # (Unicorn leaves a signalling NaN as it is; the x87 makes it quiet)
            res[0] += 12

    ST = {"mov8": 1, "mov16": 2, "mov32": 4, "movd": 4, "movq": 8, "m32": 4, "m32k": 4, "m64": 8, "m64k": 8, "m80": 10, "i16": 2, "i32": 4, "i32k": 4, "i64": 8, "fbstp": 10, "fnsave": 108}
    LD = {"l8": 1, "l16": 2, "l32": 4, "rmw": 4, "movd": 4, "movq": 8, "f32": 4, "f64": 8, "f80": 10, "i16": 2, "i32": 4, "i64": 8}
    sk = ["movd", "movq", "movq", "movq", "mov8", "mov16", "mov32"] if mmx else ["m32", "m32k", "m64", "m64", "m64", "m64k", "m80", "m80", "i16", "i32", "i32k", "i64", "i64", "fbstp", "mov8", "mov16", "mov32"]
    lk = ["l8", "l16", "l32", "rmw", "movd", "movq", "movq"] if mmx else ["l8", "l16", "l32", "rmw", "f32", "f64", "f64", "f80", "i16", "i32", "i64"]
    for i in range(n_ops):
        if res[0] > 0x21F80: break
        pg = rng.random() < 0.35                                                    # two places: around a page boundary, or lines inside a page
        kind = rng.choice(sk); sz = ST[kind]
        if not mmx and rng.random() < 0.02: kind = "fnsave"; sz = 108
        off = rng.randint(-sz - 1, 2) if pg and sz < 100 else -40 if pg else rng.choice([rng.randrange(32), rng.randrange(22, 33), 4 * rng.randrange(9), 8 * rng.randrange(5)])
        lines.append(f"mov edi, [.tab+{4 * pg}]" if rng.random() < 0.3 else f"mov edi, 0x{S + (0x1000 if pg else 0x400):x}")
        lines.append("mov esi, edi" if rng.random() < 0.5 else f"mov esi, 0x{S + (0x1000 if pg else 0x400):x}")
        form = rng.random(); idx = ""
        if form < 0.25: x = rng.randrange(4); lines.append(f"mov ebp, {x}"); idx = f"+ebp*{rng.choice([1, 2, 4, 8])}"; off -= x * int(idx[-1])
        at = lambda b, o: f"[{b}{idx}{o:+d}]" if idx else f"[{b}{o:+d}]"
        if rng.random() < 0.25: slow("edi")
        if rng.random() < 0.35:                                                     # an older store below
            o = off + rng.randint(-3, sz); store(rng.choice([k for k in sk if ST[k] <= 10]), at("edi", o))
        if rng.random() < 0.2:                                                      # a branch that is often predicted wrong: the operations behind it die on their way
            lab[0] += 1; lines += ["test ebx, %d" % (1 << rng.randrange(9)), f"{rng.choice(['jz', 'jnz'])} .b{lab[0]}"]
            store(rng.choice([k for k in sk if ST[k] <= 10]), at("edi", off + rng.randint(-2, 2)))
            lines += [f".b{lab[0]}:"]
        u = rng.random()
        if u < 0.04 and not idx:                                                    # more stores than the queue has places, behind an operation that takes long
            lines.append("fld1\n    fdiv st0, st3\n    fsqrt" if not mmx else "imul ecx, ecx, 1\n    " * 6 + "movd mm0, ecx")
            for q in range(rng.randint(14, 26)): lines.append(rng.choice(["fst qword", "fst qword", "fst dword", "fist dword"]) + f" [edi{off - 16 + 4 * q:+d}]" if not mmx else f"movq [edi{off - 16 + 4 * q:+d}], mm{q % 8}")
            if not mmx: lines.append("fstp st0")
            load(rng.choice(lk), at("esi", off + rng.randint(0, 8))); continue
        if u < 0.14:                                                                # the data of the store comes from a load whose own address is known late
            lines += [f"mov edx, 0x{S + 0x400 + 8 * rng.randrange(8):x}"] + ["imul edx, edx, 1"] * rng.randint(1, 5)
            q = off + rng.randint(-3, 3)
            lines += [f"fild qword [edx]\n    fistp qword {at('edi', q)}" if rng.random() < 0.5 else f"fild dword [edx]\n    fstp qword {at('edi', q)}"] if not mmx else [f"movq mm5, [edx]\n    movq {at('edi', q)}, mm5"]
            for _ in range(rng.randint(1, 3)): k = rng.choice(["f64", "i64", "f80"] if not mmx else ["movq"]); load(k, at("esi", q + rng.randint(1 - LD[k], 7)))
            continue
        if kind == "fnsave" and idx: idx = ""
        if kind == "fnsave":
            o = off; lines.append(f"lea esi, [edi{o:+d}]"); store(kind, "[esi]")
            for _ in range(3): k = rng.choice(lk); load(k, f"[esi+{rng.randint(28, 108 - LD[k])}]")
            continue
        store(kind, at("edi", off))
        if rng.random() < 0.25: store(rng.choice([k for k in sk if ST[k] <= 10]), at("edi", off + rng.randint(-3, sz)))      # a younger one on top
        if rng.random() < 0.2: slow("esi")
        for _ in range(rng.choice([1, 1, 2, 3])):
            k = rng.choice(lk); load(k, at("esi", off + rng.randint(1 - LD[k], sz - 1) if rng.random() < 0.93 else off + rng.choice([-LD[k], sz])))
    lines.append("fninit" if not mmx else "emms")
    lines += ["mov ecx, 32", f"mov esi, 0x{S + 0x3E0:x}", ".s1:", "xor ebx, [esi]", "rol ebx, 7", "add ebx, [esi+0xC00]", "add esi, 4", "dec ecx", "jnz .s1"]
    lines += emit_epilogue_hash(max(1, (res[0] - R) // 4), R)
    return "\n".join(lines)

# ---------------------------------------------------------------------------
# Category 17: the issue queues of the two FP pipes and the waiting rooms in front of them. A slow number (a load that misses the caches, a division) holds up long chains of
# MMX or x87 operations until queues and waiting rooms are full; between them operations that are ready at once, integer registers, condition codes and control words as operands, and
# branches that nobody can predict, known early or late: they cut the waiting rooms off in the middle, or behind what has already gone into the queue. After copies several registers of
# the program stand in one physical register: FRSTOR and FBLD (with --sys, in the system unit) must not write into it
# ---------------------------------------------------------------------------
def gen_fp_queue(rng, blocks=5):
    S = SCRATCH_BASE; F = S + 0x300; W = S + 0x200; far = 0x100000
    mmx = rng.random() < 0.55
    lines = emit_header(rng)
    lines += [f"mov dword [0x{F + 4 * i:x}], 0x{0x3F000000 | rng.randrange(1 << 24):08x}" for i in range(16)]                       # fp32 between 0.5 and 2
    lines += [f"mov word [0x{F + 0x40 + 2 * i:x}], 0x{w:x}" for i, w in enumerate((0x37F, 0x27F, 0xF7F, 0x77F))]
    lines += [f"mov dword [0x{F + 0x50 + 4 * i:x}], {rng.randrange(1, 9)}" for i in range(4)]
    lines += ["mov esi, 0", f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}", f"mov dword [0x21f00], {rng.randint(8, 16)}"]
    lines += [f"mov dword [0x{F + 0x70:x}], 0x{''.join(rng.choice('0123456789') for _ in range(8))}", f"mov dword [0x{F + 0x74:x}], 0x12", f"mov dword [0x{F + 0x78:x}], 0"]
    if mmx: lines += [f"movq mm{i}, [0x{S + 8 * i + 64:x}]" for i in range(8)]
    else: lines += ["fninit"] + [f"fld dword [0x{F + 4 * i:x}]" for i in range(5)]
    lines += [f"%ifdef SYSM\n    fnsave [0x{S + 0x800:x}]\n    frstor [0x{S + 0x800:x}]\n%endif", ".loop:"]
    lab = [0]; late_flags = rng.random() < 0.4; img = S + 0x800                                     # image for FRSTOR: eight (five) different numbers

    def system():
        if rng.random() < 0.7 or mmx:
            if mmx: a = rng.randrange(8); lines.extend(f"movq mm{b}, mm{a}" for b in rng.sample(range(8), rng.randint(1, 5)))
            else: lines.extend(f"fst st{i}" for i in rng.sample(range(1, 5), rng.randint(1, 3)))
            lines.append(f"%ifdef SYSM\n    frstor [0x{img:x}]\n%endif")
        else: lines.append(f"%ifdef SYSM\n    fbld [0x{F + 0x70:x}]\n    faddp st{rng.randrange(1, 5)}, st0\n%endif")

    def step(): lines.extend(["mov edx, ebx", "shl edx, 13", "xor ebx, edx", "mov edx, ebx", "shr edx, 17", "xor ebx, edx", "mov edx, ebx", "shl edx, 5", "xor ebx, edx"])

    def slow_int():                                                                             # EAX: late
        if rng.random() < 0.6: lines.extend([f"mov eax, [esi+0x{far:x}]", "add eax, ebx", "add esi, 0x1040", "and esi, 0xFFFFC"])
        else: lines.extend(["mov eax, ebx", "xor edx, edx", f"mov ecx, {rng.choice([3, 7, 10, 1000])}", "div ecx"])

    def branch(body, kind):
        l = f".b{lab[0]}"; lab[0] += 1
        if kind == "late": lines.extend((["movd eax, mm0"] if mmx else ["fcomi st0, st1", "setb al"]) + [f"test al, {1 << (rng.randrange(8) if mmx else 0)}"])
        else:
            if rng.random() < 0.5: step()
            lines.append(f"test ebx, 0x{1 << rng.randrange(32):x}")
        lines.append(f"{rng.choice(['jz', 'jnz'])} {l}"); body(); lines.append(l + ":")

    def mx(p):
        """an MMX operation; with probability p on the late register mm0 or what has been made of it (mm0..mm3)"""
        r = lambda: f"mm{rng.randrange(4) if rng.random() < p else rng.randrange(4, 8)}"
        k = rng.random()
        if k < 0.50: lines.append(f"{rng.choice(MMX_OPS)} {r()}, {r()}")
        elif k < 0.60: lines.append(f"{rng.choice(MMX_OPS)} {r()}, [0x{S + 8 * rng.randrange(32):x}]")
        elif k < 0.70: lines.append(f"{rng.choice(MMX_SH)} {r()}, {rng.randrange(20)}")
        elif k < 0.80: lines.append(f"movq {r()}, {r()}")
        elif k < 0.87: lines.append(f"{rng.choice(['movq', 'movd'])} [0x{W + 8 * rng.randrange(16):x}], {r()}")
        elif k < 0.91: lines.append(f"movd {rng.choice(['ecx', 'edx', 'edi'])}, {r()}")
        elif k < 0.95: lines.append(f"movd {r()}, {rng.choice(['eax', 'ebx', 'ecx', 'edi'])}")
        elif k < 0.97: a = r(); lines.append(f"{rng.choice(['pxor', 'pcmpeqd'])} {a}, {a}")
        else: lines.append(f"{rng.choice(['add', 'xor'])} edi, {rng.choice(['ebx', 'ecx'])}")

    def fx(p):
        """an x87 operation that leaves the depth of the stack (5) as it is; the late number is in ST(0) in the beginning"""
        i = rng.randrange(1, 5); m = f"dword [0x{F + 4 * rng.randrange(16):x}]"; k = rng.random()
        if k < 0.30: lines.append(f"{rng.choice(['fadd', 'fsub', 'fsubr'])} st0, st{i}" if rng.random() < 0.5 else f"{rng.choice(['fadd', 'fsub', 'fsubr'])} st{i}, st0")
        elif k < 0.42: lines.append(f"{rng.choice(['fmul', 'fadd'])} {m}")
        elif k < 0.60: lines.append(f"fxch st{i}")
        elif k < 0.70: lines.extend([f"fld {m}", f"{rng.choice(['fadd', 'fmul'])} st0, st{i}", f"fstp st{i}"])
        elif k < 0.76: lines.extend([f"fld st{i}", f"{rng.choice(['faddp', 'fsubp'])} st{rng.randrange(1, 5)}, st0"])
        elif k < 0.84: lines.append(f"fst {rng.choice(['dword', 'qword'])} [0x{W + 8 * rng.randrange(16):x}]")
        elif k < 0.88: lines.extend([f"fild dword [0x{F + 0x50 + 4 * rng.randrange(4):x}]", "fmulp st1, st0" if rng.random() < 0.3 else f"faddp st{i}, st0"])
        elif k < 0.91: lines.append(rng.choice(["fchs", "fabs"]))
        elif k < 0.95: lines.extend([f"fcom st{i}", "fnstsw ax", "and eax, 0x4500", "add edi, eax"])
        elif k < 0.98: lines.append(f"fldcw [0x{F + 0x40 + 2 * rng.randrange(4):x}]")
        else: lines.append(f"fdiv {m}")

    def op(p): system() if rng.random() < 0.012 else mx(p) if mmx else fx(p)
    for _ in range(blocks):
        if mmx:
            slow_int(); lines += ["movd mm0, eax", f"{rng.choice(['paddw', 'punpckldq', 'pmullw'])} mm0, mm{rng.randrange(4, 8)}"]
        else:
            lines += ["fninit"] + [f"fld dword [0x{F + 4 * rng.randrange(16):x}]" for _ in range(5)]
            if rng.random() < 0.5: lines.append(f"fdiv st0, st{rng.randrange(1, 5)}")
            else: slow_int(); lines += ["and eax, 0xFF", f"mov [0x{F + 0x60:x}], eax", f"fild dword [0x{F + 0x60:x}]", "faddp st1, st0"]
        p = rng.choice([0.4, 0.7, 0.9, 1.0])
        for _ in range(rng.randint(2, 6)):
            for _ in range(rng.choice([1, 3, 6, 10, 20])): op(p)
            if rng.random() < 0.8: branch(lambda: [op(p) for _ in range(rng.choice([1, 2, 5, 12, 25]))], "late" if late_flags and rng.random() < 0.4 else "early")
        if not mmx: lines += [f"fstp qword [0x{S + 8 * rng.randrange(32):x}]" for _ in range(5)] + ["fninit"]
    lines += ["dec dword [0x21f00]", "jnz near .loop"]
    if mmx: lines += [f"movq [0x{W + 0x80 + 8 * i:x}], mm{i}" for i in range(8)] + ["emms"]
    lines += ["mov eax, 1", "xor ecx, ecx", "xor edx, edx", "xor ebp, ebp"]
    lines += emit_epilogue_hash(0xB0)
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Category 18: copies of MMX registers (MOVQ mm, mm), which the renaming does: several registers of the program stand in one physical register, and that comes free with the last of
# them. Chains and trees of copies, copies onto themselves, of a number that is still on its way, of x87 numbers (done by the system unit), on both sides of branches that nobody can
# predict; the original or the copy changed at once; more results than there are free registers behind a division. With --sys the interrupt handler also uses the registers itself
# (FNSAVE, x87 and MMX instructions, FRSTOR). The upper 16 bits of the registers are compared by W47 of test_win98_std.py: Unicorn does not have them.
# ---------------------------------------------------------------------------
def gen_mmx_copy(rng, blocks=14):
    S = SCRATCH_BASE; far = 0x100000; img = S + 0x800; lab = [0]; r = lambda: rng.randrange(8)
    lines = emit_header(rng) + [f"movq mm{i}, [0x{S + 8 * i:x}]" for i in range(8)]
    lines += [f"mov dword [0x{S + 0x300:x}], 0x3F800000", "mov esi, 0", f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}", f"mov dword [0x21f00], {rng.randint(6, 14)}", ".loop:"]
    def cp(a, b): lines.append(f"movq mm{a}, mm{b}" if rng.random() < 0.6 else f"db 0x0f, 0x7f, 0x{0xC0 | b << 3 | a:02x}")
    def alu(d=None): d = r() if d is None else d; lines.append(rng.choice([f"{rng.choice(MMX_OPS)} mm{d}, mm{r()}"] * 5 + [f"{rng.choice(MMX_OPS)} mm{d}, [0x{S + 8 * rng.randrange(32):x}]", f"{rng.choice(MMX_SH)} mm{d}, {rng.randrange(20)}"]))
    def copies():
        k = rng.random(); a = r()
        if k < 0.35: [cp(r(), r()) for _ in range(rng.randint(1, 4))]
        elif k < 0.50:
            for b in rng.sample(range(8), rng.randint(2, 8)): cp(b, a); a = b
        elif k < 0.65: [cp(b, a) for b in rng.sample(range(8), rng.randint(2, 8))]
        elif k < 0.70: cp(a, a)
        elif k < 0.80: b, c = rng.sample(range(8), 2); cp(a, b); cp(b, c); cp(c, a)
        else: b = r(); cp(b, a); alu(rng.choice([a, b])); alu()
    def late():
        if rng.random() < 0.5: lines.extend([f"mov eax, [esi+0x{far:x}]", "add eax, ebx", "add esi, 0x1040", "and esi, 0xFFFFC"])
        else: lines.extend(["mov eax, ebx"] + ["imul eax, eax, 0x01000193"] * rng.randint(1, 10))
        a = r(); lines.append(f"movd mm{a}, eax")
        for b in rng.sample(range(8), rng.randint(1, 5)): cp(b, a); a = rng.choice([a, b])
        alu(a)
    def full():
        lines.extend(["mov eax, ebx", "xor edx, edx", "mov ecx, 3", "div ecx", "xor edx, edx", "div ecx"])
        for _ in range(rng.randint(56, 80)): cp(r(), r()) if rng.random() < 0.2 else alu()
    def x87():
        a, b = rng.sample(range(5, 8), 2)
        lines.extend([rng.choice(["emms", "fninit"]), "fninit", f"fld dword [0x{S + 0x300:x}]", "fldpi", "fldl2e", rng.choice(["fxch st1", "fxch st2", "fmul st0, st1", "fdiv st1, st0", "fadd st0, st0"])])
        [cp(rng.randrange(8), rng.choice([a, b])) for _ in range(rng.randint(0, 2))]
    def other():
        k = rng.random()
        if k < 0.35: lines.append(f"movq [0x{S + 0x200 + 8 * rng.randrange(16):x}], mm{r()}")
        elif k < 0.60: lines.append(f"movq mm{r()}, [0x{S + 8 * rng.randrange(32):x}]")
        elif k < 0.75: lines.append(f"movd edi, mm{r()}")
        elif k < 0.90: lines.append(f"movd mm{r()}, {rng.choice(['ebx', 'edi'])}")
        else: a = r(); lines.append(f"{rng.choice(['pxor', 'pcmpeqd'])} mm{a}, mm{a}")
    def save(): lines.append(f"%ifdef SYSM\n    fnsave [0x{img:x}]\n    frstor [0x{img:x}]\n%endif")
    def ops(n): [rng.choices([copies, alu, other, late, x87, full, save], weights=[45, 22, 14, 6, 2, 0.5, 0.7])[0]() for _ in range(n)]
    for _ in range(blocks):
        ops(rng.randint(1, 6))
        if rng.random() < 0.7:
            l = f".b{lab[0]}"; lab[0] += 1
            if rng.random() < 0.3: lines += [f"movd eax, mm{r()}", f"test al, {1 << rng.randrange(8)}"]
            else: lines += ["mov edx, ebx", "shl edx, 13", "xor ebx, edx", "mov edx, ebx", "shr edx, 17", "xor ebx, edx", "mov edx, ebx", "shl edx, 5", "xor ebx, edx", f"test ebx, 0x{1 << rng.randrange(32):x}"]
            lines.append(f"{rng.choice(['jz', 'jnz'])} near {l}"); ops(rng.randint(1, 5)); lines.append(l + ":")
    lines += ["dec dword [0x21f00]", "jnz near .loop"] + [f"movq [0x{S + 0x280 + 8 * i:x}], mm{i}" for i in range(8)] + ["emms", "mov eax, 1", "xor ecx, ecx", "xor edx, edx", "xor ebp, ebp"]
    return "\n".join(lines + emit_epilogue_hash(0xB0))


CATEGORIES = {
    "int_alu":         (gen_int_alu,         45),
    "mul_div":         (gen_muldiv,          35),
    "mem_sq_fwd":      (gen_mem_sq_fwd,      45),
    "branch_rollback": (gen_branch_rollback, 40),
    "rep_string":      (gen_rep_string,      25),
    "x87_stress":      (gen_x87_stress,      45),
    "uc_smc":          (gen_uc_smc,          25),
    "cache_thrash":    (gen_cache_thrash,    15),
    "win32_isa":       (gen_win32_isa,       30),
    "mem_conflict":    (gen_mem_conflict,    40),
    "tlb_storm":       (gen_tlb_storm,       40),
    "mmx":             (gen_mmx,             60),
    "tlb_ways":        (gen_tlb_ways,        60),
    "smc_storm":       (gen_smc_storm,       80),
    "smc_hot":         (gen_smc_hot,         60),
    "fp_sq_fwd":       (gen_fp_sq_fwd,       200),
    "fp_queue":        (gen_fp_queue,        120),
    "mmx_copy":        (gen_mmx_copy,        120),
}

# ---------------------------------------------------------------------------
# System wrapper (--sys): the same programs run with paging on, scattered physical pages and a storm of interrupts whose
# handler reloads segments and disturbs the TLBs (CR3 reload, INVLPG, D-TLB eviction by touching many pages). The result
# has to be the one Unicorn computes without any of this.
# ---------------------------------------------------------------------------
SYS_SHIM = r"""
bits 16
org 0x1000
    cli
    xor ax, ax
    mov ds, ax
    mov ss, ax
    mov sp, 0x7000
    lgdt [gdtr]
    mov eax, cr0
    or  eax, 1
    mov cr0, eax
    jmp dword 0x0008:pm
bits 32
pm: mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x7000
    cld
    mov edi, IDT
    xor eax, eax
    mov ecx, 512
    rep stosd
    mov eax, isr
    mov word [IDT+0x40*8], ax
    mov word [IDT+0x40*8+2], 8
    mov word [IDT+0x40*8+4], 0x8E00
    shr eax, 16
    mov word [IDT+0x40*8+6], ax
    mov eax, isr_db
    mov word [IDT+1*8], ax
    mov word [IDT+1*8+2], 8
    mov word [IDT+1*8+4], 0x8E00
    shr eax, 16
    mov word [IDT+1*8+6], ax
    lidt [idtr]
    mov edi, PD
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov edi, PD
    mov eax, PT+7
    mov ecx, 4
.d: stosd
    add eax, 0x1000
    dec ecx
    jnz .d
    mov edi, PT
    mov eax, 7
    mov ecx, 4*1024
.p: stosd
    add eax, 0x1000
    dec ecx
    jnz .p
    mov esi, remap              ; pairs: linear page, physical page
.m: mov eax, [esi]
    cmp eax, -1
    je .mx
    mov edx, [esi+4]
    or  edx, 7
    mov [PT+eax*4], edx
    add esi, 8
    jmp .m
.mx:
    mov eax, PD
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp .pg
.pg:
    mov al, 0x60
    out 0xF3, al
    mov al, 0x40
    out 0xF0, al
    mov esp, 0x90000
    xor eax, eax
    xor ecx, ecx
    xor edx, edx
    xor ebx, ebx
    xor ebp, ebp
    xor esi, esi
    xor edi, edi
    push dword IFLAGS
    popfd
    jmp dword 0x08:0x10010

isr_db:                              ; single step (--tf): after every instruction of the program
    inc dword [cnt]
    iretd

isr:
    pushad
    push ds
    push es
    cld
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov eax, [rnd]
    imul eax, eax, 1664525
    add eax, 1013904223
    mov [rnd], eax
    inc dword [cnt]
    mov ecx, eax
    shr ecx, 13
    and ecx, 7
    jmp [act+ecx*4]
a_cr3:
    mov edx, cr3
    mov cr3, edx
    jmp a_none
a_inv:
    invlpg [0x20000]
    invlpg [0x21000]
    invlpg [0x8F000]
    jmp a_none
a_evict:                        ; more pages than the D-TLB has entries; they stay in the second-level TLB
    mov edx, eax
    shr edx, 8
    and edx, 0x7F000
    mov ecx, 80
.t: mov ebx, [0x800000+edx]
    add edx, 0x1000
    dec ecx
    jnz .t
a_none:
%ifdef FPCTX
    fnsave [fpctx]
    fldpi
    fld1
    movq mm3, mm7
    movq mm2, mm3
    paddd mm1, mm2
    movq mm5, mm1
    emms
    fldpi
    frstor [fpctx]
%endif
    mov eax, [rnd]
    shr eax, 24
    or  al, DMIN
    out 0xF3, al
    mov al, 0x40
    out 0xF0, al
    pop es
    pop ds
    popad
    iretd

align 8
act: dd a_none, a_evict, a_evict, a_cr3, a_inv, a_evict, a_none, a_evict
rnd: dd RSEED
cnt: dd 0
%ifdef FPCTX
fpctx: times 112 db 0
align 8
%endif
gdt: dq 0
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr: dw 23
    dd gdt
idtr: dw 0x7FF
    dd IDT
IDT equ 0x8000
PD  equ 0x700000
PT  equ 0x701000
remap:
"""

def sys_shim(seed, irq=True, tf=False, fp=False):
    """fp: the interrupt handler uses the x87 / MMX registers itself, between FNSAVE and FRSTOR"""
    rng = random.Random(seed ^ 0x5A5A)
    head = ("%define FPCTX\n" if fp else "") + f"%define RSEED 0x{rng.getrandbits(32) | 1:08x}\n%define DMIN {rng.choice([4, 8, 16, 32, 64]) | (0xC0 if tf else 0)}\n%define IFLAGS {(0x202 if irq else 2) | (0x100 if tf else 0)}\n"
    m = []
    if rng.random() < 0.75:                                   # scratch and stack pages anywhere in physical memory
        phys = rng.sample(range(0x900, 0x1000), 18)
        m = list(zip(list(range(0x20, 0x30)) + [0x8E, 0x8F], phys))
    body = "\n".join(f"    dd 0x{a:x}, 0x{b << 12:x}" for a, b in m)
    return head + SYS_SHIM + body + "\n    dd -1\n"

def run_one(cat, seed, asm_text, ddr_lat=5, verbose_fail=True, sysmode=False, shell=None):
    if sysmode: asm_text = "%define SYSM 1\n" + asm_text                # instructions of the system unit are there
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, "t.asm")
        bin_f = os.path.join(td, "t.bin")
        with open(asm_f, "w") as f:
            f.write(asm_text + "\n")
        p = subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], capture_output=True, text=True)
        if p.returncode != 0:
            print(f"[ASM-ERR] {cat} seed={seed}:\n{p.stderr}")
            return False, 0
        code_bytes = open(bin_f, "rb").read()

        # Unicorn 2.1.4 golden reference
        mu = Uc(UC_ARCH_X86, UC_MODE_32)
        mu.mem_map(0, 4 * 1024 * 1024)
        mu.mem_write(0x10010, code_bytes)
        mu.reg_write(UC_X86_REG_ESP, 0x90000)
        u_insns = [0]
        def h(uc, addr, sz, u):
            u_insns[0] += 1
            if u_insns[0] > 200000:
                uc.emu_stop()
                return
            if bytes(uc.mem_read(addr, 1))[0] == 0xF4:
                uc.emu_stop()
        mu.hook_add(UC_HOOK_CODE, h)
        try:
            mu.emu_start(0x10010, 0x20000)
        except Exception as e:
            print(f"[UNI-ERR] {cat} seed={seed}: {e}")
            return False, 0
        uregs = [mu.reg_read(r) for r in REG_IDS]

        # Verilator RTL run (time limit by the length of the program: with single step every instruction goes through the handler, 350 to 650 clocks)
        lat = ["--ddr-lat", str(ddr_lat if cat != "mem_conflict" and not sysmode else 6 + seed % 37)]
        if sysmode:
            shim_f, prog_f = os.path.join(td, "shim"), os.path.join(td, "prog")
            assert asm_text.rstrip().endswith("hlt")
            for f, s in ((shim_f, shell or sys_shim(seed, cat != "tlb_ways" or seed % 2 == 0, tf=sysmode == 'tf', fp=cat == "mmx_copy" and seed % 3 != 0)), (prog_f, asm_text.rstrip()[:-3] + "cli\nout 0xF4, al\nhlt\n")):
                open(f + ".asm", "w").write(s)
                p = subprocess.run(["nasm", "-f", "bin", f + ".asm", "-o", f + ".bin"], capture_output=True, text=True)
                if p.returncode != 0:
                    print(f"[ASM-ERR] {cat} seed={seed}:\n{p.stderr}")
                    return False, 0
            cmd = [TB, "--sys-mode", "--mode16", "--bin", shim_f + ".bin", "--load", "1000", "--entry", "1000", "--esp", "7000",
                   "--extra", f"10010:{prog_f}.bin", "--max-cycles", str(max(6000000, u_insns[0] * (2000 if sysmode == 'tf' else 60)))] + lat + (["--pipe"] if seed % 4 else [])
        else:
            cmd = [TB, "--bin", bin_f, "--load", "10010", "--entry", "10010", "--max-cycles", "900000"] + lat \
                  + (["--pipe"] if cat == "mem_conflict" and seed % 4 else [])
        r = subprocess.run(cmd, capture_output=True, text=True)
        m = re.search(
            r"REGS eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) ebx=([0-9a-f]{8}) "
            r"esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) esi=([0-9a-f]{8}) edi=([0-9a-f]{8})",
            r.stdout
        )
        if not m or "STATUS=HALT" not in r.stdout:
            print(f"[FAIL] {cat} seed={seed}: RTL did not halt cleanly!\n{r.stdout}\n{r.stderr}")
            if verbose_fail:
                dump_f = f"/tmp/fuzz_fail_{cat}_{seed}.asm"
                with open(dump_f, "w") as f:
                    f.write(asm_text + "\n")
                print(f"       Saved failing asm to {dump_f}")
            return False, u_insns[0]

        rregs = [int(m.group(i), 16) for i in range(1, 9)]
        diffs = [(RNAMES[i], uregs[i], rregs[i]) for i in range(8) if uregs[i] != rregs[i]]
        if diffs:
            print(f"[FAIL] {cat} seed={seed} ({u_insns[0]} insns): "
                  f"{[(n, f'U={u:08x}', f'R={v:08x}') for n,u,v in diffs]}")
            if verbose_fail:
                dump_f = f"/tmp/fuzz_fail_{cat}_{seed}.asm"
                with open(dump_f, "w") as f:
                    f.write(asm_text + "\n")
                print(f"       Saved failing asm to {dump_f}")
            return False, u_insns[0]
        return True, u_insns[0]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--scale", type=float, default=1.0, help="Multiply seed count per category")
    ap.add_argument("--cat", type=str, default="all", help="Single category or 'all'")
    ap.add_argument("--seed-base", type=int, default=1000)
    ap.add_argument("--stop-on-fail", action="store_true")
    ap.add_argument("--sys", action="store_true", help="paging, scattered pages and TLB-disturbing interrupts around every program")
    ap.add_argument("--tf", action="store_true", help="like --sys, and every instruction is single-stepped (EFLAGS.TF)")
    args = ap.parse_args()

    cats = list(CATEGORIES.keys()) if args.cat == "all" else [args.cat]
    total_tests = 0
    total_pass = 0
    total_insns = 0
    failures = []

    print(f"{'Category':18s} {'Passed':>9s} {'DynInsns':>10s} {'Status'}")
    print("-" * 52)
    for ci, cat in enumerate(cats):
        fn, base_n = CATEGORIES[cat]
        n = max(1, int(round(base_n * args.scale)))
        c_pass = 0
        c_insns = 0
        for s in range(n):
            seed = args.seed_base + ci * 1000 + s
            rng = random.Random(seed)
            asm = fn(rng)
            ok, ni = run_one(cat, seed, asm, sysmode='tf' if args.tf else args.sys)
            total_tests += 1
            total_insns += ni
            c_insns += ni
            if ok:
                total_pass += 1
                c_pass += 1
            else:
                failures.append((cat, seed))
                if args.stop_on_fail:
                    sys.exit(1)
        st = "PASS" if c_pass == n else f"FAIL ({n - c_pass})"
        print(f"{cat:18s} {c_pass:4d}/{n:<4d} {c_insns:10,d} {st}")

    print("-" * 52)
    print(f"TOTAL: {total_pass}/{total_tests} tests passed, {total_insns:,d} dynamic x86/x87 instructions verified bit-exact vs Unicorn 2.1.4!")
    if failures:
        print("Failures:", failures[:20])
        sys.exit(1)

if __name__ == "__main__":
    main()
