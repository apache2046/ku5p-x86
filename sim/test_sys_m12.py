#!/usr/bin/env python3
"""Milestone M1.2 System & Protected-Mode End-to-End Integration Test Suite.

Exercises real multi-instruction BIOS / DOS / Win98 system flows in `sim/tb_k62 --sys-mode`:
  1. T1_real_to_pm32_and_tables : 16-bit Real Mode -> LGDT/LIDT/LMSW -> FAR JMP -> 32-bit PM + SGDT/SIDT/SMSW/LAR/LSL/VERR/VERW
  2. T2_exc_de_ud_atomic        : #DE (DIV 0, IDIV overflow w/ atomic EAX/EDX preservation) & #UD (UD2, invalid LEA reg)
  3. T3_lazy_fpu_nm_fsave_frstor: Full Win98 VMM32 lazy FPU context switch (FNSAVE 108B -> clobber -> CR0.TS -> #NM -> CLTS -> FRSTOR -> retry!)
  4. T4_cpuid_rdtsc             : CPUID leaf 0/1 + monotonic 64-bit RDTSC
  5. T5_hlt_irq_and_nmi_wakeup  : Wakeable HLT via maskable ext_intr (IF=1), masked IRQ ignored during CLI+HLT, NMI wakes CLI+HLT
  6. T6_sti_and_mov_ss_shadow   : 1-instruction interrupt shadow after STI and MOV SS (next insn must complete before IRQ fires!)
  7. T7_a20m_masking            : Dynamic A20M toggling (bit 20 aliasing vs distinct 1 MiB+ physical memory)
  8. T8_ring3_iopb_ins_outs     : LTR + TSS IOPB + Ring 3 IRETD + allowed OUTSD/INSD round-trip + denied port #GP(0) w/ ring-0 stack switch
"""
import os
import re
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")


def assemble_and_run(name, asm_src, load=0x1000, entry=0x1000, esp=0x7000, mode16=True, dump_mem=None):
    with tempfile.TemporaryDirectory() as td:
        asm_p = os.path.join(td, f"{name}.asm")
        bin_p = os.path.join(td, f"{name}.bin")
        with open(asm_p, "w") as f:
            f.write(asm_src)
        r_asm = subprocess.run(["nasm", "-f", "bin", asm_p, "-o", bin_p], capture_output=True, text=True)
        if r_asm.returncode != 0:
            raise RuntimeError(f"nasm failed for {name}:\n{r_asm.stderr}")
        cmd = [
            TB, "--sys-mode",
            "--bin", bin_p,
            "--load", f"{load:x}",
            "--entry", f"{entry:x}",
            "--esp", f"{esp:x}",
            "--ddr-lat", "4",
            "--max-cycles", "200000",
        ]
        if mode16:
            cmd.append("--mode16")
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
        sys_st = {}
        m = re.search(r"SYS\s+(.*)", out)
        if m:
            for tok in m.group(1).split():
                k, v = tok.split("=")
                sys_st[k] = v
        mem_bytes = b""
        m = re.search(r"MEM\s+[0-9a-fA-F]+:\s*(.*)", out)
        if m:
            mem_bytes = bytes(int(x, 16) for x in m.group(1).split())
        return regs, sys_st, mem_bytes, out


# Shared 16-bit Real Mode -> 32-bit PM bootstrap helper (matches real x86 reset!)
PM_GDT_IDT_HELPERS = r"""
BITS 16
ORG 0x1000

%macro EXIT_OK 0
    out 0xF4, al
    hlt
%endmacro

; Install 32-bit interrupt gate (DPL=0, present) in IDT at 0x20000 for vector %1 -> %2
%macro SET_IDT 2
    mov eax, %2
    mov word [0x20000 + (%1)*8 + 0], ax
    mov word [0x20000 + (%1)*8 + 2], 0x0008
    mov word [0x20000 + (%1)*8 + 4], 0x8E00
    shr eax, 16
    mov word [0x20000 + (%1)*8 + 6], ax
%endmacro

%macro ENTER_PM32 0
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
%endmacro

%macro STD_GDT_DATA 0
align 8
gdt_table:
    dq 0x0000000000000000       ; 0x00: null
    dq 0x00CF9A000000FFFF       ; 0x08: ring0 32-bit code 4GB
    dq 0x00CF92000000FFFF       ; 0x10: ring0 32-bit data 4GB
    dq 0x00CFFA000000FFFF       ; 0x18: ring3 32-bit code 4GB
    dq 0x00CFF2000000FFFF       ; 0x20: ring3 32-bit data 4GB
    dq 0x0000890210000107       ; 0x28: 32-bit available TSS @ 0x21000, limit 0x107
gdt_end:
gdt_ptr:
    dw gdt_end - gdt_table - 1
    dd gdt_table
idt_ptr:
    dw 256*8 - 1
    dd 0x00020000
%endmacro
"""


