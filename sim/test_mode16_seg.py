#!/usr/bin/env python3
"""M1.1b Verification: 16-bit mode (CS.D=0), SS.B=0, 0x67, 3-5 prefix peel, and ES/CS/SS/DS/FS/GS bases.

Verifies every case 100% bit-exact against Unicorn 2.1.4 (UC_MODE_16 and UC_MODE_32).
"""
import os
import re
import struct
import subprocess
import sys
import tempfile
from unicorn import Uc, UC_ARCH_X86, UC_MODE_16, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
    UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES, UC_X86_REG_SS,
    UC_X86_REG_FS, UC_X86_REG_GS, UC_X86_REG_GDTR,
)


def make_gdt_desc(base, limit=0xFFFFF, access=0x92, flags=0xC):
    return struct.pack(
        "<HHBBBB",
        limit & 0xFFFF,
        base & 0xFFFF,
        (base >> 16) & 0xFF,
        access,
        ((flags & 0xF) << 4) | ((limit >> 16) & 0xF),
        (base >> 24) & 0xFF,
    )

TB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tb_k62")
REG_IDS = [
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
]
NAMES = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]


def run_case(name, mode16, entry_ip, init_esp, seg_bases, asm, extra_mem=None):
    """seg_bases = dict(es, cs, ss, ds, fs, gs) linear bases."""
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, "t.asm")
        bin_f = os.path.join(td, "t.bin")
        with open(asm_f, "w") as f:
            f.write(asm + "\n")
        subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], check=True)
        code = open(bin_f, "rb").read()

        load_lin = seg_bases["cs"] + entry_ip

        # ---- Unicorn 2.1.4 golden reference ----
        mu = Uc(UC_ARCH_X86, UC_MODE_16 if mode16 else UC_MODE_32)
        mu.mem_map(0, 8 * 1024 * 1024)
        mu.mem_write(load_lin, code)
        if extra_mem:
            for addr, data in extra_mem.items():
                mu.mem_write(addr, data)
        if mode16:
            mu.reg_write(UC_X86_REG_ES, seg_bases["es"] >> 4)
            mu.reg_write(UC_X86_REG_CS, seg_bases["cs"] >> 4)
            mu.reg_write(UC_X86_REG_SS, seg_bases["ss"] >> 4)
            mu.reg_write(UC_X86_REG_DS, seg_bases["ds"] >> 4)
            mu.reg_write(UC_X86_REG_FS, seg_bases["fs"] >> 4)
            mu.reg_write(UC_X86_REG_GS, seg_bases["gs"] >> 4)
        else:
            # Build a real 32-bit GDT at 0x00070000 for Unicorn so FS/GS bases are genuinely non-zero!
            gdt_addr = 0x00070000
            gdt = b"".join([
                b"\x00" * 8,                                         # 0x00: null
                make_gdt_desc(seg_bases["cs"], access=0x9A),         # 0x08: CS
                make_gdt_desc(seg_bases["ds"], access=0x92),         # 0x10: DS/ES/SS
                make_gdt_desc(seg_bases["fs"], access=0x92),         # 0x18: FS
                make_gdt_desc(seg_bases["gs"], access=0x92),         # 0x20: GS
            ])
            mu.mem_write(gdt_addr, gdt)
            mu.reg_write(UC_X86_REG_GDTR, (0, gdt_addr, len(gdt) - 1, 0))
            mu.reg_write(UC_X86_REG_CS, 0x08)
            mu.reg_write(UC_X86_REG_DS, 0x10)
            mu.reg_write(UC_X86_REG_ES, 0x10)
            mu.reg_write(UC_X86_REG_SS, 0x10)
            mu.reg_write(UC_X86_REG_FS, 0x18)
            mu.reg_write(UC_X86_REG_GS, 0x20)
        mu.reg_write(UC_X86_REG_ESP, init_esp)

        def on_code(uc, addr, sz, _u):
            if bytes(uc.mem_read(addr, 1))[0] == 0xF4:
                uc.emu_stop()

        mu.hook_add(UC_HOOK_CODE, on_code)
        mu.emu_start(load_lin, load_lin + 0x10000)
        uregs = [mu.reg_read(r) for r in REG_IDS]

        # ---- RTL simulation ----
        cmd = [
            TB,
            "--bin", bin_f,
            "--load", f"{load_lin:x}",
            "--entry", f"{entry_ip:x}",
            "--esp", f"{init_esp:x}",
            "--es-base", f"{seg_bases['es']:x}",
            "--cs-base", f"{seg_bases['cs']:x}",
            "--ss-base", f"{seg_bases['ss']:x}",
            "--ds-base", f"{seg_bases['ds']:x}",
            "--fs-base", f"{seg_bases['fs']:x}",
            "--gs-base", f"{seg_bases['gs']:x}",
            "--ddr-lat", "25",
            "--max-cycles", "200000",
        ]
        if mode16:
            cmd.append("--mode16")
        if extra_mem:
            for idx, (addr, data) in enumerate(extra_mem.items()):
                ef = os.path.join(td, f"ex{idx}.bin")
                with open(ef, "wb") as f:
                    f.write(data)
                cmd += ["--extra", f"{addr:x}:{ef}"]

        r = subprocess.run(cmd, capture_output=True, text=True)
        m = re.search(
            r"REGS eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) "
            r"ebx=([0-9a-f]{8}) esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) "
            r"esi=([0-9a-f]{8}) edi=([0-9a-f]{8})",
            r.stdout,
        )
        if not m or "STATUS=HALT" not in r.stdout:
            print(f"[FAIL] {name}: did not halt cleanly:\n{r.stdout}\n{r.stderr}")
            return False
        rregs = [int(m.group(i), 16) for i in range(1, 9)]
        diffs = [(NAMES[i], uregs[i], rregs[i]) for i in range(8) if uregs[i] != rregs[i]]
        if diffs:
            print(f"[FAIL] {name}: mismatch {[(n, f'U={u:08x}', f'R={v:08x}') for n, u, v in diffs]}")
            return False
        print(f"[PASS] {name:34s} eax={rregs[0]:08x} esp={rregs[4]:08x}")
        return True


