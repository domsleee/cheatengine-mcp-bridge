-- _full_drift_test.lua: Complete automated REC/PLAY drift test v11
-- Uses Pico F5 for restart, mode 6 for input injection
-- Tests: 1 recording, 3 normal playbacks (no poslock)
-- Requires: caves v26022720+ installed, Pico firmware v2 (with F5)
-- v11: Mode 6 REC actively injects buffer+action_state+direct handlers.
--     External +3940/+3980 blocked by Cave 1C during REC inject_mode=6 source=0.
--     This ensures +3940 fires exactly once per transition from Cave 2, matching PLAY.

-- Suppress ALL print output to prevent CE stealing game focus
local origPrint = print
print = function() end

local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 300
local START_FRAME = 2000   -- HIGH: mode activates at ~500, cave waits until 2000
local results = {}

-- Game window handle
local gameHwnd = findWindow('Supreme', nil)
if not gameHwnd or gameHwnd == 0 then
  print = origPrint
  return "ERROR: Supreme window not found"
end

-- Load Pico
local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
pico.open(6)

-- Write focus script with game HWND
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

-- Helper: focus game via shellExecute PowerShell
local function focusGame()
  shellExecute("powershell.exe",
    '-NoProfile -ExecutionPolicy Bypass -File "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1"',
    nil, 0)
  sleep(2000)
end

-- Initial focus
focusGame()

-- Helper: send F5, wait for race restart (checks for low frame counter)
-- With force_fixed_tick: ~334 ticks/s. After 2s sleep → frame ~668.
-- Check frame < START_FRAME to confirm restart happened.
local function sendF5()
  for attempt = 1, 5 do
    focusGame()
    pico.sendF5()
    sleep(2000)
    local replay = readInteger(replCap)
    if replay and replay ~= 0 then
      local postFrame = readInteger(replay + 0x14) or 99999
      if postFrame < START_FRAME then
        return true, attempt, postFrame
      end
    end
    sleep(1000)
  end
  return false, 5, -1
end

-- Helper: wait for replay frame to reach target
local function waitForFrame(target)
  local t = 0
  while t < 60000 do
    local replay = readInteger(replCap)
    if replay and replay ~= 0 then
      local f = readInteger(replay + 0x14) or 0
      if f >= target then return true, f end
    end
    sleep(5); t = t + 5
  end
  return false, 0
end

-- ======== PHASE 0: VERIFY FOCUS + PICO ========
local ctx = readInteger(getAddress("Supreme_Game.dll") + 0x1D5450)
if not ctx or ctx == 0 then
  pico.close(); print = origPrint
  return "ERROR: ctx is null"
end
local gameBuf = readInteger(readInteger(ctx + 0x530) + 0x30)

-- Verify Pico reaches game. Game may tick slowly when unfocused, so allow 5s per attempt.
local leftOk = false
for attempt = 1, 3 do
  focusGame()
  pico.send(0x01)
  for i = 1, 100 do  -- 100 × 50ms = 5 seconds
    sleep(50)
    if (readBytes(gameBuf + 0x3A, 1) or 0) ~= 0 then leftOk = true; break end
  end
  pico.send(0x00)
  sleep(100)
  if leftOk then break end
end

if not leftOk then
  pico.close(); print = origPrint
  local fg = getForegroundWindow()
  return string.format("ERROR: Pico not reaching game. fg=%d game=%d focused=%s",
    fg, gameHwnd, tostring(fg == gameHwnd))
