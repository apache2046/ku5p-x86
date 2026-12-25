#!/bin/bash
# stage A, in the live system.  stage_a.sh root: the installed files of CrunchBang++ 9 -> /w/root (scratch disk);  stage_a.sh bpd: the Debian 9 toolchain image -> /w/bpd
set -e
mkdir -p /w
if ! mountpoint -q /w; then mount /dev/vda /w 2>/dev/null || { mkfs.ext4 -q -O ^has_journal,^metadata_csum -E lazy_itable_init=1 /dev/vda; mount /dev/vda /w; }; fi
case $1 in
root)
  S=$(find /lib/live/mount /run/live -maxdepth 4 -type d -name filesystem.squashfs 2>/dev/null | head -1)
  if [ ! -d "$S/usr" ]; then S=/sq; mkdir -p /sq /cd; mount -o ro /dev/sr0 /cd 2>/dev/null || true; mount -o loop,ro /cd/live/filesystem.squashfs /sq; fi
  echo "from $S"; mkdir -p /w/root
  time rsync -aHAX --exclude=/lib/firmware/ --exclude=/usr/share/gnome/help/ --exclude=/usr/share/help/ --exclude=/usr/share/gimp/2.0/help/ $S/ /w/root/
  mkdir -p /w/root/lib/firmware; du -sh /w/root ;;
bpd)
  mkdir -p /w/bpd
  time for i in 00 01 02 03 04; do tar xzf /host/dl/layer$i.tar.gz -C /w/bpd --exclude='.wh.*'; done
  du -sh /w/bpd; chroot /w/bpd gcc --version | head -1 ;;
esac
df -h /w