def test_1_real_to_pm32_and_tables():
    asm = r"""
BITS 16
ORG 0x1000
start16:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    o32 lgdt [gdt_ptr]
    o32 lidt [idt_ptr]
    smsw ax
    or ax, 1
    lmsw ax
    jmp dword 0x0008:pm32_entry

BITS 32
pm32_entry:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x28000

    ; Verify SGDT / SIDT into 0x30000 / 0x30010
    sgdt [0x30000]
    sidt [0x30010]

    ; Verify SMSW, LAR, LSL, VERR, VERW
    smsw eax
    and eax, 1              ; bit 0 = PE == 1

    mov bx, 0x0010
    lar ecx, ebx            ; access/flags of 0x10 data seg
    lsl edx, ebx            ; 4GB limit = 0xFFFFFFFF

    verr bx
    setz bl                 ; 1 if readable
    movzx ebx, bl
    mov si, 0x0008
    verw si                 ; code seg NOT writable -> ZF=0
    setnz bh
    shl bh, 1
    or bl, bh
    and ebx, 0xFF           ; ebx == 3 if VERR(data)=1 && VERW(code)=0

    mov edi, 0x12345678
    out 0xF4, al
    hlt

align 8
gdt_table:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdt_end:
gdt_ptr:
    dw gdt_end - gdt_table - 1
    dd gdt_table
idt_ptr:
    dw 0x07FF
    dd 0x00020000
"""
    regs, sys_st, mem, _ = assemble_and_run(
        "t1_rm_pm32", asm, load=0x1000, entry=0x1000, esp=0x7000, mode16=True, dump_mem=(0x30000, 24)
    )
    assert regs["eax"] == 1, f"PE not set: {regs}"
    assert regs["edx"] == 0xFFFFFFFF, f"LSL 4GB mismatch: 0x{regs['edx']:x}"
    assert (regs["ecx"] & 0x00F0FF00) == 0x00C09300, f"LAR mismatch: 0x{regs['ecx']:08x}"
    assert regs["ebx"] == 3, f"VERR/VERW mismatch: {regs['ebx']}"
    assert regs["edi"] == 0x12345678
    sgdt_lim, sgdt_base = struct.unpack("<HI", mem[0:6])
    sidt_lim, sidt_base = struct.unpack("<HI", mem[16:22])
    assert sgdt_lim == 23, f"SGDT limit mismatch: {sgdt_lim}"
    assert sidt_lim == 0x07FF and sidt_base == 0x20000, f"SIDT mismatch: {sidt_lim:x}/{sidt_base:x}"


def test_2_exc_de_ud_atomic():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    SET_IDT 0, isr_de
    SET_IDT 6, isr_ud
    xor ebx, ebx            ; bitmask of caught exceptions

    ; 1. DIV by zero (must NOT clobber EAX/EDX!)
    mov eax, 0xCAFE1234
    mov edx, 0x00005678
    xor ecx, ecx
    div ecx                 ; 2 bytes: F7 F1 -> #DE
    cmp eax, 0xCAFE1234
    jne fail
    cmp edx, 0x00005678
    jne fail
    or ebx, 0x01

    ; 2. IDIV signed overflow: 0x80000000 / -1 -> #DE, EAX/EDX preserved!
    mov eax, 0x80000000
    cdq                     ; edx = 0xFFFFFFFF
    mov ecx, -1
    idiv ecx                ; 2 bytes: F7 F9 -> #DE
    cmp eax, 0x80000000
    jne fail
    cmp edx, 0xFFFFFFFF
    jne fail
    or ebx, 0x02

    ; 3. UD2 (0F 0B) -> #UD
    db 0x0F, 0x0B           ; 2 bytes -> #UD
    or ebx, 0x04

    ; 4. Invalid LEA reg, reg (8D C1) -> #UD
    db 0x8D, 0xC1           ; 2 bytes -> #UD
    or ebx, 0x08

    mov eax, [de_cnt]
    mov edx, [ud_cnt]
    EXIT_OK

