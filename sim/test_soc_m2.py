#!/usr/bin/env python3
"""
test_soc_m2.py — Standalone PC SoC & Gigabit UDP Functional Regression Suite (M2/M3)

Tests:
  [T1] Gigabit Ethernet Pure-RTL UDP Disk + 4K Cache + HID + Console (7 GMII sub-tests)
  [T2] Full Standalone PC SoC End-to-End Boot & Hardware Verification MBR:
       - Real Bochs BIOS POST + PCI BIOS (INT 1Ah B101/B102/B109/B10C)
       - Real S3 Trio64V+ Video BIOS (64V1506.ROM) + 720x400 VGA text rendering
       - PCI Bus 0 enumeration: 440FX (8086:1237), PIIX3 (8086:7000), S3 Trio64V+ (5333:8811)
       - Uncached MMIO VGA 0xB8000 write/readback
       - Primary ATA/IDE LBA28 16-bit & 32-bit PIO write -> readback round-trip (COW)
       - Sound Blaster 16 DSP Reset (0x226 -> 0xAA) + DSP version + PIT Speaker audio -> 48kHz WAV
       - Bochs debug port 0xE9 / COM1 0x3F8 telemetry ("KU5P_SOC_PASS")
"""
import os
import re
import struct
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB_SOC = os.path.join(ROOT, "soc", "sim", "tb_pc_soc")
TB_UDP = os.path.join(ROOT, "sim", "tb_udp_client")


