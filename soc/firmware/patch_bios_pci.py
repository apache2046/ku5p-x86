#!/usr/bin/env python3
"""
patch_bios_pci.py — Patch Bochs BIOS (boot0.rom) with full Real-Mode PCI BIOS
(INT 1Ah AH=0xB1: B101, B102, B103, B108-B10D via PCI Mech #1 ports 0xCF8/0xCFC)
while preserving the existing CR0.CD|NW reset stub at 0xFFF0->0xC830 and the
exact 8-bit ROM checksum at 0xFFFF.

Why:
  - S3 Trio64V+ Video BIOS (64V1506.ROM @ 0xC000:0003) calls INT 1Ah AX=B102h
    (Find PCI Device 5333:8811), B109h (Read Config Word 04h/12h), and B10Ch
    (Write Config Word 04h).
  - Windows 98 SE PCI.VXD calls INT 1Ah AX=B101h (PCI BIOS Install Check) and
    probes hardware ports 0xCF8/0xCFC directly.
  - INT 15h C201h (reset the mouse) and C205h (initialize) of this BIOS closed the
    mouse interface and reported success, but never sent the reset to the mouse:
    after Windows 98 (wheel on, 4 bytes a packet) a DOS mouse driver for 3 bytes read
    garbage. build_mouse_reset(); test: sim/test_mouse_soc.py.
"""
import os
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC_ROM = os.path.join(HERE, "boot0.rom")
DST_ROM = os.path.join(HERE, "boot0_pci.rom")
DST_HEX = os.path.join(HERE, "boot0_pci.hex")

BIOS32_OFF  = 0xD800
BIOS32_PHYS = 0xF0000 + BIOS32_OFF   # 0x000FD800 (16-byte aligned in 0xD800..0xDFFF zero window)
BIOS32_SIZE = 0x0800                 # 2048 bytes

MOUSE_OFF   = 0xCB00                 # reset of the mouse, behind the PCI BIOS (free up to 0xCBFF)
MOUSE_CALL  = 0x3CB1                 # INT 15h C201h and C205h: "call 0x493F" (close the mouse interface), both services end here
MOUSE_CLOSE = 0x493F                 # command byte: bit 5 = 1 (interface closed), bit 1 = 0 (IRQ12 off)


def build_mouse_reset():
    """
    INT 15h C201h / C205h: called at 0x3CB1 instead of 0x493F. Closes the interface as before and then really resets the mouse: D4h FFh, answer FAh AAh 00h.
    Behind it the mouse is in stream mode with reporting off, 100 reports a second, 4 counts a millimetre, 3 bytes a packet. What the services return is set
    by the caller and stays as it was: AH = 0, BL = AAh, BH = 00h, carry clear. The interface stays closed until C200h, as before.
    One second at most for everything (a real mouse tests itself for half a second), so that a PC without a mouse does not hang. A key that was on its way
    is thrown away: it would hold up the answer. Changes AX; the caller keeps nothing in registers.
    """
    asm = f"""
org 0x{MOUSE_OFF:04x}
bits 16
    call 0x{MOUSE_CLOSE:04x}
    push cx
    push dx
    xor cx, cx                      ; the time: 65536 changes of the refresh bit
    call .ready
    mov al, 0xD4                    ; the next byte is for the mouse
    out 0x64, al
    call .ready
    mov al, 0xFF
    out 0x60, al
    mov dl, 3                       ; bytes of the answer
.next:
    in al, 0x64
    test al, 1
    jz .wait
    mov ah, al
    in al, 0x60
    test ah, 0x20                   ; from the mouse?
    jz .wait
    dec dl
    jnz .next
.done:
    pop dx
    pop cx
    ret
.wait:
    call .tick
    jnz .next
    jmp .done
.ready:                             ; waits until the controller has taken the last byte
    in al, 0x64
    test al, 2
    jz .free
    call .tick
    jnz .ready
    pop ax                          ; the time is over: back to the BIOS
    jmp .done
.free:
    ret
.tick:                              ; counts the changes of the refresh bit (port 61h), 15 us each; ZF = 1: the time is over
    in al, 0x61
    and al, 0x10
    cmp al, dh
    mov dh, al
    je .same
    dec cx
    ret
.same:
    or al, 1
    ret
"""
    with tempfile.TemporaryDirectory() as td:
        asm_p, bin_p = os.path.join(td, "mouse.asm"), os.path.join(td, "mouse.bin")
        with open(asm_p, "w") as f:
            f.write(asm)
        r = subprocess.run(["nasm", "-f", "bin", asm_p, "-o", bin_p], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"nasm failed:\n{r.stderr}")
        code = open(bin_p, "rb").read()
    assert len(code) <= 0x100, f"mouse reset too big: {len(code)}"
    return code


