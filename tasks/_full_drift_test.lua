-- _full_drift_test.lua: Complete automated REC/PLAY drift test v14
-- LEGITIMATE test: Real Pico HID steering during REC, pure replay during PLAY.
--
-- Phase 1 (BASELINE): REC with NO input — straight run, captures reference path
-- Phase 2 (RECORD):   REC with Pico steering — LEFT/RIGHT alternating via HID
-- Phase 3 (PLAYBACK): PLAY from recorded input — Pico CLOSED before playback starts
--
-- Checks:
--   BASELINE vs RECORD X coords must DIFFER (steering changed path)
--   RECORD vs PLAYBACK must match (zero drift)
--
-- Requires: caves installed, game running + focused, Pico plugged in

-- Suppress ALL print output to prevent CE Lua Engine stealing game focus
local origPrint = print
print = function() end

-- File-based logging (safe, no focus stealing)
local _logPath = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\test.log"
local _logFile = io.open(_logPath, "w")
local function log(msg)
  if _logFile then
    _logFile:write(string.format("[%.3f] %s\n", os.clock(), msg))
    _logFile:flush()
  end
end

-- Load Pico serial driver
local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")

local tasAddr = getAddress("tasState")
local inputLog = getAddress("tasInputLog")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 500
local results = {}

local function cleanup(msg)
  writeInteger(tasAddr + 0x520, 0)
  writeInteger(tasAddr + 0x00, 0)
  pcall(function() pico.send(0x00) end)
  pcall(function() pico.close() end)
  log("CLEANUP: " .. tostring(msg))
  if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
  print = origPrint
  return msg
end

-- ============================================================================
-- BASE FUNCTIONS
-- ============================================================================

local function getFrame()
  local replay = readInteger(replCap)
  if not replay or replay == 0 then return -1 end
  return readInteger(replay + 0x14) or -1
end

local function isGameAlive(timeout_ms)
  timeout_ms = timeout_ms or 3000
  local f1 = getFrame()
  local elapsed = 0
  while elapsed < timeout_ms do
    sleep(100)
    elapsed = elapsed + 100
    local f2 = getFrame()
    if f2 > f1 then return true, f2 end
  end
  return false, f1
end

local gameHwnd = findWindow('Supreme', nil)
if not gameHwnd or gameHwnd == 0 then
  return cleanup("ERROR: Supreme window not found")
end

local _gamePID = getOpenedProcessID()

local function focusGame()
  log(string.format("focusGame() fg=%d game=%d", getForegroundWindow() or 0, gameHwnd))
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
]], _gamePID, gameHwnd, gameHwnd))
  f:close()
  shellExecute("powershell.exe",
    '-NoProfile -ExecutionPolicy Bypass -File "' .. psPath .. '"',
    nil, 0)
  for attempt = 1, 10 do
    sleep(500)
    local alive, frm = isGameAlive(1000)
    log(string.format("  focusGame wait %d: alive=%s frame=%d fg=%d", attempt, tostring(alive), frm or -1, getForegroundWindow() or 0))
    if alive then return true end
  end
  return false
end

local function sendF5()
  local frameBefore = getFrame()
  log(string.format("sendF5() frameBefore=%d", frameBefore))

  if not pico.ensureAlive() then
    return false, "Pico COM port dead"
  end

  for attempt = 1, 3 do
    focusGame()
    -- Send F5 regardless of whether game is ticking (race may have ended)
    log(string.format("  sendF5 attempt %d: sending Pico F5 (frame=%d)", attempt, getFrame()))
    pico.sendF5()
    sleep(2000)
    local frameAfter = getFrame()
    log(string.format("  sendF5 attempt %d: frameAfter=%d", attempt, frameAfter))
    if frameAfter >= 0 and frameAfter < 1500 then
      return true, frameAfter
    end
    -- Check if game process is still alive
    local stillAlive, f2 = isGameAlive(3000)
    if not stillAlive and frameAfter > 1500 then
      log(string.format("  sendF5 attempt %d: game not responding (frame=%d)", attempt, f2))
    end
  end
  return false, string.format("F5 did not restart (frame=%d after 3 attempts, was %d)", getFrame(), frameBefore)
