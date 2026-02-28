-- _poslock_test.lua: Record with Pico, play back with position lock
-- Tests that position-locked playback achieves zero drift
local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local hwnd = 3213422
local MAX = 900
local results = {}

-- Load Pico
local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
pico.open(6)

-- Bring game to foreground
os.execute('powershell -NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_game.ps1" > NUL 2>&1')
sleep(500)

-- ======== PHASE 1: RECORDING ========
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end

writeInteger(tasAddr + 0x30, 6)       -- injectMode = 6
writeInteger(tasAddr + 0x04, -1)      -- recStartFrame
writeInteger(tasAddr + 0x40, -1)      -- rec dedup
writeInteger(tasAddr + 0x44, -1)      -- play dedup
writeInteger(tasAddr + 0x508, 0)      -- position lock OFF during recording

-- F5 restart
sendMessage(hwnd, 0x100, 0x74, 0)
sleep(50)
sendMessage(hwnd, 0x101, 0x74, 0)
sleep(3000)

-- Re-foreground for Pico
os.execute('powershell -NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_game.ps1" > NUL 2>&1')
sleep(500)

-- Start recording
writeInteger(tasAddr, 1)

-- Edge schedule
local edges = {
  {100, 0x01}, {150, 0x00},
  {300, 0x02}, {350, 0x00},
  {500, 0x01}, {550, 0x00},
  {700, 0x02}, {750, 0x00},
}
local ei = 1
while true do
  local f = readInteger(tasAddr + 0x08)
  if f >= MAX then break end
  while ei <= #edges and f >= edges[ei][1] do
    pico.send(edges[ei][2])
    ei = ei + 1
  end
  sleep(5)
end
pico.send(0x00)
writeInteger(tasAddr, 0)
sleep(100)

-- Verify recording
local nz = 0
for i = 0, MAX - 1 do
  if (readBytes(tasAddr + 0x100 + i, 1) or 0) ~= 0 then nz = nz + 1 end
end
local recZ0 = readFloat(coordsAddr + 8)
local recZ899 = readFloat(coordsAddr + 899 * 12 + 8)
results[#results+1] = string.format("REC: nz=%d z0=%.6f z899=%.6f", nz, recZ0, recZ899)

-- ======== PHASE 2: PLAYBACK WITHOUT POSITION LOCK ========
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x38, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)      -- position lock OFF
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

sendMessage(hwnd, 0x100, 0x74, 0)
sleep(50)
sendMessage(hwnd, 0x101, 0x74, 0)
sleep(3000)

writeInteger(tasAddr, 2)
local w = 0
while w < 5000 do
  if readFloat(playCoords + 8) ~= 0 then break end
  sleep(50); w = w + 50
end
local t = 0
while true do
  local idx = readInteger(tasAddr + 0x0C)
  if idx and idx >= MAX - 2 then break end
  sleep(50); t = t + 50
  if t > 30000 then break end
end
writeInteger(tasAddr, 0)
sleep(100)

-- Measure drift without poslock
local maxD_nolock = 0
for i = 0, MAX - 1 do
  local rz = readFloat(coordsAddr + i * 12 + 8)
  local pz = readFloat(playCoords + i * 12 + 8)
  if rz ~= 0 and pz ~= 0 then
    local d = math.abs(pz - rz)
    if d > maxD_nolock then maxD_nolock = d end
  end
end
results[#results+1] = string.format("NO-POSLOCK: maxDrift=%.9f", maxD_nolock)

-- ======== PHASE 3: PLAYBACK WITH POSITION LOCK ========
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x38, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 1)      -- position lock ON
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

sendMessage(hwnd, 0x100, 0x74, 0)
sleep(50)
sendMessage(hwnd, 0x101, 0x74, 0)
sleep(3000)

writeInteger(tasAddr, 2)
w = 0
while w < 5000 do
  if readFloat(playCoords + 8) ~= 0 then break end
  sleep(50); w = w + 50
end
t = 0
while true do
  local idx = readInteger(tasAddr + 0x0C)
  if idx and idx >= MAX - 2 then break end
  sleep(50); t = t + 50
  if t > 30000 then break end
end
writeInteger(tasAddr, 0)
sleep(100)

-- Measure drift with poslock
-- Note: playCoords captures BEFORE poslock writes, so it shows the natural position.
-- The poslock then forces the position to match recording.
-- To see if poslock actually worked, we need to check what the player position IS
-- during playback, which is what cave writes to playCoords before forcing.
-- But the forced position should affect subsequent frames.
-- Actually, the code captures playback coords at [ebp+F8] BEFORE position lock writes.
-- So playCoords shows the "natural" position (pre-force).
-- After force, the player moves from the forced position, not the natural one.
-- So drift in playCoords shows "1-frame natural divergence" which gets corrected each frame.

local maxD_lock = 0
local samples_lock = {}
for i = 0, MAX - 1 do
  local rz = readFloat(coordsAddr + i * 12 + 8)
  local pz = readFloat(playCoords + i * 12 + 8)
  if rz ~= 0 and pz ~= 0 then
    local d = math.abs(pz - rz)
    if d > maxD_lock then maxD_lock = d end
    if i == 0 or i == 100 or i == 500 or i == 899 then
      samples_lock[#samples_lock+1] = string.format("[%d]d=%.9f", i, d)
    end
  end
end
results[#results+1] = string.format("POSLOCK: maxDrift=%.9f %s", maxD_lock, table.concat(samples_lock, " "))

-- Turn off position lock
writeInteger(tasAddr + 0x508, 0)

return table.concat(results, "\n")