def build_bios32_pnp():
    """
    Assemble 32-bit BIOS32 Service Directory ('_32_' -> '$PCI' PCI BIOS 2.10 Mech #1)
    and PnP BIOS 1.0A ('$PnP' static PNP0A03 PCI host bridge node) at physical 0xFD800.
    Required by Windows 98 SE PCI.VXD / CONFIGMG.VXD to enumerate the S3 Trio64V+ natively!
    """
    asm = f"""
org 0
bits 32
    ; ---- BIOS32 Service Directory Header @ 0xFD800 (16 bytes, checksum patched in Python) ----
    db '_32_'
    dd 0x{BIOS32_PHYS + 0x20:08x}   ; 32-bit physical entry point
    db 0                            ; revision 0
    db 1                            ; length = 1 paragraph (16 bytes)
    db 0                            ; checksum placeholder (byte 10)
    times 5 db 0

times 0x20-($-$$) db 0
bios32_entry:
    cmp eax, 0x49435024             ; "$PCI"
    jne .absent
    test bl, bl
    jnz .unsupported
    xor al, al
    mov ebx, 0x{BIOS32_PHYS:08x}    ; physical base of PCI BIOS service
    mov ecx, 0x{BIOS32_SIZE:08x}    ; length (2048 bytes)
    mov edx, pci_pm32_entry         ; offset from EBX
    retf
.absent:
    mov al, 0x80
    retf
.unsupported:
    mov al, 0x81
    retf

times 0x100-($-$$) db 0
pci_pm32_entry:
    ; 32-bit Protected-Mode PCI BIOS (Mechanism #1 via ports 0xCF8/0xCFC)
    pushfd
    cli
    push eax                        ; [ebp+28]
    push ecx                        ; [ebp+24]
    push edx                        ; [ebp+20]
    push ebx                        ; [ebp+16]
    push eax                        ; [ebp+12] unused ESP slot
    push ebp                        ; [ebp+8]
    push esi                        ; [ebp+4]
    push edi                        ; [ebp+0]
    mov ebp, esp
    mov dx, 0x0CF8
    in eax, dx
    push eax                        ; preserve caller's CF8
    mov al, [ebp+28]
    cmp byte [ebp+29], 0xB1
    jne .unsupported
    cmp al, 0x01
    je .present
    cmp al, 0x02
    je .find_id
    cmp al, 0x03
    je .find_class
    cmp al, 0x08
    jb .unsupported
    cmp al, 0x0D
    ja .unsupported
    cmp di, 255
    ja .bad_reg
    mov ah, al
    sub ah, 8
    cmp ah, 3
    jb .chk_align
    sub ah, 3
.chk_align:
    cmp ah, 1
    jne .chk_dword
    test di, 1
    jnz .bad_reg
.chk_dword:
    cmp ah, 2
    jne .do_cfg
    test di, 3
    jnz .bad_reg
.do_cfg:
    call .select
    cmp byte [ebp+28], 11
    jae .do_write
    cmp byte [ebp+28], 8
    jne .rd16
    in al, dx
    mov [ebp+24], al
    jmp .ok
.rd16:
    cmp byte [ebp+28], 9
    jne .rd32
    in ax, dx
    mov [ebp+24], ax
    jmp .ok
.rd32:
    in eax, dx
    mov [ebp+24], eax
    jmp .ok
.do_write:
    mov eax, [ebp+24]
    cmp byte [ebp+28], 11
    jne .wr16
    out dx, al
    jmp .ok
.wr16:
    cmp byte [ebp+28], 12
    jne .wr32
    out dx, ax
    jmp .ok
.wr32:
    out dx, eax
    jmp .ok

.present:
    mov byte [ebp+28], 1            ; AL = 0x01 (PCI Mech #1)
    mov word [ebp+16], 0x0210       ; BX = PCI BIOS v2.10
    mov byte [ebp+24], 0            ; CL = last PCI bus (0)
    mov dword [ebp+20], 0x20494350  ; EDX = "PCI "
    jmp .ok

.find_id:
    cmp word [ebp+20], 0xFFFF
    je .bad_vendor
.find_class:
    xor ebx, ebx
.scan:
    xor edi, edi
    call .select
    in eax, dx
    cmp ax, 0xFFFF
    je .next
    cmp byte [ebp+28], 3
    je .chk_class
    cmp ax, [ebp+20]                ; DX = vendor
    jne .next
    shr eax, 16
    cmp ax, [ebp+24]                ; CX = device
    jne .next
    jmp .match
.chk_class:
    mov di, 8
    call .select
    in eax, dx
    shr eax, 8
    mov ecx, [ebp+24]
    and ecx, 0x00FFFFFF
    cmp eax, ecx
    jne .next
.match:
    test si, si
    jz .found
    dec si
.next:
    inc bx
    cmp bx, 256
    jb .scan
    mov ah, 0x86                    ; DEVICE_NOT_FOUND
    jmp .err
.found:
    mov [ebp+16], bx
    jmp .ok
.bad_reg:
    mov ah, 0x87
    jmp .err
.bad_vendor:
    mov ah, 0x83
    jmp .err
.unsupported:
    mov ah, 0x81
.err:
    or byte [ebp+32], 1             ; set CF in saved EFLAGS
    jmp .exit
.ok:
    xor ah, ah
    and byte [ebp+32], 0xFE         ; clear CF in saved EFLAGS
.exit:
    mov [ebp+29], ah
    pop eax
    mov dx, 0x0CF8
    out dx, eax
    pop edi
    pop esi
    pop ebp
    pop eax                         ; skip ESP slot
    pop ebx
    pop edx
    pop ecx
    pop eax
    popfd
    retf

.select:
    movzx eax, bx
    shl eax, 8
    movzx ecx, di
    and cl, 0xFC
    or eax, ecx
    or eax, 0x80000000
    mov dx, 0x0CF8
    out dx, eax
    mov dx, di
    and dl, 3
    or dx, 0x0CFC
    ret

    ; ---- PnP BIOS 1.0A Header @ 0xFDC00 (33 bytes, 16-byte aligned, checksum patched in Python) ----
times 0x400-($-$$) db 0
bits 16
pnp_header:
    db '$PnP', 0x10, 0x21
    dw 0                            ; no async events
    db 0                            ; checksum placeholder (byte 8)
    dd 0                            ; event notification flag addr
    dw pnp_entry, 0x{BIOS32_PHYS >> 4:04x}  ; Real-mode entry CS:IP = 0xFD80:0x0440
    dw pnp_entry                    ; 16-bit PM entry offset
    dd 0x{BIOS32_PHYS:08x}          ; 16-bit PM code segment base
    dd 0                            ; OEM device ID
    dw 0x0040                       ; Real-mode data segment (BDA)
    dd 0x00000400                   ; 16-bit PM data segment base

times 0x440-($-$$) db 0
pnp_entry:
    push bp
    mov bp, sp
    pushf
    push bx
    push cx
    push si
    push di
    push es
    mov ax, [bp+6]                  ; function number (Far C calling convention)
    test ax, ax
    jz .count
    cmp ax, 1
    je .device
    cmp ax, 4
    je .message
    cmp ax, 0x40
    je .isa
    mov ax, 0x82                    ; FUNCTION_NOT_SUPPORTED
    jmp short .done
.count:
    les bx, [bp+8]
    mov byte [es:bx], 1             ; 1 static system node (PNP0A03)
    les bx, [bp+12]
    mov word [es:bx], pnp_node_end - pnp_pci_node
    jmp short .ok
.device:
    mov ax, [bp+16]                 ; control flags (1=current, 2=next boot)
    dec ax
    cmp ax, 1
    ja .param
    les bx, [bp+8]
    cmp byte [es:bx], 0
    jne .bad_handle
    les di, [bp+12]
    mov si, pnp_pci_node
    mov cx, pnp_node_end - pnp_pci_node
    cld
    cs rep movsb
    les bx, [bp+8]
    mov byte [es:bx], 0xFF          ; no more nodes
    jmp short .ok
.message:
    cmp word [bp+8], 0x42           ; OS active
    je .ok
    cmp word [bp+8], 0x43           ; OS inactive
    je .ok
    mov ax, 0x82
    jmp short .done
.isa:
    les bx, [bp+8]
    mov dword [es:bx], 1            ; rev 1, 0 ISA PnP cards
    mov word [es:bx+4], 0
.ok:
    xor ax, ax
    jmp short .done
.bad_handle:
    mov ax, 0x83
    jmp short .done
.param:
    mov ax, 0x84
.done:
    pop es
    pop di
    pop si
    pop cx
    pop bx
    popf
    pop bp
    retf

pnp_pci_node:
    dw pnp_node_end - pnp_pci_node
    db 0, 0x41, 0xD0, 0x0A, 0x03    ; handle 0, EISA PNP0A03 (PCI Host Bridge)
    db 6, 0, 0                      ; Base=Bridge, Sub=Host, IF=0
    dw 3                            ; cannot be disabled or reconfigured
    db 0x47, 1                      ; Small I/O resource, 16-bit decode
    dw 0x0CF8, 0x0CF8
    db 1, 8, 0x79, 0                ; align=1, len=8 (0xCF8..0xCFF), end allocated
    db 0x79, 0, 0x79, 0             ; empty possible & compatible lists
pnp_node_end:
"""
    with tempfile.TemporaryDirectory() as td:
        asm_p = os.path.join(td, "bios32_pnp.asm")
        bin_p = os.path.join(td, "bios32_pnp.bin")
        with open(asm_p, "w") as f:
            f.write(asm)
        r = subprocess.run(["nasm", "-f", "bin", asm_p, "-o", bin_p], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"nasm failed:\n{r.stderr}")
        blob = bytearray(open(bin_p, "rb").read())
    assert len(blob) <= BIOS32_SIZE, f"BIOS32+PnP blob too large: {len(blob)} > {BIOS32_SIZE}"
    # Patch exact 8-bit checksum for '_32_' header (16 bytes @ 0x000, csum @ byte 10)
    assert blob[0:4] == b"_32_"
    blob[10] = (-sum(blob[0:16])) & 0xFF
    assert (sum(blob[0:16]) & 0xFF) == 0
    # Patch exact 8-bit checksum for '$PnP' header (33 bytes @ 0x400, csum @ byte 8)
    assert blob[0x400:0x404] == b"$PnP"
    blob[0x408] = (-sum(blob[0x400:0x421])) & 0xFF
    assert (sum(blob[0x400:0x421]) & 0xFF) == 0
    return bytes(blob)


