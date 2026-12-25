#!/usr/bin/env python3
"""mklinux.py [STEP ...] : makes the disk images of Linux for the FPGA PC: linux.img (CrunchBang++ 9 = Debian 9, i686, cut down) and linux_small.img (kernel, BusyBox, tests in a RAM disk)
Everything that was downloaded runs only inside QEMU. The parts of the guest are in linux/ beside this file; how and why: docs/research/linux.md.
steps, in this order (none given: all):
  fetch    downloads with checksums -> .build/lab/dl_linux (1.6 GB, only GitHub and Docker Hub)
  prep     what the build guest sees -> .build/lab/linux/share; kernel and RAM disk of the live system; scratch disk; test music and wallpaper
  guest    starts the build guest (4 processors, 2 GB) from the CrunchBang++ image
  unpack   the installed system -> /w/root, the toolchain -> /w/bpd on the scratch disk
  prune    only the packages of linux/keep.txt and their dependencies stay
  kernel   Linux 4.9.337 with linux/kernel.frag
  games    SDL_mixer, Chocolate Doom, TyrQuake, mpg123, SuperTux, OpenTTD
  tests    ku5test with its references
  config   settings, user, data        (config and image again are enough after a change in linux/)
  image    linux.img;   small   linux_small.img
  finish   ends the guest, copies the images to .build/lab/board/img, writes their SHA-256; keeps kernel.tar and games.tar in .build/lab/linux/share/saved
  saved    (only if named) takes these two instead of the steps kernel and games, two hours less:  prep guest unpack prune saved tests config image small finish
A trial on a PC like the board (its processor without SSE, its BIOS): linux/board.py"""
import glob, hashlib, json, os, shutil, subprocess, sys, time
G = os.path.dirname(os.path.abspath(__file__)); H = G + '/linux'; W = os.path.abspath(G + '/../../..'); B = W + '/.build/lab'; DL = B + '/dl_linux'; L = B + '/linux'; S = L + '/share'
sys.path.insert(0, H)
import vm
MB_BIG, MB_SMALL = 1600, 48
ISO = ('cbpp9', 'https://github.com/CBPP/cbpp/releases/download/v9/cbpp-9.0-i386-20170621.iso', 'md5', 'd2a7cf74c27845ea5c3593214ec65eaa')
TAR = {  # name: (repository, reference, sha256 of the archive as it came on 2026-12-25; archives of GitHub can be packed again with other bytes: then compare the commit)
    'linux49': ('gregkh/linux', 'v4.9.337', '4f7dfa9e445883cfb119083fd749a4faa02dcf40f2e9b215ef857cfc945f5b7d'),
    'busybox': ('mirror/busybox', '1_36_1', 'ea5494846c51d946e5e801d1c099b438f683af8147e0be24ca4001073143110f'),
    'sdl12': ('libsdl-org/SDL-1.2', 'a201dd2ac2a2bc541ef2cb866efcdc12339826cd', 'cb824ab4b12f1d5f29e9886b6de5f0d234bdd3ae88cf1f62a226ef9656ee44a9'),
    'sdl12mixer': ('libsdl-org/SDL_mixer', '3edcc7a2869068f65e68591f0b450d1c0185d75b', '7e9aec7244b71062f2681c07c88e5c9a67d1fa879c08acfbd72e767884bb1da5'),
    'sdl12net': ('libsdl-org/SDL_net', '8363cd02baf1b65c287691bdd22c3dc87da9759d', 'c6c9edba2c7a0ff21cbf09610c2dacb4ce0ebb8e14beb489c94814b03d222b48'),
    'sdl12image': ('libsdl-org/SDL_image', '2ffb2e3e1eba037897164e3ac6c67570d8bccd79', 'e4010cddd1543c3b75d286f65544bfbfb3e5343e0fc976abc4c0d094eee0a826'),
    'alsalib': ('alsa-project/alsa-lib', 'v1.1.3', '8a7228893ce792f2ccfc8fc6e2f0ccd3691e07a32ced0c85ba6ba3ac760403d4'),
    'openttd144': ('OpenTTD/OpenTTD', '1.4.4', 'f89c8c5e5450c0ee4c72b717d4b737285758fc42c3e02a453bcadb762d58fdb6'),
    'chocodoom': ('chocolate-doom/chocolate-doom', 'chocolate-doom-2.3.0', 'aac52a0b26cd43d6723874feca4bb7c5ea9fd42a04e1be1f07b2c3557bd5a744'),
    'tyrquake': ('sezero/tyrquake', 'e3a16759eed90016d7e39cae1be266aa4ff6251b', 'e0e7907a57cb88c2988dc8e8b8f0cd1997a748ff9da91f8fbcf219b4db3a38e1'),
    'opensfx': ('OpenTTD/OpenSFX', '0.2.3', '5c3a1e666f145ca099b35be7c00fdfdeb6c51d25f9c3a4400677c933f1defda2'),
    'supertux': ('SuperTux/supertux', 'v0.1.3', '6c9d31ea2a1ed75a63b7f506c1bf974ecdabc9f99dbf5834bb6819d2a0f9ed6d'),
    'mpg123': ('madebr/mpg123', 'c7e837baeb98df666b6f42df603c4344ccc034c4', '91aa5b4f94408f7bcd69bb6b88dc64d42b804d121a89a2836d3d79f4a9df31e6')}
