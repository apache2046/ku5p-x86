#!/usr/bin/env python3
"""Standard x86 / Windows 98 SE OS Compatibility Unit Test Suite (`test_win98_std.py`).

Tests standard Intel IA-32 & Windows 98 / Win32 / KRNL386 / VMM32 architectural mechanisms:
  [W1] Virtual-8086 Mode (EFLAGS.VM=1, IOPL=0): IRETD into V86, real-mode seg arithmetic,
       INT 0x21 -> #GP(0) trap to Ring-0 VMM monitor with 9-dword V86 frame & seg zeroing,
       VMM software emulation + IRETD back into V86!
  [W2] LDT (TI=1) + 32-bit Ring-3->Ring-0 Call Gate (param_count=2 copy & RETF 8) +
       Null-Selector Data Access #GP(0) fault & recovery.
  [W3] Windows Demand-Paged Guard-Page Stack Growth: CALL/PUSH at page boundary triggers #PF
       with exact CR2 and atomic unmodified Ring-3 ESP -> commit page + INVLPG + IRETD retry!
  [W4] Standard IA-32 Memory Bit-Test (BT/BTS/BTR/BTC [mem], reg) with negative signed &
       multi-dword bit offsets (Win98 VMM page bitmap) + BOUND (#BR) + INTO (#OF).
  [W5] 16-bit Protected-Mode (D=0 code + B=0 16-bit stack) KRNL386 Flat-Thunk round-trip
       from 32-bit PM, verifying 16-bit SP wrap preserving ESP[31:16].
"""
import os
import random
import re
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")


def run_asm(name, asm_src, load=0x1000, entry=0x1000, esp=0x7000, mode16=True, dump_mem=None, max_cycles=300000, extra_args=None, sys_mode=True):
    with tempfile.TemporaryDirectory() as td:
        asm_p = os.path.join(td, f"{name}.asm")
        bin_p = os.path.join(td, f"{name}.bin")
        with open(asm_p, "w") as f:
            f.write(asm_src)
        r_asm = subprocess.run(["nasm", "-f", "bin", asm_p, "-o", bin_p], capture_output=True, text=True)
        if r_asm.returncode != 0:
            raise RuntimeError(f"nasm failed for {name}:\n{r_asm.stderr}")
        cmd = [
            TB, *(["--sys-mode"] if sys_mode else []),
            "--bin", bin_p,
            "--load", f"{load:x}",
            "--entry", f"{entry:x}",
            "--esp", f"{esp:x}",
            "--ddr-lat", "4",
            "--max-cycles", str(max_cycles),
        ]
        if mode16:
            cmd.append("--mode16")
        if dump_mem:
            cmd += ["--dump-mem", f"{dump_mem[0]:x}:{dump_mem[1]}"]
        if extra_args:
            cmd += list(extra_args)
        r = subprocess.run(cmd, capture_output=True, text=True)
        out = r.stdout + r.stderr
        if r.returncode != 0 or "STATUS=HALT" not in out:
            raise AssertionError(f"{name} failed (rc={r.returncode}):\n{out}")
        regs = {}
        m = re.search(r"REGS\s+(.*)", out)
        if m:
            for tok in m.group(1).split():
                k, v = tok.split("=")
                regs[k.upper()] = int(v, 16)
        mem = b""
        m = re.search(r"MEM\s+[0-9a-fA-F]+:\s*(.*)", out)
        if m:
            mem = bytes(int(x, 16) for x in m.group(1).split())
        return regs, mem, out


PM32_PROLOG = r"""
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

%macro ENTER_PM32 0
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    lgdt [gdtr]
    mov eax, cr0
    or  eax, 1
    mov cr0, eax
    jmp dword 0x0008:pm32_start
BITS 32
pm32_start:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x0001F000
    ; Zero 256-entry IDT at 0x20000
    mov edi, 0x20000
    xor eax, eax
    mov ecx, 512
    rep stosd
    lidt [idtr]
%endmacro
"""


# ============================================================================
# [W1] Virtual-8086 Mode + Ring-0 VMM #GP Monitor + Emulated INT 21h + IRETD
# ============================================================================
def test_w1_v86_monitor():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Prepare 32-bit TSS at 0x22000 (ESP0=0x28000, SS0=0x0010, IOPB=0x68)
    mov edi, 0x22000
    xor eax, eax
    mov ecx, 32
    rep stosd
    mov dword [0x22004], 0x00028000 ; ESP0
    mov word  [0x22008], 0x0010     ; SS0
    mov word  [0x22066], 0x0068     ; IOPB offset

    mov ax, 0x0028                  ; GDT[5] = TSS
    ltr ax

    ; Install #GP (vector 13) VMM monitor
    SET_IDT 13, vmm_gp_handler

    ; Copy tiny 16-bit V86 program into linear 0x40000 (V86 CS=0x4000, IP=0x0000)
    mov esi, v86_code_src
    mov edi, 0x40000
    mov ecx, v86_code_end - v86_code_src
    rep movsb

    ; Seed V86 data at DS=0x5000, off=0x0010 (linear 0x50010)
    mov word [0x50010], 0x1234
    mov word [0x50012], 0x0000
    mov word [0x50014], 0x0000
    mov dword [0x29000], 0          ; trap counter

    ; Build IRETD frame into V86 mode: GS, FS, DS, ES, SS, ESP, EFLAGS(VM=1, IOPL=0), CS, EIP
    push dword 0x5003               ; GS
    push dword 0x5002               ; FS
    push dword 0x5000               ; DS
    push dword 0x5001               ; ES
    push dword 0x6000               ; SS (linear 0x60000)
    push dword 0x0200               ; SP
    push dword 0x00020202           ; EFLAGS: VM=1, IF=1, IOPL=0
    push dword 0x4000               ; CS
    push dword 0x0000               ; EIP
    iretd

; 16-bit V86 guest payload (copied to 0x4000:0000)
BITS 16
v86_code_src:
    mov ax, [0x0010]                ; reads 0x1234 from DS=0x5000 -> lin 0x50010
    add ax, 0x0005                  ; AX = 0x1239
    push ax                         ; verify V86 SS:SP stack works
    pop bx                          ; BX = 0x1239
    mov [0x0012], bx                ; lin 0x50012 = 0x1239
    int 0x21                        ; IOPL=0 -> #GP(0) into Ring-0 VMM monitor!
    mov [0x0014], ax                ; store VMM-emulated return value (0x9821)
    int 0x20                        ; second #GP(0) tells VMM to finish test
v86_code_end:

BITS 32
vmm_gp_handler:
    ; On #GP from V86, hardware pushed:
    ; [esp+0]=err, [esp+4]=EIP, [esp+8]=CS, [esp+12]=EFLAGS,
    ; [esp+16]=ESP, [esp+20]=SS, [esp+24]=ES, [esp+28]=DS, [esp+32]=FS, [esp+36]=GS
    ; Also verify hardware cleared DS/ES/FS/GS to 0!
    mov cx, ds
    mov dx, es
    or  cx, dx
    jnz .fail_seg
    mov si, 0x0010
    mov ds, si
    mov es, si

    ; Verify error code == 0 and VM bit set in saved EFLAGS
    cmp dword [esp+0], 0
    jne .fail_err
    test dword [esp+12], 0x00020000
    jz .fail_vm

    ; Compute linear address of faulting instruction: (CS<<4) + EIP
    mov esi, [esp+8]
    shl esi, 4
    add esi, [esp+4]
    cmp byte [esi], 0xCD            ; INT imm8?
    jne .fail_op
    movzx ecx, byte [esi+1]
    inc dword [0x29000]
    cmp cl, 0x21
    je .emu_int21
    cmp cl, 0x20
    je .done_v86
    jmp .fail_vec

.emu_int21:
    ; Verify saved V86 DS/ES/FS/GS/SS on stack
    cmp dword [esp+20], 0x6000
    jne .fail_frame
    cmp dword [esp+24], 0x5001
    jne .fail_frame
    cmp dword [esp+28], 0x5000
    jne .fail_frame
    cmp dword [esp+32], 0x5002
    jne .fail_frame
    cmp dword [esp+36], 0x5003
    jne .fail_frame
    ; Advance saved V86 EIP past `CD 21` and return AX=0x9821
    add dword [esp+4], 2
    mov eax, 0x00009821
    add esp, 4                      ; pop error code
    iretd

.done_v86:
    movzx eax, word [0x50012]       ; 0x1239
    movzx ebx, word [0x50014]       ; 0x9821
    mov ecx, [0x29000]              ; 2 traps
    mov edx, 0x56383621             ; 'V86!'
    EXIT_OK

.fail_seg:   mov eax, 0xDEAD0001
    EXIT_OK
.fail_err:   mov eax, 0xDEAD0002
    EXIT_OK
.fail_vm:    mov eax, 0xDEAD0003
    EXIT_OK
.fail_op:    mov eax, 0xDEAD0004
    EXIT_OK
.fail_vec:   mov eax, 0xDEAD0005
    EXIT_OK
.fail_frame: mov eax, 0xDEAD0006
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00 null
    dq 0x00CF9A000000FFFF           ; 0x08 Ring0 code32
    dq 0x00CF92000000FFFF           ; 0x10 Ring0 data32
    dq 0x00CFFA000000FFFF           ; 0x18 Ring3 code32
    dq 0x00CFF2000000FFFF           ; 0x20 Ring3 data32
    dq 0x0000890220000067           ; 0x28 32-bit available TSS @ 0x22000, lim=0x67
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w1_v86_monitor", asm)
    assert regs["EAX"] == 0x1239 and regs["EBX"] == 0x9821 and regs["ECX"] == 2 and regs["EDX"] == 0x56383621, \
        f"W1 failed: {regs}"
    print("  PASS  [W1] V86 mode (VM=1, IOPL=0) -> #GP VMM 9-dword frame -> emulated INT 21h -> IRETD")


# ============================================================================
# [W2] LDT (TI=1) + 32-bit Call Gate (2-param copy + RETF 8) + Null-Seg #GP(0)
# ============================================================================
def test_w2_ldt_callgate_nullseg():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Prepare TSS at 0x22000
    mov edi, 0x22000
    xor eax, eax
    mov ecx, 32
    rep stosd
    mov dword [0x22004], 0x00028000 ; ESP0
    mov word  [0x22008], 0x0010     ; SS0
    mov ax, 0x0028
    ltr ax

    ; Build LDT at 0x23000:
    ;   LDT[0] (sel 0x07, RPL=3): Ring3 code32 flat
    ;   LDT[1] (sel 0x0F, RPL=3): Ring3 data32 flat
    mov dword [0x23000], 0x0000FFFF
    mov dword [0x23004], 0x00CFFA00
    mov dword [0x23008], 0x0000FFFF
    mov dword [0x2300C], 0x00CFF200
    mov ax, 0x0030                  ; GDT[6] = LDT @ 0x23000
    lldt ax

    ; Patch GDT[7] (sel 0x3B, RPL=3) = 32-bit Call Gate to ring0_gate_srv, DPL=3, param_count=2
    mov eax, ring0_gate_srv
    mov word [gdt_cg + 0], ax       ; offset[15:0]
    mov word [gdt_cg + 2], 0x0008   ; target CS = Ring0 code32
    mov word [gdt_cg + 4], 0xEC02   ; P=1, DPL=3, type=0xC (32b Call Gate), param_cnt=2
    shr eax, 16
    mov word [gdt_cg + 6], ax       ; offset[31:16]

    SET_IDT 13, gp_nullseg_handler
    mov dword [0x29100], 0

    ; Drop into Ring-3 using LDT selectors (CS=0x07, DS/ES/SS=0x0F)!
    mov ax, 0x000F
    mov ds, ax
    mov es, ax
    push dword 0x000F               ; Ring3 SS (LDT[1])
    push dword 0x0002B000           ; Ring3 ESP
    push dword 0x00000002           ; EFLAGS
    push dword 0x0007               ; Ring3 CS (LDT[0])
    push dword ring3_entry
    iretd

ring3_entry:
    ; Push 2 arguments for 32-bit Call Gate (param_count=2)
    push dword 0x11223344           ; arg1 (earlier push -> higher addr [esp+12])
    push dword 0x55667788           ; arg2 (later push -> [esp+8])
    call 0x003B:0x00000000          ; Call Gate to Ring-0!
    ; EAX should be (arg1 + arg2) ^ 0xA5A5A5A5 = 0x6688AACC ^ 0xA5A5A5A5 = 0xC32D0F69
    mov ebx, eax

    ; Now load Null Selector into DS and dereference -> must trigger #GP(0)!
    xor ax, ax
    mov ds, ax
    mov ecx, [0x00029100]           ; FAULTS with #GP(0) because DS==0!
    ; Should never reach here directly (handler redirects to done_r0)
    ud2

ring0_gate_srv:
    ; Ring-0 stack on Call Gate with param_count=2:
    ; [esp+0]=ret_EIP, [esp+4]=ret_CS, [esp+8]=arg2, [esp+12]=arg1, [esp+16]=old_ESP, [esp+20]=old_SS
    mov ax, 0x0010
    mov ds, ax
    mov eax, [esp+12]               ; 0x11223344
    add eax, [esp+8]                ; + 0x55667788 = 0x6688AACC
    xor eax, 0xA5A5A5A5             ; 0xC32D0F69
    mov dword [0x29100], 0xCAFEBABE
    ; Restore DS=0x000F before returning to Ring-3
    mov cx, 0x000F
    mov ds, cx
    retf 8

gp_nullseg_handler:
    ; Verify err == 0 and CPL came from Ring-3 (saved CS & 3 == 3)
    mov ax, 0x0010
    mov ds, ax
    mov ecx, [esp+0]                ; err code == 0
    mov edx, [esp+8]                ; saved CS == 0x0007
    mov eax, ebx                    ; 0xC32D0F69 from Call Gate
    mov ebx, [0x29100]              ; 0xCAFEBABE
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00 null
    dq 0x00CF9A000000FFFF           ; 0x08 Ring0 code32
    dq 0x00CF92000000FFFF           ; 0x10 Ring0 data32
    dq 0x00CFFA000000FFFF           ; 0x18 Ring3 code32
    dq 0x00CFF2000000FFFF           ; 0x20 Ring3 data32
    dq 0x0000890220000067           ; 0x28 TSS @ 0x22000
    dq 0x000082023000001F           ; 0x30 LDT @ 0x23000, lim=0x1F (type=2)
gdt_cg:
    dq 0x0000000000000000           ; 0x38 Call Gate (patched at runtime)
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w2_ldt_callgate_nullseg", asm)
    assert regs["EAX"] == 0xC32D0F69 and regs["EBX"] == 0xCAFEBABE and regs["ECX"] == 0 and regs["EDX"] == 0x0007, \
        f"W2 failed: {regs}"
    print("  PASS  [W2] LDT (TI=1) + 32-bit Call Gate (2-param copy & RETF 8) + Null-Seg #GP(0)")


# ============================================================================
# [W3] Demand-Paged Guard-Page Stack Growth (Atomic ESP on CALL/PUSH #PF)
# ============================================================================
def test_w3_guard_page_stack():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Prepare TSS at 0x22000
    mov edi, 0x22000
    xor eax, eax
    mov ecx, 32
    rep stosd
    mov dword [0x22004], 0x00028000 ; ESP0
    mov word  [0x22008], 0x0010     ; SS0
    mov ax, 0x0028
    ltr ax

    ; Build 2-level identity-mapped Page Directory at 0x30000 and Page Table 0 at 0x31000
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 2048
    rep stosd

    ; PDE[0] -> PT0 @ 0x31000 (Present | RW | User = 0x07)
    mov dword [0x30000], 0x00031007

    ; Identity-map first 128 pages (0x00000000..0x0007FFFF) as User+RW+Present
    xor ecx, ecx
.fill_pt:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x07
    mov [0x31000 + ecx*4], eax
    inc ecx
    cmp ecx, 128
    jb .fill_pt

    ; Unmap guard page 0x0004F000 (page index 0x4F) so stack growth from 0x00050000 triggers #PF!
    mov dword [0x31000 + 0x4F*4], 0x00000000

    SET_IDT 14, pf_guard_handler
    ; Allow Ring-3 software INT 0x30 (DPL=3 -> 0xEE00) to finish cleanly
    mov eax, r3_done_int
    mov word [0x20000 + 0x30*8 + 0], ax
    mov word [0x20000 + 0x30*8 + 2], 0x0008
    mov word [0x20000 + 0x30*8 + 4], 0xEE00
    shr eax, 16
    mov word [0x20000 + 0x30*8 + 6], ax

    mov dword [0x29200], 0          ; pf count
    mov dword [0x29204], 0          ; saved ESP on #PF
    mov dword [0x29208], 0          ; CR2 on #PF

    ; Enable Paging
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; Enter Ring-3 with ESP = 0x00050004 (top of page 0x50, 4 bytes above guard page 0x4F!)
    mov ax, 0x0023
    mov ds, ax
    mov es, ax
    push dword 0x0023               ; SS
    push dword 0x00050004           ; ESP
    push dword 0x00000002           ; EFLAGS
    push dword 0x001B               ; CS
    push dword r3_stack_test
    iretd

r3_stack_test:
    push dword 0xAABBCCDD           ; writes [0x50000], ESP becomes 0x50000 (NO fault)
    call r3_callee                  ; pushes ret addr to [0x4FFFC] -> FAULTS on guard page!
    pop ebx                         ; must pop 0xAABBCCDD cleanly after retry!
    int 0x30                        ; finish!

r3_callee:
    push dword 0x13579BDF           ; writes [0x4FFF8] inside newly committed guard page
    pop eax                         ; EAX = 0x13579BDF
    ret

pf_guard_handler:
    push eax
    mov ax, 0x0010
    mov ds, ax
    ; Stack: [esp+0]=saved_EAX, [esp+4]=err, [esp+8]=EIP, [esp+12]=CS, [esp+16]=EFL, [esp+20]=R3_ESP
    inc dword [0x29200]
    mov eax, [esp+20]               ; Ring-3 ESP MUST still be 0x00050000 (unmodified by faulting CALL!)
    mov [0x29204], eax
    mov eax, cr2
    mov [0x29208], eax              ; CR2 MUST be 0x0004FFFC!
    ; Commit guard page 0x4F000 (Present | RW | User)
    mov dword [0x31000 + 0x4F*4], 0x0004F007
    invlpg [0x0004F000]
    mov ax, 0x0023
    mov ds, ax
    pop eax
    add esp, 4                      ; pop error code
    iretd

r3_done_int:
    mov cx, 0x0010
    mov ds, cx
    mov ecx, [0x29204]              ; saved R3 ESP on #PF == 0x00050000
    mov edx, [0x29208]              ; CR2 == 0x0004FFFC
    mov esi, [0x29200]              ; pf_count == 1
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 Ring0 code32
    dq 0x00CF92000000FFFF           ; 0x10 Ring0 data32
    dq 0x00CFFA000000FFFF           ; 0x18 Ring3 code32
    dq 0x00CFF2000000FFFF           ; 0x20 Ring3 data32
    dq 0x0000890220000067           ; 0x28 TSS @ 0x22000
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w3_guard_page_stack", asm)
    assert regs["EAX"] == 0x13579BDF and regs["EBX"] == 0xAABBCCDD and \
           regs["ECX"] == 0x00050000 and regs["EDX"] == 0x0004FFFC and regs["ESI"] == 1, \
        f"W3 failed: {regs}"
    print("  PASS  [W3] Demand-paged guard-page stack CALL #PF (atomic ESP=0x50000, CR2=0x4FFFC, retry OK)")


# ============================================================================
# [W4] Negative Signed Memory BT/BTS/BTR/BTC + BOUND (#BR) + INTO (#OF)
# ============================================================================
def test_w4_bitmap_bound_into():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    SET_IDT 4, of_handler
    SET_IDT 5, br_handler

    ; 4-dword bitmap centered at 0x2A008 (dwords at 0x2A000, 0x2A004, 0x2A008, 0x2A00C)
    mov dword [0x2A000], 0x00000000
    mov dword [0x2A004], 0x00000000
    mov dword [0x2A008], 0x00000000
    mov dword [0x2A00C], 0x00000000

    ; BTS [0x2A008], -1 -> sets bit 31 of [0x2A004] (0x80000000)
    mov eax, -1
    bts dword [0x2A008], eax
    ; BTS [0x2A008], -33 -> sets bit 31 of [0x2A000] (0x80000000)
    mov eax, -33
    bts dword [0x2A008], eax
    ; BTS [0x2A008], 35 -> sets bit 3 of [0x2A00C] (0x00000008)
    mov eax, 35
    bts dword [0x2A008], eax
    ; BTC [0x2A008], -1 -> flips bit 31 of [0x2A004] back to 0, old CF=1!
    mov eax, -1
    btc dword [0x2A008], eax
    setc bl                         ; BL = 1
    ; BTR [0x2A008], 35 -> clears bit 3 of [0x2A00C], old CF=1!
    mov eax, 35
    btr dword [0x2A008], eax
    setc bh                         ; BH = 1
    ; BT [0x2A008], -33 -> tests bit 31 of [0x2A000] == 1!
    mov eax, -33
    bt  dword [0x2A008], eax
    setc dl                         ; DL = 1

    ; Test BOUND in-bounds (no fault) and out-of-bounds (#BR vector 5)
    mov dword [0x2A020], 10         ; lower bound
    mov dword [0x2A024], 50         ; upper bound
    mov dword [0x2A030], 0          ; #BR count
    mov dword [0x2A034], 0          ; #OF count

    mov eax, 25
    bound eax, [0x2A020]            ; in bounds [10..50] -> no trap!
    mov eax, 51
    bound eax, [0x2A020]            ; out of bounds -> #BR! (handler skips 6B BOUND)
after_bound:

    ; Test INTO with OF=0 (no trap) and OF=1 (#OF vector 4)
    xor eax, eax                    ; OF = 0
    into                            ; no trap!
    mov eax, 0x7FFFFFFF
    add eax, 1                      ; OF = 1!
    into                            ; traps to #OF!

    mov eax, [0x2A000]              ; 0x80000000
    or  eax, [0x2A004]              ; 0x80000000
    or  eax, [0x2A00C]              ; 0x80000000
    movzx ebx, bx                   ; 0x0101
    movzx ecx, dl                   ; 1
    mov edx, [0x2A030]              ; #BR == 1
    shl edx, 16
    or  edx, [0x2A034]              ; #OF == 1 -> 0x00010001
    EXIT_OK

br_handler:
    inc dword [0x2A030]
    mov dword [esp+0], after_bound  ; resume right after faulting BOUND
    iretd

of_handler:
    inc dword [0x2A034]             ; INTO is a trap (saved EIP already points past INTO!)
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w4_bitmap_bound_into", asm)
    assert regs["EAX"] == 0x80000000 and regs["EBX"] == 0x0101 and \
           regs["ECX"] == 1 and regs["EDX"] == 0x00010001, f"W4 failed: {regs}"
    print("  PASS  [W4] Negative signed BT/BTS/BTR/BTC [mem],reg + BOUND (#BR) + INTO (#OF)")


# ============================================================================
# [W5] 16-bit Protected-Mode (D=0 code + B=0 16-bit stack) KRNL386 Flat-Thunk
# ============================================================================
def test_w5_pm16_krnl386_thunk():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Load a 16-bit Protected-Mode stack segment (GDT[4] = 0x20: base=0x00040000, lim=0xFFFF, B=0)
    ; Set upper 16 bits of ESP to sentinel 0xBEEF0000 — 16-bit stack ops MUST preserve ESP[31:16]!
    mov ax, 0x0020
    mov ss, ax
    mov esp, 0xBEEF0004             ; SP = 0x0004; push 6 bytes wraps SP to 0xFFFE!

    ; Far-call into 16-bit PM code segment (GDT[3] = 0x18: base=0x00000000, lim=0xFFFF, D=0)
    ; Note: 32-bit caller pushes 32-bit CS + 32-bit EIP (8 bytes on 16-bit stack -> SP wraps!)
    call 0x0018:pm16_thunk

    ; Restore 32-bit flat stack after verifying ESP[31:16] == 0xBEEF and SP == 0x0004!
    mov ecx, esp
    mov si, 0x0010
    mov ss, si
    mov esp, 0x0001F000
    EXIT_OK

BITS 16
pm16_thunk:
    ; Running in 16-bit PM (D=0) with 16-bit stack (B=0, base=0x40000)!
    push word 0x4B52                ; 'KR'
    push word 0x3136                ; '16'
    pop bx                          ; BX = 0x3136
    pop ax                          ; AX = 0x4B52
    mov edx, 0x00003836
    ; Return to 32-bit caller using o32 retf (matching 32-bit CALL FAR frame!)
    o32 retf

BITS 32
align 8
gdt:
    dq 0x0000000000000000           ; 0x00 null
    dq 0x00CF9A000000FFFF           ; 0x08 Ring0 code32 (D=1)
    dq 0x00CF92000000FFFF           ; 0x10 Ring0 data32 (B=1)
    dq 0x00009A000000FFFF           ; 0x18 Ring0 code16 (D=0, base=0, lim=64K)
    dq 0x000092040000FFFF           ; 0x20 Ring0 stack16 (B=0, base=0x40000, lim=64K)
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w5_pm16_krnl386_thunk", asm)
    assert (regs["EAX"] & 0xFFFF) == 0x4B52 and (regs["EBX"] & 0xFFFF) == 0x3136 and \
           regs["ECX"] == 0xBEEF0004 and regs["EDX"] == 0x3836, f"W5 failed: {regs}"
    print("  PASS  [W5] 16-bit PM (D=0 code + B=0 stack wrap preserving ESP[31:16]) KRNL386 thunk")


# ============================================================================
# [W6] Async INTR Bombardment across PM32 + Paging + Speculative Mispredicts +
#      Multi-Uop (REP MOVSB, CMPXCHG8B, XADD, INVLPG) + FNSAVE/FRSTOR + FLD
# ============================================================================
def test_w6_async_irq_ooo_fpu_stress():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Build 1:1 4 MiB Page Directory @ 0x30000 and Page Table @ 0x31000
    mov edi, 0x30000
    mov ecx, 2048
    xor eax, eax
    rep stosd
    mov dword [0x30000], 0x00031007
    mov edi, 0x31000
    mov eax, 0x00000007
    mov ecx, 1024
.pt_loop:
    mov [edi], eax
    add eax, 0x1000
    add edi, 4
    loop .pt_loop

    ; Install fault catchers (#DE, #UD, #SS, #GP, #PF) -> fail immediately!
    SET_IDT 0,  bad_fault
    SET_IDT 6,  bad_fault
    SET_IDT 12, bad_fault
    SET_IDT 13, bad_fault
    SET_IDT 14, bad_fault
    SET_IDT 0x20, async_irq_isr

    ; Enable Paging
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; Initialize buffers & x87 state
    mov dword [0x2B000], 0          ; irq_cnt
    mov dword [0x2B004], 0          ; fault_flag
    mov dword [0x2B008], 0x12345678 ; cmpxchg8b lo
    mov dword [0x2B00C], 0x9ABCDEF0 ; cmpxchg8b hi
    mov dword [0x2B010], 0          ; xadd accumulator
    mov dword [0x2B014], 100        ; x87 int operand A
    mov dword [0x2B018], 23         ; x87 int operand B
    mov dword [0x2B020], 0xACE1     ; LFSR state for mispredicting branches
    mov dword [0x2B024], 53         ; next IRQ delay (varies 41..127)

    ; Fill 64B source pattern @ 0x2B100
    mov ecx, 16
    mov esi, 0x2B100
    mov eax, 0xA55A0001
.init_src:
    mov [esi], eax
    add eax, 0x01010101
    add esi, 4
    loop .init_src

    fninit
    fild dword [0x2B014]            ; ST(0) = 100.0
    fnsave [0x2B200]                ; save clean x87 image (ST(0)=100.0)

    ; Arm continuous async external interrupts on vector 0x20!
    mov al, 47
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti

    ; Run 40 iterations mixing mispredicting branches, REP MOVSB, CMPXCHG8B, XADD, INVLPG, FRSTOR+FLD!
    mov ebp, 40
.stress_loop:
    ; 1) Pseudo-random branches (high branch-mispredict density!)
    mov eax, [0x2B020]
    mov edx, eax
    shr eax, 1
    test dl, 1
    jz .b1
    xor eax, 0xB400
.b1:
    mov [0x2B020], eax
    test al, 2
    jnz .b2
    add ebx, 3
.b2:
    test al, 4
    jz .b3
    xor ebx, 0x55
.b3:

    ; 2) REP MOVSB (64 bytes, multi-uop interruptible string op)
    mov esi, 0x2B100
    mov edi, 0x2B180
    mov ecx, 64
    rep movsb

    ; 3) CMPXCHG8B (64-bit atomic compare-exchange in sys_unit)
    mov eax, [0x2B008]
    mov edx, [0x2B00C]
    mov ebx, eax
    add ebx, 1
    mov ecx, edx
    add ecx, 1
    cmpxchg8b [0x2B008]

    ; 4) XADD + INVLPG
    mov eax, 7
    xadd [0x2B010], eax
    invlpg [0x2B180]

    ; 5) FRSTOR followed IMMEDIATELY by speculative FLD + FADD + FISTP (stresses sys_wb_fp_we vs ld_fp_wb!)
    frstor [0x2B200]                ; restores ST(0) = 100.0
    fild dword [0x2B018]            ; ST(0) = 23.0, ST(1) = 100.0
    faddp st1, st0                  ; ST(0) = 123.0
    fistp dword [0x2B01C]           ; [0x2B01C] MUST == 123!
    cmp dword [0x2B01C], 123
    jne fail_fp

    ; Verify REP MOVSB copy matches source every iteration
    mov eax, [0x2B180]
    cmp eax, [0x2B100]
    jne fail_mem
    mov eax, [0x2B1BC]
    cmp eax, [0x2B13C]
    jne fail_mem

    dec ebp
    jnz .stress_loop

    cli
    mov eax, [0x2B008]              ; 0x12345678 + 40 = 0x123456A0
    mov ebx, [0x2B010]              ; 40 * 7 = 280
    mov ecx, [0x2B000]              ; irq_cnt (must be >= 30)
    mov edx, [0x2B004]              ; fault_flag (must be 0)
    mov esi, [0x2B01C]              ; 123
    EXIT_OK

fail_fp:
    cli
    mov dword [0x2B004], 0xF001
    jmp fail_out
fail_mem:
    cli
    mov dword [0x2B004], 0xF002
fail_out:
    mov edx, [0x2B004]
    EXIT_OK

bad_fault:
    mov dword [0x2B004], 0xBAD0
    mov edx, 0xBAD0
    EXIT_OK

async_irq_isr:
    push eax
    push edx
    inc dword [0x2B000]
    ; Vary next IRQ delay across prime-like steps (41..127) to hit every pipeline phase!
    mov eax, [0x2B024]
    add eax, 19
    and eax, 0x7F
    cmp eax, 41
    jae .d_ok
    add eax, 41
.d_ok:
    mov [0x2B024], eax
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    pop edx
    pop eax
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w6_async_irq_ooo_fpu_stress", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0x12345678 + 40 and \
           regs["EBX"] == 280 and regs["ESI"] == 123 and regs["ECX"] >= 30, f"W6 failed: {regs}"
    print(f"  PASS  [W6] Async INTR bombardment ({regs['ECX']} IRQs) across PM32+Paging+BranchMisp+REP+CX8+FRSTOR/FLD")


# ============================================================================
# [W7] Non-Contiguous 4 KiB Cross-Page Store-to-Load Forwarding & Speculative
#      Memory-Ordering Violation Check under Paging (CR0.PG=1, PFN1 != PFN0+1)
# ============================================================================
def test_w7_cross_page_sq_fwd_and_viol():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Build 4 MiB Page Directory @ 0x30000 and Page Table @ 0x31000
    mov edi, 0x30000
    mov ecx, 2048
    xor eax, eax
    rep stosd
    mov dword [0x30000], 0x00031007
    mov edi, 0x31000
    mov eax, 0x00000007
    mov ecx, 1024
.pt_loop:
    mov [edi], eax
    add eax, 0x1000
    add edi, 4
    loop .pt_loop

    ; Remap VA 0x100000 -> PA 0x060000 (PFN0=0x60)
    ;   and VA 0x101000 -> PA 0x080000 (PFN1=0x80 != PFN0+1!)
    mov dword [0x31000 + 0x100*4], 0x00060007
    mov dword [0x31000 + 0x101*4], 0x00080007
    ; Keep PA 0x061000 (PFN0+1) distinct as sentinel 0xDEADDEAD to detect PFN0+1 confusion!
    mov dword [0x61000], 0xDEADDEAD

    ; Enable Paging
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; Warm D-TLB for both pages & cross-page pair so stores stay back-to-back in SQ!
    mov dword [0x100FFC], 0x11223344
    mov dword [0x101000], 0x55667788
    mov eax, [0x100FFE]
    mov dword [0x100FFE], 0x11223344
    ; Drain SQ via serializing cpuid/mov
    mov dword [0x100FFC], 0x11223344
    mov dword [0x101000], 0x55667788

    ; ---- Case 1A: Cross-page dword store [0x100FFE] -> immediate non-crossing load [0x100FFC] & [0x101000] ----
    ; Must execute back-to-back while store is STILL in SQ!
    mov esi, 0x100FFE
    mov edi, 0x100FFC
    mov edx, 0x101000
    mov dword [esi], 0xAABBCCDD     ; PFN0:FFE=DD, FFF=CC; PFN1:000=BB, 001=AA
    mov eax, [edi]                  ; MUST == 0xCCDD3344!
    mov ebx, [edx]                  ; MUST == 0x5566AABB!
    cmp eax, 0xCCDD3344
    jne fail_1a_lo
    cmp ebx, 0x5566AABB
    jne fail_1a_hi

    ; ---- Case 1B: Non-crossing word store on PFN0 [0x100FFE] -> immediate cross-page dword load [0x100FFE] ----
    mov word [esi], 0xBEEF          ; PFN0:FFE=EF, FFF=BE (non-crossing!)
    mov ecx, [esi]                  ; cross-page load PFN0:FFE..PFN1:001 -> MUST == 0xAABBBEEF!
    cmp ecx, 0xAABBBEEF
    jne fail_1b

    ; ---- Case 1C: Non-crossing 1-byte store at PFN0:FFF -> immediate cross-page dword load [0x100FFE] ----
    mov byte [0x100FFF], 0x42
    mov ecx, [esi]                  ; MUST == 0xAABB42EF!
    cmp ecx, 0xAABB42EF
    jne fail_1c

    ; ---- Case 1D: 2-byte cross-page store [0x100FFF] -> immediate non-crossing loads [0x100FFC] & [0x101000] ----
    mov word [0x100FFF], 0x9977     ; PFN0:FFF=77, PFN1:000=99
    mov eax, [edi]                  ; MUST == 0x77EF3344!
    mov ebx, [edx]                  ; MUST == 0x5566AA99!
    cmp eax, 0x77EF3344
    jne fail_1d_lo
    cmp ebx, 0x5566AA99
    jne fail_1d_hi

    ; ---- Case 1E: Speculative load bypassing delayed cross-page store (mem_viol on BOTH PFN0 & PFN1!) ----
    mov dword [0x100FFC], 0x01020304
    mov dword [0x101000], 0x05060708
    mov ebp, 16
.viol_loop:
    ; Reset memory
    mov dword [0x100FFC], 0x01020304
    mov dword [0x101000], 0x05060708
    ; Build slow-resolving store address (dependent imul chain -> store AGU fires AFTER younger loads!)
    mov eax, 1
    imul eax, eax, 1
    imul eax, eax, 1
    imul eax, eax, 1
    imul eax, eax, 1
    add eax, 0x100FFD               ; EAX = 0x100FFE (resolved late!)
    mov dword [eax], 0xDEADC0DE     ; Cross-page store (late!)
    mov ebx, [edi]                  ; Speculative load on PFN0:FFC (issues EARLY!) -> MUST be 0xC0DE0304!
    mov ecx, [edx]                  ; Speculative load on PFN1:000 (issues EARLY!) -> MUST be 0x0506DEAD!
    cmp ebx, 0xC0DE0304
    jne fail_1e_lo
    cmp ecx, 0x0506DEAD
    jne fail_1e_hi
    dec ebp
    jnz .viol_loop

    ; ---- Case 1F: 8-byte cross-page FILD qword [0x100FFA] after non-crossing store [0x100FFC] ----
    mov dword [0x100FF8], 0x00000000
    mov dword [0x100FFC], 0x00000000
    mov dword [0x101000], 0x00000000
    fninit
    mov dword [0x100FFC], 0x12345678 ; non-crossing store on PFN0!
    fild qword [0x100FFA]            ; 8-byte cross-page load: bytes FFA..FFF (PFN0) + 1000..1001 (PFN1)
    fistp qword [0x100200]           ; expected: [0x100200]=0x56780000, [0x100204]=0x00001234
    mov eax, [0x100200]
    mov ebx, [0x100204]
    cmp eax, 0x56780000
    jne fail_1f
    cmp ebx, 0x00001234
    jne fail_1f

    ; Verify PA 0x61000 (PFN0+1) was NEVER clobbered!
    cmp dword [0x61000], 0xDEADDEAD
    jne fail_clobber

    mov eax, 0xCAFE0007
    xor edx, edx
    EXIT_OK

fail_1a_lo:
    mov edx, 0x1A01
    EXIT_OK
fail_1a_hi:
    mov edx, 0x1A02
    EXIT_OK
fail_1b:
    mov edx, 0x1B01
    EXIT_OK
fail_1c:
    mov edx, 0x1C01
    EXIT_OK
fail_1d_lo:
    mov edx, 0x1D01
    EXIT_OK
fail_1d_hi:
    mov edx, 0x1D02
    EXIT_OK
fail_1e_lo:
    mov edx, 0x1E01
    EXIT_OK
fail_1e_hi:
    mov edx, 0x1E02
    EXIT_OK
fail_1f:
    mov edx, 0x1F01
    EXIT_OK
fail_clobber:
    mov edx, 0xC10B
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w7_cross_page_sq_fwd_and_viol", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0007, f"W7 failed: {regs}"
    print("  PASS  [W7] Non-contiguous 4 KiB cross-page SQ forwarding + speculative mem_viol + FP64 straddle")


# ============================================================================
# [W8] Win98 VMM INT 20h (VxDCall) In-Place Dynamic Code Patching & Back-to-Back
#      Multi-Line SMC Snoop Stress across 32B L1I Cache Lines & Miss/Refill
# ============================================================================
def test_w8_win98_int20_smc_storm():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Install INT 20h dynamic patcher (exact Win98 VMM VxDCall mechanism!)
    SET_IDT 0x20, vmm_int20_patcher
    SET_IDT 6,  bad_fault
    SET_IDT 13, bad_fault
    SET_IDT 14, bad_fault

    ; Generate 32 dynamic call-stub sites at 0x40000 + k*31 (hits EVERY offset 0..31 mod 32B!)
    ; Each stub (16 bytes):
    ;   CD 20 <svc_id:32>       ; INT 20h + dword (6 bytes, frequently straddles 32B line!)
    ;   05 01 00 00 00          ; ADD EAX, 1 (5 bytes)
    ;   C3                      ; RET (1 byte)
    ;   90 90 90 90             ; padding
    mov edi, 0x40000
    mov ecx, 0
.gen_sites:
    mov ebx, ecx
    imul ebx, ebx, 31
    lea edx, [edi + ebx]
    mov byte [edx + 0], 0xCD        ; INT
    mov byte [edx + 1], 0x20        ; 20h
    mov dword [edx + 2], ecx        ; service ID = k (0..31)
    mov byte [edx + 6], 0x05        ; ADD EAX, imm32
    mov dword [edx + 7], 1
    mov byte [edx + 11], 0xC3       ; RET
    inc ecx
    cmp ecx, 32
    jl .gen_sites

    ; Pass 1: Call all 32 sites -> EVERY site traps INT 20h, patches itself in-place to
    ;         "E8 <rel32 to vxd_svc_add> 90" across 32B boundaries, and re-executes!
    xor eax, eax
    mov dword [0x2C000], 0          ; int20_trap_cnt
    mov dword [0x2C004], 0          ; direct_call_cnt
    mov esi, 0
.pass1:
    mov ebx, esi
    imul ebx, ebx, 31
    lea edx, [0x40000 + ebx]
    push esi
    call edx
    pop esi
    inc esi
    cmp esi, 32
    jl .pass1

    ; Pass 2: Call all 32 sites AGAIN -> ZERO INT 20h traps must occur (all L1I lines must be fresh!)
    mov esi, 0
.pass2:
    mov ebx, esi
    imul ebx, ebx, 31
    lea edx, [0x40000 + ebx]
    push esi
    call edx
    pop esi
    inc esi
    cmp esi, 32
    jl .pass2

    ; Pass 3: Back-to-back multi-line SMC snoop storm (patch two DIFFERENT cached code lines
    ;         on consecutive stores while L1I is refilling a 3rd cold line -> stresses pend_snoop!)
    ; Site A @ 0x48000 (line A), Site B @ 0x48020 (line B), Cold Trampoline @ 0x4C000+k*64
    mov dword [0x48000], 0x909000B0 ; mov al, 0; nop; nop (will patch imm8!)
    mov byte  [0x48004], 0xC3       ; ret
    mov dword [0x48020], 0x909000B0 ; mov al, 0; nop; nop
    mov byte  [0x48024], 0xC3       ; ret

    ; Pre-populate 32 cold trampolines at 0x4C000 + k*64: "C3" (ret)
    mov ecx, 0
.gen_cold:
    mov ebx, ecx
    shl ebx, 6
    mov byte [0x4C000 + ebx], 0xC3
    inc ecx
    cmp ecx, 32
    jl .gen_cold

    ; Warm Site A & Site B in L1I
    call 0x48000
    call 0x48020

    xor edi, edi                    ; storm_sum
    mov ebp, 1
.storm_loop:
    ; Patch Site A imm8 = ebp, IMMEDIATELY patch Site B imm8 = ebp+1 (back-to-back stores
    ; to 2 different L1I lines!), then immediately jump through a COLD L1I miss trampoline
    ; before calling Site A & Site B!
    mov edx, ebp
    mov byte [0x48001], dl
    inc edx
    mov byte [0x48021], dl
    mov ebx, ebp
    dec ebx
    shl ebx, 6
    lea ecx, [0x4C000 + ebx]
    call ecx                        ; L1I miss + refill while back-to-back snoops drain!
    xor eax, eax
    call 0x48000                    ; MUST return AL == ebp!
    mov edx, ebp
    cmp al, dl
    jne fail_storm_a
    add edi, eax
    xor eax, eax
    call 0x48020                    ; MUST return AL == ebp + 1!
    mov edx, ebp
    inc edx
    cmp al, dl
    jne fail_storm_b
    add edi, eax
    inc ebp
    cmp ebp, 33
    jl .storm_loop

    ; Expected:
    ;   int20_trap_cnt  == 32 (Pass 1 only!)
    ;   direct_call_cnt == 64 (32 in Pass 1 re-exec + 32 in Pass 2!)
    ;   storm_sum       == sum_{k=1..32} (k + k+1) = 32*33 + 32 = 1088
    mov eax, [0x2C000]              ; 32
    mov ebx, [0x2C004]              ; 64
    mov ecx, edi                    ; 1088
    xor edx, edx
    EXIT_OK

fail_storm_a:
    mov edx, 0x5A01
    EXIT_OK
fail_storm_b:
    mov edx, 0x5B02
    EXIT_OK
bad_fault:
    mov edx, 0xBAD8
    EXIT_OK

vxd_svc_add:
    inc dword [0x2C004]
    add eax, 10
    ret

vmm_int20_patcher:
    push eax
    push ebx
    push edx
    push esi
    inc dword [0x2C000]
    ; Saved return EIP is at [ESP + 16]; points 2 bytes past CD 20!
    mov esi, [esp + 16]
    sub esi, 2                      ; ESI = address of "CD 20 <imm32>"
    mov [esp + 16], esi             ; Re-execute at patched CALL!
    ; Compute rel32 = vxd_svc_add - (ESI + 5)
    mov eax, vxd_svc_add
    lea ebx, [esi + 5]
    sub eax, ebx
    ; Patch 6 bytes IN PLACE (2 stores, may cross 32B cache line boundary!):
    ;   byte[0]=0xE8, byte[1..4]=rel32, byte[5]=0x90
    mov edx, eax
    shl edx, 8
    or  edx, 0xE8                   ; low 4 bytes: E8, rel[7:0], rel[15:8], rel[23:16]
    shr eax, 24
    or  eax, 0x9000                 ; high 2 bytes: rel[31:24], 90
    mov dword [esi], edx
    mov word  [esi + 4], ax
    pop esi
    pop edx
    pop ebx
    pop eax
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w8_win98_int20_smc_storm", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 32 and regs["EBX"] == 64 and \
           regs["ECX"] == 1088, f"W8 failed: {regs}"
    print("  PASS  [W8] Win98 INT 20h VxDCall in-place 32B-straddling SMC + multi-line snoop/refill storm")


# ============================================================================
# [W9] Retail Win98 KRNL386.EXE `0F FF` (#UD) at Tight CS.limit Boundary
#      + Undefined 0F xx -> #UD (Never UOP_NOP, Never Reads ModR/M Past 0F FF!)
# ============================================================================
def test_w9_krnl386_0fff_ud():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    SET_IDT 6,  ud_isr
    SET_IDT 13, bad_gp

    ; GDT[3] = 0x18: 16-bit code seg, base=0x00030000, limit=0x0011 (18 bytes: 0x0000..0x0011!)
    ; Place `0F FF` at exact end (0x0010..0x0011) so any bogus ModR/M read crosses CS.limit -> #GP!
    ; Layout in 0x30000:
    ;   0x0000: 66 0F B9 C0     ; undefined 0F B9 (UD1) -> #UD at 0x0000 -> handler skips to 0x0010
    ;   0x0010: 0F FF           ; exact KRNL386.EXE offset D97Bh 2-byte #UD! -> handler skips to 0x0008
    ;   0x0008: 66 CB           ; 32-bit RETF back to CS=0x08!
    mov byte [0x30000], 0x0F
    mov byte [0x30001], 0xB9
    mov byte [0x30002], 0xC0
    mov byte [0x30008], 0x66
    mov byte [0x30009], 0xCB
    mov byte [0x30010], 0x0F
    mov byte [0x30011], 0xFF

    mov dword [0x2C100], 0          ; ud_cnt
    mov dword [0x2C104], 0          ; first #UD EIP
    mov dword [0x2C108], 0          ; second #UD EIP

    ; Also test 32-bit `0F FF` directly in CS=0x08!
ud32_site:
    db 0x0F, 0xFF
ud32_after:
    ; Now far-call into tight 16-bit CS=0x18:0x0000
    call 0x0018:0x00000000

    ; Verify all 3 #UD traps fired at exact expected EIPs (0 #GP!)
    mov eax, [0x2C100]              ; must be 3
    mov ebx, [0x2C104]              ; must be ud32_site
    mov ecx, [0x2C108]              ; must be 0x0010 (tight 2-byte 0F FF!)
    xor edx, edx
    cmp eax, 3
    jne fail_w9
    cmp ebx, ud32_site
    jne fail_w9
    cmp ecx, 0x0010
    jne fail_w9
    mov eax, 0xCAFE0009
    EXIT_OK

bad_gp:
    mov edx, 0xBAD9
    EXIT_OK
fail_w9:
    mov edx, 0xFA19
    EXIT_OK

ud_isr:
    ; Stack: [ESP+0]=EIP, [ESP+4]=CS, [ESP+8]=EFLAGS (no error code for #UD!)
    push eax
    mov eax, [0x2C100]
    inc eax
    mov [0x2C100], eax
    cmp eax, 1
    je .ud1
    cmp eax, 2
    je .ud2
    ; 3rd #UD: 0F FF at 0x0010 in CS=0x18 -> record EIP and redirect to 0x0008 (RETF)
    mov eax, [esp + 4]
    mov [0x2C108], eax
    mov dword [esp + 4], 0x0008
    pop eax
    iretd
.ud1:
    mov eax, [esp + 4]
    mov [0x2C104], eax
    mov dword [esp + 4], ud32_after
    pop eax
    iretd
.ud2:
    ; 2nd #UD: 0F B9 at 0x0000 in CS=0x18 -> redirect to 0x0010 (0F FF at CS.limit end!)
    mov dword [esp + 4], 0x0010
    pop eax
    iretd

align 8
gdt:
    dq 0x0000000000000000           ; 0x00 null
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    ; 0x18: 16-bit code, base=0x00030000, limit=0x00011, G=0, D=0, P=1, DPL=0, type=0xA
    dq 0x00009A0300000011
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w9_krnl386_0fff_ud", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0009, f"W9 failed: {regs}"
    print("  PASS  [W9] KRNL386 0F FF (#UD) at exact CS.limit boundary + undefined 0F xx -> #UD")


# ============================================================================
# [W10] uop_cache Architectural Coherence Suite:
#   A) L1I 2-way conflict eviction -> code patch at evicted line -> MUST NOT hit stale uop_cache!
#   B) Non-REP STOSD/MOVSD cached under DF=0 -> STD / POPFD DF=1 -> MUST step backward!
#   C) Non-page-aligned 16-bit CS.base straddling 4 KiB page -> unmap page 2 after I-TLB evict -> #PF!
# ============================================================================
def test_w10_uop_cache_coherence():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    SET_IDT 14, pf_isr
    SET_IDT 13, bad_fault

    ; ---- Subcase A: L1I eviction while uop_cache retains target (512-set 2-way L1I -> 16 KiB stride) ----
    ; Stub S0 @ 0x40000: B8 11 11 11 11 C3  (mov eax, 0x11111111; ret)
    ; Conflict C1 @ 0x44000: C3             (same L1I set 0, different uop_cache set 0x020!)
    ; Conflict C2 @ 0x48000: C3             (same L1I set 0, different uop_cache set 0x040!)
    mov byte  [0x40000], 0xB8
    mov dword [0x40001], 0x11111111
    mov byte  [0x40005], 0xC3
    mov byte  [0x44000], 0xC3
    mov byte  [0x48000], 0xC3

    ; Warm S0 into BOTH L1I and uop_cache
    call 0x40000
    call 0x40000
    call 0x40000
    cmp eax, 0x11111111
    jne fail_10a_pre

    ; Evict S0 from L1I set 0 by calling both 16 KiB-strided conflict lines!
    call 0x44000
    call 0x48000

    ; Patch S0 in-place while evicted from L1I (L1I snoop WILL MISS!)
    mov dword [0x40001], 0x22222222

    ; Call S0 again -> MUST execute patched 0x22222222 (NOT stale 0x11111111 from uop_cache!)
    call 0x40000
    cmp eax, 0x22222222
    jne fail_10a

    ; Also verify u_sys memory write (CMPXCHG8B bypasses LSU Bloom!) to an L1I-evicted line:
    ; Warm S0 again, evict from L1I via 0x44000/0x48000, patch [0x40000..0x40007] via CMPXCHG8B
    ; to `mov eax, 0x33333333; ret` (B8 33 33 33 33 C3 00 00)!
    call 0x40000
    call 0x40000
    call 0x44000
    call 0x48000
    mov eax, [0x40000]
    mov edx, [0x40004]
    mov ebx, 0x333333B8             ; bytes 0..3: B8 33 33 33
    mov ecx, 0x0000C333             ; bytes 4..7: 33 C3 00 00
    cmpxchg8b [0x40000]
    jnz fail_10a
    call 0x40000
    cmp eax, 0x33333333
    jne fail_10a

    ; ---- Subcase B: Non-REP STOSD / MOVSD DF coherence across STD & POPFD ----
    ; Stub @ 0x42000: AB C3 (STOSD; RET)
    ; Stub @ 0x42020: A5 C3 (MOVSD; RET)
    mov byte [0x42000], 0xAB
    mov byte [0x42001], 0xC3
    mov byte [0x42020], 0xA5
    mov byte [0x42021], 0xC3

    ; Warm both stubs with DF=0
    cld
    mov edi, 0x38010
    mov eax, 0xAAAA0001
    call 0x42000                    ; EDI -> 0x38014
    call 0x42000                    ; EDI -> 0x38018
    cmp edi, 0x38018
    jne fail_10b_pre
    mov esi, 0x38010
    mov edi, 0x38110
    call 0x42020                    ; ESI->14, EDI->14
    call 0x42020                    ; ESI->18, EDI->18
    cmp edi, 0x38118
    jne fail_10b_pre

    ; Flip DF=1 via STD -> re-call SAME stubs -> MUST step -4!
    std
    mov edi, 0x38020
    mov eax, 0xBBBB0002
    call 0x42000                    ; EDI MUST be 0x3801C!
    cmp edi, 0x3801C
    jne fail_10b_std
    mov esi, 0x38020
    mov edi, 0x38120
    call 0x42020                    ; ESI & EDI MUST be -4!
    cmp edi, 0x3811C
    jne fail_10b_std

    ; Flip DF=0 via POPFD -> re-call SAME stub -> MUST step +4!
    pushfd
    and dword [esp], ~0x00000400
    popfd
    mov edi, 0x38030
    call 0x42000                    ; EDI MUST be 0x38034!
    cmp edi, 0x38034
    jne fail_10b_popf

    ; ---- Subcase C: Paged 32-bit non-page-aligned CS.base straddling 4 KiB page ----
    ; Identity-map 0..4 MiB (PD[0] -> PT0 @ 0x51000) + alias PD[2,4,6,8] -> PT1 @ 0x52000
    ; so linear 0x901000, 0x1101000, 0x1901000, 0x2101000 all map to phys 0x301000 (evicts 8192-entry 4-way L2 S-TLB!)
    mov edi, 0x50000
    xor eax, eax
    mov ecx, 3072
    cld
    rep stosd
    mov dword [0x50000], 0x51007    ; PD[0] -> PT0 (0x000000..0x3FFFFF)
    mov dword [0x50008], 0x52007    ; PD[2] -> PT1 (0x800000..0xBFFFFF -> VA 0x901000)
    mov dword [0x50010], 0x52007    ; PD[4] -> PT1 (0x1000000..0x13FFFFF -> VA 0x1101000)
    mov dword [0x50018], 0x52007    ; PD[6] -> PT1 (0x1800000..0x1BFFFFF -> VA 0x1901000)
    mov dword [0x50020], 0x52007    ; PD[8] -> PT1 (0x2000000..0x23FFFFF -> VA 0x2101000)
    mov ecx, 0
.fill_pt:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x07
    mov [0x51000 + ecx*4], eax
    inc ecx
    cmp ecx, 1024                   ; 0x000000..0x3FFFFF identity mapped
    jl .fill_pt
    mov dword [0x52000 + 0x101*4], 0x00301007 ; alias PT1[0x101] -> phys 0x301000 (ret stub)

    mov eax, 0x50000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; GDT[3] = 0x18: 16-bit code, base=0x00100FF0, limit=0x1FFFF (non-page-aligned base!)
    ; Code at 0x18:0x0008 -> linear 0x100FF8..0x101003 (crosses 4 KiB page 0x100000 -> 0x101000!):
    ;   FF8: B8 34 12  (mov ax, 0x1234)
    ;   FFB: BB 78 56  (mov bx, 0x5678)
    ;   FFE: 01 D8     (add ax, bx)      <- last 2 bytes of page 0x100000
    ;  1000: 05 01 00  (add ax, 1)       <- first 3 bytes of page 0x101000!
    ;  1003: 66 CB     (retfd)
    mov byte [0x100FF8], 0xB8
    mov word [0x100FF9], 0x1234
    mov byte [0x100FFB], 0xBB
    mov word [0x100FFC], 0x5678
    mov byte [0x100FFE], 0x01
    mov byte [0x100FFF], 0xD8
    mov byte [0x101000], 0x05
    mov word [0x101001], 0x0001
    mov byte [0x101003], 0x66
    mov byte [0x101004], 0xCB

    ; Put 20 tiny `66 CB` (retfd) trampolines on pages 0x102000..0x115000 (evicts 16-entry I-TLB
    ; WITHOUT reloading CR3 or changing CS, keeping same-CS uop_cache live!)
    ; Place a tiny helper loop INSIDE CS=0x18 at offset 0x0020 (linear 0x101010 — wait, put it
    ; at offset 0x1010 = linear 0x102000) that calls 0x0008 twice, then jumps across 20 pages,
    ; clears PTE(0x101000), and calls 0x0008 again!
    ; Simpler: put a near-call trampoline at 0x18:0x1010 (linear 0x102000) -> near CALL 0x0008!
    ; And at 0x101003 put `C3` (near RET)!
    mov byte [0x101003], 0xC3       ; near RET (16-bit)

    ; Build 20 page-evictor stubs at offsets 0x2010, 0x3010, ..., 0x15010 (linear 0x103000..0x116000)
    ; Wait: 16-bit CS limit is 0xFFFF, so offsets 0x2010..0xE010 = 13 pages; use 0x1010..0xF010 = 15 pages
    ; + 0x100000 + 0x101000 = 17 pages (> 16-entry I-TLB)!
    ; Even better: use 32-bit CS (D=1, G=1, limit=0xFFFFF, base=0x00100FF0) -> offsets up to 0x20000!
    ; Let's put 32-bit `B8 34 12 00 00` (5B @ FF8..FFC), `05 78 56 00 00` (5B @ FFD..1001, STRADDLES!), `C3` (1B @ 1002)!
    mov byte  [0x100FF8], 0xB8      ; mov eax, 0x1234
    mov dword [0x100FF9], 0x00001234
    mov byte  [0x100FFD], 0x05      ; add eax, 0x5678 (bytes FFD,FFE,FFF on pg0 + 1000,1001 on pg1!)
    mov dword [0x100FFE], 0x00005678
    mov byte  [0x101002], 0xC3      ; ret

    ; Put 20 `C3` (ret) stubs at linear 0x102000..0x115000 (evicts 16-entry L1 I-TLB)
    ; plus 4 S-TLB set-0x101 conflict aliases at 0x901000, 0x1101000, 0x1901000, 0x2101000 -> phys 0x301000!
    mov ecx, 0
.gen_itlb_evict:
    mov eax, ecx
    shl eax, 12
    mov byte [0x102000 + eax], 0xC3
    inc ecx
    cmp ecx, 20
    jl .gen_itlb_evict
    mov byte [0x301000], 0xC3

    ; Put driver function in CS=0x18 at offset 0x16010 (linear 0x117000):
    ;   call 0x00000008  ; E8 <rel32>  (warm uop_cache!)
    ;   call 0x00000008  ; E8 <rel32>  (verify hit!)
    ;   loop ecx=0..19 calling (0x1010 + ecx*0x1000) (evict L1 I-TLB!)
    ;   call 0x200010, 0x400010, 0x600010, 0x800010 (evict VA 0x101000 from 2048-entry 4-way L2 S-TLB set 0x101!)
    ;   mov dword [0x51000 + 0x101*4], 0 (clear PTE of VA 0x101000 — evicted from L1 & L2 TLBs!)
    ;   call 0x00000008  ; MUST #PF on VA 0x101000 (CR2 == 0x101000)!
    ;   retf             ; CB
    mov edi, 0x117000
    ; 1) call 0x00000008 (PC=0x16010, next=0x16015, rel = 8 - 0x16015 = -0x1600D)
    mov byte  [edi + 0], 0xE8
    mov dword [edi + 1], 0x00000008 - 0x16015
    ; 2) call 0x00000008 (PC=0x16015, next=0x1601A, rel = 8 - 0x1601A)
    mov byte  [edi + 5], 0xE8
    mov dword [edi + 6], 0x00000008 - 0x1601A
    ; 3) mov ebx, 0x1010; mov ecx, 20
    mov byte  [edi + 10], 0xBB
    mov dword [edi + 11], 0x00001010
    mov byte  [edi + 15], 0xB9
    mov dword [edi + 16], 20
    ; 4) loop @ edi+20: call ebx (FF D3); add ebx, 0x1000 (81 C3 00 10 00 00); dec ecx (49); jnz -11 (75 F5)
    mov byte  [edi + 20], 0xFF
    mov byte  [edi + 21], 0xD3
    mov byte  [edi + 22], 0x81
    mov byte  [edi + 23], 0xC3
    mov dword [edi + 24], 0x00001000
    mov byte  [edi + 28], 0x49
    mov byte  [edi + 29], 0x75
    mov byte  [edi + 30], 0xF5
    ; 4b) call 0x800010, 0x1000010, 0x1800010, 0x2000010 (linear 0x901000, 0x1101000, 0x1901000, 0x2101000)
    mov byte  [edi + 31], 0xE8
    mov dword [edi + 32], 0x00800010 - 0x16034
    mov byte  [edi + 36], 0xE8
    mov dword [edi + 37], 0x01000010 - 0x16039
    mov byte  [edi + 41], 0xE8
    mov dword [edi + 42], 0x01800010 - 0x1603E
    mov byte  [edi + 46], 0xE8
    mov dword [edi + 47], 0x02000010 - 0x16043
    ; 5) mov dword [0x51404], 0  (C7 05 04 14 05 00 00 00 00 00) -> unmap VA 0x101000 (PTE 0x101)!
    mov byte  [edi + 51], 0xC7
    mov byte  [edi + 52], 0x05
    mov dword [edi + 53], 0x00051404
    mov dword [edi + 57], 0x00000000
    ; 6) call 0x00000008 (PC=0x16010+61=0x1604D, next=0x16052 -> MUST #PF on 0x101000!)
    mov byte  [edi + 61], 0xE8
    mov dword [edi + 62], 0x00000008 - 0x16052
    ; 7) retf (CB)
    mov byte  [edi + 66], 0xCB

    mov dword [0x2C200], 0          ; pf_cnt
    mov dword [0x2C204], 0          ; pf_cr2
    call 0x0018:0x00016010

    cmp dword [0x2C200], 1
    jne fail_10c
    cmp dword [0x2C204], 0x00101000
    jne fail_10c

    mov eax, 0xCAFE0010
    xor edx, edx
    EXIT_OK

pf_isr:
    ; Stack: [ESP+0]=err, [ESP+4]=EIP, [ESP+8]=CS, [ESP+12]=EFLAGS
    push eax
    inc dword [0x2C200]
    mov eax, cr2
    mov [0x2C204], eax
    ; Remap VA 0x101000 so instruction completes cleanly!
    mov dword [0x51404], 0x00101007
    pop eax
    add esp, 4
    iretd

fail_10a_pre:
    mov edx, 0x10A0
    EXIT_OK
fail_10a:
    mov edx, 0x10A1
    EXIT_OK
fail_10b_pre:
    mov edx, 0x10B0
    EXIT_OK
fail_10b_std:
    mov edx, 0x10B1
    EXIT_OK
fail_10b_popf:
    mov edx, 0x10B2
    EXIT_OK
fail_10c:
    mov edx, 0x10C1
    EXIT_OK
bad_fault:
    mov edx, 0xBA10
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    ; 0x18: 32-bit code, base=0x00100FF0, limit=0xFFFFF (G=1, D=1)
    ;   base[15:0]=0x0FF0, base[23:16]=0x10, base[31:24]=0x00 -> 0x00CF9A100FF0FFFF
    dq 0x00CF9A100FF0FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w10_uop_cache_coherence", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0010, f"W10 failed: {regs}"
    print("  PASS  [W10] uop_cache L1I-inclusion + DF (STD/POPFD) + non-aligned CS.base page-crossing")


# ============================================================================
# [W11] Near CALL / RET / JMP Past CS.limit -> Atomic #GP(0) at Branch EIP
#       (ESP and Stack Memory MUST Remain Completely Unmodified!)
# ============================================================================
def test_w11_near_branch_cs_limit_gp():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    SET_IDT 13, gp_isr

    ; Copy test routine into CS=0x18 (base=0, limit=0x1FFFF = 128 KiB!)
    ; Actually code is at 0x00008000 (< 0x1FFFF), so we can execute directly in CS=0x18!
    mov dword [0x2C300], 0          ; gp_cnt
    call 0x0018:cs_lim_tests

    cmp dword [0x2C300], 3
    jne fail_11_cnt
    mov eax, 0xCAFE0011
    xor edx, edx
    EXIT_OK

cs_lim_tests:
    ; ---- Test 1: Near CALL rel32 past CS.limit (0x20010 > 0x1FFFF) ----
    mov ebp, esp
    mov dword [0x2C304], call_lim_site
    mov dword [0x2C308], after_call_lim
    mov dword [0x2C30C], ebp
call_lim_site:
    call 0x00020010                 ; MUST #GP(0) at call_lim_site with ESP==ebp (never pushes ret_ip!)
    jmp fail_11_call
after_call_lim:
    cmp esp, ebp
    jne fail_11_call_esp
    ; Verify [ebp-4] was overwritten ONLY by #GP's own EFLAGS (bit 1 == 1), NOT by call_lim_site+5!
    cmp dword [esp - 4], call_lim_site + 5
    je fail_11_call_stk

    ; ---- Test 2: Near RET to target > CS.limit (0x20020 > 0x1FFFF) ----
    push dword 0x00020020
    mov ebp, esp                    ; expected ESP untouched by faulting RET!
    mov dword [0x2C304], ret_lim_site
    mov dword [0x2C308], after_ret_lim
    mov dword [0x2C30C], ebp
ret_lim_site:
    ret                             ; MUST #GP(0) at ret_lim_site with ESP==ebp!
    jmp fail_11_ret
after_ret_lim:
    cmp esp, ebp
    jne fail_11_ret_esp
    add esp, 4                      ; clean up pushed 0x20020

    ; ---- Test 3: Near JMP rel32 past CS.limit (0x20030 > 0x1FFFF) ----
    mov ebp, esp
    mov dword [0x2C304], jmp_lim_site
    mov dword [0x2C308], after_jmp_lim
    mov dword [0x2C30C], ebp
jmp_lim_site:
    jmp 0x00020030                  ; MUST #GP(0) at jmp_lim_site!
    jmp fail_11_jmp
after_jmp_lim:
    retf

gp_isr:
    ; Same-priv (CPL=0 -> CPL=0): [ESP+0]=err, [ESP+4]=EIP, [ESP+8]=CS, [ESP+12]=EFLAGS
    ; Note original pre-fault ESP = ESP + 16!
    push eax
    push ebx
    ; Verify err == 0
    cmp dword [esp + 8], 0
    jne fail_11_err
    ; Verify faulting EIP == expected site
    mov eax, [esp + 12]
    cmp eax, [0x2C304]
    jne fail_11_eip
    ; Verify pre-fault ESP == expected EBP
    lea ebx, [esp + 24]             ; +8 (eax,ebx) + 16 (err,eip,cs,eflags)
    cmp ebx, [0x2C30C]
    jne fail_11_isr_esp
    ; Redirect to recovery label & increment gp_cnt
    inc dword [0x2C300]
    mov eax, [0x2C308]
    mov [esp + 12], eax
    pop ebx
    pop eax
    add esp, 4
    iretd

fail_11_cnt:      mov edx, 0x1101
                  EXIT_OK
fail_11_call:     mov edx, 0x1102
                  EXIT_OK
fail_11_call_esp: mov edx, 0x1103
                  EXIT_OK
fail_11_call_stk: mov edx, 0x1104
                  EXIT_OK
fail_11_ret:      mov edx, 0x1105
                  EXIT_OK
fail_11_ret_esp:  mov edx, 0x1106
                  EXIT_OK
fail_11_jmp:      mov edx, 0x1107
                  EXIT_OK
fail_11_err:      mov edx, 0x1108
                  EXIT_OK
fail_11_eip:      mov edx, 0x1109
                  EXIT_OK
fail_11_isr_esp:  mov edx, 0x110A
                  EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit 4 GB code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit 4 GB data
    ; 0x18: 32-bit code, base=0, limit=0x0001F pages (G=1 -> byte limit 0x0001FFFF = 128 KiB!)
    dq 0x00C09A000000001F
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w11_near_branch_cs_limit_gp", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0011, f"W11 failed: {regs}"
    print("  PASS  [W11] Near CALL/RET/JMP past CS.limit atomic #GP(0) preserving ESP & stack")


# ============================================================================
# [W12] Dynamic Hammock Jcc+MOVZX/MOVSX Upper-16b Zero/Sign-Ext Integrity,
#       13-Byte 2-Prefix Immediate Preservation, and Precise EFLAGS on #PF (DFE)
# ============================================================================
def test_w12_hammock_movzx_13b_dfe():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    SET_IDT 14, pf_isr
    SET_IDT 6,  bad_fault
    SET_IDT 13, bad_fault

    ; ---- W12A: Even short Jcc +3 followed by 32-bit MOVZX/MOVSX r32, r8/r16 ----
    ; Must execute cleanly from BOTH DEC_MODE (1st iter) and uop_cache (subsequent iters)!
    mov ebp, 16
.ham_loop:
    ; Test 1: JZ +3; MOVZX EAX, BL (ZF=0 -> MUST execute and clear EAX[31:16]!)
    mov eax, 0x3238DEAD
    mov ebx, 0x112233A1
    test ebx, ebx               ; ZF=0
    db 0x74, 0x03               ; jz +3
    db 0x0F, 0xB6, 0xC3         ; movzx eax, bl -> MUST == 0x000000A1 (NOT 0x323800A1!)
    cmp eax, 0x000000A1
    jne fail_12_movzx8

    ; Test 2: JZ +3; MOVSX EAX, BL (ZF=0 -> MUST sign-extend to 0xFFFFFFA1!)
    mov eax, 0x32380000
    mov ebx, 0x000000A1
    test ebx, ebx               ; ZF=0
    db 0x74, 0x03               ; jz +3
    db 0x0F, 0xBE, 0xC3         ; movsx eax, bl -> MUST == 0xFFFFFFA1 (NOT 0x3238FFA1!)
    cmp eax, 0xFFFFFFA1
    jne fail_12_movsx8

    ; Test 3: JB +3; MOVZX EAX, BX (CF=0 -> MUST clear EAX[31:16]!)
    mov eax, 0xCAFEBEEF
    mov ebx, 0x12345678
    clc                         ; CF=0
    db 0x72, 0x03               ; jb +3
    db 0x0F, 0xB7, 0xC3         ; movzx eax, bx -> MUST == 0x00005678!
    cmp eax, 0x00005678
    jne fail_12_movzx16

    ; Test 4: JLE +3; MOVSX EAX, BX (ZF=0, SF==OF -> MUST sign-extend to 0xFFFF8001!)
    mov eax, 0x11112222
    mov ebx, 0x00008001
    mov ecx, 5
    cmp ecx, 2                  ; > (not <=)
    db 0x7E, 0x03               ; jle +3
    db 0x0F, 0xBF, 0xC3         ; movsx eax, bx -> MUST == 0xFFFF8001!
    cmp eax, 0xFFFF8001
    jne fail_12_movsx16

    ; Test 5: Taken branch (JZ +3 with ZF=1) -> MUST preserve old EAX!
    mov eax, 0x3238DEAD
    xor ecx, ecx                ; ZF=1
    db 0x74, 0x03               ; jz +3 (TAKEN!)
    db 0x0F, 0xB6, 0xC3         ; movzx eax, bl (skipped!)
    cmp eax, 0x3238DEAD
    jne fail_12_taken

    dec ebp
    jnz .ham_loop

    ; ---- W12B: 13-byte 2-prefix instruction (26 3E C7 84 24 <disp32> <imm32>) ----
    ; Must preserve imm[31:24] = 0xC1 (NOT truncate to 0x00!)
    mov esi, 0x2D000
    mov dword [esi], 0x00000000
    mov ebp, esp
    mov esp, 0x2CFC0            ; ESP + 0x40 = 0x2D000
    ; 26 3E = 2 prefixes (ES:, DS:), C7 84 24 = MOV DWORD [ESP+disp32], imm32 (13 bytes total!)
    db 0x26, 0x3E, 0xC7, 0x84, 0x24
    dd 0x00000040               ; disp32 = +0x40
    dd 0xC1485FE5               ; imm32 = 0xC1485FE5!
    mov esp, ebp
    cmp dword [0x2D000], 0xC1485FE5
    jne fail_12_13b

    ; ---- W12C: Precise EFLAGS saved on #PF stack against Dead-Flag Elimination ----
    ; Identity-map first 4 MiB, leave VA 0x200000 unmapped!
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [0x30000], 0x00031007
    mov edi, 0x31000
    xor ebx, ebx
    mov ecx, 1024
.pt_w12:
    mov eax, ebx
    or  eax, 0x00000007
    mov [edi], eax
    add ebx, 0x1000
    add edi, 4
    loop .pt_w12
    mov dword [0x31000 + 0x200*4], 0x00000000 ; unmap VA 0x200000!
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; Place a clean 4-uop bundle: ADD (sets ZF=0, CF=1), MOV [0x200000] (#PF!), XOR (kills flags!)
    mov dword [0x2D010], 0      ; saved EFLAGS from #PF ISR
    mov esi, 0x200000
    xor ecx, ecx                ; pre-state: ZF=1, CF=0!
    mov eax, 0xFFFFFFFF
    align 16
    add eax, 2                  ; MUST set ZF=0, CF=1 (and NOT be killed by DFE!)
    mov ebx, [esi]              ; takes #PF!
    xor edx, edx                ; later flag overwrite (would trigger buggy DFE on ADD!)
    ; Check saved EFLAGS captured by #PF ISR: ZF(bit6)==0 and CF(bit0)==1!
    mov eax, [0x2D010]
    test eax, 0x40              ; ZF MUST be 0!
    jnz fail_12_dfe_zf
    test eax, 0x01              ; CF MUST be 1!
    jz  fail_12_dfe_cf

    mov eax, 0xCAFE0012
    xor edx, edx
    EXIT_OK

pf_isr:
    ; [ESP+0]=err, [ESP+4]=EIP, [ESP+8]=CS, [ESP+12]=EFLAGS
    push eax
    mov eax, [esp + 16]         ; saved EFLAGS!
    mov [0x2D010], eax
    ; Map VA 0x200000 -> PA 0x00050000 so retry succeeds
    mov dword [0x31000 + 0x200*4], 0x00050007
    invlpg [0x200000]
    pop eax
    add esp, 4
    iretd

bad_fault:        mov edx, 0x12FF
                  EXIT_OK
fail_12_movzx8:   mov edx, 0x1201
                  EXIT_OK
fail_12_movsx8:   mov edx, 0x1202
                  EXIT_OK
fail_12_movzx16:  mov edx, 0x1203
                  EXIT_OK
fail_12_movsx16:  mov edx, 0x1204
                  EXIT_OK
fail_12_taken:    mov edx, 0x1205
                  EXIT_OK
fail_12_13b:      mov edx, 0x1206
                  EXIT_OK
fail_12_dfe_zf:   mov edx, 0x1207
                  EXIT_OK
fail_12_dfe_cf:   mov edx, 0x1208
                  EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w12_hammock_movzx_13b_dfe", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0012, f"W12 failed: {regs}"
    print("  PASS  [W12] Hammock Jcc+MOVZX/MOVSX + 13-byte 2-prefix imm32 + Precise #PF EFLAGS (DFE)")


# ============================================================================
# [W13] Paged Non-Contiguous 4 KiB Cross-Page Load mem_viol (PFN1) &
#       Multi-Beat False Cross-Page Store Forwarding Immunity (PFN0+1 Alias)
# ============================================================================
def test_w13_cross_page_load_viol_and_false_fwd():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Identity map first 4 MiB, then remap:
    ;   VA 0x100000 -> PA 0x060000 (PFN0 = 0x60)
    ;   VA 0x101000 -> PA 0x080000 (PFN1 = 0x80 != PFN0+1)
    ;   VA 0x102000 -> PA 0x070000 (PFN_X = 0x70)
    ;   VA 0x103000 -> PA 0x061000 (PFN0 + 1 = 0x61! False-alias target!)
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [0x30000], 0x00031007
    mov edi, 0x31000
    xor ebx, ebx
    mov ecx, 1024
.pt_w13:
    mov eax, ebx
    or  eax, 0x00000007
    mov [edi], eax
    add ebx, 0x1000
    add edi, 4
    loop .pt_w13
    mov dword [0x31000 + 0x100*4], 0x00060007
    mov dword [0x31000 + 0x101*4], 0x00080007
    mov dword [0x31000 + 0x102*4], 0x00070007
    mov dword [0x31000 + 0x103*4], 0x00061007

    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; Warm D-TLB for all 4 pages + both cross-page pairs
    mov dword [0x100FFC], 0x11220000
    mov dword [0x101000], 0x00003344
    mov eax, [0x100FFE]
    mov dword [0x102FFC], 0x77880000
    mov dword [0x103000], 0x00005566
    mov eax, [0x102FFE]

    ; ---- W13A: Older non-cross-page store to PFN1:0x000 (VA 0x101000) resolves LATE ----
    ; Younger cross-page load [0x100FFE] (PFN0:0xFFE -> PFN1:0x001) issues EARLY!
    ; MUST detect mem_viol on PFN1 and reload 0xAABB1122 (NOT stale 0x33441122!)
    mov esi, 0x100FFE
    mov ebp, 16
.w13a_loop:
    mov dword [0x100FFC], 0x11220000
    mov dword [0x101000], 0x00003344
    ; Dependent imul chain delays store AGU so younger cross-page load speculates ahead!
    mov eax, 1
    imul eax, eax, 1
    imul eax, eax, 1
    imul eax, eax, 1
    imul eax, eax, 1
    add eax, 0x100FFF               ; EAX = 0x101000 (PFN1:0x000, non-crossing store!)
    mov word [eax], 0xAABB          ; Writes PFN1:0x000..001 late!
    mov ecx, [esi]                  ; Cross-page load PFN0:0xFFE..PFN1:0x001 -> MUST == 0xAABB1122!
    cmp ecx, 0xAABB1122
    jne fail_13a
    dec ebp
    jnz .w13a_loop

    ; ---- W13B: Older cross-page store [0x100FFE] (PFN0->PFN1, sq.addr_p3 falsely = PFN0+1:0x001!) ----
    ; Younger cross-page load [0x102FFE] (Beat 0 = PFN_X:0xFFE, Beat 1 = PFN0+1:0x000!)
    ; Store AGU resolves right between Beat 0 and Beat 1 -> Beat 1 MUST NOT falsely forward from sq.addr_p3!
    mov edi, 0x102FFE
    mov ebp, 24
.w13b_loop:
    mov dword [0x100FFC], 0x11220000
    mov dword [0x101000], 0x00003344
    mov dword [0x102FFC], 0x77880000
    mov dword [0x103000], 0x00005566
    ; Short delay so cross-page store resolves while younger cross-page load is between Beat 0 & Beat 1
    mov eax, 1
    imul eax, eax, 1
    add eax, 0x100FFD               ; EAX = 0x100FFE (PFN0->PFN1 cross-page store!)
    mov dword [eax], 0xDEADBEEF     ; Does NOT touch PFN0+1 (VA 0x103000)!
    mov edx, [edi]                  ; Beat 0=PFN_X:FFE(7788), Beat 1=PFN0+1:000(5566) -> MUST == 0x55667788!
    cmp edx, 0x55667788
    jne fail_13b
    dec ebp
    jnz .w13b_loop

    mov eax, 0xCAFE0013
    xor edx, edx
    EXIT_OK

fail_13a:
    mov edx, 0x1301
    EXIT_OK
fail_13b:
    mov edx, 0x1302
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w13_cross_page_load_viol_and_false_fwd", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0013, f"W13 failed: {regs}"
    print("  PASS  [W13] Cross-page load PFN1 mem_viol + multi-beat PFN0+1 false-forward immunity")


# ============================================================================
# [W14] Ring-3 INT n Contributory IDT-Limit #GP(vec*8+2) (Stale is_sw_int_q -> #DF bug)
#       + Outer-Privilege 16-bit RETF to 16-bit Stack (B=0) Preserving ESP[31:16]
# ============================================================================
def test_w14_ring3_int_fault_and_retf16_esp_hi():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Clear IDT & TSS
    mov edi, 0x20000
    xor eax, eax
    mov ecx, 512
    rep stosd
    mov edi, 0x28000
    mov ecx, 64
    rep stosd

    ; Setup 32-bit TSS at 0x28000: ESP0=0x29F00, SS0=0x10
    mov dword [0x28004], 0x29F00
    mov word  [0x28008], 0x0010
    mov word  [0x28066], 0x0068
    mov ax, 0x28
    ltr ax

    ; Install IDT: #DF (vec 8), #GP (vec 13, DPL=0), and user syscall INT 0x30 (DPL=3)
    ; IMPORTANT: Set IDTR limit = 0x31*8 - 1 = 0x0187 so INT 0x4B exceeds IDT limit!
    SET_IDT 8,  df_fail
    SET_IDT 13, gp_isr
    ; INT 0x30 with DPL=3 (0xEE00) so Ring-3 can return cleanly to Ring-0!
    mov eax, done_isr
    mov word [0x20000 + 0x30*8 + 0], ax
    mov word [0x20000 + 0x30*8 + 2], 0x0008
    mov word [0x20000 + 0x30*8 + 4], 0xEE00
    shr eax, 16
    mov word [0x20000 + 0x30*8 + 6], ax
    lidt [short_idtr]

    ; ---- W14A: Enter Ring-3 (32-bit CS=0x1B, SS=0x23) and execute INT 0x4B (beyond IDT limit!) ----
    ; Must enter Ring-0 gp_isr with err == (0x4B << 3) | 2 == 0x025A, NOT #DF!
    mov dword [0x2C400], 0          ; gp_seen
    mov dword [0x2C404], 0          ; stage = 0
    mov ax, 0x23
    mov ds, ax
    mov es, ax
    push dword 0x0023               ; Ring-3 SS
    push dword 0x2AF00              ; Ring-3 ESP
    push dword 0x00000202           ; EFLAGS
    push dword 0x001B               ; Ring-3 CS32
    push dword r3_int4b             ; Ring-3 EIP
    iretd

r3_int4b:
    int 0x4B                        ; Beyond IDT limit -> #GP(0x025A), MUST NOT #DF!
r3_after_int4b:
    int 0x30                        ; Return to Ring-0!

gp_isr:
    ; Ring-3 -> Ring-0 #GP: [ESP+0]=err, [ESP+4]=EIP, [ESP+8]=CS, [ESP+12]=EFLAGS
    push eax
    mov eax, [esp + 4]              ; err code
    cmp eax, 0x025A
    jne fail_14_err
    mov eax, [esp + 8]              ; faulting EIP
    cmp eax, r3_int4b
    jne fail_14_eip
    inc dword [0x2C400]
    mov dword [esp + 8], r3_after_int4b
    pop eax
    add esp, 4
    iretd

done_isr:
    cmp dword [0x2C404], 1
    je  check_w14b
    cmp dword [0x2C400], 1
    jne fail_14_cnt

    ; ---- W14B: Outer-Privilege 16-bit RETF (66 CB) from 32-bit Ring-0 to 16-bit Ring-3 SS (B=0) ----
    ; Put a 16-bit Ring-0 SS (base=0x20000, B=0) with ESP=0xCAFE9E00, push 16-bit frame, do 66 CB!
    mov ax, 0x30                    ; Ring-0 16-bit SS (base=0x20000, B=0)
    mov ss, ax
    mov esp, 0xCAFE9E00             ; SP=0x9E00 (lin=0x29E00), ESP[31:16]=0xCAFE!
    mov dword [0x2C404], 1          ; stage = 1 (next INT 0x30 checks W14B)
    push word 0x0043                ; Ring-3 16-bit SS (sel 0x43, base=0x20000, B=0)
    push word 0xA800                ; Ring-3 16-bit SP = 0xA800
    push word 0x003B                ; Ring-3 16-bit CS (sel 0x3B, base=0x00000, D=0)
    push word r3_16_target          ; Ring-3 16-bit IP
    db 0x66, 0xCB                   ; 16-bit RETF in 32-bit CS -> Ring-3 16-bit!

BITS 16
r3_16_target:
    ; Check full 32-bit ESP: SP MUST == 0xA800 AND ESP[31:16] MUST == 0xCAFE!
    mov eax, esp
    mov edx, 0x2C410
    mov [ds:edx], eax
    int 0x30                        ; Back to Ring-0 (32-bit TSS SS0=0x10, ESP0=0x29F00)!

BITS 32
check_w14b:
    mov ax, 0x10
    mov ds, ax
    cmp dword [0x2C410], 0xCAFEA800
    jne fail_14_esp_hi
    mov eax, 0xCAFE0014
    xor edx, edx
    EXIT_OK

df_fail:          mov edx, 0x14DF
                  EXIT_OK
fail_14_err:      mov edx, 0x1401
                  EXIT_OK
fail_14_eip:      mov edx, 0x1402
                  EXIT_OK
fail_14_cnt:      mov edx, 0x1403
                  EXIT_OK
fail_14_esp_hi:   mov edx, 0x1404
                  EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 Ring-0 32-bit CS
    dq 0x00CF92000000FFFF           ; 0x10 Ring-0 32-bit DS/SS
    dq 0x00CFFA000000FFFF           ; 0x18 (0x1B) Ring-3 32-bit CS
    dq 0x00CFF2000000FFFF           ; 0x20 (0x23) Ring-3 32-bit DS/SS
    dq 0x0000890280000067           ; 0x28 32-bit TSS @ 0x28000
    dq 0x000092020000FFFF           ; 0x30 Ring-0 16-bit SS (base=0x20000, B=0)
    dq 0x0000FA000000FFFF           ; 0x38 (RPL3=0x3B) Ring-3 16-bit CS (base=0, D=0)
    dq 0x0000F2020000FFFF           ; 0x40 (RPL3=0x43) Ring-3 16-bit SS (base=0x20000, B=0)
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
short_idtr:
    dw 0x31*8 - 1                   ; Only vectors 0..0x30 valid; 0x4B -> #GP(0x025A)!
    dd 0x20000
"""
    regs, _, _ = run_asm("w14_ring3_int_fault_and_retf16_esp_hi", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0014, f"W14 failed: {regs}"
    print("  PASS  [W14] Ring-3 INT n IDT-limit #GP(0x025A) (no #DF) + 16-bit outer RETF ESP[31:16]")


def test_w15_ftb_stale_no_phantom_pf():
    """[W15] Stale FTB/RAS across CS/CR3/Ring switch must NEVER launch an unabortable CLI_IF
    page-table walk or inject a phantom #PF into Ring-3 / 16-bit code."""
    asm = PM32_PROLOG + r"""
    ENTER_PM32
    ; Set up identity page tables for 0x00000000..0x00040000 (User+RW) at PD=0x30000, PT0=0x31000
    ; Leave 0x00100000..0x00100FFF Supervisor-only (U=0) and 0x00200000.. unmapped (P=0)!
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [0x30000], 0x00031007         ; PD[0] -> PT0 (P|RW|U)
    xor ecx, ecx
.fill_pt0:
    mov eax, ecx
    shl eax, 12
    or eax, 0x07                            ; P|RW|U
    mov [0x31000 + ecx*4], eax
    inc ecx
    cmp ecx, 64                             ; map 0..256 KiB as User+RW
    jb .fill_pt0
    ; Map 0x00100000 (PT index 0x100) as Supervisor-only (U=0, P|RW = 0x03)
    mov dword [0x31000 + 0x100*4], 0x00100003
    ; Map 0x00101000 (PT index 0x101) as Supervisor-only
    mov dword [0x31000 + 0x101*4], 0x00101003
    ; Leave 0x00200000 (PT index 0x200) NOT PRESENT (0)

    ; Install #PF (14) and Ring-3 return INT 0x30 (DPL=3)
    SET_IDT 14, pf_handler_15
    mov eax, r3_done_15
    mov word [0x20000 + 0x30*8 + 0], ax
    mov word [0x20000 + 0x30*8 + 2], 0x0008
    mov word [0x20000 + 0x30*8 + 4], 0xEE00 ; 32-bit int gate, DPL=3
    shr eax, 16
    mov word [0x20000 + 0x30*8 + 6], ax
    lidt [idtr]

    ; Setup TSS @ 0x28000 (ESP0=0x27000, SS0=0x10)
    mov edi, 0x28000
    xor eax, eax
    mov ecx, 26
    rep stosd
    mov dword [0x28004], 0x27000
    mov word  [0x28008], 0x0010
    mov ax, 0x28
    ltr ax

    ; Copy Ring-0 training loop to 0x00100000 (CS_0x30 has base=0x00100000, so EIP=0x0020!)
    ; At EIP=0x0020: jmp short +64 (or jmp 0x00200035? Wait: jump to 0x00100060 which loops!)
    ; Even better: put a 32-bit Ring-0 code snippet at linear 0x100000 (EIP=0..0x80 via sel 0x30):
    ;   0x0000: mov ecx, 8
    ;   0x0005: jmp 0x00000040  (E9 36 00 00 00) -> trains FTB at EIP=0x0005 -> target 0x00000040
    ;   0x0040: dec ecx; jnz 0x0005; retf
    mov edi, 0x100000
    mov ecx, 64
    mov eax, 0x90909090
    rep stosd
    ; Code at linear 0x100000 (CS=0x30, base=0x100000):
    ;   0x0000: B9 08 00 00 00          mov ecx, 8
    ;   0x0005: E9 36 00 00 00          jmp 0x0040   <-- trains FTB @ EIP=0x0005
    ;   0x0040: 49 75 C3 CB             dec ecx; jnz 0x0005; retf
    mov byte  [0x100000], 0xB9
    mov dword [0x100001], 8
    mov byte  [0x100005], 0xE9
    mov dword [0x100006], 0x36
    mov byte  [0x100040], 0x49
    mov byte  [0x100041], 0x75
    mov byte  [0x100042], 0xC3
    mov byte  [0x100043], 0xCB

    ; Copy Ring-3 code to linear 0x00038000 (CS=0x3B, base=0x00038000, User+RW!):
    ; Put a 7-byte instruction RIGHT at EIP=0x0004 (so EIP=0x0005 is MID-INSTRUCTION!):
    ;   0x0000: 90 90 90 90
    ;   0x0004: C7 05 00 90 03 00 78 56 34 12  mov dword [0x39000], 0x12345678 (10B across EIP=5!)
    ;   0x000E: CD 30                          int 0x30
    ; Note: If stale FTB @ EIP=0x0005 survived CS/Ring switch, it would truncate at EIP=5 and
    ; steer F1 to target 0x00000040 (or a bogus target)! Also test Ring-3 CS base=0x38000 where
    ; target 0x001C8040 (= 0x38000 + 0x1C8040 = 0x200040, NOT PRESENT!) would cause phantom #PF!
    ; So train Ring-0 FTB @ EIP=0x0005 to jump to 0x001C8040? Even simpler:
    ; Map 0x002C8040? No! Map 0x00100000..0x00101FFF and put Ring-0 jmp at EIP=0x0005 -> 0x00001040
    ; (linear 0x101040 = Supervisor-only present), while in Ring-3 CS base=0x00038000,
    ; linear 0x00038000 + 0x00001040 = 0x00039040... make 0x00039000 NOT PRESENT in PT0!!
    mov dword [0x31000 + 0x39*4], 0x00000000  ; Linear 0x00039000..0x00039FFF NOT PRESENT!
    ; Update Ring-0 loop target from 0x40 to 0x1040 (disp32 = 0x1040 - 0x000A = 0x1036)
    mov dword [0x100006], 0x1036
    mov byte  [0x101040], 0x49              ; dec ecx
    mov byte  [0x101041], 0x0F              ; jnz rel32 -> 0x0005 (disp = 0x0005 - 0x1047 = -0x1042)
    mov byte  [0x101042], 0x85
    mov dword [0x101043], -0x1042
    mov byte  [0x101047], 0xCB              ; retf

    ; Ring-3 code at 0x00038000 (CS=0x3B, base=0x00038000, limit=0xFFFFF):
    ;   0x0000: 90 90 90 90
    ;   0x0004: 81 C3 78 56 34 12   add ebx, 0x12345678 (6B: spans EIP=0x0004..0x0009, mid-insn at 5!)
    ;   0x000A: CD 30               int 0x30
    mov edi, 0x38000
    mov ecx, 16
    mov eax, 0x90909090
    rep stosd
    mov byte  [0x38004], 0x81
    mov byte  [0x38005], 0xC3
    mov dword [0x38006], 0x12345678
    mov byte  [0x3800A], 0xCD
    mov byte  [0x3800B], 0x30

    ; Clear PF counter
    mov dword [0x29000], 0

    ; Enable Paging (CR3=0x30000, CR0.PG=1)
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80000000
    mov cr0, eax
    jmp 0x08:.pg_on
.pg_on:
    ; Train FTB in Ring-0 CS=0x30 (base=0x100000): EIP=0x0005 -> 0x00001040 (8 iterations!)
    call 0x30:0x0000

    ; Now IRETD to Ring-3 CS=0x3B (base=0x38000), EIP=0x0000, SS=0x23, ESP=0x37000
    ; If FTB @ EIP=0x0005 is NOT flushed or CLI_IF is not aborted on d1_false_ftb_trunc,
    ; F1 steers to 0x38000 + 0x1040 = 0x39040 (NOT PRESENT!) -> PHANTOM #PF!!
    mov ax, 0x23
    mov ds, ax
    mov es, ax
    xor ebx, ebx
    push dword 0x23
    push dword 0x37000
    push dword 0x00000202
    push dword 0x3B
    push dword 0x0000
    iretd

pf_handler_15:
    mov ax, 0x10
    mov ds, ax
    inc dword [0x29000]
    mov edx, 0x1501                         ; FAIL: Phantom #PF occurred!
    mov ecx, cr2
    EXIT_OK

r3_done_15:
    mov ax, 0x10
    mov ds, ax
    cmp dword [0x29000], 0
    jne fail_15_pf
    cmp ebx, 0x12345678
    jne fail_15_ebx
    mov eax, 0xCAFE0015
    xor edx, edx
    EXIT_OK
fail_15_pf:
    mov edx, 0x1502
    EXIT_OK
fail_15_ebx:
    mov edx, 0x1503
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 Ring-0 flat CS
    dq 0x00CF92000000FFFF           ; 0x10 Ring-0 flat DS/SS
    dq 0x00CFFA000000FFFF           ; 0x18 Ring-3 flat CS
    dq 0x00CFF2000000FFFF           ; 0x20 (0x23) Ring-3 flat DS/SS
    dq 0x0000890280000067           ; 0x28 32-bit TSS @ 0x28000
    dq 0x00CF9A100000FFFF           ; 0x30 Ring-0 32-bit CS (base=0x00100000)
    dq 0x00CFFA038000FFFF           ; 0x38 (0x3B) Ring-3 32-bit CS (base=0x00038000)
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w15_ftb_stale_no_phantom_pf", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0015, f"W15 failed: {regs}"
    print("  PASS  [W15] Stale FTB/RAS across CS/Ring switch: zero phantom CLI_IF #PF")


def test_w16_cold_code_smc_and_sq_coherence():
    """[W16] Cold-page Self-Modifying Code (never fetched before, absent from Bloom filter) +
    back-to-back MOV [cold]; CALL cold (SQ-to-L1I coherence & same-cycle L1I snoop)."""
    asm = PM32_PROLOG + r"""
    ENTER_PM32
    ; Set up identity paging 0..2 MiB
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [0x30000], 0x00031007
    xor ecx, ecx
.pt_loop:
    mov eax, ecx
    shl eax, 12
    or eax, 0x07
    mov [0x31000 + ecx*4], eax
    inc ecx
    cmp ecx, 512
    jb .pt_loop
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80000000
    mov cr0, eax
    jmp 0x08:.pg_on
.pg_on:
    ; Pre-populate 16 distinct COLD 64-byte-spaced code stubs at 0x00150000..0x001503FF
    ; with stale `B8 01 00 D0 BA C3` (mov eax, 0xBAD00001; ret) — NEVER fetched yet!
    mov edi, 0x150000
    mov ecx, 16
.init_stubs:
    mov byte  [edi + 0], 0xB8
    mov dword [edi + 1], 0xBAD00001
    mov byte  [edi + 5], 0xC3
    add edi, 64
    dec ecx
    jnz .init_stubs

    ; Evict L1D by reading 256 KiB from 0x00080000..0x000BFFFF so every patch store is an L1D MISS!
    mov esi, 0x80000
    mov ecx, 8192
    xor eax, eax
.evict_l1d:
    add eax, [esi]
    add esi, 32
    dec ecx
    jnz .evict_l1d

    ; Pass 1 (COLD L1I + COLD L1D): patch immediate and IMMEDIATELY call the stub!
    mov esi, 0x150000
    mov ebx, 0xCAFE0000
    mov ecx, 16
.cold_loop:
    mov [esi + 1], ebx                      ; cold L1I + cold L1D store!
    call esi                                ; immediate indirect CALL to freshly patched cold stub!
    cmp eax, ebx
    jne fail_16_cold
    inc ebx
    add esi, 64
    dec ecx
    jnz .cold_loop

    ; Pass 2 (HOT L1I + HOT L1D): re-patch same 16 stubs and immediately call (tests F2-vs-snoop race!)
    mov esi, 0x150000
    mov ebx, 0xBEEF0100
    mov ecx, 16
.hot_loop:
    mov [esi + 1], ebx
    call esi
    cmp eax, ebx
    jne fail_16_hot
    inc ebx
    add esi, 64
    dec ecx
    jnz .hot_loop

    mov eax, 0xCAFE0016
    xor edx, edx
    EXIT_OK
fail_16_cold:
    mov edx, 0x1601
    EXIT_OK
fail_16_hot:
    mov edx, 0x1602
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w16_cold_code_smc_and_sq_coherence", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0016, f"W16 failed: {regs}"
    print("  PASS  [W16] Cold-page SMC (0 Bloom hit + L1D miss SQ->L1I) & Hot F2-vs-snoop race")


def test_w17_atomic_frstor_arpl_v86_conf_and_4m_pse():
    """[W17] Atomic cross-page FRSTOR #PF + Atomic ARPL [mem] write-#PF ZF preservation +
    V86 INT to conforming CS #GP + 4 MiB PSE clean->dirty update (no duplicate TLB PFN corruption)."""
    asm = PM32_PROLOG + r"""
    ENTER_PM32
    ; Identity page tables: PD=0x30000, PT0=0x31000
    ; PD[0] -> 4 KiB pages 0..256 KiB; page 0x3A000 present, page 0x3B000 NOT PRESENT (for FRSTOR);
    ; page 0x3C000 Read-Only (for ARPL with CR0.WP=1);
    ; PD[1] (0x00400000..0x007FFFFF) -> 4 MiB PSE superpage (PS=1, RW=1, U=1, P=1, A=0, D=0)!
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [0x30000], 0x00031007
    mov dword [0x30004], 0x00400087         ; PD[1]: 4 MiB superpage -> PA 0x00400000 (P|RW|U|PS, A=0, D=0)
    xor ecx, ecx
.pt0_fill:
    mov eax, ecx
    shl eax, 12
    or eax, 0x07
    mov [0x31000 + ecx*4], eax
    inc ecx
    cmp ecx, 64
    jb .pt0_fill
    ; Page 0x3B000 NOT PRESENT (for cross-page FRSTOR fault)
    mov dword [0x31000 + 0x3B*4], 0x00000000
    ; Page 0x3C000 Read-Only (P=1, RW=0, U=1 -> 0x05) for ARPL write-#PF under CR0.WP=1
    mov dword [0x31000 + 0x3C*4], 0x0003C005

    ; Prepare valid 108-byte FSAVE image spanning 0x3AFD0..0x3B03B (FPCW=0x027F on page 0x3A, ST regs on 0x3B!)
    ; Must write it BEFORE enabling paging!
    fninit
    fld1
    fld1
    faddp st1, st0                          ; ST(0) = 2.0
    mov word [0x29010], 0x027F
    fldcw [0x29010]                         ; FPCW = 0x027F
    fsave [0x3AFD0]                         ; writes 108B image across 0x3AFD0..0x3B03B
    ; Reset FPU to distinct sentinel state: FPCW = 0x037F, ST(0) = 7.0
    fninit
    mov dword [0x29014], 7
    fild dword [0x29014]                    ; ST(0) = 7.0

    ; Prepare ARPL target at 0x3C000 = 0x0010 (RPL=0)
    mov word [0x3C000], 0x0010

    ; Prepare 4 MiB superpage data at PA 0x00401000
    mov dword [0x401000], 0x55AA1234

    ; Install IDT handlers: #GP (13), #PF (14), and INT 0x32 -> DPL=3 gate to CONFORMING CS 0x30!
    SET_IDT 13, gp_handler_17
    SET_IDT 14, pf_handler_17
    mov eax, conf_target_17
    mov word [0x20000 + 0x32*8 + 0], ax
    mov word [0x20000 + 0x32*8 + 2], 0x0030 ; Conforming DPL=0 CS!
    mov word [0x20000 + 0x32*8 + 4], 0xEE00 ; 32-bit int gate, DPL=3
    shr eax, 16
    mov word [0x20000 + 0x32*8 + 6], ax
    lidt [idtr]

    ; Setup TSS @ 0x28000 (ESP0=0x27000, SS0=0x10)
    mov edi, 0x28000
    xor eax, eax
    mov ecx, 26
    rep stosd
    mov dword [0x28004], 0x27000
    mov word  [0x28008], 0x0010
    mov ax, 0x28
    ltr ax

    ; Enable CR4.PSE (bit 4) + CR0.PG (bit 31) + CR0.WP (bit 16)
    mov eax, cr4
    or eax, 0x10
    mov cr4, eax
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80010000                      ; PG | WP
    mov cr0, eax
    jmp 0x08:.pg_on
.pg_on:
    ; ---- Subtest A: Cross-page FRSTOR [0x3AFD0] -> #PF on page 0x3B000 ----
    mov dword [0x29000], 1                  ; phase = 1 (FRSTOR)
    mov dword [0x29004], 0                  ; pf_cnt = 0
    frstor [0x3AFD0]
    ; Verify FRSTOR succeeded on retry: FPCW == 0x027F and ST(0) == 2
    fnstcw [0x29020]
    cmp word [0x29020], 0x027F
    jne fail_17_frstor_cw
    fistp dword [0x29024]
    cmp dword [0x29024], 2
    jne fail_17_frstor_st
    cmp dword [0x29004], 1
    jne fail_17_frstor_cnt

    ; ---- Subtest B: ARPL [0x3C000], ax (RO page under CR0.WP=1 -> #PF must preserve ZF=0!) ----
    mov dword [0x29000], 2                  ; phase = 2 (ARPL)
    mov dword [0x29004], 0
    mov ax, 0x0013                          ; RPL=3 > mem RPL=0
    or eax, eax                             ; clear ZF (ZF=0)!
    arpl word [0x3C000], ax
    jnz fail_17_arpl_zf                     ; after retry, ZF MUST be 1!
    cmp word [0x3C000], 0x0013
    jne fail_17_arpl_mem
    cmp dword [0x29004], 1
    jne fail_17_arpl_cnt

    ; ---- Subtest D: 4 MiB PSE read (A=1,D=0) then write (A=1,D=1) -> must NOT duplicate TLB! ----
    cmp dword [0x401000], 0x55AA1234
    jne fail_17_pse_rd
    mov dword [0x401000], 0xDEAD4444
    cmp dword [0x401000], 0xDEAD4444
    jne fail_17_pse_wr
    ; Re-read PDE[1] to ensure A=1 and D=1 were written back, and test another offset in same 4M page
    mov dword [0x402000], 0x11223344
    cmp dword [0x402000], 0x11223344
    jne fail_17_pse_wr2

    ; ---- Subtest C: V86 INT 0x32 -> DPL=0 CONFORMING CS 0x30 must raise #GP(0x30)! ----
    ; Put `CD 32` (INT 0x32) at linear 0x00025000 (V86 CS=0x2500, IP=0x0000)
    mov word [0x25000], 0x32CD
    mov dword [0x29000], 3                  ; phase = 3 (V86 conforming INT)
    mov dword [0x29008], 0                  ; gp_seen = 0
    ; IRETD into V86 (VM=1, IOPL=3 so INT 0x32 itself passes IOPL check and hits gate CS check!)
    push dword 0x2500                       ; GS
    push dword 0x2500                       ; FS
    push dword 0x2500                       ; DS
    push dword 0x2500                       ; ES
    push dword 0x2500                       ; SS
    push dword 0x0800                       ; ESP
    push dword 0x00023002                   ; EFLAGS: VM=1, IOPL=3, IF=0
    push dword 0x2500                       ; CS
    push dword 0x0000                       ; EIP
    iretd

conf_target_17:
    mov edx, 0x170C                         ; FAIL: V86 entered conforming CS!
    EXIT_OK

gp_handler_17:
    ; Stack: [esp+0]=err, [esp+4]=eip, [esp+8]=cs, [esp+12]=eflags
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    cmp dword [0x29000], 3
    jne fail_17_gp_unexp
    mov eax, [esp + 0]
    and eax, 0xFFFC
    cmp eax, 0x0030                         ; err code must reference selector 0x30!
    jne fail_17_gp_err
    mov eax, 0xCAFE0017
    xor edx, edx
    EXIT_OK

pf_handler_17:
    ; Stack: [esp+0]=err, [esp+4]=eip, [esp+8]=cs, [esp+12]=eflags
    push eax
    push ebx
    inc dword [0x29004]
    cmp dword [0x29000], 1
    je .pf_frstor
    cmp dword [0x29000], 2
    je .pf_arpl
    mov edx, 0x170F
    EXIT_OK
.pf_frstor:
    ; Verify FPCW was NOT mutated to 0x027F and ST(0) is still 7!
    fnstcw [0x29028]
    cmp word [0x29028], 0x037F
    jne fail_17_frstor_dirty_cw
    fist dword [0x2902C]
    cmp dword [0x2902C], 7
    jne fail_17_frstor_dirty_st
    ; Map page 0x3B000 now and invlpg
    mov dword [0x31000 + 0x3B*4], 0x0003B007
    invlpg [0x3B000]
    pop ebx
    pop eax
    add esp, 4
    iretd
.pf_arpl:
    ; Verify saved EFLAGS.ZF (bit 6) on #PF stack frame is STILL 0 (not prematurely set to 1)!
    mov eax, [esp + 8 + 12]                 ; saved EFLAGS
    test eax, 0x40
    jnz fail_17_arpl_dirty_zf
    ; Make page 0x3C000 writable and invlpg
    mov dword [0x31000 + 0x3C*4], 0x0003C007
    invlpg [0x3C000]
    pop ebx
    pop eax
    add esp, 4
    iretd

fail_17_frstor_dirty_cw: mov edx, 0x1701
    EXIT_OK
fail_17_frstor_dirty_st: mov edx, 0x1702
    EXIT_OK
fail_17_frstor_cw:       mov edx, 0x1703
    EXIT_OK
fail_17_frstor_st:       mov edx, 0x1704
    EXIT_OK
fail_17_frstor_cnt:      mov edx, 0x1705
    EXIT_OK
fail_17_arpl_dirty_zf:   mov edx, 0x1706
    EXIT_OK
fail_17_arpl_zf:         mov edx, 0x1707
    EXIT_OK
fail_17_arpl_mem:        mov edx, 0x1708
    EXIT_OK
fail_17_arpl_cnt:        mov edx, 0x1709
    EXIT_OK
fail_17_pse_rd:          mov edx, 0x170A
    EXIT_OK
fail_17_pse_wr:          mov edx, 0x170B
    EXIT_OK
fail_17_pse_wr2:         mov edx, 0x170D
    EXIT_OK
fail_17_gp_unexp:        mov edx, 0x170E
    EXIT_OK
fail_17_gp_err:          mov edx, 0x1710
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 Ring-0 flat CS
    dq 0x00CF92000000FFFF           ; 0x10 Ring-0 flat DS/SS
    dq 0x00CFFA000000FFFF           ; 0x18 Ring-3 flat CS
    dq 0x00CFF2000000FFFF           ; 0x20 Ring-3 flat DS/SS
    dq 0x0000890280000067           ; 0x28 32-bit TSS @ 0x28000
    dq 0x00CF9E000000FFFF           ; 0x30 Ring-0 CONFORMING 32-bit CS (type=0xE)
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w17_atomic_frstor_arpl_v86_conf_4m_pse", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0017, f"W17 failed: {regs}"
    print("  PASS  [W17] Atomic FRSTOR #PF + Atomic ARPL #PF + V86 conforming #GP + 4M PSE")


# ============================================================================
# [W18] Async IRQ Storm + Speculative Mispredict + IMUL Bank-4 + 4M PSE Multi-4K
#       Overlap Invalidation + Invalid Hammock C6 /1 -> #UD
# ============================================================================
def test_w18_async_irq_pipe_freeze_and_pse_overlap():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    SET_IDT 6,  ud_isr
    SET_IDT 32, irq_isr

    ; ---- (A) Invalid C6 /1 inside a 1-instruction hammock (jz +3; C6 C8 55) MUST raise #UD! ----
    mov dword [0x2C500], 0          ; ud_cnt
    xor eax, eax
    cmp eax, 1                      ; ZF=0 -> branch NOT taken -> must execute C6 /1 -> #UD!
    db 0x74, 0x03                   ; jz +3
    db 0xC6, 0xC8, 0x55             ; INVALID C6 /1 (mod=11, reg=1, rm=0, imm8=0x55) -> MUST #UD!
    cmp dword [0x2C500], 1
    jne fail_18_ud

    ; ---- (B) Multi-entry 4 KiB TLB overlap replaced by 4 MiB PSE (A/D WB path!) ----
    ; Identity-map PD @ 0x30000 with PT0 @ 0x31000 for 0..4M and PT1 @ 0x32000 for 4..8M
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x30000], 0x00031007
    mov dword [0x30004], 0x00032007
    mov edi, 0x31000
    xor ecx, ecx
.pt0:
    mov eax, ecx
    shl eax, 12
    or  eax, 7
    stosd
    inc ecx
    cmp ecx, 1024
    jl .pt0
    ; Map 0x400000..0x403FFF to DISTINCT physical pages 0x60000, 0x61000, 0x62000, 0x63000!
    mov edi, 0x32000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x32000], 0x00060007
    mov dword [0x32004], 0x00061007
    mov dword [0x32008], 0x00062007
    mov dword [0x3200C], 0x00063007
    mov dword [0x60000], 0x11111111
    mov dword [0x61000], 0x22222222
    mov dword [0x62000], 0x33333333
    mov dword [0x63000], 0x44444444
    mov dword [0x400000], 0xABCD0000
    mov dword [0x401000], 0xABCD1111
    mov dword [0x402000], 0xABCD2222
    mov dword [0x403000], 0xABCD3333

    ; Enable CR4.PSE (bit 4) + CR0.PG (bit 31)
    mov eax, cr4
    or  eax, 0x10
    mov cr4, eax
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; Touch ALL 4 overlapping 4 KiB pages into D-TLB!
    cmp dword [0x400000], 0x11111111
    jne fail_18_4k
    cmp dword [0x401000], 0x22222222
    jne fail_18_4k
    cmp dword [0x402000], 0x33333333
    jne fail_18_4k
    cmp dword [0x403000], 0x44444444
    jne fail_18_4k

    ; Now switch PDE[1] to a CLEAN (A=0, D=0 -> triggers PW_PDE_WB!) 4 MiB PSE superpage @ phys 0x400000,
    ; and invlpg ONLY 0x400000 (leaving 0x401000..0x403000 in D-TLB!)
    mov dword [0x30004], 0x00400087 ; PS=1, U=1, RW=1, P=1, A=0, D=0
    invlpg [0x400000]

    ; Access 0x400000 (walks PDE -> PW_PDE_WB -> MUST purge ALL 4 overlapping 4K entries 0x401..0x403!)
    cmp dword [0x400000], 0xABCD0000
    jne fail_18_pse
    cmp dword [0x401000], 0xABCD1111
    jne fail_18_pse
    cmp dword [0x402000], 0xABCD2222
    jne fail_18_pse
    cmp dword [0x403000], 0xABCD3333
    jne fail_18_pse

    ; ---- (C) Async IRQ storm amidst alternating mispredicted branches + IMUL Bank-4 writebacks ----
    mov dword [0x2C504], 0          ; irq_cnt
    mov esi, 0x12345678
    mov edi, 0
    mov ecx, 600
    mov al, 85                      ; 85-cycle async IRQ timer (faster than loop, slower than ISR!)
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti
.storm:
    ; Alternating branch outcomes trigger frequent mispredicts + IMUL writes Bank-4 while IRQs hit!
    mov eax, ecx
    imul eax, eax, 0x00010003
    xor esi, eax
    test ecx, 1
    jz .even
    add edi, 3
    jmp .next
.even:
    add edi, 5
.next:
    dec ecx
    jnz .storm
    cli

    ; Verify exact expected arithmetic (esi, edi) & IRQ count!
    ; edi = 300*3 + 300*5 = 2400
    cmp edi, 2400
    jne fail_18_irq_edi
    cmp dword [0x2C504], 15
    jb fail_18_irq_cnt

    ; Recompute expected esi deterministically without IRQs
    mov ebx, 0x12345678
    mov ecx, 600
.chk:
    mov eax, ecx
    imul eax, eax, 0x00010003
    xor ebx, eax
    dec ecx
    jnz .chk
    cmp esi, ebx
    jne fail_18_irq_esi

    mov eax, 0xCAFE0018
    xor edx, edx
    EXIT_OK

ud_isr:
    ; Skip 3-byte invalid C6 C8 55
    inc dword [0x2C500]
    add dword [esp], 3
    iretd

irq_isr:
    push eax
    push edx
    inc dword [0x2C504]
    mov eax, [0x2C504]
    imul eax, eax, 7
    ; Re-arm next async IRQ at varying prime-spaced delay (79..110 cycles)
    and al, 0x1F
    add al, 79
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    pop edx
    pop eax
    iretd

fail_18_ud:      mov edx, 0x1801
    EXIT_OK
fail_18_4k:      mov edx, 0x1802
    EXIT_OK
fail_18_pse:     mov edx, 0x1803
    EXIT_OK
fail_18_irq_edi: mov edx, 0x1804
    EXIT_OK
fail_18_irq_cnt: mov edx, 0x1805
    EXIT_OK
fail_18_irq_esi: mov edx, 0x1806
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w18_async_irq_pipe_freeze_pse_overlap", asm)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0018, f"W18 failed: {regs}"
    print("  PASS  [W18] Async IRQ storm + mispredict/IMUL Bank-4 + 4M PSE multi-4K overlap + C6/1 #UD")


# ============================================================================
# [W19] 3-Way Deadlock Guard (mem_viol + Macro-Fused CMP/Jcc + Async IRQ)
#       + Concurrent SQ Store Drain / L1I ic_snoop_req / PTW A/D WB (SM_ST_DONE)
# ============================================================================
def test_w19_deadlock_guards_and_ptw_sm_st_done():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    SET_IDT 32, irq_isr19

    ; ---- (A) mem_viol + Macro-Fused CMP+Jcc + Tight Async IRQ Storm ----
    ; Delayed store address (via IMUL chain) followed immediately by speculative load
    ; from the exact same address, bracketed by macro-fused CMP+JNE while async IRQs fire!
    mov dword [0x2C600], 0          ; irq_cnt
    mov dword [0x2C610], 0          ; scratch cell for mem_viol aliasing
    mov esi, 0x13579BDF
    mov ecx, 300
    mov al, 53                      ; tight async IRQ timer (53 cycles)
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti
.mv_loop:
    ; Compute delayed alias address eax = 0x2C610 using dependent IMUL chain
    mov eax, ecx
    imul eax, eax, 3
    imul eax, eax, 0                ; forces store-addr resolution well behind load!
    add eax, 0x2C610
    mov edx, ecx
    xor edx, 0xA5A55A5A
    mov [eax], edx                  ; delayed-addr store to [0x2C610]
    mov ebx, [0x2C610]              ; speculative load from [0x2C610] -> triggers mem_viol!
    cmp ebx, edx                    ; macro-fused CMP+JNE right behind mem_viol!
    jne fail_19_mv
    xor esi, ebx
    cmp ecx, 1                      ; second macro-fused CMP+JNE at loop latch
    dec ecx
    jnz .mv_loop
    cli

    cmp dword [0x2C600], 10
    jb fail_19_irq_cnt

    ; Verify deterministic checksum
    mov edi, 0x13579BDF
    mov ecx, 300
.mv_chk:
    mov edx, ecx
    xor edx, 0xA5A55A5A
    xor edi, edx
    dec ecx
    jnz .mv_chk
    cmp esi, edi
    jne fail_19_mv_sum

    ; ---- (B) SQ Store-Drain + Cold L1I Miss (ic_snoop_req) + PTW A/D WB (SM_ST_DONE) ----
    ; Identity-map 0..4 MiB via PD @ 0x30000, PT0 @ 0x31000.
    ; Pages 0x100000..0x117000 (24 pages = 96 KiB >> 16 KiB L1I & 16-entry I-TLB) start with A=0,D=0!
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    ; PDE[0] starts with A=0 (0x00031007 -> PTW must write back A=1 via SM_ST_DONE!)
    mov dword [0x30000], 0x00031007

    mov edi, 0x31000
    xor ecx, ecx
.fill_pt19:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x07                   ; P=1, RW=1, U=1, A=0, D=0!
    stosd
    inc ecx
    cmp ecx, 1024
    jl .fill_pt19

    ; Populate 24 cold code pages at 0x100000 + k*0x1000 (k=0..23):
    ; Each page executes:
    ;   mov dword [0x120000 + k*0x1000], eax  (dirty PTE A/D WB + fills SQ!)
    ;   add eax, 0x11111111
    ;   ret
    xor ecx, ecx
.gen_pages19:
    mov edi, ecx
    shl edi, 12
    add edi, 0x100000               ; code page VA = 0x100000 + k*0x1000
    mov ebx, ecx
    shl ebx, 12
    add ebx, 0x120000               ; data page VA = 0x120000 + k*0x1000 (starts A=0,D=0!)
    ; C7/89 05 <addr32> = mov [addr32], eax (A3 <imm32>)
    mov byte  [edi + 0], 0xA3
    mov dword [edi + 1], ebx
    ; Second store to fill SQ right before next cold L1I fetch: mov [addr32+4], ecx (89 0D <imm32>)
    mov byte  [edi + 5], 0x89
    mov byte  [edi + 6], 0x0D
    lea edx, [ebx + 4]
    mov dword [edi + 7], edx
    ; add eax, 0x11111111 (05 11 11 11 11)
    mov byte  [edi + 11], 0x05
    mov dword [edi + 12], 0x11111111
    ; ret (C3)
    mov byte  [edi + 16], 0xC3
    inc ecx
    cmp ecx, 24
    jl .gen_pages19

    ; Enable paging (CR0.PG=1)
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp 0x08:.pg_on19
.pg_on19:
    ; Run 2 passes across all 24 cold pages with async IRQs active!
    mov dword [0x2C600], 0
    mov al, 67
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti

    mov eax, 0x00000001
    mov ebp, 2
.pass_loop19:
    xor ecx, ecx
.page_loop19:
    ; Issue back-to-back stores to SQ right before calling cold I-TLB + L1I miss page!
    mov [0x2C620], eax
    mov [0x2C624], ecx
    mov ebx, ecx
    shl ebx, 12
    add ebx, 0x100000
    call ebx
    inc ecx
    cmp ecx, 24
    jl .page_loop19
    dec ebp
    jnz .pass_loop19
    cli

    ; Verify eax = 1 + 48 * 0x11111111 = 0x33333331 (mod 2^32: 48*0x11111111 = 0x333333330 -> 0x33333330 + 1)
    cmp eax, 0x33333331
    jne fail_19_sum

    ; Verify PDE[0] has A=1 written back via SM_ST_DONE
    test dword [0x30000], 0x20
    jz fail_19_pde_a

    ; Verify every code page PTE (0x100..0x117) has A=1 and every data page PTE (0x120..0x137) has A=1 & D=1!
    xor ecx, ecx
.chk_ptes19:
    mov eax, [0x31000 + 0x100*4 + ecx*4]
    test eax, 0x20                  ; A=1 on code page
    jz fail_19_code_a
    mov eax, [0x31000 + 0x120*4 + ecx*4]
    and eax, 0x60                   ; A=1 & D=1 on written data page
    cmp eax, 0x60
    jne fail_19_data_ad
    ; Verify final stored value at data page + 4 equals ecx!
    mov ebx, ecx
    shl ebx, 12
    cmp [0x120004 + ebx], ecx
    jne fail_19_data_val
    inc ecx
    cmp ecx, 24
    jl .chk_ptes19

    mov eax, 0xCAFE0019
    xor edx, edx
    EXIT_OK

irq_isr19:
    push eax
    push edx
    inc dword [0x2C600]
    mov eax, [0x2C600]
    imul eax, eax, 11
    and al, 0x1F
    add al, 193                     ; prime-spaced 193..224 cycle intervals (> full PG=1 ISR!)
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    pop edx
    pop eax
    iretd

fail_19_mv:       mov edx, 0x1901
    EXIT_OK
fail_19_irq_cnt:  mov edx, 0x1902
    EXIT_OK
fail_19_mv_sum:   mov edx, 0x1903
    EXIT_OK
fail_19_sum:      mov edx, 0x1904
    EXIT_OK
fail_19_pde_a:    mov edx, 0x1905
    EXIT_OK
fail_19_code_a:   mov edx, 0x1906
    EXIT_OK
fail_19_data_ad:  mov edx, 0x1907
    EXIT_OK
fail_19_data_val: mov edx, 0x1908
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w19_deadlock_guards_and_ptw_sm_st_done", asm, max_cycles=800000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0019, f"W19 failed: {regs}"
    print("  PASS  [W19] mem_viol+fused-Jcc+IRQ 3-way guard + SQ/L1I-snoop/PTW-SM_ST_DONE storm")


# ============================================================================
# [W20] Batch #5 Standard IA-32 / Win98 Regression Suite:
#   (A) Sticky to_v86_q guard: PM->V86 IRETD -> #GP trap -> Ring-0->Ring-3 RETF
#       (NO intervening PM->PM IRETD; must enter Ring-3 PM, NOT bogus V86!)
#   (B) V86 IRETD with tempEIP > 0xFFFF: the upper half is dropped, no #GP (Windows 2000 needs it)
#   (C) Atomic cross-page CMPXCHG8B: RO upper page -> #PF(CR2=p1), lower dword untouched
#   (D) Cross-page ENTER alloc, nest=3: zero sq_xpage deadlock, exact display + frame
#   (E) Dynamic hammock at CS.limit boundary: #GP(0) at slot 1 without BPU corruption
#   (F) Ring-3 CPL>IOPL REP INSW with IOPB + 32-entry DTLB victim eviction pressure
# ============================================================================
def test_w20_batch5_v86_retf_cx8_enter_ins():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; Prepare 32-bit TSS at 0x22000 (ESP0=0x28000, SS0=0x0010, IOPB=0x68)
    mov edi, 0x22000
    xor eax, eax
    mov ecx, 64
    rep stosd
    mov dword [0x22004], 0x00028000 ; ESP0
    mov word  [0x22008], 0x0010     ; SS0
    mov word  [0x22066], 0x0068     ; IOPB offset = 0x68 (TSS limit = 0xFF)
    ; Allow port 0x40..0x41 (bits 0..1 of IOPB byte 8 = 0), deny port 0x42 (bit 2 = 1)
    mov byte  [0x22068 + 8], 0x04
    mov byte  [0x220FF], 0xFF       ; IOPB terminator

    mov ax, 0x0028                  ; GDT[5] = TSS
    ltr ax

    ; Patch 32-bit Ring-3 Call Gate at GDT[7] (0x38 -> selector 0x3B) targeting cg_r0_return
    mov eax, cg_r0_return
    mov word [gdt + 0x38 + 0], ax
    mov word [gdt + 0x38 + 2], 0x0008
    mov word [gdt + 0x38 + 4], 0xEC00 ; P=1, DPL=3, 32-bit Call Gate, param_cnt=0
    shr eax, 16
    mov word [gdt + 0x38 + 6], ax

    SET_IDT 13, gp_isr20
    SET_IDT 14, pf_isr20

    ; Copy tiny V86 stub to 0x4000:0000 (linear 0x40000)
    mov esi, v86_stub20
    mov edi, 0x40000
    mov ecx, v86_stub20_end - v86_stub20
    rep movsb

    ; ========================================================================
    ; (A) Sticky to_v86_q: IRETD into V86 -> #GP -> immediate Ring-0->Ring-3 RETF!
    ; ========================================================================
    mov dword [0x2C700], 1          ; phase = 1 (expect V86 INT 0x21 -> #GP)
    mov dword [0x2C704], 0          ; r3_reached flag
    push dword 0x5003               ; GS
    push dword 0x5002               ; FS
    push dword 0x5000               ; DS
    push dword 0x5001               ; ES
    push dword 0x6000               ; SS
    push dword 0x0200               ; SP
    push dword 0x00020002           ; EFLAGS: VM=1, IOPL=0
    push dword 0x4000               ; CS
    push dword 0x0000               ; EIP
    iretd                           ; sets to_v86_q = 1 inside sys_unit!

r3_after_v86_retf:
    ; MUST be running in Ring-3 32-bit Protected Mode (CPL=3, VM=0, CS=0x1B, SS=0x23)!
    mov ax, cs
    cmp ax, 0x001B
    jne fail_20_a_cs
    mov ax, ss
    cmp ax, 0x0023
    jne fail_20_a_ss
    cmp esp, 0x00038000
    jne fail_20_a_esp
    pushfd
    pop eax
    test eax, 0x00020000            ; VM bit MUST be 0!
    jnz fail_20_a_vm
    mov dword [0x2C704], 0xA5A50001
    ; Return to Ring-0 via Call Gate 0x003B:0
    call dword 0x003B:0x00000000
    jmp fail_20_a_ret

after_part_a:
    cmp dword [0x2C704], 0xA5A50001
    jne fail_20_a_flag

    ; ========================================================================
    ; (B) V86 IRETD with tempEIP > 0xFFFF: the upper half is dropped (Windows 2000 returns to the video BIOS with C00056C6h)
    ; ========================================================================
    mov dword [0x2C700], 2          ; phase = 2 (expect #GP(0) of the INT at 4000:0000)
    mov dword [0x2C708], 0
    mov ebp, esp
    push dword 0x5003               ; GS
    push dword 0x5002               ; FS
    push dword 0x5000               ; DS
    push dword 0x5001               ; ES
    push dword 0x6000               ; SS
    push dword 0x0200               ; SP
    push dword 0x00020002           ; EFLAGS: VM=1
    push dword 0x4000               ; CS
    push dword 0xC0010000           ; EIP > 0xFFFF -> goes on at 4000:0000
    iretd
    jmp fail_20_b_nofault
after_part_b:
    add esp, 36                     ; the 9 dwords of the V86 frame
    cmp esp, ebp
    jne fail_20_b_esp
    cmp dword [0x2C708], 1
    jne fail_20_b_cnt
    pushfd
    pop eax
    test eax, 0x00020000
    jnz fail_20_b_vm

    ; ========================================================================
    ; Enable 4 KiB Paging (identity-map 0..4 MiB, U=1, RW=1, P=1) + CR0.WP=1
    ; ========================================================================
    mov edi, 0x50000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x50000], 0x00051007 ; PDE[0] -> PT0 @ 0x51000 (U=1, RW=1, P=1)
    mov edi, 0x51000
    xor ecx, ecx
.fill_pt20:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x00000007             ; U=1, RW=1, P=1
    mov [edi + ecx*4], eax
    inc ecx
    cmp ecx, 1024
    jl .fill_pt20
    mov eax, 0x50000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80010000             ; PG=1, WP=1
    mov cr0, eax
    jmp .pg20_on
.pg20_on:

    ; ========================================================================
    ; (C) Atomic cross-page CMPXCHG8B at 0x100FFC (p0 RW, p1 RO -> #PF, p0 untouched!)
    ; ========================================================================
    mov dword [0x100FFC], 0x11223344
    mov dword [0x101000], 0x55667788
    and dword [0x51000 + 0x101*4], ~0x00000002 ; page 0x101000 -> RO!
    invlpg [0x101000]

    mov dword [0x2C700], 3          ; phase = 3 (expect #PF CR2=0x101000)
    mov dword [0x2C70C], 0
    mov eax, 0x11223344
    mov edx, 0x55667788
    mov ebx, 0xAABBCCDD
    mov ecx, 0xEEFF0011
    cmpxchg8b [0x100FFC]
    jnz fail_20_c_zf
    cmp dword [0x2C70C], 1
    jne fail_20_c_pfcnt
    cmp dword [0x100FFC], 0xAABBCCDD
    jne fail_20_c_lo
    cmp dword [0x101000], 0xEEFF0011
    jne fail_20_c_hi

    ; ========================================================================
    ; (D) Cross-page ENTER 16, 3 (ESP=0x103002 -> push crosses 0x102FFF/0x103000!)
    ; ========================================================================
    mov dword [0x2C720], esp        ; save Ring-0 stack
    mov dword [0x2C724], ebp
    mov dword [0x10301C], 0xDEAD0001
    mov dword [0x103018], 0xDEAD0002
    mov ebp, 0x00103020
    mov esp, 0x00103002
    enter 16, 3
    cmp ebp, 0x00102FFE
    jne fail_20_d_ebp
    cmp esp, 0x00102FE2             ; 0x102FFE - 4*3 - 16 = 0x102FE2
    jne fail_20_d_esp
    cmp dword [0x102FFE], 0x00103020
    jne fail_20_d_oldbp
    cmp dword [0x102FFA], 0xDEAD0001
    jne fail_20_d_disp1
    cmp dword [0x102FF6], 0xDEAD0002
    jne fail_20_d_disp2
    cmp dword [0x102FF2], 0x00102FFE
    jne fail_20_d_ft
    mov esp, [0x2C720]
    mov ebp, [0x2C724]

    ; ========================================================================
    ; (E) Dynamic Hammock at CS.limit boundary (CS=0x30: base=0x48000, limit=0xFF)
    ;     Offset 0xFA: xor eax,eax (2B); 0xFC: nop; nop; 0xFE: jnz +3 (75 03);
    ;     Offset 0x100 (PAST limit!): add eax, 1 (83 C0 01); 0x103: retf
    ; ========================================================================
    mov byte [0x480FA], 0x31        ; xor eax, eax
    mov byte [0x480FB], 0xC0
    mov byte [0x480FC], 0x90        ; nop
    mov byte [0x480FD], 0x90        ; nop
    mov byte [0x480FE], 0x75        ; jnz +3 (not taken -> falls to 0x100 past limit!)
    mov byte [0x480FF], 0x03
    mov byte [0x48100], 0x83        ; add eax, 1 (past CS.limit=0xFF!)
    mov byte [0x48101], 0xC0
    mov byte [0x48102], 0x01
    mov byte [0x48103], 0xCB        ; retf

    mov dword [0x2C700], 4          ; phase = 4 (expect #GP(0) at 0x30:0x100)
    mov dword [0x2C710], 0
    call dword 0x0030:0x000000FA
after_part_e:
    cmp dword [0x2C710], 1
    jne fail_20_e_cnt
    test eax, eax                   ; add eax, 1 MUST NOT have executed!
    jnz fail_20_e_eax

    ; ========================================================================
    ; (F) Ring-3 CPL=3 > IOPL=0 REP INSW with IOPB + 32-entry DTLB pressure!
    ; ========================================================================
    ; Evict TSS page 0x22000 from DTLB so UOP_IN MUST walk PT for IOPB!
    invlpg [0x22000]
    ; Zero destination buffer at 0x110000
    mov edi, 0x110000
    xor eax, eax
    mov ecx, 16
    rep stosd
    mov dword [0x2C700], 5          ; phase = 5 (expect #GP(0) on denied port 0x42 only)
    mov dword [0x2C714], 0

    ; Enter Ring-3 via IRETD (IOPL=0, VM=0)
    mov ax, 0x0023
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    push dword 0x0023               ; SS
    push dword 0x00039000           ; ESP
    push dword 0x00000002           ; EFLAGS: IOPL=0, VM=0
    push dword 0x001B               ; CS
    push dword r3_rep_insw_test     ; EIP
    iretd

r3_rep_insw_test:
    ; Touch 32 distinct user pages 0x110000..0x12F000 (with writes so D=1) to position
    ; 0x110000 at dtlb[dtlb_rr_q] (exact victim slot if IOPB walk allocated into DTLB!)
    xor ecx, ecx
.fill_dtlb20:
    mov eax, ecx
    shl eax, 12
    mov dword [0x110000 + eax + 64], ecx
    inc ecx
    cmp ecx, 32
    jl .fill_dtlb20

    ; Now execute REP INSW on ALLOWED port 0x40 into 0x110000 (8 words = 16 bytes)!
    cld
    mov edi, 0x110000
    mov dx, 0x0040
    mov ecx, 8
    rep insw
    cmp ecx, 0
    jne fail_20_f_ecx
    cmp edi, 0x00110010
    jne fail_20_f_edi

    ; Now attempt INSW on DENIED port 0x42 (IOPB bit 2 = 1) -> MUST #GP(0) atomically!
    mov edi, 0x110020
    mov dx, 0x0042
    mov ecx, 4
r3_insw_deny_site:
    rep insw
    jmp fail_20_f_nofault
r3_after_deny:
    cmp ecx, 4
    jne fail_20_f_deny_ecx
    cmp edi, 0x00110020
    jne fail_20_f_deny_edi
    ; Return to Ring-0 via Call Gate 0x003B:0
    call dword 0x003B:0x00000000
    jmp fail_20_f_ret

after_part_f:
    cmp dword [0x2C714], 1
    jne fail_20_f_gpcnt

    mov eax, 0xCAFE0020
    xor edx, edx
    EXIT_OK

; ----------------------------------------------------------------------------
; Call Gate target (Ring-3 -> Ring-0)
; ----------------------------------------------------------------------------
cg_r0_return:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov esp, 0x0001F000
    cmp dword [0x2C700], 1
    je after_part_a
    cmp dword [0x2C700], 5
    je after_part_f
    jmp fail_20_cg

; ----------------------------------------------------------------------------
; #GP(13) Handler
; ----------------------------------------------------------------------------
gp_isr20:
    push eax
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    pop eax
    cmp dword [0x2C700], 1
    je .gp_phase1
    cmp dword [0x2C700], 2
    je .gp_phase2
    cmp dword [0x2C700], 4
    je .gp_phase4
    cmp dword [0x2C700], 5
    je .gp_phase5
    jmp fail_20_gp_unexp

.gp_phase1:
    ; Just trapped from V86 INT 0x21 (with NO PM->PM IRETD!).
    ; Immediately execute outer-privilege RETF to Ring-3 PM!
    mov ax, 0x0023
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    push dword 0x0023               ; outer SS (Ring 3)
    push dword 0x00038000           ; outer ESP
    push dword 0x001B               ; outer CS (Ring 3)
    push dword r3_after_v86_retf    ; outer EIP
    retf

.gp_phase2:
    ; from V86: INT 0x21 with IOPL=0 at 4000:0000 -> #GP(0), nothing left of the upper half of EIP
    cmp dword [esp + 0], 0
    jne fail_20_b_err
    cmp dword [esp + 4], 0
    jne fail_20_b_eip
    cmp word  [esp + 8], 0x4000
    jne fail_20_b_eip
    inc dword [0x2C708]
    mov ax, 0x0010
    mov fs, ax
    mov gs, ax
    lea esp, [ebp - 36]             ; the stack of before (EBP goes through V86 mode unchanged)
    jmp after_part_b

.gp_phase4:
    ; Hammock at CS.limit: #GP(0) at 0x30:0x100
    cmp dword [esp + 0], 0
    jne fail_20_e_err
    cmp dword [esp + 4], 0x00000100
    jne fail_20_e_eip
    cmp word  [esp + 8], 0x0030
    jne fail_20_e_cs
    inc dword [0x2C710]
    ; Return cleanly to CS=0x08:after_part_e (skipping truncated segment's call frame!)
    mov dword [esp + 4], after_part_e
    mov dword [esp + 8], 0x0008
    add esp, 4
    iretd

.gp_phase5:
    ; Denied port 0x42 in Ring-3 REP INSW -> #GP(0) at r3_insw_deny_site
    cmp dword [esp + 0], 0
    jne fail_20_f_err
    cmp dword [esp + 4], r3_insw_deny_site
    jne fail_20_f_eip
    inc dword [0x2C714]
    mov dword [esp + 4], r3_after_deny
    mov ax, 0x0023
    mov ds, ax
    mov es, ax
    add esp, 4
    iretd

; ----------------------------------------------------------------------------
; #PF(14) Handler (Subtest C atomic cross-page CMPXCHG8B)
; ----------------------------------------------------------------------------
pf_isr20:
    cmp dword [0x2C700], 3
    jne fail_20_pf_unexp
    push eax
    mov eax, cr2
    cmp eax, 0x00101000
    jne fail_20_c_cr2
    mov eax, [esp + 4]              ; err code: W=1, P=1 -> (err & 3) == 3
    and eax, 3
    cmp eax, 3
    jne fail_20_c_pferr
    ; CRITICAL ATOMICITY CHECK: low dword on writable page 0x100000 MUST STILL BE 0x11223344!
    cmp dword [0x100FFC], 0x11223344
    jne fail_20_c_torn
    inc dword [0x2C70C]
    ; Make page 0x101000 writable so CMPXCHG8B succeeds on retry!
    or dword [0x51000 + 0x101*4], 0x00000002
    invlpg [0x101000]
    pop eax
    add esp, 4
    iretd

BITS 16
v86_stub20:
    int 0x21                        ; IOPL=0 -> #GP(0) into Ring-0!
    hlt
v86_stub20_end:

BITS 32
fail_20_a_cs:       mov edx, 0x2001
    EXIT_OK
fail_20_a_ss:       mov edx, 0x2002
    EXIT_OK
fail_20_a_esp:      mov edx, 0x2003
    EXIT_OK
fail_20_a_vm:       mov edx, 0x2004
    EXIT_OK
fail_20_a_ret:      mov edx, 0x2005
    EXIT_OK
fail_20_a_flag:     mov edx, 0x2006
    EXIT_OK
fail_20_b_nofault:  mov edx, 0x2010
    EXIT_OK
fail_20_b_esp:      mov edx, 0x2011
    EXIT_OK
fail_20_b_cnt:      mov edx, 0x2012
    EXIT_OK
fail_20_b_vm:       mov edx, 0x2013
    EXIT_OK
fail_20_b_err:      mov edx, 0x2014
    EXIT_OK
fail_20_b_eip:      mov edx, 0x2015
    EXIT_OK
fail_20_c_zf:       mov edx, 0x2020
    EXIT_OK
fail_20_c_pfcnt:    mov edx, 0x2021
    EXIT_OK
fail_20_c_lo:       mov edx, 0x2022
    EXIT_OK
fail_20_c_hi:       mov edx, 0x2023
    EXIT_OK
fail_20_c_cr2:      mov edx, 0x2024
    EXIT_OK
fail_20_c_pferr:    mov edx, 0x2025
    EXIT_OK
fail_20_c_torn:     mov edx, 0x2026
    EXIT_OK
fail_20_d_ebp:      mov edx, 0x2030
    EXIT_OK
fail_20_d_esp:      mov edx, 0x2031
    EXIT_OK
fail_20_d_oldbp:    mov edx, 0x2032
    EXIT_OK
fail_20_d_disp1:    mov edx, 0x2033
    EXIT_OK
fail_20_d_disp2:    mov edx, 0x2034
    EXIT_OK
fail_20_d_ft:       mov edx, 0x2035
    EXIT_OK
fail_20_e_cnt:      mov edx, 0x2040
    EXIT_OK
fail_20_e_eax:      mov edx, 0x2041
    EXIT_OK
fail_20_e_err:      mov edx, 0x2042
    EXIT_OK
fail_20_e_eip:      mov edx, 0x2043
    EXIT_OK
fail_20_e_cs:       mov edx, 0x2044
    EXIT_OK
fail_20_f_ecx:      mov edx, 0x2050
    EXIT_OK
fail_20_f_edi:      mov edx, 0x2051
    EXIT_OK
fail_20_f_nofault:  mov edx, 0x2052
    EXIT_OK
fail_20_f_deny_ecx: mov edx, 0x2053
    EXIT_OK
fail_20_f_deny_edi: mov edx, 0x2054
    EXIT_OK
fail_20_f_ret:      mov edx, 0x2055
    EXIT_OK
fail_20_f_gpcnt:    mov edx, 0x2056
    EXIT_OK
fail_20_f_err:      mov edx, 0x2057
    EXIT_OK
fail_20_f_eip:      mov edx, 0x2058
    EXIT_OK
fail_20_cg:         mov edx, 0x2060
    EXIT_OK
fail_20_gp_unexp:   mov edx, 0x2061
    EXIT_OK
fail_20_pf_unexp:   mov edx, 0x2062
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00 null
    dq 0x00CF9A000000FFFF           ; 0x08 Ring-0 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 Ring-0 32-bit flat data
    dq 0x00CFFA000000FFFF           ; 0x18 Ring-3 32-bit flat code (0x1B)
    dq 0x00CFF2000000FFFF           ; 0x20 Ring-3 32-bit flat data (0x23)
    dq 0x00008902200000FF           ; 0x28 32-bit TSS @ 0x22000, lim=0xFF
    dq 0x00409A04800000FF           ; 0x30 Ring-0 32-bit code @ 0x48000, lim=0xFF (G=0, D=1)
    dq 0x0000000000000000           ; 0x38 Call Gate (patched at runtime -> 0x3B)
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w20_batch5_v86_retf_cx8_enter_ins", asm, max_cycles=400000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0020, f"W20 failed: {regs}"
    print("  PASS  [W20] Sticky to_v86_q + V86 IRETD drops EIP[31:16] + atomic cross-page CMPXCHG8B + ENTER + CS.limit hammock + REP INSW IOPB")


def test_w21_mmio_smc_ordering():
    """[W21] Non-speculative read-sensitive MMIO load ordering across SMC Bloom alias & real RAM SMC.
    Regression for Win98 S3MM.DRV @ 0x178E8 (mov word [fs:0xBEE8], 0xF006; mov ax, [fs:0xBEE8]):
      (A) Execute code at physical 0x0100_BEE0 (exact 4-hash SMC Bloom alias of 0xE100_BEE8!),
          then 3x back-to-back MMIO store+load on 0xE100_BEE8 -> must NOT trigger bogus SMC flush
          and must execute each MMIO read strictly ONCE (0xE006 each time, rd_cnt == 3)!
      (B) Real RAM self-modifying code immediately followed by read-sensitive MMIO load ->
          mmio_rob_head_v must hold off the MMIO load while smc_st != SMC_IDLE so the MMIO
          load does NOT execute speculatively before smc_flush_fire (returns 0xE006, rd_cnt == 4)!
    """
    asm = PM32_PROLOG + r"""
    ENTER_PM32

    ; (A) Populate exact 4-hash SMC Bloom alias of 0xE100_BEE8 at physical RAM 0x0100_BEE0
    mov byte [0x0100BEE0], 0xC3      ; RET
    call 0x0100BEE0

    ; 3x back-to-back write sel=6 -> read [0xE100_BEE8] (auto-increments sel on each read!)
    mov word [0xE100BEE8], 0xF006
    movzx eax, word [0xE100BEE8]
    cmp eax, 0xE006
    jne fail_21_a1

    mov word [0xE100BEE8], 0xF006
    movzx eax, word [0xE100BEE8]
    cmp eax, 0xE006
    jne fail_21_a2

    mov word [0xE100BEE8], 0xF006
    movzx eax, word [0xE100BEE8]
    cmp eax, 0xE006
    jne fail_21_a3

    ; Verify exact bus read count == 3 (zero speculative / double reads!)
    mov eax, [0xE100BEEC]
    cmp eax, 3
    jne fail_21_cnt3

    ; (B) Real RAM SMC immediately before read-sensitive MMIO load!
    ;     Warm smc_tgt into L1I & Bloom filter first, then self-modify it right before MMIO load!
    call smc_helper
    mov word [0xE100BEE8], 0xF006
    mov byte [smc_patch_loc], 0x90   ; real RAM SMC! triggers SMC_DRAIN -> SMC_SNOOP -> flush!
smc_patch_loc:
    nop                              ; re-fetched after SMC flush
    movzx eax, word [0xE100BEE8]     ; MUST NOT execute during SMC_DRAIN/SMC_SNOOP!
    cmp eax, 0xE006
    jne fail_21_b

    ; Verify total bus read count == 4 (strictly 1 read across real RAM SMC flush!)
    mov eax, [0xE100BEEC]
    cmp eax, 4
    jne fail_21_cnt4

    ; (C) Real RAM SMC right before a 16-bit PM [fs:0xBEE8] write+read (exact S3MM.DRV pattern!)
    mov ax, 0x18                     ; FS.base = 0xE100_0000
    mov fs, ax
    mov word [fs:0xBEE8], 0xF006
    mov byte [smc_patch_loc2], 0x90
smc_patch_loc2:
    nop
    movzx eax, word [fs:0xBEE8]
    cmp eax, 0xE006
    jne fail_21_c

    mov eax, [0xE100BEEC]
    cmp eax, 5
    jne fail_21_cnt5

    xor edx, edx
    mov eax, 0xCAFE0021
    EXIT_OK

smc_helper:
    nop
    ret

fail_21_a1:   mov edx, 0x2101
    EXIT_OK
fail_21_a2:   mov edx, 0x2102
    EXIT_OK
fail_21_a3:   mov edx, 0x2103
    EXIT_OK
fail_21_cnt3: mov edx, 0x2104
    EXIT_OK
fail_21_b:    mov edx, 0x2105
    EXIT_OK
fail_21_cnt4: mov edx, 0x2106
    EXIT_OK
fail_21_c:    mov edx, 0x2107
    EXIT_OK
fail_21_cnt5: mov edx, 0x2108
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    dq 0xE10092000000FFFF           ; 0x18 16-bit data, base 0xE100_0000, lim 64K
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w21_mmio_smc_ordering", asm, max_cycles=300000, extra_args=["--mmio-test"])
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0021, f"W21 failed: {regs}"
    print("  PASS  [W21] Read-sensitive MMIO load ordering across SMC Bloom alias & real RAM SMC flush")


def test_w22_i686_fcomi_fcmov():
    """
    [W22] Standard i686 (Pentium Pro) x87 extensions:
      - FCOMI / FCOMIP / FUCOMI / FUCOMIP (DB E8..F7, DF E8..F7):
          * Greater (ST0 > STi):  ZF=0, PF=0, CF=0, OF=SF=AF=0
          * Less    (ST0 < STi):  ZF=0, PF=0, CF=1, OF=SF=AF=0
          * Equal   (+0 == -0):   ZF=1, PF=0, CF=0, OF=SF=AF=0
          * Unordered (NaN):      ZF=1, PF=1, CF=1, OF=SF=AF=0
          * Must preserve x87 status word C3/C2/C0 untouched!
          * FCOMIP / FUCOMIP pop ST(0) exactly once; FCOMI / FUCOMI do not pop.
      - All 8 FCMOVcc instructions (DA C0..DF = B/E/BE/U; DB C0..DF = NB/NE/NBE/NU):
          * Taken and not-taken cases verified back-to-back with FCOMI & integer flags.
      - CR0.TS=1 #NM (vector 7) exception verified on both FCOMI and FCMOVcc.
    """
    asm = r"""
BITS 32
ORG 0x1000
%macro EXIT_OK 0
    out 0xF4, al
    hlt
%endmacro

start:
    mov esp, 0x7000
    fninit

    ; Seed x87 C3=1, C2=0, C0=0 (by comparing +1.0 == +1.0 with FCOMPP) so we can
    ; prove FCOMI/FUCOMI/FCOMIP/FUCOMIP NEVER clobber x87 C3/C2/C0!
    fld1
    fld1
    fcompp
    fnstsw ax
    and ax, 0x4500
    cmp ax, 0x4000          ; C3=1, C2=0, C0=0
    jne fail_22_seed

    ; Stack: push 10.0, 20.0 -> ST(0)=20.0, ST(1)=10.0
    fld dword [val_10]
    fld dword [val_20]

    ; Set OF=1, SF=1, AF=1 before FCOMI to verify FCOMI clears OF=SF=AF=0!
    push dword 0x00000890   ; OF(11)=1, SF(7)=1, AF(4)=1
    popfd
    fcomi st0, st1          ; 20.0 > 10.0 -> ZF=0, PF=0, CF=0, OF=0, SF=0, AF=0
    pushfd
    pop eax
    and eax, 0x000008D5     ; mask OF,SF,ZF,AF,PF,CF
    cmp eax, 0x00000000
    jne fail_22_gt

    ; Verify x87 C3/C2/C0 still 0x4000!
    fnstsw ax
    and ax, 0x4500
    cmp ax, 0x4000
    jne fail_22_sw1

    ; Swap -> ST(0)=10.0, ST(1)=20.0; FUCOMI ST(0), ST(1) -> 10.0 < 20.0 (CF=1 only)
    fxch st1
    push dword 0x00000890
    popfd
    fucomi st0, st1
    pushfd
    pop eax
    and eax, 0x000008D5
    cmp eax, 0x00000001     ; CF=1, all others 0
    jne fail_22_lt

    ; Push -0.0 and +0.0 -> FCOMIP ST(0), ST(1) -> Equal (ZF=1 only) and pop once
    fld dword [val_neg0]
    fldz                    ; ST(0)=+0.0, ST(1)=-0.0, ST(2)=10.0, ST(3)=20.0
    push dword 0x00000890
    popfd
    fcomip st0, st1         ; pops +0.0 -> ST(0)=-0.0, ST(1)=10.0, ST(2)=20.0
    pushfd
    pop eax
    and eax, 0x000008D5
    cmp eax, 0x00000040     ; ZF=1 only
    jne fail_22_eq
    fstp st0                ; pop -0.0 -> ST(0)=10.0, ST(1)=20.0

    ; Push NaN -> FUCOMIP ST(0), ST(1) -> Unordered (ZF=1, PF=1, CF=1) and pop NaN
    fld dword [val_nan]     ; ST(0)=NaN, ST(1)=10.0, ST(2)=20.0
    push dword 0x00000890
    popfd
    fucomip st0, st1        ; pops NaN -> ST(0)=10.0, ST(1)=20.0
    pushfd
    pop eax
    and eax, 0x000008D5
    cmp eax, 0x00000045     ; ZF(6)|PF(2)|CF(0) = 0x45, OF=SF=AF=0
    jne fail_22_unord

    ; Verify x87 C3/C2/C0 STILL 0x4000 and ST(0)==10.0, ST(1)==20.0 (pop counts exact!)
    fnstsw ax
    and ax, 0x4500
    cmp ax, 0x4000
    jne fail_22_sw2
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 10
    jne fail_22_pop1

    ; --- Test ALL 8 FCMOVcc variants (taken + not-taken) ---
    ; Stack right now: ST(0)=10.0, ST(1)=20.0
    ; 1) CF=1 -> FCMOVB taken (10->20), FCMOVNB not-taken (stays 20)
    stc
    fcmovb st0, st1         ; CF=1 -> ST(0)=20
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm1
    fld dword [val_10]      ; ST(0)=10, ST(1)=20, ST(2)=20
    stc
    fcmovnb st0, st1        ; CF=1 -> not taken -> ST(0)=10
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 10
    jne fail_22_fcm2
    clc
    fcmovb st0, st1         ; CF=0 -> not taken -> ST(0)=10
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 10
    jne fail_22_fcm3
    clc
    fcmovnb st0, st1        ; CF=0 -> taken -> ST(0)=20
    fistp dword [tmp_i32]   ; pop -> ST(0)=20, ST(1)=20
    cmp dword [tmp_i32], 20
    jne fail_22_fcm4
    fstp st0                ; ST(0)=20
    fld dword [val_10]      ; ST(0)=10, ST(1)=20

    ; 2) ZF=1 -> FCMOVE taken, FCMOVNE not-taken; ZF=0 -> reverse
    xor eax, eax            ; ZF=1, CF=0, PF=1
    fcmovne st0, st1        ; ZF=1 -> not taken -> 10
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 10
    jne fail_22_fcm5
    xor eax, eax            ; re-set ZF=1
    fcmove st0, st1         ; ZF=1 -> taken -> 20
    fistp dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm6
    fld dword [val_10]      ; ST(0)=10, ST(1)=20
    mov eax, 1
    test eax, eax           ; ZF=0, CF=0, PF=0
    fcmove st0, st1         ; ZF=0 -> not taken -> 10
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 10
    jne fail_22_fcm7
    mov eax, 1
    test eax, eax           ; re-set ZF=0
    fcmovne st0, st1        ; ZF=0 -> taken -> 20
    fistp dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm8

    ; 3) BE (CF|ZF) & NBE (!CF & !ZF) directly chained after FCOMI!
    ; ST(0)=20. Push 30 -> ST(0)=30, ST(1)=20
    fld dword [val_30]
    fcomi st0, st1          ; 30 > 20 -> CF=0, ZF=0, PF=0
    fcmovbe st0, st1        ; not taken -> stays 30
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 30
    jne fail_22_fcm9
    fcomi st0, st1          ; re-set CF=0, ZF=0
    fcmovnbe st0, st1       ; taken -> becomes 20
    fistp dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm10

    ; 4) U (PF=1) & NU (PF=0) directly chained after FUCOMI with NaN!
    ; ST(0)=20. Push 10, push NaN -> ST(0)=NaN, ST(1)=10, ST(2)=20
    fld dword [val_10]
    fld dword [val_nan]
    fucomi st0, st1         ; unordered -> PF=1, ZF=1, CF=1
    fcmovnu st0, st2        ; PF=1 -> not taken -> ST(0) still NaN
    fucomi st0, st1         ; still unordered -> PF=1
    jnp fail_22_fcm11
    fcmovu st0, st2         ; PF=1 -> taken -> ST(0) becomes 20!
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm12
    fcomi st0, st1          ; 20 > 10 -> PF=0
    fcmovu st0, st1         ; PF=0 -> not taken -> stays 20
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm13
    fcomi st0, st1          ; re-set PF=0
    fcmovnu st0, st1        ; PF=0 -> taken -> becomes 10!
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 10
    jne fail_22_fcm14

    ; 5) Also test FCOMI back-to-back with FCMOVBE taken (10 <= 20)
    fcomi st0, st2          ; 10 < 20 -> CF=1, ZF=0
    fcmovbe st0, st2        ; taken -> becomes 20!
    fist dword [tmp_i32]
    cmp dword [tmp_i32], 20
    jne fail_22_fcm15

    xor edx, edx
    mov eax, 0xCAFE0022
    EXIT_OK

fail_22_seed:  mov edx, 0x2201
    EXIT_OK
fail_22_gt:    mov edx, 0x2202
    EXIT_OK
fail_22_sw1:   mov edx, 0x2203
    EXIT_OK
fail_22_lt:    mov edx, 0x2204
    EXIT_OK
fail_22_eq:    mov edx, 0x2205
    EXIT_OK
fail_22_unord: mov edx, 0x2206
    EXIT_OK
fail_22_sw2:   mov edx, 0x2207
    EXIT_OK
fail_22_pop1:  mov edx, 0x2208
    EXIT_OK
fail_22_fcm1:  mov edx, 0x2211
    EXIT_OK
fail_22_fcm2:  mov edx, 0x2212
    EXIT_OK
fail_22_fcm3:  mov edx, 0x2213
    EXIT_OK
fail_22_fcm4:  mov edx, 0x2214
    EXIT_OK
fail_22_fcm5:  mov edx, 0x2215
    EXIT_OK
fail_22_fcm6:  mov edx, 0x2216
    EXIT_OK
fail_22_fcm7:  mov edx, 0x2217
    EXIT_OK
fail_22_fcm8:  mov edx, 0x2218
    EXIT_OK
fail_22_fcm9:  mov edx, 0x2219
    EXIT_OK
fail_22_fcm10: mov edx, 0x221A
    EXIT_OK
fail_22_fcm11: mov edx, 0x221B
    EXIT_OK
fail_22_fcm12: mov edx, 0x221C
    EXIT_OK
fail_22_fcm13: mov edx, 0x221D
    EXIT_OK
fail_22_fcm14: mov edx, 0x221E
    EXIT_OK
fail_22_fcm15: mov edx, 0x221F
    EXIT_OK

align 4
val_10:   dd 0x41200000     ; 10.0f
val_20:   dd 0x41A00000     ; 20.0f
val_30:   dd 0x41F00000     ; 30.0f
val_neg0: dd 0x80000000     ; -0.0f
val_nan:  dd 0x7FC00000     ; qNaN
tmp_i32:  dd 0
"""
    regs, _, _ = run_asm("w22_i686_fcomi_fcmov", asm, mode16=False, max_cycles=100000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0022, f"W22 failed: {regs}"
    print("  PASS  [W22] Standard i686 FCOMI/FCOMIP/FUCOMI/FUCOMIP + all 8 FCMOVcc (flags, NaN, x87 SW)")


# ============================================================================
# [W23] Post-BIOS L1I Saturation Zero-False-Positive SMC + Paged 4x REP + FWAIT:
#   A) Execute 1,600 distinct 32B L1I lines (saturates old 4x256b Bloom to 99.8%+!),
#      then under CR0.PG=1 + sys_mode=1 measure RDTSC cycles for:
#        - 1024-dword CLD; REP STOSD (must be < 3,000 cyc vs old >21,000!)
#        - 1024-dword CLD; REP MOVSD (must be < 4,500 cyc vs old >24,000!)
#        - 500x CALL/RET + PUSH/POP  (must be < 4,000 cyc vs old >25,000!)
#   B) 4x REP STOSD straddling unmapped page boundary -> exact architectural #PF
#      (CR2=0x131000, EDI=0x131000, ECX=8, prior 2 dwords written) + IRETD resume!
#   C) FWAIT (9B): fast NOP when !(TS&&MP), #NM trap ONLY when CR0.TS=1 && CR0.MP=1!
# ============================================================================
def test_w23_smc_shadow_paged_rep4_fwait():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    SET_IDT 7,  nm_isr
    SET_IDT 14, pf_isr
    SET_IDT 13, bad_fault

    ; Identity-map 0x000000..0x1FFFFF (512 pages: PD @ 0x50000, PT0 @ 0x51000)
    mov edi, 0x50000
    xor eax, eax
    mov ecx, 2048
    cld
    rep stosd
    mov dword [0x50000], 0x51007
    xor ecx, ecx
.pt_fill:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x07
    mov [0x51000 + ecx*4], eax
    inc ecx
    cmp ecx, 512
    jl .pt_fill

    mov eax, 0x50000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax

    ; ---- Subcase A: Sweep 1,600 distinct 32B L1I lines (0x140000..0x14C800) ----
    mov edi, 0x140000
    mov ecx, 1600
.gen_stubs:
    mov byte [edi], 0xC3            ; RET on every distinct 32B cache line
    add edi, 32
    dec ecx
    jnz .gen_stubs

    mov ebx, 0x140000
    mov ecx, 1600
.call_stubs:
    call ebx
    add ebx, 32
    dec ecx
    jnz .call_stubs

    ; Warm L1D for 4 KiB dst (0x120000) and src (0x122000) buffers
    mov edi, 0x120000
    mov ecx, 1024
    mov eax, 0x12345678
    cld
    rep stosd
    mov edi, 0x122000
    mov ecx, 1024
    mov eax, 0x87654321
    cld
    rep stosd

    ; Measure 1024-dword CLD; REP STOSD under CR0.PG=1 AFTER 1,600-line L1I sweep!
    rdtsc
    mov [0x2C300], eax
    mov edi, 0x120000
    mov ecx, 1024
    mov eax, 0x55AA33CC
    cld
    rep stosd
    rdtsc
    sub eax, [0x2C300]
    mov [0x2C304], eax              ; stosd_cyc

    ; Measure 1024-dword CLD; REP MOVSD under CR0.PG=1 AFTER 1,600-line L1I sweep!
    rdtsc
    mov [0x2C308], eax
    mov esi, 0x120000
    mov edi, 0x122000
    mov ecx, 1024
    cld
    rep movsd
    rdtsc
    sub eax, [0x2C308]
    mov [0x2C30C], eax              ; movsd_cyc

    ; Verify copied data integrity
    cmp dword [0x122000], 0x55AA33CC
    jne fail_23_copy
    cmp dword [0x122FFC], 0x55AA33CC
    jne fail_23_copy

    ; Measure 500x CALL/RET + PUSH/POP stack loop AFTER 1,600-line L1I sweep!
    rdtsc
    mov [0x2C310], eax
    mov ecx, 500
    xor eax, eax
.call_loop:
    push ecx
    call leaf_fn
    pop ecx
    dec ecx
    jnz .call_loop
    rdtsc
    sub eax, [0x2C310]
    mov [0x2C314], eax              ; call_cyc
    cmp eax, 4000
    jae fail_23_call_slow
    cmp dword [0x2C304], 3000
    jae fail_23_stos_slow
    cmp dword [0x2C30C], 4500
    jae fail_23_movs_slow

    ; ---- Subcase B: 4x REP STOSD straddling unmapped page 0x131000 -> exact #PF! ----
    mov dword [0x51000 + 0x131*4], 0 ; unmap VA 0x131000
    invlpg [0x131000]
    mov dword [0x2C320], 0           ; pf_cnt
    mov edi, 0x130FF8
    mov ecx, 10
    mov eax, 0xA5A55A5A
    cld
    rep stosd

    cmp dword [0x2C320], 1
    jne fail_23_pf
    cmp dword [0x2C324], 0x131000    ; CR2 == 0x131000
    jne fail_23_pf
    cmp dword [0x2C328], 0x131000    ; EDI at #PF MUST be 0x131000 (2 dwords committed!)
    jne fail_23_pf
    cmp dword [0x2C32C], 8           ; ECX at #PF MUST be 8!
    jne fail_23_pf
    cmp dword [0x2C330], 0xA5A55A5A  ; [0x130FF8] already written before #PF!
    jne fail_23_pf
    cmp dword [0x2C334], 0xA5A55A5A  ; [0x130FFC] already written before #PF!
    jne fail_23_pf
    cmp ecx, 0
    jne fail_23_pf_post
    cmp edi, 0x131020
    jne fail_23_pf_post
    cmp dword [0x131000], 0xA5A55A5A
    jne fail_23_pf_post
    cmp dword [0x13101C], 0xA5A55A5A
    jne fail_23_pf_post

    ; ---- Subcase C: FWAIT (9B) fast NOP vs CR0.TS && CR0.MP -> #NM ----
    mov dword [0x2C340], 0           ; nm_cnt
    ; 1) TS=0, MP=1 -> FWAIT MUST NOT trap
    mov eax, cr0
    and eax, ~0x0C                   ; clear EM(2), TS(3)
    or  eax, 0x02                    ; set MP(1)
    mov cr0, eax
    fwait
    cmp dword [0x2C340], 0
    jne fail_23_fwait

    ; 2) TS=1, MP=0 -> FWAIT MUST NOT trap
    mov eax, cr0
    and eax, ~0x02                   ; clear MP(1)
    or  eax, 0x08                    ; set TS(3)
    mov cr0, eax
    fwait
    cmp dword [0x2C340], 0
    jne fail_23_fwait

    ; 3) TS=1, MP=1 -> FWAIT MUST trap #NM (handler clears TS via CLTS & retries!)
    mov eax, cr0
    or  eax, 0x0A                    ; set TS(3) | MP(1)
    mov cr0, eax
    fwait
    cmp dword [0x2C340], 1
    jne fail_23_fwait

    mov ebx, [0x2C304]               ; return stosd_cyc in EBX
    mov ecx, [0x2C30C]               ; return movsd_cyc in ECX
    mov esi, [0x2C314]               ; return call_cyc in ESI
    mov eax, 0xCAFE0023
    xor edx, edx
    EXIT_OK

leaf_fn:
    inc eax
    ret

pf_isr:
    push eax
    inc dword [0x2C320]
    mov eax, cr2
    mov [0x2C324], eax
    mov [0x2C328], edi
    mov [0x2C32C], ecx
    mov eax, [0x130FF8]
    mov [0x2C330], eax
    mov eax, [0x130FFC]
    mov [0x2C334], eax
    mov dword [0x51000 + 0x131*4], 0x00131007
    invlpg [0x131000]
    pop eax
    add esp, 4
    iretd

nm_isr:
    inc dword [0x2C340]
    clts
    iretd

fail_23_copy:      mov edx, 0x2301
    EXIT_OK
fail_23_stos_slow: mov edx, 0x2302
    mov ebx, [0x2C304]
    EXIT_OK
fail_23_movs_slow: mov edx, 0x2303
    mov ecx, [0x2C30C]
    EXIT_OK
fail_23_call_slow: mov edx, 0x2304
    mov esi, [0x2C314]
    EXIT_OK
fail_23_pf:        mov edx, 0x2305
    EXIT_OK
fail_23_pf_post:   mov edx, 0x2306
    EXIT_OK
fail_23_fwait:     mov edx, 0x2307
    EXIT_OK
bad_fault:         mov edx, 0xBA23
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w23_smc_shadow_paged_rep4_fwait", asm, max_cycles=400000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0023, f"W23 failed: {regs}"
    print(f"  PASS  [W23] Post-1600-line SMC 0-FP + Paged 4x REP (STOSD={regs['EBX']}c MOVSD={regs['ECX']}c CALL500={regs['ESI']}c) + 4x #PF + FWAIT")


def test_w24_hum_mlp_and_2k_stlb():
    """[W24] v6.2 Non-Blocking L1D Hit-Under-Miss (HUM) + 2-In-Flight Pipelined DDR4 MLP
    + 2,048-Entry 4-Way BRAM L2 S-TLB (6 MiB working set) + 16-Entry 0-Cycle Fetch I-TLB."""
    asm = PM32_PROLOG + r"""
    ENTER_PM32
    ; Identity-map 0..16 MiB (PD @ 0x50000, PT0..PT3 @ 0x51000..0x54000, 4096 x 4 KiB pages)
    mov edi, 0x50000
    xor eax, eax
    mov ecx, 5120
    cld
    rep stosd
    mov dword [0x50000], 0x51007
    mov dword [0x50004], 0x52007
    mov dword [0x50008], 0x53007
    mov dword [0x5000C], 0x54007
    xor ecx, ecx
.pt_fill:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x07
    mov [0x51000 + ecx*4], eax
    inc ecx
    cmp ecx, 4096
    jb .pt_fill

    mov eax, 0x50000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp 0x08:.pg_on
.pg_on:
    ; ---- Subcase A: 16-entry 0-cycle Fetch I-TLB across 12 code pages (0x110000..0x11B000) ----
    mov edi, 0x110000
    mov ecx, 12
.mk_stubs:
    mov byte  [edi + 0], 0x40       ; inc eax
    mov byte  [edi + 1], 0xC3       ; ret
    add edi, 0x1000
    dec ecx
    jnz .mk_stubs

    xor eax, eax
    mov edx, 8
.itlb_outer:
    mov esi, 0x110000
    mov ecx, 12
.itlb_inner:
    call esi
    add esi, 0x1000
    dec ecx
    jnz .itlb_inner
    dec edx
    jnz .itlb_outer
    cmp eax, 96
    jne fail_24_itlb

    ; ---- Subcase B: 1,500-page (6.0 MiB) sweep verifying 2,048-entry 4-way S-TLB ----
    ; Write unique tag to 1,500 distinct pages [0x200000 .. 0x7DC000], then read back twice
    mov esi, 0x200000
    mov ecx, 1500
    mov ebx, 1
.stlb_wr:
    mov eax, ebx
    imul eax, 0x9E3779B1
    xor eax, ecx
    mov [esi], eax
    add esi, 0x1000
    inc ebx
    dec ecx
    jnz .stlb_wr

    ; Re-read all 1,500 pages (must fit in 2048-entry 4-way S-TLB with minimal walks!)
    rdtsc
    mov [0x2C400], eax
    mov esi, 0x200000
    mov ecx, 1500
    mov ebx, 1
    xor edi, edi
.stlb_rd:
    mov eax, ebx
    imul eax, 0x9E3779B1
    xor eax, ecx
    cmp [esi], eax
    jne fail_24_stlb
    add edi, eax
    add esi, 0x1000
    inc ebx
    dec ecx
    jnz .stlb_rd
    rdtsc
    sub eax, [0x2C400]
    mov [0x2C404], eax              ; stlb_1500_cyc

    ; ---- Subcase C: L1D Hit-Under-Miss (HUM) + 2-In-Flight Pipelined DDR4 MLP ----
    ; Pre-fill 64 cold lines A @ 0x800000+i*64 (even sets 0..126, 1 page) and
    ; 64 cold lines B @ 0xA00020+i*64 (odd sets 1..127, 1 page) — 100% disjoint L1D & L2 sets!
    mov ecx, 0
.init_ab:
    mov eax, ecx
    shl eax, 6
    lea edx, [0x800000 + eax]
    mov ebx, ecx
    add ebx, 0x11110000
    mov [edx], ebx
    lea edx, [0xA00020 + eax]
    mov ebx, ecx
    add ebx, 0x22220000
    mov [edx], ebx
    inc ecx
    cmp ecx, 64
    jb .init_ab

    ; Evict A & B completely from L1D & 1 MiB L2 by sweeping 1.5 MiB @ 0xC00000..0xD7FFFF
    mov esi, 0xC00000
    mov ecx, 49152                  ; 1.5 MiB / 32B
    xor eax, eax
.evict_l2:
    add eax, [esi]
    add esi, 32
    dec ecx
    jnz .evict_l2

    ; Warm hot L1D scratch block @ 0x181000..0x181300 (L1D sets 128,136,144,152 -> 100% disjoint from A/B 0..127!)
    mov dword [0x181000], 0x00001001
    mov dword [0x181100], 0x00002002
    mov dword [0x181200], 0x00003003
    mov dword [0x181300], 0x00004004

    ; Measure HUM + 2-In-Flight DDR4 MLP loop!
    rdtsc
    mov [0x2C408], eax
    xor edi, edi                    ; checksum
    mov esi, 0x800000
    mov ebp, 0xA00020
    mov ecx, 64
.hum_loop:
    mov eax, [esi]                  ; Cold miss #1 (DDR4 read A!)
    mov ebx, [0x181000]             ; Hot L1D Hit-Under-Miss #1!
    mov edx, [0x181100]             ; Hot L1D Hit-Under-Miss #2!
    add ebx, edx
    mov edx, [0x181200]             ; Hot L1D Hit-Under-Miss #3!
    add ebx, edx
    mov edx, [0x181300]             ; Hot L1D Hit-Under-Miss #4!
    add ebx, edx
    mov edx, [ebp]                  ; Cold miss #2 (hum_pf -> 2nd pipelined DDR4 read B!)
    add edi, eax
    add edi, ebx
    add edi, edx
    add esi, 64
    add ebp, 64
    dec ecx
    jnz .hum_loop
    rdtsc
    sub eax, [0x2C408]
    mov [0x2C40C], eax              ; hum_mlp_cyc

    ; Expected checksum: sum_{i=0..63} ((0x11110000+i) + (0x22220000+i) + 0xA00A)
    ; = 64 * (0x3333A00A) + 2*(63*64/2) = 0xCCE80280 + 0x0FC0 = 0xCCE81240
    cmp edi, 0xCCE81240
    jne fail_24_sum

    mov ebx, [0x2C404]              ; stlb_1500_cyc
    mov ecx, [0x2C40C]              ; hum_mlp_cyc
    mov eax, 0xCAFE0024
    xor edx, edx
    EXIT_OK

fail_24_itlb: mov edx, 0x2401
    EXIT_OK
fail_24_stlb: mov edx, 0x2402
    EXIT_OK
fail_24_sum:  mov edx, 0x2403
    mov ecx, edi
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs_s, _, out_s = run_asm("w24_serial", asm, max_cycles=2500000, extra_args=["--ddr-lat", "25"])
    assert regs_s["EDX"] == 0 and regs_s["EAX"] == 0xCAFE0024, f"W24 serial failed: {regs_s}"
    regs_p, _, out_p = run_asm("w24_pipe", asm, max_cycles=2500000, extra_args=["--ddr-lat", "25", "--pipe"])
    assert regs_p["EDX"] == 0 and regs_p["EAX"] == 0xCAFE0024, f"W24 pipe failed: {regs_p}"
    m_pmu = re.search(r"PMU\s+L1DM=(\d+)\s+HUM=(\d+)\s+L2M=(\d+)\s+TLBW=(\d+)", out_p)
    assert m_pmu, f"W24 missing PMU line:\n{out_p}"
    hum_hits = int(m_pmu.group(2))
    assert hum_hits >= 128, f"W24 HUM hits too low ({hum_hits}):\n{out_p}"
    assert regs_p["ECX"] < regs_s["ECX"], (
        f"W24 pipelined DDR4 MLP ({regs_p['ECX']}c) should beat serial ({regs_s['ECX']}c)!"
    )
    print(f"  PASS  [W24] v6.2 HUM+2-way MLP+2K S-TLB+16 I-TLB (HUM={hum_hits}, MLP={regs_p['ECX']}c vs {regs_s['ECX']}c serial = {regs_s['ECX']/regs_p['ECX']:.2f}x, 6MiB_TLB={regs_p['EBX']}c)")


def test_w25_v63_bpu_spectlb_io_l1d_hum():
    """[W25] v6.3 Full Microarchitecture Suite:
    (A) ITTAGE RET-exclusion + 3-table polymorphic CALL/RET prediction
    (B) bpu_arch_restore (arch_ras_tos) across non-branch flushes (STD/CLD + mem_viol)
    (C) Non-flushing 2-cycle speculative S-TLB->L1 D-TLB refill + exact #PF (P=0, WP, D=0)
    (D) 64 KiB 4-way L1I + 32K x 1 evicted-code page bitmap exact SMC catch after 128 KiB sweep
    (E) Non-flushing IN AL/AX/EAX (upper-EAX merge + port 0x94 single-read) / OUT / FWAIT / A20 OUT 0xF2
    (F) L1D Store-HUM + 4-entry scattered store-line micro-cache + Load-HUM coherence under cold misses
    """
    asm = PM32_PROLOG + r"""
    ENTER_PM32
    SET_IDT 14, pf_isr_25
    SET_IDT 13, bad_fault_25
    SET_IDT 6,  bad_fault_25

    ; Identity-map 0..16 MiB (PD @ 0x50000, PT0..PT3 @ 0x51000..0x54000) with P=1,W=1,U=1,A=1,D=1
    mov edi, 0x50000
    xor eax, eax
    mov ecx, 5120
    cld
    rep stosd
    mov dword [0x50000], 0x51007
    mov dword [0x50004], 0x52007
    mov dword [0x50008], 0x53007
    mov dword [0x5000C], 0x54007
    xor ecx, ecx
.pt25:
    mov eax, ecx
    shl eax, 12
    or  eax, 0x67                   ; P=1, W=1, U=1, A=1, D=1
    mov [0x51000 + ecx*4], eax
    inc ecx
    cmp ecx, 4096
    jb .pt25

    ; Enable Paging + CR0.WP (bit 16) so Ring-0 write to W=0 page triggers #PF!
    mov eax, 0x50000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80010000
    mov cr0, eax
    jmp 0x08:.pg25_on
.pg25_on:

    ; ---- Subtest A: Polymorphic Indirect CALL + RET (ITTAGE RET-exclusion!) ----
    mov dword [0x2D000], poly_fn0
    mov dword [0x2D004], poly_fn1
    mov dword [0x2D008], poly_fn2
    mov dword [0x2D00C], poly_fn3
    xor esi, esi                    ; accumulator
    xor ecx, ecx
.poly_loop:
    mov eax, ecx
    and eax, 3
    mov edx, [0x2D000 + eax*4]
    call edx
    inc ecx
    cmp ecx, 256
    jb .poly_loop
    ; 64 * (1 + 2 + 4 + 8) = 960
    cmp esi, 960
    jne fail_25_poly

    ; ---- Subtest B: Deep 6-level CALL stack + non-branch flushes (STD/CLD + mem_viol) ----
    mov ecx, 16
    xor esi, esi
.ras_loop:
    push ecx
    call deep_l1
    pop ecx
    dec ecx
    jnz .ras_loop
    cmp esi, 16 * 6
    jne fail_25_ras

    ; ---- Subtest C: Speculative 2-cycle S-TLB->L1 D-TLB refill + #PF (P=0, WP, D=0) ----
    ; Warm 24 distinct pages (0x200000..0x217000) into L2 S-TLB (> 16-entry L1 D-TLB!)
    mov edi, 0x200000
    xor ecx, ecx
.warm24:
    mov eax, ecx
    add eax, 0x55000000
    mov [edi], eax
    add edi, 0x1000
    inc ecx
    cmp ecx, 24
    jb .warm24

    ; 4x interleaved read+write sweep over all 24 pages (speculative S-TLB refill, 0 flushes!)
    mov edx, 4
.sweep24_outer:
    mov edi, 0x200000
    xor ecx, ecx
.sweep24_in:
    mov eax, [edi]
    add eax, 1
    mov [edi], eax
    add edi, 0x1000
    inc ecx
    cmp ecx, 24
    jb .sweep24_in
    dec edx
    jnz .sweep24_outer
    cmp dword [0x200000], 0x55000004
    jne fail_25_spectlb
    cmp dword [0x217000], 0x5500001B
    jne fail_25_spectlb

    ; Clear P=0 on page 0x20C000, W=0 on page 0x20D000, D=0 on page 0x20E000, and invlpg all 3!
    mov dword [0x51000 + 0x20C*4], 0x00000000
    mov dword [0x51000 + 0x20D*4], 0x0020D065   ; P=1, W=0, U=1, A=1, D=1
    mov dword [0x51000 + 0x20E*4], 0x0020E027   ; P=1, W=1, U=1, A=1, D=0!
    invlpg [0x20C000]
    invlpg [0x20D000]
    invlpg [0x20E000]

    mov dword [0x2D100], 0          ; pf_count
    ; (1) Read unmapped page 0x20C000 -> #PF(err=0), ISR maps it -> read returns 0x55000010
    mov eax, [0x20C000]
    cmp eax, 0x55000010
    jne fail_25_pf1
    cmp dword [0x2D100], 1
    jne fail_25_pf1
    cmp dword [0x2D104], 0x20C000
    jne fail_25_pf1
    cmp dword [0x2D108], 0x00       ; non-present read, Ring 0 -> err=0
    jne fail_25_pf1

    ; (2) Write read-only page 0x20D000 -> #PF(err=3: P=1, W=1), ISR sets W=1 -> store succeeds!
    mov dword [0x20D000], 0xDEADBEEF
    cmp dword [0x20D000], 0xDEADBEEF
    jne fail_25_pf2
    cmp dword [0x2D100], 2
    jne fail_25_pf2
    cmp dword [0x2D104], 0x20D000
    jne fail_25_pf2
    cmp dword [0x2D108], 0x03       ; P=1 + W=1 -> err=3
    jne fail_25_pf2

    ; (3) Write clean D=0 page 0x20E000 -> PTW must set D=1 (no #PF!) and store succeeds!
    mov dword [0x20E000], 0x13572468
    cmp dword [0x20E000], 0x13572468
    jne fail_25_d0
    cmp dword [0x2D100], 2          ; NO extra #PF!
    jne fail_25_d0
    test dword [0x51000 + 0x20E*4], 0x40 ; D bit MUST now be set!
    jz fail_25_d0

    ; ---- Subtest D: 32 x 4 KiB code pages (128 KiB > 64 KiB 4-way L1I) + bitmap SMC catch ----
    ; Populate 32 code pages @ 0x120000..0x13F000 (each stub: mov eax, 0x11110000+i; ret)
    mov edi, 0x120000
    xor ecx, ecx
.mk_ev_stubs:
    mov byte  [edi + 0], 0xB8       ; mov eax, imm32
    mov eax, ecx
    add eax, 0x11110000
    mov dword [edi + 1], eax
    mov byte  [edi + 5], 0xC3       ; ret
    add edi, 0x1000
    inc ecx
    cmp ecx, 32
    jb .mk_ev_stubs

    ; Execute ALL 32 pages (and also sweep 2048 lines inside 0x120000..0x13FFFF -> forces evictions!)
    xor esi, esi
    mov edi, 0x120000
    xor ecx, ecx
.call_ev_stubs:
    call edi
    add esi, eax
    add edi, 0x1000
    inc ecx
    cmp ecx, 32
    jb .call_ev_stubs
    ; Fill 64 KiB L1I with extra NOP+RET stubs across 0x140000..0x15FFFF (128 KiB > 64 KiB L1I!)
    mov edi, 0x140000
    mov ecx, 2048                   ; 2048 * 64B = 128 KiB!
.mk_evict_l1i:
    mov byte [edi], 0xC3
    add edi, 64
    dec ecx
    jnz .mk_evict_l1i
    mov edi, 0x140000
    mov ecx, 2048
.run_evict_l1i:
    call edi
    add edi, 64
    dec ecx
    jnz .run_evict_l1i

    ; Now page 0x120000 is 100% evicted from 64 KiB L1I, tracked ONLY by 32K x 1 ev_bm!
    ; Modify 0x120000 in place -> MUST trigger exact bitmap SMC flush & execute new code!
    mov dword [0x120001], 0x22229999
    mov edi, 0x120000
    call edi
    cmp eax, 0x22229999
    jne fail_25_smc_bm

    ; ---- Subtest E: Non-flushing IN AL/AX/EAX (upper-EAX merge + port 0x94) / OUT / FWAIT ----
    mov dx, 0x0080
    mov eax, 0x12345678
    out dx, eax
    fwait
    ; Test IN AL preserves EAX[31:8]
    mov eax, 0xAABBCC00
    in  al, dx
    cmp eax, 0xAABBCC78
    jne fail_25_io
    ; Test IN AX preserves EAX[31:16]
    mov eax, 0xDDEEFF00
    in  ax, dx
    cmp eax, 0xDDEE5678
    jne fail_25_io
    ; Test IN EAX writes full 32 bits
    xor eax, eax
    in  eax, dx
    cmp eax, 0x12345678
    jne fail_25_io
    ; Test read-sensitive auto-increment port 0x94 (MUST execute strictly once per IN!)
    mov dx, 0x0094
    xor eax, eax
    out dx, ax
    in  ax, dx
    cmp ax, 0x1000
    jne fail_25_io
    in  ax, dx
    cmp ax, 0x1001
    jne fail_25_io
    in  ax, dx
    cmp ax, 0x1002
    jne fail_25_io
    ; Test A20 port 0xF2 still flushes cleanly (toggle off -> check 0 -> toggle on -> check 1 -> off)
    mov dx, 0x00F2
    mov al, 1
    out dx, al
    in  al, dx
    cmp al, 1
    jne fail_25_io
    xor al, al
    out dx, al
    in  al, dx
    test al, al
    jnz fail_25_io

    ; ---- Subtest F: L1D Store-HUM + 4-Entry Scattered Store Micro-Cache + Load-HUM Coherence ----
    ; Pre-fill 32 cold lines @ 0x880000 + i*64
    xor ecx, ecx
.init_cold25:
    mov eax, ecx
    shl eax, 6
    mov edx, ecx
    add edx, 0x33330000
    mov [0x880000 + eax], edx
    inc ecx
    cmp ecx, 32
    jb .init_cold25
    ; Evict 0x880000 from L1D & 1 MiB L2 via 1.5 MiB sweep @ 0xC00000
    mov esi, 0xC00000
    mov ecx, 49152
    xor eax, eax
.evict25:
    add eax, [esi]
    add esi, 32
    dec ecx
    jnz .evict25
    ; Warm 4 distinct hot store lines S0..S3 @ 0x190000, 0x190100, 0x190200, 0x190300 (sets disjoint from 0x880000!)
    mov dword [0x190000], 0
    mov dword [0x190100], 0
    mov dword [0x190200], 0
    mov dword [0x190300], 0

    ; Interleave cold L1D miss with stores & byte-writes & reads across all 4 hot lines (Store-HUM + Load-HUM!)
    xor edi, edi
    mov esi, 0x880000
    xor ecx, ecx
.sthum_loop:
    mov eax, [esi]                  ; Cold L1D miss (triggers DC_REFILL_REQ!)
    add [0x190000], ecx             ; Hot store #0 (Store-HUM!)
    mov byte [0x190100], cl         ; Hot byte store #1 (Store-HUM byte-merge!)
    mov word [0x190200], cx         ; Hot word store #2 (Store-HUM!)
    mov [0x190300], eax             ; Hot dword store #3 (Store-HUM!)
    mov ebx, [0x190000]             ; Load-HUM reading freshly Store-HUM'd line!
    mov edx, [0x190300]             ; Load-HUM reading freshly Store-HUM'd line!
    add edi, ebx
    add edi, edx
    add esi, 64
    inc ecx
    cmp ecx, 32
    jb .sthum_loop

    ; Verify final values of all 4 streams:
    ; [0x190000] = sum(0..31) = 496
    cmp dword [0x190000], 496
    jne fail_25_sthum
    cmp byte  [0x190100], 31
    jne fail_25_sthum
    cmp word  [0x190200], 31
    jne fail_25_sthum
    cmp dword [0x190300], 0x3333001F
    jne fail_25_sthum
    ; Expected edi = sum_{k=0..31} (k*(k+1)/2 + 0x33330000 + k)
    ; sum(k*(k+1)/2, 0..31) = 31*32*33/6 = 5456
    ; sum(0x33330000+k, 0..31) = 32*0x33330000 + 496 = 0x666001F0
    ; total = 0x666001F0 + 5456 (0x1550) = 0x66601740
    cmp edi, 0x66601740
    jne fail_25_sthum

    mov eax, 0xCAFE0025
    xor edx, edx
    EXIT_OK

; --- Polymorphic CALL targets ---
align 16
poly_fn0: add esi, 1
          ret
align 16
poly_fn1: add esi, 2
          ret
align 16
poly_fn2: add esi, 4
          ret
align 16
poly_fn3: add esi, 8
          ret

; --- 6-level nested CALL chain with internal non-branch flushes (STD/CLD + mem_viol) ---
deep_l1: inc esi
         call deep_l2
         ret
deep_l2: inc esi
         call deep_l3
         ret
deep_l3: inc esi
         call deep_l4
         ret
deep_l4: inc esi
         call deep_l5
         ret
deep_l5: inc esi
         call deep_l6
         ret
deep_l6: inc esi
         std                        ; non-branch flush (bpu_arch_restore!)
         cld                        ; non-branch flush (bpu_arch_restore!)
         ; Trigger store-forwarding mem_viol flush with delayed base address
         mov eax, 0x2D200
         imul eax, eax, 1
         imul eax, eax, 1
         mov dword [eax], 0x12345678
         mov ebx, [0x2D200]
         cmp ebx, 0x12345678
         jne fail_25_ras
         ret

; --- #PF Handler for Subtest C ---
pf_isr_25:
    push eax
    push ebx
    mov eax, cr2
    mov [0x2D104], eax
    mov ebx, [esp + 8]              ; error code
    mov [0x2D108], ebx
    inc dword [0x2D100]
    cmp eax, 0x20C000
    je .fix_c
    cmp eax, 0x20D000
    je .fix_d
    jmp bad_fault_25
.fix_c:
    mov dword [0x51000 + 0x20C*4], 0x0020C067
    invlpg [0x20C000]
    jmp .pf_ret
.fix_d:
    mov dword [0x51000 + 0x20D*4], 0x0020D067
    invlpg [0x20D000]
.pf_ret:
    pop ebx
    pop eax
    add esp, 4
    iretd

bad_fault_25:    mov edx, 0x25FF
                 EXIT_OK
fail_25_poly:    mov edx, 0x2501
                 EXIT_OK
fail_25_ras:     mov edx, 0x2502
                 EXIT_OK
fail_25_spectlb: mov edx, 0x2503
                 EXIT_OK
fail_25_pf1:     mov edx, 0x2504
                 EXIT_OK
fail_25_pf2:     mov edx, 0x2505
                 EXIT_OK
fail_25_d0:      mov edx, 0x2506
                 EXIT_OK
fail_25_smc_bm:  mov edx, 0x2507
                 EXIT_OK
fail_25_io:      mov edx, 0x2508
                 EXIT_OK
fail_25_sthum:   mov edx, 0x2509
                 mov ecx, edi
                 EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w25_v63_suite", asm, max_cycles=3000000, extra_args=["--ddr-lat", "25", "--pipe"])
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0025, f"W25 failed: {regs}\n{out}"
    m_br = re.search(r"BR=(\d+)\s+MISP=(\d+)", out)
    misp_s = f"BR={m_br.group(1)} MISP={m_br.group(2)}" if m_br else ""
    print(f"  PASS  [W25] v6.3 ITTAGE+ArchRAS+SpecTLB+32K-SMC-BM+ZeroFlushIO+StoreHUM ({misp_s})")


# ============================================================================
# [W26] v6.4 Zero-Flush PUSHFD/POPFD/Sreg/RDTSC + REP Trip-Count Predictor
#       Verifies:
#         A) OoO MOV r32/r16/m16, Sreg + PUSH Sreg (ES/CS/SS/DS/FS/GS) + same/changed MOV DS
#         B) PUSHFD;CLI fast path, CLI;PUSHFD & STI;PUSHFD ordering (wait_if),
#            zero-flush POPFD (DF unchanged), DF-change POPFD (DF 0->1->0)
#         C) In-pipeline RDTSC monotonicity + exact flags/GPR preservation
#         D) REP trip-count predictor: ECX=16 (4x), ECX=18 (4x->1x tail), ECX=0->12
#            (livelock guard), under-predict (16->24), over-predict (16->5), varying counts
# ============================================================================
def test_w26_v64_zero_flush_sys_and_rep_pred():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32

    ; --- Subtest A: OoO MOV r32/r16/m16, Sreg + PUSH Sreg + same/changed MOV Sreg ---
    mov ax, 0x0010
    mov fs, ax
    mov gs, ax
    ; Same-descriptor MOV DS, ax (zero-flush fast path!)
    mov ds, ax
    mov es, ax
    ; MOV r32, Sreg (zero-extends selector to 32b)
    mov eax, 0xDEAD0000
    mov eax, ds
    cmp eax, 0x00000010
    jne fail_26a
    ; MOV r16, Sreg (preserves upper 16b!)
    mov ebx, 0xBEEF0000
    mov bx, cs
    cmp ebx, 0xBEEF0008
    jne fail_26a
    ; MOV m16, Sreg
    mov dword [0x2E000], 0x11223344
    mov [0x2E000], ss
    cmp dword [0x2E000], 0x11220010
    jne fail_26a
    ; PUSH ES / CS / SS / DS / FS / GS -> verify exact 32-bit zero-extended stack slots
    push es
    push cs
    push ss
    push ds
    push fs
    push gs
    pop eax
    cmp eax, 0x00000010
    jne fail_26a
    pop eax
    cmp eax, 0x00000010
    jne fail_26a
    pop eax
    cmp eax, 0x00000010
    jne fail_26a
    pop eax
    cmp eax, 0x00000010
    jne fail_26a
    pop eax
    cmp eax, 0x00000008
    jne fail_26a
    pop eax
    cmp eax, 0x00000010
    jne fail_26a

    ; Changed-descriptor MOV FS, 0x18 (base=0x1000) -> must flush & use new base!
    mov dword [0x2E100], 0xA1B2C3D4
    mov ax, 0x0018
    mov fs, ax
    mov eax, [fs:0x2D100]           ; 0x1000 + 0x2D100 = 0x2E100!
    cmp eax, 0xA1B2C3D4
    jne fail_26a
    mov ax, 0x0010
    mov fs, ax

    ; --- Subtest B: PUSHFD/POPFD + CLI/STI Ordering + DF-Change Flush ---
    ; 1) CLI; PUSHFD must observe IF=0; STI; PUSHFD must observe IF=1 (wait_if serialization!)
    cli
    pushfd
    pop eax
    test eax, 0x200
    jnz fail_26b
    ; PUSHFD; CLI idiom (Win98 spinlock): PUSHFD must observe OLD IF=1 before CLI!
    sti
    pushfd
    cli
    pop eax
    test eax, 0x200
    jz fail_26b
    ; Verify CLI took effect right after PUSHFD
    pushfd
    pop ebx
    test ebx, 0x200
    jnz fail_26b

    ; 2) Zero-flush POPFD (DF=0 -> DF=0) changing arithmetic flags (CF/ZF/SF/OF/PF) + IF=1
    mov eax, 0x00000202 | 0x000008C5 ; IF=1, OF=1, SF=1, ZF=1, PF=1, CF=1, DF=0
    push eax
    popfd
    jnc fail_26b
    jnz fail_26b
    jns fail_26b
    jno fail_26b
    jnp fail_26b
    ; Immediately read back via PUSHFD -> MUST see IF=1 and all flags intact
    pushfd
    pop ecx
    and ecx, 0x00000ED5
    cmp ecx, 0x00000AC5             ; IF(200)+OF(800)+SF(80)+ZF(40)+PF(4)+CF(1) = 0xAC5, DF=0
    jne fail_26b

    ; 3) DF-changing POPFD (DF=0 -> DF=1 -> DF=0) + string direction check!
    mov eax, 0x00000402             ; DF=1, IF=0
    push eax
    popfd
    mov edi, 0x2E208
    mov eax, 0x55667788
    stosd                           ; DF=1 -> EDI becomes 0x2E204!
    cmp edi, 0x2E204
    jne fail_26b
    mov eax, 0x00000002             ; DF=0
    push eax
    popfd
    mov eax, 0x55667788
    stosd                           ; DF=0 -> EDI becomes 0x2E208!
    cmp edi, 0x2E208
    jne fail_26b
    cmp dword [0x2E208], 0x55667788
    jne fail_26b
    cmp dword [0x2E204], 0x55667788
    jne fail_26b

    ; --- Subtest C: In-Pipeline OoO RDTSC Monotonicity ---
    rdtsc
    mov esi, eax
    mov edi, edx
    ; Run some work
    mov ecx, 16
.tsc_spin:
    add ebx, ecx
    dec ecx
    jnz .tsc_spin
    rdtsc
    cmp edx, edi
    jb fail_26c
    ja .tsc_ok
    cmp eax, esi
    jbe fail_26c
.tsc_ok:

    ; --- Subtest D: REP Trip-Count Predictor (4x, 4x->1x tail, 0->12 livelock, under/over, varying) ---
    cld
    ; D1) Constant ECX=16 (multiple of 4) repeated 12 times -> trains conf>=2 -> 0-flush!
    mov edx, 12
.rep16_loop:
    mov edi, 0x2E400
    mov eax, 0x12340000
    add eax, edx
    mov ecx, 16
    rep stosd
    cmp ecx, 0
    jne fail_26d
    cmp edi, 0x2E400 + 64
    jne fail_26d
    dec edx
    jnz .rep16_loop
    cmp dword [0x2E400], 0x12340001
    jne fail_26d
    cmp dword [0x2E43C], 0x12340001
    jne fail_26d

    ; D2) Non-multiple-of-4 ECX=18 (4*4 + 2 tail) on BOTH REP STOSD & REP MOVSD repeated 10 times!
    mov dword [0x2E500 + 72], 0x99887766 ; sentinel right after 18 dwords
    mov dword [0x2E600 + 72], 0x55443322 ; sentinel right after 18 dwords
    mov edx, 10
.rep18_loop:
    mov edi, 0x2E500
    mov eax, 0xABCD0000
    add eax, edx
    mov ecx, 18
    rep stosd
    cmp ecx, 0
    jne fail_26d
    cmp edi, 0x2E500 + 72
    jne fail_26d
    mov esi, 0x2E500
    mov edi, 0x2E600
    mov ecx, 18
    rep movsd
    cmp ecx, 0
    jne fail_26d
    cmp edi, 0x2E600 + 72
    jne fail_26d
    dec edx
    jnz .rep18_loop
    cmp dword [0x2E600 + 68], 0xABCD0001
    jne fail_26d
    cmp dword [0x2E500 + 72], 0x99887766 ; sentinel untouched!
    jne fail_26d
    cmp dword [0x2E600 + 72], 0x55443322 ; sentinel untouched!
    jne fail_26d

    ; D3) Livelock guard: train cnt=0 (4 times) then call SAME REP PC with ECX=12!
    mov ebx, 0
.rep0_then_12:
    mov edi, 0x2E700
    mov eax, 0x77770000
    add eax, ebx
    xor ecx, ecx
    cmp ebx, 4
    jb .do_rep0
    mov ecx, 12
.do_rep0:
    rep stosd
    cmp ecx, 0
    jne fail_26d
    inc ebx
    cmp ebx, 7
    jb .rep0_then_12
    cmp dword [0x2E700], 0x77770006
    jne fail_26d
    cmp dword [0x2E700 + 44], 0x77770006
    jne fail_26d

    ; D4) Under-predict (16 -> 24) & Over-predict (16 -> 5) on same REP PC!
    mov ebx, 0
.rep_uo:
    mov edi, 0x2E800
    mov eax, 0x33330000
    add eax, ebx
    mov ecx, 16
    cmp ebx, 4
    jne .not_under
    mov ecx, 24                     ; under-predict: 16 predicted, 8 more remain!
.not_under:
    cmp ebx, 5
    jne .not_over
    mov ecx, 5                      ; over-predict: 16 predicted, only 5 actual!
.not_over:
    rep stosd
    cmp ecx, 0
    jne fail_26d
    inc ebx
    cmp ebx, 6
    jb .rep_uo
    cmp dword [0x2E800 + 16], 0x33330005 ; 5th dword overwritten by ebx=5
    jne fail_26d
    cmp dword [0x2E800 + 20], 0x33330004 ; 6th dword still from ebx=4 (24 dwords)
    jne fail_26d
    cmp dword [0x2E800 + 92], 0x33330004 ; 24th dword from ebx=4!
    jne fail_26d

    ; D5) Back-to-back REP MOVSW + ADC CX,CX + REP MOVSB (ScanDisk memcpy idiom!):
    ;     Train both P1 & P2 to trip_count=0 (conf>=2), then run with CX=12 (SHR->6)
    ;     so P2 speculatively emits rep_exit_emit before P1's rep_exit_under redirects!
    mov dword [0x2E900], 0xAABBCCDD
    mov dword [0x2E904], 0x11223344
    mov dword [0x2E908], 0x55667788
    mov dword [0x2E940], 0
    mov dword [0x2E944], 0
    mov dword [0x2E948], 0
    mov ecx, 0
    call .d5_copy
    mov ecx, 0
    call .d5_copy
    mov esi, 0x2E900
    mov edi, 0x2E940
    mov ecx, 12
    call .d5_copy
    cmp dword [0x2E940], 0xAABBCCDD
    jne fail_26d
    cmp dword [0x2E944], 0x11223344
    jne fail_26d
    cmp dword [0x2E948], 0x55667788
    jne fail_26d
    jmp .d5_done
.d5_copy:
    shr ecx, 1
    rep movsw
    adc ecx, ecx
    rep movsb
    ret
.d5_done:

    mov eax, 0xCAFE0026
    xor edx, edx
    EXIT_OK

fail_26a: mov edx, 0x2601
          EXIT_OK
fail_26b: mov edx, 0x2602
          EXIT_OK
fail_26c: mov edx, 0x2603
          EXIT_OK
fail_26d: mov edx, 0x2604
          EXIT_OK

align 8
gdt:
    dq 0x0000000000000000           ; 0x00
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    dq 0x00CF92001000FFFF           ; 0x18 32-bit data, base=0x00001000
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w26_v64_sys_rep", asm, max_cycles=500000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0026, f"W26 failed: {regs}\n{out}"
    print("  PASS  [W26] v6.4 Zero-Flush PUSHFD/POPFD/Sreg/RDTSC + REP Trip-Count Predictor")


# ============================================================================
# [W27] Descriptor cache coherence + REP under Windows segments (expand-down DS/ES, unequal bases, exact limit faults)
#       + speculative divide on the wrong path + back-to-back D-TLB misses
# ============================================================================
def test_w27_desc_cache_rep_segments_spec_div():
    asm = PM32_PROLOG + r"""
%define FLT_CNT 0x2C000
%define FLT_ECX 0x2C004
%define FLT_ESI 0x2C008
%define FLT_EDI 0x2C00C
%define FLT_CR2 0x2C010
%define RESUME  0x2C014
%define FLT_ERR 0x2C018

; load ES twice (fill + hit) and compare a dword behind it:  CHECK_ES expected, code
%macro CHECK_ES 2
    mov ax, 0x20
    mov es, ax
    mov es, ax
    cmp dword [es:0x10], %1
    mov edx, %2
    jne fail
%endmacro

start:
    ENTER_PM32
    SET_IDT 0,  de_isr
    SET_IDT 11, flt_isr
    SET_IDT 13, flt_isr
    SET_IDT 14, flt_isr
    mov dword [FLT_CNT], 0
    ; three data windows, told apart by the dword at +0x10
    mov dword [0x50010], 0xAAAA0001
    mov dword [0x51010], 0xAAAA0002
    mov dword [0x52010], 0xAAAA0003
    mov dword [0x53010], 0xAAAA0004
    mov dword [0x54010], 0xAAAA0005
    ; private GDT copies: 0x24000 (used), 0x25000 (second table), 0x28000 (another page to be mapped over 0x24000)
    mov esi, gdt
    mov edi, 0x24000
    mov ecx, 16
    rep movsd
    mov esi, gdt
    mov edi, 0x25000
    mov ecx, 16
    rep movsd
    mov esi, gdt
    mov edi, 0x28000
    mov ecx, 16
    rep movsd
    mov word [0x25000+0x20+2], 0x3000        ; second table: base 0x53000
    mov word [0x28000+0x20+2], 0x4000        ; remapped page: base 0x54000
    lgdt [gdtr1]

    ; ---- (A1) rewrite the cached descriptor with a dword / word / byte store
    CHECK_ES 0xAAAA0001, 0x2701
    mov word [0x24000+0x20+2], 0x1000        ; base 0x51000
    mov es, ax                               ; directly behind the store
    cmp dword [es:0x10], 0xAAAA0002
    mov edx, 0x2702
    jne fail
    mov byte [0x24000+0x20+3], 0x20          ; base 0x52000
    CHECK_ES 0xAAAA0003, 0x2703
    ; ---- (A2) not present any more: must fault, not hit
    and byte [0x24000+0x20+5], 0x7F
    mov dword [RESUME], .np_done
    mov es, ax
    mov edx, 0x2704
    jmp fail
.np_done:
    cmp dword [FLT_CNT], 1
    mov edx, 0x2705
    jne fail
    or  byte [0x24000+0x20+5], 0x80
    CHECK_ES 0xAAAA0003, 0x2706
    ; ---- (A3) another table with the same selector
    lgdt [gdtr2]
    CHECK_ES 0xAAAA0004, 0x2707
    lgdt [gdtr1]
    CHECK_ES 0xAAAA0003, 0x2708

    ; ---- paging: identity map 4 MiB, linear 0x100000 is an alias of physical 0x24000
    mov ax, 0x10
    mov es, ax
    mov edi, 0x40000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x40000], 0x00041007
    mov edi, 0x41000
    mov eax, 7
    mov ecx, 1024
.pt: stosd
    add eax, 0x1000
    dec ecx
    jnz .pt
    mov dword [0x41000 + 0x100*4], 0x00024007
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp .pg
.pg:
    CHECK_ES 0xAAAA0003, 0x2709
    ; ---- (A4) store through the alias mapping
    mov word [0x100000+0x20+2], 0x0000       ; base 0x50000
    CHECK_ES 0xAAAA0001, 0x270A
    ; ---- (A5) the GDT page is mapped to other memory
    mov dword [0x41000 + 0x24*4], 0x00028007
    invlpg [0x24000]
    CHECK_ES 0xAAAA0005, 0x270B
    mov dword [0x41000 + 0x24*4], 0x00024007
    mov eax, cr3
    mov cr3, eax
    CHECK_ES 0xAAAA0001, 0x270C

    ; ---- (B1) REP MOVSD / STOSD, all lengths 0..41, expand-down DS and ES (selector 0x28, offsets above 0xEE60)
    mov ax, 0x28
    mov ds, ax
    mov es, ax
    xor ebx, ebx
.len:
    mov edi, 0x30000                         ; source pattern, cleared target
    mov ecx, 48
    lea eax, [ebx*4+0x5A000000]
.fill: mov [edi], eax
    mov dword [edi+0x1000], 0xEEEEEEEE
    add eax, 0x10101
    add edi, 4
    dec ecx
    jnz .fill
    mov esi, 0x30000
    mov edi, 0x31000
    mov ecx, ebx
    rep movsd
    mov edx, 0x2711
    test ecx, ecx
    jnz fail
    lea eax, [ebx*4+0x30000]
    cmp esi, eax
    jne fail
    lea eax, [ebx*4+0x31000]
    cmp edi, eax
    jne fail
    xor ecx, ecx
.cmp: cmp ecx, ebx
    jae .tail
    mov eax, [0x30000+ecx*4]
    cmp eax, [0x31000+ecx*4]
    mov edx, 0x2712
    jne fail
    inc ecx
    jmp .cmp
.tail: cmp dword [0x31000+ebx*4], 0xEEEEEEEE
    mov edx, 0x2713
    jne fail
    mov edi, 0x31000
    mov ecx, ebx
    mov eax, 0x77000000
    or  eax, ebx
    rep stosd
    cmp dword [0x31000+ebx*4], 0xEEEEEEEE
    mov edx, 0x2714
    jne fail
    test ebx, ebx
    jz .next
    cmp [0x31000+ebx*4-4], eax
    mov edx, 0x2715
    jne fail
.next:
    inc ebx
    cmp ebx, 42
    jb .len

    ; ---- (B2) different bases: DS.base = 0x1000, ES.base = 0. Offsets are 0x1004 apart, linear addresses only 4:
    ;           the copy must replicate the first dword
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov dword [0x33000], 0x12345678
    mov dword [0x33004], 0
    mov dword [0x33050], 0
    mov ax, 0x18
    mov ds, ax
    mov esi, 0x32000
    mov edi, 0x33004
    mov ecx, 20
    rep movsd
    mov ax, 0x10
    mov ds, ax
    cmp dword [0x33050], 0x12345678
    mov edx, 0x2721
    jne fail

    ; ---- (B3) segment limit inside a 4x group: ES limit 0x3106F, fault at every position of the group
    xor ebx, ebx
.lim:
    mov dword [FLT_CNT], 0
    mov dword [RESUME], .lim_f
    mov ax, 0x30
    mov es, ax
    mov esi, 0x30000
    lea edi, [ebx*4+0x31034]
    mov ecx, 20
    rep movsd
    mov edx, 0x2731
    jmp fail
.lim_f:
    mov edx, 0x2732
    cmp dword [FLT_CNT], 1
    jne fail
    lea eax, [ebx+5]                         ; 15-ebx dwords fit
    cmp [FLT_ECX], eax
    mov edx, 0x2733
    jne fail
    cmp dword [FLT_EDI], 0x31070
    mov edx, 0x2734
    jne fail
    mov eax, 15
    sub eax, ebx
    lea eax, [eax*4+0x30000]
    cmp [FLT_ESI], eax
    mov edx, 0x2735
    jne fail
    inc ebx
    cmp ebx, 8
    jb .lim
    mov ax, 0x10
    mov es, ax

    ; ---- (C) divide by zero on the wrong path of an unpredictable branch must stay invisible
    mov dword [FLT_CNT], 0
    mov dword [0x2C020], 0
    mov ebx, 0x1D872B41
    mov ecx, 300
.dv:
    mov eax, ebx                             ; xorshift
    shl eax, 13
    xor ebx, eax
    mov eax, ebx
    shr eax, 17
    xor ebx, eax
    mov eax, ebx
    shl eax, 5
    xor ebx, eax
    mov esi, ebx
    and esi, 1                               ; divisor 0 or 1
    jz .skip
    mov eax, ebx
    xor edx, edx
    div esi
    cmp eax, ebx
    mov edx, 0x2741
    jne fail
.skip:
    mov eax, ebx                             ; independent divide right behind it
    and eax, 0xFFFF
    xor edx, edx
    mov esi, 10
    div esi
    imul eax, eax, 10
    add eax, edx
    mov edx, ebx
    and edx, 0xFFFF
    cmp eax, edx
    mov edx, 0x2742
    jne fail
    dec ecx
    jnz .dv
    cmp dword [0x2C020], 0
    mov edx, 0x2743
    jne fail
    ; a real one is taken once
    mov dword [RESUME], .de_done
    xor edx, edx
    mov eax, 5
    xor esi, esi
    div esi
    mov edx, 0x2744
    jmp fail
.de_done:
    cmp dword [0x2C020], 1
    mov edx, 0x2745
    jne fail

    ; ---- (D) two loads per page over 200 pages (each pair misses the D-TLB), then the second one faults
    mov ebx, 0x200000
    mov ecx, 200
.pw: mov [ebx+0x40], ebx
    mov [ebx+0x86], ecx
    add ebx, 0x1000
    dec ecx
    jnz .pw
    mov eax, cr3
    mov cr3, eax
    mov ebx, 0x200000
    mov ecx, 200
.pr: mov eax, [ebx+0x40]
    mov esi, [ebx+0x86]
    cmp eax, ebx
    mov edx, 0x2751
    jne fail
    cmp esi, ecx
    mov edx, 0x2752
    jne fail
    add ebx, 0x1000
    dec ecx
    jnz .pr
    mov dword [0x41000 + 0x211*4], 0          ; page 0x211000 not present
    mov eax, cr3
    mov cr3, eax
    mov dword [FLT_CNT], 0
    mov dword [RESUME], .pf_done
    mov eax, [0x210040]
    mov esi, [0x211086]
    mov edx, 0x2753
    jmp fail
.pf_done:
    cmp dword [FLT_CR2], 0x211086
    mov edx, 0x2754
    jne fail
    cmp eax, 0x210000
    mov edx, 0x2755
    jne fail

    xor edx, edx
    mov eax, 0xCAFE0027
    EXIT_OK
fail:
    mov ax, 0x10
    mov ds, ax
    mov eax, 0xBAD00027
    EXIT_OK

flt_isr:                                      ; #NP / #GP / #PF: note the registers, continue at [RESUME]
    mov [ss:FLT_ECX], ecx
    mov [ss:FLT_ESI], esi
    mov [ss:FLT_EDI], edi
    pop dword [ss:FLT_ERR]
    push eax
    mov eax, cr2
    mov [ss:FLT_CR2], eax
    mov eax, [ss:RESUME]
    mov [ss:esp+4], eax
    pop eax
    inc dword [ss:FLT_CNT]
    iretd
de_isr:
    push eax
    mov eax, [ss:RESUME]
    mov [ss:esp+4], eax
    pop eax
    inc dword [ss:0x2C020]
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    dq 0x00CF92001000FFFF           ; 0x18 data, base 0x00001000
    dq 0x00CF92050000FFFF           ; 0x20 data, base 0x00050000 (rewritten by the test)
    dq 0x004096000000EE60           ; 0x28 expand-down data as in Win32 processes: valid offsets 0xEE61..4G
    dq 0x004392000000106F           ; 0x30 data, limit 0x3106F
    dq 0
gdtr:
    dw 63
    dd gdt
gdtr1:
    dw 63
    dd 0x24000
gdtr2:
    dw 63
    dd 0x25000
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w27_desc_rep_div", asm, max_cycles=900000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0027, f"W27 failed: {regs}\n{out}"
    print("  PASS  [W27] Descriptor cache coherence + REP under Windows segments + speculative divide + paired D-TLB misses")


# ============================================================================
# [W28] D-TLB misses around mispredicted branches: an older load misses the D-TLB in the very cycle in which the flush removes the
#       younger load that is parked in front of it. 64 combinations of address and branch latency; the same code runs without
#       paging first (reference sums). A lost parked load stops every later load and store (found on the board as a hang).
# ============================================================================
def test_w28_dtlb_park_vs_flush():
    asm = PM32_PROLOG + r"""
; VAR n, m: B (older load, address ready after n steps), a random branch (resolved after m steps), A (younger loads on both paths)
%macro VAR 2
    mov ecx, 60
%%l:
    imul ebx, ebx, 1103515245
    add ebx, 12345
    mov edi, ebx
    shr edi, 11
    and edi, 0x1FF000
    mov esi, ebx
    shr esi, 7
    and esi, 0x1FF000
%rep %1
    lea esi, [esi+4]
%endrep
    mov edx, ebx
    shr edx, 24
%rep %2
    add edx, 2
%endrep
    add ebp, [0x400000+esi]
    test dl, 1
    jnz %%x
    add ebp, [0x400100+edi]
    add ebp, [0x400180+edi]
    jmp %%y
%%x:
    add ebp, [0x400200+edi]
    xor ebp, [0x400280+edi]
%%y:
    mov [0x400300+edi], ebp
    dec ecx
    jnz %%l
    mov eax, [sumi]
    mov edx, [sump]
    mov [edx+eax*4], ebp
    inc dword [sumi]
%endmacro

start:
    ENTER_PM32
    mov dword [sump], 0x30000
    call init
    call run
    ; page directory 0x40000, page tables 0x41000 / 0x42000: identity map of 8 MiB
    mov edi, 0x40000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x40000], 0x00041007
    mov dword [0x40004], 0x00042007
    mov edi, 0x41000
    mov eax, 7
    mov ecx, 2048
.pt: stosd
    add eax, 0x1000
    dec ecx
    jnz .pt
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp .pg
.pg:
    mov dword [sump], 0x32000
    call init
    call run
    mov esi, 0x30000
    mov edi, 0x32000
    mov ecx, 64
    repe cmpsd
    mov edx, 0x2801
    jne fail
    xor edx, edx
    mov eax, 0xCAFE0028
    EXIT_OK
fail:
    mov eax, 0xDEAD0028
    EXIT_OK

init:                                   ; the same data and the same random numbers for both passes
    mov edi, 0x400000
    mov eax, 0x9E3779B9
    mov ecx, 512
.i: mov [edi], eax
    lea eax, [eax*5+0x1234567]
    mov [edi+0x100], eax
    lea eax, [eax*5+0x1234567]
    mov [edi+0x180], eax
    mov [edi+0x200], ecx
    mov [edi+0x280], eax
    mov dword [edi+0x300], 0
%assign k 1
%rep 7
    mov [edi+k*4], eax
%assign k k+1
%endrep
    add edi, 0x1000
    dec ecx
    jnz .i
    mov dword [sumi], 0
    ret

run:
    mov ebx, 0x12345678
    xor ebp, ebp
%assign n 0
%rep 8
%assign m 0
%rep 8
    VAR n, m
%assign m m+1
%endrep
%assign n n+1
%endrep
    ret

align 8
sumi: dd 0
sump: dd 0
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w28_dtlb_park", asm, max_cycles=1500000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0028, f"W28 failed: {regs}\n{out}"
    print("  PASS  [W28] D-TLB misses parked while a mispredicted branch flushes the younger one")


# ============================================================================
# [W29] Many FP->integer results in the same few cycles: 64-bit FP stores, FCOMI, FNSTSW, IMUL and MUL all wait for one slow
# divide / square root. The auxiliary write-back FIFO of v6.4 overflowed (lost write: wrong data or a hang). Every value is checked.
# ============================================================================
def test_w29_fp_int_writeback_burst():
    import random
    body, chk = [], 0
    for v in range(24):
        rng = random.Random(900 + v)
        slow = rng.choice(["fdiv st0, st1", "fsqrt", "fdivr st0, st1"])
        L = ["    fild dword [n144]", "    fild dword [n%d]" % rng.choice([144, 9, 16])] + ["    " + slow, "    fld st0", "    mov ecx, 0", "    mov ebx, 7"]
        k = 0
        for _ in range(rng.randint(12, 22)):
            x = rng.random()
            if x < 0.55: L.append(f"    fst qword [0x30000+{8 * k}]"); k += 1
            elif x < 0.8: L += ["    fcomi st0, st1", "    adc ecx, 1"] if rng.random() < 0.5 else ["    fcomi st0, st1"]
            else: L.append(rng.choice(["    imul edx, ebx, 77", "    imul esi, ebx, 5", "    fcom st1\n    fnstsw ax"]))
        L += ["    fstp qword [0x31000]", "    fstp st0", "    fstp st0", f"    mov ecx, {k}", "    mov esi, 0x30000", f".c{v}:", "    mov eax, [esi]", "    cmp eax, [0x31000]", f"    mov edx, {0x2900 + v}", "    jne fail",
              "    mov eax, [esi+4]", "    cmp eax, [0x31004]", "    jne fail", "    mov dword [esi], 0", "    mov dword [esi+4], 0", "    add esi, 8", "    dec ecx", f"    jnz .c{v}"]
        body.append("\n".join(L))
    # the queue behind the FP unit runs full: one multiply a clock (three chains) has the write port, every 64-bit store needs it twice
    for v in range(24, 32):
        slow = ["fdiv st0, st1", "fsqrt"][v & 1]; reg = {"ebx": 7, "esi": 11, "edi": 13}; n = 14 + v - 24; k = 0
        L = ["    fild dword [n144]", "    fild dword [n9]"] + [f"    mov {x}, {y}" for x, y in reg.items()] + ["    " + slow]
        for i in range(n):
            L.append(f"    fst qword [0x30000+{8 * k}]"); k += 1
            for x, m in list(zip(reg, (77, 5, 9)))[i % 3:][:1 + (v >> 1 & 1)]: L.append(f"    imul {x}, {x}, {m}"); reg[x] = reg[x] * m & 0xFFFFFFFF
        L += ["    fstp qword [0x31000]", "    fstp st0", f"    mov edx, {0x2900 + v}"] + [c for x, y in reg.items() for c in (f"    cmp {x}, 0x{y:x}", "    jne fail")] + [f"    mov ecx, {k}", "    mov esi, 0x30000", f".c{v}:", "    mov eax, [esi]", "    cmp eax, [0x31000]", "    jne fail",
              "    mov eax, [esi+4]", "    cmp eax, [0x31004]", "    jne fail", "    mov dword [esi], 0", "    mov dword [esi+4], 0", "    add esi, 8", "    dec ecx", f"    jnz .c{v}"]
        body.append("\n".join(L))
    # the same with MOVD r32, mm: these need no place in the store queue, so nothing else limits their number
    for v in range(32, 38):
        reg = {"ebx": 7, "esi": 11, "edi": 13}; n = 20 + 5 * (v - 32); G = ["eax", "ecx", "ebp"]
        L = ["    emms", "    movq mm0, [m0]", "    movq mm1, [m1]", "    movq mm2, [m2]", "    pmaddwd mm3, mm0"] + [f"    mov {x}, {y}" for x, y in reg.items()]
        for i in range(n): x, m = list(zip(reg, (77, 5, 9)))[i % 3]; L += [f"    movd {G[i % 3]}, mm{i % 3}", f"    imul {x}, {x}, {m}"]; reg[x] = reg[x] * m & 0xFFFFFFFF
        L += [f"    mov edx, {0x2900 + v}"] + [c for x, y in (*reg.items(), ("eax", 0x11111111), ("ecx", 0x22222222), ("ebp", 0x33333333)) for c in (f"    cmp {x}, 0x{y:x}", "    jne fail")] + ["    emms", "    xor ebp, ebp"]
        body.append("\n".join(L))
    # MOVD next to stores of x87 numbers: these take three stages of the same pipe instead of one, so a MOVD catches up with them. No number may come under the name of another one
    for v in range(38, 46):
        rng = random.Random(900 + v); G = {"eax": 0, "ecx": 1, "ebx": 2, "edi": 1}; want = {}
        L = ["    emms", "    movq mm0, [m0]", "    movq mm1, [m1]", "    movq mm2, [m2]", "    por mm0, [nan]"] + [f"    mov {x}, 0" for x in G]
        for i in range(60):
            if rng.random() < 0.5: L.append(f"    {rng.choice(['fst dword', 'fst qword', 'fist dword'])} [0x30100+{8 * rng.randrange(16)}]")
            for _ in range(rng.choice([1, 1, 2])): x = rng.choice(list(G)); j = rng.randrange(3); L.append(f"    movd {x}, mm{j}"); want[x] = 0x11111111 * (j + 1)
            if rng.random() < 0.3: L.append(f"    {rng.choice(['paddw mm3, mm4', 'pmullw mm5, mm1', 'imul esi, ebp, 5'])}")
        L += [f"    mov edx, {0x2900 + v}"] + [c for x, y in want.items() for c in (f"    cmp {x}, 0x{y:x}", "    jne fail")] + ["    emms", "    fninit"]
        body.append("\n".join(L))
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    fninit
    mov dword [0x32000], 12
.again:
""" + "\n".join(body) + r"""
    dec dword [0x32000]
    jnz .again
    xor edx, edx
    mov eax, 0xCAFE0029
    EXIT_OK
fail:
    mov eax, 0xDEAD0029
    EXIT_OK
align 8
n144: dd 144
n9:   dd 9
n16:  dd 16
align 8
m0:   dq 0x1234567811111111
m1:   dq 0x1234567822222222
m2:   dq 0x1234567833333333
nan:  dq 0xC000000000000000
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w29_aux_burst", asm, max_cycles=1500000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0029, f"W29 failed: {regs}\n{out}"
    print("  PASS  [W29] bursts of FP->integer results (64-bit stores, FCOMI, FNSTSW) and multiplies on one write port, MOVD next to converting stores")


# ============================================================================
# [W30] MMX as an operating system and a debugger see it: CPUID bit, #NM with CR0.TS / CR0.EM (lazy FPU switch), #UD for the undefined
# encodings, TOP = 0, registers are the significands of R0..R7 with exponent FFFF, FNSAVE / FRSTOR of MMX state, 16-bit addressing.
# (All data operations: category mmx of sim/fuzz_unicorn.py.)
# ============================================================================
def test_w30_mmx_architecture():
    ud = [(0x60 | 0xC, 0xC1), (0x6D, 0xC1), (0x71, 0xC1), (0x71, 0xCA), (0x72, 0xDA), (0x73, 0xE2), (0x73, 0xC9), (0xD0, 0xC1), (0xD4, 0xC1), (0xD6, 0xC1), (0xD7, 0xC1), (0xDA, 0xC1), (0xDE, 0xC1),
          (0xE0, 0xC1), (0xE3, 0xC1), (0xE4, 0xC1), (0xE6, 0xC1), (0xE7, 0xC1), (0xEA, 0xC1), (0xEE, 0xC1), (0xF0, 0xC1), (0xF4, 0xC1), (0xF6, 0xC1), (0xF7, 0xC1), (0xFB, 0xC1), (0x7A, 0xC1), (0x7C, 0xC1)]
    uds = "\n".join(f"    mov dword [RESUME], .u{i}\n    db 0x0F, 0x{a:02X}, 0x{b:02X}, 0x05\n    mov edx, {0x3020 + i}\n    jmp fail\n.u{i}:" for i, (a, b) in enumerate(ud))
    asm = PM32_PROLOG + r"""
%define NM_CNT 0x2C000
%define UD_CNT 0x2C004
%define RESUME 0x2C008
start:
    ENTER_PM32
    SET_IDT 7, nm_isr
    SET_IDT 6, ud_isr
    xor eax, eax
    mov [NM_CNT], eax
    mov [UD_CNT], eax
    mov eax, 1
    cpuid
    test edx, 1 << 23
    mov edx, 0x3001
    jz fail
    ; ---- lazy FPU switch: the first MMX instruction after TS := 1 traps, the handler clears TS and restores the state
    fninit
    mov dword [0x30000], 0x01234567
    mov dword [0x30004], 0x89ABCDEF
    movq mm0, [0x30000]
    movq mm5, mm0
    paddd mm5, mm5
    fnsave [0x30100]                         ; also resets the FPU
    mov eax, cr0
    or eax, 8
    mov cr0, eax
    movq [0x30010], mm5                      ; #NM -> FRSTOR
    cmp dword [NM_CNT], 1
    mov edx, 0x3002
    jne fail
    cmp dword [0x30010], 0x02468ACE
    mov edx, 0x3003
    jne fail
    cmp dword [0x30014], 0x13579BDE
    jne fail
    ; ---- FNSAVE image of an MMX state: TOP = 0, register 5 = significand + exponent FFFF
    mov eax, [0x30104]
    and eax, 0x3800
    mov edx, 0x3004
    jnz fail
    cmp dword [0x30100+28+50], 0x02468ACE
    mov edx, 0x3005
    jne fail
    cmp dword [0x30100+28+54], 0x13579BDE
    jne fail
    cmp word [0x30100+28+58], 0xFFFF
    jne fail
    ; ---- EMMS, MOVD and the immediate shifts trap as well; every kind once
%macro TRAP 1+
    mov eax, cr0
    or eax, 8
    mov cr0, eax
    inc dword [0x2C00C]
    %1
    mov eax, [0x2C00C]
    inc eax
    cmp eax, [NM_CNT]
    jne fail
%endmacro
    mov dword [0x2C00C], 0
    mov edx, 0x3006
    TRAP emms
    TRAP movd mm1, ecx
    TRAP movd ecx, mm1
    TRAP psllw mm1, 3
    TRAP movq [0x30020], mm1
    TRAP paddb mm1, [0x30000]
    TRAP pxor mm3, mm3
    ; ---- x87 stack pointer: MMX sets TOP to 0, wherever it was; the register numbers are absolute
    fninit
    fld1
    fldpi
    fldz                                     ; TOP = 5: R7 = 1.0, R6 = pi, R5 = 0
    movq [0x30030], mm7
    fnstsw ax
    test ax, 0x3800
    mov edx, 0x3007
    jnz fail
    cmp dword [0x30034], 0x80000000
    mov edx, 0x3008
    jne fail
    movq [0x30030], mm6
    cmp dword [0x30034], 0xC90FDAA2
    jne fail
    cmp dword [0x30030], 0x2168C235
    jne fail
    emms
    fld1                                     ; TOP 0 -> 7
    fnstsw ax
    and ax, 0x3800
    cmp ax, 0x3800
    mov edx, 0x3009
    jne fail
    fstp dword [0x30040]
    cmp dword [0x30040], 0x3F800000
    jne fail
    ; ---- bits 79..64: ones in every register that an MMX instruction writes, also in the copy of an x87 number, whose source keeps its own
%macro REG 5                                 ; image, register, significand (upper, lower half), bits 79..64
    cmp dword [%1+28+10*%2], %4
    jne fail
    cmp dword [%1+28+10*%2+4], %3
    jne fail
    cmp word [%1+28+10*%2+8], %5
    jne fail
%endmacro
    fninit
    fld1
    fldpi
    fldz                                     ; R7 = 1.0, R6 = pi, R5 = 0.0
    movq mm0, mm7
    movq mm1, mm0
    db 0x0F, 0x7F, 0xF2                      ; movq mm2, mm6 (store form)
    movq mm3, mm5
    fnsave [0x30100]                         ; (TOP = 0: ST(i) = R(i))
    mov edx, 0x3011
    REG 0x30100, 0, 0x80000000, 0, 0xFFFF
    REG 0x30100, 1, 0x80000000, 0, 0xFFFF
    REG 0x30100, 2, 0xC90FDAA2, 0x2168C235, 0xFFFF
    REG 0x30100, 3, 0, 0, 0xFFFF
    REG 0x30100, 5, 0, 0, 0
    REG 0x30100, 6, 0xC90FDAA2, 0x2168C235, 0x4000
    REG 0x30100, 7, 0x80000000, 0, 0x3FFF
    frstor [0x30100]                         ; R0..R3 come back as MMX numbers, R5..R7 as x87 numbers
    movq mm4, mm1
    movq mm5, mm6
    movq mm6, mm4
    fnsave [0x30180]
    mov edx, 0x3012
    REG 0x30180, 0, 0x80000000, 0, 0xFFFF
    REG 0x30180, 2, 0xC90FDAA2, 0x2168C235, 0xFFFF
    REG 0x30180, 4, 0x80000000, 0, 0xFFFF
    REG 0x30180, 5, 0xC90FDAA2, 0x2168C235, 0xFFFF
    REG 0x30180, 6, 0x80000000, 0, 0xFFFF
    REG 0x30180, 7, 0x80000000, 0, 0x3FFF
    frstor [0x30180]
    emms
    fld1
    fldpi
    fxch                                     ; R6 = 1.0, R7 = pi
    movq mm0, mm7
    movq mm1, mm6
    movq mm2, mm4                            ; MMX number, but x87 instructions have written since
    fnsave [0x30100]
    mov edx, 0x3013
    REG 0x30100, 0, 0xC90FDAA2, 0x2168C235, 0xFFFF
    REG 0x30100, 1, 0x80000000, 0, 0xFFFF
    REG 0x30100, 2, 0x80000000, 0, 0xFFFF
    REG 0x30100, 6, 0x80000000, 0, 0x3FFF
    REG 0x30100, 7, 0xC90FDAA2, 0x2168C235, 0x4000
    ; all kinds of writers, each on top of an x87 number
    frstor [0x30100]
    emms
    fld1
    fldpi
    fldpi
    fldpi
    fldpi
    fldpi
    fldpi
    fldpi
    mov ecx, 0x00030005
    movq mm0, [0x30000]
    movd mm1, [0x30000]
    movd mm2, ecx
    movq mm3, mm0
    pmullw mm3, mm2
    psrlq mm4, 3
    pxor mm5, mm5
    packuswb mm6, mm2
    paddd mm7, [0x30000]
    fnsave [0x30180]
    mov edx, 0x3014
    REG 0x30180, 0, 0x89ABCDEF, 0x01234567, 0xFFFF
    REG 0x30180, 1, 0, 0x01234567, 0xFFFF
    REG 0x30180, 2, 0, 0x00030005, 0xFFFF
    REG 0x30180, 3, 0, 0x03695B03, 0xFFFF
    REG 0x30180, 4, 0x1921FB54, 0x442D1846, 0xFFFF
    REG 0x30180, 5, 0, 0, 0xFFFF
    REG 0x30180, 6, 0x00000305, 0x0000FF00, 0xFFFF
    REG 0x30180, 7, 0x09ABCDEF, 0x01234567, 0xFFFF
    ; a mispredicted path writes a register with an MMX instruction: when it is taken back, the x87 number is there again, and its copy needs new upper bits
    mov ecx, 40
    mov esi, 0x2545F491
.mp:
    fninit
    fld1                                     ; R7 = 1.0
    mov eax, esi
    shl eax, 13
    xor esi, eax
    mov eax, esi
    shr eax, 17
    xor esi, eax
    mov eax, esi
    shl eax, 5
    xor esi, eax
    imul eax, esi, 0x01000193
    imul eax, eax, 0x01000193
    test eax, 0x10000                        ; known late, nobody can predict it
    jz .mp_copy
    paddd mm7, mm7                           ; 1.0 + 1.0 as MMX numbers: 0
    movq mm1, mm7
    movq mm2, mm1
    jmp .mp_next
.mp_copy:
    movq mm1, mm7
    movq mm2, mm1
    fnsave [0x30100]
    mov edx, 0x3015
    REG 0x30100, 1, 0x80000000, 0, 0xFFFF
    REG 0x30100, 2, 0x80000000, 0, 0xFFFF
    REG 0x30100, 7, 0x80000000, 0, 0x3FFF
.mp_next:
    dec ecx
    jnz .mp
    fninit
    ; ---- 16-bit addressing, segment override, base + index store
    mov ebx, 0x3000
    mov esi, 0x10
    mov dword [0x3018], 0xCAFEBABE
    mov dword [0x301C], 0x0BADF00D
    a16 movq mm2, [bx+si+8]
    mov edi, 0x30000
    mov ecx, 0x10
    movq [edi+ecx*4+8], mm2
    cmp dword [0x30048], 0xCAFEBABE
    mov edx, 0x300A
    jne fail
    cmp dword [0x3004C], 0x0BADF00D
    jne fail
    ; ---- undefined encodings
""" + uds + f"""
    cmp dword [UD_CNT], {len(ud)}
""" + r"""
    mov edx, 0x3010
    jne fail
    xor edx, edx
    mov eax, 0xCAFE0030
    EXIT_OK
fail:
    mov eax, 0xDEAD0030
    EXIT_OK

nm_isr:
    push eax
    inc dword [NM_CNT]
    clts
    cmp dword [NM_CNT], 1
    jne .x
    frstor [0x30100]
.x: pop eax
    iretd
ud_isr:
    inc dword [UD_CNT]
    push eax
    mov eax, [RESUME]
    mov [esp+4], eax
    pop eax
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w30_mmx", asm, max_cycles=1500000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0030, f"W30 failed: {regs}\n{out}"
    print("  PASS  [W30] MMX architecture: CPUID, #NM / #UD, x87 aliasing, FNSAVE / FRSTOR, upper bits of copies, addressing forms")


# ============================================================================
# [W31] Double shifts by CL next to multiplies. DIV_PREP (latches the count) only reports its completion; when IMUL and the first
# SHLD CL kept the write-back port busy, the DIV_PREP of a second SHLD CL overwrote the waiting completion: the ROB head never finished.
# Interrupts are off, so nothing can hide a hang. All results are compared with values computed here.
# ============================================================================
def test_w31_double_shift_cl_behind_imul():
    import random
    M = 0xFFFFFFFF
    blocks = []
    for v in range(40):
        rng = random.Random(3100 + v)
        cl, a, m = rng.randint(1, 31), rng.getrandbits(32), rng.getrandbits(15) | 1
        d, s, e, f = (rng.getrandbits(32) for _ in range(4))
        pad = [rng.choice(["", "    test ebp, ebp\n", "    nop\n", "    imul ebp, ebp, 3\n"]) for _ in range(4)]
        op1, op2 = rng.choice(["shld", "shrd"]), rng.choice(["shld", "shrd"])
        sh = lambda op, x, y: ((x << cl) | (y >> (32 - cl))) & M if op == "shld" else ((x >> cl) | (y << (32 - cl))) & M
        d1, e1, a1 = d, e, a
        for _ in range(6): a1 = (a1 * m) & M; d1 = sh(op1, d1, s); e1 = sh(op2, e1, f)
        blocks.append(f"""
    mov eax, 0x{a:x}
    mov edx, 0x{d:x}
    mov esi, 0x{s:x}
    mov edi, 0x{e:x}
    mov ebx, 0x{f:x}
    mov ecx, {cl}
    mov dword [0x30000], 6
    align 16
.v{v}:
    imul eax, eax, 0x{m:x}
{pad[0]}    {op1} edx, esi, cl
{pad[1]}    {op2} edi, ebx, cl
{pad[2]}    dec dword [0x30000]
    jnz .v{v}
    cmp eax, 0x{a1:x}
    jne fail
    cmp edx, 0x{d1:x}
    jne fail
    cmp edi, 0x{e1:x}
    jne fail
    inc dword [0x30004]""")
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    mov dword [0x30004], 0
    mov ebp, 5
""" + "\n".join(blocks) + r"""
    xor edx, edx
    mov eax, 0xCAFE0031
    EXIT_OK
fail:
    mov edx, [0x30004]
    or  edx, 0x3100
    mov eax, 0xDEAD0031
    EXIT_OK
align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w31_shld_cl", asm, max_cycles=300000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0031, f"W31 failed: {regs}\n{out}"
    print("  PASS  [W31] SHLD / SHRD by CL next to multiplies: no lost completion")


# ============================================================================
# [W32] 8- and 10-byte FPU / MMX operands across pages whose frames are not contiguous, with a missing second page and at the segment
# limit; FBLD / FBSTP (missing up to v6.4: silently ignored, although the Borland and Delphi libraries print numbers with FBSTP);
# undocumented x87 aliases and SALC.
# ============================================================================
def test_w32_long_operands_and_bcd():
    x = []                                                        # every way in which an 8-byte operand can straddle the page boundary
    for i, o in enumerate(range(0xFF8, 0x1000)):
        x.append(f"""
    mov edx, {0x3200 + i}
    movq mm0, [0x{0x60000 + o:x}]
    movq [0x30000], mm0
    mov esi, 0x30000
    mov edi, 0x30100 + {o - 0xFF8}
    mov ecx, 8
    repe cmpsb
    jne fail
    movq mm1, [0x{0x30200 + 8 * i:x}]                    ; store across the boundary, read back through the identity-mapped frames
    movq [0x{0x60000 + o:x}], mm1
    mov esi, 0x64FF8
    mov edi, 0x30300
    movsd
    movsd
    mov esi, 0x62000
    movsd
    movsd
    mov eax, [0x{0x30200 + 8 * i:x}]
    mov ebx, [0x{0x30204 + 8 * i:x}]
    cmp eax, [0x{0x30300 + o - 0xFF8:x}]
    jne fail
    cmp ebx, [0x{0x30304 + o - 0xFF8:x}]
    jne fail
    FILLP""")
    y = []
    for i, o in enumerate((0x2FFF7, 0x2FFF8, 0x2FFF9, 0x2FFFC, 0x2FFFF)):   # FS limit = 2FFFF
        ok = o + 7 <= 0x2FFFF
        y.append(f"""
    mov edx, {0x3220 + i}
    mov dword [RESUME], .g{i}
    mov ebx, [GP_CNT]
    movq mm2, [fs:0x{o:x}]
.g{i}:
    sub ebx, [GP_CNT]
    cmp ebx, {0 if ok else -1}
    jne fail""")
    asm = PM32_PROLOG + r"""
%define PF_CNT 0x2C000
%define GP_CNT 0x2C004
%define RESUME 0x2C008
%macro FILLP 0                                       ; frames 64000 and 62000 are linear pages 60000 and 61000
    mov esi, 0x30100
    mov edi, 0x64FF8
    mov ecx, 2
    rep movsd
    mov edi, 0x62000
    mov ecx, 2
    rep movsd
%endmacro
%macro CC 1                                          ; condition codes and TOP of the status word
    fnstsw ax
    and eax, 0x7F00
    cmp eax, %1
    jne fail
%endmacro
start:
    ENTER_PM32
    SET_IDT 14, pf_isr
    SET_IDT 13, gp_isr
    xor eax, eax
    mov [PF_CNT], eax
    mov [GP_CNT], eax
    mov dword [0x67010], 0x00005907                  ; BCD operand in the page that is missing later
    mov dword [0x67014], 0
    mov word  [0x67018], 0
    ; page table: identity, but 60000 -> 64000, 61000 -> 62000, 66000 -> 66000, 67000 not present
    mov edi, 0x41000
    mov eax, 3
    mov ecx, 1024
.pt: stosd
    add eax, 0x1000
    dec ecx
    jnz .pt
    mov dword [0x41000+0x60*4], 0x64003
    mov dword [0x41000+0x61*4], 0x62003
    mov dword [0x41000+0x67*4], 0
    mov dword [0x40000], 0x41003
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80000000
    mov cr0, eax
    jmp .on
.on:
    mov edi, 0x30100
    mov eax, 0x03020100
    mov ecx, 4
.f1: stosd
    add eax, 0x04040404
    dec ecx
    jnz .f1
    mov edi, 0x30200
    mov eax, 0x9E3779B9
    mov ecx, 16
.f2: stosd
    imul eax, eax, 0x01000193
    dec ecx
    jnz .f2
    FILLP
    emms
""" + "\n".join(x) + r"""
    ; ---- segment limit: an 8-byte load needs its last byte inside
    mov ax, 0x18
    mov fs, ax
""" + "\n".join(y) + r"""
    ; ---- FBSTP into a missing second page: restarted once, one pop, right digits
    emms
    fninit
    fldpi
    fild dword [n1]
    mov edx, 0x3230
    fbstp [0x66FFB]
    cmp dword [PF_CNT], 1
    jne fail
    CC 0x3800
    cmp dword [0x66FFB], 0x23456789
    jne fail
    cmp dword [0x66FFF], 0x00000001
    mov edx, 0x3231
    jne fail
    cmp word [0x67003], 0x8000
    jne fail
    ; ---- FBLD across the boundary, then exact arithmetic with it
    mov edx, 0x3232
    fbld [0x66FFB]
    CC 0x3000
    fild dword [n1]
    fcompp
    CC 0x7800                                        ; equal (C3), TOP = 7
    fcomp st0
    ; ---- a missing first page of FBLD
    mov dword [0x41000+0x67*4], 0
    invlpg [0x67000]
    mov edx, 0x3233
    fbld [0x67010]
    cmp dword [PF_CNT], 2
    jne fail
    CC 0x7800
    fistp dword [0x30000]
    cmp dword [0x30000], 5907
    jne fail
    ; ---- too large and infinite: packed BCD indefinite
    mov edx, 0x3234
    fild dword [n1]
    fmul st0, st0
    fmul st0, st0                                    ; 1.7e32
    fbstp [0x30010]
    cmp dword [0x30010], 0
    jne fail
    cmp dword [0x30014], 0xC0000000
    jne fail
    cmp word [0x30018], 0xFFFF
    jne fail
    ; ---- undocumented aliases. ST0 = 1, ST1 = 2, ST2 = 3
    fninit
    push dword 3
    fild dword [esp]
    push dword 2
    fild dword [esp]
    push dword 1
    fild dword [esp]
    add esp, 12
    mov edx, 0x3240
    db 0xDC, 0xD1                                    ; FCOM ST1: 1 < 2
    CC 0x2900
    db 0xDD, 0xCA                                    ; FXCH ST2: 3 2 1
    db 0xDC, 0xD1                                    ; FCOM ST1: 3 > 2
    CC 0x2800
    db 0xDF, 0xC9                                    ; FXCH ST1: 2 3 1
    mov edx, 0x3241
    db 0xD9, 0xDA                                    ; FSTP ST2: 3 2
    CC 0x3000
    fist dword [0x30000]
    cmp dword [0x30000], 3
    jne fail
    db 0xDF, 0xD1                                    ; FSTP ST1: 3
    CC 0x3800
    fist dword [0x30000]
    cmp dword [0x30000], 3
    jne fail
    fld1                                             ; 1 3
    mov edx, 0x3242
    db 0xDE, 0xD1                                    ; FCOMP ST1: 1 < 3
    CC 0x3900
    fld1
    db 0xDC, 0xD9                                    ; FCOMP ST1: 1 < 3
    CC 0x3900
    fld1
    db 0xDF, 0xC0                                    ; FFREEP ST0
    CC 0x3900
    fistp dword [0x30000]
    cmp dword [0x30000], 3
    jne fail
    ; ---- SALC: AL = CF ? FF : 00, flags and the rest of EAX unchanged
    mov edx, 0x3250
    mov eax, 0x12345678
    cmp eax, 0x20000000                              ; CF = 1, SF = 1
    db 0xD6
    jnc fail
    jns fail
    cmp eax, 0x123456FF
    jne fail
    cmp eax, eax                                     ; CF = 0, ZF = 1
    db 0xD6
    jne fail
    jc fail
    cmp eax, 0x12345600
    jne fail
    xor edx, edx
    mov eax, 0xCAFE0032
    EXIT_OK
fail:
    mov eax, 0xDEAD0032
    EXIT_OK

pf_isr:                                              ; maps page 67000 (frame 67000) and restarts
    add esp, 4
    inc dword [PF_CNT]
    mov dword [0x41000+0x67*4], 0x67003
    iretd
gp_isr:
    add esp, 4
    inc dword [GP_CNT]
    push eax
    mov eax, [RESUME]
    mov [esp+4], eax
    pop eax
    iretd
align 8
n1: dd -123456789
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
    dq 0x004292000000FFFF                            ; FS: base 0, limit 2FFFF, byte granular
gdtr:
    dw 31
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w32_long_operands", asm, max_cycles=400000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0032, f"W32 failed: {regs}\n{out}"
    print("  PASS  [W32] 8/10-byte operands across scattered / missing pages and at the limit, FBLD / FBSTP, x87 aliases, SALC")


# ============================================================================
# [W33] Renamed segment registers: the same code behind MOV SS / LSS under both stack sizes (uop cache context), descriptors rewritten by
#       late stores, a GDT that is only 4-byte aligned, FLDCW and segment loads sharing one register pool, precise faults of POP Sreg /
#       RETF / IRETD at the stack limit, REP MOVSD between segments with different bases that overlap linearly.
# ============================================================================
def test_w33_segment_renaming():
    asm = PM32_PROLOG + r"""
%define FLT_CNT 0x2C000
%define FLT_ESP 0x2C004
%define FLT_ERR 0x2C008
%define RESUME  0x2C00C
%define G       0x24004                 ; the GDT in use: dword aligned only, selector 0x18 crosses a cache line
%macro CHECK 3                          ; operand, expected, code
    cmp dword %1, %2
    mov edx, %3
    jne fail
%endmacro

start:
    ENTER_PM32
    SET_IDT 11, flt_isr
    SET_IDT 12, flt_isr
    SET_IDT 13, flt_isr
    mov dword [FLT_CNT], 0
    mov esi, gdt
    mov edi, G
    mov ecx, 20
    rep movsd
    lgdt [gdtr1]
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax

    ; ---- (A) MOV SS / LSS switch between a 32-bit and a 16-bit stack; the PUSH behind them has the same address in both modes
    mov esi, 100
.a: mov ecx, esi
    and ecx, 1
    mov ebx, [sstab + ecx*4]            ; 0x10 (B = 1) or 0x38 (B = 0)
    mov esp, 0x1EF00
    mov dword [0x1EEFC], 0
    mov dword [0x0EEFC], 0
    mov ss, bx
    push esi                            ; 0x1EEFC or 0x0EEFC
    pop edi
    push edi
    mov eax, esp
    mov dx, 0x10
    mov ss, dx
    cmp eax, 0x1EEFC                    ; ESP[31:16] is kept by a 16-bit stack
    mov edx, 0x3301
    jne fail
    shl ecx, 16
    xor ecx, 0x1EEFC                    ; the slot that must hold ESI (ECX = 0: B = 1)
    cmp [ecx], esi
    mov edx, 0x3302
    jne fail
    xor ecx, 0x10000
    cmp dword [ecx], 0
    mov edx, 0x3303
    jne fail
    dec esi
    jnz .a
    mov esi, 60
.b: mov ecx, esi
    and ecx, 1
    mov eax, [sstab + ecx*4]
    mov dword [0x2D000], 0x1ED00
    mov [0x2D004], ax
    mov dword [0x1ECFC], 0
    mov dword [0x0ECFC], 0
    lss esp, [0x2D000]
    push esi
    mov dx, 0x10
    mov ss, dx
    shl ecx, 16
    xor ecx, 0x1ECFC
    cmp [ecx], esi
    mov edx, 0x3304
    jne fail
    dec esi
    jnz .b
    mov esp, 0x1F000

    ; ---- (B) a descriptor rewritten by a store whose data comes late; the next instruction loads it
    mov ecx, 64
.t: mov eax, ecx                        ; tags: dword at 0x50010 + i * 0x100
    shl eax, 8
    mov [0x50010 + eax], ecx
    dec ecx
    jnz .t
    mov dx, 0x20
    mov esi, 64
.c: mov eax, esi
    imul eax, eax, 0x01000193
    imul eax, eax, 0x359C449B           ; the inverse: EAX = ESI again
    shl eax, 8
    mov [G + 0x20 + 2], ax
    mov es, dx
    mov ecx, [es:0x10]
    mov fs, dx
    mov ebx, [fs:0x10]
    cmp ecx, esi
    mov edi, 0x3305
    jne fail2
    cmp ebx, esi
    mov edi, 0x3306
    jne fail2
    dec esi
    jnz .c

    ; ---- (C) the descriptor across a cache line
    mov dword [0x1010], 0x33333333      ; (over the start-up code, no longer used)
    mov ax, 0x18
    mov ecx, 8
.d: mov gs, ax
    CHECK [gs:0x10], 0x33333333, 0x3307
    dec ecx
    jnz .d

    ; ---- (D) FLDCW and segment loads take turns; 1.5 rounded down and up
    fninit
    mov word [0x2D010], 0x077F          ; round down
    mov word [0x2D012], 0x0B7F          ; round up
    mov dword [0x2D014], 0x3FC00000     ; 1.5
    xor ebp, ebp
    mov ax, 0x10
    mov bx, 0x18
    mov ecx, 200
.e: fldcw [0x2D010]
    mov es, ax
    fld dword [0x2D014]
    mov fs, bx
    frndint
    mov gs, bx
    fistp dword [0x2D018]
    fldcw [0x2D012]
    mov es, bx
    fld dword [es:0x2C014]              ; the same 1.5 (base 0x1000)
    mov gs, ax
    frndint
    mov fs, ax
    fistp dword [0x2D01C]
    add ebp, [0x2D018]                  ; 1
    add ebp, [0x2D01C]                  ; 2
    dec ecx
    jnz .e
    fninit
    cmp ebp, 600
    mov edx, 0x3308
    jne fail

    ; ---- (E) precise faults: POP Sreg (not present, beyond the table), far return and IRETD across the stack limit
    push dword 0x40                     ; not present
    mov ebx, esp
    mov dword [RESUME], .f1
    pop gs
    mov edx, 0x3309
    jmp fail
.f1: cmp esp, ebx
    mov edx, 0x330A
    jne fail
    CHECK [FLT_ERR], 0x40, 0x330B
    CHECK [FLT_CNT], 1, 0x330C
    mov dword [esp], 0x104              ; beyond the limit of the LDT (none)
    mov dword [RESUME], .f2
    pop fs
    mov edx, 0x330D
    jmp fail
.f2: cmp esp, ebx
    mov edx, 0x330E
    jne fail
    CHECK [FLT_ERR], 0x104, 0x330F
    pop eax
    mov dword [0x31068], .f4            ; EIP, CS at the end of the segment 0x30 (limit 0x3106F)
    mov dword [0x3106C], 0x08
    mov dword [0x31070], 0x2
    mov ax, 0x30
    mov ss, ax
    mov esp, 0x3106C
    mov dword [ss:0x3106C], .f3
    mov dword [RESUME], .f3
    retf                                ; EIP readable, CS beyond the limit
    mov edx, 0x3310
    jmp fail
.f3: cmp esp, 0x3106C
    mov edx, 0x3311
    jne fail
    CHECK [FLT_CNT], 3, 0x3312
    mov dword [0x31068], .f4            ; (the fault's frame was here)
    mov dword [0x3106C], 0x08
    mov esp, 0x31068
    retf                                ; the same place, everything inside
    mov edx, 0x3313
    jmp fail
.f4: cmp esp, 0x31070
    mov edx, 0x3314
    jne fail
    mov esp, 0x31068
    mov dword [RESUME], .f5
    iretd                               ; EFLAGS beyond the limit
    mov edx, 0x3315
    jmp fail
.f5: cmp esp, 0x31068
    mov edx, 0x3316
    jne fail
    CHECK [FLT_CNT], 4, 0x3317
    mov ax, 0x10
    mov ss, ax
    mov esp, 0x1F000

    ; ---- (F) far calls and returns: 32-bit, RETF n, 16-bit operands
    mov ecx, 50
.g: push dword 0x1111
    push dword 0x2222
    call 0x08:.fn8
    cmp esp, 0x1F000
    mov edx, 0x3318
    jne fail
    push word 0x08
    push word .g2
    o16 retf
    mov edx, 0x3319
    jmp fail
.g2: cmp esp, 0x1F000
    mov edx, 0x331A
    jne fail
    pushfd
    push cs
    call .fni
    cmp esp, 0x1F000
    mov edx, 0x331B
    jne fail
    dec ecx
    jnz .g
    jmp .h
.fn8: cmp dword [esp + 8], 0x2222
    mov edx, 0x331C
    jne fail
    cmp dword [esp + 4], 0x08
    mov edx, 0x331D
    jne fail
    retf 8
.fni: iretd
.h:
    ; ---- (G) REP MOVSD, DS base 0x50000, ES base 0x1000, destination 8 bytes behind the source: the pattern repeats
    mov word [G + 0x20 + 2], 0
    mov dword [0x52000], 0xA1A1A1A1
    mov dword [0x52004], 0xB2B2B2B2
    mov ax, 0x18
    mov es, ax
    mov ax, 0x20
    mov ds, ax
    mov esi, 0x2000                     ; linear 0x52000
    mov edi, 0x51008                    ; linear 0x52008
    mov ecx, 64
    rep movsd
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ecx, 33
    mov esi, 0x52000
.i: CHECK [esi], 0xA1A1A1A1, 0x331E
    CHECK [esi + 4], 0xB2B2B2B2, 0x331F
    add esi, 8
    dec ecx
    jnz .i

    xor edx, edx
    mov eax, 0xCAFE0033
    EXIT_OK
fail2:
    mov edx, edi
fail:
    mov ebp, esp
    mov ax, 0x10
    mov ds, ax
    mov ss, ax
    mov esp, 0x1F000
    mov eax, 0xBAD00033
    EXIT_OK

flt_isr:
    pop dword [ss:FLT_ERR]
    push eax
    mov eax, [ss:RESUME]
    mov [ss:esp+4], eax
    pop eax
    inc dword [ss:FLT_CNT]
    iretd

align 4
sstab: dd 0x10, 0x38
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    dq 0x00CF92001000FFFF           ; 0x18 data, base 0x00001000
    dq 0x00CF92050000FFFF           ; 0x20 data, base 0x00050000 (rewritten by the test)
    dq 0x00CF92000000FFFF           ; 0x28
    dq 0x004392000000106F           ; 0x30 data, limit 0x3106F
    dq 0x000092000000FFFF           ; 0x38 16-bit stack, base 0, limit 0xFFFF
    dq 0x00CF12000000FFFF           ; 0x40 not present
    dq 0
gdtr:
    dw 79
    dd gdt
gdtr1:
    dw 79
    dd G
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w33_segren", asm, max_cycles=900000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0033, f"W33 failed: {regs}\n{out}"
    print("  PASS  [W33] renamed segment registers: stack size switches, late descriptor stores, shared FPU control pool, precise faults, far returns")


# ============================================================================
# [W34] REP MOVSD between two segments with different bases whose linear ranges overlap by every distance from -24 to +24 bytes, forward and
#       backward, the source through DS or an FS override: the fast path (4 dwords read, then 4 written) must see the overlap in the linear
#       addresses. Reference: the same copy with single MOVs on the same data.
# ============================================================================
def test_w34_rep_movs_overlap_across_segments():
    asm = PM32_PROLOG + r"""
%define BUF   0x30000
%define SAVE  0x32000
%define N     37
start:
    ENTER_PM32
    cld
    xor edx, edx                    ; errors
    mov dword [ss:0x2F000], -24     ; k
.k:
    ; FS = DS(copy) = 0x18: base BUF + k; ES = 0x20: base BUF - 0x100
    mov eax, [ss:0x2F000]
    add eax, BUF
    mov [ss:gdt + 0x18 + 2], ax
    shr eax, 16
    mov [ss:gdt + 0x18 + 4], al
    mov [ss:gdt + 0x18 + 7], ah
    mov dword [ss:0x2F004], 0       ; variant: bit 0 = DF, bit 1 = through DS
.v:
    call init
    ; the reference: single moves
    call setup
    mov ebx, 4
    test byte [ss:0x2F004], 1
    jz .r
    neg ebx
.r: mov eax, [fs:esi]
    mov [es:edi], eax
    add esi, ebx
    add edi, ebx
    dec ecx
    jnz .r
    mov [ss:0x2F008], esi
    mov [ss:0x2F00C], edi
    call save
    call init
    ; the string instruction
    call setup
    test byte [ss:0x2F004], 1
    jz .up
    std
.up:
    test byte [ss:0x2F004], 2
    jnz .ds
    fs rep movsd
    jmp .done
.ds:
    rep movsd
.done:
    cld
    test ecx, ecx
    jz .c0
    inc edx
.c0:
    cmp esi, [ss:0x2F008]
    je .c1
    inc edx
.c1:
    cmp edi, [ss:0x2F00C]
    je .c2
    inc edx
.c2:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ecx, 0x800 / 4
    xor esi, esi
.cmp:
    mov eax, [BUF + esi*4]
    cmp eax, [SAVE + esi*4]
    je .same
    inc edx
    test edi, edi
    jz .same
    mov eax, [ss:0x2F000]
    mov [ss:0x2F010], eax           ; the last k and variant that failed
    mov eax, [ss:0x2F004]
    mov [ss:0x2F014], eax
.same:
    inc esi
    dec ecx
    jnz .cmp
    inc dword [ss:0x2F004]
    cmp dword [ss:0x2F004], 4
    jne .v
    inc dword [ss:0x2F000]
    cmp dword [ss:0x2F000], 25
    jne .k

    mov ebx, [ss:0x2F010]
    mov ecx, [ss:0x2F014]
    mov eax, 0xCAFE0034
    EXIT_OK

init:                               ; a pattern without repeated dwords
    push eax
    push ecx
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ecx, 0x800
.i: mov al, cl
    imul eax, eax, 29
    add al, ch
    mov [BUF - 1 + ecx], al
    dec ecx
    jnz .i
    pop ecx
    pop eax
    ret
save:
    push eax
    push ecx
    mov ax, 0x10
    mov ds, ax
    mov ecx, 0x800 / 4
.s: mov eax, [BUF - 4 + ecx*4]
    mov [SAVE - 4 + ecx*4], eax
    dec ecx
    jnz .s
    pop ecx
    pop eax
    ret
setup:                              ; linear: source BUF + k + 0x400, destination BUF + 0x400
    mov ax, 0x18
    mov fs, ax
    mov ds, ax
    mov ax, 0x20
    mov es, ax
    mov esi, 0x400
    mov edi, 0x500
    mov ecx, N
    test byte [ss:0x2F004], 1
    jz .fwd
    add esi, (N - 1) * 4
    add edi, (N - 1) * 4
.fwd:
    ret

align 4
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    dq 0x00CF92000000FFFF           ; 0x18 source (base rewritten)
    dq 0x00CF9202FF00FFFF           ; 0x20 destination, base 0x0002FF00
gdtr:
    dw 39
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w34_overlap", asm, max_cycles=9000000)
    k = regs["EBX"] - (1 << 32) if regs["EBX"] >> 31 else regs["EBX"]
    assert regs["EAX"] == 0xCAFE0034 and regs["EDX"] == 0, f"W34 failed: {regs['EDX']} differences, the last at distance {k}, variant {regs['ECX']}\n{out}"
    print("  PASS  [W34] REP MOVSD between overlapping segments: 49 distances, both directions, DS and FS as the source")


def test_w35_device_read_once():
    """
    [W35] A device read happens once, whenever an interrupt arrives: the register counts its reads and returns the next number each time.
    Reads by MOV, MOVZX, ADD and TEST with interrupts every few clocks, at every distance from the read. Fails with the original design: the interrupt
    was taken between the bus access and the retirement, the instruction started again and read the next value.
    """
    asm = PM32_PROLOG + r"""
N equ 400
start:
    ENTER_PM32
    SET_IDT 0x20, isr35
    mov dword [0x2C000], 0
    mov dword [0x2C004], 3
    mov word [0xE100BEE8], 0
    xor ebx, ebx                    ; expected number of the next read
    mov edi, 0xE100BEE8
    mov esi, N
    mov al, 9
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    sti
.l: movzx eax, word [edi]
    lea ecx, [ebx+0]
    and ecx, 15
    or  ecx, 0xE000
    cmp eax, ecx
    jne fail_35_a
    inc ebx
    xor eax, eax
    mov ax, [edi]
    lea ecx, [ebx+0]
    and ecx, 15
    or  ecx, 0xE000
    cmp eax, ecx
    jne fail_35_b
    inc ebx
    xor ebp, ebp
    add ebp, [edi]
    lea ecx, [ebx+0]
    and ecx, 15
    or  ecx, 0xE000
    cmp ebp, ecx
    jne fail_35_c
    inc ebx
    test byte [edi], 1              ; (the number is odd in every round)
    jz  fail_35_d
    inc ebx
    dec esi
    jnz .l
    cli
    mov eax, [0xE100BEEC]
    cmp eax, 4*N
    jne fail_35_e
    cmp dword [0x2C000], N/8        ; there were interrupts
    jb  fail_35_f
    mov ecx, [0x2C000]
    xor edx, edx
    mov eax, 0xCAFE0035
    EXIT_OK

isr35:
    push eax
    inc dword [0x2C000]
    mov eax, [0x2C004]
    add eax, 7
    cmp eax, 250                    ; every distance from 3 to 249 clocks
    jb  .k
    sub eax, 247
.k: mov [0x2C004], eax
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    pop eax
    iretd

fail_35_a: mov edx, 0x3501
    EXIT_OK
fail_35_b: mov edx, 0x3502
    EXIT_OK
fail_35_c: mov edx, 0x3503
    EXIT_OK
fail_35_d: mov edx, 0x3504
    EXIT_OK
fail_35_e: mov edx, 0x3505
    EXIT_OK
fail_35_f: mov edx, 0x3506
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w35_device_read_once", asm, max_cycles=2000000, extra_args=["--mmio-test"])
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0035, f"W35 failed: {regs}"
    print(f"  PASS  [W35] 1600 device reads, each exactly once, with {regs['ECX']} interrupts")


def test_w36_code_store_vs_icache_refill():
    """
    [W36] A routine is modified and called again while the instruction cache is filling another line: the invalidation must not get lost when it
    compares its tags in the clock in which the refill is written. Refills from the L2, from dirty lines of the L1D and from memory, at every distance.
    Fails when the refill can wait for the end of the L1D probe but only the clock of the L2 answer is kept free of snoops.
    """
    asm = PM32_PROLOG + r"""
R equ 0x180000
start:
    ENTER_PM32
    mov edi, 0x100000               ; 8 lines of one set (they hit the L2 only), 4 sets
    mov ecx, 8
.i: mov eax, 0x90C39090
    mov [edi+0x40], eax
    mov [edi+0x80], eax
    mov [edi+0xC0], eax
    mov [edi+0x100], eax
    add edi, 0x4000
    dec ecx
    jnz .i
    mov byte [R], 0xB8              ; mov eax, imm32 / ret
    mov dword [R+1], 0
    mov byte [R+5], 0xC3
    mov eax, R
    call eax
    xor ebx, ebx
    mov ebp, 0x200000               ; lines nobody has touched yet
    mov esi, 3
.round:
%assign k 0
%rep 6
%assign c 0
%rep 30
    inc ebx
    mov dword [ebp], 0x90C39090     ; a new line, dirty in the L1D
    mov edi, R
    times c lea edi, [edi+0]
    mov [edi+1], ebx                ; modifies the routine
    times k nop
%if (c % 5) == 4
    call ebp
%else
    call 0x100000 + (c % 8) * 0x4000 + 0x40 * (1 + (c / 8) % 4)
%endif
    call edi
    cmp eax, ebx
    jne fail_36
    add ebp, 0x2020
%assign c c+1
%endrep
%assign k k+2
%endrep
    dec esi
    jnz .round
    xor edx, edx
    mov ecx, ebx
    mov eax, 0xCAFE0036
    EXIT_OK

fail_36: mov edx, 0x3601
    mov ecx, ebx
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w36_code_store_vs_icache_refill", asm, max_cycles=3000000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0036, f"W36 failed: {regs}"
    print(f"  PASS  [W36] {regs['ECX']} modifications of a routine during refills of the instruction cache")


def test_w37_hint_nops():
    """
    [W37] 0F 18 .. 0F 1F with a ModR/M byte do nothing, as on the P6: all /0../7, registers and every addressing form, prefixes, addresses in pages that
    do not exist (no #PF, no #UD). The x87 FFT code of Prime95 uses PREFETCHT1 with ESP as a data pointer: #UD there ended in a "stack fault".
    """
    lines = []
    for op in range(0x18, 0x20):
        for r in range(8):
            lines += [f"db 0x0F, 0x{op:02X}, 0x{0x03 | r << 3:02X}", f"db 0x0F, 0x{op:02X}, 0x{0x43 | r << 3:02X}, 0x7F", f"db 0x0F, 0x{op:02X}, 0x{0x85 | r << 3:02X}\n    dd 0x00123456", f"db 0x0F, 0x{op:02X}, 0x{0x44 | r << 3:02X}, 0xB3, 0x10",
                      f"db 0x0F, 0x{op:02X}, 0x{0x84 | r << 3:02X}, 0x8B\n    dd 0x7FFFFFFF", f"db 0x0F, 0x{op:02X}, 0x{0x05 | r << 3:02X}\n    dd 0xFFFFF000", f"db 0x0F, 0x{op:02X}, 0x{0xC1 | r << 3:02X}", f"db 0x66, 0x0F, 0x{op:02X}, 0x{0x04 | r << 3:02X}, 0x24", "add esi, 1"]
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    mov edi, 0x40000                ; paging: 4 MB mapped, nothing above
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x40000], 0x41007
    mov edi, 0x41000
    mov eax, 7
    mov ecx, 1024
.p: stosd
    add eax, 0x1000
    dec ecx
    jnz .p
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp .q
.q: xor esi, esi
    mov ebx, 0x90000000
    mov ebp, 0x70000000
    mov ecx, 0x1234
    mov eax, 0x5555AAAA
    mov edx, 3
.l:
""" + "\n".join("    " + l for l in lines) + r"""
    dec edx
    jnz near .l
    cmp esi, 3*64
    jne fail_37
    cmp ebx, 0x90000000
    jne fail_37
    cmp ebp, 0x70000000
    jne fail_37
    cmp ecx, 0x1234
    jne fail_37
    cmp eax, 0x5555AAAA
    jne fail_37
    xor edx, edx
    mov eax, 0xCAFE0037
    EXIT_OK
fail_37: mov edx, 0x3701
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w37_hint_nops", asm, max_cycles=400000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0037, f"W37 failed: {regs}"
    print("  PASS  [W37] 0F 18..1F: 512 forms of the P6 hint NOPs, no fault")


def test_w38_single_step():
    """
    [W38] EFLAGS.TF: vector 1 after every instruction that began with TF = 1, with the address of the next one and DR6.BS. Moves, stores, calls, a jump,
    REP, a load of SS (no trap behind it), CLI / STI, INT n (its handler runs freely), POPFD that clears TF, HLT; in ring 3 with IF = 0 entered by IRETD, as the
    VMM of Windows 98 does (it wants to be back after one instruction: without the trap the machine stops); before a page fault of the next instruction.
    """
    asm = PM32_PROLOG + r"""
%macro STEP 1                       ; the trap behind the instruction before must show this address
%1:
%endmacro
start:
    ENTER_PM32
    SET_IDT 0x01, isr1
    SET_IDT 0x0E, isr14
    SET_IDT 0x30, isr30
    SET_IDT 0x31, isr31
    mov word [0x20000+0x31*8+4], 0xEE00
    mov dword [0x2C000], 0x2C100    ; log
    mov dword [0x2C004], 0          ; ring 3 return address
    mov dword [0x2C008], 0          ; page faults
    mov word [gdt+0x28], 0x67       ; TSS at 0x2B000
    mov word [gdt+0x2A], 0xB000
    mov dword [gdt+0x2C], 0x00008902
    mov dword [0x2B004], 0x1E000
    mov dword [0x2B008], 0x10
    mov ax, 0x28
    ltr ax
    ; ---- ring 0
    xor eax, eax
    pushfd
    or  dword [esp], 0x100
    popfd                           ; TF = 1 from here: no trap behind POPFD itself
    mov eax, 1
    STEP s1
    add eax, 2
    STEP s2
    mov [0x2C080], eax
    STEP s3
    push eax
    STEP s4
    pop ebx
    STEP s5
    call f1
    STEP s7
    imul ebx, ebx, 5
    STEP s8
    jmp near s9
    nop
    nop
    STEP s9
    mov ax, ss
    STEP s10
    mov ss, ax                      ; no trap here
    mov esp, esp
    STEP s12
    cli
    STEP s13
    int 0x30
    inc edx                         ; IRETD set TF again: the first trap is behind this one
    STEP s15
    hlt
    STEP s16
    cmp eax, 0
    STEP p1
    je  short p3                    ; (the decoder makes one predicated operation of this pair)
    STEP p2
    add ebx, 3
    STEP p3
    fld1
    STEP s17
    fstp st0
    STEP s18
    nop
    STEP s19
    pushfd
    STEP s20
    and dword [esp], ~0x100
    STEP s21
    popfd                           ; TF = 0, but it was 1 when POPFD began
    STEP s22
    nop
    nop
    jmp chk1
f1:
    ret

chk1:
    mov esi, 0x2C100
    mov edi, exp1
.c: mov eax, [edi]
    test eax, eax
    jz  .e
    cmp eax, [esi]
    jne fail_38_a
    test dword [esi+4], 0x4000      ; DR6.BS
    jz  fail_38_b
    add esi, 8
    add edi, 4
    jmp .c
.e: cmp esi, [0x2C000]
    jne fail_38_c
    cmp dword [0x2C080], 3
    jne fail_38_d
    ; ---- REP: at least one trap, the last one behind the instruction
    mov dword [0x2C000], 0x2C100
    mov edi, 0x2C090
    mov ecx, 5
    mov al, 0x5A
    pushfd
    or  dword [esp], 0x100
    popfd
    rep stosb
r1: pushfd
    and dword [esp], ~0x100
    popfd
r2: nop
    test ecx, ecx
    jnz fail_38_e
    cmp dword [0x2C091], 0x5A5A5A5A
    jne fail_38_e
    mov esi, 0x2C100
.r: cmp esi, [0x2C000]
    jae fail_38_e
    cmp dword [esi], r1
    lea esi, [esi+8]
    jne .r
    ; ---- ring 3, IF = 0, TF = 1: one instruction of an endless loop
    mov dword [0x2C000], 0x2C100
    mov dword [0x2C004], r3back
    mov [0x2C00C], esp
    mov ax, 0x23
    mov ds, ax
    mov es, ax
    push dword 0x23
    push dword 0x1C000
    push dword 0x00000102           ; TF, IF = 0, IOPL = 0
    push dword 0x1B
    push dword u3
    iretd
r3back:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    cmp dword [0x2C100], u3b
    jne fail_38_f
    ; ---- a step whose next instruction is in a page that is not there
    mov edi, 0x40000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x40000], 0x41007
    mov edi, 0x41000
    mov eax, 7
    mov ecx, 1024
.p: stosd
    add eax, 0x1000
    dec ecx
    jnz .p
    mov dword [0x41000+0x33*4], 0   ; page 0x33000 is missing
    mov byte [0x32FFF], 0x42        ; inc edx, the last byte of page 0x32000
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    jmp .q
.q: mov dword [0x2C000], 0x2C100
    mov dword [0x2C010], pback
    mov edx, 7
    mov eax, 0x32FFF
    pushfd
    or  dword [esp], 0x100
    popfd
    jmp eax                         ; trap: 0x32FFF, then INC EDX, trap: 0x33000, then #PF
pback:
    cmp dword [0x2C100], 0x32FFF
    jne fail_38_g
    cmp dword [0x2C108], 0x33000
    jne fail_38_g
    cmp dword [0x2C008], 1
    jne fail_38_g
    cmp edx, 8
    jne fail_38_g
    xor edx, edx
    mov eax, 0xCAFE0038
    EXIT_OK

fail_38_a: mov edx, 0x3801
    mov ebx, [esi]
    mov ecx, [edi]
    EXIT_OK
fail_38_b: mov edx, 0x3802
    EXIT_OK
fail_38_c: mov edx, 0x3803
    mov ebx, [0x2C000]
    EXIT_OK
fail_38_d: mov edx, 0x3804
    EXIT_OK
fail_38_e: mov edx, 0x3805
    EXIT_OK
fail_38_f: mov edx, 0x3806
    mov ebx, [0x2C100]
    EXIT_OK
fail_38_g: mov edx, 0x3807
    mov ebx, [0x2C100]
    mov ecx, [0x2C108]
    EXIT_OK

isr1:
    push eax
    push edi
    mov edi, [0x2C000]
    mov eax, [esp+8]
    mov [edi], eax
    mov eax, dr6
    mov [edi+4], eax
    xor eax, eax
    mov dr6, eax
    add dword [0x2C000], 8
    test byte [esp+12], 3           ; from ring 3: do not go back
    jnz .r3
    pop edi
    pop eax
    iretd
.r3: mov esp, [0x2C00C]
    jmp dword [0x2C004]
isr14:
    inc dword [0x2C008]
    add esp, 4                      ; error code; go on elsewhere, without TF
    push eax
    mov eax, [0x2C010]
    mov [esp+4], eax
    and dword [esp+12], ~0x100
    pop eax
    iretd
isr30:
    push eax
    mov eax, 3
    add eax, eax
    pop eax
    iretd
isr31:
    iretd
align 16
u3: nop
u3b: jmp u3b

exp1: dd s1, s2, s3, s4, s5, f1, s7, s8, s9, s10, s12, s13, s15, s16, p1, p2, p3, s17, s18, s19, s20, s21, s22, 0

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
    dq 0x00CFFA000000FFFF           ; 0x18 ring 3 code
    dq 0x00CFF2000000FFFF           ; 0x20 ring 3 data
    dq 0                            ; 0x28 TSS
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w38_single_step", asm, max_cycles=400000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0038, f"W38 failed: {regs}"
    print("  PASS  [W38] Single step: 23 addresses in ring 0, REP, ring 3 with IF = 0, before a page fault")


def test_w39_rep_under_single_step():
    """
    [W39] REP string instructions with TF = 1: a trap after every element (addresses: the instruction itself, at last the next one), and the same result as
    without. The fast loops for doublewords made no progress there: the check for overlapping operands ended an "instruction" without having copied anything.
    (One more trap than on a P6 is allowed: the pass that finds ECX = 0.)
    """
    runs = []
    for k, (ins, size, si, di) in enumerate([("rep movsd", 4, 1, 1), ("rep stosd", 4, 0, 1), ("rep movsb", 1, 1, 1), ("rep stosb", 1, 0, 1), ("rep lodsd", 4, 1, 0), ("repe cmpsb", 1, 1, 1), ("repne scasb", 1, 0, 1)]):
        for n in (1, 3, 4, 5, 9, 40):
            runs.append(f"""
    mov dword [0x2C000], 0          ; traps at the instruction / behind it / elsewhere
    mov dword [0x2C004], 0
    mov dword [0x2C008], 0
    mov dword [0x2C010], .i{k}_{n}
    mov dword [0x2C014], .j{k}_{n}
    mov esi, 0x30000
    mov edi, 0x30000 + {0x400 if ins != 'repe cmpsb' else 0x800}
    mov ecx, {n}
    mov eax, {'0xA5' if 'scas' in ins else '0x5A5A5A5A'}
    pushfd
    or  dword [esp], 0x100
    popfd
.i{k}_{n}: {ins}
.j{k}_{n}: pushfd
    and dword [esp], ~0x100
    popfd
    mov edx, 0x3900 + {k * 8}
    mov ebx, {n}
    test ecx, ecx
    jnz fail_39
    cmp esi, 0x30000 + {n * size * si}
    jne fail_39
    cmp edi, 0x30000 + {(0x400 if ins != 'repe cmpsb' else 0x800) + n * size * di}
    jne fail_39
    inc edx
    mov eax, [0x2C000]              ; {n - 1} or {n} traps with the address of the instruction
    sub eax, {n - 1}
    cmp eax, 1
    ja  fail_39
    inc edx
    cmp dword [0x2C004], 1
    jne fail_39""" + (f"""
    inc edx                         ; the bytes
    mov esi, 0x30000
    mov edi, 0x30400
    mov ecx, {n * size}
.c{k}_{n}: mov al, [edi]
    cmp al, {'[esi]' if 'movs' in ins else '0x5A'}
    jne fail_39
    inc esi
    inc edi
    dec ecx
    jnz .c{k}_{n}""" if "movs" in ins or "stos" in ins else ""))
    asm = PM32_PROLOG + """
start:
    ENTER_PM32
    SET_IDT 0x01, isr1
    mov edi, 0x30000                ; source 30000h, the same again at 30800h
    mov eax, 0x01020304
    mov ecx, 64
.f: mov [edi], eax
    mov [edi+0x800], eax
    add eax, 0x04040404
    add edi, 4
    dec ecx
    jnz .f
""" + "\n".join(runs) + """
    xor edx, edx
    mov eax, 0xCAFE0039
    EXIT_OK
fail_39:
    EXIT_OK
isr1:
    push eax
    mov eax, [esp+4]
    cmp eax, [0x2C010]
    jne .a
    inc dword [0x2C000]
    jmp .x
.a: cmp eax, [0x2C014]
    jne .b
    inc dword [0x2C004]
    jmp .x
.b: inc dword [0x2C008]
.x: pop eax
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w39_rep_under_single_step", asm, max_cycles=900000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0039, f"W39 failed (edx: 3900h + 8 * instruction + step, ebx: count): {regs}"
    print("  PASS  [W39] REP under single step: 7 instructions, 1 to 40 elements")


def test_w40_rep_io_blocks():
    """
    [W40] REP INS / REP OUTS move a block of elements at a time (sys_unit, S_RIO_*): data, registers, number of accesses and clocks for each element (3 for
    reading, 4 for writing; one at a time it was 18 and 12). DI goes through 64 KB, a word address for doublewords, backwards, video memory as source and
    destination, also by way of the masked address bit 20 (these go back to single elements), loads right behind it from a fixed address, stores right in front of it, and code that is overwritten: a routine that was just called, the next one. A DMA master beside
    it must not wait for the end of a block (2,000 clocks and more).
    The port is in rep_io_port.h: read number n gives (n + 1) * 9E3779B1h.
    """
    inv = pow(0x9E3779B1, -1, 1 << 32)
    asm = PM32_PROLOG + rf"""
%macro CLOCKS 0                     ; EAX = time, everything before it is done
    push ebx
    push ecx
    push edx
    xor eax, eax
    cpuid
    rdtsc
    pop edx
    pop ecx
    pop ebx
%endmacro
%macro SERIES 1                     ; the next read has this number
    mov edx, 0x164
    mov eax, %1
    out dx, eax
    mov edx, 0x160
%endmacro
%macro CHECK 5                      ; failure code, first number, elements, address, bytes
    mov ebx, %2
    mov ecx, %3
    mov esi, %4
%%l: lea eax, [ebx+1]
    imul eax, eax, 0x9E3779B1
%if %5 == 4
    cmp eax, [esi]
%else
    cmp ax, [esi]
%endif
    mov edx, %1
    jne near fail_40
    add esi, %5
    inc ebx
    dec ecx
    jnz %%l
%endmacro
%macro CHECKSUM 4                   ; failure code, first number, elements, sum of the port for these doublewords
    mov ebx, %2
    mov ecx, %3
    xor esi, esi
%%l: lea eax, [ebx+1]
    imul eax, eax, 0x9E3779B1
    add eax, 4
    rol esi, 5
    xor esi, eax
    inc ebx
    dec ecx
    jnz %%l
    mov edx, 0x16C
    in  eax, dx
    cmp eax, esi
    mov edx, %1
    jne near fail_40
%endmacro
%macro SAME 3                       ; failure code, register, value
    mov edx, %1
    cmp %2, %3
    jne near fail_40
%endmacro
start:
    cli
    xor ax, ax
    mov ds, ax
    mov ss, ax
    mov sp, 0x7000
    mov dx, 0x170                   ; the answer comes a clock later, as from the disk controller
    mov eax, 1
    out dx, eax
    mov dx, 0x164
    xor eax, eax
    out dx, eax
    cld
    mov ax, 0x3001                  ; real mode: 16 words from 3001:FFF0, the 64 KB end inside a page
    mov es, ax
    mov edi, 0x5678FFF0
    mov ecx, 0x00010010
    mov dx, 0x160
    rep insw
    mov [0x0E00], edi
    mov [0x0E04], ecx
    ENTER_PM32
    SAME 0x4001, dword [0x0E00], 0x56780010
    SAME 0x4002, dword [0x0E04], 0x00010000
    CHECK 0x4003, 0, 8, 0x40000, 2
    CHECK 0x4004, 8, 8, 0x30010, 2

    SERIES 100                      ; a page of doublewords
    CLOCKS
    mov ebp, eax
    mov edi, 0x100000
    mov ecx, 1024
    rep insd
    CLOCKS
    sub eax, ebp
    mov [0x2C008], eax
    SAME 0x4005, edi, 0x101000
    SAME 0x4006, ecx, 0
    CHECK 0x4007, 100, 1024, 0x100000, 4

    SERIES 7000                     ; words, not at the beginning of a doubleword, over a page
    CLOCKS
    mov ebp, eax
    mov edi, 0x103F02
    mov ecx, 2048
    rep insw
    CLOCKS
    sub eax, ebp
    mov [0x2C00C], eax
    SAME 0x4008, edi, 0x104F02
    CHECK 0x4009, 7000, 2048, 0x103F02, 2

    mov edx, 0x168                  ; the same doublewords to the port
    xor eax, eax
    out dx, eax
    CLOCKS
    mov ebp, eax
    mov edx, 0x160
    mov esi, 0x100000
    mov ecx, 1024
    rep outsd
    CLOCKS
    sub eax, ebp
    mov [0x2C010], eax
    SAME 0x400A, esi, 0x101000
    SAME 0x400B, ecx, 0
    CHECKSUM 0x400C, 100, 1024, 0

    SERIES 500                      ; doublewords at a word address, one of them in two pages
    mov edi, 0x105FE2
    mov ecx, 20
    rep insd
    SAME 0x400D, edi, 0x106032
    CHECK 0x400E, 500, 20, 0x105FE2, 4

    SERIES 600                      ; backwards
    std
    mov edi, 0x107004
    mov ecx, 5
    rep insd
    cld
    SAME 0x400F, edi, 0x106FF0
    SAME 0x4010, dword [0x107004], {601 * 0x9E3779B1 & 0xFFFFFFFF}
    SAME 0x4011, dword [0x106FF4], {605 * 0x9E3779B1 & 0xFFFFFFFF}

    SERIES 800                      ; into the window at A0000h, out of the linear frame buffer
    mov edi, 0xA0010
    mov ecx, 64
    rep insd
    SAME 0x4012, edi, 0xA0110
    CHECK 0x4013, 800, 64, 0xE0000010, 4
    mov edx, 0x168
    xor eax, eax
    out dx, eax
    mov edx, 0x160
    mov esi, 0xE0000010
    mov ecx, 64
    rep outsd
    CHECKSUM 0x4014, 800, 64, 0
    SERIES 900                      ; address bit 20 masked: 1A0200h is the window, too
    mov al, 1
    out 0xF2, al
    mov edi, 0x1A0200
    mov ecx, 32
    rep insd
    mov al, 0
    out 0xF2, al
    CHECK 0x4017, 900, 32, 0xE0000200, 4

    mov ebp, 100                    ; loads behind it that do not depend on it must not be older than it
    mov ebx, 1000
.o: SERIES ebx
    mov edi, 0x130000
    mov ecx, 16
    rep insd
    mov eax, [0x130000 + 60]
    mov ecx, [0x130000]
    lea esi, [ebx+16]
    imul esi, esi, 0x9E3779B1
    SAME 0x4018, eax, esi
    lea esi, [ebx+1]
    imul esi, esi, 0x9E3779B1
    SAME 0x4019, ecx, esi
    add ebx, 16
    dec ebp
    jnz .o

    mov ebp, 100                    ; stores right in front of REP OUTS
    mov ebx, 5000
.s: mov edx, 0x168
    xor eax, eax
    out dx, eax
    mov edi, 0x131000
    mov ecx, 16
.t: lea eax, [ebx+1]
    imul eax, eax, 0x9E3779B1
    mov [edi], eax
    add edi, 4
    inc ebx
    dec ecx
    jnz .t
    mov edx, 0x160
    mov esi, 0x131000
    mov ecx, 16
    rep outsd
    sub ebx, 16
    CHECKSUM 0x401A, ebx, 16, 0
    dec ebp
    jnz .s

    mov ebp, 40                     ; changed code
.c: mov eax, ebp
    shl eax, 8
    or  eax, 0x90C300B0             ; MOV AL, n / RET / NOP
    imul eax, eax, {inv}
    dec eax
    SERIES eax
    mov edi, rt_40
    mov ecx, 1
    rep insd
    call rt_40
    movzx eax, al
    SAME 0x4015, eax, ebp
    mov eax, ebp
    shl eax, 8
    or  eax, 0x909000B0             ; MOV AL, n / NOP / NOP, the instruction behind REP INS
    imul eax, eax, {inv}
    dec eax
    SERIES eax
    mov edi, .n
    mov ecx, 1
    jmp .m
align 4
    nop
    nop
.m: rep insd
.n: mov al, 0
    nop
    nop
    movzx eax, al
    SAME 0x4016, eax, ebp
    dec ebp
    jnz .c

    mov ebx, [0x2C008]              ; clocks
    mov ecx, [0x2C00C]
    mov esi, [0x2C010]
    xor edx, edx
    mov eax, 0xCAFE0040
    EXIT_OK
fail_40:
    mov eax, 0xBAD00040
    EXIT_OK
align 4
rt_40: mov al, 0
    ret
    nop

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w40_rep_io_blocks", asm, max_cycles=600000, extra_args=["--card", "3", "--dma", "300"])
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0040, f"W40 failed (edx: step): {regs}"
    c = (regs["EBX"] / 1024, regs["ECX"] / 2048, regs["ESI"] / 1024)
    assert c[0] < 3 and c[1] < 3 and c[2] < 4, f"W40: clocks for each element: REP INSD {c[0]:.2f}, INSW {c[1]:.2f}, OUTSD {c[2]:.2f}"
    d = [int(x) for x in re.search(r"DMA n=(\d+) bad=(\d+) maxwait=(\d+)", out).groups()]
    assert d[0] > 40 and d[1] == 0 and d[2] < 1200, f"W40: DMA beside it: {d[0]} accesses, {d[1]} wrong, one waited {d[2]} clocks"
    print(f"  PASS  [W40] REP INS / OUTS by blocks: INSD {c[0]:.2f}, INSW {c[1]:.2f}, OUTSD {c[2]:.2f} clocks for each element, DMA waits {d[2]} at most")


def test_w41_rep_io_interrupts():
    """
    [W41] Interrupts at every distance from 1 to MAXD clocks during REP INS / OUTS, aligned (blocks) and not (one element at a time, after the system unit has sent
    the instruction back): in each interrupt ECX, EDI / ESI and the access counter of the port agree. MAXD is short: an instruction that has been sent back must
    do its element before the next interrupt, otherwise it makes no progress. An interrupt that waits for STI comes behind the first element.
    """
    asm = PM32_PROLOG + r"""
MAXD equ 100
start:
    ENTER_PM32
    SET_IDT 0x20, isr41
    mov dword [0x2C000], 0          ; interrupts
    mov dword [0x2C004], 3
    mov dword [0x2C010], 0          ; ... inside a string instruction
    mov edx, 0x170
    mov eax, 1
    out dx, eax
    mov al, 9
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    cld
    sti
%macro RUN 5                        ; instruction, register, address, elements, counter
    mov edx, %5
    in  eax, dx
    mov [0x2C014], eax
    mov dword [0x2C018], %4
    mov dword [0x2C01C], %3
    mov dword [0x2C020], %5
    mov edx, 0x160
    mov ecx, %4
    mov %2, %3
    mov dword [0x2C024], %%r
%%r: rep %1
    mov dword [0x2C024], 0
    test ecx, ecx
    jnz near fail_41
%endmacro
    RUN insw, edi, 0x100000, 3000, 0x164
    RUN insd, edi, 0x108002, 150, 0x164
    RUN insd, edi, 0x110000, 3000, 0x164
    RUN insw, edi, 0x120001, 150, 0x164
    RUN outsd, esi, 0x110000, 3000, 0x168
    RUN outsw, esi, 0x120001, 150, 0x168
    cli                             ; an interrupt is waiting, STI right in front: it comes behind the first element, not behind the block
    mov al, 1
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    mov ecx, 200
.w: dec ecx
    jnz .w
    mov dword [0x2C028], 0
    mov edx, 0x164
    in  eax, dx
    mov [0x2C014], eax
    mov dword [0x2C018], 1000
    mov dword [0x2C01C], 0x130000
    mov dword [0x2C020], 0x164
    mov dword [0x2C024], .st
    mov edx, 0x160
    mov ecx, 1000
    mov edi, 0x130000
    sti
.st: rep insd
    cli
    mov eax, [0x2C028]
    cmp eax, 999
    jne near fail_41
    mov ebx, 0                      ; the first 3000 words, the 150 doublewords behind them
    mov esi, 0x100000
.a: lea eax, [ebx+1]
    imul eax, eax, 0x9E3779B1
    cmp ax, [esi]
    jne near fail_41
    add esi, 2
    inc ebx
    cmp ebx, 3000
    jb  .a
    mov esi, 0x108002
.b: lea eax, [ebx+1]
    imul eax, eax, 0x9E3779B1
    cmp eax, [esi]
    jne near fail_41
    add esi, 4
    inc ebx
    cmp ebx, 3150
    jb  .b
    mov ecx, [0x2C000]
    mov ebx, [0x2C010]
    xor edx, edx
    mov eax, 0xCAFE0041
    EXIT_OK

isr41:
    pushad
    inc dword [0x2C000]
    mov eax, [esp+32]
    cmp eax, [0x2C024]
    jne .k
    inc dword [0x2C010]
    cmp dword [0x2C028], 0          ; ECX in the first one
    jne .f
    mov ebx, [esp+24]
    mov [0x2C028], ebx
.f: mov ebx, [0x2C018]
    sub ebx, [esp+24]               ; elements by ECX
    mov edx, [0x2C020]
    in  eax, dx
    sub eax, [0x2C014]
    cmp eax, ebx                    ; ... by the port
    jne fail_41
    mov esi, [esp+0]
    cmp edx, 0x164
    je  .i
    mov esi, [esp+4]
.i: sub esi, [0x2C01C]              ; ... by the address: 2 or 4 bytes each
    shr esi, 1
    cmp esi, ebx
    je  .k
    shr esi, 1
    cmp esi, ebx
    jne fail_41
.k: mov eax, [0x2C004]
    add eax, 7
    cmp eax, MAXD
    jbe .s
    sub eax, MAXD
.s: mov [0x2C004], eax
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    popad
    iretd
fail_41:
    mov edx, [0x2C024]
    mov eax, 0xBAD00041
    EXIT_OK

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w41_rep_io_interrupts", asm, max_cycles=1500000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0041 and regs["EBX"] > 500, f"W41 failed: {regs}"
    print(f"  PASS  [W41] REP INS / OUTS with {regs['ECX']} interrupts, {regs['EBX']} of them between two elements: ECX, address and accesses agree")


# ============================================================================
# [W40] PUSHFD shortly behind CLI, STI and POPFD: it waits for the head of the ROB (IQ_ALU2, alu2_head_q) and has to store their IF, not the older one.
# Loads that miss and divisions keep the head back; 0 to 6 instructions between the two; six times each (decoder, then micro-op cache).
# ============================================================================
def test_w40_pushf_behind_flag_writers():
    import random
    blocks, MASK = [], 0xAD5                                             # OF IF SF ZF AF PF CF
    for v in range(60):
        rng = random.Random(4000 + v); fl = rng.getrandbits(12) & MASK
        L, want, depth = [f"push dword 0x{fl | 2:x}", "popfd"], [], 0
        slow = [f"mov ecx, [0x{0x40000 + 0x1040 * v + 64 * k:x}]" for k in range(8)]
        fill = ["nop", "mov ebx, 5", "lea esi, [esi + 3]", "mov edi, [0x30000]", "movzx ebx, bl", "lea ecx, [ecx + ebx]", "bswap ebx"]
        for _ in range(rng.randint(2, 5)):
            if rng.random() < 0.6: L.append(slow.pop())
            k = rng.randrange(3)
            if k == 0: L.append("cli"); fl &= ~0x200
            elif k == 1: L.append("sti"); fl |= 0x200
            else: fl = rng.getrandbits(12) & MASK; L += [f"push dword 0x{fl | 2:x}", "popfd"]
            L += [rng.choice(fill) for _ in range(rng.choice([0, 0, 1, 2, 3, 6]))]
            for _ in range(rng.choice([1, 1, 2])): L.append("pushfd"); want.append(fl)
        checks = "".join(f"""
    pop eax
    and eax, 0x{MASK:x}
    cmp eax, 0x{w:x}
    jne fail""" for w in reversed(want))
        blocks.append(f"""
    mov dword [0x30000], 6
.v{v}:
    """ + "\n    ".join(L) + checks + f"""
    dec dword [0x30000]
    jnz .v{v}
    inc dword [0x30004]""")
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    mov dword [0x30004], 0
""" + "\n".join(blocks) + r"""
    cli
    xor edx, edx
    mov eax, 0xCAFE0040
    EXIT_OK
fail:
    cli
    mov edx, [0x30004]
    or  edx, 0x4000
    mov eax, 0xDEAD0040
    EXIT_OK
align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w40_pushf", asm, max_cycles=400000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0040, f"W40 failed (edx: 4000h + variant): {regs}\n{out}"
    print("  PASS  [W40] PUSHFD behind CLI, STI and POPFD stores the new IF")


# ============================================================================
# [W42] A device read of two doublewords (FLD m64, MOVQ, one that crosses a doubleword) is made once, also when ordinary loads get their addresses at the moment
# the first doubleword arrives: one of them went in between, its end ended the read, and the read began again (up to seven times).
# ============================================================================
def test_w42_wide_device_read_once():
    READS = {"fld": "fld qword [0xE1008200]\n    fstp st0", "movq": "movq mm0, [0xE1008200]\n    emms", "crossing": "mov eax, [0xE10081FE]", "single": "mov eax, [0xE1008200]"}
    n = 0
    for name, rd in READS.items():
        body = ""
        for step in range(8):                                            # the loads behind it get their addresses later and later
            body += "\n    " + rd.split("\n")[0] + "\n" + "".join("    imul ebx, ebx, 1\n" * (step % 4) + "    mov edx, [esi+ebx*4]\n" * (1 + step // 4) for _ in range(12)) + "\n".join(rd.split("\n")[1:]) + "\n    xor eax, eax\n    cpuid\n    mov ebx, 1\n    mov esi, 0x30000\n"
        asm = PM32_PROLOG + """
start:
    ENTER_PM32
    fninit
    mov esi, 0x30000
    mov ecx, 256
.w: mov [esi+ecx*4-4], ecx
    dec ecx
    jnz .w
    mov dword [0xE0000040], 0
    mov eax, [0xE0000040]
    xor eax, eax
    cpuid
    mov esi, 0x30000
    mov ebx, 1
""" + body + """
    mov edx, [0xE0000040]
    mov eax, 0xCAFE0042
    EXIT_OK
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
        for seed in (1, 3, 4):
            regs, _, out = run_asm("w42_" + name, asm, max_cycles=200000, extra_args=["--card", str(seed)])
            e = int(re.search(r"effects=(\d+)", out)[1]); n += 8
            assert regs["EAX"] == 0xCAFE0042 and e == 8 and regs["EDX"] == 8, f"W42 {name}, card {seed}: 8 reads, the register was read {e} times: {regs}"
    print(f"  PASS  [W42] {n} device reads of one and two doublewords, each made once")


def test_w43_rep_io_through_64k():
    """
    [W43] REP INS / REP OUTS with 16-bit addresses through offset FFFFh: the next element is at offset 0 again. The segments begin inside a page, so that the 64 KB
    end in the middle of one, where a block could go on (at a page boundary every block ends), and two of them are larger than 64 KB (with a limit of FFFFh the
    limit check alone keeps the block from it). INSW, INSD, OUTSW, OUTSD, up and down, aligned in the memory (blocks) and not (one element at a time). Checked: the
    memory at both ends and 64 bytes around, the sum of the port, the number of accesses, EDI / ESI and ECX with their upper halves.
    """
    val = lambda i: (i + 1) * 0x9E3779B1 & 0xFFFFFFFF
    base = {0x18: 0x130010, 0x20: 0x150010, 0x28: 0x170011}; lim = {0x18: 0xFFFF, 0x20: 0xFFFFF, 0x28: 0xFFFFF}; r = random.Random(43); pat = r.randbytes(256); first = 0; code, data, K, N = [], [], 5, 12
    cases = [(op, w, down, sel) for op, w in (("insw", 2), ("insd", 4), ("outsw", 2), ("outsd", 4)) for down in (0, 1) for sel in base]
    for k, (op, w, down, sel) in enumerate(cases):
        ins = op[0] == "i"; b = base[sel]; off = [((K - 1 - j) if down else (j - K)) * w & 0xFFFF for j in range(N)]; end = off[-1] + (-w if down else w) & 0xFFFF; x = "edi" if ins else "esi"; c = 0x4300 + 0x10 * k
        mem = {**{b + 0x10000 - 64 + i: 0x5A if ins else pat[i] for i in range(128)}, **{b - 64 + i: 0x5A if ins else pat[128 + i] for i in range(128)}}; total = 0
        for j, o in enumerate(off):
            if ins:
                for i in range(w): mem[b + o + i] = val(first + j) >> 8 * i & 255
            else: total = (total << 5 | total >> 27) & 0xFFFFFFFF ^ sum(mem[b + o + i] << 8 * i for i in range(w)) + w & 0xFFFFFFFF
        areas = (b + 0x10000 - 64, b - 64); s = "es" if ins else "ds"
        if ins: code += [f"    mov eax, 0x5A5A5A5A\n    mov edi, 0x{a:x}\n    mov ecx, 32\n    rep stosd" for a in areas] + [f"    mov edx, 0x164\n    mov eax, {first}"]
        else: code += [f"    mov esi, pattern + {128 * i}\n    mov edi, 0x{a:x}\n    mov ecx, 32\n    rep movsd" for i, a in enumerate(areas)] + ["    mov edx, 0x168\n    xor eax, eax"]
        code.append(f"""    out dx, eax
    mov ax, 0x{sel:x}
    mov {s}, ax
    mov edx, 0x160
    mov {x}, 0x{0x12340000 | off[0]:x}
    mov ecx, 0x{0x56780000 | N:x}
    {"std" if down else "cld"}
    a16 rep {op}
    cld
    mov ax, 0x10
    mov {s}, ax
    mov edx, 0x{c + 1:x}
    cmp {x}, 0x{0x12340000 | end:x}
    jne near fail_43
    inc edx
    cmp ecx, 0x56780000
    jne near fail_43""")
        if ins:
            data.append(f"image{k}: db " + ", ".join(str(mem[a + i]) for a in areas for i in range(128)))
            code += [f"    mov esi, image{k} + {128 * i}\n    mov edi, 0x{a:x}\n    mov ecx, 32\n    repe cmpsd\n    mov edx, 0x{c + 3 + i:x}\n    jne near fail_43" for i, a in enumerate(areas)]
            code.append(f"    mov edx, 0x164\n    in  eax, dx\n    cmp eax, {first + N}\n    mov edx, 0x{c + 5:x}\n    jne near fail_43"); first += N
        else: code += [f"    mov edx, 0x{p:x}\n    in  eax, dx\n    cmp eax, 0x{v:x}\n    mov edx, 0x{c + 3 + i:x}\n    jne near fail_43" for i, (p, v) in enumerate(((0x16C, total), (0x168, N)))]
    desc = "\n".join(f"    dq 0x{lim[q] & 0xFFFF | (b & 0xFFFFFF) << 16 | 0x92 << 40 | (lim[q] >> 16) << 48 | (b >> 24) << 56:016x}           ; 0x{q:x} base {b:x}h, limit {lim[q]:x}h" for q, b in base.items())
    asm = PM32_PROLOG + "start:\n    ENTER_PM32\n    cld\n" + "\n".join(code) + """
    xor edx, edx
    mov eax, 0xCAFE0043
    EXIT_OK
fail_43:
    mov eax, 0xBAD00043
    EXIT_OK
align 4
pattern: db """ + ", ".join(str(x) for x in pat) + "\n" + "\n".join(data) + """
align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
""" + desc + """
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w43_rep_io_through_64k", asm, max_cycles=200000)
    k = (regs["EDX"] - 0x4300) >> 4
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0043, f"W43 failed: {cases[k] if 0 <= k < len(cases) else '?'} (instruction, bytes, down, segment), step {regs['EDX'] & 15}: {regs}"
    print(f"  PASS  [W43] REP INS / OUTS with 16-bit addresses through 64 KB in the middle of a page: {len(cases)} cases")


def test_w44_rep_io_progress():
    """
    [W44] An interrupt must not keep REP INS / OUTS from going on. For an aligned instruction (a block) and one whose elements are not aligned (it is sent back by the
    system unit and does one element at a time) the shortest distance between interrupts is looked for at which each of them finds one element more than the one
    before. It is the same for both: once the instruction has begun, no interrupt comes before its element. If the way back could be interrupted (rio_1x_q in
    ooo_backend), the second one would need some 25 clocks more, and make no progress at all with interrupts at a shorter distance. (W41 does not see this: one long
    distance now and then is enough to go on.)
    """
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    SET_IDT 0x20, isr44
    cld
    sti
%macro SHORTEST 3                   ; routine, address, elements: EBP = first of three good distances in a row
    mov dword [0x2C000], %1.rep
    mov ebp, 10
    mov dword [0x2C018], 0
%%d: mov eax, ebp
    mov ebx, %3
    mov edi, %2
    mov esi, %2
    call %1
    cmp dword [0x2C010], 0
    jne %%bad
    cmp dword [0x2C014], 5
    jne %%bad
    inc dword [0x2C018]
    cmp dword [0x2C018], 3
    jne %%next
    sub ebp, 2
    jmp %%end
%%bad: mov dword [0x2C018], 0
%%next: inc ebp
    cmp ebp, 250
    jb  %%d
%%end:
%endmacro
    SHORTEST ins44, 0x100000, 256
    push ebp
    SHORTEST ins44, 0x100002, 24
    push ebp
    SHORTEST outs44, 0x100000, 256
    push ebp
    SHORTEST outs44, 0x100002, 24
    cli
    mov edx, ebp
    pop ecx
    pop ebx
    pop esi
    mov eax, 0xCAFE0044
    EXIT_OK
%macro ROUTINE 2                    ; EAX distance, EBX elements, EDI = ESI address: 5 interrupts at this distance; [2C010h] of them found no element more
%1: mov [0x2C004], eax
    mov dword [0x2C008], 5
    mov dword [0x2C00C], -1
    mov dword [0x2C010], 0
    mov dword [0x2C014], 0
    mov al, 100                     ; the first one comes when the string instruction is at work
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    mov edx, 0x160
    mov ecx, ebx
.rep: rep %2
    mov dword [0x2C008], 0
    mov eax, 150
.w: dec eax
    jnz .w
    ret
%endmacro
    ROUTINE ins44, insd
    ROUTINE outs44, outsd
isr44:
    push eax
    cmp dword [0x2C008], 0
    je  .e
    mov eax, [esp+4]
    cmp eax, [0x2C000]
    mov eax, 100
    jne .a
    inc dword [0x2C014]
    cmp ecx, [0x2C00C]
    jne .n
    inc dword [0x2C010]
.n: mov [0x2C00C], ecx
    dec dword [0x2C008]
    jz  .e
    mov eax, [0x2C004]
.a: out 0xF3, al
    mov al, 0x20
    out 0xF0, al
.e: pop eax
    iretd

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF           ; 0x08 32-bit flat code
    dq 0x00CF92000000FFFF           ; 0x10 32-bit flat data
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w44_rep_io_progress", asm, max_cycles=2500000)
    a, b, c, d = regs["ESI"], regs["EBX"], regs["ECX"], regs["EDX"]
    assert regs["EAX"] == 0xCAFE0044 and max(a, c) < 200, f"W44 failed: {regs}"
    assert b <= a + 8 and d <= c + 8, f"W44: shortest distance between interrupts at which every one finds a new element: REP INSD aligned {a}, not aligned {b}; REP OUTSD {c}, {d} clocks"
    print(f"  PASS  [W44] REP INS / OUTS go on with interrupts every {a} clocks (handler included), sent back or not: INSD {a} and {b}, OUTSD {c} and {d}")


# ============================================================================
# [W43] A load in several parts that has begun, and an older store whose address comes then and crosses a page: the load has to wait until the store has left. It kept
# the way into the L1D while it waited; the store waited for an older load whose address came last, and that load found the way blocked. Nothing moved until the next
# interrupt (up to int32; found by fuzz_isa.py --mode pf --cat fp_sq_fwd). No interrupts here, and the address of the store comes one clock later in each step.
# ============================================================================
def test_w43_parts_give_way():
    LOADS = {"mov": ("mov ecx, [esi+6]", "add ebx, ecx"), "fild": ("fild qword [esi+10]", "fistp qword [0x100800]\n    add ebx, [0x100804]"), "movq": ("movq mm0, [esi+13]", "movd ecx, mm0\n    emms\n    add ebx, ecx"),
             "page": ("mov ecx, [esi+0xBFE]", "add ebx, ecx")}
    body = ""
    for name, (ld, use) in LOADS.items():
        for step in range(16):
            body += f"""
    mov edi, 0x100FFD
    mov edx, 0x100400
{"    imul edx, edx, 1" + chr(10) + ("    imul edx, edx, 1" + chr(10)) * 9}{("    add edi, 0" + chr(10)) * step}    add ebx, [edx]
    mov [edi], ebp
    {ld}
    {use}
    rol ebx, 3
"""
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    mov edi, 0x30000
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x30000], 0x00031007
    mov edi, 0x31000
    mov eax, 7
    mov ecx, 1024
.pt:
    stosd
    add eax, 0x1000
    loop .pt
    mov dword [0x31000 + 0x100*4], 0x00060007
    mov dword [0x31000 + 0x101*4], 0x00080007
    mov eax, 0x30000
    mov cr3, eax
    mov eax, cr0
    or  eax, 0x80000000
    mov cr0, eax
    fninit
    mov edi, 0x100400
    mov ecx, 1024
.fill:
    imul eax, ecx, 0x01234567
    stosd
    loop .fill
    mov esi, 0x100400
    xor ebx, ebx
    mov ebp, 3
.again:
""" + body + r"""
    dec ebp
    jnz near .again
    mov eax, 0xCAFE0043
    EXIT_OK
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, _ = run_asm("w43_parts_give_way", asm)
    # the same without any overlap in time: every step is finished before the next instruction starts
    ser = asm.replace("    add ebx, [edx]\n", "    pusha\n    cpuid\n    popa\n    add ebx, [edx]\n    pusha\n    cpuid\n    popa\n").replace("    mov [edi], ebp\n", "    mov [edi], ebp\n    pusha\n    cpuid\n    popa\n")
    ref, _, _ = run_asm("w43_reference", ser, max_cycles=900000)
    assert regs["EAX"] == 0xCAFE0043 and regs["EBX"] == ref["EBX"], f"W43 failed: {regs} want {ref}"
    print(f"  PASS  [W43] {3 * 16 * len(LOADS)} loads in several parts beside a store that crosses a page and an older load whose address comes last")


# ============================================================================
# [W45] FBSTP and FNSAVE in front of younger x87 results: the system unit reads the registers through the operand register of FP pipe 0, whose bypasses compared
# with the operation that was selected there: a younger FLD or FDIV that delivered in that clock got into the memory image. The distance goes through all clocks.
# ============================================================================
def test_w45_fbstp_fnsave_before_younger_results():
    YOUNG = {"fld": ["fld qword [X]", "fadd st0, st0"], "fdiv": ["fld qword [X]", "fdiv qword [Y]", "fadd st0, st0"], "fsqrt": ["fld qword [X]", "fsqrt", "fadd st0, st0"]}
    ND, D, n = 48, 0x30000, 0
    c80 = lambda v: struct.pack("<QH", 1 << 63 | (struct.unpack("<Q", struct.pack("<d", v))[0] & (1 << 52) - 1) << 11, (struct.unpack("<Q", struct.pack("<d", v))[0] >> 52) - 1023 + 16383)
    for op, sz in (("fbstp", 16), ("fnsave", 128)):
        for y, L in YOUNG.items():
            o = []
            for d in range(ND):
                o += ["fninit"] + (["fld qword [X]", "fld qword [Y]"] if op == "fnsave" else []) + ["fld qword [V]", "xor eax, eax", "cpuid", "mov eax, 1"] + ["add eax, 1"] * d
                o += ["fbstp tword [edi]" if op == "fbstp" else "fnsave [edi]"] + L + ["fninit", f"add edi, {sz}"]
            asm = PM32_PROLOG + f"""
start:
    ENTER_PM32
    mov edi, 0x{D:x}
    """ + "\n    ".join(o) + """
    mov eax, 0xCAFE0045
    EXIT_OK
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
align 8
X: dq 7.0
Y: dq 3.0
V: dq 1234.0
"""
            regs, _, out = run_asm(f"w45_{op}_{y}", asm, max_cycles=400000, extra_args=["--dump-mem", f"{D:x}:{sz * ND}"])
            m = bytes.fromhex(re.search(r"MEM\s+\w+:\s*([0-9a-f ]*)", out)[1]); assert regs["EAX"] == 0xCAFE0045 and len(m) == sz * ND
            want = bytes([0x34, 0x12] + [0] * 8) if op == "fbstp" else c80(1234.0) + c80(3.0) + c80(7.0)
            at = 0 if op == "fbstp" else 28
            bad = [d for d in range(ND) if m[sz * d + at:sz * d + at + len(want)] != want]; n += ND
            assert not bad, f"W45: {op.upper()} in front of {y.upper()}: {len(bad)} of {ND} memory images are wrong, distances {bad[:6]}"
    print(f"  PASS  [W45] {n} x FBSTP / FNSAVE with younger x87 results on their way: right memory images")



# ============================================================================
# [W46] The system unit writes FP registers (MOVQ mm, mm from an x87 number, FRSTOR) while younger FP operations are in the pipes. The physical register that it takes for
# its result is the destination of one of them: their results must not come after it. A chain of multiplications in front of the instruction gives the younger operations
# a start of 0 to 70 clocks.
# ============================================================================
def test_w46_fp_registers_written_before_younger_results():
    body = []
    for n in range(24):
        pre = "\n".join(["    mov eax, 3"] + ["    imul eax, eax, 7"] * n); op = ["fdiv st0, st6", "fsqrt", "fsin"][n % 3]
        body.append(f"""
    fninit
""" + "    fldpi\n" * 8 + pre + f"""
    movq mm1, mm6
    {op}
    fadd st0, st5
    fmul st0, st5
    movq [0x30050], mm1
    movq [0x30058], mm6
    mov edx, {0x4600 + n}
    cmp dword [0x30054], 0xC90FDAA2
    jne fail
    cmp dword [0x30050], 0x2168C235
    jne fail
    cmp dword [0x3005C], 0xC90FDAA2
    jne fail
    fninit
    fldl2e
    fldpi
    fild dword [num]
    fldln2
    fsin
    fst qword [0x30070]
    fstp st0
    fldln2
    fnsave [0x30100]
    fldpi
    fldpi
{pre}
    frstor [0x30100]
    fsin
    fstp qword [0x30078]
    fistp dword [0x30080]
    mov edx, {0x4640 + n}
    mov eax, [0x30070]
    cmp eax, [0x30078]
    jne fail
    mov eax, [0x30074]
    cmp eax, [0x3007C]
    jne fail
    cmp dword [0x30080], 12345678
    jne fail
""")
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    mov dword [0x32000], 2                   ; the second time out of the micro-op cache
.again:
""" + "\n".join(body) + r"""
    dec dword [0x32000]
    jnz .again
    xor edx, edx
    mov eax, 0xCAFE0046
    EXIT_OK
fail:
    mov eax, 0xDEAD0046
    EXIT_OK
align 8
num:  dd 12345678
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    regs, _, out = run_asm("w46_fp_sys", asm, max_cycles=1500000)
    assert regs["EDX"] == 0 and regs["EAX"] == 0xCAFE0046, f"W46 failed: {regs}\n{out}"
    print("  PASS  [W46] MOVQ from an x87 number and FRSTOR with younger x87 results on their way: right registers")


# ============================================================================
# [W47] MOVQ mm, mm is done by the renaming: afterwards two registers stand in one physical register. Random programs against a model with all 80 bits of R0..R7 (Unicorn leaves
# bits 79..64 alone, so the class mmx_copy of fuzz_unicorn.py cannot compare them): trees and chains of copies, copies onto themselves, of a number that is not there yet, of x87 numbers
# (the system unit does those), after FXCH, FLD ST(i), FST ST(i), FBLD, FRSTOR, on both sides of branches that nobody can predict; more results than there are free registers behind a
# division; in half of the programs an interrupt handler that saves the registers, uses them and brings them back. Compared are FNSAVE images and stored registers.
# ============================================================================
def w47_program(seed):
    """-> program, bytes that one pass writes, [(offset, what is expected there: number of 64 or 80 bits, or the tags that are empty and TOP)], passes"""
    rng = random.Random(seed); M64 = (1 << 64) - 1; ONES = 0xFFFF << 64; irq = seed % 2 == 0; NP = 3
    num = [(rng.randrange(2) << 15 | rng.randrange(0x3F80, 0x4080)) << 64 | 1 << 63 | rng.getrandbits(63) for _ in range(16)]; quad = [rng.getrandbits(64) for _ in range(16)]; bcd = [rng.randrange(10 ** rng.randint(1, 18)) for _ in range(4)]
    ctx = [[rng.choice(num) if rng.random() < 0.4 else ONES | rng.getrandbits(64) for _ in range(8)] for _ in range(3)]
    class S: pass
    s = S(); s.r, s.top, s.v, s.b = ctx[0][:], 0, [True] * 8, rng.getrandbits(32) | 1; o, want, end = [], [], [0]; lab = [0]
    def copy(): c = S(); c.r, c.top, c.v, c.b = s.r[:], s.top, s.v[:], s.b; return c
    def back(c): s.r, s.top, s.v, s.b = c.r, c.top, c.v, c.b
    def slot(n): a = end[0]; end[0] += n; return a
    st = lambda i: (s.top + i) & 7
    def mm(d, x): s.r[d] = ONES | x & M64; touch()
    def touch(): s.top = 0; s.v = [True] * 8
    q = lambda i: s.r[i] & M64
    two = lambda a, b, f: f(a & 0xFFFFFFFF, b & 0xFFFFFFFF) & 0xFFFFFFFF | (f(a >> 32, b >> 32) & 0xFFFFFFFF) << 32
    ALU = {"paddd": lambda a, b: two(a, b, lambda x, y: x + y), "psubd": lambda a, b: two(a, b, lambda x, y: x - y), "pxor": lambda a, b: a ^ b, "por": lambda a, b: a | b, "pandn": lambda a, b: ~a & b & M64, "punpckldq": lambda a, b: a & 0xFFFFFFFF | (b & 0xFFFFFFFF) << 32}
    def cp(a, b): o.append(f"movq mm{a}, mm{b}" if rng.random() < 0.5 else f"db 0x0F, 0x7F, 0x{0xC0 | b << 3 | a:02X}"); mm(a, q(b))
    def step():
        o.extend(["mov eax, ebx", "shl eax, 13", "xor ebx, eax", "mov eax, ebx", "shr eax, 17", "xor ebx, eax", "mov eax, ebx", "shl eax, 5", "xor ebx, eax"])
        s.b ^= s.b << 13 & 0xFFFFFFFF; s.b ^= s.b >> 17; s.b ^= s.b << 5 & 0xFFFFFFFF
    def copies():
        k = rng.random(); a = rng.randrange(8)
        if k < 0.40: [cp(rng.randrange(8), rng.randrange(8)) for _ in range(rng.randint(1, 4))]
        elif k < 0.55:                                                                       # chain
            for b in rng.sample(range(8), rng.randint(2, 8)): cp(b, a); a = b
        elif k < 0.70: [cp(b, a) for b in rng.sample(range(8), rng.randint(2, 8))]           # one register everywhere
        elif k < 0.78: cp(a, a)
        elif k < 0.90: b, c = rng.sample(range(8), 2); cp(a, b); cp(b, c); cp(c, a)          # exchange
        else:                                                                                # copy, then the original gets a new value at once
            b = rng.randrange(8); cp(b, a); alu(a)
    def alu(d=None):
        d = rng.randrange(8) if d is None else d; n = rng.choice(list(ALU))
        if rng.random() < 0.2: i = rng.randrange(16); o.append(f"{n} mm{d}, [quad+{8 * i}]"); mm(d, ALU[n](q(d), quad[i]))
        elif rng.random() < 0.15: k = rng.randrange(1, 40); o.append(f"psrlq mm{d}, {k}"); mm(d, q(d) >> k)
        else: i = rng.randrange(8); o.append(f"{n} mm{d}, mm{i}"); mm(d, ALU[n](q(d), q(i)))
    def late():                                                                              # a number that comes late, and copies of it
        n, k = rng.randint(1, 12), 0x01000193; d = rng.randrange(8); o.append("mov ecx, ebx"); x = s.b
        for _ in range(n): o.append(f"imul ecx, ecx, {k}"); x = x * k & 0xFFFFFFFF
        o.append(f"movd mm{d}, ecx"); mm(d, x); a = d
        for b in rng.sample(range(8), rng.randint(1, 4)): cp(b, a); a = rng.choice([a, b])
        if rng.random() < 0.5: alu(a)
    def full():                                                                              # more results than free registers behind a division
        o.extend(["mov eax, ebx", "xor edx, edx", "mov ecx, 3", "div ecx", "xor edx, edx", "div ecx"])
        for _ in range(rng.randint(56, 72)): cp(rng.randrange(8), rng.randrange(8)) if rng.random() < 0.15 else alu()
    def load(): d, i = rng.randrange(8), rng.randrange(16); o.append(f"movq mm{d}, [quad+{8 * i}]"); mm(d, quad[i])
    def store(): i = rng.randrange(8); a = slot(8); o.append(f"movq [edi+{a}], mm{i}"); want.append((a, 64, q(i))); touch()
    def push(x, t): s.top = (s.top - 1) & 7; s.v[s.top] = True; s.r[s.top] = x; o.append(t)
    def pop(): s.v[s.top] = False; s.top = (s.top + 1) & 7
    def x87():
        if rng.random() < 0.7: o.append(rng.choice(["emms", "fninit"])); s.top = 0 if o[-1] == "fninit" else s.top; s.v = [False] * 8; s.top = 0
        for _ in range(rng.randint(1, 8)):
            k = rng.random(); r = [i for i in range(8) if s.v[st(i)]]; good = [i for i in r if s.r[st(i)] >> 64 != 0xFFFF]; room = not s.v[st(7)]
            if k < 0.40 and room: i = rng.randrange(16); push(num[i], f"fld tword [num+{16 * i}]")
            elif k < 0.46 and room: push(*rng.choice([(0x3FFF << 64 | 1 << 63, "fld1"), (0x4000C90FDAA22168C235, "fldpi"), (0, "fldz")]))
            elif k < 0.50 and room: i = rng.randrange(4); x = bcd[i]; n = x.bit_length(); push((16382 + n) << 64 | x << (64 - n) if x else 0, f"fbld [bcd+{16 * i}]")
            elif k < 0.56 and room and good: i = rng.choice(good); push(s.r[st(i)], f"fld st{i}")
            elif k < 0.76 and len(r) > 1 and 0 in r: i = rng.choice(r); a, b = st(0), st(i); s.r[a], s.r[b] = s.r[b], s.r[a]; o.append(f"fxch st{i}")
            elif k < 0.84 and 0 in good: i = rng.choice(r); s.r[st(i)] = s.r[st(0)]; o.append(f"fst st{i}")
            elif k < 0.90 and 0 in good: i = rng.choice(r); s.r[st(i)] = s.r[st(0)]; o.append(f"fstp st{i}"); pop()
            elif k < 0.95 and 0 in good and s.r[st(0)]: o.append(rng.choice(["fdiv dword [one]", "fmul dword [one]"]))      # the same number, later
            elif 0 in good: o.append("fchs"); s.r[st(0)] ^= 1 << 79
    def image(a): return (a, 80, [s.r[st(i)] for i in range(8)], s.top, s.v[:])
    def save():
        a = slot(112); o.append(f"fnsave [edi+{a}]"); want.append(image(a)); s.v = [False] * 8; k = rng.random(); keep = want[-1]; s.top = 0
        if k < 0.6: o.append(f"frstor [edi+{a}]"); s.top, s.v = keep[3], keep[4][:]
        elif k < 0.85: i = rng.randrange(3); o.append(f"frstor [ctx{i}]"); s.r, s.top, s.v = ctx[i][:], 0, [True] * 8
    def ops(n):
        for _ in range(n): rng.choices([copies, alu, load, store, late, x87, save, full, lambda: (step(), o.append("movd mm5, ebx"), mm(5, s.b))], weights=[40, 22, 6, 6, 7, 9, 2.5, 0.8, 4])[0]()
    def branch():
        step(); b = rng.randrange(32); x = s.b; l = f".l{lab[0]}"; lab[0] += 1
        if rng.random() < 0.6:
            o.append("mov ecx, ebx")
            for _ in range(rng.randint(1, 8)): o.append("imul ecx, ecx, 0x10003"); x = x * 0x10003 & 0xFFFFFFFF
            o.append(f"test ecx, 0x{1 << b:x}")
        else: o.append(f"test ebx, 0x{1 << b:x}")
        jz = rng.random() < 0.5; skip = bool(x >> b & 1) != jz; o.append(f"{'jz' if jz else 'jnz'} near {l}"); c, w = copy(), len(want); ops(rng.randint(1, 5))
        if skip: back(c); del want[w:]
        o.append(l + ":")
    b0 = s.b
    for _ in range(rng.randint(14, 24)): ops(rng.randint(1, 5)); branch() if rng.random() < 0.8 else None
    a = slot(112); o.append(f"fnsave [edi+{a}]"); want.append(image(a)); size = end[0] + 127 & ~127
    x80 = lambda x: f"dq 0x{x & M64:016x}\n    dw 0x{x >> 64:04x}"
    asm = PM32_PROLOG + f"""
start:
    ENTER_PM32
    SET_IDT 0x40, isr
    mov edi, 0x30000
    mov dword [passes], {NP}
    {'mov al, 90' if irq else 'mov al, 0'}
    out 0xF3, al
    {'mov al, 0x40' if irq else 'nop'}
    {'out 0xF0, al' if irq else 'nop'}
    {'sti' if irq else 'nop'}
.again:
    mov ebx, 0x{b0:x}
    frstor [ctx0]
    """ + "\n    ".join(o) + f"""
    add edi, {size}
    dec dword [passes]
    jnz near .again
    cli
    mov eax, 0xCAFE0047
    EXIT_OK
isr:                                         ; another program uses the registers
    push eax
    fnsave [other]
    fldpi
    fld1
    movq mm3, mm7
    movq mm2, mm3
    paddd mm1, mm2
    movq mm5, mm1
    emms
    fldpi
    fxch st0
    frstor [other]
    mov eax, [rnd]
    imul eax, eax, 1664525
    add eax, 1013904223
    mov [rnd], eax
    shr eax, 24
    or al, 0x10
    out 0xF3, al
    mov al, 0x40
    out 0xF0, al
    pop eax
    iretd
align 16
num:
""" + "\n".join(f"    {x80(x)}\n    dw 0, 0, 0" for x in num) + "\nbcd:\n" + "\n".join("    db " + ", ".join(f"0x{x // 10 ** (2 * i) % 100:02d}" for i in range(9)) + "\n    db 0, 0, 0, 0, 0, 0, 0" for x in bcd) + "\nquad:\n" + "\n".join(f"    dq 0x{x:x}" for x in quad) + "\n" + "\n".join(
        f"ctx{k}:\n    dd 0xFFFF037F, 0xFFFF0000, 0xFFFF0000, 0, 0, 0, 0\n    " + "\n    ".join(x80(x) for x in c) + "\nalign 16" for k, c in enumerate(ctx)) + """
one:    dd 1.0
passes: dd 0
rnd:    dd 12345
other:  times 112 db 0
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    return asm, size, want, NP


def w47_check(seed):
    """-> what is wrong, copies and images in the program"""
    asm, size, want, np = w47_program(seed)
    regs, _, out = run_asm(f"w47_{seed}", asm, max_cycles=3000000, extra_args=["--dump-mem", f"30000:{size * np}"])
    m = bytes.fromhex(re.search(r"MEM\s+\w+:\s*([0-9a-f ]*)", out)[1]); assert regs["EAX"] == 0xCAFE0047 and len(m) == size * np; bad = []
    for p in range(np):
        for w in want:
            a = p * size + w[0]
            if w[1] == 64:
                x = int.from_bytes(m[a:a + 8], "little")
                if x != w[2]: bad.append(f"pass {p} stored register at {w[0]}: {x:016x} instead of {w[2]:016x}")
                continue
            for i, y in enumerate(w[2]):
                x = int.from_bytes(m[a + 28 + 10 * i:a + 38 + 10 * i], "little")
                if x != y: bad.append(f"pass {p} image at {w[0]}, ST({i}): {x:020x} instead of {y:020x}")
            tw = int.from_bytes(m[a + 8:a + 10], "little"); top = m[a + 5] >> 3 & 7
            if top != w[3] or [tw >> 2 * i & 3 != 3 for i in range(8)] != w[4]: bad.append(f"pass {p} image at {w[0]}: TOP {top} tags {tw:04x} instead of {w[3]}, {w[4]}")
    return bad, asm.count("movq mm") + asm.count("db 0x0F, 0x7F"), len(want)


def test_w47_copies_of_mmx_registers():
    nc = ni = 0
    for seed in range(4700, 4724):
        bad, c, i = w47_check(seed); nc += c; ni += i
        assert not bad, f"W47: program {seed}: {len(bad)} wrong, first: " + "; ".join(bad[:3])
    assert nc > 2000 and ni > 150, f"W47: only {nc} copies, {ni} places to compare"
    print(f"  PASS  [W47] 24 random programs with {nc} copies of MMX registers, x87 numbers and FXCH, FNSAVE / FRSTOR, interrupts between: {3 * ni} images and stored registers are right")


# ============================================================================
# [W48] A load that ends behind the copy of an x87 number (MOVQ mm, mm that the system unit does). The copy takes a new physical register: the one that the first load behind it had
# got. Nothing new starts while the system unit works, and it starts only when the L1D is idle, but: the load behind the copy (A) waits for line X; an integer load in front of A,
# whose address comes d clocks later (B), misses on line Y meanwhile and has to wait, too. X arrives, the copy starts, in the same clock B is tried again and misses, and under this
# miss A may hit. Its number must not get into the register that the copy has just written (A will be done again).
# ============================================================================
def test_w48_load_behind_a_copy_of_the_system_unit():
    kinds = ["movq mm3, [edi]", "movd mm3, [edi]", "fld dword [edi]", "fld qword [edi]", "fild word [edi]", "fild dword [edi]", "fild qword [edi]"]; body = []
    for kind in kinds:
        x = kind[0] == 'f'; o = 48 if x else 38                                   # (R1 is ST2 behind a load of the x87)
        for d in range(1, 11):
            k = len(body)
            body.append(f"""    mov esi, 3
.l{k}:
    fninit
    fldpi
    fld1
    xor eax, eax
    cpuid
    mov ecx, 3
    lea edx, [edi+0x1000]
""" + "    imul ecx, ecx, 7\n" * 12 + f"""    movq mm1, mm7
""" + "    add edx, 1\n    sub edx, 1\n" * (d // 2) + "    lea edx, [edx]\n" * (d % 2) + f"""    mov edx, [edx]
{'    emms' if x else ''}
    {kind}
    fnsave [0x30100]
    mov eax, [0x30100+{o}]
    mov ecx, [0x30100+{o + 4}]
    movzx edx, word [0x30100+{o + 8}]
    mov [ebp], eax
    mov [ebp+4], ecx
    mov [ebp+8], edx
    add ebp, 12
    add edi, 0x2040
    dec esi
    jnz .l{k}
""")
    n = 3 * len(body)
    asm = PM32_PROLOG + """
start:
    ENTER_PM32
    mov edi, 0x100000
    mov ebp, 0x31000
""" + "\n".join(body) + """
    mov eax, 0xCAFE0048
    EXIT_OK
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    want = bytes.fromhex("35c26821a2da0fc9ffff0000")
    for lat in (12, 30):
        regs, _, out = run_asm("w48_copy_load", asm, max_cycles=1500000, extra_args=["--ddr-lat", str(lat), "--dump-mem", f"31000:{12 * n}"])
        m = bytes.fromhex(re.search(r"MEM\s+\w+:\s*([0-9a-f ]*)", out)[1]); assert regs["EAX"] == 0xCAFE0048 and len(m) == 12 * n, f"W48: {out}"
        bad = [(kinds[i // 30], i % 30 // 3 + 1, m[12 * i:12 * i + 12].hex()) for i in range(n) if m[12 * i:12 * i + 12] != want]
        assert not bad, f"W48: memory latency {lat}: {len(bad)} of {n} copies wrong, first: {bad[:4]}"
    print(f"  PASS  [W48] {2 * n} copies of an x87 number, each with a load behind it that hits under a miss while the system unit works: right registers")


# [W49] HLT with a DMA master beside it (the sound card): the system unit is 'busy' as long as the processor sleeps, and the DMA waited for it. Linux and Windows NT sleep whenever they
# have nothing to do: 2 s of sound took 56 s on the board (the DMA only got through in the timer interrupts). Defect of v6.4, found with Linux on 26 December 2026.
def test_w49_dma_while_halted():
    asm = PM32_PROLOG + r"""
start:
    ENTER_PM32
    mov eax, isr
    mov [0x20100], ax
    mov dword [0x20102], 0x8E000008
    shr eax, 16
    mov [0x20106], ax
    mov dword [0x30004], 0
    mov ebp, 400
.l:
    mov al, 255
    out 0xF3, al
    mov al, 0x20
    out 0xF0, al
    mov ecx, esp
    sti
    hlt
    cli
    cmp ecx, esp
    jne fail
    dec ebp
    jnz .l
    mov ebx, [0x30004]
    mov eax, 0xCAFE0049
    EXIT_OK
fail:
    mov eax, 0xBAD00049
    EXIT_OK
isr:
    inc dword [0x30004]
    iretd
align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
"""
    for mean, least in ((5, 6000), (12, 5000)):                                             # (the old circuit: 1,900)
        regs, _, out = run_asm(f"w49_dma_halt_{mean}", asm, max_cycles=900000, extra_args=["--dma", str(mean)])
        assert regs["EAX"] == 0xCAFE0049 and regs["EBX"] == 400, f"W49: {regs}"
        n, bad, w = [int(x) for x in re.search(r"DMA n=(\d+) bad=(\d+) maxwait=(\d+)", out).groups()]
        assert bad == 0 and w < 1200 and n > least, f"W49: DMA beside a sleeping processor: {n} accesses, {bad} wrong, one waited {w} clocks"
        print(f"  PASS  [W49] DMA beside HLT, one access in {mean} clocks: {n} accesses, all right")


# ============================================================================
# [W50] A fault while another exception is being delivered. Only "contributory" (#DE #TS #NP #SS #GP) behind contributory, and contributory or #PF behind #PF, make a #DF (SDM volume 3, 6.15); everything else is
# delivered one after the other. (To s34i every second fault became #DF.) a: #UD whose gate is not present: #NP; b: #GP whose gate lies in an absent page: #PF, then #GP; c: #GP and d: #PF whose gate is not
# present: #DF
# ============================================================================
def test_w50_fault_inside_a_fault():
    asm = PM32_PROLOG + r"""
%define IDT 0x20F90
%macro GATE 3
    mov eax, %2
    mov [IDT + (%1)*8], ax
    mov word [IDT + (%1)*8 + 2], 8
    mov word [IDT + (%1)*8 + 4], %3
    shr eax, 16
    mov [IDT + (%1)*8 + 6], ax
%endmacro
start:
    ENTER_PM32
    mov edi, IDT
    xor eax, eax
    mov ecx, 64
    rep stosd
    GATE 6, bad, 0x0E00
    GATE 8, h_df, 0x8E00
    GATE 11, h_np, 0x8E00
    GATE 13, h_gp, 0x8E00
    GATE 14, h_pf, 0x8E00
    lidt [idtr]
    mov edi, 0x40000
    mov dword [edi], 0x41003
    mov dword [edi+4], 0
    mov edi, 0x41000
    mov eax, 3
    mov ecx, 1024
.p: mov [edi], eax
    add edi, 4
    add eax, 0x1000
    dec ecx
    jnz .p
    mov eax, 0x40000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80010000
    mov cr0, eax
    jmp .q
.q: xor ebp, ebp
    ; a
    mov esi, .a1
.a0: ud2
.a1: cmp ebp, 0x0001
    jne fail
    ; b
    mov dword [0x41080], 0
    invlpg [0x20000]
    mov esi, .b1
    mov ax, 0x1238
.b0: mov gs, ax
.b1: cmp ebp, 0x0111
    jne fail
    ; c
    mov byte [IDT + 13*8 + 5], 0x0E
    mov esi, .c1
.c0: mov gs, ax
.c1: cmp ebp, 0x1111
    jne fail
    mov byte [IDT + 13*8 + 5], 0x8E
    ; d
    mov byte [IDT + 14*8 + 5], 0x0E
    mov esi, .d1
.d0: mov eax, [0x500000]
.d1: cmp ebp, 0x2111
    jne fail
    mov eax, 0xCAFE0050
    EXIT_OK
h_np:                                   ; error: gate 6, IDT, external
    add ebp, 0x0001
    cmp dword [esp], 0x33
    jne fail
    cmp dword [esp+4], pm32_start.a0
    jne fail
    jmp back
h_pf:                                   ; the gate of #GP cannot be read: a read of the system, not present
    add ebp, 0x0010
    cmp dword [esp], 0
    jne fail
    cmp dword [esp+4], pm32_start.b0
    jne fail
    mov eax, cr2
    cmp eax, 0x20FF8
    jne fail
    mov dword [0x41080], 0x20003
    invlpg [0x20000]
    mov ax, 0x1238
    add esp, 4
    iretd
h_gp:
    add ebp, 0x0100
    cmp dword [esp], 0x1238
    jne fail
    jmp back
h_df:
    add ebp, 0x1000
    cmp dword [esp], 0
    jne fail
back:
    add esp, 4
    mov [esp], esi
    iretd
bad:
fail:
    mov eax, 0xBAD00050
    EXIT_OK
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt
idtr:
    dw 64*4 - 1
    dd IDT
"""
    regs, _, _ = run_asm("w50_nested_faults", asm, max_cycles=300000)
    assert regs["EAX"] == 0xCAFE0050 and regs["EBP"] == 0x2111, f"W50: {regs}"
    print("  PASS  [W50] fault inside a fault: #UD -> #NP and #GP -> #PF one after the other, #GP -> #NP and #PF -> #NP as #DF")



# ============================================================================
# [W51] a: only the first of several STI holds interrupts back for one more instruction (SDM volume 2, STI); to vd15 each of them did, and STI, STI, CLI never took one. b: both halves of the time stamp counter
# that RDMSR 10h and RDTSC return belong to the same clock (to vd15 RDMSR read the upper half one clock later). c: the simulator's count of instructions: CMOVcc is one (it counted as two), a compare and its
# jump are two, a jump over one instruction and that instruction are two, or one when the jump is taken. d: a triple fault is reported as SHUTDOWN, not as the end of the program
# ============================================================================
def test_w51_sti_tsc_count():
    for seq, want in (("", None), ("nop", 2), ("sti", 2), ("sti\n nop", 2), ("sti\n sti\n nop", 2)):
        regs, _, _ = run_asm("w51_sti", PM32_PROLOG + f"""
start:
    ENTER_PM32
    mov eax, isr
    mov [0x20110], ax
    mov dword [0x20112], 0x8E000008
    shr eax, 16
    mov [0x20116], ax
    xor esi, esi
    xor edi, edi
    mov al, 1
    out 0xF3, al
    mov al, 0x22
    out 0xF0, al
    times 8 nop
    align 16
window:
    sti
    {seq}
    cli
    times 8 nop
    sub edi, window
    mov eax, 0xCAFE0051
    EXIT_OK
isr:
    inc esi
    mov edi, [esp]
    iretd
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
""")
        got = regs["EDI"] if regs["ESI"] else None
        assert regs["EAX"] == 0xCAFE0051 and regs["ESI"] == (want is not None) and got == want, f"W51: STI, {seq!r}, CLI: {regs['ESI']} interrupts, at +{got}, want +{want}"
    print("  PASS  [W51] several STI: the interrupt comes behind the second instruction")
    for op in ("rdmsr", "rdtsc"):
        regs, _, _ = run_asm("w51_tsc", PM32_PROLOG + f"""
start:
    ENTER_PM32
    mov ebp, 0xFFFFFFFF                 ; the counter begins 0 .. 159 clocks before its lower half overflows
.l: mov ecx, 0x10
    mov edx, 5
    mov eax, ebp
    wrmsr
    {op}
    sub eax, ebp
    sbb edx, 5
    jnz .bad
    cmp eax, 1000
    ja .bad
    dec ebp
    cmp ebp, 0xFFFFFFFF - 160
    jne .l
    mov eax, 0xCAFE0051
    EXIT_OK
.bad:
    mov ebx, eax
    mov eax, 0xBAD00051
    EXIT_OK
align 8
gdt:
    dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr:
    dw 23
    dd gdt
idtr:
    dw 256*8 - 1
    dd 0x20000
""")
        assert regs["EAX"] == 0xCAFE0051, f"W51: {op}: the halves do not belong together at counter 5:{regs['EBP']:08x} + {regs['EBX']:x} (upper half off by {regs['EDX']:x})"
    print("  PASS  [W51] RDMSR 10h, RDTSC: both halves of one clock, 160 places around the overflow")
    n = {}
    for name, c in (("mov", "mov eax, ebx"), ("cmov", "cmovz eax, ebx"), ("cmovm", "cmovnz eax, [0x3000]"), ("cmpjcc", "cmp eax, ebx\n jz fail"), ("over", "jz $+4\n mov eax, ebx"), ("skip", "jnz $+4\n mov eax, ebx"), ("cx", "cmpxchg ecx, ebx")):
        _, _, out = run_asm("w51_count", f"BITS 32\nORG 0x1000\n mov eax, 1\n mov ebx, 2\n mov edx, 3\nl:\n or ecx, 1\n%rep 64\n {c}\n%endrep\n dec edx\n jnz l\nfail:\n hlt\n", mode16=False, sys_mode=False)        # (flat 32 bits: in real mode a jump is never joined with what it jumps over)
        br = int(re.search(r"BRANCHES=(\d+)", out)[1]); n[name] = int(re.search(r"INSNS=(\d+)", out)[1]); uops = int(re.search(r"UOPS=(\d+)", out)[1]); assert name not in ("over", "skip") or (uops < 300 and br < 40), f"W51: {name}: two instructions are not joined any more ({uops} micro-operations, {br} branches): this counts nothing"
    want = dict(mov=1, cmov=1, cmovm=1, cmpjcc=2, over=2, skip=1, cx=1); got = {k: (v - n["mov"]) / 192 + 1 for k, v in n.items()}
    assert got == want, f"W51: instructions counted for each: {got}, want {want}"
    print("  PASS  [W51] instructions counted: CMOVcc 1, compare and jump 2, jump over one instruction 2, or 1 when it is taken")

    try: run_asm("w51_shutdown", PM32_PROLOG + "\nstart:\n ENTER_PM32\n lidt [none]\n ud2\n EXIT_OK\nnone: dw 0\n dd 0\nalign 8\ngdt: dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF\ngdtr: dw 23\n dd gdt\nidtr: dw 2047\n dd 0x20000\n")
    except AssertionError as e: assert "STATUS=SHUTDOWN" in str(e) and "rc=3" in str(e), f"W51: triple fault: {str(e)[:300]}"
    else: raise AssertionError("W51: a triple fault looks like the end of the program")
    # real mode: a vector beyond the limit of the IDT is #GP; when that is beyond it, too, the processor stops
    rm = "BITS 16\nORG 0x1000\n mov ax, 0x1234\n mov word [13*4], gp\n mov word [13*4+2], 0\n lidt [d]\n%s\n mov ax, 0xBAD0\n out 0xF4, al\ngp:\n mov bp, sp\n mov bx, [bp]\n mov ax, 0x600D\n out 0xF4, al\nd: dw %s\n dd 0\n"
    for ins in ("int 0x30", "int3", "ud2"):
        try: run_asm("w51_ivt0", rm % (ins, "0"))
        except AssertionError as e: assert "STATUS=SHUTDOWN" in str(e) and "rc=3" in str(e), f"W51: real mode without vectors, {ins}: {str(e)[:300]}"
        else: raise AssertionError(f"W51: real mode without vectors, {ins}: the stop looks like the end of the program")
    regs, _, _ = run_asm("w51_ivt", rm % ("int 0x30", "0x3F")); assert regs["EAX"] & 0xFFFF == 0x600D and regs["EBX"] & 0xFFFF == 0x1014, f"W51: real mode, INT 30h with 16 vectors: {regs}"
    regs, _, _ = run_asm("w51_hlt", rm % ("mov al, 40\n out 0xF3, al\n mov al, 0x30\n sti\n out 0xF0, al\n hlt", "0x3F")); assert regs["EAX"] & 0xFFFF == 0x600D and regs["EBX"] & 0xFFFF == 0x101E, f"W51: HLT ended by an interrupt that has no vector: the handler must return behind HLT (101e): {regs}"
    print("  PASS  [W51] a triple fault is told apart from HLT")


# ============================================================================
# [W52] A page walk for the oldest instruction, while younger accesses have gone ahead (frame buffer mapped with 4 MB pages, display card of the simulator: --card)
# a: An early read R of the frame buffer has its first part, the line with the second one is on its way. Now the address of an older store S that crosses a page gets known, and X, older than S, needs a page walk (its
#    address comes out of two divisions): the walk waits until the frame buffer is quiet. R must go on; when it waited for S to leave: deadlock. S gets its address d clocks after a fixed moment, d = 0..27: that covers
#    the time the line needs. The first pass brings the code into the caches; S stays inside a page there (across a page it has R repeated, and from then on R waits for S).
# b: H reads a register of the card (slow) and writes across a page. Such a write is not parked: it takes the page walk at the ROB head, and all begins again at H. The loads behind it, of the same D-TLB set, go ahead, are
#    filled from the second-level TLB and must not push the page of H out before H has used it: else walk, flush, walk, ... without end.
# ============================================================================
def test_w52_page_walk_and_younger_accesses():
    prolog = PM32_PROLOG + """
start:
    ENTER_PM32
    mov edi, 0x60000                ; page directory: 4 MB as they are, 4 MB more (each page of them is 100000h), the frame buffer, the registers of the card
    xor eax, eax
    mov ecx, 1024
    rep stosd
    mov dword [0x60000], 0x61007
    mov dword [0x60004], 0x62007
    mov dword [0x60000+0x380*4], 0xE0000087
    mov dword [0x60000+0x384*4], 0xE1000087
    mov edi, 0x61000
    mov eax, 7
    mov ecx, 1024
.p0: stosd
    add eax, 4096
    loop .p0
    mov eax, 0x100007
    mov ecx, 1024
    rep stosd
    mov eax, cr4
    or eax, 0x10
    mov cr4, eax
    mov eax, 0x60000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80010000
    mov cr0, eax
    jmp .pg
.pg:
    xor ebx, ebx
    xor ebp, ebp
"""
    end = "\n    EXIT_OK\nalign 8\ngdt: dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF\ngdtr: dw 23\n dd gdt\nidtr: dw 2047\n dd 0x20000\n"

    N = 28; a = prolog + f"""
    mov edi, 0xE0000000
    xor eax, eax
    mov ecx, {32 * N + 16}
.f: mov [edi], eax
    add edi, 4
    add eax, 4
    dec ecx
    jnz .f
    mov dword [0x100000], 0
    mov ebx, 0x400000 - {0x87654321 // 7 // 7}
    mov edi, 0xE0000000
    mov dword [0x30000], -0x100
.pass:
"""
    for d in range(N):
        a += f"""    mov [0x30FFE], ecx              ; (the translation of S)
    mov eax, [edi+0x18]             ; (the first part of R is in the buffer)
    mov ecx, 40
.w{d}: dec ecx
    jnz .w{d}
    mov esi, [0x30000]
    mov eax, 0x87654321
    xor edx, edx
    mov ecx, 7
    div ecx
    xor edx, edx
    div ecx
    add eax, [ebx+eax]              ; X: a new page each time
    times {d} add esi, 0
    mov [esi+0x30FFE], ecx          ; S
    add ebp, [edi+0x1E]             ; R
    add ebx, 4096
    add edi, 64
"""
    a += "    add dword [0x30000], 0x100\n    jz near .pass\n" + end
    want = sum((64 * n + 0x1C >> 16) | ((64 * n + 0x20) & 0xFFFF) << 16 for n in range(2 * N)) & 0xFFFFFFFF
    for seed in range(1, 5):
        regs, _, _ = run_asm("w52_lfb", a, max_cycles=600000, extra_args=["--card", str(seed)]); assert regs["EBP"] == want, f"W52: frame buffer reads ahead of a page walk (card {seed}): sum {regs['EBP']:08x}, want {want:08x}"
    print("  PASS  [W52] a frame buffer read under way does not wait for a store that waits for a page walk")

    P = [0x109000 + n * 0x1000 for n in range(8)]
    for seed, younger, pad in ((1, 2, 0), (2, 3, 0), (3, 3, 3), (4, 4, 0)):
        a = prolog + "    mov eax, [0xE1009AE8]\n" + "".join(f"    mov dword [0x{x + 0x40000 * k:x}], 0\n" for x in P + [0x111000] for k in range(younger + 1))
        for x in P:
            a += f"    mov esi, 0xE1009AE8\n    mov edi, 0x{x + 0xFFE:x}\n    movsd                           ; H\n" + "    nop\n" * pad + "".join(f"    add ebp, [0x{x + 0x40000 * (k + 1):x}]\n" for k in range(younger)) + f"    add ebx, [0x{x + 0xFFE:x}]\n"
        regs, _, _ = run_asm("w52_dtlb", a + end, max_cycles=600000, extra_args=["--card", str(seed)]); assert regs["EBX"] == 0 and regs["EBP"] == 0, f"W52: {younger} loads of one D-TLB set behind a store across a page: {regs}"
    print("  PASS  [W52] the page of the oldest instruction stays in the D-TLB until it has been used")


def main():
    if not os.path.exists(TB):
        print(f"Building {TB}...", flush=True)
        r = subprocess.run(["make", "build"], cwd=ROOT)
        if r.returncode != 0:
            sys.exit(r.returncode)
    print("\n=== Standard x86 / Windows 98 SE Compatibility UT Suite (W1..W52) ===")
    test_w1_v86_monitor()
    test_w2_ldt_callgate_nullseg()
    test_w3_guard_page_stack()
    test_w4_bitmap_bound_into()
    test_w5_pm16_krnl386_thunk()
    test_w6_async_irq_ooo_fpu_stress()
    test_w7_cross_page_sq_fwd_and_viol()
    test_w8_win98_int20_smc_storm()
    test_w9_krnl386_0fff_ud()
    test_w10_uop_cache_coherence()
    test_w11_near_branch_cs_limit_gp()
    test_w12_hammock_movzx_13b_dfe()
    test_w13_cross_page_load_viol_and_false_fwd()
    test_w14_ring3_int_fault_and_retf16_esp_hi()
    test_w15_ftb_stale_no_phantom_pf()
    test_w16_cold_code_smc_and_sq_coherence()
    test_w17_atomic_frstor_arpl_v86_conf_and_4m_pse()
    test_w18_async_irq_pipe_freeze_and_pse_overlap()
    test_w19_deadlock_guards_and_ptw_sm_st_done()
    test_w20_batch5_v86_retf_cx8_enter_ins()
    test_w21_mmio_smc_ordering()
    test_w22_i686_fcomi_fcmov()
    test_w23_smc_shadow_paged_rep4_fwait()
    test_w24_hum_mlp_and_2k_stlb()
    test_w25_v63_bpu_spectlb_io_l1d_hum()
    test_w26_v64_zero_flush_sys_and_rep_pred()
    test_w27_desc_cache_rep_segments_spec_div()
    test_w28_dtlb_park_vs_flush()
    test_w29_fp_int_writeback_burst()
    test_w30_mmx_architecture()
    test_w31_double_shift_cl_behind_imul()
    test_w32_long_operands_and_bcd()
    test_w33_segment_renaming()
    test_w34_rep_movs_overlap_across_segments()
    test_w35_device_read_once()
    test_w36_code_store_vs_icache_refill()
    test_w37_hint_nops()
    test_w38_single_step()
    test_w39_rep_under_single_step()
    test_w40_rep_io_blocks()
    test_w41_rep_io_interrupts()
    test_w40_pushf_behind_flag_writers()
    test_w42_wide_device_read_once()
    test_w43_rep_io_through_64k()
    test_w44_rep_io_progress()
    test_w43_parts_give_way()
    test_w45_fbstp_fnsave_before_younger_results()
    test_w46_fp_registers_written_before_younger_results()
    test_w47_copies_of_mmx_registers()
    test_w48_load_behind_a_copy_of_the_system_unit()
    test_w49_dma_while_halted()
    test_w50_fault_inside_a_fault()
    test_w51_sti_tsc_count()
    test_w52_page_walk_and_younger_accesses()
    print("=== ALL 50/50 STANDARD X86 / WINDOWS 98 SE COMPATIBILITY TESTS PASSED ===")


if __name__ == "__main__":
    main()
