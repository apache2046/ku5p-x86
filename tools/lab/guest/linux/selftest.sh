#!/bin/bash
# self test of the FPGA PC.   /root/selftest.sh [quick] [loop]
# Every line goes to the screen and, through the kernel's log, to the serial port ("KU5TEST ...").  The last line: KU5TEST RESULT: PASS / FAIL
# parts: processor (integer, MMX, x87), memory, disk (write, read back), compress and expand, compiler, all installed files against their MD5, devices, kernel messages
export LC_ALL=C PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
F=0; T0=$SECONDS; W=$(mktemp -d /var/tmp/selftest.XXXXXX); trap 'rm -rf $W' EXIT
say() { echo "$*"; echo "<4>KU5TEST $*" > /dev/kmsg; }
res() { if [ "$1" = 0 ]; then say "OK    $2"; else say "FAIL  $2"; F=$((F + 1)); fi; }
one() {
  F=0; T0=$SECONDS
  say "START $(uname -r), $(awk -F: '/model name/{m=$2} /cpu MHz/{h=$2} END{print m h " MHz"}' /proc/cpuinfo), $(awk '/MemTotal/{print int($2/1024) " MB"}' /proc/meminfo)"
  say "flags:$(awk -F: '/^flags/{print $2; exit}' /proc/cpuinfo)"
  # processor and memory
  /usr/local/lib/ku5/ku5test ${1:-32} > $W/t; while read l; do say "$l"; done < $W/t; grep -q FAIL $W/t; [ $? = 1 ]; res $? "processor and memory"
  # disk
  dd if=/dev/urandom of=$W/r bs=64k count=${2:-256} 2> /dev/null; A=$(md5sum < $W/r); sync; echo 3 > /proc/sys/vm/drop_caches; S=$(date +%s%N); B=$(md5sum < $W/r); E=$(date +%s%N)
  [ "$A" = "$B" ]; res $? "disk: $((${2:-256} / 16)) MB written, read back in $(((E - S) / 1000000)) ms"
  # compress, expand
  tar cf $W/x.tar /usr/share/games/quake /usr/lib/gcc 2> /dev/null; head -c 12000000 $W/x.tar > $W/x; A=$(md5sum < $W/x); gzip -6 < $W/x > $W/x.gz; B=$(gzip -dc $W/x.gz | md5sum); bzip2 -5 < $W/x > $W/x.bz2; C=$(bzip2 -dc $W/x.bz2 | md5sum)
  [ "$A" = "$B" -a "$A" = "$C" ]; res $? "gzip and bzip2: 12 MB there and back"; rm -f $W/x*
  # compiler: the assembler text must be the same every time
  if [ -x /usr/bin/gcc ]; then gcc -O2 -march=i686 -fno-ident -S -o $W/p.s /usr/local/lib/ku5/ku5test.c 2> $W/e; [ "$(md5sum < $W/p.s | cut -c1-32)" = "$(cat /usr/local/lib/ku5/ku5test.s.md5)" ]; res $? "gcc: the same assembler text as in the reference"; fi
  # files
  if [ "$QUICK" != 1 ]; then S=$SECONDS; echo 3 > /proc/sys/vm/drop_caches; (cd /; md5sum --quiet -c /usr/local/lib/ku5/files.md5 > $W/m 2>&1); r=$?; head -5 $W/m | while read l; do say "  $l"; done; res $r "$(wc -l < /usr/local/lib/ku5/files.md5) installed files, $((SECONDS - S)) s"; fi
  # devices
  say "devices: $(for d in /dev/sda1 /dev/sr0 /dev/fb0 /dev/snd/pcmC0D0p /dev/snd/hwC0D0 /dev/input/mice /dev/rtc0; do [ -e $d ] && echo -n "$d " || echo -n "no:$d "; done)"
  say "display: $(cat /sys/class/graphics/fb0/name 2> /dev/null) $(cat /sys/class/graphics/fb0/virtual_size 2> /dev/null) $(cat /sys/class/graphics/fb0/bits_per_pixel 2> /dev/null); sound: $(sed -n 's/.*: //p' /proc/asound/cards 2> /dev/null | head -1)"
  n=$(dmesg | grep -v KU5TEST | grep -c -i -E 'oops|BUG:|general protection|segfault|I/O error|ata[0-9].*(failed|exception)|unable to handle|Call Trace|corrupt'); [ "$n" = 0 ]; res $? "kernel messages: $n suspicious"
  [ "$n" = 0 ] || dmesg | grep -i -E 'oops|BUG:|general protection|segfault|I/O error|ata[0-9].*(failed|exception)|unable to handle|corrupt' | head -8
  if [ $F = 0 ]; then say "RESULT: PASS in $((SECONDS - T0)) s"; else say "RESULT: FAIL, $F parts, $((SECONDS - T0)) s"; fi
}
[ "$1" = quick ] && { QUICK=1; shift; }
if [ "$1" = loop ]; then N=0; B=0; while :; do N=$((N + 1)); one; [ $F = 0 ] || B=$((B + 1)); say "round $N finished, $B rounds with a failure"; done; else one; exit $F; fi
