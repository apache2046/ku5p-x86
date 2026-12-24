#!/bin/sh
# snap_build.sh <tag> [PROG]: copy the current RTL into .build/<tag> and run Vivado 2025.2 there, so the
# working tree can keep changing while a build runs. PROG=SYNTH_AREA stops after opt_design.
#   VM=vivado (second colima VM) runs a build in parallel to the default VM (vivado2025).
#   LOG=<name>: log file vivado_<name>.log (several runs of one script side by side).
#   TCL=<file under .build/<tag>/fpga> replaces build_ku5p_pc.tcl; NOSNAP=1 keeps the existing snapshot.
#   SOC_CLK_DIV_F / SOC_CLK_RATE are passed through (VCO = 1500 MHz: 9.375 -> 160 MHz, 9.0 -> 166.667 MHz).
set -e
case "$1" in ""|-*) sed -n "2,6p" "$0"; exit 2;; esac
TAG=$1; P=${2:-}; VM=${VM:-vivado2025}; TCL=${TCL:-build_ku5p_pc.tcl}
TOP=$(cd "$(dirname "$0")/.." && pwd); WS=$(cd "$TOP/.." && pwd); B="$TOP/.build/$TAG"
if [ -z "$NOSNAP" ]; then
  mkdir -p "$B/fpga"
  rsync -a --delete "$TOP/rtl" "$TOP/soc" "$B/"
  rsync -a --exclude 'out*' --exclude reports --exclude .Xil "$TOP/fpga/" "$B/fpga/"
  (cd "$TOP" && git rev-parse HEAD; git -C "$TOP" status --short) > "$B/REV.txt"
fi
colima status -p "$VM" >/dev/null 2>&1 || colima start -p "$VM" --activate=false
docker --context "colima-$VM" run --rm --platform linux/amd64 \
  -e LD_PRELOAD=/lib/x86_64-linux-gnu/libudev.so.1 -e PROG="$P" \
  ${SOC_CLK_DIV_F:+-e SOC_CLK_DIV_F} ${SOC_CLK_RATE:+-e SOC_CLK_RATE} ${PLACE_DIR:+-e PLACE_DIR} ${THREADS:+-e THREADS} ${OVER:+-e OVER} ${IN_DCP:+-e IN_DCP} \
  -v "$WS/vivado2025_opt:/opt/Xilinx:ro" -v "$WS:/work" -w "/work/$(basename "$TOP")/.build/$TAG/fpga" \
  vivado-ubuntu22:amd64 \
  bash -lc 'source /opt/Xilinx/2025.2/Vivado/settings64.sh && exec vivado -mode batch -nojournal -nolog -source "$1"' bash "$TCL" \
  > "$B/vivado_${LOG:-${TCL%.tcl}}.log" 2>&1
echo "exit $?" >> "$B/vivado_${LOG:-${TCL%.tcl}}.log"
