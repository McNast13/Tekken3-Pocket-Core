#!/usr/bin/env bash
# Tekken 3 fight profile: MAME trace of part of a fight -> prof (CPU work per game frame and per function) plus GPU
# display-list counts per game frame. usage: [VS=1 P2L=9 HEAVY=450000] tests/perf/run.sh OUTDIR P1R [TSTART [TFRAMES]]
# Writes OUTDIR/frames.txt (prof), OUTDIR/funcs.txt, OUTDIR/gpu.txt (trace_fight.lua GPUSTATS) and a snapshot at TSTART.
set -euo pipefail
out=$1; p1r=$2; t0=${3:-3300}; tn=${4:-300}
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
mkdir -p "$out"; out=$(cd "$out" && pwd)
cc -O2 -o "$out/prof" "$here/prof.c"
rm -rf "$out/nv" "$out/fifo"; cp -R "$root/nvram" "$out/nv"; mkfifo "$out/fifo"
(cd "$out" && ./prof "${HEAVY:-450000}" 1 < fifo > frames.txt) &
sim=$!
GPUSTATS="$out/gpu.txt" TRACE="$out/fifo" P1R=$p1r VS=${VS:-0} P2L=${P2L:-9} SNAPEVERY=${SNAPEVERY:-0} TSTART=$t0 TFRAMES=$tn SNAP=1 \
  mame tekken3 -rompath "$root/roms" -video none -sound none -nothrottle -debug -debugger none -cfg_directory "$out/cfg" \
  -nvram_directory "$out/nv" -snapshot_directory "$out/snap" -autoboot_script "$root/tests/icache/trace_fight.lua" > "$out/mame.log" 2>&1
wait $sim
rm -f "$out/fifo"