class Asm16:
    """Minimal deterministic 16-bit x86 emitter with local label resolution."""
    def __init__(self, org):
        self.org = org
        self.buf = bytearray()
        self.labels = {}
        self.fixups = []  # (offset, kind, label)

    def pc(self):
        return self.org + len(self.buf)

    def label(self, name):
        assert name not in self.labels, f"duplicate label {name}"
        self.labels[name] = self.pc()

    def db(self, *vals):
        for v in vals:
            self.buf.append(v & 0xFF)

    def dw(self, *vals):
        for v in vals:
            self.buf.extend(struct.pack("<H", v & 0xFFFF))

    def dd(self, *vals):
        for v in vals:
            self.buf.extend(struct.pack("<I", v & 0xFFFFFFFF))

    def jcc8(self, op, target):
        self.db(op)
        self.fixups.append((len(self.buf), "rel8", target))
        self.db(0)

    def je16(self, target):
        self.db(0x0F, 0x84)
        self.fixups.append((len(self.buf), "rel16", target))
        self.dw(0)

    def jmp8(self, target):
        self.jcc8(0xEB, target)

    def jmp16(self, target):
        self.db(0xE9)
        self.fixups.append((len(self.buf), "rel16", target))
        self.dw(0)

    def jmp16_abs_target(self, abs_off):
        self.db(0xE9)
        rel = (abs_off - (self.pc() + 2)) & 0xFFFF
        self.dw(rel)

    def call16(self, target):
        self.db(0xE8)
        self.fixups.append((len(self.buf), "rel16", target))
        self.dw(0)

    def finalize(self):
        for off, kind, target in self.fixups:
            tpc = self.labels[target]
            if kind == "rel8":
                rel = tpc - (self.org + off + 1)
                assert -128 <= rel <= 127, f"rel8 out of range for {target}: {rel}"
                self.buf[off] = rel & 0xFF
            elif kind == "rel16":
                rel = (tpc - (self.org + off + 2)) & 0xFFFF
                self.buf[off:off + 2] = struct.pack("<H", rel)
            else:
                raise ValueError(kind)
        return bytes(self.buf)