fail:
    mov ebx, 0xDEAD0000
    EXIT_OK

isr_de:
    inc dword [de_cnt]
    add dword [esp], 2      ; skip 2-byte F7 F1 / F7 F9
    iretd

isr_ud:
    inc dword [ud_cnt]
    add dword [esp], 2      ; skip 2-byte UD2 / LEA reg
    iretd

de_cnt: dd 0
ud_cnt: dd 0
STD_GDT_DATA
"""
    regs, _, _, _ = assemble_and_run("t2_de_ud", asm)
    assert regs["ebx"] == 0x0F, f"Exception flow failed: ebx=0x{regs['ebx']:x}"
    assert regs["eax"] == 2, f"Expected 2 #DE traps, got {regs['eax']}"
    assert regs["edx"] == 2, f"Expected 2 #UD traps, got {regs['edx']}"


def test_3_lazy_fpu_nm_fsave_frstor():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    SET_IDT 7, isr_nm

    ; Task A initializes x87, sets custom FPCW, pushes 4 distinct doubles onto stack
    fninit
    fldcw [cw_custom]
    fld qword [val_a0]      ; 1.5
    fld qword [val_a1]      ; 2.25
    fld qword [val_a2]      ; 3.75
    fld qword [val_a3]      ; 7.125  -> ST0=7.125, ST1=3.75, ST2=2.25, ST3=1.5

    ; Save Task A full x87 context (108 bytes) via FNSAVE (also resets FPU!)
    fnsave [fpu_save_buf]

    ; Task B clobbers x87 stack completely with garbage
    fld qword [val_b0]      ; 999.0
    fld qword [val_b1]      ; -42.5
    fld qword [val_b2]      ; 12345.0

    ; OS switches back to Task A with CR0.TS=1 (lazy FPU switching!)
    mov eax, cr0
    or  eax, 8              ; CR0.TS = 1
    mov cr0, eax

    ; Task A runs x87 instruction -> MUST trap #NM, handler clears TS & FRSTORs buf, retries!
    faddp st1, st0          ; ST0 = 7.125 + 3.75 = 10.875; stack now [10.875, 2.25, 1.5]
    fstp qword [out_res + 0]
    fstp qword [out_res + 8]
    fstp qword [out_res + 16]
    fnstcw [out_cw]

    mov eax, [nm_cnt]
    movzx ebx, word [out_cw]
    mov ecx, cr0
    EXIT_OK

isr_nm:
    inc dword [nm_cnt]
    clts
    frstor [fpu_save_buf]
    iretd

align 8
val_a0: dq 1.5
val_a1: dq 2.25
val_a2: dq 3.75
val_a3: dq 7.125
val_b0: dq 999.0
val_b1: dq -42.5
val_b2: dq 12345.0
cw_custom: dw 0x027F
out_cw:    dw 0
nm_cnt:    dd 0
align 16
out_res:   times 3 dq 0
fpu_save_buf: times 128 db 0
STD_GDT_DATA
"""
    # Note: out_res is inside loaded binary, let's place out_res at fixed 0x30000 for clean dump!
    asm = asm.replace("[out_res + 0]", "[0x30000]").replace("[out_res + 8]", "[0x30008]").replace("[out_res + 16]", "[0x30010]")
    regs, _, mem, _ = assemble_and_run("t3_lazy_fpu", asm, dump_mem=(0x30000, 24))
    d0, d1, d2 = struct.unpack("<ddd", mem[0:24])
    assert regs["eax"] == 1, f"Expected 1 #NM trap, got {regs['eax']}"
    assert regs["ebx"] == 0x027F, f"Restored FPCW mismatch: 0x{regs['ebx']:04x}"
    assert (regs["ecx"] & 8) == 0, f"CR0.TS should be cleared by CLTS: 0x{regs['ecx']:x}"
    assert (d0, d1, d2) == (10.875, 2.25, 1.5), f"Restored x87 stack mismatch: {(d0, d1, d2)}"


