#!/usr/bin/env python3
"""M1.1c Verification Suite: Full x87 Transcendentals (<= 1 ULP64) + INS/OUTS I/O."""
import math
import os
import re
import struct
import subprocess
import sys
import tempfile
from decimal import Decimal, getcontext

getcontext().prec = 100

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")


def run_rtl_bin(asm, max_cycles=400000):
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, "t.asm")
        bin_f = os.path.join(td, "t.bin")
        with open(asm_f, "w") as f:
            f.write(asm + "\n")
        subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], check=True)
        r = subprocess.run(
            [TB, "--bin", bin_f, "--load", "10010", "--entry", "10010",
             "--ddr-lat", "25", "--max-cycles", str(max_cycles)],
            capture_output=True, text=True,
        )
        m = re.search(
            r"REGS eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) "
            r"ebx=([0-9a-f]{8}) esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) "
            r"esi=([0-9a-f]{8}) edi=([0-9a-f]{8})",
            r.stdout,
        )
        if not m or "STATUS=HALT" not in r.stdout:
            raise RuntimeError(f"Did not halt cleanly:\n{r.stdout}\n{r.stderr}")
        return [int(m.group(i), 16) for i in range(1, 9)]


def d2u64(x):
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def u64_2d(u):
    return struct.unpack("<d", struct.pack("<Q", u))[0]


def ulp53(got, exp):
    if math.isnan(exp):
        return 0 if math.isnan(got) else 999999
    if math.isinf(exp):
        return 0 if (math.isinf(got) and math.copysign(1.0, got) == math.copysign(1.0, exp)) else 999999
    if exp == 0.0:
        if got == 0.0 and math.copysign(1.0, got) == math.copysign(1.0, exp):
            return 0
        return abs(got) / 1e-300
    g_u = d2u64(got)
    e_u = d2u64(exp)
    if (g_u >> 63) != (e_u >> 63):
        return 999999
    return abs(g_u - e_u)


def eval_unary(op_asm, x_val, check_c2=False):
    xu = d2u64(x_val)
    lo = xu & 0xFFFFFFFF
    hi = xu >> 32
    asm = f"""
        bits 32
        org 0x10010
        sub esp, 32
        mov dword [esp+0], 0x{lo:08x}
        mov dword [esp+4], 0x{hi:08x}
        fld qword [esp+0]
        {op_asm}
        fnstsw ax
        movzx ecx, ax
        fstp qword [esp+8]
        mov eax, [esp+8]
        mov edx, [esp+12]
        add esp, 32
        hlt
    """
    regs = run_rtl_bin(asm)
    got_u = regs[0] | (regs[2] << 32)
    sw = regs[1]
    return u64_2d(got_u), got_u, sw


def eval_binary(op_asm, st1_val, st0_val):
    # Push st1 first, then st0
    u1 = d2u64(st1_val)
    u0 = d2u64(st0_val)
    asm = f"""
        bits 32
        org 0x10010
        sub esp, 32
        mov dword [esp+0],  0x{u1 & 0xFFFFFFFF:08x}
        mov dword [esp+4],  0x{u1 >> 32:08x}
        mov dword [esp+8],  0x{u0 & 0xFFFFFFFF:08x}
        mov dword [esp+12], 0x{u0 >> 32:08x}
        fld qword [esp+0]
        fld qword [esp+8]
        {op_asm}
        fnstsw ax
        movzx ecx, ax
        fstp qword [esp+16]
        mov eax, [esp+16]
        mov edx, [esp+20]
        add esp, 32
        hlt
    """
    regs = run_rtl_bin(asm)
    got_u = regs[0] | (regs[2] << 32)
    return u64_2d(got_u), got_u, regs[1]


