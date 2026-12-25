#!/usr/bin/env python3
"""
test_card_soc.py: the whole FPGA (ku5p_pc_top as it is built, sim/top_prims.sv instead of the primitives) with a card in the slot and without a cable: the BIOS starts the
menu of the card, KEY1 is pressed twice and KEY0 once, the PC is reset and starts from the third disk; KEY0 resets the PC, the same disk starts again without the menu.
Takes 20 minutes to 2 hours (one processor; three starts of the BIOS).   python3 sim/test_card_soc.py [--build] [--image card.img]
"""
import os, re, shutil, struct, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, ROOT + '/tools'); sys.dont_write_bytecode = True
import mkcard as K

# prints its text on the screen and at port E9h, then stops
CODE = b'\xfa\x31\xc0\x8e\xd8\x8e\xd0\xbc\x00\x7c\xfb\xfc\xbe\x20\x7c\xac\x84\xc0\x74\x08\xe6\xe9\xb4\x0e\xcd\x10\xeb\xf3\xf4\xeb\xfd'


def disk(path, mark, sectors):
    b = bytearray(512); b[:len(CODE)] = CODE; m = f'This is the disk {mark}\r\n\0'.encode(); b[0x20:0x20 + len(m)] = m; b[446:462] = struct.pack('<B3sB3sII', 0x80, b'\1\1\0', 0x83, b'\xfe\xff\xff', 63, sectors - 63); b[510:] = b'\x55\xaa'
    with open(path, 'wb') as f: f.write(b); f.truncate(sectors * 512)


def build():
    f = [l.strip() for l in open(ROOT + '/soc/soc_files.f') if l.strip() and not l.startswith('//')]; g = re.findall(r'^\s*read_verilog (?:-sv )?"\$\{repo\}/([^"]+)"', open(ROOT + '/fpga/build_ku5p_pc.tcl').read(), re.M); o = ROOT + '/sim/obj_card_top'; os.makedirs(o, exist_ok=True); L = []
    for x in g:                                                                            # (the same files as in the build script; the ones with the ending .v there are Verilog 2005)
        if x.endswith('.v'): shutil.copy(ROOT + '/' + x, o + '/' + os.path.basename(x) + '05'); x = o + '/' + os.path.basename(x) + '05'
        L.append(x)
    c = ['verilator', '--cc', '--exe', '--build', '-j', '6', '-O3', '--x-assign', 'fast', '--x-initial', 'fast', '-CFLAGS', '-O3', '-Wno-fatal', '-Wno-lint', '-DSIMULATION', '--no-timing', '--timescale-override', '1ns/1ps', '--pins-inout-enables', '+1364-2005ext+v05', '-GSOC_CLK_RATE=8000000', '--top-module', 'ku5p_pc_top',
         '-Mdir', 'sim/obj_card_top', '-o', '../tb_card_top', 'sim/card_top.vlt', 'sim/top_prims.sv', *f, *L, 'sim/tb_card_top.cpp']
    r = subprocess.run(c, cwd=ROOT, capture_output=True, text=True)
    if r.returncode: sys.exit('\n'.join(l for l in (r.stdout + r.stderr).split('\n') if 'rror' in l)[:4000])


def main():
    a = sys.argv[1:]; t = time.time()
    if '--build' in a or not os.path.exists(ROOT + '/sim/tb_card_top'): build(); print(f'built, {time.time() - t:.0f} s', flush=True)
    with tempfile.TemporaryDirectory(prefix='card_soc_') as D:
        p = a[a.index('--image') + 1] if '--image' in a else D + '/card.img'
        if '--image' not in a:
            N = ('Windows 98', 'Windows 2000', 'Windows XP', 'Linux')
            for i, n in enumerate(N): disk(f'{D}/{i}', n, 40320 + 1008 * i)
            K.make(p, [(n, f'{D}/{i}', None) for i, n in enumerate(N)], say=lambda *x: 0)
        # (the text of the disk comes a second time after KEY0: the events look only at what was printed after the one before)
        r = subprocess.Popen([ROOT + '/sim/tb_card_top', p, '200', ' 4   Linux=110', 'This is the disk Windows XP=reset', 'disk Windows XP=stop'], cwd=ROOT + '/sim', stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace'); o = ''
        for l in r.stdout: o += l; print(l, end='', flush=True)
        r.wait()
    k = re.findall(r'the PC starts', o); bad = r.returncode or len(k) != 3 or o.count('the disks on this card') != 1 or 'Starting Windows XP' not in o
    print(f'test_card_soc: {"FAILED" if bad else "PASS"} ({time.time() - t:.0f} s)'); sys.exit(bool(bad))


if __name__ == '__main__': main()
