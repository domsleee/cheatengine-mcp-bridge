-- _steer_test.lua: PLAY→PLAY with synthetic steering input, check drift
-- Uses the proven zero-drift approach: no REC phase, both runs are PLAY.
-- Steering: alternating LEFT/RIGHT every 50 ticks (like _full_drift_test).
local origPrint = print
print = function() end

local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
local tas = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 500
local START_FRAME = 500

local function getFrame()
  local r = readInteger(replCap)
  if not r or r == 0 then return -1 end
  return readInteger(r + 0x14) or -1
end
local function isGameAlive(t)
  t = t or 3000; local f1 = getFrame(); local e = 0
  while e < t do sleep(100); e = e + 100; if getFrame() > f1 then return true end end
  return false
end
local function cleanup(msg)
  writeInteger(tas + 0x520, 0); writeInteger(tas, 0)
  pico.send(0x00); pico.close()
  print = origPrint; return msg
end

local hwnd = findWindow('Supreme', nil)
if not hwnd or hwnd == 0 then return cleanup("no window") end
local pid = getOpenedProcessID()

local function focusGame()
  local ps = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1"
  local f = io.open(ps, "w")
  f:write(string.format([[
Add-Type @"
using System; using System.Runtime.InteropServices;
public class WF {
  [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk,byte s,uint f,UIntPtr e);
}
"@
[WF]::AllowSetForegroundWindow(%d)
[WF]::keybd_event(0x12,0,0,[UIntPtr]::Zero)
[WF]::keybd_event(0x12,0,2,[UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF]::SetForegroundWindow([IntPtr]%d)
Start-Sleep -Milliseconds 200
[WF]::SetForegroundWindow([IntPtr]%d)
]], pid, hwnd, hwnd)); f:close()
  shellExecute("powershell.exe", '-NoProfile -ExecutionPolicy Bypass -File "' .. ps .. '"', nil, 0)
  for i = 1, 8 do sleep(500); if isGameAlive(1000) then return true end end
  return false
end
local function sendF5()
  if not pico.ensureAlive() then return false end
  for a = 1, 3 do
    focusGame()
    if isGameAlive(3000) then
      pico.sendF5(); sleep(2000)
      local fa = getFrame()
      if fa >= 0 and fa < 1500 then return true, fa end
    end
  end
  return false
end

pico.open(7); sleep(500); pico.send(0x00); sleep(200)

-- Write synthetic steering input log (no REC phase)
for i = 0, 0xFF do writeBytes(tas + i, 0) end
for i = 0, MAX*12-1, 4 do writeInteger(coordsAddr + i, 0) end

local STEER_INTERVAL = 50
local steerMasks = { 0x01, 0x02, 0x01, 0x02, 0x01, 0x02, 0x01, 0x02, 0x01, 0x00 }
local steerIdx = 1
local nextSteerAt = STEER_INTERVAL
local currentMask = 0
local nz = 0; local trans = 0; local prevM = 0
for i = 0, MAX - 1 do
  if i >= nextSteerAt and steerIdx <= #steerMasks then
    currentMask = steerMasks[steerIdx]
    steerIdx = steerIdx + 1
    nextSteerAt = nextSteerAt + STEER_INTERVAL
  end
  writeBytes(getAddress("tasInputLog") +i, currentMask)
  if currentMask ~= 0 then nz = nz + 1 end
  if currentMask ~= prevM then trans = trans + 1; prevM = currentMask end
end
writeInteger(tas + 0x08, MAX)  -- set rec count

-- BASELINE PLAY (captures reference coords into playCoords)
writeInteger(tas + 0x30, 6)
writeInteger(tas + 0x38, START_FRAME)
writeInteger(tas + 0x0C, 0)
writeInteger(tas + 0x18, 0)
writeInteger(tas + 0x44, -1)
writeInteger(tas + 0x48, 0)
writeInteger(tas + 0x5C, 0)
writeInteger(tas + 0x520, 0)
for i = 0, MAX*12-1, 4 do writeInteger(playCoords + i, 0) end

local ok, f5f = sendF5()
if not ok then return cleanup("BASELINE F5 fail") end
writeInteger(tas, 2)  -- PLAY mode

local w = 0
while w < 120000 do
  local pos = readInteger(tas + 0x0C) or 0
  if pos >= MAX - 2 then break end
  sleep(100); w = w + 100
end
writeInteger(tas, 0); sleep(200)

-- Save baseline coords from playCoords
local recZ = {}; local recX = {}
for i = 0, MAX-1 do
  recX[i] = readFloat(playCoords + i*12)
  recZ[i] = readFloat(playCoords + i*12 + 8)
end
local xTravel = (MAX > 1) and (recX[MAX-1] - recX[1]) or 0
local zTravel = (MAX > 1) and (recZ[MAX-1] - recZ[1]) or 0

if math.abs(zTravel) < 5 then
  return cleanup(string.format("BASELINE: nz=%d tr=%d xTravel=%.3f zTravel=%.3f\nERROR: Player barely moved", nz, trans, xTravel, zTravel))
end

-- VERIFY PLAY (second pass, compare to baseline)
writeInteger(tas, 0)
writeInteger(tas + 0x30, 6)
writeInteger(tas + 0x38, START_FRAME)
writeInteger(tas + 0x0C, 0)
writeInteger(tas + 0x18, 0)
writeInteger(tas + 0x44, -1)
writeInteger(tas + 0x48, 0)
writeInteger(tas + 0x5C, 0)
writeInteger(tas + 0x520, 0)
for i = 0, MAX*12-1, 4 do writeInteger(playCoords + i, 0) end

local ok2 = sendF5()
if not ok2 then return cleanup(string.format("BASELINE: nz=%d tr=%d xTravel=%.3f zTravel=%.3f\nVERIFY F5 fail", nz, trans, xTravel, zTravel)) end

writeInteger(tas, 2)
w = 0
while w < 120000 do
  local pos = readInteger(tas + 0x0C) or 0
  if pos >= MAX - 2 then break end
  sleep(100); w = w + 100
end
writeInteger(tas, 0); sleep(200)

-- Drift
local maxD = 0; local maxDx = 0; local firstDrift = -1
for i = 1, MAX-1 do
  local px = readFloat(playCoords + i*12)
  local pz = readFloat(playCoords + i*12 + 8)
  if recZ[i] ~= 0 and pz ~= 0 then
    local dz = math.abs(pz - recZ[i])
    local dx = math.abs(px - recX[i])
    if dz > maxD then maxD = dz end
    if dx > maxDx then maxDx = dx end
    if firstDrift == -1 and (dz > 0.001 or dx > 0.001) then firstDrift = i end
  end
end

return cleanup(string.format(
  "BASELINE: nz=%d tr=%d xTravel=%.3f zTravel=%.3f\nPLAY: driftZ=%.9f driftX=%.6f firstDrift=%d STEERING_WORKS=%s",
  nz, trans, xTravel, zTravel, maxD, maxDx, firstDrift,
  math.abs(xTravel) > 1.0 and "YES" or "NO"))
