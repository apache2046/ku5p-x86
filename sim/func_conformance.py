#!/usr/bin/env python3
"""Targeted ISA, Microarchitecture & Win32/Compiler Corner-Case Conformance Suite.

Every test is assembled with NASM and verified 100% bit-exact against Unicorn 2.1.4
(all 8 GPRs + memory checksum where applicable). Designed to catch subtle regressions
from aggressive OoO optimizations (CF flag split, renamed FPCW, FP bypass, speculative
load disambiguation, move elimination, hammock predication, prefetchers, fast REP).
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
)

TB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tb_k62")
REG_IDS = [
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
]
NAMES = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]

# Each entry: (asm_source, [ddr_latencies])
TESTS = {
    "cf_inc_dec_preserve": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov ecx, 40
        mov esi, 0x12345678
    .lp:
        ; Alternate CF=1 and CF=0 via sub/add
        mov eax, ecx
        and eax, 1
        sub eax, 1          ; CF=1 when ecx even, CF=0 when ecx odd
        mov edx, ecx
        inc edx             ; MUST preserve CF!
        dec edx             ; MUST preserve CF!
        inc edx             ; MUST preserve CF!
        ; Test CF via ADC, SBB, JB, SETC, LAHF
        mov edi, 0x100
        adc edi, edx
        xor ebx, edi
        rol ebx, 3
        mov eax, 0
        setc al
        add ebx, eax
        jb .cf_was_set
        xor ebx, 0x55AA55AA
        jmp .after_jb
    .cf_was_set:
        xor ebx, 0xAA55AA55
    .after_jb:
        ; Also verify INC/DEC ZF/SF/OF still work accurately!
        mov eax, 0x7FFFFFFF
        inc eax             ; OF=1, SF=1, ZF=0, CF unchanged!
        seto al
        movzx eax, al
        shl eax, 1
        add ebx, eax
        mov eax, 1
        dec eax             ; ZF=1, CF unchanged!
        setz al
        movzx eax, al
        add ebx, eax
        ; Verify LAHF sees preserved CF
        lahf
        movzx eax, ah
        and eax, 0xD5       ; CF, PF, AF, ZF, SF
        xor ebx, eax
        dec ecx
        jnz .lp
        mov eax, ebx
        hlt
    """, [25]),

    "cf_inc_dec_branch_misp": ("""
        bits 32
        org 0x10010
        ; LFSR-driven unpredictable branches right after INC/DEC + CF check
        mov esi, 0xACE1BEEF
        xor ebx, ebx
        mov ecx, 64
    .lp:
        ; Advance LFSR
        mov eax, esi
        shr eax, 1
        test esi, 1
        jz .no_poly
        xor eax, 0xB4000001
    .no_poly:
        mov esi, eax
        ; Set CF from bit 1 of esi (using shr by 2)
        mov edx, esi
        shr edx, 2
        ; Now do INC/DEC then unpredictable branch on bit 0
        mov edi, ecx
        inc edi             ; preserve CF!
        test esi, 1
        jz .t0
        adc ebx, edi        ; uses preserved CF!
        dec edi             ; preserve new CF!
        sbb ebx, 3
        jmp .next
    .t0:
        inc edi             ; still preserves original CF!
        adc ebx, 0x11
        rol ebx, 1
    .next:
        dec ecx
        jnz .lp
        mov eax, ebx
        hlt
    """, [25]),

    "dead_flag_kill_cl0": ("""
        bits 32
        org 0x10010
        ; Tests dead-flag elimination edge case: SHL/SHR/SAR reg, CL with CL=0 MUST preserve flags!
        xor ebx, ebx
        mov edx, 32
    .lp:
        mov eax, 0
        sub eax, 1          ; CF=1, SF=1, ZF=0
        mov ecx, edx
        and ecx, 3          ; cycles through 0,1,2,3 -> CL=0 every 4th iter!
        mov esi, 0x80000005
        shl esi, cl         ; if CL=0, CF MUST remain 1!
        adc ebx, esi
        rol ebx, 5
        mov eax, 1
        sub eax, 1          ; CF=0, ZF=1
        sar esi, cl         ; if CL=0, ZF MUST remain 1!
        setz al
        movzx eax, al
        xor ebx, eax
        dec edx
        jnz .lp
        mov eax, ebx
        hlt
    """, [25]),

    "shift_rot_cl_edges": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        ; Test CL = 0, 1, 7, 8, 15, 16, 31, 32, 33 on 32/16/8-bit shifts & rotates
        mov edi, 0x20000
        mov dword [edi+0],  0
        mov dword [edi+4],  1
        mov dword [edi+8],  7
        mov dword [edi+12], 8
        mov dword [edi+16], 15
        mov dword [edi+20], 16
        mov dword [edi+24], 31
        mov dword [edi+28], 32
        mov dword [edi+32], 33
        xor esi, esi
    .lp:
        mov ecx, [edi + esi*4]
        mov eax, 0xA5C39671
        shl eax, cl
        adc ebx, eax
        mov eax, 0xA5C39671
        shr eax, cl
        adc ebx, eax
        mov eax, 0xA5C39671
        sar eax, cl
        adc ebx, eax
        mov eax, 0xA5C39671
        rol eax, cl
        adc ebx, eax
        mov eax, 0xA5C39671
        ror eax, cl
        adc ebx, eax
        ; 16-bit and 8-bit shifts
        mov eax, 0x12348001
        shl ax, cl
        xor ebx, eax
        shr al, cl
        xor ebx, eax
        inc esi
        cmp esi, 9
        jne .lp
        mov eax, ebx
        hlt
    """, [25]),

    "setcc_cmov_flag_matrix": ("""
        bits 32
        org 0x10010
        ; Exhaustively test all 16 SETcc conditions across <, ==, >, signed/unsigned/overflow!
        xor ebx, ebx
        mov edi, 0x20100
        mov dword [edi+0],  0x00000000
        mov dword [edi+4],  0x00000001
        mov dword [edi+8],  0x7FFFFFFF
        mov dword [edi+12], 0x80000000
        mov dword [edi+16], 0xFFFFFFFF
        xor esi, esi
    .outer:
        xor ecx, ecx
    .inner:
        mov eax, [edi + esi*4]
        mov edx, [edi + ecx*4]
        cmp eax, edx
        seto  al
        movzx ebp, al
        shl ebp, 1
        setno al
        or  ebp, eax
        shl ebp, 1
        setb  al
        or  ebp, eax
        shl ebp, 1
        setae al
        or  ebp, eax
        shl ebp, 1
        sete  al
        or  ebp, eax
        shl ebp, 1
        setne al
        or  ebp, eax
        shl ebp, 1
        setbe al
        or  ebp, eax
        shl ebp, 1
        seta  al
        or  ebp, eax
        shl ebp, 1
        sets  al
        or  ebp, eax
        shl ebp, 1
        setns al
        or  ebp, eax
        shl ebp, 1
        setl  al
        or  ebp, eax
        shl ebp, 1
        setge al
        or  ebp, eax
        shl ebp, 1
        setle al
        or  ebp, eax
        shl ebp, 1
        setg  al
        or  ebp, eax
        rol ebx, 5
        xor ebx, ebp
        inc ecx
        cmp ecx, 5
        jne .inner
        inc esi
        cmp esi, 5
        jne .outer
        mov eax, ebx
        hlt
    """, [25]),

    "mul_div_8_16_32_edges": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        ; 8-bit MUL / IMUL / DIV / IDIV
        mov eax, 0xDEAD00FF
        mov cl, 0xFF
        mul cl              ; ax = 0xFE01, upper eax MUST be preserved (0xDEAD)!
        xor ebx, eax
        mov eax, 0xBEEF0080
        mov cl, 0xFE        ; -128 * -2 = +256 = 0x0100
        imul cl
        xor ebx, eax
        mov eax, 0xCAFE0123
        mov cl, 17
        div cl              ; al=quot, ah=rem, upper eax preserved!
        xor ebx, eax
        mov eax, 0xFACEFF83 ; -125 in ax
        mov cl, 10
        idiv cl
        xor ebx, eax
        ; 16-bit MUL / IMUL / DIV / IDIV (must preserve upper 16 bits of EAX and EDX!)
        mov eax, 0x11118001
        mov edx, 0x22229999
        mov cx, 0x0003
        mul cx
        xor ebx, eax
        xor ebx, edx
        mov eax, 0x3333FFFE
        mov edx, 0x44440000
        mov cx, 0x0005
        imul cx
        xor ebx, eax
        xor ebx, edx
        mov eax, 0x55551234
        imul ax, cx, -7     ; 6B 16-bit imul must preserve upper 16 bits!
        xor ebx, eax
        ; MUL EAX (source == dest EAX!)
        mov eax, 0x00012345
        mul eax
        xor ebx, eax
        xor ebx, edx
        ; 32-bit IDIV negative dividend & divisor
        mov eax, -1000003
        cdq
        mov ecx, -97
        idiv ecx
        xor ebx, eax
        xor ebx, edx
        mov eax, ebx
        hlt
    """, [25]),

    "partial_reg_chains": ("""
        bits 32
        org 0x10010
        mov eax, 0x11223344
        mov ebx, 0x55667788
        mov ecx, 0x99AABBCC
        mov edx, 0xDDEEFF00
        mov esi, 16
    .lp:
        add al, bl
        adc ah, bh
        xor ax, cx
        xchg ah, al
        add ch, dl
        sub cl, dh
        movzx edi, al
        add edx, edi
        movsx edi, ah
        xor ebx, edi
        rol eax, 3
        dec esi
        jnz .lp
        mov edi, eax
        xor edi, ebx
        xor edi, ecx
        xor edi, edx
        hlt
    """, [25]),

    "fsqrt_then_divide_by_root": ("""
        bits 32
        org 0x10010
        ; a / sqrt(x), sqrt(x) / sqrt(x), 1 / x right behind sqrt(x), for all precision and rounding modes: the divisor is the
        ; ROUNDED root (its reciprocal must not be taken from the square-root iteration). 80-bit results are hashed.
        mov edi, 0x20200
        mov ebx, 0x811C9DC5
        mov esi, 0x2545F491
        xor ecx, ecx                    ; ecx = PC (bits 1:0) | RC (bits 3:2)
    .mode:
        mov eax, ecx
        and eax, 3
        cmp eax, 1
        je .next_mode                   ; reserved precision
        mov edx, ecx
        shl edx, 8
        or edx, 0x007F
        mov [edi], dx
        fldcw [edi]
        mov ebp, 48
    .val:
        imul esi, esi, 0x41C64E6D       ; random double x in [1/16, 16), every 4th with an all-ones mantissa
        add esi, 0x3039
        mov eax, esi
        rol eax, 13
        mov [edi+8], eax
        mov eax, esi
        rol eax, 27
        and eax, 0x007FFFFF
        or  eax, 0x3FB00000
        mov [edi+12], eax
        test ebp, 3
        jnz .plain
        mov dword [edi+8], 0xFFFFFFFF
        or  dword [edi+12], 0x000FFFFF
    .plain:
        fld qword [edi+8]
        fsqrt
        fld1
        fdiv st0, st1                   ; 1 / root
        fstp tword [edi+16]
        fld qword [edi+8]
        fdiv st0, st1                   ; x / root
        fstp tword [edi+32]
        fdivr qword [edi+8]             ; x / root again (cached divisor)
        fstp tword [edi+48]
        fld1
        fdiv qword [edi+8]              ; 1 / x: for all-ones mantissas x and its root share the mantissa
        fstp tword [edi+64]
        mov edx, 16
    .hash:
        mov eax, [edi+edx]
        xor ebx, eax
        imul ebx, ebx, 0x01000193
        mov eax, [edi+edx+4]
        xor ebx, eax
        imul ebx, ebx, 0x01000193
        movzx eax, word [edi+edx+8]
        xor ebx, eax
        imul ebx, ebx, 0x01000193
        add edx, 16
        cmp edx, 80
        jb .hash
        dec ebp
        jnz .val
    .next_mode:
        inc ecx
        cmp ecx, 16
        jb .mode
        fninit
        mov eax, ebx
        hlt
    """, [25]),

    "fldcw_ooo_stress": ("""
        bits 32
        org 0x10010
        ; Tight back-to-back FNSTCW/FLDCW/FISTP/FLDCW across ALL 4 rounding modes!
        ; Tests values: +2.5, -2.5, +3.5, -3.5, +2.1, -2.1, +2.9, -2.9
        mov edi, 0x20200
        mov dword [edi+0],  0x00000000
        mov dword [edi+4],  0x40040000  ; +2.5
        mov dword [edi+8],  0x00000000
        mov dword [edi+12], 0xC0040000  ; -2.5
        mov dword [edi+16], 0x00000000
        mov dword [edi+20], 0x400C0000  ; +3.5
        mov dword [edi+24], 0x00000000
        mov dword [edi+28], 0xC00C0000  ; -3.5
        mov dword [edi+32], 0xCCCCCCCD
        mov dword [edi+36], 0x4000CCCC  ; +2.1
        mov dword [edi+40], 0xCCCCCCCD
        mov dword [edi+44], 0xC000CCCC  ; -2.1
        mov dword [edi+48], 0x33333333
        mov dword [edi+52], 0x40073333  ; +2.9
        mov dword [edi+56], 0x33333333
        mov dword [edi+60], 0xC0073333  ; -2.9

        sub esp, 32
        xor ebx, ebx
        xor ecx, ecx        ; mode = 0, 1, 2, 3
    .mode_lp:
        fnstcw [esp]
        mov ax, [esp]
        and ax, 0xF3FF
        mov dx, cx
        shl dx, 10
        or ax, dx
        mov [esp+4], ax
        xor esi, esi
    .val_lp:
        fld qword [edi + esi*8]
        fldcw [esp+4]       ; switch to mode cx
        fistp dword [esp+8]
        fldcw [esp]         ; immediately restore default RN!
        mov eax, [esp+8]
        rol ebx, 5
        xor ebx, eax
        ; Also verify FADD under mode cx vs default RN
        fld qword [edi + esi*8]
        fld1
        fldcw [esp+4]
        faddp st1, st0
        fistp word [esp+12]
        fldcw [esp]
        movsx eax, word [esp+12]
        xor ebx, eax
        inc esi
        cmp esi, 8
        jne .val_lp
        inc ecx
        cmp ecx, 4
        jne .mode_lp
        add esp, 32
        mov eax, ebx
        hlt
    """, [25]),

    "fldcw_branch_rollback": ("""
        bits 32
        org 0x10010
        ; Speculatively execute FLDCW(RZ=trunc) on mispredicted paths, verify FPCW restores!
        mov edi, 0x20300
        mov dword [edi+0], 0x9999999A
        mov dword [edi+4], 0x40079999   ; +2.95 -> RN=3, RZ=2!
        sub esp, 16
        fnstcw [esp]                    ; default RN (0x037F)
        mov ax, [esp]
        or ah, 0x0C                     ; RZ (trunc)
        mov [esp+4], ax

        mov esi, 0x13579BDF
        xor ebx, ebx
        mov ecx, 64
    .lp:
        ; LFSR unpredictable branch
        mov eax, esi
        shr eax, 1
        test esi, 1
        jz .np
        xor eax, 0xB4000001
    .np:
        mov esi, eax
        fld qword [edi]
        test esi, 1
        jz .use_rn
        fldcw [esp+4]                   ; RZ -> 2
        fistp dword [esp+8]
        fldcw [esp]                     ; restore RN
        jmp .done_iter
    .use_rn:
        ; MUST still be RN -> 3! (catches speculative FPCW leak!)
        fistp dword [esp+8]
    .done_iter:
        mov eax, [esp+8]
        rol ebx, 3
        xor ebx, eax
        dec ecx
        jnz .lp
        add esp, 16
        mov eax, ebx
        hlt
    """, [25]),

    "x87_stack_wrap_fxch": ("""
        bits 32
        org 0x10010
        sub esp, 32
        ; Push 8 values, wrap stack, heavy FXCH + binary ops + branch rollback
        mov dword [esp], 1
        fild dword [esp]
        mov dword [esp], 2
        fild dword [esp]
        mov dword [esp], 3
        fild dword [esp]
        mov dword [esp], 5
        fild dword [esp]
        mov dword [esp], 7
        fild dword [esp]
        mov dword [esp], 11
        fild dword [esp]
        mov dword [esp], 13
        fild dword [esp]
        mov dword [esp], 17
        fild dword [esp]    ; st0=17..st7=1 (full 8-entry stack!)

        fxch st7            ; st0=1, st7=17
        fxch st3            ; st0=7, st3=1
        fadd st0, st7       ; st0=24
        fxch st5            ; st0=3, st5=24
        fmul st0, st2       ; st0=3*11=33
        fxch st1            ; st0=13, st1=33
        fsubr st0, st4      ; st0=5-13=-8
        fxch st6            ; st0=2, st6=-8
        faddp st1, st0      ; pop -> 7 regs
        fmulp st1, st0      ; pop -> 6 regs
        fsubp st1, st0      ; pop -> 5 regs
        faddp st1, st0      ; pop -> 4 regs
        faddp st1, st0      ; pop -> 3 regs
        faddp st1, st0      ; pop -> 2 regs
        faddp st1, st0      ; pop -> 1 reg
        fstp qword [esp+8]
        mov eax, [esp+8]
        mov ebx, [esp+12]
        add esp, 32
        hlt
    """, [25]),

    "x87_nan_inf_subnorm": ("""
        bits 32
        org 0x10010
        mov edi, 0x20400
        ; +QNaN (low payload), -QNaN (same payload), +QNaN (bigger payload), subnorm f64, f32, int64
        mov dword [edi+0],  0x00000001
        mov dword [edi+4],  0x7FF80000  ; +QNaN payload=1
        mov dword [edi+8],  0x00000001
        mov dword [edi+12], 0xFFF80000  ; -QNaN payload=1
        mov dword [edi+16], 0x00000005
        mov dword [edi+20], 0x7FF80000  ; +QNaN payload=5
        mov dword [edi+24], 0x00000003
        mov dword [edi+28], 0x00000000  ; f64 subnormal
        mov dword [edi+32], 0x00000007  ; f32 subnormal
        mov dword [edi+36], 0xFEDCBA98
        mov dword [edi+40], 0xFFFFFFFF  ; int64 negative

        sub esp, 32
        ; Equal payload two-NaN tie -> ST(0) must win!
        fld qword [edi+8]               ; st1 = -QNaN(1)
        fld qword [edi+0]               ; st0 = +QNaN(1)
        fsub st1, st0                   ; st1 = st1 - st0 -> tie must pick st0 (+QNaN)!
        fstp st0
        fstp qword [esp]
        mov eax, [esp]
        mov ebx, [esp+4]

        ; Unequal payload -> larger payload wins
        fld qword [edi+16]              ; +QNaN(5)
        fld qword [edi+8]               ; -QNaN(1)
        faddp st1, st0
        fstp qword [esp]
        xor eax, [esp]
        xor ebx, [esp+4]

        ; Subnormal f64 + f32 + FILD m64int + FISTP m16int
        fld qword [edi+24]
        fld dword [edi+32]
        faddp st1, st0
        fstp qword [esp]
        mov ecx, [esp]
        mov edx, [esp+4]

        fild qword [edi+36]
        fld1
        faddp st1, st0
        fistp qword [esp+8]
        xor ecx, [esp+8]
        xor edx, [esp+12]

        mov dword [esp+16], -12345
        fild dword [esp+16]
        fistp word [esp+20]
        movsx esi, word [esp+20]
        add esp, 32
        hlt
    """, [25]),

    "x87_fdiv_fsqrt_ulp": ("""
        bits 32
        org 0x10010
        ; Stress 69-bit Goldschmidt FDIV & FSQRT rounding boundaries (same class as nb_lu bug!)
        sub esp, 32
        xor ebx, ebx
        xor esi, esi
        mov ecx, 1
    .lp:
        mov [esp], ecx
        mov eax, ecx
        imul eax, 37
        add eax, 13
        mov [esp+4], eax
        fild dword [esp+4]
        fild dword [esp]
        fdivp st1, st0          ; (37*c+13) / c
        fsqrt
        fld1
        fdivrp st1, st0         ; 1 / sqrt(...)
        fstp qword [esp+8]
        xor ebx, [esp+8]
        xor esi, [esp+12]
        rol ebx, 1
        rol esi, 3
        inc ecx
        cmp ecx, 65
        jne .lp
        mov eax, ebx
        mov edx, esi
        add esp, 32
        hlt
    """, [25]),

    "x87_fcom_fnstsw_sahf": ("""
        bits 32
        org 0x10010
        mov edi, 0x20500
        mov dword [edi+0],  0x00000000
        mov dword [edi+4],  0x3FF00000  ; 1.0
        mov dword [edi+8],  0x00000000
        mov dword [edi+12], 0x40000000  ; 2.0
        mov dword [edi+16], 0x00000001
        mov dword [edi+20], 0x7FF80000  ; QNaN
        xor ebx, ebx
        ; Case 1: 1.0 vs 2.0 (<)
        fld qword [edi+8]
        fld qword [edi+0]
        fcompp
        fnstsw ax
        sahf
        setb cl
        setz ch
        setp dl
        movzx eax, cx
        shl eax, 8
        or al, dl
        xor ebx, eax
        ; Case 2: 2.0 vs 2.0 (==)
        fld qword [edi+8]
        fld qword [edi+8]
        fcompp
        fnstsw ax
        sahf
        rol ebx, 4
        setz al
        setb ah
        movzx eax, ax
        xor ebx, eax
        ; Case 3: 2.0 vs 1.0 (>)
        fld qword [edi+0]
        fld qword [edi+8]
        fcompp
        fnstsw ax
        sahf
        rol ebx, 4
        seta al
        movzx eax, al
        xor ebx, eax
        ; Case 4: 1.0 vs QNaN (Unordered: ZF=PF=CF=1)
        fld qword [edi+16]
        fld qword [edi+0]
        fcompp
        fnstsw ax
        sahf
        rol ebx, 4
        setp al
        setz ah
        adc ebx, 0
        movzx eax, ax
        xor ebx, eax
        mov eax, ebx
        hlt
    """, [25]),

    "mem_alias_disambig": ("""
        bits 32
        org 0x10010
        ; CRITICAL memory-disambiguation / speculative load-bypass torture test!
        ; Older store address is delayed by a 32-bit DIV chain; younger load is ready immediately!
        mov edi, 0x20600
        mov dword [edi+0], 0x11111111
        mov dword [edi+4], 0x22222222
        mov dword [edi+8], 0x33333333
        mov dword [edi+12], 0x44444444
        xor ebx, ebx
        mov ecx, 1
    .lp:
        ; Compute store offset = ((ecx * 17) / 17) & 3 * 4 -> slow DIV chain!
        mov eax, ecx
        imul eax, 17
        xor edx, edx
        mov esi, 17
        div esi             ; eax = ecx (slow!)
        and eax, 3
        shl eax, 2          ; store offset: 0, 4, 8, 12
        mov ebp, ecx
        imul ebp, 0x01010101
        ; Delayed-address store
        mov [edi + eax], ebp
        ; Immediately-ready younger loads (one aliases [edi+eax], others don't!)
        mov edx, ecx
        and edx, 3
        shl edx, 2
        mov esi, [edi + edx]            ; TRUE ALIAS with delayed store!
        xor ebx, esi
        add edx, 4
        and edx, 12
        mov esi, [edi + edx]            ; NON-ALIAS!
        rol ebx, 3
        xor ebx, esi
        inc ecx
        cmp ecx, 40
        jne .lp
        mov eax, ebx
        hlt
    """, [1, 25]),

    "mem_sq_partial_unaligned": ("""
        bits 32
        org 0x10010
        ; Unaligned overlapping stores & loads across 4B, 8B, and 32B cache line boundaries!
        mov edi, 0x207E0                ; 0x207FC..0x20804 crosses 32B cache line!
        xor ebx, ebx
        mov ecx, 16
    .lp:
        mov eax, ecx
        imul eax, 0x1234567
        mov [edi+28], eax               ; 0x207FC..0x207FF
        mov [edi+32], eax               ; 0x20800..0x20803
        mov [edi+29], al                ; partial byte overwrite
        mov [edi+30], ax                ; unaligned word crossing 32B!
        mov [edi+31], eax               ; unaligned dword crossing 32B!
        mov edx, [edi+29]               ; unaligned dword load crossing 32B & 4 SQ entries!
        xor ebx, edx
        movzx esi, word [edi+31]        ; unaligned word crossing 32B!
        rol ebx, 5
        xor ebx, esi
        ; Also unaligned qword FP load across 32B line with SQ forwarding!
        mov dword [edi+26], 0x55555555
        mov dword [edi+30], 0x3FF55555
        fld qword [edi+26]              ; unaligned 8-byte FP load crossing 32B!
        fstp qword [edi+40]
        xor ebx, [edi+40]
        xor ebx, [edi+44]
        dec ecx
        jnz .lp
        mov eax, ebx
        hlt
    """, [1, 25]),

    "rep_movs_stos_all": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        ; Test ECX = 0, 1, 2, 3, 12, 17, 33 with DF=0 and DF=1, byte/word/dword
        mov ebp, 0x20900
        mov dword [ebp+0],  0
        mov dword [ebp+4],  1
        mov dword [ebp+8],  2
        mov dword [ebp+12], 3
        mov dword [ebp+16], 12
        mov dword [ebp+20], 17
        mov dword [ebp+24], 33
        xor edx, edx
    .lp:
        cld
        mov edi, 0x21000
        mov eax, 0xA1B2C3D4
        add eax, edx
        mov ecx, [ebp + edx*4]
        rep stosd
        mov esi, 0x21000
        mov edi, 0x21400
        mov ecx, [ebp + edx*4]
        rep movsd
        xor ebx, esi
        xor ebx, edi
        xor ebx, ecx
        ; Byte copy backward (DF=1)
        std
        mov edi, 0x21880
        mov eax, 0x5A
        add eax, edx
        mov ecx, [ebp + edx*4]
        rep stosb
        mov esi, 0x21880
        mov edi, 0x21980
        mov ecx, [ebp + edx*4]
        rep movsb
        cld
        xor ebx, esi
        xor ebx, edi
        ; Hash copied buffers
        xor ebx, [0x21400]
        xor ebx, [0x2142C]
        xor ebx, [0x21970]
        rol ebx, 3
        inc edx
        cmp edx, 7
        jne .lp
        mov eax, ebx
        hlt
    """, [1, 25]),

    "smc_cross_line_and_multi": ("""
        bits 32
        org 0x10010
        ; Self-modifying code: patch an immediate across 32B boundary + after multi-uop FSTP m64!
        sub esp, 16
        fld1
        fstp qword [esp]
        xor ebx, ebx
        mov ecx, 1
    .lp:
        ; Patch immediate in .patched_mov below (addr = .imm_loc)
        mov eax, ecx
        imul eax, 0x01020304
        mov [.imm_loc], eax
        ; Also do a multi-uop FSTP m64 right before jumping to patched code
        fld qword [esp]
        fstp qword [esp]
        call .patched_fn
        xor ebx, eax
        rol ebx, 3
        inc ecx
        cmp ecx, 9
        jne .lp
        add esp, 16
        mov eax, ebx
        hlt
        align 32, nop
        times 29 nop            ; push instruction right across 32-byte L1I line boundary!
    .patched_fn:
        db 0xB8                 ; mov eax, imm32 (imm spans 32B boundary!)
    .imm_loc:
        dd 0x00000000
        ret
    """, [1, 25]),

    "win32_call_frame_stress": ("""
        bits 32
        org 0x10010
        ; Deep recursive stdcall (RET imm16) + LEAVE + indirect call/jump table (RAS & ITTAGE!)
        mov edi, 0x20A00
        mov dword [edi+0],  .c0
        mov dword [edi+4],  .c1
        mov dword [edi+8],  .c2
        mov dword [edi+12], .c3
        xor ebx, ebx
        mov ecx, 20
    .lp:
        push ecx
        push 7
        call .rec_stdcall       ; cleans 8 bytes via ret 8!
        xor ebx, eax
        mov eax, ecx
        and eax, 3
        call [edi + eax*4]      ; indirect call through vtable!
        xor ebx, eax
        rol ebx, 2
        dec ecx
        jnz .lp
        mov eax, ebx
        hlt

    .rec_stdcall:
        push ebp
        mov ebp, esp
        mov eax, [ebp+8]        ; depth
        mov edx, [ebp+12]       ; seed
        test eax, eax
        jz .rec_base
        dec eax
        add edx, eax
        push edx
        push eax
        call .rec_stdcall
        add eax, [ebp+12]
        leave
        ret 8
    .rec_base:
        mov eax, edx
        leave
        ret 8

    .c0: mov eax, 0x11110001
         ret
    .c1: mov eax, 0x22220003
         ret
    .c2: mov eax, 0x33330007
         ret
    .c3: mov eax, 0x4444000F
         ret
    """, [25]),

    "move_zero_idiom_stress": ("""
        bits 32
        org 0x10010
        ; Guards 0-cycle Move Elimination & Zero-Idiom (XOR r,r / SUB r,r) including partial regs & rollback!
        mov eax, 0x12345678
        mov ebx, 0x9ABCDEF0
        xor al, al              ; MUST NOT zero upper 24 bits of EAX!
        sub bl, bl              ; MUST NOT zero upper 24 bits of EBX!
        mov ecx, eax            ; move chain
        mov edx, ecx
        mov esi, edx
        mov edi, esi
        xor eax, eax            ; true 32-bit zero idiom (must set ZF=1, CF=0!)
        setz al
        adc eax, 0x100          ; must be 0x101
        ; Now test rollback after move elimination
        mov ebp, 32
    .lp:
        mov ecx, edi
        xor ecx, ebp
        test ebp, 1
        jz .even
        mov edx, ecx
        add edx, eax
        mov edi, edx
        jmp .nx
    .even:
        mov edx, ebx
        sub edx, ecx
        mov edi, edx
    .nx:
        dec ebp
        jnz .lp
        hlt
    """, [25]),

    "hammock_branch_edge": ("""
        bits 32
        org 0x10010
        ; Guards dynamic hammock predication: short 1-3 insn conditional skips w/ flags, mem, partial regs!
        mov edi, 0x20B00
        mov esi, 0x5A3C1E79
        xor ebx, ebx
        mov ecx, 64
    .lp:
        mov eax, esi
        shr eax, 1
        test esi, 1
        jz .np
        xor eax, 0xB4000001
    .np:
        mov esi, eax
        mov [edi], ecx
        ; 1-insn hammock (reg-reg)
        mov eax, ebx
        test esi, 1
        jz .s1
        add eax, ecx
    .s1:
        ; 1-insn hammock (memory load + partial reg)
        test esi, 2
        jnz .s2
        mov al, byte [edi]
    .s2:
        ; 2-insn hammock (flag-modifying + dependent)
        test esi, 4
        jz .s3
        xor eax, esi
        inc eax
    .s3:
        mov ebx, eax
        rol ebx, 1
        dec ecx
        jnz .lp
        mov eax, ebx
        hlt
    """, [25]),

    "l1d_l2_evict_dirty": ("""
        bits 32
        org 0x10010
        ; Thrash L1D 2-way (32 KiB stride) & L2 4-way (256 KiB stride) with dirty writes & readbacks!
        ; Uses addresses 0x100000, 0x140000, 0x180000, 0x1C0000, 0x200000 (5 ways same L2 set!)
        xor ebx, ebx
        mov ecx, 0
    .wr:
        mov edx, ecx
        shl edx, 18             ; 256 KiB stride!
        add edx, 0x100000
        mov eax, ecx
        imul eax, 0x11111111
        add eax, 0xCAFE0001
        mov [edx], eax
        mov [edx+4], eax
        mov [edx+0x8000], eax   ; also alias L1D set (32 KiB stride)
        inc ecx
        cmp ecx, 6
        jne .wr

        ; Read back all 6 ways (forces L2 evictions + dirty writebacks to DDR + refills!)
        xor ecx, ecx
    .rd:
        mov edx, ecx
        shl edx, 18
        add edx, 0x100000
        xor ebx, [edx]
        add ebx, [edx+4]
        xor ebx, [edx+0x8000]
        rol ebx, 3
        inc ecx
        cmp ecx, 6
        jne .rd
        mov eax, ebx
        hlt
    """, [1, 25]),

    "win32_cmovcc_all16": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20800
        mov dword [edi+0],  0x00000000
        mov dword [edi+4],  0x00000001
        mov dword [edi+8],  0x7FFFFFFF
        mov dword [edi+12], 0x80000000
        mov dword [edi+16], 0xFFFFFFFF
        mov dword [edi+20], 0xCAFEBABE
        xor esi, esi
    .outer:
        xor ecx, ecx
    .inner:
        mov eax, [edi + esi*4]
        mov edx, [edi + ecx*4]
        cmp eax, edx
        mov ebp, 0x11110000
        cmovo  ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0x22220000
        cmovno ebp, edx
        xor ebx, ebp
        mov ebp, 0x33330000
        cmovb  ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0x44440000
        cmovae ebp, eax
        xor ebx, ebp
        mov ebp, 0x55550000
        cmove  ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0x66660000
        cmovne ebp, edx
        xor ebx, ebp
        mov ebp, 0x77770000
        cmovbe ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0x88880000
        cmova  ebp, eax
        xor ebx, ebp
        mov ebp, 0x99990000
        cmovs  ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0xAAAA0000
        cmovns ebp, edx
        xor ebx, ebp
        mov ebp, 0xBBBB0000
        cmovl  ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0xCCCC0000
        cmovge ebp, eax
        xor ebx, ebp
        mov ebp, 0xDDDD0000
        cmovle ebp, [edi+20]
        xor ebx, ebp
        mov ebp, 0xEEEE0000
        cmovg  ebp, edx
        xor ebx, ebp
        ; 16-bit CMOV must preserve upper 16 bits!
        mov ebp, 0xDEAD1234
        cmovl bp, ax
        xor ebx, ebp
        rol ebx, 3
        inc ecx
        cmp ecx, 5
        jne .inner
        inc esi
        cmp esi, 5
        jne .outer
        mov eax, ebx
        hlt
    """, [25]),

    "win32_bsf_bsr_bswap": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20900
        mov dword [edi+0],  0x00000000
        mov dword [edi+4],  0x00000001
        mov dword [edi+8],  0x80000000
        mov dword [edi+12], 0x00108020
        mov dword [edi+16], 0x12345678
        mov dword [edi+20], 0x00008000
        xor ecx, ecx
    .lp:
        mov esi, [edi + ecx*4]
        mov eax, 0xFACE1234
        bsf eax, esi
        setz dl
        movzx edx, dl
        xor ebx, eax
        rol ebx, 5
        xor ebx, edx
        mov eax, 0xBEEF5678
        bsr eax, [edi + ecx*4]
        setz dl
        movzx edx, dl
        xor ebx, eax
        rol ebx, 3
        xor ebx, edx
        ; 16-bit BSF/BSR preserves upper 16 bits!
        mov eax, 0xDEAD0099
        bsf ax, si
        xor ebx, eax
        mov eax, 0xCAFE0088
        bsr ax, si
        xor ebx, eax
        ; BSWAP across registers
        mov eax, esi
        bswap eax
        mov edx, ebx
        bswap edx
        xor ebx, eax
        add ebx, edx
        inc ecx
        cmp ecx, 6
        jne .lp
        mov eax, ebx
        hlt
    """, [25]),

    "win32_bt_bts_btr_btc": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20A00
        mov dword [edi+0], 0x00000000
        mov dword [edi+4], 0xA55A1234
        mov dword [edi+8], 0xF0F00F0F
        mov dword [edi+12], 0x11223344
        ; Reg BT/BTS/BTR/BTC + verify SPAZO preserved while CF changes!
        mov esi, 0x80010002
        mov ecx, 0
    .lp:
        xor eax, eax        ; ZF=1
        bt esi, ecx
        setc al
        setz dl
        shl edx, 8
        or eax, edx
        xor ebx, eax
        bts esi, ecx
        adc ebx, esi
        btc esi, ecx
        adc ebx, esi
        btr esi, ecx
        adc ebx, esi
        rol ebx, 1
        inc ecx
        cmp ecx, 32
        jne .lp
        ; Imm8 reg & mem forms
        bts esi, 17
        adc ebx, esi
        btc dword [edi+4], 12
        adc ebx, [edi+4]
        btr dword [edi+8], 31
        adc ebx, [edi+8]
        bt  dword [edi+8], 0
        adc ebx, 0x55
        ; Signed positive & negative memory bit offsets!
        mov eax, 35         ; +1 dword, bit 3 -> [edi+4] bit 3
        bts [edi], eax
        adc ebx, [edi+4]
        mov eax, -5         ; -1 dword, bit 27 -> [edi+4] bit 27 from base edi+8
        btc [edi+8], eax
        adc ebx, [edi+4]
        mov eax, 65         ; +2 dwords, bit 1 -> [edi+8] bit 1
        btr [edi], eax
        adc ebx, [edi+8]
        ; 16-bit reg & mem
        mov edx, 0xDEAD0000
        bts dx, 15
        adc ebx, edx
        btc dx, 0
        adc ebx, edx
        mov eax, ebx
        hlt
    """, [25]),

    "win32_shld_shrd_imm": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20B00
        mov dword [edi], 0x12345678
        mov esi, 0x9ABCDEF0
        ; 32-bit SHLD/SHRD imm8 = 0, 1, 7, 16, 31
        mov eax, 0x12345678
        shld eax, esi, 0
        xor ebx, eax
        shld eax, esi, 1
        adc ebx, eax
        shld eax, esi, 7
        adc ebx, eax
        shld eax, esi, 16
        adc ebx, eax
        shld eax, esi, 31
        adc ebx, eax
        mov eax, 0x87654321
        shrd eax, esi, 0
        xor ebx, eax
        shrd eax, esi, 1
        adc ebx, eax
        shrd eax, esi, 7
        adc ebx, eax
        shrd eax, esi, 16
        adc ebx, eax
        shrd eax, esi, 31
        adc ebx, eax
        ; Memory operand SHLD/SHRD
        shld dword [edi], esi, 5
        adc ebx, [edi]
        shrd dword [edi], esi, 13
        adc ebx, [edi]
        ; 16-bit SHLD/SHRD (must preserve upper 16 bits!)
        mov eax, 0xBEEF1234
        mov edx, 0xCAFE9ABC
        shld ax, dx, 4
        adc ebx, eax
        shrd ax, dx, 12
        adc ebx, eax
        mov eax, ebx
        hlt
    """, [25]),

    "win32_xadd_cmpxchg": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20C00
        mov dword [edi+0], 0x11223344
        mov dword [edi+4], 0x55667788
        ; XADD reg-reg (normal & self), 32/16/8-bit
        mov eax, 0x00001000
        mov edx, 0x00000234
        xadd eax, edx
        adc ebx, eax
        xor ebx, edx
        xadd eax, eax
        adc ebx, eax
        xadd [edi+0], edx
        adc ebx, [edi+0]
        xor ebx, edx
        mov ecx, 0xDEAD0010
        mov esi, 0xCAFE0025
        xadd cx, si
        xor ebx, ecx
        xor ebx, esi
        mov ecx, 0x12345678
        xadd ch, cl
        xor ebx, ecx
        ; CMPXCHG reg-reg (equal & not-equal, 32/16/8-bit, dst==EAX, src==EAX)
        mov eax, 0x100
        mov ecx, 0x100
        mov edx, 0x999
        cmpxchg ecx, edx    ; ZF=1, ecx=0x999, eax=0x100
        setz bl
        xor ebx, ecx
        xor ebx, eax
        mov eax, 0x200
        cmpxchg ecx, edx    ; ZF=0, eax=0x999, ecx=0x999
        setz dl
        xor ebx, eax
        xor ebx, edx
        ; CMPXCHG memory (miss then hit, 32-bit, 16-bit, 8-bit)
        mov eax, 0x00000000
        mov edx, 0xAABBCCDD
        cmpxchg [edi+4], edx ; miss -> eax = 0x55667788
        xor ebx, eax
        cmpxchg [edi+4], edx ; hit  -> [edi+4] = 0xAABBCCDD
        setz cl
        xor ebx, [edi+4]
        xor ebx, ecx
        mov eax, 0xFACECCDD
        mov edx, 0x0000BEEF
        cmpxchg word [edi+4], dx ; 16-bit hit -> preserves upper 16 bits of eax!
        xor ebx, eax
        xor ebx, [edi+4]
        mov eax, 0x12345600
        mov dl, 0x77
        cmpxchg byte [edi+4], dl ; 8-bit miss -> AL = 0xEF, upper 24b of eax preserved!
        xor ebx, eax
        cmpxchg byte [edi+4], dl ; 8-bit hit  -> byte = 0x77
        xor ebx, [edi+4]
        mov eax, ebx
        hlt
    """, [25]),

    "rep_movsd_smc_selfcopy": ("""
        bits 32
        org 0x10010
        ; Guards 4x-unrolled REP MOVSD/STOSD when SMC triggers mid-REP (must restart at REP PC, not next_pc!)
        cld
        ; 1. First execute target stub so it is hot in L1I + uop_cache!
        call .target_code
        mov ebx, eax
        ; 2. Now copy 16 dwords (64 bytes, crosses 2 L1I lines!) over .target_code using REP MOVSD!
        ;    Mid-REP SMC MUST flush/drain and resume REP MOVSD until ECX == 0!
        mov esi, .new_code
        mov edi, .target_code
        mov ecx, 16
        rep movsd
        ; Verify ECX == 0 and EDI advanced by 64!
        xor ebx, ecx
        xor ebx, edi
        ; 3. Call the newly copied code!
        call .target_code
        add ebx, eax
        ; 4. Also test REP STOSD overwriting a hot code pad (NOP sled) with 0x90909090!
        mov edi, .nop_pad
        mov eax, 0x90909090
        mov ecx, 12
        rep stosd
        xor ebx, ecx
        call .nop_pad
        add eax, ebx
        hlt

    align 32
    .target_code:
        mov eax, 0x11111111
        add eax, 0x00000001
        ret
        times 64 db 0x90

    align 32
    .new_code:
        mov eax, 0x55AA33CC
        add eax, 0x12345678
        ret
        times 64 db 0x90

    align 32
    .nop_pad:
        times 48 db 0x90
        mov eax, 0x00C0FFEE
        ret
    """, [1, 25]),

    "m11a_rcl_rcr_cf_ops": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20800
        mov dword [edi], 0x12345678
        ; CLC / STC / CMC verification
        stc
        adc ebx, 10
        clc
        adc ebx, 20
        cmc
        adc ebx, 30
        cmc
        adc ebx, 40
        ; RCL / RCR by 1 and imm8 on 32, 16, 8 bits + memory RMW
        mov eax, 0x89ABCDEF
        stc
        rcl eax, 1
        adc ebx, eax
        rcr eax, 1
        adc ebx, eax
        stc
        rcl eax, 5
        adc ebx, eax
        rcr eax, 13
        adc ebx, eax
        stc
        rcl ax, 1
        adc ebx, eax
        rcr ax, 7
        adc ebx, eax
        stc
        rcl al, 1
        adc ebx, eax
        rcr ah, 3
        adc ebx, eax
        stc
        rcl dword [edi], 3
        adc ebx, [edi]
        rcr word [edi], 5
        adc ebx, [edi]
        rcl byte [edi], 2
        adc ebx, [edi]
        ; RCL / RCR by CL across edge counts (0, 1, 7, 8, 9, 16, 17, 31, 32)
        mov dword [edi+16], 0
        mov dword [edi+20], 1
        mov dword [edi+24], 7
        mov dword [edi+28], 8
        mov dword [edi+32], 9
        mov dword [edi+36], 16
        mov dword [edi+40], 17
        mov dword [edi+44], 31
        mov dword [edi+48], 32
        xor esi, esi
    .lp:
        mov ecx, [edi + 16 + esi*4]
        mov eax, 0xA5C39671
        stc
        rcl eax, cl
        adc ebx, eax
        rol ebx, 3
        mov eax, 0xA5C39671
        clc
        rcr eax, cl
        adc ebx, eax
        mov eax, 0x55AA1234
        stc
        rcl ax, cl
        adc ebx, eax
        mov eax, 0x55AA1234
        stc
        rcr ax, cl
        adc ebx, eax
        mov eax, 0x112233C5
        stc
        rcl al, cl
        adc ebx, eax
        mov eax, 0x112233C5
        clc
        rcr al, cl
        adc ebx, eax
        inc esi
        cmp esi, 9
        jne .lp
        mov eax, ebx
        hlt
    """, [25]),

    "m11a_shld_shrd_cl": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        mov edi, 0x20900
        mov dword [edi+0],  0
        mov dword [edi+4],  1
        mov dword [edi+8],  5
        mov dword [edi+12], 15
        mov dword [edi+16], 16
        mov dword [edi+20], 23
        mov dword [edi+24], 31
        mov dword [edi+28], 32
        xor esi, esi
    .lp:
        mov ecx, [edi + esi*4]
        mov eax, 0x12345678
        mov edx, 0x9ABCDEF0
        stc
        shld eax, edx, cl
        adc ebx, eax
        lahf
        and eax, 0x0000D500
        xor ebx, eax
        mov eax, 0x12345678
        clc
        shrd eax, edx, cl
        adc ebx, eax
        ; Memory RMW SHLD / SHRD by CL (32-bit & 16-bit)
        mov dword [edi+64], 0xF0E1D2C3
        mov edx, 0x5A6B7C8D
        shld dword [edi+64], edx, cl
        adc ebx, [edi+64]
        shrd dword [edi+64], edx, cl
        adc ebx, [edi+64]
        ; 16-bit SHLD/SHRD by CL (counts <= 16; preserves upper 16 bits!)
        cmp ecx, 16
        ja .skip16
        mov eax, 0xCAFE1357
        mov edx, 0xBEEF2468
        shld ax, dx, cl
        adc ebx, eax
        mov eax, 0xCAFE1357
        shrd ax, dx, cl
        adc ebx, eax
        mov dword [edi+68], 0x11223344
        shld word [edi+68], dx, cl
        adc ebx, [edi+68]
        shrd word [edi+68], dx, cl
        adc ebx, [edi+68]
    .skip16:
        inc esi
        cmp esi, 8
        jne .lp
        mov eax, ebx
        hlt
    """, [25]),

    "m11a_bcd_xlat": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        ; DAA: 0x35 + 0x48 = 0x7D -> DAA -> 0x83, CF=0; 0x79 + 0x45 -> 0x24, CF=1
        mov eax, 0x12345635
        add al, 0x48
        daa
        adc ebx, eax
        mov eax, 0x12345679
        add al, 0x45
        daa
        adc ebx, eax
        ; DAS: 0x83 - 0x48 -> 0x35; 0x24 - 0x45 -> 0x79, CF=1
        mov eax, 0xAABBCC83
        sub al, 0x48
        das
        adc ebx, eax
        mov eax, 0xAABBCC24
        sub al, 0x45
        das
        adc ebx, eax
        ; AAA / AAS
        mov eax, 0xDEAD0108
        add al, 0x07
        aaa
        adc ebx, eax
        mov eax, 0xBEEF0302
        sub al, 0x05
        aas
        adc ebx, eax
        ; AAM / AAD (default 10 & custom base 16 / 7)
        mov eax, 0xCAFE0059        ; 89 -> AH=8, AL=9
        aam
        xor ebx, eax
        mov eax, 0xCAFE00FE        ; 254 / 16 -> AH=15, AL=14
        db 0xD4, 0x10
        xor ebx, eax
        mov eax, 0xFACE0407        ; 4*10 + 7 = 47 = 0x2F, AH=0
        aad
        xor ebx, eax
        mov eax, 0xFACE0503        ; 5*7 + 3 = 38 = 0x26, AH=0
        db 0xD5, 0x07
        xor ebx, eax
        ; XLATB
        mov edi, 0x20A00
        mov ecx, 0
    .fill:
        mov eax, ecx
        imul eax, eax, 37
        xor eax, 0x5A
        mov [edi + ecx], al
        inc ecx
        cmp ecx, 256
        jne .fill
        mov ebx, edi
        xor esi, esi
        mov edx, 0x11223300
        mov ecx, 16
    .xlp:
        mov eax, edx
        xlatb
        rol esi, 5
        xor esi, eax
        add edx, 13
        dec ecx
        jnz .xlp
        mov eax, esi
        hlt
    """, [25]),

    "m11a_loop_jcxz_op16_fix": ("""
        bits 32
        org 0x10010
        xor ebx, ebx
        ; JECXZ taken & not-taken
        xor ecx, ecx
        jecxz .was_zero
        mov ebx, 0xBAD00001
    .was_zero:
        add ebx, 0x11
        mov ecx, 5
        jecxz .bad_zero
        jmp .ok_nz
    .bad_zero:
        mov ebx, 0xBAD00002
    .ok_nz:
        ; LOOP must NOT touch flags (verify CF/ZF preserved!)
        stc
        xor edx, edx
    .l1:
        adc edx, ecx
        loop .l1
        adc ebx, edx
        ; LOOPE: scan matching bytes
        mov edi, 0x20B00
        mov dword [edi], 0x99414141
        mov esi, edi
        mov ecx, 4
    .l2:
        cmp byte [esi], 0x41
        inc esi
        loope .l2
        xor ebx, ecx
        xor ebx, esi
        ; LOOPNE: scan until matching byte
        mov esi, edi
        mov ecx, 4
    .l3:
        cmp byte [esi], 0x99
        inc esi
        loopne .l3
        xor ebx, ecx
        xor ebx, esi
        ; CBW / CWD / 16-bit MOVZX / MOVSX / 16-bit LEA / POP r16 / POP [mem] / POP [esp+4]
        mov eax, 0x12345685
        cbw                         ; AX = 0xFF85, upper EAX = 0x1234 preserved!
        xor ebx, eax
        mov edx, 0x55667788
        cwd                         ; DX = 0xFFFF, upper EDX = 0x5566 preserved!
        xor ebx, edx
        mov eax, 0xAAAA0000
        mov cl, 0xFE
        movzx ax, cl                ; AX = 0x00FE, upper EAX = 0xAAAA preserved!
        xor ebx, eax
        movsx ax, cl                ; AX = 0xFFFE, upper EAX = 0xAAAA preserved!
        xor ebx, eax
        mov byte [edi+16], 0x83
        mov eax, 0xBBBB0000
        movzx ax, byte [edi+16]
        xor ebx, eax
        movsx ax, byte [edi+16]
        xor ebx, eax
        mov eax, 0xCCCC0000
        lea ax, [edi + 0x1234]      ; 16-bit LEA preserves upper 16 bits!
        xor ebx, eax
        ; POP r16 preserves upper 16 bits; POP [mem] & POP [esp+4] (post-inc ESP!)
        mov eax, 0xDEAD0000
        push word 0xBEEF
        pop ax                      ; EAX MUST be 0xDEADBEEF!
        xor ebx, eax
        push dword 0xCAFEBABE
        pop dword [edi+24]
        xor ebx, [edi+24]
        sub esp, 16
        mov dword [esp],   0x13579BDF
        mov dword [esp+4], 0x00000000
        mov dword [esp+8], 0x00000000
        pop dword [esp+4]           ; Intel SDM: ESP+=4 first, writes to NEW [esp+4] = OLD [esp+8]!
        xor ebx, [esp]              ; old [esp+4] -> still 0
        xor ebx, [esp+4]            ; old [esp+8] -> 0x13579BDF!
        add esp, 12
        mov eax, ebx
        hlt
    """, [25]),

    "m11a_x87_consts_fxam_misc": ("""
        bits 32
        org 0x10010
        sub esp, 64
        xor ebx, ebx
        ; Verify all 7 x87 constants bit-exact via FSTP tword
        fld1
        fstp tword [esp]
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        fldl2t
        fstp tword [esp]
        rol ebx, 3
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        fldl2e
        fstp tword [esp]
        rol ebx, 3
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        fldpi
        fstp tword [esp]
        rol ebx, 3
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        fldlg2
        fstp tword [esp]
        rol ebx, 3
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        fldln2
        fstp tword [esp]
        rol ebx, 3
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        fldz
        fstp tword [esp]
        rol ebx, 3
        xor ebx, [esp]
        xor ebx, [esp+4]
        movzx eax, word [esp+8]
        xor ebx, eax
        ; FXAM + FNSTSW m16 across +0, -0, +pi, -pi
        fldz
        fxam
        fnstsw [esp+16]
        movzx eax, word [esp+16]
        and eax, 0x4700             ; C3, C2, C1, C0
        rol ebx, 4
        xor ebx, eax
        fchs
        fxam
        fnstsw ax
        and eax, 0x4700
        rol ebx, 4
        xor ebx, eax
        fstp st0
        fldpi
        fxam
        fnstsw [esp+16]
        movzx eax, word [esp+16]
        and eax, 0x4700
        rol ebx, 4
        xor ebx, eax
        fchs
        fxam
        fnstsw ax
        and eax, 0x4700
        rol ebx, 4
        xor ebx, eax
        fstp st0
        ; FRNDINT across RN / RD / RU / RZ on +3.5 and -3.5
        mov dword [esp+32], 0x00000000
        mov dword [esp+36], 0x400C0000 ; +3.5
        mov dword [esp+40], 0x00000000
        mov dword [esp+44], 0xC00C0000 ; -3.5
        fnstcw [esp+48]
        xor ecx, ecx
    .rlp:
        mov ax, [esp+48]
        and ax, 0xF3FF
        mov dx, cx
        shl dx, 10
        or ax, dx
        mov [esp+52], ax
        fldcw [esp+52]
        fld qword [esp+32]
        frndint
        fistp dword [esp+20]
        rol ebx, 5
        xor ebx, [esp+20]
        fld qword [esp+40]
        frndint
        fistp dword [esp+20]
        rol ebx, 5
        xor ebx, [esp+20]
        inc ecx
        cmp ecx, 4
        jne .rlp
        fldcw [esp+48]
        ; FXTRACT on -6.5 -> ST(0)=-1.625, ST(1)=2.0
        mov dword [esp+32], 0x00000000
        mov dword [esp+36], 0xC01A0000 ; -6.5
        fld qword [esp+32]
        fxtract
        fstp qword [esp+24]            ; sig = -1.625
        xor ebx, [esp+24]
        xor ebx, [esp+28]
        fstp qword [esp+24]            ; exp = +2.0
        xor ebx, [esp+24]
        xor ebx, [esp+28]
        ; FSCALE: 1.5 * 2^-3 = 0.1875; -1.25 * 2^5 = -40.0
        mov dword [esp+32], -3
        fild dword [esp+32]            ; st1 = -3
        mov dword [esp+32], 0x00000000
        mov dword [esp+36], 0x3FF80000 ; 1.5
        fld qword [esp+32]             ; st0 = 1.5
        fscale
        fstp qword [esp+24]
        fstp st0
        xor ebx, [esp+24]
        xor ebx, [esp+28]
        mov dword [esp+32], 5
        fild dword [esp+32]
        mov dword [esp+32], 0x00000000
        mov dword [esp+36], 0xBFF40000 ; -1.25
        fld qword [esp+32]
        fscale
        fistp dword [esp+20]
        fstp st0
        xor ebx, [esp+20]
        ; FDECSTP / FINCSTP / FNOP
        fnop
        fldpi
        fdecstp
        fincstp
        fstp dword [esp+20]
        xor ebx, [esp+20]
        add esp, 64
        mov eax, ebx
        hlt
    """, [25]),

    "m11a_x87_fp80_fist16_clamp": ("""
        bits 32
        org 0x10010
        sub esp, 64
        xor ebx, ebx
        mov edi, 0x20C00
        ; Store 2 raw 80-bit values (normal + negative odd mantissa) & test SIB FLD/FSTP tword!
        mov dword [edi+0],  0x2168C235
        mov dword [edi+4],  0xC90FDAA2
        mov word  [edi+8],  0x4000       ; +pi exact ext80
        mov dword [edi+16], 0xDEADBEEF
        mov dword [edi+20], 0xA55A5AA5
        mov word  [edi+24], 0xC003       ; -16.xxx exact ext80
        mov esi, 2
        fld tword [edi]                  ; back-to-back FLD m80fp!
        fld tword [edi + esi*8]          ; SIB [edi + 16]!
        faddp st1, st0
        fstp tword [edi + esi*8 + 16]    ; SIB FSTP m80fp -> [edi+32]
        xor ebx, [edi+32]
        xor ebx, [edi+36]
        movzx eax, word [edi+40]
        xor ebx, eax
        ; FISTP word overflow clamp (+100000 -> 0x8000, -40000 -> 0x8000, +32767 -> 0x7FFF)
        mov dword [esp], 100000
        fild dword [esp]
        fistp word [esp+8]
        movzx eax, word [esp+8]
        rol ebx, 4
        xor ebx, eax
        mov dword [esp], -40000
        fild dword [esp]
        fistp word [esp+8]
        movzx eax, word [esp+8]
        rol ebx, 4
        xor ebx, eax
        mov dword [esp], 32767
        fild dword [esp]
        fistp word [esp+8]
        movzx eax, word [esp+8]
        rol ebx, 4
        xor ebx, eax
        ; FISTP dword overflow clamp (+1e12 -> 0x80000000)
        mov dword [esp+16], 0x00000000
        mov dword [esp+20], 0x426D1A94   ; ~1e12
        fld qword [esp+16]
        fistp dword [esp+24]
        rol ebx, 4
        xor ebx, [esp+24]
        add esp, 64
        mov eax, ebx
        hlt
    """, [25]),

    "m11c_pusha_popa_enter": ("""
        bits 32
        org 0x10010
        ; 1. PUSHAD / POPAD (verifying saved orig ESP, skipping ESP on POPAD!)
        mov eax, 0x11223344
        mov ecx, 0x22334455
        mov edx, 0x33445566
        mov ebx, 0x44556677
        mov ebp, 0x55667788
        mov esi, 0x66778899
        mov edi, 0x778899AA
        pushad
        mov eax, [esp+12]      ; pushed original ESP!
        xor eax, [esp+28]      ; pushed EAX
        xor eax, [esp+0]       ; pushed EDI
        mov dword [esp+12], 0xDEADBEEF ; tamper saved ESP slot -> POPAD must ignore!
        mov ecx, 0xAAAAAAAA
        mov edx, 0xBBBBBBBB
        mov ebx, 0xCCCCCCCC
        mov ebp, 0xDDDDDDDD
        mov esi, 0xEEEEEEEE
        mov edi, 0xFFFFFFFF
        popad
        ; 2. 16-bit 66 PUSHA / 66 POPA (must preserve upper 16 bits of all 7 GPRs!)
        db 0x66, 0x60          ; 16-bit PUSHA in 32-bit mode
        mov ax, 0x0001
        mov cx, 0x0002
        mov dx, 0x0003
        mov bx, 0x0004
        mov bp, 0x0005
        mov si, 0x0006
        mov di, 0x0007
        mov eax, 0xCAFE0001
        mov ecx, 0xBABE0002
        mov edx, 0xF00D0003
        mov ebx, 0xC0DE0004
        mov ebp, 0xBEEF0005
        mov esi, 0xFACE0006
        mov edi, 0xFEED0007
        db 0x66, 0x61          ; 16-bit POPA: upper 16 bits CAFE/BABE/... MUST survive!
        xor eax, ecx
        xor eax, edx
        xor eax, ebx
        xor eax, ebp
        xor eax, esi
        xor eax, edi
        ; 3. ENTER alloc16, nest8: nest=0, nest=1, nest=4 (nested display copy!) + LEAVE
        mov ebx, eax
        mov ebp, esp
        enter 0x20, 0
        mov dword [ebp-4], 0x13572468
        xor ebx, ebp
        xor ebx, esp
        enter 0x10, 1
        xor ebx, [ebp-4]       ; FrameTemp pushed for nest=1
        enter 0x08, 2
        xor ebx, [ebp-4]
        xor ebx, [ebp-8]
        enter 0x04, 4
        xor ebx, [ebp-4]
        xor ebx, [ebp-8]
        xor ebx, [ebp-12]
        xor ebx, [ebp-16]
        leave
        leave
        leave
        leave
        mov eax, ebx
        hlt
    """, [25]),

    "m11c_cmps_lods_scas_rep": ("""
        bits 32
        org 0x10010
        ; Populate two test buffers at 0x22000 and 0x22100
        mov edi, 0x22000
        mov dword [edi+0],  0x11223344
        mov dword [edi+4],  0x55667788
        mov dword [edi+8],  0x99AABBCC
        mov dword [edi+12], 0xDDEEFF00
        mov edi, 0x22100
        mov dword [edi+0],  0x11223344
        mov dword [edi+4],  0x55667788
        mov dword [edi+8],  0x99AAFFCC ; differs at byte 10!
        mov dword [edi+12], 0xDDEEFF00

        xor ebx, ebx
        ; 1. REPE CMPSB: stops at mismatch byte 10 (ECX=16-11=5, ZF=0)
        cld
        mov esi, 0x22000
        mov edi, 0x22100
        mov ecx, 16
        repe cmpsb
        lahf
        xor ebx, eax
        xor ebx, ecx
        xor ebx, esi
        xor ebx, edi

        ; 2. REPE CMPSD: full match over 2 dwords (ECX=0, ZF=1)
        mov esi, 0x22000
        mov edi, 0x22100
        mov ecx, 2
        repe cmpsd
        lahf
        rol ebx, 3
        xor ebx, eax
        xor ebx, ecx

        ; 3. REPNE CMPSW with ECX=0 (must leave flags/ESI/EDI untouched!)
        mov eax, 1
        cmp eax, 1             ; ZF=1
        mov esi, 0x22000
        mov edi, 0x22100
        xor ecx, ecx
        repne cmpsw
        lahf
        rol ebx, 3
        xor ebx, eax
        xor ebx, esi

        ; 4. REPNE SCASB: find 0xAA in 0x22000 (byte index 9 -> ECX=16-10=6, ZF=1)
        mov eax, 0xDEADBEAA
        mov edi, 0x22000
        mov ecx, 16
        repne scasb
        lahf
        rol ebx, 3
        xor ebx, eax
        xor ebx, ecx
        xor ebx, edi

        ; 5. Backward REPE SCASW (DF=1)
        mov edi, 0x22200
        mov word [edi+0], 0x1234
        mov word [edi+2], 0x5678
        mov word [edi+4], 0x5678
        mov word [edi+6], 0x5678
        std
        mov ax, 0x5678
        mov edi, 0x22206
        mov ecx, 4
        repe scasw
        cld
        lahf
        rol ebx, 3
        xor ebx, eax
        xor ebx, ecx
        xor ebx, edi

        ; 6. LODSB / LODSW (must preserve upper bits of EAX!) + single CMPSW/SCASD + REP LODSD
        mov eax, 0xCAFEBABE
        mov esi, 0x22000
        lodsb                  ; AL = 0x44, EAX = 0xCAFEBA44
        rol ebx, 3
        xor ebx, eax
        lodsw                  ; AX = 0x2233, EAX = 0xCAFE2233
        rol ebx, 3
        xor ebx, eax
        mov ecx, 3
        mov esi, 0x22000
        rep lodsd              ; final EAX = [0x22008] = 0x99AABBCC
        rol ebx, 3
        xor ebx, eax
        xor ebx, esi
        xor ebx, ecx

        mov eax, ebx
        hlt
    """, [25]),

    "m11c_x87_fprem_fprem1": ("""
        bits 32
        org 0x10010
        sub esp, 64
        xor ebx, ebx
        ; 1. FPREM: 17.5 % 3.0 = 2.5 (Q=5 -> C0=1, C3=0, C1=1, C2=0)
        mov dword [esp+0], 0x40400000  ; 3.0f
        mov dword [esp+4], 0x418C0000  ; 17.5f
        fld dword [esp+0]
        fld dword [esp+4]
        fprem
        fnstsw ax
        and eax, 0x4700
        xor ebx, eax
        fstp qword [esp+16]
        xor ebx, [esp+16]
        xor ebx, [esp+20]
        fstp st0

        ; 2. FPREM1 ties-to-even: 3.5 rem 1.0 -> -0.5 (Q=4 even!) vs 2.5 rem 1.0 -> +0.5 (Q=2 even!)
        mov dword [esp+0], 0x3F800000  ; 1.0f
        mov dword [esp+4], 0x40600000  ; 3.5f
        fld dword [esp+0]
        fld dword [esp+4]
        fprem1
        fnstsw ax
        and eax, 0x4700
        rol ebx, 3
        xor ebx, eax
        fstp qword [esp+16]
        xor ebx, [esp+16]
        xor ebx, [esp+20]
        mov dword [esp+4], 0x40200000  ; 2.5f
        fld dword [esp+4]
        fprem1
        fnstsw ax
        and eax, 0x4700
        rol ebx, 3
        xor ebx, eax
        fstp qword [esp+16]
        xor ebx, [esp+16]
        xor ebx, [esp+20]
        ; FPREM1 rounding up (D == 0): 1.75 rem 1.0 -> -0.25 (Q=2 -> C3=1!)
        mov dword [esp+4], 0x3FE00000  ; 1.75f
        fld dword [esp+4]
        fprem1
        fnstsw ax
        and eax, 0x4700
        rol ebx, 3
        xor ebx, eax
        fstp qword [esp+16]
        xor ebx, [esp+16]
        xor ebx, [esp+20]
        fstp st0

        ; 3. Large exp_diff >= 64 partial reduction loop (2^80 + 13.25) rem 5.0!
        mov dword [esp+0], 0x00000000
        mov dword [esp+4], 0x40140000  ; 5.0 double
        mov dword [esp+8], 0x00000000
        mov dword [esp+12], 0x44F00000 ; 2^80 double
        fld qword [esp+0]
        fld qword [esp+8]
    .rem_lp:
        fprem
        fnstsw ax
        test ah, 4                     ; C2 == 1 -> incomplete, repeat!
        jnz .rem_lp
        and eax, 0x4700
        rol ebx, 3
        xor ebx, eax
        fstp qword [esp+16]
        xor ebx, [esp+16]
        xor ebx, [esp+20]
        fstp st0

        add esp, 64
        mov eax, ebx
        hlt
    """, [25]),
}


def run_one(name, asm, ddr_lat):
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, "t.asm")
        bin_f = os.path.join(td, "t.bin")
        with open(asm_f, "w") as f:
            f.write(asm + "\n")
        subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], check=True)
        code = open(bin_f, "rb").read()

        # Unicorn 2.1.4 golden reference
        mu = Uc(UC_ARCH_X86, UC_MODE_32)
        mu.mem_map(0, 8 * 1024 * 1024)
        mu.mem_write(0x10010, code)
        mu.reg_write(UC_X86_REG_ESP, 0x90000)

        def on_code(uc, addr, sz, _u):
            if bytes(uc.mem_read(addr, 1))[0] == 0xF4:
                uc.emu_stop()

        mu.hook_add(UC_HOOK_CODE, on_code)
        mu.emu_start(0x10010, 0x20000)
        uregs = [mu.reg_read(r) for r in REG_IDS]

        # RTL simulation
        r = subprocess.run(
            [TB, "--bin", bin_f, "--load", "10010", "--entry", "10010",
             "--ddr-lat", str(ddr_lat), "--max-cycles", "200000"],
            capture_output=True, text=True,
        )
        m = re.search(
            r"REGS eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) "
            r"ebx=([0-9a-f]{8}) esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) "
            r"esi=([0-9a-f]{8}) edi=([0-9a-f]{8})",
            r.stdout,
        )
        if not m or "STATUS=HALT" not in r.stdout:
            print(f"[FAIL] {name} (ddr={ddr_lat}): did not halt cleanly:\n{r.stdout}")
            return False
        rregs = [int(m.group(i), 16) for i in range(1, 9)]
        diffs = [(NAMES[i], uregs[i], rregs[i]) for i in range(8) if uregs[i] != rregs[i]]
        if diffs:
            print(f"[FAIL] {name} (ddr={ddr_lat}): mismatch {[(n, f'U={u:08x}', f'R={v:08x}') for n, u, v in diffs]}")
            return False
        return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", help="Comma-separated subset of tests")
    args = ap.parse_args()
    sel = set(args.only.split(",")) if args.only else None

    passed = 0
    total = 0
    for name, (asm, lats) in TESTS.items():
        if sel and name not in sel:
            continue
        ok_all = True
        for lat in lats:
            total += 1
            if run_one(name, asm, lat):
                passed += 1
            else:
                ok_all = False
        if ok_all:
            print(f"[PASS] {name:26s} (ddr_lat={lats})")
    print(f"Conformance Summary: {passed}/{total} runs PASSED bit-exact vs Unicorn 2.1.4")
    sys.exit(0 if passed == total else 1)


if __name__ == "__main__":
    main()
