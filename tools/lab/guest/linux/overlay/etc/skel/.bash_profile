# the user ku5 is logged in on the first console by itself; the desktop starts from here
[ -f ~/.bashrc ] && . ~/.bashrc
if [ "$(tty)" = /dev/tty1 ] && [ ! -e /tmp/.ku5-first ]; then
  touch /tmp/.ku5-first
  if grep -q 'ku5\.selftest' /proc/cmdline; then
    if grep -q 'ku5\.selftest=loop' /proc/cmdline; then sudo /root/selftest.sh loop; else sudo /root/selftest.sh; fi
  elif ! grep -qw 'ku5\.text' /proc/cmdline; then ku5-startx; fi
fi
if [ -z "$DISPLAY" ]; then
  echo
  echo "  Linux on the FPGA PC.  desktop: ku5-startx   self test: sudo /root/selftest.sh   off: sudo poweroff"
  echo
fi
