#!/usr/bin/env python3
"""Milestone M1.3 2-Level Paging MMU End-to-End Integration Test Suite.

Exercises real multi-instruction Win98 VMM32 / 32-bit OS paging flows in `sim/tb_k62 --sys-mode`:
  1. P1_enable_pg_remap_invlpg_alias : Enable CR0.PG, verify PTE A/D, PIPT virtual aliasing coherence, INVLPG remap
  2. P2_demand_paging_pf_and_cr2     : Not-Present data load -> #PF(err=0, CR2) -> demand-map -> IRETD retry
  3. P3_cow_cr0_wp_and_ring3_us      : CR0.WP Ring-0 RO write #PF(err=3) COW + Ring-3 U/S #PF(err=5) & RO #PF(err=7)
  4. P4_cross_page_noncontig_atomic  : Non-contiguous 4 KiB cross-page unaligned ST/LD/SQ-fwd + atomic cross-page #PF
  5. P5_cr4_pse_4mb_superpage        : CR4.PSE=1 4 MiB superpage translation + PDE A/D bit writeback
  6. P6_fetch_pf_and_straddle_fetch  : Demand-paged code fetch #PF + 4 KiB page-straddling instruction fetch #PF
"""
import os
import re
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")


def assemble_and_run(name, asm_src, dump_mem=None):
    with tempfile.TemporaryDirectory() as td:
        asm_p = os.path.join(td, f"{name}.asm")
        bin_p = os.path.join(td, f"{name}.bin")
        with open(asm_p, "w") as f:
            f.write(asm_src)
        r_asm = subprocess.run(["nasm", "-f", "bin", asm_p, "-o", bin_p], capture_output=True, text=True)
        if r_asm.returncode != 0:
            raise RuntimeError(f"nasm failed for {name}:\n{r_asm.stderr}")
        cmd = [
            TB, "--sys-mode", "--mode16",
            "--bin", bin_p,
            "--load", "1000",
            "--entry", "1000",
            "--esp", "7000",
            "--ddr-lat", "4",
            "--max-cycles", "300000",
        ]
        if dump_mem:
            cmd += ["--dump-mem", f"{dump_mem[0]:x}:{dump_mem[1]}"]
        r = subprocess.run(cmd, capture_output=True, text=True)
        out = r.stdout + r.stderr
        if r.returncode != 0 or "STATUS=HALT" not in out:
            raise AssertionError(f"{name} did not halt cleanly (rc={r.returncode}):\n{out}")
        regs = {}
        m = re.search(r"REGS\s+(.*)", out)
        if m:
            for tok in m.group(1).split():
                k, v = tok.split("=")
                regs[k] = int(v, 16)
        mem_bytes = b""
        m = re.search(r"MEM\s+[0-9a-fA-F]+:\s*(.*)", out)
        if m:
            mem_bytes = bytes(int(x, 16) for x in m.group(1).split())
        return regs, mem_bytes, out


