#!/usr/bin/env python3
"""MIPS test program for the instruction cache (tests/icache/tb_icache.vhd runs it on the real cpu.vhd).
usage: gen_prog.py OUTDIR   -> OUTDIR/prog.hex ("aaaaaaaa dddddddd" per word) and OUTDIR/expected_4k.txt / expected_16k.txt
The program stores one result word per check at 0x80000100 + 4n, then 0x00C0FFEE. Checks:
  T1  five functions 4 KB apart (0x80010400 + k*0x1000) called three times: v0 sum = 45 (the testbench counts line fills up to
      this first result store: 16 KB keeps four of the five lines, 4 KB none)
  T2a four functions Gb, one per 16 KB tag bank (0x80020800 + b*0x1000, the same 4 KB line index): 0x100 + b
  T4  G1 called through KSEG1 (uncached) after its code was changed in RAM: 0x201 (uncached fetches see RAM)
  T2b G0..G3 again after the code change, no flush: 16 KB still holds all four old lines (stale 0x100 + b, as a real R3000
      would); 4 KB holds one line per index, so all four refetch (0x200 + b)
  T2c after a 4 KB FlushCache (SR.IsC = 1, store to 0x000..0xFF0 step 16, as the BIOS / game do): 0x200 + b. A flush that
      only cleared one bank would leave banks 1-3 stale here.
  T3  a line entered at word 2 (fills words 2-3), then at word 0 (fills 0-3 with the old valid bits merged): 0x300, 0x55,
      twice
"""
import sys
from pathlib import Path

R = {"zero": 0, "v0": 2, "v1": 3, "t0": 8, "t1": 9, "t2": 10, "s0": 16, "ra": 31}


def i_type(op, rs, rt, imm): return (op << 26) | (rs << 21) | (rt << 16) | (imm & 0xFFFF)
def lui(rt, imm): return i_type(0x0F, 0, R[rt], imm)
def ori(rt, rs, imm): return i_type(0x0D, R[rs], R[rt], imm)
def addiu(rt, rs, imm): return i_type(0x09, R[rs], R[rt], imm)
def sw(rt, off, rs): return i_type(0x2B, R[rs], R[rt], off)
def bne(rs, rt, off): return i_type(0x05, R[rs], R[rt], off)
def jr(rs): return (R[rs] << 21) | 0x08
def jalr(rs): return (R[rs] << 21) | (31 << 11) | 0x09
def jal(a): return (0x03 << 26) | ((a >> 2) & 0x3FFFFFF)
def j(a): return (0x02 << 26) | ((a >> 2) & 0x3FFFFFF)
def mtc0(rt, rd): return (0x10 << 26) | (0x04 << 21) | (R[rt] << 16) | (rd << 11)
NOP = 0

mem = {}


def put(addr, words):
    for k, w in enumerate(words):
        mem[(addr + 4 * k) & 0x1FFFFFFF] = w


def li(r, v): return [lui(r, v >> 16), ori(r, r, v & 0xFFFF)]


# boot ROM (uncached KSEG1): jump to main in KSEG0
MAIN = 0x80001000
put(0xBFC00000, li("t0", MAIN) + [jr("t0"), NOP])
# without the savestate module the CPU starts at PC = ss_in(0) = 0 (KUSEG): the same jump there
put(0x00000000, li("t0", MAIN) + [jr("t0"), NOP])

F = [0x80010400 + k * 0x1000 for k in range(5)]
for k, a in enumerate(F):
    put(a, [addiu("v0", "v0", k + 1), jr("ra"), NOP])
G = [0x80020800 + b * 0x1000 for b in range(4)]
for b, a in enumerate(G):
    put(a, [ori("v0", "zero", 0x100 + b), jr("ra"), NOP])
H = 0x80030000          # w0 ori v1,0x55; w1 nop; w2 (H+8) ori v0,0x300; w3 jr ra; next w0 nop
put(H, [ori("v1", "zero", 0x55), NOP, ori("v0", "zero", 0x300), jr("ra"), NOP])

p = []
def store(r): p.extend([sw(r, 0, "s0"), addiu("s0", "s0", 4)])
def call(a): p.extend([jal(a), NOP])
def call_reg(a): p.extend(li("t1", a) + [jalr("t1"), NOP])

p += li("s0", 0x80000100)
p += [ori("v0", "zero", 0)]
for _ in range(3):
    for a in F:
        call(a)
store("v0")                                   # T1
for a in G:
    call(a); store("v0")                      # T2a
for b, a in enumerate(G):                     # change Gb's first word in RAM to ori v0, 0x200 + b
    p += li("t0", ori("v0", "zero", 0x200 + b)) + li("t1", a) + [sw("t0", 0, "t1")]
call_reg(G[1] - 0x80000000 + 0xA0000000); store("v0")   # T4 (KSEG1)
for a in G:
    call(a); store("v0")                      # T2b
p += li("t0", 0x00010000) + [mtc0("t0", 12), NOP, NOP]  # SR.IsC = 1
p += [ori("t1", "zero", 0), ori("t2", "zero", 0x1000)]
loop = len(p)
p += [sw("zero", 0, "t1"), addiu("t1", "t1", 16), "BNE_LOOP", NOP]
p += [mtc0("zero", 12), NOP, NOP]
for a in G:
    call(a); store("v0")                      # T2c
for _ in range(2):
    call(H + 8); store("v0")                  # T3: enter at word 2
    call(H); store("v0"); store("v1")         # enter at word 0 (falls through into H+8)
p += li("t0", 0x00C0FFEE)
store("t0")
p += ["HALT", NOP]

words = []
for k, x in enumerate(p):
    if x == "BNE_LOOP":
        words.append(bne("t1", "t2", loop - (k + 1)))
    elif x == "HALT":
        words.append(j(MAIN + 4 * k))
    else:
        words.append(x)
put(MAIN, words)

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
with open(out / "prog.hex", "w") as fh:
    for a in sorted(mem):
        fh.write(f"{a:08x} {mem[a]:08x}\n")
common_a = [45] + [0x100 + b for b in range(4)] + [0x201]
tail = [0x200 + b for b in range(4)] + [0x300, 0x300, 0x55] * 2 + [0x00C0FFEE]
(out / "expected_16k.txt").write_text("\n".join(f"{v:08x}" for v in common_a + [0x100 + b for b in range(4)] + tail) + "\n")
(out / "expected_4k.txt").write_text("\n".join(f"{v:08x}" for v in common_a + [0x200 + b for b in range(4)] + tail) + "\n")
print(f"{len(mem)} words, main {len(words)} instructions")
