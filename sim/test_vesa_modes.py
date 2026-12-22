#!/usr/bin/env python3
"""The S3 with 4 MB behind its real BIOS (SoC simulator built with SOC_VFLAGS=-GS3_MB=4): every VESA mode it offers is set with INT 10h, filled
through the linear frame buffer (opened with CR58) with a picture that is different for every mode, read back in part, and the picture leaving the raster is
compared dot by dot. Colours: 8 bits through the palette, 15, 16 and 32 bits.   test_vesa_modes.py [mode in hex ...]"""
import concurrent.futures as cf
import glob, os, re, struct, subprocess, sys, tempfile
import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); TB = os.path.join(ROOT, "soc", "sim", "tb_pc_soc")
ASM = r"""
BITS 16
ORG 0x7C00
MODE equ %(mode)d
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    sti
    mov ax, 0x4F01                  ; what the BIOS says about the mode
    mov cx, MODE
    mov di, 0x8000
    int 0x10
    mov [0x8200], ax
    mov ax, 0x4F02                  ; set it
    mov bx, MODE
    int 0x10
    mov [0x8202], ax
    mov dx, 0x3D4                   ; the linear window of 4 MB (CR58; the BIOS knows VBE 1.2 only)
    mov ax, 0x4838
    out dx, ax
    mov ax, 0xA539
    out dx, ax
    mov al, 0x58
    out dx, al
    inc dx
    in al, dx
    or al, 0x13
    out dx, al
    mov dx, 0x3C8                   ; palette: red = i, green = i / 4, blue = 7 i (6 bits)
    xor al, al
    out dx, al
    inc dx
    xor cx, cx
.p: mov al, cl
    and al, 63
    out dx, al
    mov al, cl
    shr al, 2
    out dx, al
    mov al, cl
    mov bl, 7
    mul bl
    and al, 63
    out dx, al
    inc cx
    cmp cx, 256
    jne .p
    cli
    lgdt [gdtr]
    mov eax, cr0
    or al, 1
    mov cr0, eax
    jmp dword 8:pm
BITS 32
pm: mov ax, 16
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x7000
    movzx ecx, word [0x8000 + 0x10] ; bytes a line x lines
    movzx eax, word [0x8000 + 0x14]
    imul ecx, eax
    shr ecx, 2
    mov edi, 0xE0000000             ; the frame buffer's address (BAR0)
    mov ebp, edi
    mov esi, ecx
    xor ebx, ebx
    test ecx, ecx                   ; (a mode the BIOS does not know)
    jz .n
.w: imul eax, ebx, 0x9E3779B1       ; dword n = (n x 0x9E3779B1) ^ (n >> 7) ^ mode x 0x01010101
    mov edx, ebx
    shr edx, 7
    xor eax, edx
    xor eax, MODE * 0x01010101 & 0xFFFFFFFF
    mov [edi + ebx*4], eax
    inc ebx
    cmp ebx, ecx
    jne .w
    xor ebx, ebx                    ; read every 37th back
    xor edi, edi
.r: imul eax, ebx, 0x9E3779B1
    mov edx, ebx
    shr edx, 7
    xor eax, edx
    xor eax, MODE * 0x01010101 & 0xFFFFFFFF
    cmp eax, [ebp + ebx*4]
    je .k
    inc edi
.k: add ebx, 37
    cmp ebx, esi
    jb .r
    jmp short .e
.n: xor edi, edi
.e: mov [0x8204], edi
    mov esi, 0x8000                 ; the mode's description, the results: to the debug port
    mov ecx, 0x208
    mov dx, 0xE9
.o: lodsb
    mov ah, al
    shr al, 4
    call hex
    mov al, ah
    and al, 15
    call hex
    dec ecx
    jnz .o
    mov al, 10
    out dx, al
    mov ecx, 5                      ; five vertical retraces
    mov dx, 0x3DA
.v: in al, dx
    test al, 8
    jnz .v
.u: in al, dx
    test al, 8
    jz .u
    dec ecx
    jnz .v
    mov dx, 0xE9
    mov al, '#'
    out dx, al
    mov al, 10
    out dx, al
    cli
    hlt
hex: cmp al, 10
    jb .d
    add al, 7
.d: add al, '0'
    out dx, al
    ret
align 4
gdt: dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr: dw 23
    dd gdt
times 510-($-$$) db 0
dw 0xAA55
"""


