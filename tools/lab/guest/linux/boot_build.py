"""boot_build.py : prepares the shell of the freshly started build guest: file systems, the directory shared with the host (/host), the scratch disk on /w if it has one already"""
import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import vm
for c in ['stty -echo cols 200; export PS1="# " HOME=/root TERM=dumb LC_ALL=C DEBIAN_FRONTEND=noninteractive PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
          'mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev; mkdir -p /dev/pts; mount -t devpts pts /dev/pts; mount -t tmpfs tmp /tmp; true',
          'modprobe virtio_pci; modprobe virtio_blk; modprobe 9pnet_virtio; modprobe 9p; modprobe ext4; modprobe loop; mkdir -p /host /w; mount -t 9p -o trans=virtio,version=9p2000.L,msize=131072,cache=none host /host; ls /host',
          'mount /dev/vda /w; mount | grep -e " /w " -e " / "; free -m; nproc; uname -a']:
    print(vm.sh('build', 60, c)[0])
