"""mmxkern.py [-j N] [-k REGEX] [-v N] <tb_k62> [<tb_k62> ...]: real MMX code as flat programs: the MMX routines of the Xvid codec (IDCT, DCT, motion compensation, quantiser, SAD, colour conversion:
NASM sources in LAB/dl_apps/xvid) and inner loops as software renderers of games have them. Clocks for one unit of work (difference of a long and a short run, so without the preparation), IPC;
with several simulators the change against the first one. The checksum of the output has to be the same everywhere.
Every kernel runs with three (-v) starting positions: the FP pipe of an MMX operation is chosen when it is decoded and then kept in the micro-op cache, so one operation more or less in front of
the loop changes the clocks by up to 10 %; the mean counts."""
import labpath
import concurrent.futures as cf, math, os, re, subprocess, sys, tempfile
X = labpath.LAB + '/dl_apps/xvid/x/src/xvidcore/src/'
IDCT, FDCT, MEM, INT, QH, SAD, CBP, RGB, YUYV = (X + p for p in ('dct/x86_asm/idct_mmx.asm', 'dct/x86_asm/fdct_mmx_ffmpeg.asm', 'utils/x86_asm/mem_transfer_mmx.asm', 'image/x86_asm/interpolate8x8_mmx.asm',
    'quant/x86_asm/quantize_h263_mmx.asm', 'motion/x86_asm/sad_mmx.asm', 'bitstream/x86_asm/cbp_mmx.asm', 'image/x86_asm/colorspace_rgb_mmx.asm', 'image/x86_asm/colorspace_yuyv_mmx.asm'))
# data: 30000 coefficients (8 blocks), 30800 work blocks, 31000 picture A (64 bytes a line), 32000 picture B, 33000 output 8 bit, 34000 Y, 34400 U, 34600 V, 35000 output 32 bit, 36000 table of 256 colours, 36800 constants
N0, N1 = 6, 18                       # iterations of the short and the long run
C, W, A, B, O, Y, U, V, P, T, K = 0x30000, 0x30800, 0x31000, 0x32000, 0x33000, 0x34000, 0x34400, 0x34600, 0x35000, 0x36000, 0x36800


def call(f, *a): return ''.join(f'    push dword {x}\n' for x in reversed(a)) + f'    call {f}\n    add esp, {4 * len(a)}\n'
def each(n, f): return ''.join(f(i) for i in range(n))


def loop(n, body): return f'    mov dword [cnt2], {n}\n    xor ebx, ebx\n%%i:\n'.replace('%%i', '.i') + body + '    dec dword [cnt2]\n    jnz .i\n'