end

local function waitForRecCount(target, timeout_ms)
  timeout_ms = timeout_ms or 120000
  local lastCount = -1
  local stallStart = 0
  local elapsed = 0
  while elapsed < timeout_ms do
    local count = readInteger(tasAddr + 0x08) or 0
    if count >= target then return true end
    if count == lastCount then
      stallStart = stallStart + 50
      if stallStart > 10000 then
        local alive = isGameAlive(3000)
        if not alive then return false end
        stallStart = 0
      end
    else
      stallStart = 0
      lastCount = count
    end
    sleep(50); elapsed = elapsed + 50
  end
  return false
end

local function waitForPlayPos(target, timeout_ms)
  timeout_ms = timeout_ms or 120000
  local lastPos = -1
  local stallStart = 0
  local elapsed = 0
  while elapsed < timeout_ms do
    local pos = readInteger(tasAddr + 0x0C) or 0
    if pos >= target then return true end
    if pos == lastPos then
      stallStart = stallStart + 50
      if stallStart > 10000 then
        local alive = isGameAlive(3000)
        if not alive then return false end
        stallStart = 0
      end
    else
      stallStart = 0
      lastPos = pos
    end
    sleep(50); elapsed = elapsed + 50
  end
  return false
end

local function initRec()
  writeInteger(tasAddr + 0x00, 0)
  for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
  for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
  for i = 0, MAX - 1 do writeBytes(inputLog + i, 0) end
  writeInteger(tasAddr + 0x04, -1)  -- record_start_frame (latched by cave)
  writeInteger(tasAddr + 0x30, 6)   -- inject_mode 6
  writeInteger(tasAddr + 0x40, -1)  -- dedup guard
  writeInteger(tasAddr + 0x44, -1)  -- dedup guard
  writeInteger(tasAddr + 0x5C, 0)   -- input source 0
  writeInteger(tasAddr + 0x520, 0)  -- natural ticks
  writeInteger(tasAddr + 0x534, getAddress("user32.GetAsyncKeyState"))
end

-- ============================================================================
-- SETUP: Open Pico + verify HID
-- ============================================================================
local picoOk, picoErr = pico.open(7)
if not picoOk then
  picoOk = pico.open(8)
  if not picoOk then picoOk = pico.open(6) end
end
if not picoOk then
  return cleanup("ERROR: Pico open failed: " .. tostring(picoErr))
end
if not pico.isHidAlive() then
  return cleanup("ERROR: Pico HID dead (GAKS=0) — replug USB")
end
sleep(500)
pico.send(0x00)
sleep(200)

-- ============================================================================
-- PHASE 1: BASELINE — REC with NO input (straight run)
-- ============================================================================
log("=== PHASE 1: BASELINE (no input) ===")
initRec()

local f5ok, f5frame = sendF5()
if not f5ok then return cleanup("ERROR BASELINE F5: " .. tostring(f5frame)) end

-- Release all keys, ensure no Pico input
pico.send(0x00)

writeInteger(tasAddr, 1)  -- REC mode
log(string.format("BASELINE REC started, frame=%d", getFrame()))

if not waitForRecCount(MAX, 120000) then
  writeInteger(tasAddr, 0)
  return cleanup("ERROR: BASELINE REC did not reach " .. MAX .. " ticks")
end
writeInteger(tasAddr, 0)
sleep(100)

-- Save baseline coords
local baseX = {}
local baseZ = {}
local baseStartFrame = readInteger(tasAddr + 0x04) or 0
for i = 0, MAX - 1 do
  baseX[i] = readFloat(coordsAddr + i * 12) or 0
  baseZ[i] = readFloat(coordsAddr + i * 12 + 8) or 0
