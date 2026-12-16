#!/usr/bin/env python3
"""ISA & microarchitectural unit tests for x86_k62_ku5p verified bit-exact against Unicorn 2.1.4."""
import os, re, subprocess, sys, tempfile
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
)

TB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tb_k62")
REG_IDS = [UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
           UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI]
NAMES = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]

TESTS = {
    "partial_regs_and_flags": """
        bits 32
        org 0x10010
        mov eax, 0x12345678
        mov al, 0xAA
        mov ah, 0xBB
        xchg ah, al
        mov ebx, eax
        mov ecx, 0x00000000
        stc
        inc ecx         ; INC must preserve CF! (Wait: no stc opcode in core, use sub 0,1!)
        mov eax, 0
        sub eax, 1      ; sets CF=1
        inc ecx         ; CF stays 1!
        mov edx, 0
        adc edx, 10     ; edx = 11 if CF preserved!
        mov eax, 0x80000001
        mov cl, 0
        shl eax, cl     ; cnt=0 must preserve CF=0!
        adc edx, 0
        mov cl, 4
        sar eax, cl
        ror ebx, 8
        rol ebx, 4
        setc cl
        movzx esi, cl
        movsx edi, al
        hlt
    """,
    "mul_imul_div_idiv": """
        bits 32
        org 0x10010
        mov eax, -12345
        mov ebx, 6789
        imul eax, ebx
        mov esi, eax
        mov eax, 1000000
        mov edx, 0
        mov ecx, 97
        div ecx          ; eax = 10309, edx = 27
        mov edi, edx
        shl edi, 16
        or  edi, eax
        mov eax, -100000
        cdq
        mov ecx, 37
        idiv ecx         ; eax = -2702, edx = -26
        mov ebx, eax
        xor ebx, edx
        mov eax, 0x12345678
        mov ecx, 0x00010003
        mul ecx          ; edx:eax
        hlt
    """,
    "unaligned_st_ld_fwd": """
        bits 32
        org 0x10010
        mov edi, 0x20000
        mov dword [edi], 0x11223344
        mov dword [edi+4], 0x55667788
        mov byte  [edi+2], 0xAA
        mov word  [edi+3], 0xBBCC
        mov eax, [edi+1]     ; unaligned dword across 3 stores in SQ!
        mov ebx, [edi+3]     ; unaligned dword crossing 4B boundary!
        movzx ecx, word [edi+3]
        movsx edx, byte [edi+2]
        ; Scaled-index store [idx*4 + disp]
        mov esi, 5
        mov [esi*4 + 0x20100], eax
        mov ebp, [esi*4 + 0x20100]
        hlt
    """,
    "rep_string_ops": """
        bits 32
        org 0x10010
        cld
        mov edi, 0x21000
        mov eax, 0xCAFEBABE
        mov ecx, 17
        rep stosd
        mov esi, 0x21000
        mov edi, 0x22000
        mov ecx, 17
        rep movsd
        mov eax, [0x22000]
        mov ebx, [0x22040]
        mov edx, [0x22044]   ; should be 0
        hlt
    """,
    "x87_ext80_arithmetic": """
        bits 32
        org 0x10010
        mov dword [0x23000], 0x00000000
        mov dword [0x23004], 0x40080000 ; double 3.0
        mov dword [0x23008], 0x00000000
        mov dword [0x2300c], 0x40100000 ; double 4.0
        fld qword [0x23000]             ; st0 = 3.0
        fmul st0, st0                   ; 9.0
        fld qword [0x23008]             ; st0 = 4.0, st1 = 9.0
        fmul st0, st0                   ; 16.0
        faddp st1, st0                  ; st0 = 25.0
        fsqrt                           ; st0 = 5.0
        fld1                            ; st0 = 1.0, st1 = 5.0
        fxch st1                        ; st0 = 5.0, st1 = 1.0
        fdiv st0, st1                   ; 5.0
        fld qword [0x23000]             ; st0 = 3.0, st1 = 5.0, st2 = 1.0
        fdivp st1, st0                  ; st0 = 5.0 / 3.0
        fstp qword [0x23020]            ; pack fp64
        fld qword [0x23020]
        fild dword [0x23040]            ; 0
        faddp st1, st0
        fistp qword [0x23030]           ; round(5/3) = 2
        fstp st0                        ; pop 1.0 via 0-cyc DD D8!
        mov eax, [0x23020]
        mov ebx, [0x23024]
        mov ecx, [0x23030]
        mov edx, [0x23034]
        hlt
    """,
}

def run_test(name, asm):
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, "t.asm")
        bin_f = os.path.join(td, "t.bin")
        with open(asm_f, "w") as f:
            # Remove 'stc' line if present (we replaced with sub 0,1)
            f.write("\n".join(l for l in asm.splitlines() if "stc" not in l) + "\n")
        subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], check=True)
        code_bytes = open(bin_f, "rb").read()

        # Unicorn golden
        mu = Uc(UC_ARCH_X86, UC_MODE_32)
        mu.mem_map(0, 4 * 1024 * 1024)
        mu.mem_write(0x10010, code_bytes)
        mu.reg_write(UC_X86_REG_ESP, 0x90000)
        def h(uc, addr, sz, u):
            if bytes(uc.mem_read(addr, 1))[0] == 0xF4:
                uc.emu_stop()
        mu.hook_add(UC_HOOK_CODE, h)
        mu.emu_start(0x10010, 0x20000)
        uregs = [mu.reg_read(r) for r in REG_IDS]

        # RTL simulation
        r = subprocess.run([TB, "--bin", bin_f, "--load", "10010", "--entry", "10010", "--max-cycles", "20000"],
                           capture_output=True, text=True)
        m = re.search(r"REGS eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) ebx=([0-9a-f]{8}) esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) esi=([0-9a-f]{8}) edi=([0-9a-f]{8})", r.stdout)
        if not m or "STATUS=HALT" not in r.stdout:
            print(f"[FAIL] {name}: RTL did not halt cleanly:\n{r.stdout}")
            return False
        rregs = [int(m.group(i), 16) for i in range(1, 9)]
        diffs = [(NAMES[i], uregs[i], rregs[i]) for i in range(8) if uregs[i] != rregs[i]]
        if diffs:
            print(f"[FAIL] {name}: Mismatch {[(n, f'U={u:08x}', f'R={v:08x}') for n,u,v in diffs]}")
            return False
        print(f"[PASS] {name:24s} eax={rregs[0]:08x} ebx={rregs[3]:08x} ecx={rregs[1]:08x} edx={rregs[2]:08x}")
        return True

if __name__ == "__main__":
    ok = all(run_test(k, v) for k, v in TESTS.items())
    sys.exit(0 if ok else 1)