def picture(mode, w, h, pitch, bpp, green):
    n = np.arange(pitch * h // 4, dtype=np.uint64); d = ((n * 0x9E3779B1) & 0xFFFFFFFF) ^ (n >> np.uint64(7)) ^ ((mode * 0x01010101) & 0xFFFFFFFF); b = d.astype('<u4').tobytes()
    if bpp == 8:
        p = np.frombuffer(b, np.uint8).reshape(h, pitch)[:, :w].astype(int); c = np.stack([p & 63, p >> 2, (p * 7) & 63], -1); return c << 2 | c >> 4
    if bpp in (15, 16):
        p = np.frombuffer(b, '<u2').reshape(h, pitch // 2)[:, :w].astype(int)
        if green == 6: r, g, bl = p >> 11, p >> 5 & 63, p & 31; return np.stack([r << 3 | r >> 2, g << 2 | g >> 4, bl << 3 | bl >> 2], -1)
        r, g, bl = p >> 10 & 31, p >> 5 & 31, p & 31; return np.stack([r << 3 | r >> 2, g << 3 | g >> 2, bl << 3 | bl >> 2], -1)
    if bpp == 32: p = np.frombuffer(b, np.uint8).reshape(h, pitch // 4, 4)[:, :w].astype(int); return p[..., [2, 1, 0]]
    p = np.frombuffer(b, np.uint8).reshape(h, pitch)[:, :w * 3].reshape(h, w, 3).astype(int); return p[..., ::-1]


def one(mode):
    with tempfile.TemporaryDirectory() as td:
        open(td + '/m.asm', 'w').write(ASM % dict(mode=mode)); r = subprocess.run(['nasm', '-f', 'bin', td + '/m.asm', '-o', td + '/m.img'], capture_output=True, text=True)
        if r.returncode: return f'{mode:03X}: nasm {r.stderr[:300]}', False
        open(td + '/m.img', 'ab').write(b'\0' * (1 << 20)); os.mkdir(td + '/f')
        r = subprocess.run([TB, '--disk', td + '/m.img', '--dump-dir', td + '/f', '--snap-every', '1', '--no-post', '--stop-on', '#', '--max-cycles', '120000000'], capture_output=True, text=True, cwd=ROOT); out = r.stdout + r.stderr
        m = re.search(r'([0-9A-F]{1040})', ''.join(re.findall(r'^\[CON\] ([0-9A-F]+)$', r.stdout, re.M)))   # (its lines have 120 characters at most)
        if not m: return f'{mode:03X}: no answer from the program\n' + out[-600:], False
        i = bytes.fromhex(m.group(1)); at, = struct.unpack_from('<H', i, 0); pitch, w, h = struct.unpack_from('<3H', i, 0x10); bpp = i[0x19]; green = i[0x21]; a1, a2, bad = struct.unpack_from('<HHI', i, 0x200); base, = struct.unpack_from('<I', i, 0x28)
        s = f'{mode:03X}: {w}x{h}x{bpp} pitch {pitch} at {base:08x}, attributes {at:04x}, answers {a1:04x} {a2:04x}'
        if a1 != 0x4F or not at & 1: return s + ': not offered', True
        if a2 != 0x4F: return s + ': SET FAILED', False
        F = sorted(glob.glob(td + '/f/*.ppm')); e = picture(mode, w, h, pitch, bpp, green); best = None
        for f in reversed(F[-6:]):
            d = open(f, 'rb').read(); fw, fh = map(int, d.split(b'\n', 2)[1].split()); a = np.frombuffer(d[-fw * fh * 3:], np.uint8).reshape(fh, fw, 3).astype(int)
            sy, sx = max(1, fh // h), max(1, fw // w)
            if (fw, fh) != (w * sx, h * sy): best = best or (1 << 30, f'{fw}x{fh}'); continue
            n = int((a[::sy, ::sx] != e).any(-1).sum()); best = min(best, (n, f'{fw}x{fh}')) if best else (n, f'{fw}x{fh}')
        ok = bool(best) and best[0] == 0 and bad == 0; return s + f': {bad} dwords read back wrong, picture {best[1] if best else "none"}, {best[0] if best else -1} dots differ' + ('' if ok else '  <== WRONG'), ok


if __name__ == '__main__':
    M = [int(x, 16) for x in sys.argv[1:]] or [0x100, 0x101, 0x103, 0x105, 0x10D, 0x10E, 0x10F, 0x110, 0x111, 0x112, 0x113, 0x114, 0x115, 0x116, 0x117, 0x118]
    n = 0
    with cf.ThreadPoolExecutor(5) as ex:
        for t, ok in ex.map(one, M): print('  ' + t, flush=True); n += ok
    print(f'=== VESA modes: {n}/{len(M)} right ==='); sys.exit(n != len(M))
