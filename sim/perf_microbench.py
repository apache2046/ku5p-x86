#!/usr/bin/env python3
"""Scientific Microarchitectural Single-Factor Performance Probes (P1 Suite).

Measures exact isolated hardware latencies & throughputs in cycles/op so every
RTL change immediately exposes exact improvements OR unintended microarchitectural
regressions (ALU lat, peak IPC, INC/CF loop, L1D load-to-use, load BW, SQ fwd lat,
FADD/FMUL/FDIV/FLD lat, FLDCW burst, branch mispredict penalty, REP MOVSD BW).
"""
import json
import os
import re
import subprocess
import sys
import tempfile

TB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tb_k62")

# Each probe executes a tight 0x10000-bracketed kernel so TB reports exact KERNEL CYCLES!
# (name, asm_body, ops_per_kernel, metric_label)
# Convention: 0x10000 = jmp _kernel; 0x10010 = _start -> call 0x10000 -> ret -> hlt
PROBES = [
    ("u_alu_dep", 2000, "cyc/op", """
        ; Dependent 1-cycle ADD chain (4x unrolled * 500 = 2000 ops)
        mov ecx, 500
        xor eax, eax
    .lp:
        add eax, 1
        add eax, 3
        add eax, 5
        add eax, 7
        dec ecx
        jnz .lp
        mov ebx, eax
    """),
    ("u_alu_ilp", 3200, "ops/cyc_inv", """
        ; 4 independent ALU chains (8 ops * 400 = 3200 ops; measures peak dispatch/ALU width!)
        mov ecx, 400
        mov eax, 1
        mov ebx, 2
        mov edx, 3
        mov esi, 4
    .lp:
        add eax, 1
        add ebx, 3
        add edx, 5
        add esi, 7
        xor eax, 11
        xor ebx, 13
        xor edx, 17
        xor esi, 19
        dec ecx
        jnz .lp
        xor ebx, eax
        xor ebx, edx
        xor ebx, esi
    """),
    ("u_inc_cf_loop", 500, "cyc/iter", """
        ; Exact nb_bitfield pattern: LD->XOR->ST + INC + CMP + JNE (isolates CF split!)
        mov edi, 0x20000
        mov dword [edi], 0x12345678
        xor ecx, ecx
        mov eax, 500
    .lp:
        mov edx, ecx
        shr edx, 5
        mov ebp, 1
        shl ebp, cl
        xor [edi + edx*4], ebp
        inc ecx
        cmp ecx, eax
        jne .lp
        mov ebx, [edi]
    """),
    ("u_ld_use_l1", 1000, "cyc/ld", """
        ; Pointer-chase in L1D (4 loads * 250 = 1000 dependent L1D loads!)
        mov edi, 0x20100
        mov [edi+0],  edi
        add dword [edi+0], 4
        mov [edi+4],  edi
        add dword [edi+4], 8
        mov [edi+8],  edi
        add dword [edi+8], 12
        mov [edi+12], edi
        mov eax, edi
        mov ecx, 250
    .lp:
        mov eax, [eax]
        mov eax, [eax]
        mov eax, [eax]
        mov eax, [eax]
        dec ecx
        jnz .lp
        mov ebx, eax
    """),
    ("u_ld_bw", 2000, "cyc/ld", """
        ; Independent L1D loads (8 loads * 250 = 2000 loads -> 1.00 = 1-ld/c, 0.50 = 2-ld/c!)
        mov edi, 0x20200
        mov ecx, 250
    .lp:
        mov eax, [edi+0]
        mov ebx, [edi+4]
        mov edx, [edi+8]
        mov esi, [edi+12]
        mov eax, [edi+16]
        mov ebx, [edi+20]
        mov edx, [edi+24]
        mov esi, [edi+28]
        dec ecx
        jnz .lp
    """),
    ("u_st_ld_fwd", 500, "cyc/fwd", """
        ; Dependent Store -> Load forward round-trip (500 iters)
        mov edi, 0x20300
        mov eax, 1
        mov ecx, 500
    .lp:
        mov [edi], eax
        mov eax, [edi]
        add eax, 1
        dec ecx
        jnz .lp
        mov ebx, eax
    """),
    ("u_fadd_lat", 800, "cyc/fadd", """
        ; Dependent FADD chain (4 * 200 = 800 FADDs -> exact FADD latency!)
        fld1
        fld1
        mov ecx, 200
    .lp:
        fadd st0, st1
        fadd st0, st1
        fadd st0, st1
        fadd st0, st1
        dec ecx
        jnz .lp
        fistp dword [0x20400]
        fstp st0
        mov ebx, [0x20400]
    """),
    ("u_fmul_lat", 800, "cyc/fmul", """
        ; Dependent FMUL chain (4 * 200 = 800 FMULs -> exact FMUL latency!)
        fld1
        fld1
        mov ecx, 200
    .lp:
        fmul st0, st1
        fmul st0, st1
        fmul st0, st1
        fmul st0, st1
        dec ecx
        jnz .lp
        fistp dword [0x20404]
        fstp st0
        mov ebx, [0x20404]
    """),
    ("u_fld_fmul_fadd", 400, "cyc/horner", """
        ; Horner chain (FMUL + FADD m64, exact nb_exp / nb_sin / nb_cos kernel!)
        mov edi, 0x20440
        mov dword [edi+0], 0x00000000
        mov dword [edi+4], 0x3FE00000   ; 0.5
        mov dword [edi+8], 0x00000000
        mov dword [edi+12], 0x3FF00000  ; 1.0
        fld qword [edi]                 ; st1 = x = 0.5
        fld1                            ; st0 = acc
        mov ecx, 200
    .lp:
        fmul st0, st1
        fadd qword [edi+8]
        fmul st0, st1
        fadd qword [edi+8]
        dec ecx
        jnz .lp
        fstp qword [edi+16]
        fstp st0
        mov ebx, [edi+16]
    """),
    ("u_fdiv_lat", 100, "cyc/fdiv", """
        ; Dependent FDIV chain, always the same divisor: the latency with a hit in the reciprocal cache (a new divisor takes 4 clocks more)
        mov dword [0x20480], 0x00000000
        mov dword [0x20484], 0x3FF00001 ; ~1.00000024
        fld qword [0x20480]
        fld1
        mov ecx, 100
    .lp:
        fdiv st0, st1
        dec ecx
        jnz .lp
        fstp qword [0x20488]
        fstp st0
        mov ebx, [0x20488]
    """),
    ("u_fldcw_burst", 200, "cyc/cast", """
        ; GCC (int)double cast idiom: fnstcw + fldcw(trunc) + fistp + fldcw(restore) * 200!
        mov edi, 0x20500
        mov dword [edi+0], 0x00000000
        mov dword [edi+4], 0x40040000   ; 2.5
        sub esp, 16
        xor ebx, ebx
        mov ecx, 200
    .lp:
        fld qword [edi]
        fnstcw [esp+2]
        mov ax, [esp+2]
        or ah, 0x0C
        mov [esp], ax
        fldcw [esp]
        fistp dword [esp+4]
        fldcw [esp+2]
        add ebx, [esp+4]
        dec ecx
        jnz .lp
        add esp, 16
    """),
    ("u_br_misp_lat", 256, "cyc/iter", """
        ; LFSR-driven 50% unpredictable branch (256 iters -> isolates mispredict penalty!)
        mov esi, 0xACE1BEEF
        xor ebx, ebx
        mov ecx, 256
    .lp:
        mov eax, esi
        shr eax, 1
        test esi, 1
        jz .np
        xor eax, 0xB4000001
    .np:
        mov esi, eax
        test esi, 2
        jz .a
        add ebx, 3
        jmp .b
    .a:
        xor ebx, 7
    .b:
        dec ecx
        jnz .lp
    """),
    ("u_ret_retf", 200, "cyc/iter", """
        ; 16-bit Windows style: near calls that are left with RETF (the return stack keeps an entry too many each time), three levels up
        mov esi, 200
    .lp:
        call .f1
        dec esi
        jnz .lp
        jmp .end
        align 16, nop
    .f1:
        call .f2
        add ebx, 1
        ret
        align 16, nop
    .f2:
        push cs
        call .f3
        add ebx, 2
        push cs
        call .f3
        ret
        align 16, nop
    .f3:
        add ebx, 3
        retf
    .end:
    """),

    ("u_ret_jump", 400, "cyc/iter", """
        ; PUSH / RET as a jump, and PUSH / JMP to a function that is also called: the address is not in the return stack
        mov esi, 400
    .lp:
        call .f1
        dec esi
        jnz .lp
        jmp .end
        align 16, nop
    .f1:
        push .j1
        ret
        align 16, nop
    .j1:
        call .g
        push .j2
        jmp .g
        align 16, nop
    .j2:
        add ebx, 1
        ret
        align 16, nop
    .g:
        add ebx, 3
        ret
    .end:
    """),

    ("u_ret_wrongpath", 512, "cyc/iter", """
        ; A wrong path that returns twice and calls again must not spoil the return stack: random branch, slow to resolve, in the second level
        mov esi, 0xACE1BEEF
        mov edi, 512
        xor ebx, ebx
    .lp:
        call .f1
        call .h
        dec edi
        jnz .lp
        jmp .end
        align 16, nop
    .f1:
        call .f2
        add ebx, 1
        ret
        align 16, nop
    .f2:
        mov eax, esi
        shr eax, 1
        jnc .n
        xor eax, 0xB4000001
    .n:
        mov esi, eax
        imul eax, eax, 0x10001
        imul eax, eax, 0x0101
        test eax, 0x10000
        jz .x
        add ebx, 7
        ret
        align 16, nop
    .x:
        nop
        nop
        call .h
        ret
        align 16, nop
    .h:
        inc ebx
        ret
    .end:
    """),

    ("u_ret_deep", 960, "cyc/level", """
        ; Recursion of 48 levels
        mov esi, 20
    .lp:
        mov ecx, 48
        call .f
        dec esi
        jnz .lp
        jmp .end
        align 16, nop
    .f:
        dec ecx
        jz .b
        call .f
        inc ebx
    .b:
        ret
    .end:
    """),

    ("u_ind_ctx", 1320, "cyc/jump", """
        ; Interpreter with one dispatch jump: the same 14 operations behind two different ones. For six jumps of each run the tables of targets see two contexts with
        ; the same index and different tags in the first table (they took turns there and never got an entry in the second one)
        mov edi, 40
        xor ebx, ebx
        mov esi, .prog
    .disp:
        movzx eax, byte [esi]
        inc esi
        jmp [.tab + eax*4]
        align 32, nop
    .h0:
        add ebx, 1
        jmp .disp
        align 16, nop
    .h1:
        xor ebx, 2
        jmp .disp
        align 16, nop
    .h2:
        add ebx, 5
        jmp .disp
        align 16, nop
    .h3:
        xor ebx, 9
        jmp .disp
        align 16, nop
    .h4:
        add ebx, 17
        jmp .disp
        align 16, nop
    .h5:
        xor ebx, 33
        jmp .disp
        align 16, nop
    .h6:
        add ebx, 65
        jmp .disp
        align 16, nop
    .h7:
        xor ebx, 129
        jmp .disp
        align 16, nop
    .h8:
        dec edi
        jz .end
        mov esi, .prog
        jmp .disp
        align 16, nop
    .tab:
        dd .h0, .h1, .h2, .h3, .h4, .h5, .h6, .h7, .h8
    .prog:
        db 0, 4, 5, 7, 4, 6, 5, 3, 2, 6, 7, 1, 4, 0, 5, 2
        db 1, 4, 5, 7, 4, 6, 5, 3, 2, 6, 7, 1, 4, 0, 5, 3, 8
        align 16, nop
    .end:
    """),

    ("u_rep_movsd_48b", 200, "cyc/copy48", """
        ; Dhrystone-exact 12-dword (48B) REP MOVSD * 200 copies!
        cld
        mov edx, 200
    .lp:
        mov esi, 0x21000
        mov edi, 0x21100
        mov ecx, 12
        rep movsd
        dec edx
        jnz .lp
        mov ebx, [0x21100]
    """),
    ("u_rep_many", 1280, "cyc/copy", """
        ; 32 copies with fixed counts at 32 places (display drivers): every one can be known in advance
        cld
        mov ebp, 40
        mov esi, 0x20000
        mov edi, 0x30000
    .lp:
        mov ecx, 3
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 10
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 17
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 24
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 31
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 8
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 15
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 22
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 29
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 6
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 13
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 20
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 27
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 4
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 11
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 18
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 25
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 32
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 9
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 16
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 23
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 30
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 7
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 14
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 21
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 28
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 5
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 12
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 19
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 26
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 3
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        mov ecx, 10
        rep movsd
        and esi, 0x2FFFF
        and edi, 0x3FFFF
        dec ebp
        jnz near .lp
        mov ebx, edi
    """),
    ("u_rep_rows", 1440, "cyc/copy", """
        ; one copy, counts of the rows of a tile: 16 16 14 14 12 12 ... 2 2 0 0 (Diablo): known from the counts before
        cld
        mov ebp, 80
        mov edi, 0x30000
    .tile:
        mov edx, 17
    .row:
        mov ecx, edx
        and ecx, -2
        mov esi, 0x20000
        rep movsb
        add edi, 32
        mov eax, [edi]
        imul eax, eax, 13
        imul eax, eax, 11
        imul eax, eax, 7
        imul eax, eax, 5
        imul eax, eax, 3
        imul eax, eax, 13
        and eax, 0
        add edx, eax
        dec edx
        jns .row
        and edi, 0x3FFFF
        dec ebp
        jnz .tile
        mov ebx, edi
    """),
    ("u_mmx_copy", 2000, "cyc/copy", """
        ; chain copy, add, copy, add: the copies are done by the renaming and take no time
        movq mm7, [0x20000]
        movq mm0, [0x20008]
        mov ecx, 500
    .lp:
        movq mm1, mm0
        paddw mm1, mm7
        movq mm2, mm1
        paddw mm2, mm7
        movq mm3, mm2
        paddw mm3, mm7
        movq mm0, mm3
        paddw mm0, mm7
        dec ecx
        jnz .lp
        movd ebx, mm0
        emms
    """),
    ("u_rep_movsd_4k", 1024, "cyc/dword", """
        ; Streaming 4 KiB (1024-dword) REP MOVSD inside L1D!
        cld
        mov esi, 0x22000
        mov edi, 0x24000
        mov ecx, 1024
        rep movsd
        mov ebx, [0x24000]
    """),
]


