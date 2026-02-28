-- _full_drift_test.lua: Complete automated REC/PLAY drift test v12
-- Uses Pico F5 for restart, mode 6 for input injection
-- Tests: steered REC, no-input baseline, 3 playback trials
-- Requires: caves installed, Pico on COM6, game running + focused
--
-- Robustness:
--   - isGameAlive(3000): detects crash/freeze (frame stuck for 3s)
--   - sendF5(): verifies frame actually drops below 1500, retries 3x
--   - All wait loops have crash detection
--   - force_fixed_tick enabled before F5 for consistent frame rate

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

local function cleanup(msg)
  if _picoHandle then pcall(function() _picoHandle.close() end) end
  writeInteger(getAddress("tasState") + 0x520, 0)  -- force_fixed_tick OFF
  writeInteger(getAddress("tasState") + 0x00, 0)   -- mode OFF
  log("CLEANUP: " .. tostring(msg))
  if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
  print = origPrint
  return msg
end

local tasAddr = getAddress("tasState")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")
local replCap = getAddress("replayCapture")
local MAX = 300
local START_FRAME = 2000
local results = {}

-- ============================================================================
-- BASE FUNCTIONS
-- ============================================================================

-- Get the current replay frame counter.
-- Returns frame number, or -1 if replay pointer is invalid.
local function getFrame()
  local replay = readInteger(replCap)
  if not replay or replay == 0 then return -1 end
  return readInteger(replay + 0x14) or -1
end

-- Check if the game is alive (frame counter advancing).
-- Returns true + latest_frame if frame advances within timeout_ms.
-- Returns false + last_frame if stuck (crash or race ended).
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

-- Focus the game window.
-- Uses PowerShell Alt-key trick + SetForegroundWindow, then verifies
-- the game is actually ticking (frame counter advancing).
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
  -- Wait and verify game is actually ticking
  for attempt = 1, 10 do
    sleep(500)
    local alive, frm = isGameAlive(1000)
    log(string.format("  focusGame wait %d: alive=%s frame=%d fg=%d", attempt, tostring(alive), frm or -1, getForegroundWindow() or 0))
    if alive then return true end
  end
  return false
end

-- Open Pico serial
local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
local ok, err = pico.open(6)
if not ok then return cleanup("ERROR: Pico open failed: " .. tostring(err)) end
_picoHandle = pico  -- for cleanup

-- Send F5 via Pico and VERIFY the game restarted (frame < 1500).
-- Calls focusGame() first since CE Lua steals focus.
-- Returns: true, frame   on success
--          false, reason  on failure (including crash detection)
local function sendF5()
  local frameBefore = getFrame()
  log(string.format("sendF5() frameBefore=%d", frameBefore))

  for attempt = 1, 3 do
    -- Focus first (game may be paused due to CE stealing focus)
    focusGame()

    -- Check if game is alive after focus
    local alive, f = isGameAlive(3000)
    if not alive then
      log(string.format("  sendF5 attempt %d: game not ticking (frame=%d)", attempt, f))
    else
      -- Game is alive — send F5
      log(string.format("  sendF5 attempt %d: alive, sending F5 (frame=%d)", attempt, f))
      pico.sendF5()
      sleep(2000)

      local frameAfter = getFrame()
      log(string.format("  sendF5 attempt %d: frameAfter=%d", attempt, frameAfter))
      if frameAfter >= 0 and frameAfter < 1500 then
        return true, frameAfter
      end

      -- Is game still alive after F5?
      local stillAlive, f2 = isGameAlive(3000)
      if not stillAlive then
        return false, string.format("game crashed after F5 attempt %d (frame stuck at %d)", attempt, f2)
      end
    end
  end

  return false, string.format("F5 did not restart (frame=%d after 3 attempts, was %d)", getFrame(), frameBefore)
end

