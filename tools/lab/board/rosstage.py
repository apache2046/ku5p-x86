"""rosstage.py [LOG [--wait SECONDS]]: how far has ReactOS 0.4.16 come? Reads its messages (COM1) from the log of ku5_server.py (server_run.log), of tb_pc_soc or of QEMU and compares
them with the stages of a good start (QEMU with our BIOS, 440FX, PIIX3, CPUID 58Ch). Without LOG: the list. --wait: goes on until the desktop, a fatal error, or SECONDS without a new stage.
The image is .build/lab/board/img/reactos.img (made as in docs/research/win2000-xp.md, section 9); its boot menu starts "messages on COM1, plain VGA" after 2 s."""
import re, sys, time
# name, message (regular expression), on the screen meanwhile, what works when it is there / where to look when it does not come
STAGES = [
    ('loader', r'hwpci\.c:71\) err: No valid routing table', 'BIOS texts, "ReactOS Boot Manager" for 2 s', 'INT 13h, FreeLdr in protected mode; the message is right: our BIOS has no $PIR'),
    ('kernel', r'kdinit\.c:95\) ReactOS 0\.4\.16', 'progress bar of the loader', 'some 16 MB read by the BIOS, paging on, kernel at 80000000h'),
    ('processor', r'Supported CPU features: KF_RDTSC KF_CR4 KF_CMOV KF_GLOBAL_PAGE KF_LARGE_PAGE KF_CMPXCHG8B KF_MMX KF_WORKING_PTE\s*$', '', 'CPUID; other features: another processor version'),
    ('memory', r'mminit\.c:187\)', '', 'page tables and pools of the kernel'),
    ('PCI', r'\[8086:7010\]', 'blue picture, names of the boot drivers', 'all of 8086:1237, 8086:7000, 8086:7010 "I/O ports at c000", 5333:8811 (QEMU: 1013:00b8)'),
    ('HAL', r'PC Compatible Eisa/Isa HAL detected', '', 'interrupt controllers, timer and RTC'),
    ('disk controller', r'Resource conflict: IRQ \(0xe 0xe', '', 'pciide.sys and atapi.sys have IRQ14 (the word "conflict" is normal)'),
    ('disk', r'PoRegisterDeviceForIdleDetection', '', 'disk.sys has found the drive (IDENTIFY through its own driver)'),
    ('boot drivers', r'BOOT DRIVERS LOADED', '', 'the drivers the loader has brought are done (this comes without a disk, too)'),
    ('files', r'i8042prt\.sys at ', '', 'partition, FAT32, IRQ14: the first file the kernel reads itself; with 0x7B instead it has no boot disk'),
    ('keyboard', r'Resource conflict: IRQ \(0x1 0x1', '', 'i8042prt.sys has the keyboard and IRQ1'),
    ('mouse', r'Resource conflict: IRQ \(0xc 0xc', '', 'the same for the mouse and IRQ12'),
    ('video BIOS', r'falling back to V86 mode', '', 'INT 10h of the card in virtual 8086 mode'),
    ('session manager', r'Session 0 is ready to go', '', 'the first processes in ring 3, INT 2Eh, page file'),
    ('win32k', r'win32k\.sys at ', '', 'graphics and windows in the kernel'),
    ('graphics mode', r'VGADDISuccessfully associated surface|framebuf\.dll at ', '640x480 with 16 colours, grey, then the logon window', 'vgaddi.dll (plain VGA); framebuf.dll with the entry "messages on COM1" (800x600, needs VBE 2.0: for QEMU, our S3 has 1.2)'),
    ('logged on', r'We are logged on', 'wallpaper', 'services, registry, profile'),
    ('desktop', r'umpnpmgr/install\.c:\d+\) Installing', 'desktop with icons and task bar (.build/lab/ros/ref/5_desktop_vga.png)', 'Explorer; "new hardware" windows for the S3 and the bridges may come: Cancel'),
]
BAD = r'Fatal System Error: (0x[0-9a-fA-F]+)|\*\*\* Assertion failed|Entered debugger|^\[STALL\]'
HINT = {'0x0000007b': 'boot disk not found: PCI function 0:1.1, its I/O ports, IRQ14', '0x0000005d': 'CPUID', '0x0000000a': 'access at high IRQL', '0x0000001e': 'exception in the kernel', '0x00000050': 'page fault in the kernel'}


def scan(f):
    t = open(f, errors='replace').read().replace('\r', ''); t = re.sub(r'(?m)(?<=^\[CON\] .{120})\n\[CON\] ', '', t)                                       # (tb_pc_soc breaks long lines)
    L = t.split('\n'); a = max((i for i, l in enumerate(L) if re.search(STAGES[0][1], l)), default=0)      # (only the last start in the log)
    seen = {}; bad = None
    for i in range(a, len(L)):
        for n, r, *_ in STAGES:
            if n not in seen and re.search(r, L[i]): seen[n] = i + 1
        if bad is None and re.search(BAD, L[i]): bad = i
    return L, seen, bad


def show(L, seen, bad):
    for n, r, scr, what in STAGES: print(f'{"line %-6d" % seen[n] if n in seen else "   -       "} {n:16s} {what}' + (f'   [screen: {scr}]' if scr and n not in seen else ''))
    k = [n for n, *_ in STAGES if n in seen]; miss = [n for n, *_ in STAGES if n not in seen]; print('\nreached:', k[-1] if k else 'nothing', '| not seen:', ', '.join(miss) or '-')
    if bad is not None: m = re.search(BAD, L[bad]); print('ERROR', HINT.get((m[1] or '').lower(), ''), '\n  ' + '\n  '.join(l for l in L[bad:bad + 30] if l.strip()))
    return bool(bad is not None or miss)


def main():
    a = sys.argv[1:]
    if not a:
        for i, (n, r, scr, what) in enumerate(STAGES): print(f'{i + 1:2d} {n:16s} {r}\n   {"":16s} {what}' + (f'\n   {"":16s} screen: {scr}' if scr else ''))
        return 0
    if '--wait' in a:
        sec = float(a[a.index('--wait') + 1]); t0 = t = time.time(); have = set()
        while True:
            L, seen, bad = scan(a[0]); new = [n for n, *_ in STAGES if n in seen and n not in have]
            if new: t = time.time(); have |= set(new); print(f'{t - t0:6.0f} s  ' + ', '.join(new), flush=True)
            if bad is not None or STAGES[-1][0] in have or time.time() - t > sec: break
            time.sleep(1)
        print()
    return show(*scan(a[0]))


if __name__ == '__main__': sys.exit(main())