# Shared 16b -> 32b PM + Identity-Map-Low-4MiB Page Table setup helper
# Memory map:
#   0x01000..0x06FFF : Test code/data
#   0x20000..0x207FF : IDT
#   0x21000..0x21107 : TSS (ESP0 = 0x27000, SS0 = 0x10)
#   0x28000          : Ring-0 stack
#   0x40000          : Page Directory (PD, 4 KiB)
#   0x41000          : PT0 (identity maps 0x000000..0x3FFFFF, 1024 entries, P|RW|U)
#   0x42000          : PT2 (maps 0x800000..0xBFFFFF, PDE[2])
#   0x43000          : PT3 (maps 0xC00000..0xFFFFFF, PDE[3])
PG_HELPERS = r"""
BITS 16
ORG 0x1000

%macro EXIT_OK 0
    out 0xF4, al
    hlt
%endmacro

%macro SET_IDT 2
    mov eax, %2
    mov word [0x20000 + (%1)*8 + 0], ax
    mov word [0x20000 + (%1)*8 + 2], 0x0008
    mov word [0x20000 + (%1)*8 + 4], 0x8E00
    shr eax, 16
    mov word [0x20000 + (%1)*8 + 6], ax
%endmacro

%macro ENTER_PM32_AND_INIT_PT 0
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    o32 lgdt [gdt_ptr]
    o32 lidt [idt_ptr]
    mov eax, cr0
    or  eax, 1
    mov cr0, eax
    jmp dword 0x0008:%%pm_start
BITS 32
%%pm_start:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov fs, ax
    mov gs, ax
    mov esp, 0x28000

    ; Zero PD (0x40000) and PT0..PT3 (0x41000..0x43FFF)
    cld
    mov edi, 0x40000
    mov ecx, 0x4000 / 4
    xor eax, eax
    rep stosd

    ; Populate PT0 (0x41000): identity map 0x000000..0x3FFFFF (P|RW|U = 0x07)
    mov edi, 0x41000
    mov eax, 0x00000007
    mov ecx, 1024
%%fill_pt0:
    stosd
    add eax, 0x1000
    dec ecx
    jnz %%fill_pt0

    ; Install PDE[0] -> PT0, PDE[2] -> PT2, PDE[3] -> PT3 (all P|RW|U = 0x07)
    mov dword [0x40000 + 0*4], 0x00041007
    mov dword [0x40000 + 2*4], 0x00042007
    mov dword [0x40000 + 3*4], 0x00043007

    ; Load CR3 = 0x40000
    mov eax, 0x00040000
    mov cr3, eax
%endmacro

%macro ENABLE_PAGING 0
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
%endmacro

%macro STD_GDT_DATA 0
align 8
gdt_table:
    dq 0x0000000000000000       ; 0x00: null
    dq 0x00CF9A000000FFFF       ; 0x08: ring0 32b code
    dq 0x00CF92000000FFFF       ; 0x10: ring0 32b data
    dq 0x00CFFA000000FFFF       ; 0x18: ring3 32b code
    dq 0x00CFF2000000FFFF       ; 0x20: ring3 32b data
    dq 0x0000890210000107       ; 0x28: 32b TSS @ 0x21000
gdt_end:
gdt_ptr:
    dw gdt_end - gdt_table - 1
    dd gdt_table
idt_ptr:
    dw 256*8 - 1
    dd 0x00020000
%endmacro
"""


def test_p1_enable_pg_remap_invlpg_alias():
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT

    ; Pre-fill physical frames 0x50000 and 0x60000
    mov dword [0x00050000], 0x11111111
    mov dword [0x00060000], 0x22222222

    ; Map VA 0x00800000 (PT2[0]) -> PA 0x50000 (P|RW = 0x03, A=0, D=0)
    ; Map VA 0x00900000 (PT2[0x100]) -> PA 0x60000 (P|RW = 0x03)
    mov dword [0x42000 + 0*4],     0x00050003
    mov dword [0x42000 + 0x100*4], 0x00060003

    ENABLE_PAGING

    ; 1. Write through VA 0x800000 -> must hit PA 0x50000 & set PTE A|D (0x63)
    mov dword [0x00800000], 0x12345678
    mov esi, [0x00050000]           ; PIPT coherence check: MUST be 0x12345678!
    mov edi, [0x42000 + 0*4]        ; PTE must now have A=1 & D=1 (0x00050063)

    ; 2. Remap VA 0x800000 -> PA 0x60000 (same PA as VA 0x900000!) + INVLPG
    mov dword [0x42000 + 0*4], 0x00060003
    invlpg [0x00800000]

    ; Read VA 0x800000 -> MUST see 0x22222222 (NOT stale 0x12345678!)
    mov ebx, [0x00800000]

    ; 3. Virtual aliasing PIPT test: write via VA 0x800000, read via VA 0x900000!
    mov dword [0x00800000], 0xCAFEBABE
    mov ecx, [0x00900000]           ; MUST see 0xCAFEBABE immediately!
    mov edx, [0x00060000]           ; MUST see 0xCAFEBABE!

    mov eax, esi
    EXIT_OK
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p1_remap_alias", asm)
    assert regs["eax"] == 0x12345678, f"PIPT write mismatch: 0x{regs['eax']:08x}"
    assert regs["edi"] == 0x00050063, f"PTE A/D writeback mismatch: 0x{regs['edi']:08x}"
    assert regs["ebx"] == 0x22222222, f"INVLPG stale TLB! got 0x{regs['ebx']:08x}"
    assert regs["ecx"] == 0xCAFEBABE, f"Virtual alias PIPT mismatch: 0x{regs['ecx']:08x}"
    assert regs["edx"] == 0xCAFEBABE, f"Physical frame mismatch: 0x{regs['edx']:08x}"


