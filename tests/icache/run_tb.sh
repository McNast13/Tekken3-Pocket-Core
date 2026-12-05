#!/usr/bin/env bash
# Run the instruction-cache test (tb_icache.vhd + gen_prog.py) on the real cpu.vhd of an assembled core tree.
# usage: tests/icache/run_tb.sh CORE_TREE ALTERA_SIM_LIB 4k|16k [LAT3]
#   CORE_TREE  tools/build_core_tree.py output (with S11_PROBES=...,t3_icache16k for 16k)
#   ALTERA_SIM_LIB folder with altera_mf_components.vhd and altera_mf.vhd (Quartus quartus/eda/sim_lib)
set -euo pipefail
tree=$(cd "$1" && pwd); sim=$(cd "$2" && pwd); size=$3; lat=${4:-12}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
n() { nvc --std=2008 -L "$work" "$@"; }
python3 "$here/gen_prog.py" "$work" > /dev/null
n --work=altera_mf:"$work/altera_mf" -a --relaxed "$sim/altera_mf_components.vhd" "$sim/altera_mf.vhd" > /dev/null 2>&1
(cd "$tree/rtl" && n --work=mem:"$work/mem" -a --relaxed RamMLAB.vhd dpram.vhd SyncRam.vhd SyncRamDual.vhd > /dev/null 2>&1)
tb="$work/tb_icache.vhd"; cp "$here/tb_icache.vhd" "$tb"
if [ "$size" = 4k ]; then sed -i.bak 's/std_logic_vector(9 downto 0)/std_logic_vector(7 downto 0)/; s/addr(13 downto 4)/addr(11 downto 4)/' "$tb"; fi
(cd "$tree/rtl" && n --work="$work/work" -a --relaxed export.vhd dpram.vhd datacache.vhd divider.vhd cpu.vhd "$tb")
n --work="$work/work" -e -gPROG="$work/prog.hex" -gEXPECTED="$work/expected_$size.txt" -gLAT3="$lat" tb_icache
cd "$work" && nvc --std=2008 -H 256m -L "$work" --work="$work/work" -r tb_icache 2>&1 | grep -v "^\s*$" | tail -30
