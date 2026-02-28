-- _drift_test.lua: State-restore play-play drift test
-- Tests whether two playbacks from identical starting state produce identical coords
local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local sg = getAddress("Supreme_Game.dll")
local hwnd = 3213422
local MAX = 900

-- Verify recording exists
local recCount = readInteger(tasAddr + 0x08)
if recCount < MAX then
  return "ERROR: recCount=" .. recCount .. " < " .. MAX
end

local function doPlayback(restorePlayer, restoreReplay, restoreDt)
  -- F5 restart
  sendMessage(hwnd, 0x100, 0x74, 0)
  sleep(50)
  sendMessage(hwnd, 0x101, 0x74, 0)
  sleep(3000)

  -- Pause
  pause()
  sleep(200)

  local replay = readInteger(replCap)
  local player = readInteger(replay + 0x84)

  if restorePlayer then
    -- Restore player state
    for off = 0x0C, #restorePlayer do
      if restorePlayer[off] then
        writeBytes(player + off, restorePlayer[off])
      end
    end
    -- Restore replay state (skip pointers)
    if restoreReplay then
      for off = 0x0C, #restoreReplay do
        if restoreReplay[off] then
          writeBytes(replay + off, restoreReplay[off])
        end
      end
    end
    -- Restore dt
    if restoreDt then
      writeInteger(sg + 0x1D52B8, restoreDt)
      writeInteger(sg + 0x1D5320, restoreDt)
    end
  end

  -- Capture state for later restoration
  local pState = {}
  for off = 0, 0x7FF do
    pState[off] = readBytes(player + off, 1)
  end
  local rState = {}
  for off = 0, 0xFF do
    rState[off] = readBytes(replay + off, 1)
  end
  local dt = readInteger(sg + 0x1D52B8)

  -- Setup playback
  writeInteger(tasAddr + 0x38, -1)
  writeInteger(tasAddr + 0x44, -1)
  writeInteger(tasAddr + 0x48, 0)
  for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end
  writeInteger(tasAddr, 2)  -- PLAY mode

  -- Resume
  unpause()

  -- Wait for coordinates to appear
  local w = 0
  while w < 5000 do
    if readFloat(playCoords + 8) ~= 0 then break end
    sleep(50); w = w + 50
  end

  -- Wait for completion
  local t = 0
  while true do
    local idx = readInteger(tasAddr + 0x0C)
    if idx and idx >= MAX - 2 then break end
    sleep(50); t = t + 50
    if t > 30000 then break end
  end
  writeInteger(tasAddr, 0)
  sleep(100)

  -- Collect Z values
  local zvals = {}
  for i = 0, MAX - 1 do
    zvals[i] = readFloat(playCoords + i * 12 + 8)
  end

  return zvals, pState, rState, dt
end

-- PLAY 1: no restore (fresh restart)
local z1, pState, rState, dt = doPlayback(nil, nil, nil)

-- PLAY 2: restore golden state from play 1
local z2 = doPlayback(pState, rState, dt)

-- PLAY 3: restore golden state again
local z3 = doPlayback(pState, rState, dt)

-- Compare
local maxD12 = 0
local maxD13 = 0
local maxD23 = 0
local maxRel12 = 0
local maxRel23 = 0

local off12 = (z2[0] or 0) - (z1[0] or 0)
local off23 = (z3[0] or 0) - (z2[0] or 0)

for i = 0, MAX - 1 do
  if z1[i] and z2[i] and z3[i] and z1[i] ~= 0 and z2[i] ~= 0 and z3[i] ~= 0 then
    local d12 = math.abs(z2[i] - z1[i])
    local d13 = math.abs(z3[i] - z1[i])
    local d23 = math.abs(z3[i] - z2[i])
    if d12 > maxD12 then maxD12 = d12 end
    if d13 > maxD13 then maxD13 = d13 end
    if d23 > maxD23 then maxD23 = d23 end

    local rel12 = math.abs((z2[i] - z1[i]) - off12)
    local rel23 = math.abs((z3[i] - z2[i]) - off23)
    if rel12 > maxRel12 then maxRel12 = rel12 end
    if rel23 > maxRel23 then maxRel23 = rel23 end
  end
end

return string.format(
  "P1 vs P2: maxAbs=%.9f maxRel=%.9f initOff=%.6f\n" ..
  "P2 vs P3: maxAbs=%.9f maxRel=%.9f initOff=%.6f\n" ..
  "P1 vs P3: maxAbs=%.9f\n" ..
  "z1[0]=%.6f z2[0]=%.6f z3[0]=%.6f",
  maxD12, maxRel12, off12,
  maxD23, maxRel23, off23,
  maxD13,
  z1[0] or 0, z2[0] or 0, z3[0] or 0)
