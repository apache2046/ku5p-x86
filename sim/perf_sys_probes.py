#!/usr/bin/env python3
"""
perf_sys_probes.py — System-Mode, Paging MMU & OS Context-Switch Performance Probes

Tracks microarchitectural performance of OS/Windows 98/Game hot paths:
  1. s_dtlb_hit_4k   : 4 KiB Paging active, L1D loads hitting D-TLB (verifies 0-cyc overhead)
  2. s_dtlb_miss_ptw : 4 KiB Paging active, 64-page stride forcing 2-level L1D PTW misses
  3. s_pse_4m_stride : CR4.PSE 4 MiB superpage on same 64-page stride (quantifies PSE gain)
  4. s_pm_int_iret   : Protected-Mode 32-bit INT -> IRETD trap/return latency
  5. s_fnsave_frstor : Full 108-byte FNSAVE + FRSTOR lazy-FPU context-switch latency
"""
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")

# Shared 16-bit RM -> 32-bit Flat PM bootstrap (load @ 0x10000, entry @ 0x10000)
# Sets up GDT (0x08=Code32, 0x10=Data32), IDT @ 0x14000, jumps to pm32_entry!
PM_HEADER = r"""
BITS 16
ORG 0x1000
_start16:
    cli
    xor ax, ax
    mov ds, ax
    lgdt [gdtr]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp dword 0x08:pm32_entry

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF   ; 0x08: 32-bit flat code, DPL0
    dq 0x00CF92000000FFFF   ; 0x10: 32-bit flat data, DPL0
gdtr:
    dw $ - gdt - 1
    dd gdt

BITS 32
pm32_entry:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x00090000
"""

# Helper to build 4 MiB identity-mapped 4 KiB page tables:
#   PD  @ 0x20000 (1 PDE pointing to PT0 @ 0x21000)
#   PT0 @ 0x21000 (1024 PTEs identity-mapping 0x000000..0x3FFFFF)
SETUP_PAGING_4K = r"""
    mov edi, 0x20000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [0x20000], 0x00021007   ; PDE[0] -> PT0 (P|RW|US)
    mov edi, 0x21000
    mov eax, 0x00000007               ; phys 0, P|RW|US
    mov ecx, 1024
.mkpt:
    stosd
    add eax, 0x1000
    loop .mkpt
    mov eax, 0x20000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80000000
    mov cr0, eax
    jmp .pg_flush
.pg_flush:
"""

# Helper to build 4 MiB identity-mapped CR4.PSE superpage @ PD 0x20000
SETUP_PAGING_4M = r"""
    mov edi, 0x20000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x20000], 0x00000087   ; PDE[0] = 4 MiB superpage phys 0 (PS|US|RW|P)
    mov eax, cr4
    or eax, 0x10                      ; CR4.PSE = 1
    mov cr4, eax
    mov eax, 0x20000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80000000
    mov cr0, eax
    jmp .pse_flush
.pse_flush:
"""