def build_pci_int1a(orig_int1a_target):
    """
    Build replacement INT 1Ah handler at 0xC800:
      - 0xC800..0xC82F: trampoline for AH == 0xB1 -> 0xC850, else original Bochs INT 1Ah!
      - 0xC830..0xC84F: UNTOUCHED existing CR0.CD|NW reset stub (jmp 0xF000:0xE05B)!
      - 0xC850..0xC9FF: full PCI BIOS B101/B102/B103/B108..B10D implementation!
    """
    # Part 1: 0xC800 trampoline (must fit <= 0x30 bytes, before 0xC830!)
    a0 = Asm16(0xC800)
    # cmp ah, 0xB1
    a0.db(0x80, 0xFC, 0xB1)
    # je 0xC850
    a0.db(0x0F, 0x84)
    a0.dw((0xC850 - (a0.pc() + 2)) & 0xFFFF)
    # Original Bochs INT 1Ah prologue that lived at 0xFE6E:
    # push ds; pusha; xor ax, ax; jmp orig_int1a_target (0xFE72)
    a0.db(0x1E, 0x60, 0x31, 0xC0)
    a0.jmp16_abs_target(orig_int1a_target)
    b0 = a0.finalize()
    assert len(b0) <= 0x30, f"trampoline too big: {len(b0)}"

    # Part 2: 0xC850 PCI BIOS services
    # Helper convention:
    #   build_cf8: takes BH=bus, BL=devfn, DI=reg (bits 7:0)
    #              outputs 0x80000000 | (BX<<8) | (DI & 0xFC) to port 0xCF8
    #              sets DX = 0xCFC + (DI & 3), clobbers EAX, DX.
    a = Asm16(0xC850)

    # Dispatch on AL (AH is already 0xB1):
    # B101: PCI BIOS Present
    a.db(0x3C, 0x01)           # cmp al, 0x01
    a.je16("b101")
    # B102: Find PCI Device (CX=dev, DX=ven, SI=idx)
    a.db(0x3C, 0x02)           # cmp al, 0x02
    a.je16("b102")
    # B103: Find PCI Class Code (ECX[23:0]=class, SI=idx)
    a.db(0x3C, 0x03)           # cmp al, 0x03
    a.je16("b103")
    # B108: Read Config Byte
    a.db(0x3C, 0x08)
    a.je16("b108")
    # B109: Read Config Word
    a.db(0x3C, 0x09)
    a.je16("b109")
    # B10A: Read Config Dword
    a.db(0x3C, 0x0A)
    a.je16("b10a")
    # B10B: Write Config Byte
    a.db(0x3C, 0x0B)
    a.je16("b10b")
    # B10C: Write Config Word
    a.db(0x3C, 0x0C)
    a.je16("b10c")
    # B10D: Write Config Dword
    a.db(0x3C, 0x0D)
    a.je16("b10d")

    # Unsupported function: AH=0x81, CF=1
    a.db(0xB4, 0x81)           # mov ah, 0x81
    a.jmp16("ret_err")

    # ---- B101: PCI BIOS Installation Check ----
    a.label("b101")
    a.db(0xB8, 0x01, 0x00)     # mov ax, 0x0001 (AH=0, AL=1 mech#1)
    a.db(0xBB, 0x10, 0x02)     # mov bx, 0x0210 (v2.10)
    a.db(0x31, 0xC9)           # xor cx, cx     (last bus = 0)
    a.db(0x66, 0xBA)           # mov edx, 'PCI ' (0x20494350)
    a.dd(0x20494350)
    a.jmp16("ret_ok")

    # ---- B102: Find PCI Device (DX=vendor, CX=device, SI=index) ----
    # Search Bus 0, Dev 0..31, Fn 0..7 (devfn 0..255)
    a.label("b102")
    a.db(0x66, 0x50)           # push eax
    a.db(0x66, 0x52)           # push edx
    a.db(0x56)                 # push si
    a.db(0x57)                 # push di
    # Target EAX_tgt = (CX << 16) | DX -> build in EDI (save high word!)
    # Better: save target in BP (use stack): [sp-2]=dx(ven), [sp-4]=cx(dev)
    # Wait: keep it super simple — compare AX==ven and EAX>>16==dev!
    # Push CX, DX on stack; use BX=0..0x00FF (BH=0, BL=devfn)
    a.db(0x51)                 # push cx (target dev)  [bp-2]
    a.db(0x52)                 # push dx (target ven)  [bp-4]
    a.db(0x55)                 # push bp
    a.db(0x89, 0xE5)           # mov bp, sp  -> [bp+2]=ven, [bp+4]=dev
    a.db(0x31, 0xDB)           # xor bx, bx  (bus=0, devfn=0)
    a.label("b102_loop")
    a.db(0x31, 0xFF)           # xor di, di  (reg 0: vendor/device)
    a.call16("cf8_read32")     # EAX = vendor(lo16) | device(hi16)
    a.db(0x3B, 0x46, 0x02)     # cmp ax, [bp+2] (vendor)
    a.jcc8(0x75, "b102_next")
    a.db(0x66, 0xC1, 0xE8, 0x10) # shr eax, 16
    a.db(0x3B, 0x46, 0x04)     # cmp ax, [bp+4] (device)
    a.jcc8(0x75, "b102_next")
    a.db(0x85, 0xF6)           # test si, si
    a.jcc8(0x74, "b102_found")
    a.db(0x4E)                 # dec si
    a.label("b102_next")
    a.db(0xFE, 0xC3)           # inc bl
    a.jcc8(0x75, "b102_loop")  # jnz b102_loop (256 devfns on bus 0)
    # Not found -> restore regs, AH=0x86, CF=1
    a.db(0x5D)                 # pop bp
    a.db(0x5A)                 # pop dx
    a.db(0x59)                 # pop cx
    a.db(0x5F)                 # pop di
    a.db(0x5E)                 # pop si
    a.db(0x66, 0x5A)           # pop edx
    a.db(0x66, 0x58)           # pop eax
    a.db(0xB4, 0x86)           # mov ah, 0x86 (DEVICE_NOT_FOUND)
    a.jmp16("ret_err")

    a.label("b102_found")
    # BX already has {bus=0, devfn}! Restore everything else, set AH=0, CF=0
    a.db(0x5D)                 # pop bp
    a.db(0x5A)                 # pop dx
    a.db(0x59)                 # pop cx
    a.db(0x5F)                 # pop di
    a.db(0x5E)                 # pop si
    a.db(0x66, 0x5A)           # pop edx
    a.db(0x66, 0x58)           # pop eax
    a.db(0xB4, 0x00)           # mov ah, 0x00
    a.jmp16("ret_ok")

    # ---- B103: Find PCI Class Code (ECX[23:0]=class, SI=index) ----
    a.label("b103")
    a.db(0x66, 0x50)           # push eax
    a.db(0x66, 0x52)           # push edx
    a.db(0x56)                 # push si
    a.db(0x57)                 # push di
    a.db(0x66, 0x51)           # push ecx
    a.db(0x66, 0x81, 0xE1)     # and ecx, 0x00FFFFFF
    a.dd(0x00FFFFFF)
    a.db(0x31, 0xDB)           # xor bx, bx
    a.label("b103_loop")
    a.db(0x31, 0xFF)           # xor di, di
    a.call16("cf8_read32")     # check vendor != 0xFFFF
    a.db(0x3D, 0xFF, 0xFF)     # cmp ax, 0xFFFF
    a.jcc8(0x74, "b103_next")
    a.db(0xBF, 0x08, 0x00)     # mov di, 0x0008 (Class/Rev)
    a.call16("cf8_read32")
    a.db(0x66, 0xC1, 0xE8, 0x08) # shr eax, 8
    a.db(0x66, 0x39, 0xC8)     # cmp eax, ecx
    a.jcc8(0x75, "b103_next")
    a.db(0x85, 0xF6)           # test si, si
    a.jcc8(0x74, "b103_found")
    a.db(0x4E)                 # dec si
    a.label("b103_next")
    a.db(0xFE, 0xC3)           # inc bl
    a.jcc8(0x75, "b103_loop")
    a.db(0x66, 0x59)           # pop ecx
    a.db(0x5F)                 # pop di
    a.db(0x5E)                 # pop si
    a.db(0x66, 0x5A)           # pop edx
    a.db(0x66, 0x58)           # pop eax
    a.db(0xB4, 0x86)           # mov ah, 0x86
    a.jmp16("ret_err")

    a.label("b103_found")
    a.db(0x66, 0x59)           # pop ecx
    a.db(0x5F)                 # pop di
    a.db(0x5E)                 # pop si
    a.db(0x66, 0x5A)           # pop edx
    a.db(0x66, 0x58)           # pop eax
    a.db(0xB4, 0x00)           # mov ah, 0x00
    a.jmp16("ret_ok")

    # ---- B108: Read Config Byte -> CL ----
    a.label("b108")
    a.db(0x66, 0x50)           # push eax
    a.db(0x52)                 # push dx
    a.call16("cf8_setup")      # sets DX = 0xCFC + (DI & 3)
    a.db(0xEC)                 # in al, dx
    a.db(0x88, 0xC1)           # mov cl, al
    a.db(0x5A)                 # pop dx
    a.db(0x66, 0x58)           # pop eax
    a.db(0xB4, 0x00)           # mov ah, 0
    a.jmp8("ret_ok")

    # ---- B109: Read Config Word -> CX ----
    a.label("b109")
    a.db(0x66, 0x50)
    a.db(0x52)
    a.call16("cf8_setup")
    a.db(0xED)                 # in ax, dx
    a.db(0x89, 0xC1)           # mov cx, ax
    a.db(0x5A)
    a.db(0x66, 0x58)
    a.db(0xB4, 0x00)
    a.jmp8("ret_ok")

    # ---- B10A: Read Config Dword -> ECX ----
    a.label("b10a")
    a.db(0x66, 0x50)
    a.db(0x52)
    a.call16("cf8_setup")
    a.db(0x66, 0xED)           # in eax, dx
    a.db(0x66, 0x89, 0xC1)     # mov ecx, eax
    a.db(0x5A)
    a.db(0x66, 0x58)
    a.db(0xB4, 0x00)
    a.jmp8("ret_ok")

    # ---- B10B: Write Config Byte <- CL ----
    a.label("b10b")
    a.db(0x66, 0x50)
    a.db(0x52)
    a.call16("cf8_setup")
    a.db(0x88, 0xC8)           # mov al, cl
    a.db(0xEE)                 # out dx, al
    a.db(0x5A)
    a.db(0x66, 0x58)
    a.db(0xB4, 0x00)
    a.jmp8("ret_ok")

    # ---- B10C: Write Config Word <- CX ----
    a.label("b10c")
    a.db(0x66, 0x50)
    a.db(0x52)
    a.call16("cf8_setup")
    a.db(0x89, 0xC8)           # mov ax, cx
    a.db(0xEF)                 # out dx, ax
    a.db(0x5A)
    a.db(0x66, 0x58)
    a.db(0xB4, 0x00)
    a.jmp8("ret_ok")

    # ---- B10D: Write Config Dword <- ECX ----
    a.label("b10d")
    a.db(0x66, 0x50)
    a.db(0x52)
    a.call16("cf8_setup")
    a.db(0x66, 0x89, 0xC8)     # mov eax, ecx
    a.db(0x66, 0xEF)           # out dx, eax
    a.db(0x5A)
    a.db(0x66, 0x58)
    a.db(0xB4, 0x00)
    a.jmp8("ret_ok")

    # ---- Return with CF=0 / CF=1 ----
    a.label("ret_ok")
    a.db(0x55)                 # push bp
    a.db(0x89, 0xE5)           # mov bp, sp
    a.db(0x83, 0x66, 0x06, 0xFE)  # and word [bp+6], ~1 (clear CF)
    a.db(0x5D)                 # pop bp
    a.db(0xCF)                 # iret

    a.label("ret_err")
    a.db(0x55)
    a.db(0x89, 0xE5)
    a.db(0x83, 0x4E, 0x06, 0x01)  # or word [bp+6], 1 (set CF)
    a.db(0x5D)
    a.db(0xCF)

    # ---- Subroutine: cf8_setup (in: BX={bus,devfn}, DI=reg; out: DX=0xCFC+(DI&3), clobbers EAX,DX) ----
    a.label("cf8_setup")
    a.db(0x66, 0x0F, 0xB7, 0xC3)  # movzx eax, bx
    a.db(0x66, 0xC1, 0xE0, 0x08)  # shl eax, 8
    a.db(0x66, 0x0D)              # or eax, 0x80000000
    a.dd(0x80000000)
    a.db(0x89, 0xFA)              # mov dx, di
    a.db(0x80, 0xE2, 0xFC)        # and dl, 0xFC
    a.db(0x08, 0xD0)              # or al, dl
    a.db(0xBA, 0xF8, 0x0C)        # mov dx, 0x0CF8
    a.db(0x66, 0xEF)              # out dx, eax
    a.db(0x89, 0xFA)              # mov dx, di
    a.db(0x83, 0xE2, 0x03)        # and dx, 3
    a.db(0x81, 0xC2, 0xFC, 0x0C)  # add dx, 0x0CFC
    a.db(0xC3)                    # ret

    # ---- Subroutine: cf8_read32 (in: BX, DI; out: EAX=dword, clobbers DX) ----
    a.label("cf8_read32")
    a.call16("cf8_setup")
    a.db(0x66, 0xED)              # in eax, dx
    a.db(0xC3)                    # ret

    b1 = a.finalize()
    assert 0xC850 + len(b1) <= MOUSE_OFF, f"PCI BIOS too big: {len(b1)}"
    return b0, b1


