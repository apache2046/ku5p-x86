#!/bin/bash
# kernel for the FPGA PC, built in the Debian 9 toolchain (chroot /w/bpd); result: /w/out/kernel.tar
set -e
mountpoint -q /w/bpd/dev || mount --bind /dev /w/bpd/dev          # (without it /dev/null is a file, and tests of compiler options go wrong)
mkdir -p /w/bpd/src/dl /w/out
cat > /w/bpd/src/k.sh <<'EOF'
set -e
cd /src
if [ ! -d linux-4.9.337 ]; then tar xzf /src/dl/linux49.tar.gz; fi
cd linux-4.9.337
# the driver opens the linear window but leaves its size (CR58 bits 1-0) to the BIOS (ours leaves 4 MB). Here: 4 MB in any case
sed -i 's|svga_wcrt_mask(par->state.vgabase, 0x58, 0x10, 0x10); /\* enable linear framebuffer \*/|svga_wcrt_mask(par->state.vgabase, 0x58, 0x13, 0x13); /* linear framebuffer, window of 4 MB */|' drivers/video/fbdev/s3fb.c
grep -n '0x58' drivers/video/fbdev/s3fb.c
export KBUILD_BUILD_USER=builder KBUILD_BUILD_HOST=lab KBUILD_BUILD_TIMESTAMP="2026-12-25"
make ARCH=i386 KCONFIG_ALLCONFIG=/src/kernel.frag allnoconfig > /dev/null
# what of the wish list did not get into the configuration
while read l; do case "$l" in CONFIG_*=n) k=${l%%=*}; grep -q "^$k=" .config && echo "still on: $k" || true;; CONFIG_*) grep -qxF "$l" .config || echo "missing: $l";; esac; done < /src/kernel.frag
[ "$1" = cfg ] && exit 0
make ARCH=i386 -j5 bzImage modules 2>&1 | grep -v '^  \(CC\|LD\|AR\|AS\|HOST\|GEN\|UPD\|CHK\|WRAP\|SYS\|OBJ\|VDSO\)' | tail -40
rm -rf /src/kout; mkdir -p /src/kout/boot
make ARCH=i386 INSTALL_MOD_PATH=/src/kout INSTALL_MOD_STRIP=1 modules_install > /dev/null
R=$(cat include/config/kernel.release); cp arch/x86/boot/bzImage /src/kout/boot/vmlinuz-$R; cp System.map /src/kout/boot/System.map-$R; cp .config /src/kout/boot/config-$R
rm -f /src/kout/lib/modules/$R/build /src/kout/lib/modules/$R/source
ls -la /src/kout/boot; du -sh /src/kout/lib/modules; size vmlinux
EOF
mkdir -p /w/bpd/src/dl /w/out
cp /host/kernel.frag /w/bpd/src/
cp -n /w/root/usr/bin/bc /w/bpd/usr/bin/; cp -n /w/root/lib/i386-linux-gnu/libreadline.so.7* /w/bpd/lib/i386-linux-gnu/; echo '2^10' | chroot /w/bpd bc      # (timeconst.h is calculated with it)
[ -f /w/bpd/src/dl/linux49.tar.gz ] || cp /host/dl/linux49.tar.gz /w/bpd/src/dl/
time chroot /w/bpd bash /src/k.sh "$1"
[ "$1" = cfg ] || tar cf /w/out/kernel.tar -C /w/bpd/src/kout .
