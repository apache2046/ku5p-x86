#!/bin/bash
# the small system: the same kernel, BusyBox and the test programs in a RAM disk -> /w/out/small (kernel, initrd); then the image on /dev/vdc
set -e
mountpoint -q /w/bpd/dev || mount --bind /dev /w/bpd/dev          # (without it /dev/null is a file, and tests of compiler options go wrong)
B=/w/bpd/src/small; mkdir -p $B /w/bpd/src/dl; cp -u /host/dl/busybox.tar.gz /w/bpd/src/dl/; cp /host/small/* $B/
cat > /w/bpd/src/small.sh <<'EOF'
set -e
cd /src; if [ ! -x busybox/busybox ]; then rm -rf busybox; mkdir busybox; tar xzf dl/busybox.tar.gz -C busybox --strip-components=1; cd busybox; make defconfig > /dev/null; sed -i 's/.*CONFIG_STATIC is not set.*/CONFIG_STATIC=y/; s/^CONFIG_TC=y/# CONFIG_TC is not set/; s/^CONFIG_SEEDRNG=y/# CONFIG_SEEDRNG is not set/; s/^CONFIG_MODPROBE_SMALL=y/# CONFIG_MODPROBE_SMALL is not set/; s/^CONFIG_FEATURE_HAVE_RPC=y/# CONFIG_FEATURE_HAVE_RPC is not set/; s/^CONFIG_FEATURE_INETD_RPC=y/# CONFIG_FEATURE_INETD_RPC is not set/' .config
sed -i 's/^CONFIG_EXTRA_CFLAGS=.*/CONFIG_EXTRA_CFLAGS="-march=i686"/' .config; yes '' | make oldconfig > /dev/null; make -j4 2>&1 | tail -3; cd ..; fi
cd /src/small; gcc -O2 -march=i686 -static -DREF_FPU=0x$(cat /src/ref_fpu) -o ku5test ../ku5test.c -lm; gcc -O2 -march=i686 -static -o hwtest hwtest.c -lm; strip ku5test hwtest
rm -rf rd; mkdir -p rd/bin rd/sbin rd/proc rd/sys rd/dev rd/tmp rd/lib rd/etc rd/root rd/mnt; cp ../busybox/busybox rd/bin/; for a in $(rd/bin/busybox --list); do [ "$a" = busybox ] || ln -s busybox rd/bin/$a; done
cp ku5test hwtest rd/bin/; cp init rd/init; chmod 755 rd/init; mknod rd/dev/console c 5 1 2>/dev/null || true
K=4.9.337-ku5p; for m in $(cd ../kout/lib/modules/$K; find kernel/sound -name '*.ko'); do mkdir -p rd/lib/modules/$K/$(dirname $m); cp ../kout/lib/modules/$K/$m rd/lib/modules/$K/$m; done; cp ../kout/lib/modules/$K/modules.order ../kout/lib/modules/$K/modules.builtin rd/lib/modules/$K/; chroot rd /bin/busybox depmod $K; wc -l rd/lib/modules/$K/modules.dep
(cd rd; find . | ../../busybox/busybox cpio -o -H newc | gzip -9) > initrd.gz; [ $(stat -c %s initrd.gz) -gt 500000 ]; cp ../kout/boot/vmlinuz-$K vmlinuz; ls -la initrd.gz vmlinuz
EOF
chroot /w/bpd bash /src/small.sh
T=$(for d in /sys/block/vd*; do [ "$(cat $d/serial)" = small ] && echo /dev/${d##*/}; done; true); [ -b "$T" ]; printf 'label: dos\nlabel-id: 0x4b553553\nstart=2048, type=83, bootable\n' | sfdisk -q $T; sleep 1; blockdev --rereadpt $T 2>/dev/null || true; sleep 1
mkfs.ext2 -q -F -L ku5small -m 0 ${T}1; mkdir -p /s; mount ${T}1 /s; mkdir -p /s/boot/grub; cp $B/vmlinuz $B/initrd.gz /s/boot/; cp $B/grub.cfg /s/boot/grub/
[ -d /usr/lib/grub/i386-pc ] && [ -x /usr/sbin/grub-install ] || dpkg -i /host/grub/*.deb | tail -2
grub-install --target=i386-pc --recheck --boot-directory=/s/boot --modules="part_msdos ext2 biosdisk serial terminal normal" --locales= --fonts= --themes= $T
df -k /s; umount /s; e2fsck -f -n ${T}1 | tail -1; echo small system finished