end
local baseTravel = baseZ[MAX-1] - baseZ[0]
results[#results+1] = string.format("BASELINE: travel=%.3f startFrame=%d", baseTravel, baseStartFrame)
log(results[#results])

if math.abs(baseTravel) < 5 then
  return cleanup(table.concat(results, "\n") .. "\nERROR: Player barely moved in baseline")
end

-- ============================================================================
-- PHASE 2: RECORD — REC with Pico steering (real HID input)
-- ============================================================================
log("=== PHASE 2: RECORD (Pico steering) ===")
initRec()

f5ok, f5frame = sendF5()
if not f5ok then return cleanup(table.concat(results, "\n") .. "\nERROR REC F5: " .. tostring(f5frame)) end

-- Make sure no keys are pressed before starting
pico.send(0x00)
sleep(100)

writeInteger(tasAddr, 1)  -- REC mode
log(string.format("RECORD REC started, frame=%d", getFrame()))

-- Wait for race to start (first ~100 ticks are pre-race)
if not waitForRecCount(100, 30000) then
  writeInteger(tasAddr, 0)
  return cleanup(table.concat(results, "\n") .. "\nERROR: REC stalled before tick 100")
end

-- Steer with Pico: LEFT 1s, RIGHT 1s, LEFT 1s, RIGHT 1s, release
log("Pico steering: LEFT")
pico.send(0x01)  -- LEFT
sleep(1000)

if not isGameAlive(2000) then
  pico.send(0x00)
  writeInteger(tasAddr, 0)
  return cleanup(table.concat(results, "\n") .. "\nERROR: crash during LEFT steer")
end

log("Pico steering: RIGHT")
pico.send(0x02)  -- RIGHT
sleep(1000)

if not isGameAlive(2000) then
  pico.send(0x00)
  writeInteger(tasAddr, 0)
  return cleanup(table.concat(results, "\n") .. "\nERROR: crash during RIGHT steer")
end

log("Pico steering: LEFT")
pico.send(0x01)  -- LEFT
sleep(1000)

log("Pico steering: RIGHT")
pico.send(0x02)  -- RIGHT
sleep(1000)

-- Release
pico.send(0x00)
log("Pico steering: released")

-- Wait for recording to reach MAX
if not waitForRecCount(MAX, 120000) then
  writeInteger(tasAddr, 0)
  local count = readInteger(tasAddr + 0x08) or 0
  return cleanup(table.concat(results, "\n") .. "\nERROR: REC stalled at " .. count .. "/" .. MAX)
end
writeInteger(tasAddr, 0)
sleep(100)

-- Read recording results
local recCount = readInteger(tasAddr + 0x08) or 0
local recStartFrame = readInteger(tasAddr + 0x04) or 0

-- Save REC coords
local recX = {}
local recZ = {}
for i = 0, MAX - 1 do
  recX[i] = readFloat(coordsAddr + i * 12) or 0
  recZ[i] = readFloat(coordsAddr + i * 12 + 8) or 0
end

-- Count non-zero inputs and transitions
local nz = 0
local trans = 0
local prevM = -1
for i = 0, recCount - 1 do
  local b = readBytes(inputLog + i, 1, true)
  local v = b and b[1] or 0
  if v ~= 0 then nz = nz + 1 end
  if v ~= prevM then trans = trans + 1; prevM = v end
end

local recTravel = recZ[MAX-1] - recZ[0]
results[#results+1] = string.format("RECORD: count=%d nz=%d trans=%d travel=%.3f startFrame=%d",
  recCount, nz, trans, recTravel, recStartFrame)
log(results[#results])

if nz == 0 then
  return cleanup(table.concat(results, "\n") .. "\nERROR: No input recorded — Pico HID not reaching game")
end

-- Check BASELINE vs RECORD X divergence (steering must change path)
local maxBaseVsRecX = 0
for i = 0, MAX - 1 do
  if baseZ[i] ~= 0 and recZ[i] ~= 0 then
    local dx = math.abs(recX[i] - baseX[i])
    if dx > maxBaseVsRecX then maxBaseVsRecX = dx end
  end
end
results[#results+1] = string.format("STEER_CHECK: baseVsRec_maxDeltaX=%.3f STEERING=%s",
  maxBaseVsRecX, maxBaseVsRecX > 1.0 and "YES" or "NO")
log(results[#results])

-- ============================================================================
-- PHASE 3: PLAYBACK — PLAY from recorded input, Pico CLOSED
-- ============================================================================
log("=== PHASE 3: PLAYBACK (no Pico) ===")

-- F5 restart (need Pico for this)
f5ok, f5frame = sendF5()
if not f5ok then return cleanup(table.concat(results, "\n") .. "\nERROR PLAY F5: " .. tostring(f5frame)) end

-- CLOSE PICO before playback — proves no Pico input during PLAY
pico.send(0x00)
pico.close()
log("Pico CLOSED before playback")

-- Setup PLAY
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x38, recStartFrame)  -- use same start frame as REC
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x5C, 0)
writeInteger(tasAddr + 0x520, 0)  -- natural ticks
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

writeInteger(tasAddr, 2)  -- PLAY mode
local playStart = os.clock()
log(string.format("PLAY started, frame=%d", getFrame()))

if not waitForPlayPos(MAX - 2, 120000) then
  writeInteger(tasAddr, 0)
  local pos = readInteger(tasAddr + 0x0C) or 0
  return cleanup(table.concat(results, "\n") .. "\nERROR: PLAY stalled at pos " .. pos)
end
writeInteger(tasAddr, 0)
local playElapsed = os.clock() - playStart
sleep(100)

-- Calculate REC vs PLAY drift (must be zero)
local maxDriftZ = 0
local maxDriftX = 0
local firstDrift = -1
for i = 1, MAX - 1 do
  local px = readFloat(playCoords + i * 12) or 0
  local pz = readFloat(playCoords + i * 12 + 8) or 0
  if recZ[i] ~= 0 and pz ~= 0 then
    local dz = math.abs(pz - recZ[i])
    local dx = math.abs(px - recX[i])
    if dz > maxDriftZ then maxDriftZ = dz end
    if dx > maxDriftX then maxDriftX = dx end
    if firstDrift == -1 and (dz > 0.001 or dx > 0.001) then firstDrift = i end
  end
end

-- Check PLAY vs BASELINE X divergence (playback must also differ from baseline)
local maxPlayVsBaseX = 0
for i = 0, MAX - 1 do
  local px = readFloat(playCoords + i * 12) or 0
  if baseZ[i] ~= 0 and px ~= 0 then
    local dx = math.abs(px - baseX[i])
    if dx > maxPlayVsBaseX then maxPlayVsBaseX = dx end
  end
end

local playFps = playElapsed > 0 and MAX / playElapsed or 0
results[#results+1] = string.format("PLAY: driftZ=%.9f driftX=%.6f firstDrift=%d %.0ffps(%.1fs)",
  maxDriftZ, maxDriftX, firstDrift, playFps, playElapsed)
results[#results+1] = string.format("PLAY_VS_BASE: maxDeltaX=%.3f REPLAY_STEERED=%s",
  maxPlayVsBaseX, maxPlayVsBaseX > 1.0 and "YES" or "NO")

-- Final verdict
local steeringWorks = maxBaseVsRecX > 1.0
local replaySteered = maxPlayVsBaseX > 1.0
local zeroDrift = maxDriftZ < 0.001 and maxDriftX < 0.001
results[#results+1] = string.format("VERDICT: steering=%s replay_steered=%s zero_drift=%s",
  steeringWorks and "PASS" or "FAIL",
  replaySteered and "PASS" or "FAIL",
  zeroDrift and "PASS" or "FAIL")

log(table.concat(results, "\n"))

-- cleanup without pico (already closed)
writeInteger(tasAddr + 0x520, 0)
writeInteger(tasAddr + 0x00, 0)
if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
print = origPrint
return table.concat(results, "\n")