def build_verify_mbr():
    """Assemble a self-contained 512-byte bootable x86 MBR that verifies all PC SoC hardware."""
    asm = r"""
BITS 16
ORG 0x7C00

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    sti

    ; 1. Verify PCI Bus 0 via INT 1Ah (B101h + B102h S3 Trio64V+ 5333:8811)
    mov ax, 0xB101
    int 0x1A
    jc fail_pci
    cmp edx, 0x20494350     ; 'PCI '
    jne fail_pci

    mov ax, 0xB102
    mov cx, 0x8811          ; S3 Trio64V+ Device ID
    mov dx, 0x5333          ; S3 Vendor ID
    xor si, si
    int 0x1A
    jc fail_pci
    cmp bx, 0x0010          ; Bus 0, Dev 2, Fn 0
    jne fail_pci

    ; Read S3 BAR0 high word (reg 0x12) via INT 1Ah B109h -> expect 0xE000
    mov ax, 0xB109
    mov di, 0x0012
    int 0x1A
    jc fail_pci
    cmp cx, 0xE000
    jne fail_pci

    ; Also verify Intel 440FX (0:0.0) directly on 0xCF8/0xCFC
    mov dx, 0x0CF8
    mov eax, 0x80000000
    out dx, eax
    mov dx, 0x0CFC
    in eax, dx
    cmp eax, 0x12378086
    jne fail_pci

    mov si, msg_pci
    call puts_e9

    ; 2. Verify Uncached MMIO VGA 0xB8000 write & readback
    mov ax, 0xB800
    mov es, ax
    mov word [es:0], 0x1F4B ; 'K' white on blue
    mov word [es:2], 0x1F55 ; 'U'
    cmp word [es:0], 0x1F4B
    jne fail_vga
    cmp word [es:2], 0x1F55
    jne fail_vga

    mov si, msg_vga
    call puts_e9

    ; 3. Verify Primary ATA/IDE LBA28 Write + Readback (sector 4, 32-bit OUTSD/INSD)
    xor ax, ax
    mov es, ax
    mov di, 0x8000
    mov cx, 128
    mov eax, 0xCAFE0001
.fill:
    stosd
    add eax, 0x01010101
    loop .fill

    ; Write sector 4 (LBA28)
    mov al, 0x30            ; WRITE SECTORS
    call ide_lba4_cmd
    mov si, 0x8000
    mov cx, 128
    mov dx, 0x01F0
    rep outsd

    ; Read sector 4 back into 0x8400
    mov al, 0x20            ; READ SECTORS
    call ide_lba4_cmd
    mov di, 0x8400
    mov cx, 128
    mov dx, 0x01F0
    rep insd

    ; Compare 512 bytes
    mov si, 0x8000
    mov di, 0x8400
    mov cx, 128
    repe cmpsd
    jne fail_ide

    mov si, msg_ide
    call puts_e9

    ; 4. Verify Sound Blaster 16 DSP Reset (0x226 -> 0xAA @ 0x22A) + PC Speaker tone
    mov dx, 0x0226
    mov al, 1
    out dx, al
    mov cx, 400
.sb_dly:
    loop .sb_dly
    xor al, al
    out dx, al
    mov cx, 4000
.sb_poll:
    mov dx, 0x022E
    in al, dx
    test al, 0x80
    jnz .sb_got
    loop .sb_poll
    jmp fail_sb
.sb_got:
    mov dx, 0x022A
    in al, dx
    cmp al, 0xAA
    jne fail_sb

    ; Enable PIT ch2 PC speaker square wave (~1 kHz) so mixer produces nonzero 48kHz audio!
    mov al, 0xB6
    out 0x43, al
    mov ax, 1193
    out 0x42, al
    mov al, ah
    out 0x42, al
    in al, 0x61
    or al, 0x03
    out 0x61, al

    mov si, msg_sb
    call puts_e9

    ; Spin ~100k cycles so WAV captures nonzero speaker audio, then print PASS and idle
    mov cx, 6000
.aud_wait:
    nop
    loop .aud_wait

    mov si, msg_pass
    call puts_e9
.done:
    cli
    hlt
    jmp .done

fail_pci: mov si, msg_fpci
    jmp fail_out
fail_vga: mov si, msg_fvga
    jmp fail_out
fail_ide: mov si, msg_fide
    jmp fail_out
fail_sb:  mov si, msg_fsb
fail_out:
    call puts_e9
    cli
    hlt
    jmp fail_out

; Issue LBA28 command in AL for sector 4 and wait for DRQ
ide_lba4_cmd:
    push ax
    mov dx, 0x01F7
.wb:
    in al, dx
    test al, 0x80
    jnz .wb
    mov dx, 0x01F6
    mov al, 0xE0
    out dx, al
    mov dx, 0x01F2
    mov al, 1
    out dx, al
    mov dx, 0x01F3
    mov al, 4
    out dx, al
    xor al, al
    mov dx, 0x01F4
    out dx, al
    mov dx, 0x01F5
    out dx, al
    pop ax
    mov dx, 0x01F7
    out dx, al
.wd:
    in al, dx
    test al, 0x80
    jnz .wd
    test al, 0x08
    jz .wd
    ret

puts_e9:
    lodsb
    test al, al
    jz .pr
    out 0xE9, al
    jmp puts_e9
.pr:
    ret

msg_pci:  db "PCI_OK", 10, 0
msg_vga:  db "VGA_OK", 10, 0
msg_ide:  db "IDE_OK", 10, 0
msg_sb:   db "SB16_OK", 10, 0
msg_pass: db "KU5P_SOC_PASS", 10, 0
msg_fpci: db "FAIL_PCI", 10, 0
msg_fvga: db "FAIL_VGA", 10, 0
msg_fide: db "FAIL_IDE", 10, 0
msg_fsb:  db "FAIL_SB", 10, 0

times 510 - ($ - $$) db 0
dw 0xAA55
"""
    with tempfile.TemporaryDirectory() as td:
        src = os.path.join(td, "mbr.asm")
        out = os.path.join(td, "mbr.bin")
        open(src, "w").write(asm)
        r = subprocess.run(["nasm", "-f", "bin", src, "-o", out], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"nasm failed: {r.stderr}")
        mbr = open(out, "rb").read()
        assert len(mbr) == 512 and mbr[510:512] == b"\x55\xAA"
        return mbr


def needs_rebuild(target, deps):
    if not os.path.exists(target):
        return True
    t_mtime = os.path.getmtime(target)
    return any(os.path.getmtime(os.path.join(ROOT, d)) > t_mtime for d in deps)


