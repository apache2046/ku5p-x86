#!/bin/bash
# stage B1: in /w/root only the packages of keep.txt and what they depend on are left.   stage_b1.sh dry: only show
R=/w/root
for m in proc sys dev; do mountpoint -q $R/$m || mount --bind /$m $R/$m; done
cp /host/keep.txt $R/tmp/keep.txt
printf '#!/bin/sh\nexit 101\n' > $R/usr/sbin/policy-rc.d; chmod +x $R/usr/sbin/policy-rc.d
cat > $R/tmp/b1.sh <<'EOF'
export DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
K=$(grep -v '^#' /tmp/keep.txt)
H=""; for p in $K; do s=$(dpkg-query -W -f '${db:Status-Status}' $p 2>/dev/null); [ "$s" = installed ] && H="$H $p" || echo "not in the image: $p"; done
apt-mark showmanual > /tmp/man.txt; apt-mark auto $(cat /tmp/man.txt) > /dev/null; apt-mark manual $H > /dev/null
O="-o APT::AutoRemove::RecommendsImportant=false -o APT::AutoRemove::SuggestsImportant=false -o Dpkg::Use-Pty=0"
if [ "$1" = dry ]; then
  apt-get -s $O autoremove | awk '/^Remv/{print $2}' | sort > /tmp/remv.txt; dpkg-query -W -f '${binary:Package} ${Installed-Size}\n' | sed 's/:i386//' | sort > /tmp/all.txt
  echo "removed: $(wc -l < /tmp/remv.txt) of $(wc -l < /tmp/all.txt)"; grep -vwFf <(sed 's/$/ /' /tmp/remv.txt) /tmp/all.txt | awk '{s+=$2} END {print "kept MB:", s/1024, NR}'
  awk 'NR==FNR{r[$1]=1;next} !($1 in r)' /tmp/remv.txt /tmp/all.txt | sort -k2nr > /tmp/kept.txt; awk '{s+=$2} END {print "kept MB:", s/1024, NR}' /tmp/kept.txt; head -70 /tmp/kept.txt | tr '\n' ' '; echo; awk '{print $1}' /tmp/kept.txt | sort | tr '\n' ' '
else
  time apt-get -y $O --purge autoremove 2>&1 | grep -v -e '^Purging' -e '^Removing' -e '^Processing' -e '^(Reading' | tail -30
  X=$(dpkg-query -W -f '${db:Status-Status} ${Package}\n' 'firmware-*' dbus-user-session libpam-systemd 'live-*' 2>/dev/null | awk '$1=="installed"{print $2}' | sort -u); [ -z "$X" ] || dpkg --purge $X 2>&1 | grep -v -e '^(Read' -e '^Removing' -e '^Purging'
  apt-get -y $O --purge autoremove 2>&1 | tail -4
  dpkg -l | awk '/^rc/{print $2}' | xargs -r dpkg --purge 2>&1 | tail -5
  dpkg --audit; df -h / | tail -1; du -xsh / 2>/dev/null; dpkg-query -W | wc -l
fi
EOF
chroot $R bash /tmp/b1.sh $1