def eval_fsincos(x_val):
    xu = d2u64(x_val)
    asm = f"""
        bits 32
        org 0x10010
        sub esp, 32
        mov dword [esp+0], 0x{xu & 0xFFFFFFFF:08x}
        mov dword [esp+4], 0x{xu >> 32:08x}
        fld qword [esp+0]
        fsincos
        fnstsw ax
        movzx ecx, ax
        fstp qword [esp+8]   ; ST(0) = cos
        fstp qword [esp+16]  ; ST(1) = sin
        mov eax, [esp+8]
        mov edx, [esp+12]
        mov ebx, [esp+16]
        mov esi, [esp+20]
        add esp, 32
        hlt
    """
    regs = run_rtl_bin(asm)
    c_u = regs[0] | (regs[2] << 32)
    s_u = regs[3] | (regs[6] << 32)
    return u64_2d(s_u), u64_2d(c_u), regs[1]


def eval_fptan(x_val):
    xu = d2u64(x_val)
    asm = f"""
        bits 32
        org 0x10010
        sub esp, 32
        mov dword [esp+0], 0x{xu & 0xFFFFFFFF:08x}
        mov dword [esp+4], 0x{xu >> 32:08x}
        fld qword [esp+0]
        fptan
        fnstsw ax
        movzx ecx, ax
        fstp qword [esp+8]   ; ST(0) = +1.0
        fstp qword [esp+16]  ; ST(1) = tan(x)
        mov eax, [esp+8]
        mov edx, [esp+12]
        mov ebx, [esp+16]
        mov esi, [esp+20]
        add esp, 32
        hlt
    """
    regs = run_rtl_bin(asm)
    one_u = regs[0] | (regs[2] << 32)
    tan_u = regs[3] | (regs[6] << 32)
    return u64_2d(one_u), u64_2d(tan_u), regs[1]


def test_trig():
    vals = [
        0.0, -0.0, 1e-18, -1e-12, 1e-6, 2.0**-11, 2.0**-10, 0.25, -0.5,
        math.pi / 6, math.pi / 4, math.pi / 2, math.pi, -math.pi,
        3.0 * math.pi / 2, 100.0, -12345.6789, 2.0**30, 2.0**50,
    ]
    max_s = max_c = max_t = 0
    for x in vals:
        gs, _, sws = eval_unary("fsin", x)
        gc, _, swc = eval_unary("fcos", x)
        es = math.sin(x)
        ec = math.cos(x)
        us = ulp53(gs, es)
        uc = ulp53(gc, ec)
        max_s = max(max_s, us)
        max_c = max(max_c, uc)
        assert (sws & 0x0400) == 0, f"FSIN({x}) unexpected C2=1"
        assert (swc & 0x0400) == 0, f"FCOS({x}) unexpected C2=1"
        assert us <= 1, f"FSIN({x}): got={gs!r} exp={es!r} ulp53={us}"
        assert uc <= 1, f"FCOS({x}): got={gc!r} exp={ec!r} ulp53={uc}"
    # Out-of-range |x| >= 2^63 -> C2=1 and ST(0) unchanged!
    big = 2.0**63
    g_big, _, sw_big = eval_unary("fsin", big)
    assert (sw_big & 0x0400) != 0 and g_big == big, f"FSIN(2^63) failed: got={g_big}, sw={sw_big:#x}"
    # FSINCOS & FPTAN
    for x in [-1.234567, 0.0, 1e-9, 0.7, 2.5]:
        s2, c2, sw2 = eval_fsincos(x)
        assert (sw2 & 0x0400) == 0
        assert ulp53(s2, math.sin(x)) <= 1 and ulp53(c2, math.cos(x)) <= 1
        one, t2, swt = eval_fptan(x)
        ut = ulp53(t2, math.tan(x))
        max_t = max(max_t, ut)
        assert one == 1.0 and (swt & 0x0400) == 0 and ut <= 1, f"FPTAN({x}): one={one} got={t2} exp={math.tan(x)} ulp53={ut}"
    # Specials
    g_inf, _, _ = eval_unary("fsin", float("inf"))
    assert math.isnan(g_inf), "FSIN(+inf) must be NaN"
    print(f"[PASS] FSIN/FCOS/FSINCOS/FPTAN ({len(vals)} pts + 2^63 C2 + specials, max_ulp53: sin={max_s} cos={max_c} tan={max_t})")