PROBES = [
    ("s_dtlb_hit_4k", 1000, "cyc/ld", PM_HEADER + SETUP_PAGING_4K + r"""
    ; Warm 1 page @ 0x40000, then measure 1000 L1D loads via RDTSC
    mov edi, 0x40000
    mov dword [edi], 0x12345678
    mov eax, [edi]
    rdtsc
    mov esi, eax            ; start_tsc
    mov ecx, 250
    xor ebx, ebx
.lp:
    add ebx, [edi]
    add ebx, [edi]
    add ebx, [edi]
    add ebx, [edi]
    dec ecx
    jnz .lp
    rdtsc
    sub eax, esi            ; elapsed cycles in EAX
    out 0xF4, al
    hlt
"""),
    ("s_dtlb_miss_ptw", 256, "cyc/walk", PM_HEADER + SETUP_PAGING_4K + r"""
    ; Touch 64 distinct 4 KiB pages (0x100000..0x13F000) to warm RAM/L1D,
    ; then stride across all 64 pages 4 times (= 256 guaranteed 32-entry D-TLB misses!)
    mov edi, 0x100000
    mov ecx, 64
.warm:
    mov dword [edi], ecx
    add edi, 0x1000
    dec ecx
    jnz .warm
    rdtsc
    mov esi, eax
    mov edx, 4
    xor ebx, ebx
.outer:
    mov edi, 0x100000
    mov ecx, 64
.inner:
    add ebx, [edi]
    add edi, 0x1000
    dec ecx
    jnz .inner
    dec edx
    jnz .outer
    rdtsc
    sub eax, esi
    out 0xF4, al
    hlt
"""),
    ("s_pse_4m_stride", 256, "cyc/ld", PM_HEADER + SETUP_PAGING_4M + r"""
    ; Same 64-page x 4 stride under CR4.PSE 4 MiB superpage (100% D-TLB hits!)
    mov edi, 0x100000
    mov ecx, 64
.warm:
    mov dword [edi], ecx
    add edi, 0x1000
    dec ecx
    jnz .warm
    rdtsc
    mov esi, eax
    mov edx, 4
    xor ebx, ebx
.outer:
    mov edi, 0x100000
    mov ecx, 64
.inner:
    add ebx, [edi]
    add edi, 0x1000
    dec ecx
    jnz .inner
    dec edx
    jnz .outer
    rdtsc
    sub eax, esi
    out 0xF4, al
    hlt
"""),
    ("s_pm_int_iret", 100, "cyc/trap", PM_HEADER + r"""
    ; Build IDT @ 0x14000 with gate 0x40 -> isr40 (32-bit interrupt gate)
    mov edi, 0x14000
    xor eax, eax
    mov ecx, 512
    rep stosd
    mov eax, isr40
    mov [0x14000 + 0x40*8 + 0], ax
    mov word [0x14000 + 0x40*8 + 2], 0x0008
    mov word [0x14000 + 0x40*8 + 4], 0x8E00
    shr eax, 16
    mov [0x14000 + 0x40*8 + 6], ax
    lidt [idtr]
    int 0x40                ; warm I-cache
    rdtsc
    mov esi, eax
    mov ecx, 100
.lp:
    int 0x40
    dec ecx
    jnz .lp
    rdtsc
    sub eax, esi
    out 0xF4, al
    hlt
align 8
idtr:
    dw 0x07FF
    dd 0x00014000
isr40:
    inc ebx
    iretd
"""),
    ("s_fnsave_frstor", 100, "cyc/pair", PM_HEADER + r"""
    fninit
    fld1
    fldpi
    mov edi, 0x30000
    fnsave [edi]
    frstor [edi]
    rdtsc
    mov esi, eax
    mov ecx, 100
.lp:
    fnsave [edi]
    frstor [edi]
    dec ecx
    jnz .lp
    rdtsc
    sub eax, esi
    mov ebx, ecx
    out 0xF4, al
    hlt
"""),
    ("s_cmpxchg8b_lock", 200, "cyc/op", PM_HEADER + r"""
    ; Measures Win98 VMM32/CONFIGMG 64-bit atomic CMPXCHG8B (alternating match & mismatch)
    mov edi, 0x31000
    mov dword [edi + 0], 0x11223344
    mov dword [edi + 4], 0x55667788
    mov ebx, 0x11223344
    mov ecx, 0x55667788
    ; Warm cache
    mov eax, ebx
    mov edx, ecx
    cmpxchg8b [edi]
    rdtsc
    mov ebp, eax
    mov esi, 100
.lp:
    ; Match: [edi] == EDX:EAX -> writes ECX:EBX
    mov eax, ebx
    mov edx, ecx
    cmpxchg8b [edi]
    ; Mismatch: EDX:EAX != [edi] -> reloads EDX:EAX from [edi]
    xor eax, eax
    cmpxchg8b [edi]
    dec esi
    jnz .lp
    rdtsc
    sub eax, ebp
    out 0xF4, al
    hlt
"""),
    ("s_v86_reflect_int", 50, "cyc/v86", PM_HEADER + r"""
    ; Measures Win98 VMM32 V86-mode trap reflection: V86 INT -> Ring0 #GP(0) -> IRETD -> V86
    ; Extend GDT with Ring3 code/data + TSS @ 0x22000
    mov edi, 0x21000
    mov dword [edi + 0x00], 0x00000000
    mov dword [edi + 0x04], 0x00000000
    mov dword [edi + 0x08], 0x0000FFFF
    mov dword [edi + 0x0C], 0x00CF9A00  ; 0x08: ring0 code32
    mov dword [edi + 0x10], 0x0000FFFF
    mov dword [edi + 0x14], 0x00CF9200  ; 0x10: ring0 data32
    mov dword [edi + 0x18], 0x20000067  ; 0x18: TSS @ 0x22000, limit 0x67
    mov dword [edi + 0x1C], 0x00008902
    lgdt [v86_gdtr]

    ; Zero TSS @ 0x22000 & set ESP0=0x28000, SS0=0x10
    mov edi, 0x22000
    xor eax, eax
    mov ecx, 26
    rep stosd
    mov dword [0x22004], 0x00028000
    mov word  [0x22008], 0x0010
    mov word  [0x22066], 0x0068
    mov ax, 0x18
    ltr ax

    ; IDT @ 0x14000: vector 13 (#GP) -> isr_v86_gp
    mov edi, 0x14000
    xor eax, eax
    mov ecx, 512
    rep stosd
    mov eax, isr_v86_gp
    mov [0x14000 + 13*8 + 0], ax
    mov word [0x14000 + 13*8 + 2], 0x0008
    mov word [0x14000 + 13*8 + 4], 0x8E00
    shr eax, 16
    mov [0x14000 + 13*8 + 6], ax
    lidt [v86_idtr]

    ; Place V86 code at 0x0000:0x6000: `int 0x21; jmp short 0x6000` (CD 21 EB FC)
    mov dword [0x6000], 0xFCEB21CD
    mov dword [v86_cnt], 50
    rdtsc
    mov [v86_t0], eax

    ; Enter V86 mode (EFLAGS.VM = 0x20002, IOPL=0 -> INT 0x21 traps to #GP(0)!)
    push dword 0x0000   ; GS
    push dword 0x0000   ; FS
    push dword 0x0000   ; DS
    push dword 0x0000   ; ES
    push dword 0x0000   ; SS
    push dword 0x6800   ; ESP
    push dword 0x00020002 ; EFLAGS (VM=1, IOPL=0)
    push dword 0x0000   ; CS
    push dword 0x6000   ; EIP
    iretd

isr_v86_gp:
    mov ax, 0x0010
    mov ds, ax
    add dword [esp + 4], 2          ; advance past `CD 21`
    dec dword [v86_cnt]
    jz .v86_done
    add esp, 4                      ; pop errcode
    iretd
.v86_done:
    rdtsc
    sub eax, [v86_t0]
    out 0xF4, al
    hlt

align 8
v86_gdtr: dw 0x001F
          dd 0x00021000
v86_idtr: dw 0x07FF
          dd 0x00014000
v86_cnt:  dd 0
v86_t0:   dd 0
"""),
]


