"""fwd.py [tb_k62]: latency of chains that go through memory (a value is stored and read back at once), in clocks for each step; what old compilers do with every floating point
temporary. Each loop has 8 dependent steps; the pure operations beside them show what the way through the memory costs."""
import labpath
import sys
sys.path.insert(0, labpath.W + '/sim'); import perf_microbench as p
if len(sys.argv) > 1: p.TB = sys.argv[1]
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
 ('m64   fst [m]; fadd [m] on st0', A + '\n    fld qword [edi+16]', 'fst qword [edi]\n    fadd qword [edi]'),
 ('m32   fld; fadd k; fstp', A, 'fld dword [edi+32]\n    fadd qword [edi+16]\n    fstp dword [edi+32]'),
 ('m80   fld; fadd k; fstp', A + '\n    fld qword [edi]\n    fstp tword [edi+64]', 'fld tword [edi+64]\n    fadd qword [edi+16]\n    fstp tword [edi+64]'),
 ('m64   fst st0 -> mov eax -> no chain', A + '\n    fld qword [edi]', 'fst qword [edi]\n    mov eax, [edi+4]'),
 ('copy  2 x 32 bit written, m64 read', A, 'mov eax, [edi]\n    mov [edi+48], eax\n    mov eax, [edi+4]\n    mov [edi+52], eax\n    fld qword [edi+48]\n    fstp qword [edi]'),
]
print(f'{"chain":44s} {"clocks/step":>11s}   IPC')
for n, a, s in T:
    it = 200; r = p.run_probe(n, 8 * it, 'c', loop(a, s, 8, it)); print(f'{n:44s} {r["val"]:11.2f}  {r["ipc"]:5.2f}')