def test_4_cpuid_rdtsc():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    xor eax, eax
    cpuid
    mov [0x30000], ebx      ; "Genu"
    mov [0x30004], edx      ; "ineI"
    mov [0x30008], ecx      ; "ntel"
    mov [0x3000C], eax      ; max leaf >= 1

    mov eax, 1
    cpuid
    mov [0x30010], eax      ; family/model
    mov [0x30014], edx      ; feature flags (FPU|TSC|...)

    rdtsc
    mov esi, eax
    mov ecx, 20
.spin:
    dec ecx
    jnz .spin
    rdtsc
    sub eax, esi            ; delta cycles > 20
    mov ebx, eax
    EXIT_OK
STD_GDT_DATA
"""
    regs, _, mem, _ = assemble_and_run("t4_cpuid_rdtsc", asm, dump_mem=(0x30000, 24))
    vendor = mem[0:12]
    max_leaf, sig, feat = struct.unpack("<III", mem[12:24])
    assert vendor in (b"GenuineIntel", b"AuthenticAMD"), f"Unexpected CPUID vendor: {vendor!r}"
    assert max_leaf >= 1, f"CPUID max_leaf={max_leaf}"
    assert (feat & 0x11) == 0x11, f"CPUID FPU+TSC bits missing: 0x{feat:08x}"
    assert 20 <= regs["ebx"] < 10000, f"RDTSC delta out of range: {regs['ebx']}"


def test_5_hlt_irq_and_nmi_wakeup():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    SET_IDT 0x02, isr_nmi
    SET_IDT 0x20, isr_irq20
    SET_IDT 0x21, isr_irq21

    ; Phase 1: Arm IRQ 0x20 in 16 cycles, STI + HLT -> IRQ 0x20 wakes HLT!
    mov al, 16
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti
    hlt
    ; Must reach here AFTER isr_irq20 ran!
    mov eax, [log_seq]
    shl eax, 8
    or  eax, 0xAA
    mov [log_seq], eax

    ; Phase 2: CLI, arm IRQ 0x21 (in 4 cycles) AND NMI (in 24 cycles), then HLT!
    ; IRQ 0x21 MUST NOT wake HLT (IF=0); NMI MUST wake HLT!
    cli
    mov al, 4
    out 0xF3, al
    mov al, 0x21
    out 0xF0, al
    mov al, 24
    out 0xF3, al
    mov al, 1
    out 0xF1, al
    hlt
    ; Now after NMI returned (with IF=0 still), IRQ 0x21 must still NOT have fired yet!
    mov ebx, [irq21_cnt]    ; MUST be 0 here!

    ; Phase 3: STI -> pending IRQ 0x21 must now fire immediately!
    sti
    nop
    nop
    nop
    mov ecx, [irq21_cnt]    ; MUST be 1 here!
    mov edx, [nmi_cnt]      ; MUST be 1
    mov eax, [log_seq]      ; 0x20_AA_02_21
    EXIT_OK

isr_irq20:
    mov eax, [log_seq]
    shl eax, 8
    or  eax, 0x20
    mov [log_seq], eax
    iretd

isr_nmi:
    inc dword [nmi_cnt]
    mov eax, [log_seq]
    shl eax, 8
    or  eax, 0x02
    mov [log_seq], eax
    iretd

isr_irq21:
    inc dword [irq21_cnt]
    mov eax, [log_seq]
    shl eax, 8
    or  eax, 0x21
    mov [log_seq], eax
    iretd

log_seq:   dd 0
nmi_cnt:   dd 0
irq21_cnt: dd 0
STD_GDT_DATA
"""
    regs, _, _, _ = assemble_and_run("t5_hlt_irq_nmi", asm)
    assert regs["ebx"] == 0, f"Masked IRQ 0x21 fired while IF=0: ebx={regs['ebx']}"
    assert regs["ecx"] == 1, f"Pending IRQ 0x21 did not fire after STI: ecx={regs['ecx']}"
    assert regs["edx"] == 1, f"NMI count mismatch: edx={regs['edx']}"
    assert regs["eax"] == 0x20AA0221, f"Event ordering mismatch: got 0x{regs['eax']:08x}, exp 0x20AA0221"


