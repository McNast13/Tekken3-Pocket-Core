#!/usr/bin/env bash
# Self-test of the simulation VRAM (tests/gpu/vram_sim.sv: the core's PSRAM controller + a chip model).
# usage: tests/gpu/run_vram_sim.sh
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./psram_sim_copy.sh "$work/psx_vram_psram.sv"
nvc --std=2008 --work="$work/work" -a "$work/psx_vram_psram.sv" vram_sim.sv tb_vram_sim.vhd -e tb_vram_sim -r