-- Wait for recorded_count to reach target, with crash detection.
-- Returns: true   if target reached
--          false  if timeout or crash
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
      if stallStart > 5000 then return false end  -- stalled 5s = likely crash
    else
      stallStart = 0
      lastCount = count
    end
    sleep(50); elapsed = elapsed + 50
  end
  return false
end

-- Wait for playback_pos to reach target, with crash detection.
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
      if stallStart > 5000 then return false end
    else
      stallStart = 0
      lastPos = pos
    end
    sleep(50); elapsed = elapsed + 50
  end
  return false
end

-- Phase 0 removed: buffer check was unreliable during CE Lua execution.
-- The cave reads GAKS (not the buffer), and the baseline comparison (Phase 2)
-- detects if steering actually worked.

-- ============================================================================
-- PHASE 1: STEERED RECORDING
-- ============================================================================
-- Enable force_fixed_tick for consistent frame rate
writeInteger(tasAddr + 0x520, 1)

-- Zero tasState header (preserve 0x500+ function pointers)
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end

writeInteger(tasAddr + 0x30, 6)            -- injectMode = 6
writeInteger(tasAddr + 0x04, START_FRAME)  -- rec start frame
writeInteger(tasAddr + 0x40, -1)           -- rec dedup
writeInteger(tasAddr + 0x44, -1)           -- play dedup
writeInteger(tasAddr + 0x508, 0)           -- poslock off

-- F5 restart
local recF5ok, recF5frame = sendF5()
if not recF5ok then
  return cleanup(table.concat(results, "\n") .. "\nERROR: " .. tostring(recF5frame))
end

-- Activate recording (cave waits until game frame >= START_FRAME)
writeInteger(tasAddr, 1)
local recStart = os.clock()
log(string.format("REC started, mode=%d frame=%d fg=%d", readInteger(tasAddr) or -1, getFrame(), getForegroundWindow() or 0))

-- Steer with Pico during recording
local edges = {
  {30, 0x01}, {60, 0x00},
  {100, 0x02}, {130, 0x00},
  {170, 0x01}, {200, 0x00},
  {240, 0x02}, {270, 0x00},
}
-- Read game input state for diagnostics
local ctx = readInteger(getAddress("Supreme_Game.dll") + 0x1D5450)
local kbObj = ctx and readInteger(ctx + 0x530) or 0
local gameBuf = (kbObj ~= 0) and readInteger(kbObj + 0x30) or 0

local function readInputState()
  if gameBuf == 0 or ctx == 0 then return "no_ctx" end
  local bufL = readBytes(gameBuf + 0x3A, 1) or 0   -- buffer LEFT
  local bufR = readBytes(gameBuf + 0x3B, 1) or 0   -- buffer RIGHT
  local actL = readInteger(ctx + 0xC4) or 0         -- action LEFT dword
  local actR = readInteger(ctx + 0xCC) or 0         -- action RIGHT dword
  return string.format("buf[L=%d R=%d] act[L=%d R=%d]", bufL, bufR, actL, actR)
end

local ei = 1
local recOk = false
local t = 0
local lastLogCount = -1
while t < 120000 do
  local count = readInteger(tasAddr + 0x08) or 0
  if count >= MAX then recOk = true; break end
  while ei <= #edges and count >= edges[ei][1] do
    log(string.format("  edge: count=%d send(0x%02X) fg=%d %s", count, edges[ei][2], getForegroundWindow() or 0, readInputState()))
    pico.send(edges[ei][2])
    -- Check state 50ms after send
    sleep(50); t = t + 50
    log(string.format("  post-edge: %s", readInputState()))
    ei = ei + 1
  end
  -- Log progress every 50 frames
  if count >= lastLogCount + 50 then
    log(string.format("  rec count=%d frame=%d fg=%d %s", count, getFrame(), getForegroundWindow() or 0, readInputState()))
    lastLogCount = count
  end
  sleep(5); t = t + 5
