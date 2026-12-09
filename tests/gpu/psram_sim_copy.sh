#!/usr/bin/env bash
# Write a copy of pocket/core/memory/psx_vram_psram.sv that nvc's Verilog front end accepts: the sized casts of
# parameters are folded to the constants the simulation uses (FULL_RATE, LATENCY 5, INIT_US 1 in vram_sim.sv).
# usage: psram_sim_copy.sh OUT.sv
set -euo pipefail
src="$(dirname "$0")/../../pocket/core/memory/psx_vram_psram.sv"
sed -e "s/3'(LATENCY)/3'd5/" -e "s/13'(INIT_SLOTS)/13'd49/" -e "s/13'((cur_we ? WR_FIRST : RD_FIRST) - 1)/13'd5/" \
    -e "s/13'(OE_SLOT)/13'd2/" "$src" > "$1"
for c in "3'(LATENCY)" "13'(INIT_SLOTS)" "13'(OE_SLOT)"; do
  if grep -qF "$c" "$1"; then echo "psram_sim_copy: $c not folded" >&2; exit 1; fi
done