def wrap_kernel(body):
    return f"""
        bits 32
        org 0x10000
    _tramp:
        call _kernel
        ret
        align 16, nop
    _start:
        mov esp, 0x00400000
        cld
        fninit
        call _tramp
        hlt
        align 16, nop
    _kernel:
        push ebp
        push ebx
        push esi
        push edi
        {body}
        mov eax, ebx
        pop edi
        pop esi
        pop ebx
        pop ebp
        mov ebx, eax
        ret
    """


def run_probe(name, ops, unit, body, ddr_lat=25):
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, "p.asm")
        bin_f = os.path.join(td, "p.bin")
        with open(asm_f, "w") as f:
            f.write(wrap_kernel(body))
        subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], check=True)
        r = subprocess.run(
            [TB, "--bin", bin_f, "--load", "10000", "--entry", "10010",
             "--ddr-lat", str(ddr_lat), "--max-cycles", "500000"],
            capture_output=True, text=True,
        )
        m = re.search(
            r"KERNEL CYCLES=(\d+) INSNS=(\d+) UOPS=(\d+) IPC=([\d.]+) "
            r"BR=(\d+) MISP=(\d+) \(([\d.]+)%\)", r.stdout
        )
        if not m or "STATUS=HALT" not in r.stdout:
            raise RuntimeError(f"Probe {name} failed:\n{r.stdout}")
        kcyc = int(m.group(1))
        kinsns = int(m.group(2))
        ipc = float(m.group(4))
        misp = float(m.group(7))
        return {
            "kcyc": kcyc,
            "kinsns": kinsns,
            "ipc": ipc,
            "misp": misp,
            "val": kcyc / float(ops),
            "unit": unit,
        }


def run_all(ddr_lat=25, quiet=False):
    results = {}
    if not quiet:
        print(f"=== Microarchitectural Single-Factor Probes (ddr_lat={ddr_lat}) ===")
        print(f"{'Probe':18s} {'KernCyc':>9s} {'IPC':>7s} {'Misp%':>6s} {'Metric':>18s}")
        print("-" * 64)
    for name, ops, unit, body in PROBES:
        res = run_probe(name, ops, unit, body, ddr_lat)
        results[name] = res
        if not quiet:
            print(f"{name:18s} {res['kcyc']:9,d} {res['ipc']:7.4f} {res['misp']:5.2f}% "
                  f"{res['val']:7.2f} {unit}")
    return results


if __name__ == "__main__":
    lat = int(sys.argv[1]) if len(sys.argv) > 1 else 25
    res = run_all(lat)
    if len(sys.argv) > 2:
        with open(sys.argv[2], "w") as f:
            json.dump(res, f, indent=2)
