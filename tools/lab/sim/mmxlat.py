"""mmxlat.py [tb_k62]: MMX in clocks: latencies (dependent chains) and throughput (independent operations), ways between MMX, integer registers and memory, and small inner loops as software renderers and codecs have them.
Values of the Pentium MMX (P5) and the Pentium II (P6): latency / one every n clocks, from Agner Fog's tables and Intel's optimisation manual as I remember them (check before quoting)"""
import labpath
import sys
sys.path.insert(0, labpath.W + '/sim'); import perf_microbench as p
if len(sys.argv) > 1: p.TB = sys.argv[1]
A = 'mov edi, 0x20000\n    mov esi, 0x21000\n    mov ebp, 0x22000\n    xor eax, eax\n    ' + '\n    '.join(f'mov dword [edi+{4 * i}], 0x{(i * 0x01234567 + 0x00FF10) & 0xFFFFFFFF:x}\n    mov [esi+{4 * i}], eax\n    mov dword [ebp+{4 * i}], 0x{(i * 0x89ABCDEF) & 0xFFFFFFFF:x}' for i in range(16)) + '\n    fninit\n    movq mm7, [edi]\n    pxor mm6, mm6\n    movq mm5, [ebp]\n    movq mm0, [edi]\n    movq mm1, [edi+8]\n    movq mm2, [edi+16]\n    movq mm3, [edi+24]'
def chain(s): return ('lat', s, 1)
L = [('paddw mm0,mm7', 'paddw mm0, mm7', 8, 1, '1'), ('pmullw mm0,mm7', 'pmullw mm0, mm7', 8, 1, '3'), ('pmaddwd mm0,mm7', 'pmaddwd mm0, mm7', 8, 1, '3'), ('psrlw mm0,1', 'psrlw mm0, 1', 8, 1, '1'), ('punpcklbw mm0,mm7', 'punpcklbw mm0, mm7', 8, 1, '1'),
 ('packuswb mm0,mm7', 'packuswb mm0, mm7', 8, 1, '1'), ('movq mm0,mm1; movq mm1,mm0', 'movq mm1, mm0\n    movq mm0, mm1', 8, 2, '1'),
 ('movd eax,mm0; movd mm0,eax (round trip)', 'movd eax, mm0\n    movd mm0, eax', 8, 1, '2'), ('movd eax,mm0; imul; movd mm0,eax', 'movd eax, mm0\n    lea eax, [eax+1]\n    movd mm0, eax', 8, 1, '3'),
 ('movq [m],mm0; movq mm0,[m]', 'movq [esi], mm0\n    movq mm0, [esi]', 8, 1, 'P6 about 6'), ('movd [m],mm0; mov eax,[m]; movd mm0,eax', 'movd [esi], mm0\n    mov eax, [esi]\n    movd mm0, eax', 8, 1, 'P6 about 7'),
 ('mov [m],eax; movd mm0,[m]; movd eax,mm0', 'mov [esi], eax\n    movd mm0, [esi]\n    movd eax, mm0', 8, 1, 'P6 about 7'), ('movd mm0,[edi+eax]; movd eax,mm0; and eax,0', 'movd mm0, [edi+eax]\n    movd eax, mm0\n    and eax, 0', 8, 1, 'P6 about 5'),
 ('T movq mm,[m] (loads)', '\n    '.join(f'movq mm{i % 4}, [edi+{8 * (i % 8)}]' for i in range(8)), 8, 8, '1'), ('T movq [m],mm (stores)', '\n    '.join(f'movq [esi+{8 * (i % 8)}], mm{i % 4}' for i in range(8)), 8, 8, '1'),
 ('T movd [m],mm (stores)', '\n    '.join(f'movd [esi+{4 * i}], mm{i % 4}' for i in range(8)), 8, 8, '1'), ('T mov [m],eax (stores)', '\n    '.join(f'mov [esi+{4 * i}], eax' for i in range(8)), 8, 8, '1'),
 ('T movd eax,mm', '\n    '.join(f'movd e{"abd"[i % 3]}x, mm{i % 4}' for i in range(6)), 8, 6, '1'), ('T movd mm,eax', '\n    '.join(f'movd mm{i % 4}, eax' for i in range(8)), 8, 8, '1'),
 ('T paddw', '\n    '.join(f'paddw mm{i % 4}, mm7' for i in range(8)), 8, 8, '0.5'), ('T pmullw', '\n    '.join(f'pmullw mm{i % 4}, mm7' for i in range(8)), 8, 8, '1'), ('T psrlw', '\n    '.join(f'psrlw mm{i % 4}, 1' for i in range(8)), 8, 8, '1'), ('T punpcklbw', '\n    '.join(f'punpcklbw mm{i % 4}, mm7' for i in range(8)), 8, 8, '1'),
 ('T paddw mm,[m]', '\n    '.join(f'paddw mm{i % 4}, [edi+{8 * (i % 8)}]' for i in range(8)), 8, 8, '1'),
 ('K texel: load byte, table, movd, punpck, pmul, pack, store', 'movzx eax, byte [edi+ebx]\n    movd mm0, [ebp+eax*4]\n    punpcklbw mm0, mm6\n    pmullw mm0, mm7\n    psrlw mm0, 8\n    packuswb mm0, mm6\n    movd [esi+ebx*4], mm0\n    inc ebx\n    and ebx, 15', 8, 1, ''),
 ('K blend 2 dots: movq a, movq b, psubw..paddb, movq [m]', 'movq mm0, [edi+ebx*8]\n    movq mm1, [ebp+ebx*8]\n    movq mm2, mm0\n    punpcklbw mm0, mm6\n    punpckhbw mm2, mm6\n    pmullw mm0, mm7\n    pmullw mm2, mm7\n    psrlw mm0, 8\n    psrlw mm2, 8\n    packuswb mm0, mm2\n    paddb mm0, mm1\n    movq [esi+ebx*8], mm0\n    inc ebx\n    and ebx, 7', 8, 1, ''),
 ('K 16 bit pack: 3 x pand/psrl/por, movd, mov word', 'movq mm0, [edi+ebx*8]\n    movq mm1, mm0\n    movq mm2, mm0\n    pand mm0, mm7\n    psrld mm1, 5\n    pand mm1, mm5\n    psrld mm2, 11\n    por mm0, mm1\n    por mm0, mm2\n    movd eax, mm0\n    mov [esi+ebx*2], ax\n    inc ebx\n    and ebx, 7', 8, 1, ''),
 ('K coordinates: paddd, movq, psrld, movd eax, mov al,[..]', 'paddd mm0, mm7\n    movq mm1, mm0\n    psrld mm1, 16\n    movd eax, mm1\n    and eax, 63\n    movzx edx, byte [edi+eax]\n    mov [esi+ebx], dl\n    inc ebx\n    and ebx, 15', 8, 1, ''),
 ('emms; fld; fstp; movq (change of the state)', 'emms\n    fld qword [edi]\n    fstp qword [esi]\n    movq mm0, [edi]', 8, 1, 'P5/P6 ~6-12 for emms')]
print(f'{"operation":62s} {"clocks":>7s}  {"IPC":>5s}   Pentium MMX / II')
for n, s, rep, div, ref in L:
    # the difference of a long and a short run: the preparation (some 570 clocks) made 2.0 clocks look like 3.2
    R = []
    for it in (60, 260):
        body = f'\n    {A}\n    xor ebx, ebx\n    xor eax, eax\n    mov ecx, {it}\n  .lp:\n' + f'    {s}\n' * rep + '    dec ecx\n    jnz .lp\n    emms\n    mov ebx, 1\n'
        try: R.append(p.run_probe('m' + str(L.index((n, s, rep, div, ref))), rep * it * div, 'c', body))
        except Exception as e: print(n, str(e)[:160]); break
    if len(R) == 2: c = R[1]['kcyc'] - R[0]['kcyc']; print(f'{n:62s} {c / (200 * rep * div):7.2f}  {(R[1]["kinsns"] - R[0]["kinsns"]) / c:5.2f}   {ref}', flush=True)