# name, sources, code of one iteration, units in it, what a unit is
KERN = [
 ('idct', [IDCT], each(4, lambda i: call('idct_mmx', C + 128 * i)), 4, '8x8 block'),
 ('fdct', [FDCT], each(4, lambda i: call('fdct_mmx_ffmpeg', C + 128 * i)), 4, '8x8 block'),
 ('decode: dequant, idct, add', [QH, IDCT, MEM], each(4, lambda i: call('dequant_h263_inter_mmx', W + 128 * i, C + 128 * i, 7) + call('idct_mmx', W + 128 * i) + call('transfer_16to8add_mmx', O + 8 * i, W + 128 * i, 64)), 4, '8x8 block'),
 ('encode: sub, fdct, quant', [QH, FDCT, MEM], each(4, lambda i: call('transfer_8to16sub_mmx', W + 128 * i, A + 8 * i, B + 8 * i, 64) + call('fdct_mmx_ffmpeg', W + 128 * i) + call('quant_h263_inter_mmx', O + 128 * i, W + 128 * i, 5)), 4, '8x8 block'),
 ('halfpel h', [INT], each(4, lambda i: call('interpolate8x8_halfpel_h_mmx', O + 8 * i, A + 8 * i + 1, 64, 0)), 4, '8x8 block'),
 ('halfpel v', [INT], each(4, lambda i: call('interpolate8x8_halfpel_v_mmx', O + 8 * i, A + 8 * i, 64, 0)), 4, '8x8 block'),
 ('halfpel hv', [INT], each(4, lambda i: call('interpolate8x8_halfpel_hv_mmx', O + 8 * i, A + 8 * i, 64, 0)), 4, '8x8 block'),
 ('6 tap low-pass h', [INT], each(4, lambda i: call('interpolate8x8_6tap_lowpass_h_mmx', O + 8 * i, A + 8 * i + 8, 64, 0)), 4, '8x8 block'),
 ('copy 8x8', [MEM], each(4, lambda i: call('transfer8x8_copy_mmx', O + 8 * i, A + 8 * i, 64)), 4, '8x8 block'),
 ('quant', [QH], each(4, lambda i: call('quant_h263_inter_mmx', O + 128 * i, C + 128 * i, 5)), 4, '8x8 block'),
 ('sad 16x16', [SAD], each(4, lambda i: call('sad16_mmx', A + 8 * i, B + 9 * i, 64, 0x7fffffff) + '    add [chk], eax\n'), 4, '16x16 block'),
 ('YUV to RGB32', [RGB], call('yv12_to_bgra_mmx', P, 256, Y, V, U, 64, 32, 64, 16, 0), 32, '16 pixels, 2 lines'),
 ('RGB32 to YUV', [RGB], call('bgra_to_yv12_mmx', P, 256, Y, V, U, 64, 32, 64, 8, 0), 128, '4 pixels, 2 lines'),
 ('YUV to YUYV', [YUYV], call('yv12_to_yuyv_mmx', P, 128, Y, V, U, 64, 32, 64, 16, 0), 64, '16 pixels, 2 lines'),
 # inner loops of software renderers; texture coordinates and light in MMX registers, a table of 32-bit colours, 32 pixels a line
 ('texture, light (1 pixel)', [], loop(32, f'''    movzx eax, byte [{A} + ebx]
    movd mm0, [{T} + eax*4]
    punpcklbw mm0, [{K}]
    pmulhw mm0, mm4
    paddw mm4, mm5
    packuswb mm0, mm0
    movd [{P} + ebx*4], mm0
    inc ebx
'''), 32, 'pixel'),
 ('texture, u v in MMX (1 pixel)', [], loop(32, f'''    movq mm1, mm2
    psrld mm1, 16
    movd eax, mm1
    punpckhdq mm1, mm1
    movd edx, mm1
    paddd mm2, mm3
    and eax, 31
    and edx, 31
    shl edx, 5
    movzx eax, byte [{A} + eax + edx]
    movd mm0, [{T} + eax*4]
    punpcklbw mm0, [{K}]
    pmullw mm0, mm4
    paddw mm4, mm5
    psrlw mm0, 8
    packuswb mm0, mm0
    movd [{P} + ebx*4], mm0
    inc ebx
'''), 32, 'pixel'),
 # the pattern of Unreal's software renderer: u and v as two 32-bit numbers in one register, the texture offset taken out with 64-bit shifts, MOVD, a byte load merged
 # into AL, the light from a table of 8-byte entries, 14 or 15 MMX operations for a pixel
 ('span: u v, texel, light, 32 bit (1 pixel)', [], loop(32, f'''    movq mm1, mm2
    movq mm0, mm4
    psllq mm1, 12
    paddd mm2, mm3
    punpckhdq mm1, mm1
    paddw mm4, mm5
    psrlq mm1, [{K} + 56]
    pand mm1, [{K} + 64]
    movd ecx, mm1
    mov al, [{A} + ecx]
    pmulhw mm0, [{T} + eax*8]
    paddw mm0, mm6
    psraw mm0, 4
    packuswb mm0, mm0
    movd [{P} + ebx*4], mm0
    inc ebx
'''), 32, 'pixel'),
 ('span, unrolled, u v steps from memory (4 pixels)', [], loop(8, each(4, lambda i: f'''    movq mm{i & 1}, [{K} + {72 + 8 * i}]
    paddd mm{i & 1}, mm2
    psllq mm{i & 1}, 12
    punpckhdq mm{i & 1}, mm{i & 1}
    psrlq mm{i & 1}, [{K} + 56]
    pand mm{i & 1}, [{K} + 64]
    movd ecx, mm{i & 1}
    movq mm6, mm4
    paddw mm4, mm5
    mov al, [{A} + ecx]
    pmulhw mm6, [{T} + eax*8]
    psraw mm6, 4
    packuswb mm6, mm6
    movd [{P} + ebx*4 + {4 * i}], mm6
''') + '    paddd mm2, mm3\n    add ebx, 4\n'), 8, '4 pixels'),
 ('span blended into a 16-bit picture (1 pixel)', [], loop(32, f'''    movzx edx, word [{O} + ebx*2]
    movq mm1, mm2
    movd mm7, edx
    paddd mm2, mm3
    psllq mm1, 12
    movq mm6, mm7
    punpckhdq mm1, mm1
    psllq mm7, 11
    psrlq mm1, [{K} + 56]
    por mm6, mm7
    psllq mm7, 11
    pand mm1, [{K} + 64]
    por mm6, mm7
    movd ecx, mm1
    movq mm0, mm4
    psllw mm6, 11
    mov al, [{A} + ecx]
    psrlw mm6, 3
    pmulhw mm0, [{T} + eax*8]
    paddw mm4, mm5
    paddw mm0, mm6
    psraw mm0, 5
    packuswb mm0, mm0
    movq mm6, mm0
    pand mm0, [{K} + 8]
    pmaddwd mm0, [{K} + 16]
    pand mm6, [{K} + 24]
    por mm0, mm6
    psrld mm0, 6
    movd edx, mm0
    mov [{O} + ebx*2], dx
    inc ebx
'''), 32, 'pixel'),
 ('bilinear filter of the renderer (1 pixel)', [], loop(16, f'''    pxor mm0, mm0
    pxor mm1, mm1
    punpcklbw mm0, [{P} + 0x400 + edx*4]
    pxor mm6, mm6
    punpcklbw mm1, [{P} + 0x404 + edx*4]
    pxor mm7, mm7
    punpcklbw mm6, [{P} + 0x480 + edx*4]
    psubsw mm1, mm0
    punpcklbw mm7, [{P} + 0x484 + edx*4]
    psubsw mm7, mm6
    pmulhw mm1, mm4
    pmulhw mm7, mm4
    movq mm3, mm2
    psrld mm3, 16
    pand mm3, [{K} + 64]
    psllw mm1, 1
    psllw mm7, 1
    paddw mm1, mm0
    packssdw mm3, mm3
    paddw mm7, mm6
    pmaddwd mm3, [{K} + 48]
    psubsw mm7, mm1
    paddd mm2, [{K} + 32]
    pmulhw mm7, mm5
    psrlw mm1, 1
    movd edx, mm3
    paddw mm7, mm1
    psllw mm7, 2
    and edx, 63
    movq [{P} + ebx*8], mm7
    inc ebx
'''), 16, 'pixel'),
 ('bilinear filter, u v in integer (1 pixel)', [], loop(32, f'''    mov eax, ebx
    and eax, 511
    movd mm0, [{P} + 0x400 + eax*4]
    movd mm1, [{P} + 0x404 + eax*4]
    punpcklbw mm0, mm7
    movd mm2, [{P} + 0x480 + eax*4]
    punpcklbw mm1, mm7
    movd mm3, [{P} + 0x484 + eax*4]
    punpcklbw mm2, mm7
    punpcklbw mm3, mm7
    psubw mm1, mm0
    psubw mm3, mm2
    pmullw mm1, mm4
    pmullw mm3, mm4
    psraw mm1, 8
    psraw mm3, 8
    paddw mm0, mm1
    paddw mm2, mm3
    psubw mm2, mm0
    pmullw mm2, mm5
    psraw mm2, 8
    paddw mm0, mm2
    packuswb mm0, mm0
    movd [{P} + ebx*4], mm0
    inc ebx
'''), 32, 'pixel'),
 ('alpha blending (2 pixels)', [], loop(32, f'''    movq mm0, [{P} + ebx*8]
    movq mm1, [{P} + 0x400 + ebx*8]
    movq mm2, mm0
    movq mm3, mm1
    punpcklbw mm0, mm7
    punpckhbw mm2, mm7
    punpcklbw mm1, mm7
    punpckhbw mm3, mm7
    psubw mm0, mm1
    psubw mm2, mm3
    pmullw mm0, mm4
    pmullw mm2, mm4
    psrlw mm0, 8
    psrlw mm2, 8
    packuswb mm0, mm2
    paddb mm0, [{P} + 0x400 + ebx*8]
    movq [{P} + 0x800 + ebx*8], mm0
    inc ebx
'''), 32, '2 pixels'),
 ('RGB32 to 565 (4 pixels)', [], loop(16, f'''    movq mm0, [{P} + ebx*8]
    movq mm3, [{P} + 8 + ebx*8]
    movq mm1, mm0
    movq mm4, mm3
    pand mm0, [{K} + 8]
    pand mm3, [{K} + 8]
    pmaddwd mm0, [{K} + 16]
    pmaddwd mm3, [{K} + 16]
    pand mm1, [{K} + 24]
    pand mm4, [{K} + 24]
    por mm0, mm1
    por mm3, mm4
    psrld mm0, 5
    psrld mm3, 5
    packssdw mm0, mm3
    movq [{P} + 0x800 + ebx*4], mm0
    add ebx, 2
'''), 16, '4 pixels'),
 ('saturated add of a sprite (8 bytes)', [], loop(32, f'''    movq mm0, [{A} + ebx*8]
    paddusb mm0, [{B} + ebx*8]
    movq [{O} + ebx*8], mm0
    inc ebx
'''), 32, '8 bytes'),
 ('sprite with key colour (8 bytes)', [], loop(32, f'''    movq mm0, [{A} + ebx*8]
    movq mm1, mm0
    pcmpeqb mm1, mm7
    movq mm2, [{B} + ebx*8]
    pand mm2, mm1
    pandn mm1, mm0
    por mm2, mm1
    movq [{O} + ebx*8], mm2
    inc ebx
'''), 32, '8 bytes'),
]