FREEDOOM = ('freedoom', 'https://github.com/freedoom/freedoom/releases/download/v0.13.0/freedoom-0.13.0.zip', 'sha256', '3f9b264f3e3ce503b4fb7f6bdcb1f419d93c7b546f4df3e874dd878db9688f59')


def digest(f, kind='sha256'):
    h = hashlib.new(kind)
    with open(f, 'rb') as g:
        while b := g.read(1 << 22): h.update(b)
    return h.hexdigest()


def get(name, url, f=None, *head):
    d = f'{DL}/{name}'; os.makedirs(d, exist_ok=True); o = d + '/' + (f or url.rsplit('/', 1)[1])
    for k in range(20):
        r = subprocess.run(['curl', '-A', 'generic-client', '-s', '-S', '-f', '-L', '-C', '-', '--speed-time', '60', '--speed-limit', '1000', *head, '-o', o, url])
        if r.returncode in (0, 33): return o
        time.sleep(3)
    sys.exit('cannot download ' + url)


def fetch():
    for n, u, k, v in (ISO, FREEDOOM):
        o = f'{DL}/{n}/{u.rsplit("/", 1)[1]}'
        if not (os.path.exists(o) and digest(o, k) == v): get(n, u); assert digest(o, k) == v, 'checksum of ' + o
        print('OK', o)
    for n, (r, t, v) in TAR.items():
        o = f'{DL}/{n}/{n}.tar.gz'
        if not os.path.exists(o): get(n, f'https://codeload.github.com/{r}/tar.gz/{t}', n + '.tar.gz')
        x = digest(o); print('OK' if v == x else 'new checksum ' + x if v else 'sha256 ' + x, o)
    subprocess.run([sys.executable, '-I', H + '/dkr.py', 'i386/buildpack-deps', 'stretch', '386', DL + '/bpd_stretch'], check=True)


def prep():
    os.makedirs(S + '/log', exist_ok=True); os.makedirs(S + '/dl', exist_ok=True); os.makedirs(S + '/data', exist_ok=True); os.makedirs(L + '/live', exist_ok=True); os.makedirs(S + '/grub', exist_ok=True)
    subprocess.run(['rsync', '-a', '--exclude', '*.py', H + '/', S + '/'], check=True)
    for f in glob.glob(DL + '/*/*.tar.gz') + glob.glob(DL + '/*/*.zip'):
        t = S + '/dl/' + os.path.basename(f)
        if not os.path.exists(t): os.link(f, t)
    iso = f'{DL}/cbpp9/' + ISO[1].rsplit('/', 1)[1]
    for n, d in (('live/vmlinuz', L + '/live'), ('live/initrd.img', L + '/live'), ('pool/main/g/grub2/grub2-common_2.02~beta3-5_i386.deb', S + '/grub'), ('pool/main/g/grub2/grub-pc-bin_2.02~beta3-5_i386.deb', S + '/grub')):
        with open(d + '/' + os.path.basename(n), 'wb') as o: subprocess.run(['bsdtar', '-xOf', iso, n], stdout=o, check=True)
    if not os.path.exists(S + '/data/doom1.wad'): subprocess.run([sys.executable, '-B', H + '/getdata.py'], check=True)
    if not os.path.exists(S + '/data/opensfx/opensfx.obs'): subprocess.run([sys.executable, '-I', '-B', H + '/opensfx.py', DL + '/opensfx/opensfx.tar.gz', S + '/data/opensfx'], check=True)
    py = B + '/venv/bin/python'
    if not os.path.exists(S + '/data/prelude.wav'): subprocess.run([py, '-B', H + '/prelude.py', S + '/data/prelude.wav'], check=True)
    if not os.path.exists(S + '/data/wallpaper.jpg'): subprocess.run([py, '-B', H + '/wall.py', S + '/data/wallpaper.jpg'], check=True)
    if not os.path.exists(vm.D + '/scratch.img'):
        with open(vm.D + '/scratch.img', 'wb') as f: f.truncate(24 << 30)


