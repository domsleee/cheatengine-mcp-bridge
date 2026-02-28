-- _full_drift_test.lua: Complete automated REC/PLAY drift test v13
-- Tests zero drift at NATURAL (variable) tick rate — no force_fixed_tick during REC/PLAY.
-- Uses Pico HID for F5 restart (never CE keyDown, which causes drift).
-- Straight-run test (no steering input) to isolate tick-count variability.
--
-- Requires: caves installed, game running + focused, Pico plugged in on COM6
--
-- Expected result: if per-tick delta (0.01s) is deterministic regardless of
-- how ticks are grouped into render frames, drift should be zero.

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

local function cleanup(msg)
  writeInteger(getAddress("tasState") + 0x520, 0)  -- force_fixed_tick OFF
  writeInteger(getAddress("tasState") + 0x00, 0)   -- mode OFF
  pico.close()
  log("CLEANUP: " .. tostring(msg))
  if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
  print = origPrint
  return msg
end

local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 500
local START_FRAME = 500
local results = {}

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

-- Send F5 via Pico HID and verify game restarted (frame < 1500).
-- No force_fixed_tick — game runs at natural speed throughout.
local function sendF5()
  local frameBefore = getFrame()
  log(string.format("sendF5() frameBefore=%d", frameBefore))

  -- Ensure Pico COM port is alive
  if not pico.ensureAlive() then
    return false, "Pico COM port dead"
  end

  for attempt = 1, 3 do
    focusGame()

    local alive, f = isGameAlive(3000)
    if not alive then
      log(string.format("  sendF5 attempt %d: game not ticking (frame=%d)", attempt, f))
    else
      log(string.format("  sendF5 attempt %d: alive, sending Pico F5 (frame=%d)", attempt, f))
      pico.sendF5()
      sleep(2000)

      local frameAfter = getFrame()
      log(string.format("  sendF5 attempt %d: frameAfter=%d", attempt, frameAfter))
      if frameAfter >= 0 and frameAfter < 1500 then
        return true, frameAfter
      end

      local stillAlive, f2 = isGameAlive(3000)
      if not stillAlive then
        return false, string.format("game crashed after F5 attempt %d (frame stuck at %d)", attempt, f2)
      end
    end
  end

  return false, string.format("F5 did not restart (frame=%d after 3 attempts, was %d)", getFrame(), frameBefore)
end

local function waitForRecCount(target, timeout_ms)
  timeout_ms = timeout_ms or 60000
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
  timeout_ms = timeout_ms or 60000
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

-- ============================================================================
-- SETUP: Open Pico + verify HID once upfront
-- ============================================================================
local picoOk, picoErr = pico.open(7)
if not picoOk then
  if not pico.ensureAlive() then
    return cleanup("ERROR: Pico open failed and recovery failed: " .. tostring(picoErr))
  end
end
if not pico.isHidAlive() then
  return cleanup("ERROR: Pico HID dead (GAKS=0) — replug USB")
end
-- Wait for the isHidAlive LEFT press to fully clear from key state
sleep(500)
pico.send(0x00)
sleep(200)

-- ============================================================================
-- PHASE 1: SYNTHETIC INPUT LOG (no REC phase)
-- ============================================================================
-- Write steering input directly into the input log, then do a straight-run
-- REC to capture baseline coords. This eliminates all REC-side input asymmetry.
writeInteger(tasAddr + 0x520, 0)  -- NATURAL tick rate

-- Zero tasState header (preserve 0x500+ function pointers)
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end

-- Write synthetic input log: alternating LEFT/RIGHT every STEER_INTERVAL ticks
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
  writeBytes(tasAddr + 0x100 + i, currentMask)
  if currentMask ~= 0 then nz = nz + 1 end
  if currentMask ~= prevM then trans = trans + 1; prevM = currentMask end
end
writeInteger(tasAddr + 0x08, MAX)  -- set rec count

-- Setup for first playback (which serves as our "REC" baseline)
writeInteger(tasAddr + 0x30, 6)            -- injectMode = 6
writeInteger(tasAddr + 0x38, START_FRAME)  -- play start frame
writeInteger(tasAddr + 0x0C, 0)            -- play position
writeInteger(tasAddr + 0x18, 0)            -- prev mask
writeInteger(tasAddr + 0x44, -1)           -- play dedup
writeInteger(tasAddr + 0x48, 0)
writeInteger(tasAddr + 0x508, 0)           -- poslock off
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x5C, 0)            -- inputSource=0

-- F5 restart via Pico HID
local recF5ok, recF5frame = sendF5()
if not recF5ok then
  return cleanup(table.concat(results, "\n") .. "\nERROR: " .. tostring(recF5frame))
