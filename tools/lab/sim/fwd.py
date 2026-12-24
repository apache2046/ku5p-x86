"""fwd.py [tb_k62 [tb_k62 ...]]: the way of a value through memory. Chains: latency of loops in which a value is stored and read back at once, in clocks for each step; what old compilers do with
every floating point temporary (8 dependent steps in each loop; the pure operations beside them show what the way through the memory costs). Copies: throughput of 64-bit stores
inside the L1D, nothing depends on them, in clocks for each value. Several simulators: side by side"""
import labpath
import os, sys
sys.path.insert(0, labpath.W + '/sim'); import perf_microbench as p


def loop(init, step, n=8, it=200, end=''): return f"\n    {init}\n    mov ecx, {it}\n  .lp:\n" + ''.join(f'    {step}\n' for _ in range(n)) + f"    dec ecx\n    jnz .lp\n    {end}\n    mov ebx, 1\n"


A = 'mov edi, 0x20000\n    mov dword [edi], 1\n    mov dword [edi+4], 0x3FF00000\n    mov dword [edi+16], 0\n    mov dword [edi+20], 0x3F500000\n    mov dword [edi+32], 0x3F800000\n    mov dword [edi+48], 0\n    mov dword [edi+52], 0\n    fninit'
T = [
 ('int   mov r,[m]; add r,1; mov [m],r', A, 'mov eax, [edi]\n    add eax, 1\n    mov [edi], eax'),
 ('int   add dword [m], 1', A, 'add dword [edi], 1'),
 ('int   push/pop', A, 'push eax\n    pop eax'),
 ('fadd  st0 (no memory)', A + '\n    fld qword [edi+16]\n    fld qword [edi]', 'fadd st0, st1'),
 ('m64   fld [m]; fstp [m]', A, 'fld qword [edi]\n    fstp qword [edi]'),
 ('m64   fld; fadd k; fstp', A, 'fld qword [edi]\n    fadd qword [edi+16]\n    fstp qword [edi]'),
 ('m64   fadd [m]; fst [m] (st0 kept)', A + '\n    fld qword [edi+16]', 'fld qword [edi]\n    fadd st0, st1\n    fstp qword [edi]'),
 ('m64   fst [m]; fmul [m] on st0', A + '\n    fld1', 'fst qword [edi]\n    fmul qword [edi]'),
 ('m32   fld; fadd k; fstp', A, 'fld dword [edi+32]\n    fadd qword [edi+16]\n    fstp dword [edi+32]'),
 ('m80   fld; fadd k; fstp', A + '\n    fld qword [edi]\n    fstp tword [edi+64]', 'fld tword [edi+64]\n    fadd qword [edi+16]\n    fstp tword [edi+64]'),
 ('m64   fst st0 -> mov eax -> no chain', A + '\n    fld qword [edi]', 'fst qword [edi]\n    mov eax, [edi+4]'),
 ('copy  2 x 32 bit written, m64 read', A, 'mov eax, [edi]\n    mov [edi+48], eax\n    mov eax, [edi+4]\n    mov [edi+52], eax\n    fld qword [edi+48]\n    fstp qword [edi]'),
 ('int   fild; fistp m32', A, 'fild dword [edi]\n    fistp dword [edi]'),
 ('mmx   movq; paddd; movq', A, 'movq mm0, [edi]\n    paddd mm0, mm1\n    movq [edi], mm0'),
]


# 2 KB copied 40 times; the groups of 8 are those of the MMX Speed Test
def copy(body, step, it=40): return f"""
    mov esi, 0x20000
    mov edi, 0x20C40
    mov ecx, 512
  .fl:
    mov dword [esi+ecx*4-4], 0x3FF00000
    dec ecx
    jnz .fl
    fninit
    mov edx, {it}
  .o:
    mov esi, 0x20000
    mov edi, 0x20C40
    xor ecx, ecx
  .lp:
{body}
    add ecx, {step}
    cmp ecx, 2048
    jb .lp
    dec edx
    jnz .o
    emms
    mov ebx, 1
"""


def x8(s, w=8): return ''.join('    ' + s.format(i=i, o=w * i) + '\n' for i in range(8))


P = '    lea esi, [esi+64]\n    lea edi, [edi+64]\n'                 # (the loop puts them back)
C = [
 ('copy  doubles: fld m64; fstp m64', x8('fld qword [esi+ecx+{o}]\n    fstp qword [edi+ecx+{o}]'), 8),
 ('copy  MOVQ: 8 loads, 8 paddb mm,m64, 8 stores', x8('movq mm{i}, [esi+ecx+{o}]') + x8('paddb mm{i}, [esi+ecx+{o}]') + x8('movq [edi+ecx+{o}], mm{i}'), 8),
 ('copy  MOVQ: 8 loads, 8 stores', x8('movq mm{i}, [esi+ecx+{o}]') + x8('movq [edi+ecx+{o}], mm{i}'), 8),
 ('copy  doubles, pointers without an index', x8('fld qword [esi+{o}]\n    fstp qword [edi+{o}]') + P, 8),
 ('copy  MOVQ 8 + 8 paddb + 8, no index', x8('movq mm{i}, [esi+{o}]') + x8('paddb mm{i}, [esi+{o}]') + x8('movq [edi+{o}], mm{i}') + P, 8),
 ('copy  MOVQ 8 + 8, no index', x8('movq mm{i}, [esi+{o}]') + x8('movq [edi+{o}], mm{i}') + P, 8),
 ('copy  floats: fld m32; fstp m32', x8('fld dword [esi+ecx+{o}]\n    fstp dword [edi+ecx+{o}]', 4), 4),
 ('copy  dwords: mov r32,m; mov m,r32', x8('mov eax, [esi+ecx+{o}]\n    mov [edi+ecx+{o}], eax', 4), 4),
]


def bodies():
    """[(name, asm text, steps)]"""
    return [(n, loop(a, s), 8 * 200) for n, a, s in T] + [(n, copy(b, 8 * w), 40 * 2048 // w) for n, b, w in C]


def main():
    tb = [os.path.abspath(x) for x in sys.argv[1:]] or [p.TB]
    print(f'{"clocks for each step (IPC)":48s}' + ''.join(f'{os.path.basename(t)[:15]:>16s}' for t in tb))
    for n, b, k in bodies():
        s = f'{n:48s}'
        for t in tb: p.TB = t; r = p.run_probe(n, k, 'c', b); s += f'{r["val"]:9.2f} ({r["ipc"]:4.2f})'
        print(s, flush=True)


if __name__ == '__main__': main()
