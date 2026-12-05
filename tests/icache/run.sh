#!/usr/bin/env bash
# Instruction-cache study: trace part of a MAME Tekken 3 fight into icsim (through a FIFO, no trace file on disk).
# usage: [VS=1 P2L=9 SNAPEVERY=n] tests/icache/run.sh OUTDIR P1R [TSTART [TFRAMES]]     (run from the repo root; needs mame, cc, roms/tekken3.zip, nvram/)
# Writes OUTDIR/frames.txt (per game frame: instructions, uncached fetches, fills and words per cache) and OUTDIR/summary.txt.
set -euo pipefail
out=$1; p1r=$2; t0=${3:-3300}; tn=${4:-300}
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
mkdir -p "$out"; out=$(cd "$out" && pwd)
cc -O2 -o "$out/icsim" "$here/icsim.c"
rm -rf "$out/nv" "$out/fifo"; cp -R "$root/nvram" "$out/nv"; mkfifo "$out/fifo"
"$out/icsim" 1 < "$out/fifo" > "$out/frames.txt" 2> "$out/summary.txt" &
sim=$!
TRACE="$out/fifo" P1R=$p1r VS=${VS:-0} P2L=${P2L:-9} SNAPEVERY=${SNAPEVERY:-0} TSTART=$t0 TFRAMES=$tn SNAP=1 mame tekken3 -rompath "$root/roms" -video none -sound none \
  -nothrottle -debug -debugger none -cfg_directory "$out/cfg" -nvram_directory "$out/nv" -snapshot_directory "$out/snap" \
  -autoboot_script "$here/trace_fight.lua" > "$out/mame.log" 2>&1
wait $sim
rm -f "$out/fifo"
cat "$out/summary.txt"