def main():
    rom = bytearray(open(SRC_ROM, "rb").read())
    assert len(rom) == 65536
    # Verify original checksum is 0x00 and 0xC850..0xCBFF is all zero
    orig_sum = sum(rom) & 0xFF
    print(f"Original boot0.rom checksum = 0x{orig_sum:02x}")
    # Verify existing 0xC800..0xC82F was the minimal B101 patch jumping at 0xC809 to 0xFE72
    assert rom[0xC809] == 0xE9
    orig_jmp_rel = struct.unpack_from("<H", rom, 0xC80A)[0]
    orig_target = (0xC80C + orig_jmp_rel) & 0xFFFF
    assert orig_target == 0xFE72, f"unexpected orig_target 0x{orig_target:04x}"
    print(f"Original INT 1Ah fallthrough target = 0x{orig_target:04x}")
    assert all(b == 0 for b in rom[0xC850:0xCC00]), "Expected free space at 0xC850..0xCBFF"
    assert all(b == 0 for b in rom[BIOS32_OFF:BIOS32_OFF + BIOS32_SIZE]), "Expected free space at 0xD800..0xDFFF"

    b0, b1 = build_pci_int1a(orig_target)
    b32 = build_bios32_pnp()
    print(f"Trampoline @ 0xC800: {len(b0)} bytes; PCI BIOS @ 0xC850: {len(b1)} bytes; BIOS32+PnP @ 0x{BIOS32_OFF:04x}: {len(b32)} bytes")

    # Clear 0xC800..0xC82F (keep 0xC830..0xC84F CR0 reset stub intact!)
    rom[0xC800:0xC830] = b"\x00" * 0x30
    rom[0xC800:0xC800 + len(b0)] = b0
    rom[0xC850:0xC850 + len(b1)] = b1
    rom[BIOS32_OFF:BIOS32_OFF + len(b32)] = b32

    # INT 15h C201h / C205h: a real reset of the mouse
    mouse = build_mouse_reset()
    assert rom[MOUSE_CALL] == 0xE8 and (MOUSE_CALL + 3 + struct.unpack_from("<H", rom, MOUSE_CALL + 1)[0]) & 0xFFFF == MOUSE_CLOSE, "INT 15h C201h/C205h: other code than expected"
    assert rom[MOUSE_CLOSE:MOUSE_CLOSE + 3] == b"\x55\x89\xE5", "0x493F: other code than expected"
    rom[MOUSE_CALL:MOUSE_CALL + 3] = b"\xE8" + struct.pack("<H", (MOUSE_OFF - (MOUSE_CALL + 3)) & 0xFFFF)
    rom[MOUSE_OFF:MOUSE_OFF + len(mouse)] = mouse
    print(f"Mouse reset @ 0x{MOUSE_OFF:04x}: {len(mouse)} bytes, called at 0x{MOUSE_CALL:04x}")

    # Fix 8-bit ROM checksum at 0xFFFF
    cur_sum = (sum(rom) - rom[0xFFFF]) & 0xFF
    rom[0xFFFF] = (-cur_sum) & 0xFF
    assert (sum(rom) & 0xFF) == 0

    open(DST_ROM, "wb").write(rom)
    # Write 32-bit little-endian hex words (16384 lines) for Verilog $readmemh
    with open(DST_HEX, "w") as f:
        for i in range(0, len(rom), 4):
            w = struct.unpack_from("<I", rom, i)[0]
            f.write(f"{w:08x}\n")
    # Also write 256-bit cache-line hex (little-endian: MSB=byte[31], LSB=byte[0])
    dst_256 = os.path.join(HERE, "boot0_pci_256.hex")
    with open(dst_256, "w") as f:
        for i in range(0, len(rom), 32):
            line = rom[i:i+32]
            f.write("".join(f"{b:02x}" for b in reversed(line)) + "\n")
    # Convert 64V1506.ROM -> 64V1506_256.hex as well
    vsrc = os.path.join(HERE, "64V1506.ROM")
    vdst_256 = os.path.join(HERE, "64V1506_256.hex")
    vrom = open(vsrc, "rb").read()
    assert len(vrom) == 32768
    with open(vdst_256, "w") as f:
        for i in range(0, len(vrom), 32):
            line = vrom[i:i+32]
            f.write("".join(f"{b:02x}" for b in reversed(line)) + "\n")
    print(f"Wrote {DST_ROM} ({len(rom)}B), {DST_HEX}, {dst_256} (2048 lines), {vdst_256} (1024 lines), checksum=0x00")


if __name__ == "__main__":
    main()
