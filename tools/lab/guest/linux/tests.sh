#!/bin/bash
# the test program: first the reference of the x87 part (QEMU calculates x87 exactly in software), then the final program with it; also the reference for the short run in the RTL simulator
set -e
mountpoint -q /w/bpd/dev || mount --bind /dev /w/bpd/dev          # (without it /dev/null is a file, and tests of compiler options go wrong)
mkdir -p /w/bpd/src /w/out; cp /host/ku5test.c /w/bpd/src/ku5test.in.c
cat > /w/bpd/src/t.sh <<'EOF'
set -e
cd /src; F="-O2 -march=i686 -Wall -Wno-unused -Wno-misleading-indentation"
gcc $F -o t0 ku5test.in.c -lm; ./t0 -r fpu | tee t0.txt; sed -n 's/^REF_FPU //p' t0.txt > ref_fpu; cat ref_fpu
sed "s/^#define REF_FPU 0$/#define REF_FPU 0x$(cat ref_fpu)/" ku5test.in.c > ku5test.c; gcc $F -o ku5test ku5test.c -lm; strip ku5test; ./ku5test all 16
gcc $F -DNF=150 -DNM=100 -DNI=2000 -DNT=300 -o t1 ku5test.in.c -lm; ./t1 -r fpu | sed -n 's/^REF_FPU //p' > ref_fpu_sim; cat ref_fpu_sim
EOF
chroot /w/bpd bash /src/t.sh; mkdir -p /host/out; cp /w/bpd/src/ref_fpu /w/bpd/src/ref_fpu_sim /host/out/
