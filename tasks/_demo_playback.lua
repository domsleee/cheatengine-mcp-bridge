-- _demo_playback.lua: Record with Pico steering, then play back with poslock
-- Watch the game window during playback!
local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local MAX = 300
local START_FRAME = 2000

-- Suppress print to avoid focus stealing
local origPrint = print
print = function() end

local function done(msg)
  writeInteger(tasAddr + 0x520, 0)
  writeInteger(tasAddr + 0x00, 0)
  writeInteger(tasAddr + 0x508, 0)
  print = origPrint
  return msg
end

-- Focus game
os.execute('powershell -NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus.ps1"')
sleep(500)

-- Enable force_fixed_tick
writeInteger(tasAddr + 0x520, 1)

-- Zero state
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x04, START_FRAME)
writeInteger(tasAddr + 0x40, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x508, 0)

-- Load Pico
local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
pico.open(6)
sleep(200)

-- F5 restart for recording
pico.sendF5()
sleep(2500)

-- Start recording
writeInteger(tasAddr, 1)

-- Steer with Pico: LEFT/RIGHT alternation
local edges = {
  {30, 0x01}, {60, 0x00},
  {100, 0x02}, {130, 0x00},
  {170, 0x01}, {200, 0x00},
  {240, 0x02}, {270, 0x00},
}
local ei = 1
local t = 0
while t < 60000 do
  local count = readInteger(tasAddr + 0x08) or 0
  if count >= MAX then break end
  while ei <= #edges and count >= edges[ei][1] do
    pico.send(edges[ei][2])
    sleep(50); t = t + 50
    ei = ei + 1
  end
  sleep(5); t = t + 5
end
pico.send(0x00)
writeInteger(tasAddr, 0)
sleep(200)

-- Verify recording
local nz = 0
for i = 0, MAX-1 do
  if (readBytes(tasAddr + 0x100 + i, 1) or 0) ~= 0 then nz = nz + 1 end
end
local recCount = readInteger(tasAddr + 0x08)
if nz == 0 or (recCount or 0) < MAX then
  pico.close()
  return done(string.format("REC FAILED: nz=%d count=%d", nz, recCount or 0))
end

-- ============================================================
-- PLAY IT BACK — WATCH THE GAME!
-- ============================================================
writeInteger(tasAddr + 0x38, START_FRAME)
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)    -- poslock OFF (zero drift achieved without it!)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x30, 6)
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

-- F5 restart for playback
os.execute('powershell -NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus.ps1"')
sleep(300)
pico.sendF5()
sleep(2500)

-- Start playback
writeInteger(tasAddr, 2)

-- Wait for it to complete
t = 0
while t < 30000 do
  local pos = readInteger(tasAddr + 0x0C) or 0
  if pos >= MAX - 2 then break end
  sleep(100); t = t + 100
end

local finalIdx = readInteger(tasAddr + 0x0C)
writeInteger(tasAddr, 0)
writeInteger(tasAddr + 0x508, 0)
pico.close()

-- Calculate drift (direct comparison, no poslock)
local maxDrift = 0
for i = 0, MAX - 1 do
  local pz = readFloat(playCoords + i * 12 + 8)
  local rz = readFloat(coordsAddr + i * 12 + 8)
  if rz ~= 0 and pz ~= 0 then
    local d = math.abs(pz - rz)
    if d > maxDrift then maxDrift = d end
  end
end

return done(string.format("REC: nz=%d | PLAYBACK: idx=%d/%d drift=%.9f", nz, finalIdx or 0, MAX, maxDrift))