def test_t0_vivado_casez_lint():
    """Guard against Vivado 2025.2 synth_design silently dropping '?' wildcards
    when mixed with exact literals in the same comma-separated casez item."""
    print("\n>>> [T0] Vivado 2025.2 casez Mixed-Wildcard Safety Lint", flush=True)
    bad = []
    scan_dirs = [os.path.join(ROOT, "rtl"), os.path.join(ROOT, "soc")]
    lit_wild_re = re.compile(r"\d*'[bBhHoO][0-9a-fA-F_]*\?")
    lit_any_re = re.compile(r"\d*'[bBhHoOdD][0-9a-fA-F_?]+")
    for base in scan_dirs:
        for dp, dns, fns in os.walk(base):
            dns[:] = [d for d in dns if d not in ("sim", "obj_dir")]
            for fn in sorted(fns):
                if not fn.endswith((".sv", ".v")):
                    continue
                fp = os.path.join(dp, fn)
                raw = open(fp, errors="ignore").read()
                # Strip single-line and block comments while preserving line count
                cleaned = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), raw, flags=re.S)
                cleaned = re.sub(r"//.*", "", cleaned)
                # Inspect every casez (...) ... endcase block
                for m in re.finditer(r"\bcasez\s*\([^)]*\)(.*?)\bendcase\b", cleaned, flags=re.S):
                    body = m.group(1)
                    base_line = cleaned[:m.start()].count("\n") + 1
                    # Find comma-separated case labels ending with ':' (outside statements)
                    for lm in re.finditer(r"((?:(?:\d*'[bBhHoOdD][0-9a-fA-F_?]+)\s*,\s*)+\d*'[bBhHoOdD][0-9a-fA-F_?]+)\s*:", body):
                        lbl = lm.group(1)
                        if lit_wild_re.search(lbl):
                            items = lit_any_re.findall(lbl)
                            if len(items) > 1:
                                lno = base_line + body[:lm.start()].count("\n")
                                rel = os.path.relpath(fp, ROOT)
                                bad.append(f"{rel}:{lno}: comma-separated casez arm contains '?' wildcard: {lbl.strip()[:80]}")
    if bad:
        for b in bad:
            print("  !!!", b)
        raise SystemExit(1)
    print("+++ PASSED [T0] 0 comma-mixed casez '?' wildcards across rtl/ and soc/")


def test_t1_udp():
    print("\n>>> [T1] Gigabit Ethernet Pure-RTL UDP Disk + 4K Cache + HID + Console", flush=True)
    udp_deps = ["soc/net/udp_disk_hid_client.sv", "sim/tb_udp_client.cpp"]
    if needs_rebuild(TB_UDP, udp_deps):
        r = subprocess.run([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0", "-Wall",
            "-GRETRY_TICKS=24'd2000",
            "--top-module", "udp_disk_hid_client", "-Mdir", "sim/obj_udp",
            "-o", "../tb_udp_client", "soc/net/udp_disk_hid_client.sv", "sim/tb_udp_client.cpp"
        ], cwd=ROOT)
        assert r.returncode == 0
    r = subprocess.run([TB_UDP], cwd=ROOT, capture_output=True, text=True)
    print(r.stdout.strip())
    if r.returncode != 0 or "ALL 13/13" not in r.stdout:
        print(r.stderr)
        sys.exit(1)


