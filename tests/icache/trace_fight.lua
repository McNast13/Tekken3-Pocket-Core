-- Start a 1-player Tekken 3 fight and write a full main-CPU trace (no loop folding) of part of it, for tests/icache/icsim.
-- Run from the repo root (see run.sh):
--   TRACE=/path/fifo P1R=2 TSTART=3300 TFRAMES=300 mame tekken3 -rompath roms -video none -sound none -nothrottle \
--        -debug -debugger none -nvram_directory <copy of nvram> -autoboot_script tests/icache/trace_fight.lua
-- P1R = Right presses on the select screen (0 Xiaoyu, 2 Nina, 7 King, ...); the CPU picks the opponent (it varies between
-- runs: Hwoarang or Yoshimitsu seen; check the snapshot). Coin at frame 2400, Start 2520, select from 2700, then pseudo-random P1 inputs
-- (fixed seed) so the fighters move. SNAP=1 saves a snapshot at TSTART (needs -snapshot_directory).
-- VS=1: 2-player game so the opponent is fixed: a second coin, P2 Start at 2600, P2 moves Left P2L times (P2 starts on Jin;
-- 9 = Xiaoyu) and picks with Button 1; P2 then stands still. SNAPEVERY=n saves a snapshot every n frames from 2400.
-- No TRACE: GPU statistics only (much faster; for screening fights and stages).
-- GPUSTATS=file: during the trace, one line per GPU display list sent by DMA (one per game frame) and per MAME frame end:
--   "L mameframe words tris quads textured gouraud rects lines area semi_area" / "F mameframe"; commands are parsed by their length.
local trace = os.getenv("TRACE")
local p1r = tonumber(os.getenv("P1R") or "0")
local t0 = tonumber(os.getenv("TSTART") or "3300")
local tn = tonumber(os.getenv("TFRAMES") or "300")
local snap = os.getenv("SNAP") == "1"
local f, d = 0, nil
local fl = {}
local seq = {}
local function at(fr, name, v) seq[fr] = seq[fr] or {}; table.insert(seq[fr], {name, v}) end
at(2400, "coin", 1); at(2406, "coin", 0); at(2520, "start", 1); at(2526, "start", 0)
local vs = os.getenv("VS") == "1"
local p2l = tonumber(os.getenv("P2L") or "9")
local snapevery = tonumber(os.getenv("SNAPEVERY") or "0")
if vs then
  at(2440, "coin", 1); at(2446, "coin", 0); at(2600, "start2", 1); at(2606, "start2", 0)
  local t2 = 2780
  for i = 1, p2l do at(t2, "left2", 1); at(t2 + 6, "left2", 0); t2 = t2 + 20 end
  at(t2 + 20, "b12", 1); at(t2 + 26, "b12", 0)