def guest():
    iso = f'{DL}/cbpp9/' + ISO[1].rsplit('/', 1)[1]
    if vm.start('build', 'build', ['-kernel', L + '/live/vmlinuz', '-initrd', L + '/live/initrd.img', '-append', 'boot=live console=ttyS0,115200 init=/bin/bash nomodeset', '-cdrom', iso,
                                   '-drive', f'file={vm.D}/scratch.img,format=raw,if=virtio,cache=unsafe']): sys.exit(1)
    t = time.time()
    while '# ' not in vm.log('build')[-4:]:
        time.sleep(1)
        if time.time() - t > 400: sys.exit('no shell: ' + vm.log('build')[-500:])
    subprocess.run([sys.executable, '-B', H + '/boot_build.py'], check=True)


def job(label, script, *a, tmo=7200):
    """a script of the guest in the background, waits for its end"""
    vm.job(label, script, *a); print(label, '...', flush=True); r = vm.jobwait(label, tmo); print(vm.jobtail(label, 6), flush=True)
    if r != 0: sys.exit(f'{label}: exit code {r}; all of it: {S}/log/{label}.log')


def hot(i, f, mb):
    if os.path.exists(f): os.unlink(f)
    with open(f, 'wb') as h: h.truncate(mb << 20)
    vm.mon('build', f'device_del dev{i}'); time.sleep(2)
    print(vm.mon('build', f'drive_add 0 if=none,file={f},format=raw,id=d{i}{int(time.time())},cache=unsafe', f'device_add virtio-blk-pci,drive=d{i}{int(time.time())},id=dev{i},serial={i}')); time.sleep(3)


def finish():
    vm.sh('build', 60, 'mkdir -p /host/saved; cp /w/out/kernel.tar /w/out/games.tar /host/saved/; sync; umount /w/root/proc /w/root/sys /w/root/dev; mount -o remount,ro /w; true', show=False); vm.mon('build', 'device_del devout', 'device_del devsmall'); time.sleep(2)
    try: vm.mon('build', 'quit')
    except OSError: pass
    time.sleep(2)
    for a, b in (('new_linux.img', 'linux.img'), ('new_small.img', 'linux_small.img')):
        if os.path.exists(f'{vm.D}/{a}'):
            t = f'{B}/board/img/{b}'; shutil.copyfile(f'{vm.D}/{a}', t + '.part'); os.replace(t + '.part', t); h = digest(t); open(t[:-4] + '.sha256', 'w').write(f'{h}  {b}\n'); print(h, t, os.path.getsize(t))


STEPS = {'fetch': fetch, 'prep': prep, 'guest': guest, 'unpack': lambda: (job('root', 'stage_a.sh', 'root'), job('bpd', 'stage_a.sh', 'bpd')), 'prune': lambda: job('prune', 'stage_b1.sh', 'real'), 'kernel': lambda: job('kernel', 'kbuild.sh', tmo=20000),
         'games': lambda: job('games', 'games.sh', tmo=20000), 'tests': lambda: job('tests', 'tests.sh'), 'config': lambda: (prep(), job('config', 'stage_c.sh')),
         'image': lambda: (hot('out', vm.D + '/new_linux.img', MB_BIG), job('image', 'stage_d.sh', 'out')), 'small': lambda: (hot('small', vm.D + '/new_small.img', MB_SMALL), job('small', 'small.sh')), 'finish': finish,
         'saved': lambda: vm.sh('build', 60, 'mkdir -p /w/out /w/bpd/src/kout; cp /host/saved/*.tar /w/out/ && tar xf /w/out/kernel.tar -C /w/bpd/src/kout')}
if __name__ == '__main__':
    a = sys.argv[1:]
    if any(x not in STEPS for x in a): sys.exit(__doc__)
    for x in a or [s for s in STEPS if s != 'saved']: print('==', x, time.strftime('%H:%M:%S'), flush=True); STEPS[x]()
