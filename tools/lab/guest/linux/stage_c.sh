#!/bin/bash
# stage C: configuration of /w/root: kernel, games, data, user, services, settings (all steps may be repeated)
set -e
R=/w/root; H=/host
for m in proc sys dev; do mountpoint -q $R/$m || mount --bind /$m $R/$m; done
rm -f $R/usr/sbin/policy-rc.d
chroot $R dpkg --purge grub-pc-bin grub2-common 2> /dev/null | tail -1 || true        # (the boot loader is written by the build system; nothing of it is needed here)
# Debian's kernel: without the drivers of things that this PC cannot have (the packages stay entered)
( cd $R/lib/modules/4.9.0-3-686/kernel; rm -rf drivers/media drivers/gpu drivers/infiniband drivers/staging drivers/isdn drivers/net drivers/usb drivers/bluetooth drivers/iio drivers/target drivers/mmc drivers/memstick net/wireless net/mac80211 net/bluetooth net/netfilter sound/pci sound/usb sound/firewire fs/ocfs2 fs/btrfs fs/xfs fs/gfs2 fs/ceph fs/cifs fs/nfs fs/nfsd ); chroot $R depmod 4.9.0-3-686
# own files
rsync -a --no-o --no-g $H/overlay/ $R/; chown -R 0:0 $R/etc/skel $R/usr/local/bin $R/usr/local/lib/ku5 $R/usr/local/share $R/boot/grub; chmod 755 $R/usr/local/bin/ku5-*
bash /host/look.sh
[ -f /w/out/kernel.tar ] && tar xf /w/out/kernel.tar -C $R --no-same-owner && chroot $R depmod 4.9.337-ku5p
[ -f /w/out/games.tar ] && tar xf /w/out/games.tar -C $R --no-same-owner
strip $R/usr/local/bin/chocolate-* $R/usr/local/bin/mpg123* $R/usr/local/bin/out123 $R/usr/local/bin/supertux $R/usr/local/bin/openttd 2>/dev/null || true; rm -f $R/usr/share/games/doom/strife* $R/usr/local/bin/chocolate-strife* $R/usr/local/bin/chocolate-server $R/usr/local/bin/mpg123-id3dump $R/usr/local/bin/mpg123-strip
rm -rf $R/usr/local/include $R/usr/local/lib/pkgconfig $R/usr/local/lib/*.a $R/usr/local/lib/*.la $R/usr/local/share/applications
# game data
G=$R/usr/share/games; mkdir -p $G/doom $G/quake/id1 $G/openttd/baseset
cp $H/data/doom1.wad $H/data/heretic1.wad $H/data/hexen.wad $H/data/doom-license.txt $H/data/heretic-license.txt $G/doom/; cp $H/data/quake-pak0.pak $G/quake/id1/pak0.pak; cp $H/data/quake-license.txt $G/quake/
unzip -o -q -j $H/dl/freedoom-0.13.0.zip '*.wad' '*COPYING*' '*CREDITS*' -d $G/doom
O=$(find $R/usr/local -type d -name baseset | head -1); if [ -n "$O" ]; then rm -rf /tmp/gfx; mkdir /tmp/gfx; unzip -q -o $H/data/opengfx-0.4.7-all.zip -d /tmp/gfx; rm -rf $O/opengfx; mkdir $O/opengfx; cp $(find /tmp/gfx -type f) $O/opengfx/; rm -rf $O/opensfx; cp -r $H/data/opensfx $O/; rmdir $G/openttd/baseset $G/openttd 2>/dev/null || true; fi
chown -R 0:0 $G; chmod -R a+rX $G
for p in chocolate-doom chocolate-heretic chocolate-hexen; do [ -x $R/usr/local/bin/$p ] && setcap cap_sys_rawio+ep $R/usr/local/bin/$p; done
# system
echo ku5pc > $R/etc/hostname; printf '127.0.0.1\tlocalhost\n127.0.1.1\tku5pc\n' > $R/etc/hosts
cat > $R/etc/fstab <<'EOF'
/dev/sda1  /             ext4     noatime,errors=remount-ro,commit=20   0 1
/dev/sda2  none          swap     sw,nofail                              0 0
/dev/sr0   /media/cdrom  iso9660,udf ro,user,noauto                      0 0
tmpfs      /tmp          tmpfs    mode=1777,nosuid,size=48m              0 0
EOF
mkdir -p $R/media/cdrom
printf '0.0 0 0.0\n0\nLOCAL\n' > $R/etc/adjtime; ln -sf /usr/share/zoneinfo/Asia/Shanghai $R/etc/localtime; echo Asia/Shanghai > $R/etc/timezone
printf 'en_US.UTF-8 UTF-8\nzh_CN.UTF-8 UTF-8\n' > $R/etc/locale.gen; [ -n "$(chroot $R locale -a 2>/dev/null | grep zh_CN)" ] || chroot $R locale-gen; echo LANG=en_US.UTF-8 > $R/etc/default/locale
printf 'XKBMODEL="pc105"\nXKBLAYOUT="us"\nXKBVARIANT=""\nXKBOPTIONS=""\nBACKSPACE="guess"\n' > $R/etc/default/keyboard
# sound: Sound Blaster 16 at its usual place, not plug and play; the OSS devices for Quake
cat > $R/etc/modprobe.d/ku5.conf <<'EOF'
options snd-sb16 index=0 port=0x220 mpu_port=0x330 fm_port=0x388 irq=5 dma8=1 dma16=5
options snd-pcm-oss dsp_map=0 nonblock_open=1
blacklist pcspkr
blacklist floppy
blacklist i2c_piix4
EOF
rm -f $R/etc/modules-load.d/*.conf; : > $R/etc/modules
cat > $R/etc/systemd/system/ku5-sound.service <<'EOF'
[Unit]
Description=Sound Blaster 16
ConditionKernelCommandLine=!ku5.nosound
After=systemd-udevd.service local-fs.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/lib/ku5/sound.sh
[Install]
WantedBy=multi-user.target
EOF
cat > $R/usr/local/lib/ku5/sound.sh <<'EOF'
#!/bin/sh
if modprobe snd-sb16 && modprobe snd-pcm-oss; then
  modprobe snd-mixer-oss; modprobe snd-seq 2> /dev/null
  for c in 'Master 80%' 'PCM 85%' 'Synth 80%' 'CD 0% mute' 'Line 0% mute' 'Mic 0% mute'; do amixer -q set $c unmute 2> /dev/null || amixer -q set $c 2> /dev/null; done
  amixer -q set Mic 0% mute 2> /dev/null; amixer -q set Line 0% mute 2> /dev/null; amixer -q set CD 0% mute 2> /dev/null; amixer -q set '3D Control - Switch' off 2> /dev/null
  echo "<4>KU5 sound: $(sed -n 's/.*: //p' /proc/asound/cards | head -1)" > /dev/kmsg
else echo "<4>KU5 sound: no Sound Blaster 16 found" > /dev/kmsg; fi
exit 0
EOF
chmod 755 $R/usr/local/lib/ku5/sound.sh
ln -sf /dev/null $R/etc/udev/rules.d/90-alsa-restore.rules        # (the levels are set by sound.sh)
echo 'KERNEL=="kmsg", MODE="0666"' > $R/etc/udev/rules.d/90-ku5.rules
mkdir -p $R/etc/systemd/system/getty@tty1.service.d $R/etc/systemd/journald.conf.d $R/etc/systemd/system.conf.d
printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin ku5 --noclear %%I linux\nType=simple\n' > $R/etc/systemd/system/getty@tty1.service.d/autologin.conf
printf '[Journal]\nStorage=volatile\nRuntimeMaxUse=3M\nForwardToSyslog=no\nForwardToKMsg=no\nMaxLevelStore=info\n' > $R/etc/systemd/journald.conf.d/ku5.conf
printf '[Manager]\nDefaultTimeoutStopSec=8s\nDefaultTimeoutStartSec=60s\n' > $R/etc/systemd/system.conf.d/ku5.conf
for u in serial-getty@ttyS0.service apt-daily.timer apt-daily.service apt-daily-upgrade.timer apt-daily-upgrade.service systemd-timesyncd.service keyboard-setup.service console-setup.service rsync.service hdparm.service alsa-restore.service alsa-state.service systemd-rfkill.service systemd-rfkill.socket \
  dev-hugepages.mount dev-mqueue.mount sys-kernel-debug.mount systemd-backlight@.service screen-cleanup.service x11-common.service networking.service; do ln -sf /dev/null $R/etc/systemd/system/$u; done
mkdir -p $R/etc/systemd/system/multi-user.target.wants; ln -sf ../ku5-sound.service $R/etc/systemd/system/multi-user.target.wants/ku5-sound.service
ln -sf /lib/systemd/system/graphical.target $R/etc/systemd/system/default.target
printf 'allowed_users=anybody\nneeds_root_rights=yes\n' > $R/etc/X11/Xwrapper.config
echo 'ku5 ALL=(ALL) NOPASSWD: ALL' > $R/etc/sudoers.d/ku5; chmod 440 $R/etc/sudoers.d/ku5
printf 'vm.swappiness = 40\nvm.dirty_writeback_centisecs = 1000\nkernel.printk = 7 4 1 7\n' > $R/etc/sysctl.d/ku5.conf
# test program with its references
[ -f /w/bpd/src/ku5test ] && { install -m 755 /w/bpd/src/ku5test $R/usr/local/lib/ku5/ku5test; cp /w/bpd/src/ku5test.c $R/usr/local/lib/ku5/; }
install -m 755 $H/selftest.sh $R/root/selftest.sh; chmod 755 $R/root
# user
grep -q '^ku5:' $R/etc/passwd && { rm -rf $R/home/ku5; chroot $R userdel ku5 2> /dev/null || true; }
chroot $R useradd -m -s /bin/bash -c "FPGA PC" ku5; for g in audio video cdrom sudo input plugdev tty dialout; do chroot $R adduser --quiet ku5 $g 2> /dev/null || true; done
printf 'root:ku5\nku5:ku5\n' | chroot $R chpasswd
mkdir -p $R/home/ku5/Music $R/home/ku5/Desktop; [ -f /w/out/prelude.mp3 ] || chroot $R lame --quiet -b 160 --tt 'Prelude in C major BWV 846' --ta 'J. S. Bach' - - < $H/data/prelude.wav > /w/out/prelude.mp3
cp /w/out/prelude.mp3 $R/home/ku5/Music/
chroot $R chown -R ku5:ku5 /home/ku5
# initial RAM disk of Debian's kernel: only what this disk needs
sed -i 's/^MODULES=.*/MODULES=list/; s/^COMPRESS=.*/COMPRESS=gzip/; s/^BUSYBOX=.*/BUSYBOX=auto/' $R/etc/initramfs-tools/initramfs.conf; printf 'ata_piix\nsd_mod\next4\n' > $R/etc/initramfs-tools/modules
echo 'RESUME=none' > $R/etc/initramfs-tools/conf.d/resume; chroot $R update-initramfs -u -k 4.9.0-3-686 2>&1 | tail -3
echo stage C finished