def test_6_sti_and_mov_ss_shadow():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    SET_IDT 0x22, isr_sti
    SET_IDT 0x23, isr_ss

    ; --- Part A: STI 1-instruction shadow ---
    ; Assert ext_intr while IF=0 so it is ALREADY asserted before STI executes!
    cli
    mov al, 1
    out 0xF3, al
    mov al, 0x22
    out 0xF0, al
    nop
    nop
    nop
    nop
    xor eax, eax
    sti
    mov eax, 0xCAFEBABE     ; MUST execute BEFORE IRQ 0x22 is taken!
    nop
    nop

    ; --- Part B: MOV SS 1-instruction shadow ---
    ; Switch to a fresh stack pointer right after MOV SS while an IRQ arrives right after OUT!
    ; Even cleaner: keep IF=0 during arm, wait until ext_intr=1, then:
    ;   STI ; MOV SS, BX ; MOV ESP, 0x29000
    ; Because STI shadows MOV SS, and MOV SS shadows MOV ESP, IRQ 0x23 MUST see ESP==0x29000!
    cli
    mov al, 1
    out 0xF3, al
    mov al, 0x23
    out 0xF0, al
    nop
    nop
    nop
    nop
    mov bx, 0x0010
    sti
    mov ss, bx
    mov esp, 0x00029000     ; MUST complete BEFORE IRQ 0x23 pushes frame onto new stack!
    nop
    nop

    mov eax, [sti_seen_eax]
    mov ebx, [ss_seen_esp]
    mov ecx, [sti_fired]
    mov edx, [ss_fired]
    EXIT_OK

isr_sti:
    mov [sti_seen_eax], eax
    inc dword [sti_fired]
    iretd

isr_ss:
    ; On entry, interrupt frame (EFLAGS, CS, EIP = 12 bytes) was pushed onto ESP -> ESP == 0x29000 - 12!
    mov [ss_seen_esp], esp
    inc dword [ss_fired]
    iretd

sti_seen_eax: dd 0
ss_seen_esp:  dd 0
sti_fired:    dd 0
ss_fired:     dd 0
STD_GDT_DATA
"""
    regs, _, _, _ = assemble_and_run("t6_irq_shadow", asm)
    assert regs["ecx"] == 1 and regs["edx"] == 1, f"IRQs did not fire: {regs}"
    assert regs["eax"] == 0xCAFEBABE, f"STI shadow broken! ISR saw eax=0x{regs['eax']:08x}"
    assert regs["ebx"] == 0x00029000 - 12, f"MOV SS shadow broken! ISR saw esp=0x{regs['ebx']:08x} (exp 0x28FF4)"


def test_7_a20m_masking():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    ; With A20M=0, 0x030000 and 0x130000 are distinct physical addresses
    mov al, 0
    out 0xF2, al
    mov dword [0x00030000], 0x11223344
    mov dword [0x00130000], 0xAABBCCDD
    mov esi, [0x00030000]   ; 0x11223344
    mov ebx, [0x00130000]   ; 0xAABBCCDD

    ; Enable A20M=1 -> bit 20 forced 0, so 0x130000 aliases to 0x030000!
    mov al, 1
    out 0xF2, al
    mov dword [0x00130000], 0x55667788
    mov ecx, [0x00030000]   ; MUST be 0x55667788!

    ; Disable A20M=0 -> 0x130000 must STILL contain 0xAABBCCDD!
    mov al, 0
    out 0xF2, al
    mov edx, [0x00130000]   ; MUST be 0xAABBCCDD!
    mov eax, esi
    EXIT_OK
STD_GDT_DATA
"""
    regs, _, _, _ = assemble_and_run("t7_a20m", asm)
    assert regs["eax"] == 0x11223344, f"A20M=0 low mismatch: 0x{regs['eax']:x}"
    assert regs["ebx"] == 0xAABBCCDD, f"A20M=0 high mismatch: 0x{regs['ebx']:x}"
    assert regs["ecx"] == 0x55667788, f"A20M=1 alias mismatch: 0x{regs['ecx']:x}"
    assert regs["edx"] == 0xAABBCCDD, f"A20M=0 restore mismatch: 0x{regs['edx']:x}"