end
local t = 2700
for i = 1, p1r do at(t, "right", 1); at(t + 6, "right", 0); t = t + 20 end
at(t + 20, "b1", 1); at(t + 26, "b1", 0)
local mash0 = t + 60
local rng = 12345
local names = {"left", "right", "up", "down", "b1", "b2", "b3", "b4"}
-- MOVES="keys:frames,..." replaces the random P1 inputs with a looped script; keys are names joined by "+"
-- (left right up down b1..b4; MAME Buttons 1-4 = Tekken 3's LP RP LK RK; "_" = nothing held), e.g. "b3:3,_:3,b4:3,_:3".
local moves, mi, mnext = nil, 1, 0
if os.getenv("MOVES") then
  moves = {}
  for tok in os.getenv("MOVES"):gmatch("[^,]+") do
    local k, n = tok:match("^([^:]+):(%d+)$")
    local st = {keys = {}, len = tonumber(n)}
    if k ~= "_" then for key in k:gmatch("[^+]+") do table.insert(st.keys, key) end end
    table.insert(moves, st)
  end
end
local gpustats = os.getenv("GPUSTATS")
local gfh, sp = nil, nil
local function sx(v) v = v & 0x7ff; if v >= 0x400 then v = v - 0x800 end; return v end
local function tri_area(x0, y0, x1, y1, x2, y2) return math.abs((x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)) / 2 end
local function parse_list(addr)
  -- walk the DMA linked list, parse GP0 commands across node boundaries; area = pixels covered (before clipping)
  local st = {words = 0, tris = 0, quads = 0, tex = 0, gour = 0, rects = 0, lines = 0, area = 0, semi = 0}
  local cmd, need, n = nil, 0, 0
  local function finish(c)
    local op = c[1] >> 24
    if op >= 0x20 and op <= 0x3f then
      local v = (op & 8) ~= 0 and 4 or 3
      local tx = (op & 4) ~= 0; local g = (op & 0x10) ~= 0
      local xs, ys, k = {}, {}, 2
      for i = 1, v do
        if g and i > 1 then k = k + 1 end
        xs[i] = sx(c[k]); ys[i] = sx(c[k] >> 16); k = k + 1
        if tx then k = k + 1 end
      end
      local a = tri_area(xs[1], ys[1], xs[2], ys[2], xs[3], ys[3])
      if v == 4 then a = a + tri_area(xs[2], ys[2], xs[3], ys[3], xs[4], ys[4]) end
      st.area = st.area + a
      if (op & 2) ~= 0 then st.semi = st.semi + a end
    elseif op >= 0x60 and op <= 0x7f then
      local sz = (op >> 3) & 3
      if sz == 0 then local w = c[#c]; st.area = st.area + (w & 0x3ff) * ((w >> 16) & 0x1ff)
      else local s = ({1, 8, 16})[sz]; st.area = st.area + s * s end
    elseif op == 0x02 then local w = c[3]; st.area = st.area + (w & 0x3ff) * ((w >> 16) & 0x1ff)
    end
  end
  while n < 200000 do
    addr = addr & 0x3ffffc
    local hdr = sp:read_u32(addr)
    for i = 1, hdr >> 24 do
      local w = sp:read_u32(addr + 4 * i)
      st.words = st.words + 1
      if need > 0 then
        cmd[#cmd + 1] = w; need = need - 1
        if need == 0 then finish(cmd) end
      else
        local op = w >> 24
        cmd = {w}
        if op >= 0x20 and op <= 0x3f then
          local v = (op & 8) ~= 0 and 4 or 3
          local tx = (op & 4) ~= 0; local g = (op & 0x10) ~= 0
          if v == 4 then st.quads = st.quads + 1 else st.tris = st.tris + 1 end
          if tx then st.tex = st.tex + 1 end
          if g then st.gour = st.gour + 1 end
          need = v + (tx and v or 0) + (g and v - 1 or 0)
        elseif op >= 0x40 and op <= 0x5f then
          st.lines = st.lines + 1
          need = (op & 0x10) ~= 0 and 3 or 2          -- polylines are rare: treated as single lines
        elseif op >= 0x60 and op <= 0x7f then
          st.rects = st.rects + 1
          need = 1 + ((op & 0x18) == 0 and 1 or 0) + ((op & 4) ~= 0 and 1 or 0)
        elseif op == 0x02 then need = 2
        elseif op >= 0x80 and op <= 0x9f then need = 3
        elseif op >= 0xa0 and op <= 0xdf then need = 2   -- image transfers: data words not followed
        end
        if need == 0 then finish(cmd) end
      end
    end
    n = n + 1
    local nxt = hdr & 0xffffff
    if (nxt & 0x800000) ~= 0 then break end
    addr = nxt
  end
  return st
end
local tracing = false
local gtap = nil
emu.register_frame_done(function()
  f = f + 1
  if f == 1 then
    d = manager.machine.debugger
    local function field(port, name) return manager.machine.ioport.ports[port].fields[name] end
    fl.coin = field(":JVS_COIN1", "Coin 1"); fl.start = field(":JVS_PLAYER1", "1 Player Start")
    fl.left = field(":JVS_PLAYER1", "P1 Left"); fl.right = field(":JVS_PLAYER1", "P1 Right")
    fl.up = field(":JVS_PLAYER1", "P1 Up"); fl.down = field(":JVS_PLAYER1", "P1 Down")
    for i = 1, 4 do fl["b" .. i] = field(":JVS_PLAYER1", "P1 Button " .. i) end
    fl.start2 = field(":JVS_PLAYER2", "2 Players Start"); fl.left2 = field(":JVS_PLAYER2", "P2 Left")
    fl.b12 = field(":JVS_PLAYER2", "P2 Button 1")
    d:command("focus maincpu"); d:command("go")
    if gpustats then
      gfh = io.open(gpustats, "w")
      sp = manager.machine.devices[":maincpu"].spaces["program"]
      gtap = sp:install_write_tap(0x1f8010a8, 0x1f8010ab, "dma2", function(o, v, m)
        if not tracing or (v & 0x01000000) == 0 or (v & 1) == 0 or ((v >> 9) & 3) ~= 2 then return end
        local s = parse_list(sp:read_u32(0x1f8010a0) & 0xffffff)
        gfh:write(string.format("L %d %d %d %d %d %d %d %d %d %d\n", f, s.words, s.tris, s.quads, s.tex, s.gour, s.rects, s.lines, math.floor(s.area), math.floor(s.semi)))
      end)
    end
  end
  if gfh and tracing then gfh:write(string.format("F %d\n", f)) end
  if seq[f] then for _, e in ipairs(seq[f]) do fl[e[1]]:set_value(e[2]) end end
  if moves and f >= mash0 then
    if f >= mnext then
      for _, n in ipairs(names) do fl[n]:set_value(0) end
      local st = moves[mi]
      for _, n in ipairs(st.keys) do fl[n]:set_value(1) end
      mnext = f + st.len; mi = mi % #moves + 1
    end
  elseif f >= mash0 and f % 8 == 0 then
    for _, n in ipairs(names) do fl[n]:set_value(0) end
    rng = (rng * 1103515245 + 12345) % 2147483648
    fl[names[(rng >> 8) % 8 + 1]]:set_value(1)
    if (rng >> 16) % 3 == 0 then fl[names[(rng >> 20) % 4 + 5]]:set_value(1) end
  end
  if snapevery > 0 and f >= 2400 and f % snapevery == 0 then manager.machine.video:snapshot() end
  if f == t0 then
    if snap then manager.machine.video:snapshot() end
    if trace then d:command("trace " .. trace .. ",maincpu,noloop"); d:command("go") end
    tracing = true
  end
  if f == t0 + tn then if trace then d:command("trace off") end; if gfh then gfh:close() end; manager.machine:exit() end
end)
