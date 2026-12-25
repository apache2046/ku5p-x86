#!/bin/bash
# stage D: tidy up /w/root, list of checksums, write the disk image (/dev/vdb, empty) with partitions, file system, boot loader
set -e
R=/w/root; T=$(for d in /sys/block/vd*; do [ "$(cat $d/serial)" = ${1:-out} ] && echo /dev/${d##*/}; done; true); echo "disk $T"; [ -b "$T" ]; H=/host
for m in proc sys dev; do mountpoint -q $R/$m || mount --bind /$m $R/$m; done
# things nobody needs on this PC (the licences stay)
find $R/usr/share/doc -type f ! -name 'copyright*' ! -path '*/ku5/*' -delete; find $R/usr/share/doc -type l -delete; find $R/usr/share/doc -type d -empty -delete
rm -rf $R/usr/share/info/* $R/var/cache/apt/*.bin $R/var/cache/apt/archives/*.deb $R/var/lib/apt/lists/* $R/var/log/* $R/tmp/* $R/var/tmp/* $R/root/.cache $R/usr/share/lintian $R/usr/share/gir-1.0 $R/var/cache/man/* $R/usr/share/gtk-doc $R/etc/ssh $R/var/backups/* $R/core
find $R/usr/share/locale -mindepth 1 -maxdepth 1 -type d ! -name 'en*' ! -name 'zh_CN' -exec rm -rf {} +
find $R/usr/share/man -mindepth 1 -maxdepth 1 -type d ! -name 'man*' -exec rm -rf {} +
mkdir -p $R/var/log/apt $R/var/lib/apt/lists/partial; : > $R/etc/machine-id; rm -f $R/var/lib/dbus/machine-id; ln -sf /etc/machine-id $R/var/lib/dbus/machine-id
# reference of the compiler test, list of the installed files
chroot $R /bin/sh -c 'gcc -O2 -march=i686 -fno-ident -S -o - /usr/local/lib/ku5/ku5test.c 2>/dev/null | md5sum | cut -c1-32 > /usr/local/lib/ku5/ku5test.s.md5'; cat $R/usr/local/lib/ku5/ku5test.s.md5
rm -f $R/usr/local/lib/ku5/files.md5
( cd $R; find bin sbin lib boot usr -xdev -type f ! -path 'usr/local/lib/ku5/files.md5' ! -path 'boot/grub/grubenv' ! -name '*.pyc' -print0 | sort -z | xargs -0 md5sum ) > /w/out/files.md5; cp /w/out/files.md5 $R/usr/local/lib/ku5/files.md5; wc -l /w/out/files.md5
dpkg-query --admindir=$R/var/lib/dpkg -W > /w/out/packages.txt; cp /w/out/packages.txt $H/log/packages.txt
for m in proc sys dev; do umount $R/$m; done
du -xsm $R
# the disk
SZ=$(blockdev --getsz $T); SW=$((128 * 2048)); P2=$(((SZ - SW) / 2048 * 2048))
printf 'label: dos\nlabel-id: 0x4b553550\nstart=2048, size=%d, type=83, bootable\nstart=%d, size=%d, type=82\n' $((P2 - 2048)) $P2 $((SZ - P2)) | sfdisk -q $T; sleep 1; blockdev --rereadpt $T 2>/dev/null || true; sleep 1
mkfs.ext4 -q -F -L ku5linux -m 1 -O ^64bit,^metadata_csum -E lazy_itable_init=0,lazy_journal_init=0 -J size=16 ${T}1; mkswap -L ku5swap ${T}2 > /dev/null
mkdir -p /t; mount -o noatime ${T}1 /t; rsync -aHAX $R/ /t/; mkdir -p /t/proc /t/sys /t/dev /t/run
[ -d /usr/lib/grub/i386-pc ] && [ -x /usr/sbin/grub-install ] || dpkg -i /host/grub/*.deb | tail -2
grub-install --target=i386-pc --recheck --boot-directory=/t/boot --modules="part_msdos ext2 biosdisk serial terminal normal" $T
ls /t/boot /t/boot/grub; df -m /t; umount /t; e2fsck -f -n ${T}1 | tail -2; sync
echo stage D finished
