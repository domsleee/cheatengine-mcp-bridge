-- _ui_rec_play_test.lua: Simulates TAS UI REC→PLAY with NO input
-- Tests the full code path: Cave 1B eat, Cave 1C blocking, Cave 2, Cave 5
-- Straight run (no steering) to verify zero drift end-to-end

local origPrint = print
print = function() end

local _logPath = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\ui_test.log"
local _logFile = io.open(_logPath, "w")
local function log(msg)
  if _logFile then
    _logFile:write(string.format("[%.3f] %s\n", os.clock(), msg))
    _logFile:flush()
  end
end

local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")

local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 300
local START_FRAME = 500
local results = {}

local function getFrame()
  local replay = readInteger(replCap)
  if not replay or replay == 0 then return -1 end
  return readInteger(replay + 0x14) or -1
end

local function isGameAlive(t)
  t = t or 3000
  local f1 = getFrame()
  local e = 0
  while e < t do
    sleep(100); e = e + 100
    if getFrame() > f1 then return true end
  end
  return false
end

local function cleanup(msg)
  writeInteger(tasAddr + 0x520, 0)
  writeInteger(tasAddr + 0x00, 0)
  pico.close()
  log("CLEANUP: " .. tostring(msg))
  if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
  print = origPrint
  return msg
end

local gameHwnd = findWindow('Supreme', nil)
if not gameHwnd or gameHwnd == 0 then
  return cleanup("ERROR: Supreme window not found")
end
local gamePID = getOpenedProcessID()

local function focusGame()
  local psPath = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1"
  local f = io.open(psPath, "w")
  f:write(string.format([[
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF {
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
[WF]::AllowSetForegroundWindow(%d)
[WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF]::SetForegroundWindow([IntPtr]%d)
Start-Sleep -Milliseconds 500
[WF]::SetForegroundWindow([IntPtr]%d)
]], gamePID, gameHwnd, gameHwnd))
  f:close()
  shellExecute("powershell.exe",
    '-NoProfile -ExecutionPolicy Bypass -File "' .. psPath .. '"',
    nil, 0)
  for i = 1, 8 do
    sleep(500)
    if isGameAlive(1000) then return true end
  end
  return false
end

local function sendF5()
  if not pico.ensureAlive() then return false, "Pico COM dead" end
  for attempt = 1, 3 do
    focusGame()
    if isGameAlive(3000) then
      pico.sendF5()
      sleep(2000)
      local fa = getFrame()
      if fa >= 0 and fa < 1500 then return true, fa end
    end
  end
  return false, "F5 failed after 3 attempts"
end

-- Open Pico (try ports 6-8)
local picoOk = false
for _, port in ipairs({7, 8, 6}) do
  local ok = pico.open(port)
  if ok then
    log("Pico opened on COM" .. port)
    picoOk = true
    break
  end
  pico.close()
end
if not picoOk then
  return cleanup("ERROR: Pico dead (tried COM6-8)")
end
sleep(500)
pico.send(0x00)
sleep(200)

-- PHASE 1: REC (no input — straight run)
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end

writeInteger(tasAddr + 0x520, 0)
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x04, -1)   -- record_start_frame (latched by cave on first tick)
writeInteger(tasAddr + 0x38, START_FRAME)
writeInteger(tasAddr + 0x08, 0)
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x40, -1)   -- last_rec_offset dedup guard
writeInteger(tasAddr + 0x44, -1)   -- last_play_index dedup guard
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x5C, 0)

local f5ok, f5frame = sendF5()
if not f5ok then return cleanup("ERROR REC F5: " .. tostring(f5frame)) end

writeInteger(tasAddr, 1)  -- REC mode
log(string.format("REC started, frame=%d mode=%d inj=%d",
  getFrame(), readInteger(tasAddr) or -1, readInteger(tasAddr+0x30) or -1))

local recStart = os.clock()
local waited = 0
while waited < 120000 do
  local count = readInteger(tasAddr + 0x08) or 0
  if count >= MAX then break end
  sleep(100); waited = waited + 100
  if waited % 5000 == 0 then
    if not isGameAlive(2000) then
      return cleanup(string.format("ERROR: Crash during REC count=%d frame=%d t=%dms",
        count, getFrame(), waited))
    end
    log(string.format("  REC wait: count=%d frame=%d", count, getFrame()))
  end
end

local recCount = readInteger(tasAddr + 0x08) or 0
local recStartFrame = readInteger(tasAddr + 0x04) or 0
writeInteger(tasAddr, 0)
sleep(200)
local recElapsed = os.clock() - recStart
log(string.format("REC done: count=%d recStartFrame=%d in %.1fs", recCount, recStartFrame, recElapsed))

if recCount < MAX then
  return cleanup("ERROR: REC incomplete count=" .. tostring(recCount))
end

-- Check input log
local nonzero = 0
for i = 0, MAX-1 do
  local b = readBytes(getAddress("tasInputLog") +i, 1, true)
  if b and b[1] ~= 0 then nonzero = nonzero + 1 end
end

-- Save REC coords
local recZ = {}
for i = 0, MAX-1 do
  recZ[i] = readFloat(coordsAddr + i * 12 + 8)
end
local recTravel = recZ[MAX-1] - recZ[0]
results[#results+1] = string.format("REC: count=%d nzInput=%d travel=%.3f %.0ffps(%.1fs)",
  recCount, nonzero, recTravel, MAX/recElapsed, recElapsed)

if math.abs(recTravel) < 5 then
  return cleanup(table.concat(results, "\n") .. "\nERROR: Player barely moved")
end

-- PHASE 2: PLAY (use same start frame as REC)
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x38, recStartFrame)
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x5C, 0)
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end
writeInteger(tasAddr + 0x520, 0)
writeInteger(tasAddr + 0x524, 0)
writeInteger(tasAddr + 0x528, 0)

local pf5ok, pf5frame = sendF5()
if not pf5ok then
  return cleanup(table.concat(results, "\n") .. "\nERROR PLAY F5: " .. tostring(pf5frame))
end

writeInteger(tasAddr, 2)
local playStart = os.clock()
log(string.format("PLAY started, frame=%d", getFrame()))

local pwaited = 0
while pwaited < 120000 do
  local pos = readInteger(tasAddr + 0x0C) or 0
  if pos >= MAX - 2 then break end
  sleep(100); pwaited = pwaited + 100
  if pwaited % 5000 == 0 then
    if not isGameAlive(2000) then
      return cleanup(string.format("ERROR: Crash during PLAY pos=%d frame=%d t=%dms",
        pos, getFrame(), pwaited))
    end
    log(string.format("  PLAY wait: pos=%d frame=%d", pos, getFrame()))
  end
end

writeInteger(tasAddr, 0)
local playElapsed = os.clock() - playStart
sleep(200)

-- Drift calculation
local maxDrift = 0
local maxRel = 0
local pz0 = readFloat(playCoords + 8)
local initOff = pz0 - recZ[0]
for i = 0, MAX-1 do
  local pz = readFloat(playCoords + i * 12 + 8)
  if recZ[i] ~= 0 and pz ~= 0 then
    local d = math.abs(pz - recZ[i])
    if d > maxDrift then maxDrift = d end
    local rel = math.abs((pz - recZ[i]) - initOff)
    if rel > maxRel then maxRel = rel end
  end
end

results[#results+1] = string.format("PLAY: drift=%.9f rel=%.6f off=%.3f %.0ffps(%.1fs)",
  maxDrift, maxRel, initOff, MAX/playElapsed, playElapsed)

return cleanup(table.concat(results, "\n"))