def test_p2_demand_paging_pf_and_cr2():
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf

    mov dword [0x00070123], 0x99887766
    ; Leave VA 0x00A00000 (PT2[0x200]) Not-Present (0)!
    mov dword [0x42000 + 0x200*4], 0x00000000

    ENABLE_PAGING

    ; Load from Not-Present page -> #PF(err=0, CR2=0x00A00123) -> handler demand-maps -> retries!
    mov eax, [0x00A00123]
    mov ebx, [pf_cr2_seen]
    mov ecx, [pf_err_seen]
    mov edx, [pf_cnt]
    EXIT_OK

isr_pf:
    push eax
    mov eax, cr2
    mov [pf_cr2_seen], eax
    mov eax, [esp + 4]              ; error code pushed on stack
    mov [pf_err_seen], eax
    inc dword [pf_cnt]
    ; Demand-map VA 0x00A00000 -> PA 0x70000 (P|RW)
    mov dword [0x42000 + 0x200*4], 0x00070003
    pop eax
    add esp, 4                      ; pop error code
    iretd

pf_cr2_seen: dd 0
pf_err_seen: dd 0
pf_cnt:      dd 0
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p2_demand_pf", asm)
    assert regs["eax"] == 0x99887766, f"Demand-paged load mismatch: 0x{regs['eax']:08x}"
    assert regs["ebx"] == 0x00A00123, f"CR2 mismatch: 0x{regs['ebx']:08x}"
    assert regs["ecx"] == 0, f"#PF error code mismatch: 0x{regs['ecx']:x}"
    assert regs["edx"] == 1, f"Expected 1 #PF, got {regs['edx']}"


def test_p3_cow_cr0_wp_and_ring3_us():
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf

    ; Setup TSS for Ring 3 -> Ring 0 #PF stack switch
    mov dword [0x21000 + 4], 0x00027000
    mov word  [0x21000 + 8], 0x0010
    mov ax, 0x0028
    ltr ax

    ; VA 0x00B00000 (PT2[0x300]): Read-Only Ring-0 page (P=1, RW=0, U=0 -> 0x01) -> PA 0x80000
    ; VA 0x00B01000 (PT2[0x301]): Supervisor-only page  (P=1, RW=1, U=0 -> 0x03) -> PA 0x81000
    ; VA 0x00B02000 (PT2[0x302]): User Read-Only page   (P=1, RW=0, U=1 -> 0x05) -> PA 0x82000
    mov dword [0x42000 + 0x300*4], 0x00080001
    mov dword [0x42000 + 0x301*4], 0x00081003
    mov dword [0x42000 + 0x302*4], 0x00082005
    mov dword [0x00081000], 0x55AA55AA

    ; Enable PG + WP (0x80010000)!
    mov eax, cr0
    or  eax, 0x80010000
    mov cr0, eax

    ; 1. Ring-0 COW write to RO page 0xB00004 -> #PF(err=3: P|W) -> handler makes RW & retries!
    mov dword [0x00B00004], 0xFEEDFACE

    ; 2. Drop to Ring 3 via IRETD (code & stack are in identity-mapped U=1 PT0!)
    push dword 0x0023
    push dword 0x0002B000
    push dword 0x00000002
    push dword 0x001B
    push dword ring3_code
    iretd