# x87 code as a control group: it uses the same queues, pipes and registers. F: 64 fp32 numbers, D: 64 fp64 numbers, M: matrix 3x4 (fp32), outputs in P
F, D, M = 0x36900, 0x36A00, 0x36C00
KERN += [
 ('x87: transform a vertex, compiler style', [], '    emms\n' + loop(8, each(3, lambda r: f'''    fld dword [{F} + ebx]
    fmul dword [{M} + {16 * r}]
    fld dword [{F} + ebx + 4]
    fmul dword [{M} + {16 * r + 4}]
    faddp st1, st0
    fld dword [{F} + ebx + 8]
    fmul dword [{M} + {16 * r + 8}]
    faddp st1, st0
    fadd dword [{M} + {16 * r + 12}]
    fstp dword [{P} + ebx + {4 * r}]
''') + '    add ebx, 12\n'), 8, 'vertex'),
 ('x87: transform a vertex, with FXCH (Quake)', [], '    emms\n' + loop(8, f'''    fld dword [{F} + ebx]
    fmul dword [{M}]
    fld dword [{F} + ebx]
    fmul dword [{M + 16}]
    fld dword [{F} + ebx]
    fmul dword [{M + 32}]
    fld dword [{F} + ebx + 4]
    fmul dword [{M + 4}]
    fld dword [{F} + ebx + 4]
    fmul dword [{M + 20}]
    fxch st1
    faddp st4, st0
    fld dword [{F} + ebx + 4]
    fmul dword [{M + 36}]
    fxch st1
    faddp st3, st0
    faddp st1, st0
    fxch st2
    fadd dword [{M + 12}]
    fxch st1
    fadd dword [{M + 28}]
    fxch st2
    fadd dword [{M + 44}]
    fxch st1
    fstp dword [{P} + ebx]
    fxch st1
    fstp dword [{P} + ebx + 4]
    fstp dword [{P} + ebx + 8]
    add ebx, 12
'''), 8, 'vertex'),
 ('x87: dot product, fp64', [], '    emms\n' + '    fldz\n' + loop(32, f'''    fld qword [{D} + ebx*8]
    fmul qword [{D} + ebx*8 + 64]
    faddp st1, st0
    inc ebx
''') + f'    fstp qword [{P}]\n', 32, 'element'),
 ('x87: y = a x + y, fp64, 4 times unrolled', [], '    emms\n' + f'    fld qword [{D}]\n' + loop(8, each(4, lambda i: f'''    fld qword [{D} + ebx + {8 * i}]
    fmul st0, st1
    fadd qword [{P} + ebx + {8 * i}]
    fstp qword [{P} + ebx + {8 * i}]
''') + '    add ebx, 32\n') + '    fstp st0\n', 32, 'element'),
 ('x87: FFT butterfly, fp32', [], '    emms\n' + loop(8, f'''    fld dword [{F} + ebx + 32]
    fmul dword [{M}]
    fld dword [{F} + ebx + 36]
    fmul dword [{M + 4}]
    fsubp st1, st0
    fld dword [{F} + ebx + 32]
    fmul dword [{M + 4}]
    fld dword [{F} + ebx + 36]
    fmul dword [{M}]
    faddp st1, st0
    fld dword [{F} + ebx]
    fld st0
    fadd st0, st3
    fxch st1
    fsubrp st3, st0
    fld dword [{F} + ebx + 4]
    fld st0
    fadd st0, st3
    fxch st1
    fsubrp st3, st0
    fstp dword [{P} + ebx + 4]
    fstp dword [{P} + ebx]
    fstp dword [{P} + ebx + 36]
    fstp dword [{P} + ebx + 32]
    add ebx, 8
'''), 8, 'butterfly'),
 ('x87: span set-up with FDIV and FISTP (Quake)', [], '    emms\n' + loop(8, f'''    fld dword [{F} + ebx*4]
    fadd dword [{M}]
    fld dword [{F} + ebx*4 + 4]
    fadd dword [{M + 4}]
    fld dword [{F} + ebx*4 + 8]
    fadd dword [{M + 16}]
    fld1
    fdiv st0, st1
    fmul st2, st0
    fmulp st3, st0
    fstp st0
    fistp dword [{P} + ebx*4]
    fistp dword [{P} + ebx*4 + 64]
    inc ebx
'''), 8, 'span'),
]