def test_fpatan():
    cases = [
        (0.0, 1.0), (-0.0, 1.0), (0.0, -1.0), (-0.0, -1.0),
        (1.0, 0.0), (-1.0, 0.0), (1.0, -0.0), (-1.0, -0.0),
        (1e-18, 1.0), (1e-8, 1.0), (1.0, 1e-8), (1.0, 1e-18),
        (1.0, 1.0), (-1.0, 1.0), (1.0, -1.0), (-1.0, -1.0),
        (0.3, 1.7), (-0.3, 1.7), (1.7, 0.3), (-1.7, -0.3),
        (1e20, 1e20), (1e-20, -1e-20),
        (float("inf"), float("inf")), (float("inf"), float("-inf")),
        (float("-inf"), 5.0), (5.0, float("-inf")),
    ]
    max_u = 0
    for y, x in cases:
        g, _, _ = eval_binary("fpatan", y, x)
        e = math.atan2(y, x)
        u = ulp53(g, e)
        max_u = max(max_u, u)
        assert u <= 1, f"FPATAN(y={y}, x={x}): got={g!r} exp={e!r} ulp53={u}"
    print(f"[PASS] FPATAN ({len(cases)} quadrant/octant/tiny/special pts, max_ulp53={max_u})")


def test_exp_log():
    # F2XM1 across [-1.0, +1.0]
    e_vals = [0.0, -0.0, 1e-18, -1e-15, 1e-7, -1e-7, 2.0**-11, -2.0**-11,
              2.0**-10, -2.0**-10, 0.25, -0.25, 0.5, -0.5, 0.9999, -0.9999, 1.0, -1.0]
    max_e = 0
    for x in e_vals:
        g, _, _ = eval_unary("f2xm1", x)
        # High-precision reference: 2^x - 1 = expm1(x * ln(2))
        e = math.expm1(x * math.log(2.0))
        u = ulp53(g, e)
        max_e = max(max_e, u)
        assert u <= 1, f"F2XM1({x}): got={g!r} exp={e!r} ulp53={u}"

    # FYL2X: y * log2(x)
    l_cases = [
        (1.0, 1.0), (3.5, 2.0), (-2.0, 0.5), (1.0, 1.0 + 2.0**-30), (1.0, 1.0 - 2.0**-30),
        (2.5, 1.0 + 2.0**-12), (2.5, 1.0 - 2.0**-12), (1.25, 1.5), (1.0, 1024.0),
        (-3.0, 1e-100), (4.0, 1e100), (1.0, 0.0), (1.0, -1.0),
    ]
    max_l = 0
    for y, x in l_cases:
        g, _, _ = eval_binary("fyl2x", y, x)
        if x < 0:
            assert math.isnan(g), f"FYL2X(y={y}, x={x}) must be NaN"
            continue
        if x == 0.0:
            e = float("-inf") if y > 0 else float("inf")
        else:
            e = y * math.log2(x)
        u = ulp53(g, e)
        max_l = max(max_l, u)
        assert u <= 1, f"FYL2X(y={y}, x={x}): got={g!r} exp={e!r} ulp53={u}"

    # FYL2XP1: y * log2(1 + x)
    lp_cases = [
        (1.0, 0.0), (1.0, -0.0), (1.0, 1e-18), (1.0, -1e-15), (2.0, 1e-7), (-3.0, -1e-7),
        (1.0, 2.0**-11), (1.0, -2.0**-11), (1.0, 2.0**-10), (1.0, -2.0**-10),
        (1.5, 0.25), (1.5, -0.25), (1.0, 0.41421356237), (1.0, -0.2928932188),
        (1.0, 7.0), (1.0, -0.99), (1.0, -1.0), (1.0, -1.5),
    ]
    max_lp = 0
    for y, x in lp_cases:
        g, _, _ = eval_binary("fyl2xp1", y, x)
        if x < -1.0:
            assert math.isnan(g), f"FYL2XP1(y={y}, x={x}) must be NaN"
            continue
        if x == -1.0:
            e = float("-inf") if y > 0 else float("inf")
        else:
            e = y * (math.log1p(x) / math.log(2.0))
        u = ulp53(g, e)
        max_lp = max(max_lp, u)
        assert u <= 1, f"FYL2XP1(y={y}, x={x}): got={g!r} exp={e!r} ulp53={u}"
    print(f"[PASS] F2XM1/FYL2X/FYL2XP1 ({len(e_vals)+len(l_cases)+len(lp_cases)} pts, max_ulp53: f2xm1={max_e} fyl2x={max_l} fyl2xp1={max_lp})")