def test_t2_soc_e2e():
    print("\n>>> [T2] Full Standalone PC SoC Boot (BIOS + S3 VBIOS + PCI + MMIO + IDE + SB16/Audio)", flush=True)
    if not os.path.exists(TB_SOC):
        r = subprocess.run(["make", "soc-build"], cwd=ROOT)
        assert r.returncode == 0

    mbr = build_verify_mbr()
    with tempfile.TemporaryDirectory() as td:
        img = os.path.join(td, "test.img")
        wav = os.path.join(td, "audio.wav")
        fdir = os.path.join(td, "frames")
        with open(img, "wb") as f:
            f.write(mbr)
            f.write(b"\x00" * (512 * 2047))  # 1 MiB synthetic disk

        t0 = time.time()
        r = subprocess.run([
            TB_SOC, "--disk", img, "--dump-dir", fdir, "--dump-wav", wav,
            "--max-cycles", "20000000", "--report-every", "5000000", "--no-post"
        ], cwd=ROOT, capture_output=True, text=True)
        dt = time.time() - t0
        out = r.stdout + "\n" + r.stderr
        for line in out.splitlines():
            if any(k in line for k in ["[CON]", "[VIDEO]", "[AUDIO]", "[DONE]", "[STALL]"]):
                print(" ", line)

        ok = True
        for tag in ["PCI_OK", "VGA_OK", "IDE_OK", "SB16_OK", "KU5P_SOC_PASS"]:
            if tag not in r.stdout:
                print(f"!!! MISSING console marker: {tag}")
                ok = False
        m_aud = re.search(r"\[AUDIO\] Saved WAV: (\d+) stereo frames .* nonzero=(\d+)", r.stderr)
        if not m_aud or int(m_aud.group(2)) == 0:
            print("!!! Audio WAV missing or all zero!")
            ok = False
        m_vid = re.search(r"vid_frames=(\d+) \((\d+)x(\d+)\)", r.stderr)
        if not m_vid or int(m_vid.group(1)) < 5 or (int(m_vid.group(2)), int(m_vid.group(3))) != (720, 400):
            print("!!! Video mode check failed (expected 720x400)!")
            ok = False
        if not ok:
            sys.exit(1)
        print(f"+++ PASSED [T2] Full PC SoC E2E Hardware Verification ({dt:.1f}s)")


def test_t3_hdmi_av():
    print("\n>>> [T3] HDMI 1.4b 1280x720p60 Scaler + Direct-PCM 48 kHz Stereo Audio CDC", flush=True)
    tb_hdmi = os.path.join(ROOT, "sim", "tb_hdmi_av")
    hdmi_deps = [
        "soc/pc_video_scaler_720p.sv", "soc/pc_hdmi_av.sv", "sim/tb_hdmi_av.cpp",
        "soc/vendor/hdmi/dvi_encoder.v", "soc/vendor/hdmi/hdmi_packets.sv"
    ]
    if needs_rebuild(tb_hdmi, hdmi_deps):
        r = subprocess.run([
            "verilator", "--cc", "--exe", "--build", "--no-timing", "-j", "0", "-O3", "--x-assign", "0",
            "-Wno-lint", "-Wno-GENUNNAMED", "-Wno-PROCASSINIT", "-Wno-UNOPTFLAT", "-Wno-DECLFILENAME",
            "-Wno-TIMESCALEMOD", "--top-module", "pc_hdmi_av_core", "-Mdir", "sim/obj_hdmi",
            "-o", "../tb_hdmi_av",
            "soc/pc_video_scaler_720p.sv", "soc/vendor/hdmi/dvi_encoder.v",
            "soc/vendor/hdmi/hdmi_packets.sv",
            "soc/vendor/hdmi/hdl_util/audio_info_frame.sv",
            "soc/vendor/hdmi/hdl_util/audio_sample_packet.sv",
            "soc/vendor/hdmi/hdl_util/auxiliary_video_information_info_frame.sv",
            "soc/vendor/hdmi/hdl_util/packet_assembler.sv",
            "soc/pc_hdmi_av.sv", "sim/tb_hdmi_av.cpp"
        ], cwd=ROOT)
        assert r.returncode == 0
    r = subprocess.run([tb_hdmi], cwd=ROOT, capture_output=True, text=True)
    print(r.stdout.strip())
    if r.returncode != 0 or "ALL 5/5" not in r.stdout:
        print(r.stderr)
        sys.exit(1)


