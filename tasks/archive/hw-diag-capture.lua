-- Hardware diagnostic recorder: captures per-frame state during a real recording.
-- User presses keys normally; script dumps raw DI buffer, masks, coords, and
-- injection diagnostics every frame so we can see what actually happens.
--
-- Usage:
--   1. dofile('tasks/hw-diag-capture.lua')
--   2. Press Record in TAS UI, play the game for ~10s, press Stop
--   3. dofile('tasks/hw-diag-dump.lua')   -- dumps captured frames

if _G.__hwDiag and _G.__hwDiag.timer then
  pcall(function() _G.__hwDiag.timer.Enabled = false end)
  pcall(function() _G.__hwDiag.timer.destroy() end)
end

local ts = getAddressSafe("tasState")
local tc = getAddressSafe("tasCoords")

local function getDIBuf()
  local sg = getAddressSafe("Supreme_Game.dll")
  if not sg then return nil end
  local p1 = readInteger(sg + 0x1D5450)
  if not p1 or p1 == 0 then return nil end
  local p2 = readInteger(p1 + 0x530)
  if not p2 or p2 == 0 then return nil end
  return readInteger(p2 + 0x30)
end

local d = {
  frames = {},
  lastCount = -1,
  maxFrames = 900,
  running = true,
  diBuf = getDIBuf(),
  err = nil,
}
_G.__hwDiag = d

d.timer = createTimer(nil)
d.timer.Interval = 1
d.timer.OnTimer = function()
  if not d.running then return end
  local ok, err = pcall(function()
    local mode = readInteger(ts + 0x00) or 0
    if mode ~= 1 then return end

    local count = readInteger(ts + 0x08) or 0
    if count == d.lastCount then return end
    if count > d.maxFrames then
      d.running = false
      d.timer.Enabled = false
      return
    end
    d.lastCount = count

    local buf = d.diBuf
    local diLeft  = buf and (readBytes(buf + 0x3A, 1) or 0) or -1
    local diRight = buf and (readBytes(buf + 0x3B, 1) or 0) or -1
    local diUp    = buf and (readBytes(buf + 0x38, 1) or 0) or -1
    local diDown  = buf and (readBytes(buf + 0x39, 1) or 0) or -1
    local diCtrl  = buf and (readBytes(buf + 0x28, 1) or 0) or -1
    local diShift = buf and (readBytes(buf + 0x24, 1) or 0) or -1

    local wmMask   = readInteger(ts + 0x60) or 0
    local bufMask  = readInteger(ts + 0x84) or 0
    local prevMask = readInteger(ts + 0x18) or 0
    local recMask  = readInteger(ts + 0x50) or 0
    local wmHits   = readInteger(ts + 0xB8) or 0
    local eatHits  = readInteger(ts + 0xBC) or 0
    local c1cDown  = readInteger(ts + 0xC0) or 0
    local c1cUp    = readInteger(ts + 0xC4) or 0
    local injFlag  = readInteger(ts + 0x80) or 0
    local synLatch = readInteger(ts + 0xD4) or 0
    local bufChg   = readInteger(ts + 0xF0) or 0
    local fwmInj   = readInteger(ts + 0xA8) or 0   -- persistent fullwm injection count

    -- Fix: read coords at (count-1)*12, since recorded_count = offset+1
    -- and the cave writes coords at offset*12 before incrementing count.
    local cIdx = count > 0 and (count - 1) or 0
    local x = tc and (readFloat(tc + cIdx * 12) or 0) or 0
    local y = tc and (readFloat(tc + cIdx * 12 + 4) or 0) or 0
    local z = tc and (readFloat(tc + cIdx * 12 + 8) or 0) or 0

    -- Also read input log byte for this frame
    local inputByte = readBytes(ts + 0x100 + cIdx, 1) or 0

    d.frames[#d.frames + 1] = {
      f = count,
      diL = diLeft, diR = diRight, diU = diUp, diD = diDown,
      diC = diCtrl, diS = diShift,
      wm = wmMask, buf = bufMask, prev = prevMask, rec = recMask,
      wmH = wmHits, eat = eatHits,
      c1cD = c1cDown, c1cU = c1cUp,
      inj = injFlag, syn = synLatch, chg = bufChg,
      fwm = fwmInj, inp = inputByte,
      x = x, y = y, z = z,
    }
  end)
  if not ok then
    d.err = tostring(err)
    d.running = false
    d.timer.Enabled = false
  end
end

return string.format("DIAG READY: diBuf=0x%X  frames captured: %d\nNow press Record in TAS UI, play ~10s, press Stop.", d.diBuf or 0, #d.frames)