def program(src, body, n, shift=0):
    inc = '\n'.join(f'%include "{f}"' for f in src)
    return f'''bits 32
org 0x10000
section .text
_tramp: call _kernel
    ret
    align 16, nop
_start: mov esp, 0x00400000
    cld
    fninit
    call _tramp
    hlt
    align 16, nop
_kernel: push ebp
    push ebx
    push esi
    push edi
    mov edi, {C}                    ; coefficients: small numbers, three of four are 0
    mov eax, 0x2545F491
    mov ecx, 0x200
.c: imul eax, eax, 0x19660D
    add eax, 0x3C6EF35F
    mov edx, eax
    sar edx, 25
    test eax, 0x30000
    jz .c1
    xor edx, edx
.c1: mov [edi], dx
    add edi, 2
    dec ecx
    jnz .c
    mov edi, {A}                    ; pictures: any bytes, 1 KB, then repeated every 0x404 bytes (so that no two lines are the same)
    mov ecx, 0x101
.p: imul eax, eax, 0x19660D
    add eax, 0x3C6EF35F
    mov edx, eax
    shr edx, 11
    xor edx, eax
    mov [edi], edx
    add edi, 4
    dec ecx
    jnz .p
    mov esi, {A}
    mov ecx, 0x14FF
    rep movsd
    mov dword [{K}], 0
    mov dword [{K + 4}], 0
    mov dword [{K + 8}], 0x00F800F8
    mov dword [{K + 12}], 0x00F800F8
    mov dword [{K + 16}], 0x20000004
    mov dword [{K + 20}], 0x20000004
    mov dword [{K + 24}], 0x0000FC00
    mov dword [{K + 28}], 0x0000FC00
    mov dword [chk], 0
    pxor mm7, mm7
    movq mm2, [{A}]
    mov dword [{K + 32}], 0x00012000
    mov dword [{K + 36}], 0x00009000
    mov dword [{K + 40}], 0x00700050
    mov dword [{K + 44}], 0x00000060
    mov dword [{K + 48}], 0x00010001
    mov dword [{K + 52}], 0x00000001
    mov dword [{K + 56}], 10
    mov dword [{K + 60}], 0
    mov dword [{K + 64}], 0x3FF
    mov dword [{K + 68}], 0
    mov edi, {K + 72}
.k: mov dword [edi], 0x00012345
    mov dword [edi + 4], 0x00023456
    add edi, 8
    cmp edi, {K + 104}
    jne .k
    mov esi, {A}                    ; x87: numbers between 1 and 2
    mov edi, {F}
    mov ebx, {D}
    mov ecx, 64
.f: mov edx, [esi]
    and edx, 0x7FFFFF
    or edx, 0x3F800000
    mov [edi], edx
    fld dword [edi]
    fstp qword [ebx]
    add ebx, 8
    add esi, 4
    add edi, 4
    dec ecx
    jnz .f
    mov esi, {F}
    mov edi, {M}
    mov ecx, 12
    rep movsd
    movq mm3, [{K + 32}]
    movq mm4, [{K + 40}]
    movq mm5, [{K + 48}]
    pxor mm6, mm6
    xor eax, eax
    xor edx, edx
    mov dword [cnt1], {n}
{each(shift, lambda i: '    paddw mm7, mm7' + chr(10))}    align 16, nop
.lp:
{body}
    dec dword [cnt1]
    jnz near .lp
    emms
    mov ebx, [chk]                  ; checksum of what the kernels write: coefficients and work blocks, 8-bit output, Y U V, 32-bit output
    xor eax, eax
    xor edx, edx
    xor ebp, ebp
    mov esi, {C}
    mov ecx, 0xC0
    call .sum
    mov esi, {O}
    mov ecx, 0x40
    call .sum
    mov esi, {Y}
    mov ecx, 0x80
    call .sum
    mov esi, {P}
    mov ecx, 0x100
    call .sum
    rol edx, 7
    rol ebp, 14
    add eax, edx
    add ebx, ebp
    rol eax, 3
    xor eax, ebx
    jmp .end
.sum:
    rol ebx, 5
    add ebx, [esi]
    rol eax, 5
    add eax, [esi + 4]
    rol edx, 5
    add edx, [esi + 8]
    rol ebp, 5
    add ebp, [esi + 12]
    add esi, 16
    dec ecx
    jnz .sum
    ret
.end:
    pop edi
    pop esi
    pop ebx
    pop ebp
    mov ebx, eax
    ret
{inc}
section .bss
cnt1: resd 1
cnt2: resd 1
chk:  resd 1
'''