ring3_code:
    mov ax, 0x0023
    mov ds, ax
    mov es, ax

    ; 2a. Ring-3 read of Supervisor page 0xB01000 -> #PF(err=5: P|U) -> handler sets U=1 & retries!
    mov esi, [0x00B01000]

    ; 2b. Ring-3 write to User-RO page 0xB02008 -> #PF(err=7: P|W|U) -> handler sets RW=1 & retries!
    mov dword [0x00B02008], 0x13572468

    ; Signal done via a 4th fault on 0xB03000 (sentinel to return to Ring 0 cleanly)
    mov eax, [0x00B03000]
    jmp $

isr_pf:
    push eax
    push ebx
    mov eax, cr2
    mov ebx, [esp + 8]              ; err code
    cmp eax, 0x00B00004
    je .fix_wp
    cmp eax, 0x00B01000
    je .fix_us
    cmp eax, 0x00B02008
    je .fix_uro
    ; Sentinel 0xB03000 -> finish in Ring 0!
    mov eax, [0x00080004]           ; 0xFEEDFACE
    mov ebx, [err_log]              ; (3 << 16) | (5 << 8) | 7 = 0x00030507
    mov ecx, [0x00082008]           ; 0x13572468
    mov edx, esi                    ; 0x55AA55AA
    EXIT_OK

.fix_wp:
    shl dword [err_log], 8
    or  [err_log], bl
    mov dword [0x42000 + 0x300*4], 0x00080003
    invlpg [0x00B00000]
    jmp .ret
.fix_us:
    shl dword [err_log], 8
    or  [err_log], bl
    mov dword [0x42000 + 0x301*4], 0x00081007
    invlpg [0x00B01000]
    jmp .ret
.fix_uro:
    shl dword [err_log], 8
    or  [err_log], bl
    mov dword [0x42000 + 0x302*4], 0x00082007
    invlpg [0x00B02000]
.ret:
    pop ebx
    pop eax
    add esp, 4
    iretd

err_log: dd 0
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p3_wp_us", asm)
    assert regs["eax"] == 0xFEEDFACE, f"WP COW write failed: 0x{regs['eax']:08x}"
    assert regs["ebx"] == 0x00030507, f"#PF err sequence mismatch: 0x{regs['ebx']:08x} (exp 0x00030507)"
    assert regs["ecx"] == 0x13572468, f"Ring-3 COW write failed: 0x{regs['ecx']:08x}"
    assert regs["edx"] == 0x55AA55AA, f"Ring-3 U/S retry read failed: 0x{regs['edx']:08x}"


def test_p4_cross_page_noncontig_atomic():
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf

    ; Map VA 0x00C00000 (PT3[0]) -> PA 0x70000
    ; Map VA 0x00C01000 (PT3[1]) -> PA 0x90000 (NON-CONTIGUOUS!)
    mov dword [0x43000 + 0*4], 0x00070003
    mov dword [0x43000 + 1*4], 0x00090003

    ENABLE_PAGING

    ; 1. Cross-page 32-bit STORE at 0xC00FFE (2B in PA 0x70FFE, 2B in PA 0x90000)
    ;    immediately followed by cross-page LOAD (exercises SQ fwd + non-contig pages!)
    mov dword [0x00C00FFE], 0xAABBCCDD
    mov eax, [0x00C00FFE]           ; MUST be 0xAABBCCDD!
    ; Also verify actual physical bytes in PA 0x70FFE (0xCCDD) & PA 0x90000 (0xAABB)
    movzx ebx, word [0x00070FFE]    ; 0xCCDD
    movzx ecx, word [0x00090000]    ; 0xAABB
    shl ecx, 16
    or  ebx, ecx                    ; MUST be 0xAABBCCDD!

    ; 2. Cross-page 64-bit x87 FLD/FSTP at 0xC00FF9 (7B in PA 0x70FF9, 1B in PA 0x90000)
    fld qword [fp_test_val]
    fstp qword [0x00C00FF8]         ; inside page 0 (0xFF8..0xFFF)
    ; Write 8 bytes starting at 0xC00FFC (4B in page 0, 4B in page 1!)
    mov dword [0x00C00FFC], 0x11223344
    mov dword [0x00C01000], 0x400921FB ; ~3.14159 upper dword
    fld qword [0x00C00FFC]          ; 64-bit cross-page load!
    fstp qword [0x00030000]         ; dump to 0x30000

    ; 3. Atomic cross-page #PF test: unmap page 1 (0xC01000), attempt write at 0xC00FFE!
    ;    Page 0 (PA 0x70FFE) MUST remain untouched (still 0xCCDD, NOT 0xBEEF)!
    mov dword [0x43000 + 1*4], 0x00000000
    invlpg [0x00C01000]
    mov dword [0x00C00FFE], 0xDEADBEEF ; 10 bytes: C7 05 FE 0F C0 00 EF BE AD DE -> MUST #PF(CR2=0xC01000)!

