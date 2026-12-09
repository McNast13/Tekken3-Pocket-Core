-- Record Tekken 3's GPU input for replay in simulation (tests/gpu: how long the core's GPU takes to draw a frame).
-- Run from the repo root:
--   GPU_OUT=$PWD/out GPU_FRAME=2400 mame tekken3 -rompath roms -video none -sound none -nothrottle \
--        -autoboot_script tools/mame/gpu_frame_dump.lua
-- Writes, for frame GPU_FRAME (counted in MAME frames from power-on; GPU_COUNT frames from there, default 1):
--   $GPU_OUT/vram.bin    the GPU's 2 MB VRAM (1024 x 1024 16-bit pixels, little endian) at the end of the frame before
--   $GPU_OUT/stream.txt  everything the GPU receives, in order, one per line:
--                          "1 xxxxxxxx" GP1 write, "0 xxxxxxxx" GP0 word, "D" a DMA channel 2 start (its words follow),
--                          "N n" a linked-list node of n words (n = 0: an empty ordering-table entry; its words follow),
--                          "V" a frame end; GP1 writes from power-on to the frame come first (display setup), marked "P"
-- Without GPU_FRAME it only prints GP0 words and polygon count per frame ($GPU_OUT/frames.txt), to pick a heavy frame.
-- GPU_COIN=frame inserts a coin and presses P1 start from that frame (see gpu_cmds.lua).
local out = os.getenv("GPU_OUT") or "."
local target = tonumber(os.getenv("GPU_FRAME") or "0")
local count = tonumber(os.getenv("GPU_COUNT") or "1")
local coin = tonumber(os.getenv("GPU_COIN") or "0")
local f = 0
local sp, taps = nil, {}
local gp1_pre = {}
local rec = nil
local words, polys = 0, 0
local stats = nil
if target == 0 then stats = io.open(out .. "/frames.txt", "w") end

local function gp0(w)
  words = words + 1
  local op = w >> 24
  if op >= 0x20 and op <= 0x3f then polys = polys + 1 end      -- approximate: parameter words can look like opcodes
  if rec then rec[#rec + 1] = string.format("0 %08x", w) end
end

local function walk_list(addr)
  local n = 0
  while n < 100000 do
    addr = addr & 0x3ffffc
    local hdr = sp:read_u32(addr)
    if rec then rec[#rec + 1] = string.format("N %d", hdr >> 24) end
    for i = 1, hdr >> 24 do gp0(sp:read_u32(addr + 4 * i)) end
    n = n + 1
    local nxt = hdr & 0xffffff
    if (nxt & 0x800000) ~= 0 then break end
    addr = nxt
  end
end

local function dump_vram()
  local idx
  for k, v in pairs(manager.machine.devices[":gpu"].items) do if k:match("/p_vram$") then idx = v end end
  local it = emu.item(idx)
  local fh = io.open(out .. "/vram.bin", "wb")
  local parts = {}
  for i = 0, it.count - 1 do
    local p = it:read(i)
    parts[#parts + 1] = string.char(p & 0xff, (p >> 8) & 0xff)
    if #parts == 4096 then fh:write(table.concat(parts)); parts = {} end
  end
  fh:write(table.concat(parts))
  fh:close()
  print(string.format("vram: %d pixels of %d bytes", it.count, it.size))
end

local function press(name, v)
  for _, port in pairs(manager.machine.ioport.ports) do
    local fld = port.fields[name]
    if fld then fld:set_value(v) end
  end
end

emu.register_frame_done(function()
  f = f + 1
  if f == 1 then
    sp = manager.machine.devices[":maincpu"].spaces["program"]
    taps[1] = sp:install_write_tap(0x1f801810, 0x1f801813, "gp0", function(o, v, m) gp0(v) end)
    taps[2] = sp:install_write_tap(0x1f801814, 0x1f801817, "gp1", function(o, v, m)
      if rec then rec[#rec + 1] = string.format("1 %08x", v)
      else gp1_pre[#gp1_pre + 1] = v end
    end)
    taps[3] = sp:install_write_tap(0x1f8010a8, 0x1f8010ab, "dma2", function(o, v, m)
      if (v & 0x01000000) == 0 or (v & 1) == 0 then return end           -- start bit, RAM -> GPU only
      if rec then rec[#rec + 1] = "D" end
      local madr = sp:read_u32(0x1f8010a0) & 0xffffff
      local sync = (v >> 9) & 3
      if sync == 2 then walk_list(madr)
      else
        local bcr = sp:read_u32(0x1f8010a4)
        local bs, bc = bcr & 0xffff, bcr >> 16
        if bs == 0 then bs = 0x10000 end
        local n = sync == 1 and bs * math.max(1, bc) or bs
        for i = 0, n - 1 do gp0(sp:read_u32((madr + 4 * i) & 0x3ffffc)) end
      end
    end)
  end
  if coin > 0 then
    if f == coin then press("Coin 1", 1) elseif f == coin + 6 then press("Coin 1", 0)
    elseif f == coin + 120 then press("1 Player Start", 1) elseif f == coin + 126 then press("1 Player Start", 0) end
  end
  if stats then stats:write(string.format("%d %d %d\n", f, words, polys)) end
  words, polys = 0, 0
  if target > 0 then
    if f == target - 1 then
      dump_vram()
      rec = {}
      for _, v in ipairs(gp1_pre) do rec[#rec + 1] = string.format("P %08x", v) end
    elseif rec and f >= target then
      rec[#rec + 1] = "V"
      if f == target + count - 1 then
        local fh = io.open(out .. "/stream.txt", "w")
        fh:write(table.concat(rec, "\n"), "\n")
        fh:close()
        print(string.format("stream: %d lines", #rec))
        manager.machine:exit()
      end
    end
  end
end)