def assemble(k, n, D, v):
    name, src, body, units, what = k; b = f'{D}/{KERN.index(k)}_{n}_{v}'
    open(b + '.asm', 'w').write(program(src, body, n, v)); r = subprocess.run(['nasm', '-w-all', *{'-I' + os.path.dirname(f) + '/' for f in src}, '-f', 'bin', b + '.asm', '-o', b + '.bin'], capture_output=True, text=True)
    if r.returncode: raise SystemExit(f'{name}: ' + r.stderr[:1500])
    return b + '.bin'


def one(tb, f, name):
    o = subprocess.run(['nice', '-n', '15', tb, '--bin', f, '--load', '10000', '--entry', '10010', '--ddr-lat', '8', '--max-cycles', '3000000'], capture_output=True, text=True); o = o.stdout + o.stderr
    m = re.search(r'KERNEL CYCLES=(\d+) INSNS=(\d+) UOPS=(\d+)', o); e = re.search(r'ebx=([0-9a-f]{8})', o)
    if not m or 'STATUS=HALT' not in o: raise SystemExit(f'{name}: {tb}: ' + o[-600:])
    return tuple(map(int, m.groups())), e[1], [tuple(map(int, l.split()[1:])) for l in o.split('\n') if l.startswith('MXPROBE ')]