end
pico.send(0x00)
log(string.format("REC done: ok=%s count=%d elapsed=%.1fs", tostring(recOk), readInteger(tasAddr + 0x08) or 0, os.clock() - recStart))
writeInteger(tasAddr, 0)
local recElapsed = os.clock() - recStart
sleep(100)

if not recOk then
  return cleanup(table.concat(results, "\n") .. "\nERROR: Recording did not complete (timeout)")
end

-- Verify recording
local nz = 0; local prevM = 0; local trans = 0
for i = 0, MAX - 1 do
  local m = readBytes(tasAddr + 0x100 + i, 1) or 0
  if m ~= 0 then nz = nz + 1 end
  if m ~= prevM then trans = trans + 1; prevM = m end
end
local z0 = readFloat(coordsAddr + 8)
local zLast = readFloat(coordsAddr + (MAX-1) * 12 + 8)
local travel = zLast - z0
local recFps = recElapsed > 0 and MAX / recElapsed or 0
results[#results+1] = string.format("REC: nz=%d trans=%d travel=%.3f f5frame=%d %.0ffps(%.1fs)", nz, trans, travel, recF5frame, recFps, recElapsed)

if nz == 0 then return cleanup(table.concat(results, "\n") .. "\nERROR: No input recorded!") end
if math.abs(travel) < 5 then return cleanup(table.concat(results, "\n") .. "\nERROR: Player barely moved") end

-- Save steered Z values and input log
local recZ = {}
local recInput = {}
for i = 0, MAX - 1 do
  recZ[i] = readFloat(coordsAddr + i * 12 + 8)
  recInput[i] = readBytes(tasAddr + 0x100 + i, 1) or 0
end

-- ============================================================================
-- PHASE 2: NO-INPUT BASELINE (prove steering has an effect)
-- ============================================================================
for i = 0, 0xFF do writeBytes(tasAddr + i, 0) end
for i = 0, MAX * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
writeInteger(tasAddr + 0x30, 6)
writeInteger(tasAddr + 0x04, START_FRAME)
writeInteger(tasAddr + 0x40, -1)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x508, 0)

local baseF5ok, baseF5frame = sendF5()
if not baseF5ok then
  return cleanup(table.concat(results, "\n") .. "\nERROR: F5 failed for baseline: " .. tostring(baseF5frame))
end

writeInteger(tasAddr, 1)  -- record with no input
local baseStart = os.clock()
if not waitForRecCount(MAX, 120000) then
  writeInteger(tasAddr, 0)
  return cleanup(table.concat(results, "\n") .. "\nERROR: Baseline recording did not complete")
end
writeInteger(tasAddr, 0)
local baseElapsed = os.clock() - baseStart
sleep(100)

