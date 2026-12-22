#!/bin/sh
# snap_build.sh <tag> [PROG]: copy the current RTL into .build/<tag> and run Vivado 2025.2 there, so the
# working tree can keep changing while a build runs. PROG=SYNTH_AREA stops after opt_design.
set -e
TAG=$1; P=${2:-}
TOP=$(cd "$(dirname "$0")/.." && pwd); WS=$(cd "$TOP/.." && pwd); B="$TOP/.build/$TAG"
mkdir -p "$B/fpga"
rsync -a --delete "$TOP/rtl" "$TOP/soc" "$B/"
rsync -a --exclude 'out*' --exclude reports --exclude .Xil "$TOP/fpga/" "$B/fpga/"
(cd "$TOP" && git rev-parse HEAD; git -C "$TOP" status --short) > "$B/REV.txt"
cd "$WS"
PROG="$P" ./vivado2025_docker/run_vivado_2025.sh batch "$(basename "$TOP")/.build/$TAG/fpga/build_ku5p_pc.tcl" > "$B/vivado.log" 2>&1
echo "exit $?" >> "$B/vivado.log"