def main():
    a = sys.argv[1:]; jobs = 3; rx = ''; V = 3
    if '-j' in a: i = a.index('-j'); jobs = int(a[i + 1]); del a[i:i + 2]
    if '-k' in a: i = a.index('-k'); rx = a[i + 1]; del a[i:i + 2]
    if '-v' in a: i = a.index('-v'); V = int(a[i + 1]); del a[i:i + 2]
    L = [k for k in KERN if re.search(rx, k[0])]; g = {}; probes = {}
    with tempfile.TemporaryDirectory() as D, cf.ThreadPoolExecutor(jobs) as ex:
        B = {(k[0], n, v): assemble(k, n, D, v) for k in L for n in (N0, N1) for v in range(V)}
        F = {(k[0], t, n, v): ex.submit(one, t, B[k[0], n, v], k[0]) for k in L for n in (N0, N1) for v in range(V) for t in a}
        print(f'{"kernel":44s} {"MMX etc. (x86 instructions)":>10s}' + ''.join(f'  {os.path.basename(t)[:20]:>20s}' for t in a))
        for k in L:
            row = []; sums = [set() for _ in range(V)]
            for t in a:
                w = (N1 - N0) * k[3]; c = []; q = 0
                for v in range(V):
                    (c0, i0, u0), e0, p0 = F[k[0], t, N0, v].result(); (c1, i1, u1), e1, p1 = F[k[0], t, N1, v].result(); c.append((c1 - c0) / w); q = (i1 - i0) / w; sums[v].add((e0, e1)); probes.setdefault((k[0], t), (p0, p1, w))
                m = math.exp(sum(map(math.log, c)) / V); row.append((m, q, q / m, (max(c) / min(c) - 1) * 100))
            for j, r in enumerate(row): g.setdefault((k[0][:3] == 'x87', j), []).append(math.log(row[0][0] / r[0]))
            print(f'{k[0]:44s} {row[0][1]:10.1f} {k[4]:18s}' + ''.join(f'  {r[0]:8.2f} {r[2]:5.2f}' + (f' {100 * (row[0][0] / r[0] - 1):+5.1f}%' if j else ' ' * 7) for j, r in enumerate(row))
                  + ('' if all(len(x) == 1 for x in sums) else f'   !!! DIFFERENT RESULTS {sums}') + ('   range of the starting positions: ' + ', '.join(f'{r[3]:.0f} %' for r in row) if max(r[3] for r in row) >= 3 else ''), flush=True)
        for x, n in ((False, 'geometric mean, MMX'), (True, 'geometric mean, x87')):
            if (x, 0) in g: print(f'{n:74s}' + ''.join(f'  {100 * (math.exp(sum(g[x, j]) / len(g[x, j])) - 1):+20.2f}%' for j in range(len(a))))
    return probes, L, a


if __name__ == '__main__':
    main()