after_atomic_pf:
    movzx ecx, word [0x00070FFE]    ; MUST STILL be 0xCCDD (not 0xBEEF)!
    mov edx, [pf_cr2_seen]          ; MUST be 0x00C01000!
    EXIT_OK

isr_pf:
    mov edx, cr2
    mov [pf_cr2_seen], edx
    add esp, 4                      ; pop err code
    mov dword [esp], after_atomic_pf
    iretd

align 8
fp_test_val: dq 3.14159265
pf_cr2_seen: dd 0
STD_GDT_DATA
"""
    regs, mem, _ = assemble_and_run("p4_cross_page", asm, dump_mem=(0x30000, 8))
    lo32, hi32 = struct.unpack("<II", mem[0:8])
    assert regs["eax"] == 0xAABBCCDD, f"Cross-page LD/SQ-fwd mismatch: 0x{regs['eax']:08x}"
    assert regs["ebx"] == 0xAABBCCDD, f"Non-contig PA check mismatch: 0x{regs['ebx']:08x}"
    assert (lo32, hi32) == (0x11223344, 0x400921FB), f"Cross-page FLD64 mismatch: {lo32:08x}/{hi32:08x}"
    assert regs["ecx"] == 0x1122, f"Cross-page write was NOT atomic! Page 0 clobbered to 0x{regs['ecx']:04x}"
    assert regs["edx"] == 0x00C01000, f"Cross-page #PF CR2 mismatch: 0x{regs['edx']:08x}"


def test_p5_cr4_pse_4mb_superpage():
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT

    ; Enable CR4.PSE = 1 (bit 4)
    mov eax, cr4
    or  eax, 0x10
    mov cr4, eax

    ; Install 4 MiB PDE[16] (VA 0x04000000..0x043FFFFF) -> PA 0x00400000 (PS|RW|P = 0x83)
    mov dword [0x40000 + 16*4], 0x00400083

    ENABLE_PAGING

    mov dword [0x04000000], 0xA1A2A3A4
    mov dword [0x04012344], 0xB1B2B3B4
    mov dword [0x043FFFF0], 0xC1C2C3C4

    ; Read back via VA and also verify PDE[16] got A=1, D=1 (0x004000E3)
    mov eax, [0x04000000]
    mov ebx, [0x04012344]
    mov ecx, [0x043FFFF0]
    mov edx, [0x40000 + 16*4]
    EXIT_OK
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p5_pse_4mb", asm)
    assert regs["eax"] == 0xA1A2A3A4
    assert regs["ebx"] == 0xB1B2B3B4
    assert regs["ecx"] == 0xC1C2C3C4
    assert regs["edx"] == 0x004000E3, f"4 MiB PDE A/D mismatch: 0x{regs['edx']:08x}"


def test_p6_fetch_pf_and_straddle_fetch():
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf

    ; Prepare code in physical frames 0xA0000 and 0xB0000:
    ; Page 0 (PA 0xA0000 -> will be mapped at VA 0xC00000):
    ;   offset 0x000: MOV EBX, 0x12345678; JMP 0xC00FFE
    ;   offset 0xFFE: B8 BE  (first 2 bytes of 5-byte `MOV EAX, 0xCAFEBABE`!)
    ; Page 1 (PA 0xB0000 -> will be mapped at VA 0xC01000):
    ;   offset 0x000: BA FE CA  (last 3 bytes of `MOV EAX, 0xCAFEBABE`!)
    ;   offset 0x003: C3        (RET!)
    mov byte  [0x000A0000], 0xBB    ; MOV EBX, 0x12345678
    mov dword [0x000A0001], 0x12345678
    mov byte  [0x000A0005], 0xE9    ; JMP rel32 to +0xFFE (rel32 = 0xFFE - 0x00A = 0xFF4)
    mov dword [0x000A0006], 0x00000FF4
    mov byte  [0x000A0FFE], 0xB8    ; MOV EAX, imm32 (bytes 0..1 on page 0)
    mov byte  [0x000A0FFF], 0xBE
    mov byte  [0x000B0000], 0xBA    ; bytes 2..4 on page 1!
    mov byte  [0x000B0001], 0xFE
    mov byte  [0x000B0002], 0xCA
    mov byte  [0x000B0003], 0xC3    ; RET

    ; Leave BOTH VA 0xC00000 & VA 0xC01000 Not-Present initially!
    mov dword [0x43000 + 0*4], 0x00000000
    mov dword [0x43000 + 1*4], 0x00000000

    ENABLE_PAGING

    ; Call VA 0x00C00000:
    ;   1st Fetch #PF at CR2=0xC00000, EIP=0xC00000 -> maps PA 0xA0000
    ;   2nd Fetch #PF straddling 0xC00FFE..0xC01002 -> CR2=0xC01000, EIP=0xC00FFE -> maps PA 0xB0000!
    call 0x00C00000

    mov ecx, [pf0_eip]              ; 0x00C00000
    mov edx, [pf1_eip]              ; 0x00C00FFE
    mov esi, [pf1_cr2]              ; 0x00C01000
    mov edi, [pf_cnt]               ; 2
    EXIT_OK

isr_pf:
    push eax
    mov eax, cr2
    cmp eax, 0x00C00000
    je .map0
    ; Page 1 straddle fault!
    mov [pf1_cr2], eax
    mov eax, [esp + 8]              ; saved EIP
    mov [pf1_eip], eax
    mov dword [0x43000 + 1*4], 0x000B0003
    inc dword [pf_cnt]
    jmp .done
.map0:
    mov eax, [esp + 8]              ; saved EIP
    mov [pf0_eip], eax
    mov dword [0x43000 + 0*4], 0x000A0003
    inc dword [pf_cnt]
.done:
    pop eax
    add esp, 4
    iretd

pf0_eip: dd 0
pf1_eip: dd 0
pf1_cr2: dd 0
pf_cnt:  dd 0
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p6_fetch_pf_straddle", asm)
    assert regs["eax"] == 0xCAFEBABE, f"Straddling insn failed: eax=0x{regs['eax']:08x}"
    assert regs["ebx"] == 0x12345678, f"Page 0 code failed: ebx=0x{regs['ebx']:08x}"
    assert regs["ecx"] == 0x00C00000, f"1st fetch #PF EIP mismatch: 0x{regs['ecx']:08x}"
    assert regs["edx"] == 0x00C00FFE, f"Straddle fetch #PF EIP mismatch: 0x{regs['edx']:08x}"
    assert regs["esi"] == 0x00C01000, f"Straddle fetch #PF CR2 mismatch: 0x{regs['esi']:08x}"
    assert regs["edi"] == 2, f"Expected 2 fetch #PFs, got {regs['edi']}"


def test_p7_consecutive_multiuop_atomic_pf():
    """Regression for OoO in_atomic_ret_q leak across back-to-back multi-uop instructions."""
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf

    ; PT3 @ 0x43000 -> VA 0x00C00000 present -> PA 0x70000; VA 0x00C01000 NOT present!
    mov dword [0x40000 + 3*4], 0x00043003
    mov dword [0x43000 + 0*4], 0x00070003
    mov dword [0x43000 + 1*4], 0x00000000

    ENABLE_PAGING

    ; Seed source bytes at 0x70000..0x7000F
    mov dword [0x70000], 0x11223344
    mov dword [0x70004], 0x55667788
    mov dword [0x70008], 0x99AABBCC
    mov dword [0x7000C], 0xDDEEFF00

    ; Back-to-back multi-uop instructions:
    ;   1. REP MOVSB (4 bytes valid)
    ;   2. Immediately followed by MOVSD whose destination crosses into unmapped 0xC01000!
    ;   If in_atomic_ret_q leaked across the 1st multi-uop boundary, #PF would NOT be atomic
    ;   and ESI/EDI would advance or corrupt!
    cld
    mov esi, 0x00C00000
    mov edi, 0x00C00FFC
    mov ecx, 4
    rep movsb                       ; finishes at ESI=0xC00004, EDI=0xC01000, ECX=0!
    movsd                           ; MUST #PF atomically at EDI=0xC01000 with ESI=0xC00004 untouched!
    mov eax, 0xBAD00007
    EXIT_OK

isr_pf:
    mov eax, cr2                    ; MUST be 0x00C01000
    mov ebx, [0x70FFC]              ; MUST be 0x11223344 (from REP MOVSB!)
    ; Verify ESI == 0xC00004, EDI == 0xC01000, ECX == 0 (MOVSD rolled back atomically!)
    mov edx, [esp + 4]              ; faulting EIP
    EXIT_OK
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p7_consec_multiuop_pf", asm)
    assert regs["eax"] == 0x00C01000, f"CR2 mismatch: 0x{regs['eax']:08x}"
    assert regs["ebx"] == 0x11223344, f"Prior REP MOVSB data mismatch: 0x{regs['ebx']:08x}"
    assert regs["esi"] == 0x00C00004, f"ESI corrupted (non-atomic MOVSD): 0x{regs['esi']:08x}"
    assert regs["edi"] == 0x00C01000, f"EDI corrupted (non-atomic MOVSD): 0x{regs['edi']:08x}"
    assert regs["ecx"] == 0, f"ECX mismatch: {regs['ecx']}"


def test_p8_rep_ins_cross_page_dtlb_miss():
    """Verify REP INSW across a 4 KiB page boundary (both cold DTLB miss & RO->RW #PF!) never drops an I/O FIFO word!"""
    asm = PG_HELPERS + r"""
start:
    ENTER_PM32_AND_INIT_PT
    SET_IDT 14, isr_pf

    ; Map VA 0x00D00000 -> PA 0x00080000 (P|RW), VA 0x00D01000 -> PA 0x00081000 (P|RW, cold DTLB!),
    ; and VA 0x00D02000 -> PA 0x00082000 (P ONLY = read-only, will #PF with CR0.WP=1 -> handler makes writable!)
    mov dword [0x40000 + 3*4], 0x45003
    mov edi, 0x45000
    xor eax, eax
    mov ecx, 1024
    cld
    rep stosd
    mov dword [0x45000 + 0x100*4], 0x00080003   ; VA 0xD00000 RW
    mov dword [0x45000 + 0x101*4], 0x00081003   ; VA 0xD01000 RW (cold DTLB!)
    mov dword [0x45000 + 0x102*4], 0x00082001   ; VA 0xD02000 RO (triggers #PF on write!)

    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80010000                          ; CR0.PG=1, CR0.WP=1
    mov cr0, eax
    jmp short .pg_on
.pg_on:

    ; Part 1: REP INSW 8 words across VA 0xD00FF8..0xD01007 (crosses page boundary into cold DTLB 0xD01000!)
    mov dx, 0x0094
    xor eax, eax
    out dx, ax                                  ; reset FIFO counter to 0 (reads 0x1000, 0x1001, ..., 0x1007)
    mov edi, 0x00D00FF8
    mov ecx, 8
    cld
    rep insw                                    ; MUST NOT drop word #4 on 0xD01000 DTLB miss!

    ; Part 2: REP INSW 6 words across VA 0xD01FFC..0xD02007 (crosses into RO page 0xD02000 -> #PF!)
    ; #PF handler flips PTE RW=1, INVLPG, IRETD -> resumes REP INSW at VA 0xD02000 with ZERO dropped words!
    mov edi, 0x00D01FFC
    mov ecx, 6
    rep insw                                    ; reads 0x1008..0x100D (0x100A hits #PF before IN!)

    ; Verify every single word 0x1000..0x100D landed intact with 0 gaps!
    mov esi, 0x00D00FF8
    mov ebx, 0x1000
    mov ecx, 8
.chk1:
    movzx eax, word [esi]
    cmp eax, ebx
    jne .fail
    add esi, 2
    inc ebx
    dec ecx
    jnz .chk1

    mov esi, 0x00D01FFC
    mov ecx, 6
.chk2:
    movzx eax, word [esi]
    cmp eax, ebx
    jne .fail
    add esi, 2
    inc ebx
    dec ecx
    jnz .chk2

    mov eax, [pf_cnt]                           ; MUST be 1
    mov edx, 0xAAAA0008
    EXIT_OK
.fail:
    mov edx, 0xBAD00008
    EXIT_OK

isr_pf:
    push eax
    mov eax, cr2
    cmp eax, 0x00D02000
    jne .pf_bad
    or dword [0x45000 + 0x102*4], 2             ; make VA 0xD02000 writable!
    invlpg [0x00D02000]
    inc dword [pf_cnt]
    pop eax
    add esp, 4                                  ; drop #PF error code
    iretd
.pf_bad:
    mov edx, 0xBAD000EE
    EXIT_OK

pf_cnt: dd 0
STD_GDT_DATA
"""
    regs, _, _ = assemble_and_run("p8_rep_ins_cross_page", asm)
    assert regs["edx"] == 0xAAAA0008, (
        f"REP INSW cross-page DTLB/#PF failed: edx=0x{regs['edx']:08x} eax=0x{regs['eax']:08x} ebx=0x{regs['ebx']:08x}"
    )
    assert regs["eax"] == 1, f"Expected 1 #PF on RO page, got {regs['eax']}"


TESTS = [
    ("P1_enable_pg_remap_invlpg_alias", test_p1_enable_pg_remap_invlpg_alias),
    ("P2_demand_paging_pf_and_cr2",     test_p2_demand_paging_pf_and_cr2),
    ("P3_cow_cr0_wp_and_ring3_us",      test_p3_cow_cr0_wp_and_ring3_us),
    ("P4_cross_page_noncontig_atomic",  test_p4_cross_page_noncontig_atomic),
    ("P5_cr4_pse_4mb_superpage",        test_p5_cr4_pse_4mb_superpage),
    ("P6_fetch_pf_and_straddle_fetch",  test_p6_fetch_pf_and_straddle_fetch),
    ("P7_consecutive_multiuop_atomic_pf", test_p7_consecutive_multiuop_atomic_pf),
    ("P8_rep_ins_cross_page_dtlb_miss", test_p8_rep_ins_cross_page_dtlb_miss),
]


def main():
    passed = 0
    for name, fn in TESTS:
        try:
            fn()
            print(f"  PASS  {name}")
            passed += 1
        except Exception as e:
            print(f"  FAIL  {name}: {e}")
    print(f"\n=== M1.3 Paging MMU Integration Suite: {passed}/{len(TESTS)} PASSED ===")
    sys.exit(0 if passed == len(TESTS) else 1)


if __name__ == "__main__":
    main()