def test_pair():
    """sine and cosine of one operand share one run of the unit: other operations and other operands between them must not disturb the second result"""
    dq = lambda v: f"dd 0x{d2u64(v) & 0xFFFFFFFF:08x}, 0x{d2u64(v) >> 32:08x}"
    worst = 0
    for x, y, z in ((0.8, 0.3, 2.0), (-2.5, 1.7, 1e-3), (1e5, -0.9, -0.8), (0.01, 5.0, 0.0101)):
        asm = f"""
        bits 32
        org 0x10010
        fld qword [vx]
        fsin
        fstp st0
        fld qword [vy]
        fld qword [vz]
        fpatan              ; overwrites the registers of the pair
        fstp st0
        fld qword [vx]
        fcos
        fstp qword [r0]
        fld qword [vz]
        fcos                ; the registers hold the pair of x
        fstp qword [r1]
        fld qword [vx]
        fsincos             ; the second half comes from the first run
        fstp qword [r2]
        fstp qword [r3]
        mov eax, [r0]
        mov ecx, [r0+4]
        mov edx, [r1]
        mov ebx, [r1+4]
        mov esi, [r2]
        mov edi, [r2+4]
        mov ebp, [r3]
        mov esp, [r3+4]
        hlt
        align 8
        vx: {dq(x)}
        vy: {dq(y)}
        vz: {dq(z)}
        r0: dd 0, 0
        r1: dd 0, 0
        r2: dd 0, 0
        r3: dd 0, 0
        """
        r = run_rtl_bin(asm); g = [r[0] | r[1] << 32, r[2] | r[3] << 32, r[6] | r[7] << 32, r[5] | r[4] << 32]
        for v, f, w, n in zip(g, (math.cos, math.cos, math.cos, math.sin), (x, z, x, x), ('fcos behind fsin and fpatan', 'fcos behind fcos of another operand', 'fsincos: cos', 'fsincos: sin')):
            u = ulp53(u64_2d(v), f(w)); worst = max(worst, u)
            assert u <= 1, f"{n}({w}): got={u64_2d(v)!r} exp={f(w)!r} ulp53={u}"
    print(f"[PASS] FSIN/FCOS pairs with other operations between them (max_ulp53={worst})")


def test_trig_hard():
    """The numbers of 64 bits that are closest to a multiple of pi/2 (2^-68 of a quadrant): 2/pi must be known to 64 + 62 + 68 bits and more. Until int32 the unit had 144
    bits of it, and only the first 28 bits of these cosines were right. All bits of the result are compared; the values are from sim/x87_exact.py."""
    cases = [(0x402F, 0xFB3AB09A4BA1D149, 0xBFBA, 0xDDE293C6704A0EC2), (0x4008, 0x8CFA9DCCAE6CF42C, 0x3FBB, 0xDCBCE5E4B5396AF8), (0x403B, 0x92EBC57F85963E64, 0xBFBB, 0xE07FC7FD31B3447A)]
    for se, m, cse, cm in cases:
        for neg in (0, 0x8000):
            asm = f"""
            bits 32
            org 0x10010
            fld tword [vx]
            fsincos
            fstp tword [r0]
            fstp tword [r1]
            mov eax, [r0]
            mov ecx, [r0+4]
            movzx edx, word [r0+8]
            mov ebx, [r1]
            mov esi, [r1+4]
            movzx edi, word [r1+8]
            hlt
            align 8
            vx: dd 0x{m & 0xFFFFFFFF:08x}, 0x{m >> 32:08x}
                dw 0x{se | neg:04x}, 0, 0, 0
            r0: dd 0, 0, 0, 0
            r1: dd 0, 0, 0, 0
            """
            r = run_rtl_bin(asm); c, s = (r[2], r[1] << 32 | r[0]), (r[7], r[6] << 32 | r[3])
            assert c == (cse, cm), f"FCOS({se | neg:04x}:{m:016x}): got={c[0]:04x}:{c[1]:016x} exp={cse:04x}:{cm:016x}"
            assert s == (0xBFFF ^ neg, 1 << 63), f"FSIN({se | neg:04x}:{m:016x}): got={s[0]:04x}:{s[1]:016x} exp=-+1"
    print(f"[PASS] FSINCOS next to multiples of pi/2, all 80 bits ({2 * len(cases)} operands)")