def test_8_ring3_iopb_ins_outs():
    asm = PM_GDT_IDT_HELPERS + r"""
start:
    ENTER_PM32
    SET_IDT 13, isr_gp

    ; Initialize 32-bit TSS at 0x21000 (limit 0x107 -> IOPB at offset 0x68, 160 bytes)
    ; Zero TSS + fill IOPB with 0xFF (all ports denied by default)
    mov edi, 0x21000
    mov ecx, 0x68/4
    xor eax, eax
    rep stosd
    mov dword [0x21000 + 4], 0x00027000  ; ESP0
    mov word  [0x21000 + 8], 0x0010      ; SS0
    mov word  [0x21000 + 0x66], 0x0068   ; iomap_base = 0x68

    mov edi, 0x21068
    mov ecx, 0xA0
    mov al, 0xFF
    rep stosb
    ; Allow ports 0x80..0x83 (byte offset 0x80/8 = 0x10 -> clear bits 0..3 -> 0xF0!)
    ; Deny port 0x84 (bit 4 stays 1!)
    mov byte [0x21068 + 0x10], 0xF0

    mov ax, 0x0028
    ltr ax

    ; Prepare source dword at 0x30000 (writable by ring 3 because 4GB ring3 data seg)
    mov dword [0x30000], 0xDEADBEEF
    mov dword [0x30004], 0x00000000

    ; Drop to Ring 3 via IRETD (IOPL=0, IF=0)
    push dword 0x0023       ; Ring 3 SS
    push dword 0x0002B000   ; Ring 3 ESP
    push dword 0x00000002   ; EFLAGS (IOPL=0, IF=0)
    push dword 0x001B       ; Ring 3 CS
    push dword ring3_entry  ; EIP
    iretd

ring3_entry:
    mov ax, 0x0023
    mov ds, ax
    mov es, ax

    ; 1. Allowed port 0x80 via OUTSD + INSD! (IOPB bits 0..3 == 0)
    cld
    mov dx, 0x0080
    mov esi, 0x30000
    outsd                   ; writes 0xDEADBEEF to ports 0x80..0x83
    mov edi, 0x30004
    insd                    ; reads 0xDEADBEEF back from ports 0x80..0x83 into [0x30004]

    ; 2. Denied port 0x84 -> MUST raise #GP(0) and transition back to Ring 0 isr_gp!
    mov dx, 0x0084
    in al, dx               ; #GP(0)!
    ; Should NEVER execute here (isr_gp exits cleanly!)
    mov ebx, 0xBAD00000
    jmp $

isr_gp:
    ; Entered in Ring 0 with ESP0=0x27000 minus 24 bytes (SS, ESP, EFLAGS, CS, EIP, errcode)
    mov eax, [0x30004]      ; MUST be 0xDEADBEEF (from Ring 3 OUTSD/INSD!)
    mov ebx, [esp]          ; error code == 0
    mov ecx, [esp + 8]      ; saved Ring 3 CS == 0x1B
    mov edx, esp            ; MUST be 0x27000 - 24 = 0x26FE8
    EXIT_OK
STD_GDT_DATA
"""
    regs, sys_st, _, _ = assemble_and_run("t8_ring3_iopb", asm)
    assert regs["eax"] == 0xDEADBEEF, f"Ring 3 OUTSD/INSD round-trip failed: 0x{regs['eax']:08x}"
    assert regs["ebx"] == 0, f"#GP error code mismatch: 0x{regs['ebx']:x}"
    assert (regs["ecx"] & 0xFFFF) == 0x001B, f"Saved Ring 3 CS mismatch: 0x{regs['ecx']:x}"
    assert regs["edx"] == 0x27000 - 24, f"Ring 0 TSS ESP0 switch mismatch: 0x{regs['edx']:x}"
    assert sys_st.get("cpl") == "0", f"Should be back at CPL=0: {sys_st}"


TESTS = [
    ("T1_real_to_pm32_and_tables", test_1_real_to_pm32_and_tables),
    ("T2_exc_de_ud_atomic", test_2_exc_de_ud_atomic),
    ("T3_lazy_fpu_nm_fsave_frstor", test_3_lazy_fpu_nm_fsave_frstor),
    ("T4_cpuid_rdtsc", test_4_cpuid_rdtsc),
    ("T5_hlt_irq_and_nmi_wakeup", test_5_hlt_irq_and_nmi_wakeup),
    ("T6_sti_and_mov_ss_shadow", test_6_sti_and_mov_ss_shadow),
    ("T7_a20m_masking", test_7_a20m_masking),
    ("T8_ring3_iopb_ins_outs", test_8_ring3_iopb_ins_outs),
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
    print(f"\n=== M1.2 System Integration Suite: {passed}/{len(TESTS)} PASSED ===")
    sys.exit(0 if passed == len(TESTS) else 1)


if __name__ == "__main__":
    main()
