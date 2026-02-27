-- _baseline_test.lua: Steered vs Straight comparison + drift test
-- Proves steering works AND drift is zero
-- Phase 1: Record WITH Pico steering
-- Phase 2: Record WITHOUT steering (baseline)
-- Phase 3: Compare trajectories (must differ = steering works)
-- Phase 4: Playback steered recording, check drift

local origPrint = print
print = function() end

local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 300
local START_FRAME = 2000
local results = {}

local gameHwnd = findWindow('Supreme', nil)
if not gameHwnd or gameHwnd == 0 then
  print = origPrint
  return "ERROR: Supreme window not found"
end

local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
pico.open(6)

do
  local f = io.open("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1", "w")
  f:write(string.format([[
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
[WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF]::SetForegroundWindow([IntPtr]%d)
]], gameHwnd))
  f:close()
end

local function focusGame()
  shellExecute("powershell.exe",
    '-NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1"',
    nil, 0)
  sleep(2000)
end

local function sendF5()
  for attempt = 1, 5 do
    focusGame()
    pico.sendF5()
    sleep(2000)
    local replay = readInteger(replCap)
    if replay and replay ~= 0 then
      local postFrame = readInteger(replay + 0x14) or 99999
      if postFrame < START_FRAME then return true, attempt end
    end
    sleep(1000)
  end
  return false, 5
end

focusGame()

-- Verify Pico
local ctx = readInteger(getAddress("Supreme_Game.dll") + 0x1D5450)
if not ctx or ctx == 0 then pico.close(); print = origPrint; return "ERROR: ctx null" end
local gameBuf = readInteger(readInteger(ctx + 0x530) + 0x30)

pico.send(0x01)
local leftOk = false
for i = 1, 60 do
  sleep(50)
  if (readBytes(gameBuf + 0x3A, 1) or 0) ~= 0 then leftOk = true; break end
end
pico.send(0x00)
sleep(100)
if not leftOk then
  focusGame()
  pico.send(0x01)
  for i = 1, 60 do
    sleep(50)
    if (readBytes(gameBuf + 0x3A, 1) or 0) ~= 0 then leftOk = true; break end
  end
  pico.send(0x00)
  sleep(100)
end
if not leftOk then pico.close(); print = origPrint; return "ERROR: Pico not reaching game" end
results[#results+1] = "FOCUS OK"

-- Helper: record a run
local function doRecord(label, doSteering)
  for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
  for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
  writeInteger(tasAddr + 0x30, 6)
  writeInteger(tasAddr + 0x04, START_FRAME)
  writeInteger(tasAddr + 0x40, -1)
  writeInteger(tasAddr + 0x44, -1)
  writeInteger(tasAddr + 0x508, 0)
  writeInteger(tasAddr + 0x520, 1)

  local ok = sendF5()
  if not ok then
    writeInteger(tasAddr + 0x520, 0)
    return nil, label .. ": F5 failed"
  end
  writeInteger(tasAddr, 1)

  if doSteering then
    local edges = {
      {30, 0x01}, {60, 0x00},
      {100, 0x02}, {130, 0x00},
      {170, 0x01}, {200, 0x00},
      {240, 0x02}, {270, 0x00},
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
  else
    -- No steering, just wait
    while true do
      local f = readInteger(tasAddr + 0x08)
      if f >= MAX then break end
      sleep(10)
    end
  end

  writeInteger(tasAddr, 0)
  sleep(100)

  -- Collect Z values
  local zvals = {}
  local nz = 0
  local trans = 0
  local prevM = 0
  for i = 0, MAX - 1 do
    zvals[i] = readFloat(coordsAddr + i * 12 + 8)
    local m = readBytes(tasAddr + 0x100 + i, 1) or 0
    if m ~= 0 then nz = nz + 1 end
    if m ~= prevM then trans = trans + 1; prevM = m end
  end
  local travel = zvals[MAX-1] - zvals[0]
  return zvals, string.format("%s: nz=%d trans=%d z0=%.3f zLast=%.3f travel=%.3f",
    label, nz, trans, zvals[0], zvals[MAX-1], travel)
end

-- ======== PHASE 1: STEERED RECORDING ========
local steeredZ, steeredMsg = doRecord("STEERED", true)
if not steeredZ then
  pico.close(); print = origPrint
  return steeredMsg
end
results[#results+1] = steeredMsg

-- Save steered input log
local steeredInput = {}
for i = 0, MAX - 1 do
  steeredInput[i] = readBytes(tasAddr + 0x100 + i, 1) or 0
end

-- ======== PHASE 2: STRAIGHT RECORDING (no steering) ========
local straightZ, straightMsg = doRecord("STRAIGHT", false)
if not straightZ then
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\n" .. straightMsg
end
results[#results+1] = straightMsg

-- ======== PHASE 3: COMPARE TRAJECTORIES ========
local maxZdiff = 0
local firstDiffFrame = -1
for i = 0, MAX - 1 do
  local d = math.abs(steeredZ[i] - straightZ[i])
  if d > maxZdiff then maxZdiff = d end
  if firstDiffFrame == -1 and d > 0.01 then firstDiffFrame = i end
end

local steeringWorks = maxZdiff > 0.1
results[#results+1] = string.format("BASELINE: maxZdiff=%.6f firstDiff@%d STEERING %s",
  maxZdiff, firstDiffFrame, steeringWorks and "WORKS" or "NOT WORKING")

if not steeringWorks then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\nFAIL: Steering has no effect on trajectory!"
end

-- ======== PHASE 4: PLAYBACK STEERED RECORDING ========
-- Restore steered recording's input log and Z coords
for i = 0, MAX - 1 do
  writeBytes(tasAddr + 0x100 + i, steeredInput[i])
  writeFloat(coordsAddr + i * 12 + 8, steeredZ[i])
end
writeInteger(tasAddr + 0x08, MAX) -- recorded_count

-- Run playback
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x38, START_FRAME)
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x30, 6)

local ok = sendF5()
if not ok then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\nERROR: F5 failed for playback"
end
writeInteger(tasAddr, 2)

local t = 0
while true do
  local idx = readInteger(tasAddr + 0x0C)
  if idx and idx >= MAX - 2 then break end
  sleep(50); t = t + 50
  if t > 120000 then break end
end
local finalIdx = readInteger(tasAddr + 0x0C)
writeInteger(tasAddr, 0)
sleep(100)

-- Calculate drift
local pz0 = readFloat(playCoords + 8)
local initOff = pz0 - steeredZ[0]
local maxDrift = 0
local maxRel = 0
local firstDriftFrame = -1
local playTravel = 0
for i = 0, MAX - 1 do
  local pz = readFloat(playCoords + i * 12 + 8)
  if steeredZ[i] ~= 0 and pz ~= 0 then
    local d = math.abs(pz - steeredZ[i])
    if d > maxDrift then maxDrift = d end
    local rel = math.abs((pz - steeredZ[i]) - initOff)
    if rel > maxRel then maxRel = rel end
    if firstDriftFrame == -1 and rel > 0.001 then firstDriftFrame = i end
    playTravel = pz - pz0
  end
end

results[#results+1] = string.format(
  "PLAY: maxDrift=%.9f maxRel=%.6f initOff=%.3f travel=%.1f idx=%d driftAt=%d",
  maxDrift, maxRel, initOff, playTravel, finalIdx, firstDriftFrame)

writeInteger(tasAddr + 0x520, 0)
pico.close()
print = origPrint
return table.concat(results, "\n")
