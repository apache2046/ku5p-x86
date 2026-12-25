#!/bin/bash
# which installed ELF files contain instructions that the processor does not have (SSE and later, FXSAVE, SYSENTER, MONITOR ...)?  Result: /host/log/sse.txt  (count, first function, file)
# such code is harmless if it is chosen at run time by CPUID (libc, pixman, openssl ...); the list shows where to look
cat > /tmp/scan1.sh <<'EOF'
f=$1; [ "$(head -c4 "$f" | od -An -tx1 | tr -d ' ')" = 7f454c46 ] || exit 0
objdump -d --no-show-raw-insn "$f" 2>/dev/null | awk -v f="$f" '/^[0-9a-f]+ <.*>:$/{fn=$2} /%xmm|%ymm|\t(movnti|pshufw|pavg[bw]|pextrw|pinsrw|pmax(ub|sw)|pmin(ub|sw)|pmovmskb|psadbw|pmulhuw|maskmovq|movntq|sfence|mfence|lfence|fxsave|fxrstor|sysenter|fisttp|monitor|mwait|crc32|popcnt|rdtscp|xgetbv|pfadd|pfmul|femms|pswapd)/{n++; if(!w) w=fn; if(!(fn in s)){s[fn]=1; k++}} END{if(n) printf "%7d in %4d functions, first %-50s %s\n", n, k, w, f}'
EOF
cd /w/root; find bin sbin lib usr -xdev -type f \( -perm -u+x -o -name '*.so*' \) ! -path '*/python*' -print0 | xargs -0 -P 3 -n 1 bash /tmp/scan1.sh | sort -k7 > /host/log/sse.txt; wc -l /host/log/sse.txt
