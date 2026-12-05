#!/bin/sh
# FPS overlay test (iverilog): count check + a picture of one field (fps.ppm in the current directory)
set -e
D=$(cd "$(dirname "$0")" && pwd)
iverilog -g2012 -o /tmp/tb_fps.vvp -s tb_fps "$D/../../pocket/core/video/t3_fps_overlay.sv" "$D/tb_fps.sv"
vvp -n /tmp/tb_fps.vvp