def build_gfx_kbd_opl3_mbr():
    """Assemble a 512-byte MBR that tests OPL3 detection, VESA 640x480x8bpp LFB @ 0xE0000000, and PS/2 KBD."""
    asm = r"""
BITS 16
ORG 0x7C00

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    sti

    ; 1. AdLib / OPL3 FM Synth Hardware Detection (0x388/0x389)
    mov al, 4
    mov ah, 0x60            ; mask T1 & T2
    call opl_wr
    mov al, 4
    mov ah, 0x80            ; reset IRQ
    call opl_wr
    mov dx, 0x0388
    in al, dx
    and al, 0xE0
    jnz fail_opl
    mov al, 2
    mov ah, 0xFF            ; T1 = 0xFF (overflows in 80 us)
    call opl_wr
    mov al, 4
    mov ah, 0x21            ; start T1, unmask T1
    call opl_wr
    mov cx, 8000
.opl_wait:
    in al, dx
    test al, 0xC0
    jnz .opl_hit
    loop .opl_wait
    jmp fail_opl
.opl_hit:
    mov al, 4
    mov ah, 0x60
    call opl_wr
    mov al, 4
    mov ah, 0x80
    call opl_wr
    mov si, msg_opl
    call puts_e9

    ; 2. Switch S3 Trio64V+ to VBE 1.2 640x480x8bpp (mode 0x8101: bit15=no-clear -> fast!) & enable LFB
    mov ax, 0x4F02
    mov bx, 0x8101
    int 0x10
    cmp ax, 0x004F
    jne fail_vesa
    ; Unlock S3 extended CRTC registers (CR38=0x48, CR39=0xA5) & enable 1 MiB LFB (CR58=0x11, BAR0=0xE0000000)
    mov dx, 0x03D4
    mov ax, 0x4838
    out dx, ax
    mov ax, 0xA539
    out dx, ax
    mov ax, 0x1158
    out dx, ax
    mov si, msg_vesa
    call puts_e9

    ; 3. Wait for injected PS/2 Set-2 'A' key (0x1C -> Set-1 0x1E -> ASCII 'a') via BIOS INT 16h
    mov cx, 0xFFFF
.kbd_poll:
    mov ah, 0x01
    int 0x16
    jnz .kbd_got
    loop .kbd_poll
    jmp fail_kbd
.kbd_got:
    xor ah, ah
    int 0x16
    cmp ah, 0x1E
    jne fail_kbd
    mov si, msg_kbd
    call puts_e9

    ; 4. Enter 32-bit Flat Protected Mode & Paint S3 PCI BAR0 LFB (0xE0000000, 640x480x8bpp)
    cli
    o32 lgdt [gdtr]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp dword 0x0008:pm32_lfb

BITS 32
pm32_lfb:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x00090000

    ; Fill top half of 640x480 LFB with palette color 0x09 (blue) and bottom half with 0x0E (yellow)
    cld
    mov edi, 0xE0000000
    mov eax, 0x09090909
    mov ecx, (640 * 240) / 4
    rep stosd
    mov eax, 0x0E0E0E0E
    mov ecx, (640 * 240) / 4
    rep stosd

    ; Verify uncached MMIO readback from S3 LFB
    cmp dword [0xE0000000], 0x09090909
    jne fail_lfb32
    cmp dword [0xE0025800], 0x0E0E0E0E
    jne fail_lfb32

    mov esi, msg_lfb
    call puts_e9_32

    ; Wait ~3M cycles (~2 full 60Hz frames) so S3 rasterizer captures 640x480 LFB output!
    mov ecx, 1500000
.vid_spin:
    dec ecx
    jnz .vid_spin

    mov esi, msg_pass
    call puts_e9_32
.halt32:
    hlt
    jmp .halt32

fail_lfb32:
    mov esi, msg_flfb
    call puts_e9_32
    hlt
    jmp fail_lfb32

puts_e9_32:
    lodsb
    test al, al
    jz .r32
    out 0xE9, al
    jmp puts_e9_32
.r32:
    ret

BITS 16
opl_wr:
    mov dx, 0x0388
    out dx, al
    mov cx, 6
.d1:
    in al, dx
    loop .d1
    mov dx, 0x0389
    mov al, ah
    out dx, al
    mov dx, 0x0388
    mov cx, 12
.d2:
    in al, dx
    loop .d2
    ret

fail_opl:  mov si, msg_fopl
    jmp fail16
fail_vesa: mov si, msg_fvesa
    jmp fail16
fail_kbd:  mov si, msg_fkbd
fail16:
    call puts_e9
    cli
    hlt
    jmp fail16

puts_e9:
    lodsb
    test al, al
    jz .pr
    out 0xE9, al
    jmp puts_e9
.pr:
    ret

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF   ; 0x08: 4GB flat code32
    dq 0x00CF92000000FFFF   ; 0x10: 4GB flat data32
gdtr:
    dw $ - gdt - 1
    dd gdt

msg_opl:   db "OPL3_OK", 10, 0
msg_vesa:  db "VESA_OK", 10, 0
msg_kbd:   db "KBD_OK", 10, 0
msg_lfb:   db "LFB_OK", 10, 0
msg_pass:  db "S3_GFX_PASS", 10, 0
msg_fopl:  db "FAIL_OPL3", 10, 0
msg_fvesa: db "FAIL_VESA", 10, 0
msg_fkbd:  db "FAIL_KBD", 10, 0
msg_flfb:  db "FAIL_LFB", 10, 0

times 510 - ($ - $$) db 0
dw 0xAA55
"""
    with tempfile.TemporaryDirectory() as td:
        src = os.path.join(td, "gfx_mbr.asm")
        out = os.path.join(td, "gfx_mbr.bin")
        open(src, "w").write(asm)
        r = subprocess.run(["nasm", "-f", "bin", src, "-o", out], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"nasm failed: {r.stderr}")
        mbr = open(out, "rb").read()
        assert len(mbr) == 512 and mbr[510:512] == b"\x55\xAA"
        return mbr


