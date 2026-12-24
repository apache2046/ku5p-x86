"""trlat.py [tb_k62]: latency of the slow x87 instructions in clocks (dependent chains), and of the integer conversions of old C libraries; the values of a Pentium II (Fog's tables, from memory: check before quoting)"""
import labpath
import sys
sys.path.insert(0, labpath.W + '/sim'); import perf_microbench as p
if len(sys.argv) > 1: p.TB = sys.argv[1]
I = 'mov edi, 0x20000\n    mov dword [edi], 0x9999999A\n    mov dword [edi+4], 0x3FE99999\n    mov dword [edi+8], 0x33333333\n    mov dword [edi+12], 0x3FD33333\n    mov dword [edi+16], 0x0F7F\n    fninit\n    fnstcw [edi+20]'
T = [
 ('fsqrt (64 bit)', I + '\n    fld qword [edi]', 'fsqrt', '69'), ('fdiv (64 bit)', I + '\n    fld qword [edi]\n    fld qword [edi+8]', 'fdiv st0, st1', '38'), ('fsin', I + '\n    fld qword [edi]', 'fsin', '27-103'), ('fcos', I + '\n    fld qword [edi]', 'fcos', '27-103'),
 ('fsincos (+ fmulp)', I + '\n    fld qword [edi]', 'fsincos\n    fmulp st1, st0', ''), ('fptan (+ fstp st0)', I + '\n    fld qword [edi+8]', 'fptan\n    fstp st0', ''), ('fpatan (+ fld)', I + '\n    fld qword [edi]', 'fld qword [edi+8]\n    fpatan', '~100'),
 ('f2xm1', I + '\n    fld qword [edi+8]', 'f2xm1', '~66'), ('fyl2x (+ fld1, fxch, fabs)', I + '\n    fld qword [edi+8]', 'fld1\n    fxch st1\n    fabs\n    fyl2x', '~103'), ('fyl2xp1 (+ fld1, fxch)', I + '\n    fld qword [edi+8]', 'fld1\n    fxch st1\n    fyl2xp1', '~103'),
 ('fscale', I + '\n    fldz\n    fld qword [edi]', 'fscale', '56'), ('frndint', I + '\n    fld qword [edi]', 'frndint', '31'), ('fprem', I + '\n    fld qword [edi+8]\n    fld qword [edi]', 'fprem', '23'), ('fxtract (+ faddp)', I + '\n    fld qword [edi]', 'fxtract\n    faddp st1, st0\n    fabs\n    fsqrt', ''),
 ('fldcw a; fistp; fldcw b (int cast)', I + '\n    fld qword [edi]', 'fldcw [edi+16]\n    fist dword [edi+24]\n    fldcw [edi+20]', ''), ('fnstcw + fnstsw ax', I, 'fnstcw [edi+28]\n    fnstsw ax', ''), ('fild; fistp', I, 'fild dword [edi+24]\n    fistp dword [edi+24]', '')]
print(f'{"instruction":38s} {"clocks":>8s}   Pentium II')
for n, a, s, ref in T:
    body = f"\n    {a}\n    mov ecx, 60\n  .lp:\n" + ''.join(f'    {s}\n' for _ in range(4)) + "    dec ecx\n    jnz .lp\n    fstp st0\n    mov ebx, 1\n"
    try: r = p.run_probe(n, 240, 'c', body); print(f'{n:38s} {r["val"]:8.1f}   {ref}')
    except Exception as e: print(n, str(e)[:200])