local baseZ = {}
for i = 0, MAX - 1 do baseZ[i] = readFloat(coordsAddr + i * 12 + 8) end
local baseTravel = baseZ[MAX-1] - baseZ[0]
local baseFps = baseElapsed > 0 and MAX / baseElapsed or 0
results[#results+1] = string.format("BASELINE: travel=%.3f %.0ffps(%.1fs)", baseTravel, baseFps, baseElapsed)

-- Compare steered vs baseline
local maxZdiff = 0; local firstDiffFrame = -1
for i = 0, MAX - 1 do
  local d = math.abs(recZ[i] - baseZ[i])
  if d > maxZdiff then maxZdiff = d end
  if firstDiffFrame == -1 and d > 0.01 then firstDiffFrame = i end
end
local steeringWorks = maxZdiff > 0.1
results[#results+1] = string.format("STEER_VS_BASE: maxZdiff=%.6f firstDiff@%d %s",
  maxZdiff, firstDiffFrame, steeringWorks and "STEERING_WORKS" or "STEERING_BROKEN")

if not steeringWorks then
  return cleanup(table.concat(results, "\n") .. "\nFAIL: Steering had no effect on trajectory!")
end

-- ============================================================================
-- PHASE 3: RESTORE STEERED RECORDING + PLAYBACK TRIALS
-- ============================================================================
-- Restore the steered input log and coords (wiped by baseline phase)
for i = 0, MAX - 1 do
  writeBytes(tasAddr + 0x100 + i, recInput[i])
  writeFloat(coordsAddr + i * 12 + 8, recZ[i])
end
writeInteger(tasAddr + 0x08, MAX)

-- Helper: run one playback trial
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
  for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

  local f5ok, f5frame = sendF5()
  if not f5ok then return label .. ": ERROR F5 failed: " .. tostring(f5frame) end

  writeInteger(tasAddr, 2)  -- start playback
  local playStart = os.clock()

  if not waitForPlayPos(MAX - 2, 120000) then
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

  local playFps = playElapsed > 0 and MAX / playElapsed or 0
  return string.format("%s: drift=%.9f rel=%.6f off=%.3f idx=%d driftAt=%d %.0ffps(%.1fs)",
    label, maxAbs, maxRel, initOff, finalIdx, firstDrift, playFps, playElapsed)
end

results[#results+1] = runPlayback("PLAY1", recZ)
results[#results+1] = runPlayback("PLAY2", recZ)
results[#results+1] = runPlayback("PLAY3", recZ)

-- PHASE 4: DIRECT +3940 TRIAL (inject_mode=9, v0x26022809)
-- Compare direct handler calls vs fullwm to see if Cave 1D fix works
local function runPlaybackMode(label, mode, recZ_ref)
  writeInteger(tasAddr + 0x00, 0)
  writeInteger(tasAddr + 0x38, START_FRAME)
  writeInteger(tasAddr + 0x0C, 0)
  writeInteger(tasAddr + 0x18, 0)
  writeInteger(tasAddr + 0x44, -1)
  writeInteger(tasAddr + 0x48, 0)
  writeInteger(tasAddr + 0x508, 0)
  writeInteger(tasAddr + 0x50C, 0)
  writeInteger(tasAddr + 0x30, mode)
  -- Reset diag counters
  writeInteger(tasAddr + 0xAC, 0)  -- fullwm_entries
  writeInteger(tasAddr + 0xF8, 0)  -- direct_entries
  writeInteger(tasAddr + 0xFC, 0)  -- direct_calls
  writeInteger(tasAddr + 0xC0, 0)  -- blocked
  for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end

  local f5ok, f5frame = sendF5()
  if not f5ok then return label .. ": ERROR F5 failed: " .. tostring(f5frame) end

  writeInteger(tasAddr, 2)
  local playStart = os.clock()

  if not waitForPlayPos(MAX - 2, 120000) then
    writeInteger(tasAddr, 0)
    return label .. ": ERROR playback did not complete"
  end

  local finalIdx = readInteger(tasAddr + 0x0C)
  writeInteger(tasAddr, 0)
  local playElapsed = os.clock() - playStart
  sleep(100)

  local maxAbs = 0; local maxRel = 0; local firstDrift = -1
  local pz0 = readFloat(playCoords + 8)
  local initOff = pz0 - recZ_ref[0]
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

  local fullwm = readInteger(tasAddr + 0xAC) or 0
  local direct = readInteger(tasAddr + 0xF8) or 0
  local directCalls = readInteger(tasAddr + 0xFC) or 0
  local blocked = readInteger(tasAddr + 0xC0) or 0
  local playFps = playElapsed > 0 and MAX / playElapsed or 0
  return string.format("%s: drift=%.9f rel=%.6f idx=%d driftAt=%d fullwm=%d direct=%d calls=%d blocked=%d %.0ffps(%.1fs)",
    label, maxAbs, maxRel, finalIdx, firstDrift, fullwm, direct, directCalls, blocked, playFps, playElapsed)
end

results[#results+1] = runPlaybackMode("DIRECT_M9", 9, recZ)

return cleanup(table.concat(results, "\n"))
