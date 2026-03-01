-- _observer_test.lua: Record + playback with observer breakpoints
-- Checks which observer callbacks fire during fullwm playback
local origPrint = print
print = function() end

local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local MAX = 150  -- shorter for speed
local START_FRAME = 2000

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

writeInteger(tasAddr + 0x520, 1)

-- Zero state
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x04, START_FRAME)
writeInteger(tasAddr + 0x40, -1)
writeInteger(tasAddr + 0x44, -1)

-- Pico
local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
pico.open(6)
sleep(200)

-- Record with simple steering
pico.sendF5()
sleep(2500)
writeInteger(tasAddr, 1)

local edges = {{30, 0x01}, {60, 0x00}, {100, 0x02}, {130, 0x00}}
local ei = 1
local t = 0
while t < 30000 do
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

local nz = 0
for i = 0, MAX-1 do
  if (readBytes(tasAddr + 0x100 + i, 1) or 0) ~= 0 then nz = nz + 1 end
end
if nz == 0 then
  pico.close()
  return done("REC FAILED: nz=0")
end

-- Now set up breakpoints on observer callbacks
debug_removeBreakpoint(0x00410950)
debug_removeBreakpoint(0x00453760)
debug_removeBreakpoint(0x00417970)

-- Also check Key_Listener gate flag
local gameState = readInteger(0x004889C4)
local subObj = gameState and readInteger(gameState + 0x14) or 0
local gateBefore = subObj ~= 0 and readBytes(subObj + 0x1F1, 1) or -1

-- Setup playback
writeInteger(tasAddr + 0x38, START_FRAME)
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x30, 6)

-- F5 restart
os.execute('powershell -NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus.ps1"')
sleep(300)
pico.sendF5()
sleep(2500)

-- Check gate flag again (during active gameplay)
local gateActive = subObj ~= 0 and readBytes(subObj + 0x1F1, 1) or -1

-- Start playback
writeInteger(tasAddr, 2)

-- Wait for a few transitions
t = 0
while t < 10000 do
  local pos = readInteger(tasAddr + 0x0C) or 0
  if pos >= MAX - 2 then break end
  sleep(50); t = t + 50
end

local finalIdx = readInteger(tasAddr + 0x0C)
writeInteger(tasAddr, 0)

-- Check gate flag during playback
local gateAfter = subObj ~= 0 and readBytes(subObj + 0x1F1, 1) or -1

-- Read diagnostics
local fullwm_entries = readInteger(tasAddr + 0xAC) or 0
local direct_entries = readInteger(tasAddr + 0xF8) or 0

writeInteger(tasAddr + 0x520, 0)
pico.close()
print = origPrint

return string.format(
  "nz=%d idx=%d/%d fullwm=%d direct=%d gate: before=%d active=%d after=%d subObj=0x%X",
  nz, finalIdx or 0, MAX, fullwm_entries, direct_entries,
  gateBefore, gateActive, gateAfter, subObj or 0)
