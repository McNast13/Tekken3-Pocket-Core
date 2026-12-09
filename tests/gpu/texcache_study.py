#!/usr/bin/env python3
"""Texture cache study: replay a texel lookup log (run_gpuframe.sh with TEXLOG=1) through cache shapes and count misses.
usage: texcache_study.py texlog.txt
The core's cache (gpu_pixelpipeline.vhd): 256 words of 64 bits, direct mapped; index = texture address bits 16:11 (V low
six bits) & 4:3 (the word within an aligned 32-byte line) for 4/8-bit textures, 15:11 & 5:3 for 15-bit; with
t3_texburst a miss fills the whole 32-byte line. Invalidations (texture page changes, uploads) are not in the log, so the
counts are a lower bound for every shape alike; compare shapes with each other, and the "core" row with the simulated
miss count to see how much the invalidations add.
"""
import sys


def load(path):
    out = []
    for line in open(path):
        a, m = line.split()
        out.append((int(a, 16), int(m, 2)))
    return out


def run(log, rows_log2, ways, line_words):
    """The cache holds, per set (V mod 2^rows_log2), `ways` aligned lines of line_words 64-bit words (LRU); a miss fills
    one line. The core: rows_log2 6, ways 1, line_words 4 (with t3_texburst; without it each word is its own fill)."""
    sets = {}
    misses = 0
    shift = {4: 5, 8: 6}[line_words]                     # byte address bits inside a line
    for a, mode in log:
        v = (a >> 11) & 0x3FF
        x_line = (a & 0x7FF) >> shift
        key = (v >> rows_log2, x_line, mode >> 1)
        s = sets.setdefault(v & ((1 << rows_log2) - 1), [])
        if key in s:
            if s[0] != key:
                s.remove(key)
                s.insert(0, key)
        else:
            misses += 1
            s.insert(0, key)
            del s[ways:]
    return misses


log = load(sys.argv[1])
print(f"{len(log)} texel lookups")
print("shape (V rows x line) ways  misses")
for rows_log2, ways, line_words in [(6, 1, 4), (6, 2, 4), (7, 1, 4), (7, 2, 4), (8, 1, 4), (6, 1, 8), (6, 4, 4), (5, 2, 4)]:
    size_kb = (1 << rows_log2) * ways * 32 // 1024
    print(f"{1 << rows_log2:4d} x {line_words * 8:2d} B   {ways}    {run(log, rows_log2, ways, line_words):7d}   ({size_kb} KB)")