end

-- Run baseline playback to capture reference coords
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
writeInteger(tasAddr, 2)  -- PLAY mode
local recStart = os.clock()
log(string.format("BASELINE play started, mode=%d fft=%d frame=%d",
  readInteger(tasAddr) or -1, readInteger(tasAddr + 0x520) or -1, getFrame()))

if not waitForPlayPos(MAX - 2, 300000) then
  writeInteger(tasAddr, 0)
  return cleanup(table.concat(results, "\n") .. "\nERROR: Baseline playback did not complete")
end
writeInteger(tasAddr, 0)
local recElapsed = os.clock() - recStart
sleep(100)

-- Verify baseline (playback writes to playCoords)
local z0 = readFloat(playCoords + 8)
local zLast = readFloat(playCoords + (MAX-1) * 12 + 8)
local travel = zLast - z0
local recFps = recElapsed > 0 and MAX / recElapsed or 0
results[#results+1] = string.format("BASELINE: nz=%d trans=%d travel=%.3f f5frame=%d %.0ffps(%.1fs)",
  nz, trans, travel, recF5frame, recFps, recElapsed)

if math.abs(travel) < 5 then return cleanup(table.concat(results, "\n") .. "\nERROR: Player barely moved") end

-- Save baseline coords (from coordsAddr — playback writes to playCoords, but
-- for baseline we need to copy from wherever Cave 2 stored them)
-- Actually, playback writes to playCoords. Let me use playCoords as baseline.
local recZ = {}
for i = 0, MAX - 1 do
  recZ[i] = readFloat(playCoords + i * 12 + 8)
end

-- ============================================================================
-- PLAYBACK TRIALS (also at natural tick rate)
-- ============================================================================
local function runPlayback(label, recZ_ref)
  writeInteger(tasAddr + 0x00, 0)
  writeInteger(tasAddr + 0x38, START_FRAME)
  writeInteger(tasAddr + 0x0C, 0)
  writeInteger(tasAddr + 0x18, 0)
  writeInteger(tasAddr + 0x44, -1)
  writeInteger(tasAddr + 0x48, 0)
  writeInteger(tasAddr + 0x508, 0)
  writeInteger(tasAddr + 0x50C, 0)
  writeInteger(tasAddr + 0x30, 6)
  writeInteger(tasAddr + 0x5C, 0)            -- inputSource=0 (GAKS recording, Cave 1C blocks external)
  for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

  -- NATURAL tick rate for playback too
  writeInteger(tasAddr + 0x520, 0)

  -- Reset tick diagnostics
  writeInteger(tasAddr + 0x524, 0)
  writeInteger(tasAddr + 0x528, 0)

  local f5ok, f5frame = sendF5()
  if not f5ok then return label .. ": ERROR F5 failed: " .. tostring(f5frame) end



  writeInteger(tasAddr, 2)  -- start playback
  local playStart = os.clock()

  if not waitForPlayPos(MAX - 2, 300000) then
    writeInteger(tasAddr, 0)
    return label .. ": ERROR playback did not complete (crash or timeout)"
  end

  local finalIdx = readInteger(tasAddr + 0x0C)
  writeInteger(tasAddr, 0)
  local playElapsed = os.clock() - playStart
  sleep(100)

  -- Calculate drift
  local pz0 = readFloat(playCoords + 8)
  local initOff = pz0 - recZ_ref[0]
  local maxAbs = 0; local maxRel = 0; local firstDrift = -1
  for i = 0, MAX - 1 do
    local pz = readFloat(playCoords + i * 12 + 8)
    if recZ_ref[i] ~= 0 and pz ~= 0 then
      local d = math.abs(pz - recZ_ref[i])
      if d > maxAbs then maxAbs = d end
      local rel = math.abs((pz - recZ_ref[i]) - initOff)
      if rel > maxRel then maxRel = rel end
      if firstDrift == -1 and rel > 0.001 then firstDrift = i end
    end
  end

  local realTicks2 = readInteger(tasAddr + 0x524) or 0
  local forcedTicks2 = readInteger(tasAddr + 0x528) or 0
  local playFps = playElapsed > 0 and MAX / playElapsed or 0
  return string.format("%s: drift=%.9f rel=%.6f off=%.3f idx=%d driftAt=%d %.0ffps(%.1fs) realTicks=%d",
    label, maxAbs, maxRel, initOff, finalIdx, firstDrift, playFps, playElapsed, realTicks2)
end

results[#results+1] = runPlayback("PLAY1", recZ)
results[#results+1] = runPlayback("PLAY2", recZ)

return cleanup(table.concat(results, "\n"))