def run_probe(name, ops, unit, asm_src, ddr_lat=25):
    with tempfile.TemporaryDirectory() as td:
        asm_f = os.path.join(td, f"{name}.asm")
        bin_f = os.path.join(td, f"{name}.bin")
        open(asm_f, "w").write(asm_src)
        r_asm = subprocess.run(["nasm", "-f", "bin", asm_f, "-o", bin_f], capture_output=True, text=True)
        if r_asm.returncode != 0:
            raise RuntimeError(f"nasm failed for {name}:\n{r_asm.stderr}")
        r = subprocess.run([
            TB, "--sys-mode", "--mode16", "--bin", bin_f, "--load", "1000", "--entry", "1000",
            "--ddr-lat", str(ddr_lat), "--max-cycles", "500000"
        ], capture_output=True, text=True)
        m_eax = re.search(r"eax=([0-9a-f]{8})", r.stdout)
        if "STATUS=HALT" not in r.stdout or not m_eax:
            raise RuntimeError(f"System probe {name} failed:\n{r.stdout}\n{r.stderr}")
        cyc = int(m_eax.group(1), 16)
        return {"cycles": cyc, "ops": ops, "val": cyc / float(ops), "unit": unit}


def main():
    lat = int(sys.argv[1]) if len(sys.argv) > 1 else 25
    print(f"=== System-Mode, Paging MMU & OS Context-Switch Perf Probes (ddr_lat={lat}) ===")
    print(f"{'Probe':18s} {'Cycles':>9s} {'Ops':>6s} {'Metric':>18s}")
    print("-" * 56)
    out = {}
    for name, ops, unit, src in PROBES:
        res = run_probe(name, ops, unit, src, lat)
        out[name] = res
        print(f"{name:18s} {res['cycles']:9,d} {ops:6d} {res['val']:8.2f} {unit}")
    if len(sys.argv) > 2:
        json.dump(out, open(sys.argv[2], "w"), indent=2)


if __name__ == "__main__":
    main()
