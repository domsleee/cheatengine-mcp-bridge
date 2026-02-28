-- _synthetic_test.lua: Synthetic REC/PLAY drift test for v26022708
-- Tests fixed tick count (Cave 5) WITHOUT poslock
local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 900

-- Check replay pointer is valid
local replay = readInteger(replCap)
if not replay or replay == 0 then return "ERROR: replayCapture is null (not in race?)" end
local player = readInteger(replay + 0x84)
if not player or player == 0 then return "ERROR: player pointer is null" end

-- Zero everything
-- Zero tasState header (0x00-0xFF) but preserve function pointers at 0x500+
-- Offsets 0x100+ are the input log (zeroed by input injection below)
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

-- Configure for mode 6 (pure buffer write), NO poslock
writeInteger(tasAddr + 0x30, 6)       -- injectMode = 6
writeInteger(tasAddr + 0x04, -1)      -- recStartFrame latched
writeInteger(tasAddr + 0x40, -1)      -- rec dedup
writeInteger(tasAddr + 0x44, -1)      -- play dedup
writeInteger(tasAddr + 0x508, 0)      -- poslock OFF

-- START RECORDING
writeInteger(tasAddr, 1)

-- Wait for recording to fill
local t = 0
while true do
  local idx = readInteger(tasAddr + 0x08)
  if idx and idx >= MAX then break end
  sleep(10); t = t + 10
  if t > 60000 then break end
end

writeInteger(tasAddr, 0)
sleep(100)

-- Check recording
local recCount = readInteger(tasAddr + 0x08)
local z0 = readFloat(coordsAddr + 8)
local z899 = readFloat(coordsAddr + 899 * 12 + 8)

-- Save recorded Z
local recZ = {}
for i = 0, MAX - 1 do recZ[i] = readFloat(coordsAddr + i * 12 + 8) end

local results = {}
results[#results+1] = string.format("REC: count=%d z0=%.3f z899=%.3f travel=%.3f",
  recCount, z0, z899, z899 - z0)

-- Now inject synthetic input: LEFT/RIGHT alternation
local edges = {
  {100, 0x01}, {150, 0x00},
  {300, 0x02}, {350, 0x00},
  {500, 0x01}, {550, 0x00},
  {700, 0x02}, {750, 0x00},
}
local mask = 0
local ei = 1
for i = 0, MAX - 1 do
  while ei <= #edges and i >= edges[ei][1] do
    mask = edges[ei][2]; ei = ei + 1
  end
  writeBytes(tasAddr + 0x100 + i, mask)
end

-- Count transitions and input frames
local nz = 0; local trans = 0; local prevM = 0
for i = 0, MAX - 1 do
  local m = readBytes(tasAddr + 0x100 + i, 1) or 0
  if m ~= 0 then nz = nz + 1 end
  if m ~= prevM then trans = trans + 1; prevM = m end
end
results[#results+1] = string.format("INPUT: nz=%d trans=%d", nz, trans)

-- PLAYBACK (no poslock)
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x0C, 0)             -- reset playback index
writeInteger(tasAddr + 0x18, 0)             -- reset prev_mask
writeInteger(tasAddr + 0x38, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)   -- NO poslock
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr, 2)

-- Wait for playback completion
t = 0
while true do
  local idx = readInteger(tasAddr + 0x0C)
  if idx and idx >= MAX - 2 then break end
  sleep(10); t = t + 10
  if t > 60000 then break end
end

local finalIdx = readInteger(tasAddr + 0x0C)
writeInteger(tasAddr, 0)
sleep(100)

-- Calculate drift
local pz0 = readFloat(playCoords + 8)
local initOff = pz0 - recZ[0]
local maxAbs = 0
local maxRel = 0
local playZlast = 0
local firstDriftFrame = -1
for i = 0, MAX - 1 do
  local pz = readFloat(playCoords + i * 12 + 8)
  if recZ[i] ~= 0 and pz ~= 0 then
    local d = math.abs(pz - recZ[i])
    if d > maxAbs then maxAbs = d end
    local rel = math.abs((pz - recZ[i]) - initOff)
    if rel > maxRel then maxRel = rel end
    if firstDriftFrame == -1 and rel > 0.001 then firstDriftFrame = i end
    playZlast = pz
  end
end

results[#results+1] = string.format("PLAY: maxDrift=%.9f maxRel=%.6f initOff=%.3f travel=%.1f idx=%d firstDrift@%d",
  maxAbs, maxRel, initOff, playZlast - pz0, finalIdx, firstDriftFrame)

-- Second playback trial
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x0C, 0)             -- reset playback index
writeInteger(tasAddr + 0x18, 0)             -- reset prev_mask
writeInteger(tasAddr + 0x38, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr, 2)

t = 0
while true do
  local idx = readInteger(tasAddr + 0x0C)
  if idx and idx >= MAX - 2 then break end
  sleep(10); t = t + 10
  if t > 60000 then break end
end

local finalIdx2 = readInteger(tasAddr + 0x0C)
writeInteger(tasAddr, 0)
sleep(100)

pz0 = readFloat(playCoords + 8)
initOff = pz0 - recZ[0]
maxAbs = 0; maxRel = 0; playZlast = 0; firstDriftFrame = -1
for i = 0, MAX - 1 do
  local pz = readFloat(playCoords + i * 12 + 8)
  if recZ[i] ~= 0 and pz ~= 0 then
    local d = math.abs(pz - recZ[i])
    if d > maxAbs then maxAbs = d end
    local rel = math.abs((pz - recZ[i]) - initOff)
    if rel > maxRel then maxRel = rel end
    if firstDriftFrame == -1 and rel > 0.001 then firstDriftFrame = i end
    playZlast = pz
  end
end

results[#results+1] = string.format("PLAY2: maxDrift=%.9f maxRel=%.6f initOff=%.3f travel=%.1f idx=%d firstDrift@%d",
  maxAbs, maxRel, initOff, playZlast - pz0, finalIdx2, firstDriftFrame)

return table.concat(results, "\n")
