#!/usr/bin/env bash
# Replay a captured Tekken 3 frame through the core's GPU and the Pocket VRAM (controller + chip model) and time it.
# usage: tests/gpu/run_gpuframe.sh CORE_TREE ALTERA_SIM_LIB CAPTURE_DIR [FEED [NODE_LAT]]
#   CORE_TREE      an assembled core tree (tools/build_core_tree.py, release S11_PROBES/S11_SKIP for the shipped GPU)
#   ALTERA_SIM_LIB a folder holding altera_mf_components.vhd and altera_mf.vhd (Quartus: quartus/eda/sim_lib)
#   CAPTURE_DIR    stream.txt + vram.bin from tools/mame/gpu_frame_dump.lua
#   FEED 0 ideal GP0 feed, 1 (default) node by node as the core's DMA; NODE_LAT clk1x per node (default 16)
# WORK=dir keeps the compiled design there (reused when the tree has not changed: delete it after changing the tree).
# TEXLOG=1 writes texlog.txt in the run folder: one line per texel lookup ("<texture address hex> <drawMode bits 8:7>"),
#   for cache studies (tests/gpu/texcache_study.py); use its own WORK folder (it compiles a patched pixel pipeline).
set -euo pipefail
tree=$(cd "$1" && pwd); sim=$(cd "$2" && pwd); capdir=$(cd "$3" && pwd)
feed=${4:-1}; lat=${5:-16}
here=$(cd "$(dirname "$0")" && pwd)
work=${WORK:-}
if [ -z "$work" ]; then work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; fi
mkdir -p "$work"; work=$(cd "$work" && pwd)
n() { nvc --std=2008 -L "$work" "$@"; }
python3 "$here/gen_tb_gpuframe.py" "$tree" "$capdir" "$work/run"
if [ ! -d "$work/work" ]; then
  n --work=altera_mf:"$work/altera_mf" -a --relaxed "$sim/altera_mf_components.vhd" "$sim/altera_mf.vhd"
  (cd "$tree/rtl" && n --work=mem:"$work/mem" -a --relaxed RamMLAB.vhd SyncFifo.vhd SyncFifoFallThrough.vhd \
     SyncFifoFallThroughMLAB.vhd SyncRam.vhd SyncRamDual.vhd SyncRamDualNotPow2.vhd SyncRamDualByteEnable.vhd dpram.vhd)
  # simulation-only copies (see run_gp1cancel.sh: the shared divider record ports need a 'Z' default in nvc)
  for f in gpu_poly.vhd gpu_line.vhd; do
    sed "s/: inout div_type;/: inout div_type := ('Z', 'Z', (others => 'Z'), (others => 'Z'), (others => 'Z'), (others => 'Z'));/" \
      "$tree/rtl/$f" > "$work/$f"
  done
  if [ "${TEXLOG:-0}" = 1 ]; then
    # the texel address array has a type local to the architecture: copy element 0 into a plain signal for the testbench
    python3 - "$tree/rtl/gpu_pixelpipeline.vhd" "$work/gpu_pixelpipeline.vhd" <<'PY'
import sys
t = open(sys.argv[1]).read()
a = "   signal state : tState := IDLE;\n"
assert t.count(a) == 1
t = t.replace(a, a + "   signal dbg_texaddr0 : unsigned(20 downto 0);\n   signal dbg_lookup : std_logic;\n")
b = "   pipeline_busy <= "
assert t.count(b) == 1
t = t.replace(b, "   dbg_texaddr0 <= stage0_textaddr(0);\n"
                 "   dbg_lookup <= stage0_valid and stage0_texture and not pipeline_stall;\n" + b)
open(sys.argv[2], "w").write(t)
PY
  fi
  files=""
  for f in dpram.vhd psx_gpu_recip_unit.vhd divider.vhd gpu_divider2.vhd pGPU.vhd mul32u.vhd mul9s.vhd gpu_fillVram.vhd gpu_cpu2vram.vhd \
           gpu_vram2vram.vhd gpu_vram2cpu.vhd gpu_line.vhd gpu_rect.vhd gpu_poly.vhd gpu_pixelpipeline.vhd gpu_overlay.vhd \
           gpu_dither.vhd gpu_videoout_async.vhd gpu_videoout_sync.vhd gpu_crosshair.vhd justifier_sensor.vhd gpu_videoout.vhd \
           gpu.vhd; do
    if [ -f "$work/$f" ]; then files="$files $work/$f"; elif [ -f "$tree/rtl/$f" ]; then files="$files $tree/rtl/$f"; fi
  done
  "$here/psram_sim_copy.sh" "$work/psx_vram_psram.sv"
  n --work="$work/work" -a --relaxed $files "$work/psx_vram_psram.sv" "$here/vram_sim.sv"
fi
n --work="$work/work" -a --relaxed "$work/run/tb_gpuframe.vhd"
n --work="$work/work" -e -gFEED="$feed" -gNODE_LAT="$lat" -gTEXLOG="${TEXLOG:-0}" tb_gpuframe
cd "$work/run" && nvc --std=2008 -L "$work" --work="$work/work" -r tb_gpuframe 2>&1 | grep -v "^\s*Process\|^\s*Procedure\|^\s*$"