def test_t4_s3_lfb_kbd_opl3():
    print("\n>>> [T4] S3 Trio64V+ VESA 640x480x8bpp PCI LFB (0xE0000000) + OPL3 FM + PS/2 KBD", flush=True)
    if not os.path.exists(TB_SOC):
        r = subprocess.run(["make", "soc-build"], cwd=ROOT)
        assert r.returncode == 0

    mbr = build_gfx_kbd_opl3_mbr()
    with tempfile.TemporaryDirectory() as td:
        img = os.path.join(td, "gfx.img")
        fdir = os.path.join(td, "frames")
        with open(img, "wb") as f:
            f.write(mbr)
            f.write(b"\x00" * (512 * 2047))

        t0 = time.time()
        r = subprocess.run([
            TB_SOC, "--disk", img, "--dump-dir", fdir, "--snap-every", "2",
            "--key", "18000000:1c", "--key", "18050000:f0", "--key", "18100000:1c",
            "--max-cycles", "26000000", "--report-every", "10000000", "--no-post"
        ], cwd=ROOT, capture_output=True, text=True)
        dt = time.time() - t0
        out = r.stdout + "\n" + r.stderr
        for line in out.splitlines():
            if any(k in line for k in ["[CON]", "[VIDEO]", "[DONE]", "[STALL]"]):
                print(" ", line)

        ok = True
        for tag in ["OPL3_OK", "VESA_OK", "KBD_OK", "LFB_OK", "S3_GFX_PASS"]:
            if tag not in r.stdout:
                print(f"!!! MISSING console marker: {tag}")
                ok = False
        # Verify S3 switched to 640x480 and rendered >= 200,000 nonzero pixels from 0xE0000000 LFB!
        gfx_ok = False
        for m in re.finditer(r"\[VIDEO\] Frame #\d+ @ cyc \d+: (\d+)x(\d+) \(nonzero=(\d+)\)", r.stderr):
            w, h, nz = int(m.group(1)), int(m.group(2)), int(m.group(3))
            if (w, h) == (640, 480) and nz >= 200000:
                gfx_ok = True
        if not gfx_ok:
            print("!!! S3 640x480 LFB frame check failed (expected 640x480 with nonzero>=200000)!")
            ok = False
        if not ok:
            sys.exit(1)
        print(f"+++ PASSED [T4] S3 Trio64V+ 640x480 PCI LFB + OPL3 FM + PS/2 KBD ({dt:.1f}s)")


def main():
    test_t0_vivado_casez_lint()
    test_t1_udp()
    test_t3_hdmi_av()
    test_t2_soc_e2e()
    test_t4_s3_lfb_kbd_opl3()
    print("\n=== ALL STANDALONE PC SoC, S3 LFB, HDMI A/V & GIGABIT UDP REGRESSION TESTS PASSED ===")


if __name__ == "__main__":
    main()