def test_ins_outs():
    # Verify single INSB/OUTSB and REP INSB/OUTSB against built-in PIT port 0x40/0x43!
    asm = """
        bits 32
        org 0x10010
        cld
        mov edi, 0x22300
        mov esi, 0x22320
        mov byte [esi], 0x00
        mov byte [esi+1], 0x00
        ; Reset PIT hi/lo toggle via OUTSB to port 0x43
        mov dx, 0x0043
        outsb
        ; Read 4 bytes from PIT port 0x40 via REP INSB
        mov dx, 0x0040
        mov ecx, 4
        rep insb
        ; Also test single INSB and REP OUTSB (ECX=2)
        insb
        mov dx, 0x0043
        mov ecx, 2
        rep outsb
        ; Check EDI advanced by 5 (0x22305), ESI advanced by 3 (0x22323), ECX == 0, non-zero PIT bytes read!
        mov eax, [0x22300]
        mov ebx, edi
        mov edx, esi
        hlt
    """
    regs = run_rtl_bin(asm)
    eax, ecx, edx, ebx = regs[0], regs[1], regs[2], regs[3]
    assert ebx == 0x22305, f"INSB EDI expected 0x22305, got {ebx:#x}"
    assert edx == 0x22323, f"OUTSB ESI expected 0x22323, got {edx:#x}"
    assert ecx == 0, f"REP OUTSB ECX expected 0, got {ecx:#x}"
    assert eax != 0, f"REP INSB from PIT 0x40 returned 0!"
    print(f"[PASS] INSB/OUTSB & REP INSB/OUTSB (EDI={ebx:#x}, ESI={edx:#x}, PIT_data={eax:#010x})")


def test_fprem1_ieee():
    # Exact IEEE-754 / Intel SDM FPREM1 cases including D == -1 (0.75 rem 1.0 -> -0.25, Q=1!)
    # (Tests IEEE-754 exactness beyond Unicorn/QEMU's expdif<0 shortcut!)
    cases = [
        (1.0, 0.75, -0.25, 0x0200),   # Q=1 -> C1=1
        (1.0, -0.75, 0.25, 0x0200),   # Q=1 -> C1=1, sign flipped!
        (1.0, 0.5, 0.5, 0x0000),      # Exact half -> tie to even Q=0!
        (1.0, 1.5, -0.5, 0x4000),     # Exact half -> tie to even Q=2 (C3=1)!
        (1.0, 2.5, 0.5, 0x4000),      # Exact half -> tie to even Q=2 (C3=1)!
        (1.0, 3.5, -0.5, 0x0100),     # Exact half -> tie to even Q=4 (C0=1)!
        (3.0, 17.5, -0.5, 0x4100),    # Q=6 (C0=1, C3=1, C1=0)
    ]
    for b, a, exp_r, exp_sw in cases:
        g, _, sw = eval_binary("fprem1", b, a)
        assert g == exp_r, f"FPREM1({a}, {b}): got={g!r} exp={exp_r!r}"
        assert (sw & 0x4700) == exp_sw, f"FPREM1({a}, {b}): sw={sw & 0x4700:#06x} exp={exp_sw:#06x}"
    print(f"[PASS] FPREM1 IEEE-754 exact ({len(cases)} cases incl. D==-1 & ties-to-even)")


if __name__ == "__main__":
    test_trig()
    test_fpatan()
    test_exp_log()
    test_fprem1_ieee()
    test_pair()
    test_trig_hard()
    test_ins_outs()
    print("=== ALL M1.1c x87 TRANSCENDENTAL & I/O STRING TESTS PASSED ===")
