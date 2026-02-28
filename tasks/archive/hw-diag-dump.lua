-- Dump captured frames from hw-diag-capture.lua
-- Shows per-frame: DI buffer raw bytes, masks, injection state, coordinates

local d = _G.__hwDiag
if not d then return "ERR: no capture data. Run hw-diag-capture.lua first." end

local lines = {}
lines[#lines+1] = string.format("Captured %d frames, err=%s", #d.frames, tostring(d.err))
lines[#lines+1] = ""

-- Header
lines[#lines+1] = "frame | DI:L R U D C S | bufM wmM  recM prevM inp | wmH eat fwm c1D c1U syn | X        Y         Z"
lines[#lines+1] = string.rep("-", 140)

-- Only show frames where something interesting happens (mask changes, key down, etc.)
local prevBuf = -1
local prevWm = -1
local prevRec = -1
local prevFwm = -1
local shown = 0

for i, fr in ipairs(d.frames) do
  local fwm = fr.fwm or 0
  local inp = fr.inp or 0
  local interesting = (i <= 5)                        -- first 5 frames always
    or (fr.buf ~= prevBuf)                            -- buffer mask changed
    or (fr.wm ~= prevWm)                              -- WM mask changed
    or (fr.rec ~= prevRec)                             -- recorded mask changed
    or (fwm ~= prevFwm)                               -- fullwm injection count changed
    or (fr.diL > 0 or fr.diR > 0)                     -- any DI key down
    or (fr.wmH > 0)                                    -- WM hits appeared
    or (fr.f % 100 == 0)                               -- every 100 frames for position

  if interesting or shown < 50 then
    local diStr = string.format("%d %d %d %d %d %d",
      fr.diL, fr.diR, fr.diU, fr.diD, fr.diC, fr.diS)
    lines[#lines+1] = string.format(
      "%5d | %-13s | 0x%02X 0x%02X 0x%02X 0x%02X 0x%02X | %3d %3d %3d %3d %3d %3d | %8.2f %8.2f %8.2f",
      fr.f, diStr,
      fr.buf, fr.wm, fr.rec, fr.prev, inp,
      fr.wmH, fr.eat, fwm, fr.c1cD, fr.c1cU, fr.syn,
      fr.x, fr.y, fr.z)
    shown = shown + 1
    if shown > 200 then
      lines[#lines+1] = "... (truncated at 200 lines)"
      break
    end
  end
  prevBuf = fr.buf
  prevWm = fr.wm
  prevRec = fr.rec
  prevFwm = fwm
end

-- Summary
lines[#lines+1] = ""
lines[#lines+1] = "=== SUMMARY ==="
local maxWmH = 0
local maxEat = 0
local maxFwm = 0
local bufNonZero = 0
local wmNonZero = 0
local inpNonZero = 0
local coordsNonZero = 0
local lastFr = d.frames[#d.frames]
for _, fr in ipairs(d.frames) do
  if fr.wmH > maxWmH then maxWmH = fr.wmH end
  if fr.eat > maxEat then maxEat = fr.eat end
  if (fr.fwm or 0) > maxFwm then maxFwm = fr.fwm or 0 end
  if fr.buf ~= 0 then bufNonZero = bufNonZero + 1 end
  if fr.wm ~= 0 then wmNonZero = wmNonZero + 1 end
  if (fr.inp or 0) ~= 0 then inpNonZero = inpNonZero + 1 end
  if fr.z ~= 0 then coordsNonZero = coordsNonZero + 1 end
end
lines[#lines+1] = string.format(
  "totalFrames=%d  bufNonZero=%d  wmNonZero=%d  inpNonZero=%d  coordsNonZero=%d",
  #d.frames, bufNonZero, wmNonZero, inpNonZero, coordsNonZero)
lines[#lines+1] = string.format(
  "maxWmKeyHits=%d  maxEatHits=%d  maxFullwmInjections=%d",
  maxWmH, maxEat, maxFwm)
if lastFr then
  lines[#lines+1] = string.format("lastFrame=%d  finalPos=(%.2f, %.2f, %.2f)",
    lastFr.f, lastFr.x, lastFr.y, lastFr.z)
end

local result = table.concat(lines, "\n")
_G.__hwDiagDump = result
return result