end
results[#results+1] = "FOCUS OK"

-- Helper: run a playback trial and return drift metrics
local function runPlayback(label, poslock, recZ)
  -- Mode OFF before F5
  writeInteger(tasAddr + 0x00, 0)
  writeInteger(tasAddr + 0x38, START_FRAME)   -- pre-set play start frame
  writeInteger(tasAddr + 0x0C, 0)             -- reset playback_pos
  writeInteger(tasAddr + 0x18, 0)             -- reset prev_mask
  writeInteger(tasAddr + 0x44, -1)
  writeInteger(tasAddr + 0x48, 0)
  writeInteger(tasAddr + 0x508, poslock and 1 or 0)
  writeInteger(tasAddr + 0x50C, 0)
  writeInteger(tasAddr + 0x30, 6)              -- inject_mode = 6
  for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

  -- Force fixed ticks before F5
  writeInteger(tasAddr + 0x520, 1)

  -- F5 restart (mode=0 during restart)
  local ok, attempts, postFrame = sendF5()
  if not ok then
    writeInteger(tasAddr + 0x520, 0)
    return label .. ": ERROR F5 failed after 5 attempts"
  end

  -- Activate playback IMMEDIATELY after F5.
  -- Game is at frame ~postFrame (<500). START_FRAME=2000.
  -- Cave will skip (index<0) until game reaches frame 2000.
  writeInteger(tasAddr, 2)

  -- Wait for playback to complete
  local t = 0
  while true do
    local idx = readInteger(tasAddr + 0x0C)
    if idx and idx >= MAX - 2 then break end
    sleep(50); t = t + 50
    if t > 120000 then break end   -- longer timeout: need to reach frame 2000+300
  end

  local finalIdx = readInteger(tasAddr + 0x0C)
  writeInteger(tasAddr, 0)
  writeInteger(tasAddr + 0x508, 0)
  sleep(100)

  local playStart = readInteger(tasAddr + 0x38) or -1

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

  return string.format(
    "%s: maxDrift=%.9f maxRel=%.6f initOff=%.3f travel=%.1f idx=%d pStart=%d f5post=%d driftAt=%d",
    label, maxAbs, maxRel, initOff, playZlast - pz0, finalIdx, playStart, postFrame, firstDriftFrame)
end

-- ======== PHASE 1: F5 RESTART + RECORDING ========
-- Zero tasState header (0x00-0xFF) but preserve function pointers at 0x500+
-- Input log at 0x100+ will be overwritten by recording.
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end

writeInteger(tasAddr + 0x30, 6)       -- injectMode = 6
writeInteger(tasAddr + 0x04, START_FRAME)  -- pre-set rec start frame
writeInteger(tasAddr + 0x40, -1)      -- rec dedup
writeInteger(tasAddr + 0x44, -1)      -- play dedup
writeInteger(tasAddr + 0x508, 0)      -- poslock off

-- Force fixed ticks before F5
writeInteger(tasAddr + 0x520, 1)

-- F5 restart for recording
local recF5ok, recF5att, recF5post = sendF5()
if not recF5ok then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return "ERROR: F5 failed for recording"
end
if recF5att > 1 then
  results[#results+1] = string.format("F5 needed %d attempts for REC", recF5att)
end

-- Activate recording IMMEDIATELY after F5 (game at ~postFrame, well below START_FRAME)
-- Cave will skip recording until game reaches START_FRAME=2000.
writeInteger(tasAddr, 1)

-- Edge schedule: LEFT/RIGHT alternation (relative to recorded_count index)
-- recorded_count starts incrementing only after game passes START_FRAME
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
writeInteger(tasAddr, 0)
sleep(100)

-- Verify recording
local nz = 0
local prevM = 0
local trans = 0
for i = 0, MAX - 1 do
  local m = readBytes(tasAddr + 0x100 + i, 1) or 0
  if m ~= 0 then nz = nz + 1 end
  if m ~= prevM then trans = trans + 1; prevM = m end
end
local z0 = readFloat(coordsAddr + 8)
local zLast = readFloat(coordsAddr + (MAX-1) * 12 + 8)
local recStartFrame = readInteger(tasAddr + 0x04) or -1
results[#results+1] = string.format("REC: nz=%d trans=%d z0=%.3f zLast=%.3f travel=%.3f recStart=%d f5post=%d",
  nz, trans, z0, zLast, zLast - z0, recStartFrame, recF5post)

if nz == 0 then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\nERROR: No input recorded!"
end

if zLast - z0 < 5 then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\nERROR: Player barely moved (not racing?)"
end

-- Save steered recorded Z values
local recZ = {}
for i = 0, MAX - 1 do recZ[i] = readFloat(coordsAddr + i * 12 + 8) end

-- ======== PHASE 2: NO-INPUT BASELINE ========
-- Record WITHOUT steering to verify input actually affects the trajectory.
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x04, START_FRAME)
writeInteger(tasAddr + 0x40, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x508, 0)

local baseF5ok, baseF5att, baseF5post = sendF5()
if not baseF5ok then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\nERROR: F5 failed for baseline"
end
writeInteger(tasAddr, 1)  -- start recording (no steering)

while true do
  local f = readInteger(tasAddr + 0x08)
  if f >= MAX then break end
  sleep(5)
end
writeInteger(tasAddr, 0)
sleep(100)

local baseZ = {}
for i = 0, MAX - 1 do baseZ[i] = readFloat(coordsAddr + i * 12 + 8) end
local baseTravel = baseZ[MAX-1] - baseZ[0]
results[#results+1] = string.format("BASELINE: z0=%.3f zLast=%.3f travel=%.3f",
  baseZ[0], baseZ[MAX-1], baseTravel)

-- Compare steered vs baseline
local maxZdiff = 0
local firstDiffFrame = -1
for i = 0, MAX - 1 do
  local d = math.abs(recZ[i] - baseZ[i])
  if d > maxZdiff then maxZdiff = d end
  if firstDiffFrame == -1 and d > 0.01 then firstDiffFrame = i end
end
local steeringWorks = maxZdiff > 0.1
results[#results+1] = string.format("STEER_VS_BASE: maxZdiff=%.6f firstDiff@%d STEERING %s",
  maxZdiff, firstDiffFrame, steeringWorks and "WORKS" or "NOT WORKING")

if not steeringWorks then
  writeInteger(tasAddr + 0x520, 0)
  pico.close(); print = origPrint
  return table.concat(results, "\n") .. "\nFAIL: Steering had no effect on trajectory!"
end

-- ======== PHASE 3: RESTORE STEERED RECORDING FOR PLAYBACK ========
-- Reinstall the steered input log and coords
for i = 0, MAX - 1 do
  writeBytes(tasAddr + 0x100 + i, 0)  -- will be overwritten below
  writeFloat(coordsAddr + i * 12 + 8, recZ[i])
end
-- Re-inject steered input log
local recInput = {}
-- We need to re-do the edge schedule to rebuild the input log
local edges2 = {
  {30, 0x01}, {60, 0x00},
  {100, 0x02}, {130, 0x00},
  {170, 0x01}, {200, 0x00},
  {240, 0x02}, {270, 0x00},
}
local mask2 = 0; local ei2 = 1
for i = 0, MAX - 1 do
  while ei2 <= #edges2 and i >= edges2[ei2][1] do mask2 = edges2[ei2][2]; ei2 = ei2 + 1 end
  writeBytes(tasAddr + 0x100 + i, mask2)
end
writeInteger(tasAddr + 0x08, MAX)  -- recorded count

-- ======== PHASE 4-6: PLAYBACK TRIALS ========
results[#results+1] = runPlayback("NORMAL", false, recZ)
results[#results+1] = runPlayback("NORMAL2", false, recZ)
results[#results+1] = runPlayback("NORMAL3", false, recZ)

-- Clear force-fixed-tick flag
writeInteger(tasAddr + 0x520, 0)

pico.close()
print = origPrint
return table.concat(results, "\n")