def main():
    ok = True

    # 1. Real-Mode 16-bit ModR/M + non-32B-aligned CS.base + all 6 segments + 16b wrap + BP->SS default!
    ok &= run_case(
        "real16_modrm_all_segs",
        mode16=True,
        entry_ip=0x0100,
        init_esp=0xDEAD4000,
        seg_bases=dict(es=0x40000, cs=0x10010, ss=0x30000, ds=0x20000, fs=0x50000, gs=0x60000),
        asm="""
            bits 16
            org 0x0100
            xor eax, eax
            xor ecx, ecx
            xor edx, edx
            ; Write distinct markers into DS, SS, ES, FS, GS!
            mov word [0x0010], 0x1122            ; DS:0010
            mov word [ss:0x0010], 0x3344         ; SS:0010
            mov word [es:0x0010], 0x5566         ; ES:0010
            mov word [fs:0x0010], 0x7788         ; FS:0010
            mov word [gs:0x0010], 0x99AA         ; GS:0010
            ; 16-bit EA wrap mod 65536 with garbage upper 16 bits in EBX/ESI/EBP/EDI!
            mov ebx, 0xCAFEFFF0
            mov esi, 0xBEEF0020
            mov edi, 0xFACE0020
            mov ebp, 0xBABEFFF0
            ; [bx+si] = (FFF0+0020)&FFFF = 0010 -> DS:0010 (0x1122)
            add ax, [bx+si]
            ; [bp+si] = 0010 -> default SS:0010 (0x3344)!
            rol eax, 4
            xor ax, [bp+si]
            ; [bp+di] = 0010 -> default SS:0010, overridden by ES: -> 0x5566!
            rol eax, 4
            xor ax, [es:bp+di]
            ; [bx+di] overridden by FS: -> 0x7788
            rol eax, 4
            xor ax, [fs:bx+di]
            ; [si-0x10] overridden by GS: -> 0x99AA
            rol eax, 4
            xor ax, [gs:si-0x10]
            ; [bp+0x20] (disp8 sign-extended) -> (FFF0+20)&FFFF = 0010 -> SS:0010
            rol eax, 4
            xor ax, [bp+0x20]
            ; CS: read from code segment table!
            mov bx, .cs_tbl
            rol eax, 4
            xor ax, [cs:bx]
            ; moffs16 load/store & ES: XLATB
            mov dx, ax
            mov [es:0x0200], ax
            mov ax, [es:0x0200]
            xor dx, ax
            mov byte [es:0x0305], 0x7B
            mov bx, 0x0300
            mov al, 0x05
            es xlatb
            xor dx, ax
            ; Store via [bx+si+disp16] (need_lea in 16b!)
            mov ebx, 0x12340100
            mov esi, 0x56780050
            mov word [fs:bx+si+0x0010], 0x4242
            xor dx, [fs:0x0160]
            mov eax, edx
            hlt
        .cs_tbl:
            dw 0xA55A
        """,
    )

    # 2. 16-bit Stack wrap (SP mod 64K), CALL/RET/RET imm16/LEAVE, Jcc rel16, LOOP/JCXZ, REP MOVSW/STOSW!
    ok &= run_case(
        "real16_stack_ctrl_rep",
        mode16=True,
        entry_ip=0x0100,
        init_esp=0xDEAD0002,   # SP=0x0002 -> 2nd push wraps to 0xFFFE!
        seg_bases=dict(es=0x40000, cs=0x10020, ss=0x30000, ds=0x20000, fs=0x50000, gs=0x60000),
        asm="""
            bits 16
            org 0x0100
            xor ebx, ebx
            mov ebp, 0xBEEF1234
            ; Push across SP=0 wrap! ESP[31:16] MUST remain 0xDEAD!
            push word 0x1111              ; SP -> 0x0000, writes SS:0000
            push word 0x2222              ; SP -> 0xFFFE, writes SS:FFFE
            mov ax, [ss:0xFFFE]
            xor bx, ax
            pop cx                        ; cx = 0x2222, SP -> 0x0000
            pop dx                        ; dx = 0x1111, SP -> 0x0002
            xor bx, cx
            xor bx, dx
            ; CALL rel16 + LEAVE + RET imm16
            push word 0x7777
            call .sub16
            xor bx, ax
            ; Indirect CALL r/m16 & JMP r16
            mov si, .sub_ind
            call si
            xor bx, ax
            ; 16-bit LOOP / JCXZ (upper ECX MUST be preserved!)
            mov ecx, 0xAAAA0006
            xor dx, dx
        .lp16:
            add dx, cx
            loop .lp16                    ; ECX MUST end as 0xAAAA0000!
            xor ebx, ecx
            xor bx, dx
            jcxz .cx_was_0
            mov bx, 0xBAD1
        .cx_was_0:
            ; 16-bit REP STOSW (ES:DI) + FS: REP MOVSW (FS:SI -> ES:DI) with upper-16 garbage!
            cld
            mov eax, 0x1234A5A5
            mov edi, 0x55550100
            mov ecx, 0x66660008
            rep stosw                     ; writes 8 words to ES:0100..010E, preserves upper EDI/ECX!
            xor ebx, edi
            xor ebx, ecx
            mov word [fs:0x0200], 0x1357
            mov word [fs:0x0202], 0x2468
            mov word [fs:0x0204], 0x3579
            mov esi, 0x77770200
            mov edi, 0x88880300
            mov ecx, 0x99990003
            fs rep movsw
            xor bx, [es:0x0300]
            xor bx, [es:0x0302]
            xor bx, [es:0x0304]
            xor ebx, esi
            xor ebx, edi
            xor ebx, ecx
            ; Long 16-bit Jcc rel16 (0F 84)
            cmp bx, 0
            jne near .done_far
            mov bx, 0xBAD2
        .done_far:
            mov eax, ebx
            hlt

        .sub16:
            push bp
            mov bp, sp
            sub sp, 4
            mov ax, [bp+4]                ; reads arg 0x7777 from SS!
            add ax, 0x0101
            leave                         ; SP=BP, POP BP (upper ESP/EBP preserved!)
            ret 2

        .sub_ind:
            mov ax, 0x4321
            ret
        """,
    )

    # 3. Unreal Mode (16-bit CS with 0x66 + 0x67 + 3/4/5-prefix peel + LEA all 4 modes!)
    ok &= run_case(
        "unreal16_3to5_prefixes_and_lea",
        mode16=True,
        entry_ip=0x0100,
        init_esp=0x00004000,
        seg_bases=dict(es=0x40000, cs=0x10000, ss=0x30000, ds=0x20000, fs=0x50000, gs=0x60000),
        asm="""
            bits 16
            org 0x0100
            xor ebx, ebx
            ; 32-bit addressing (0x67) + 32-bit operand (0x66) + ES: override (0x26) = 3 prefixes!
            mov eax, 0x00001000
            mov ecx, 0x00000005
            mov dword [es:eax + ecx*4 + 0x10], 0x12345678
            ; 4 prefixes: LOCK (F0) + 66 + 67 + ES (26): add dword [es:eax+ecx*4+0x10], edx
            mov edx, 0x11112222
            db 0xF0, 0x66, 0x67, 0x26, 0x01, 0x54, 0x88, 0x10
            mov ebx, [es:eax + ecx*4 + 0x10]
            ; 5 prefixes: FS (64) overridden by GS (65) + 66 + 67 + F0 (last seg wins -> GS!)
            mov dword [gs:eax + ecx*4 + 0x20], 0xCAFE0001
            mov edx, 0x0000BABE
            db 0x64, 0xF0, 0x66, 0x67, 0x65, 0x01, 0x54, 0x88, 0x20
            xor ebx, [gs:eax + ecx*4 + 0x20]
            ; LEA all 4 combinations of (op16/op32) x (addr16/addr32)!
            mov esi, 0xDEADFFF0
            mov edi, 0xBEEF0025
            ; op32, addr16: LEA eax, [si+0x20] -> {16'd0, (FFF0+20)&FFFF} = 0x00000010!
            mov eax, 0xAAAAAAAA
            lea eax, [si+0x20]
            xor ebx, eax
            ; op16, addr16: LEA ax, [si+0x20] -> preserves upper 16b = 0xAAAA0010!
            mov eax, 0xAAAA0000
            lea ax, [si+0x20]
            xor ebx, eax
            ; op16, addr32: LEA ax, [esi + edi*2 + 4] -> preserves upper 16b!
            mov eax, 0xBBBB0000
            lea ax, [esi + edi*2 + 4]
            xor ebx, eax
            ; op32, addr32: full 32-bit LEA
            lea eax, [esi + edi*2 + 4]
            xor ebx, eax
            ; 32-bit PUSH/POP inside 16-bit SS
            push dword 0x89ABCDEF
            pop edx
            xor ebx, edx
            mov eax, ebx
            hlt
        """,
    )

    # 4. Win32 32-bit Mode with non-zero FS: (TEB/SEH) + GS: + dual-issue FS + 0x67 addr16!
    #    Pre-loads DISTINCT values at 0x00000, 0x54000 (FS), and 0x58000 (GS) to prove real base isolation!
    ok &= run_case(
        "win32_fs_teb_and_addr16",
        mode16=False,
        entry_ip=0x10010,
        init_esp=0x90000,
        seg_bases=dict(es=0, cs=0, ss=0, ds=0, fs=0x00054000, gs=0x00058000),
        extra_mem={
            0x00000000: struct.pack("<IIII", 0xDEADBEEF, 0xBAD00001, 0xBAD00002, 0xBAD00003),
            0x00054000: struct.pack("<IIIIIIIII",
                                    0x0008FFF0, 0x11111111, 0x22222222, 0x33333333,
                                    0x44444444, 0x55555555, 0x00054000, 0x77777777,
                                    0x13579BDF),
            0x00058000: struct.pack("<IIIII", 0x88888888, 0x99999999, 0xAAAAAAAA, 0xBBBBBBBB, 0x2468ACE0),
        },
        asm="""
            bits 32
            org 0x10010
            ; Read pre-loaded TEB/FS/GS values (distinct from DS:0=0xDEADBEEF!)
            xor ebx, ebx
            mov ecx, 16
        .lp:
            ; Back-to-back FS: loads (tests IS/RR seg_base folding + Slot 1 dual-issue!)
            mov eax, [fs:0x00]
            mov edx, [fs:0x18]
            add eax, edx
            xor eax, [fs:0x20]
            add eax, [gs:0x10]
            mov [fs:0x00], eax
            rol ebx, 3
            xor ebx, eax
            dec ecx
            jnz .lp
            ; Also prove DS:0 was NOT touched by [fs:0x00] writes!
            xor ebx, [0x0000]
            ; 3-prefix (66 + 67 + 64 FS:) in 32-bit mode: add ax, [fs:bx+si+0x10] -> FS:0x20!
            mov eax, 0xCAFE0001
            mov esi, 0xBEEF0010
            mov edx, ebx
            mov ebx, 0xDEAD0000
            add ax, [fs:bx+si+0x10]           ; 66 67 64 03 40 10!
            xor edx, eax
            mov eax, edx
            hlt
        """,
    )

    if not ok:
        sys.exit(1)
    print("ALL 4/4 M1.1b 16-bit & Segment Tests PASSED bit-exact vs Unicorn 2.1.4!")


if __name__ == "__main__":
    main()
