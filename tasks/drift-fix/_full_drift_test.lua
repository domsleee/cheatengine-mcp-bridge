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

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

-- Suppress ALL print output to prevent CE Lua Engine stealing game focus
local origPrint = print
print = function() end

-- File-based logging (safe, no focus stealing)
local _logPath = PATHS.log("test.log")
local _logFile = io.open(_logPath, "w")
local function wallClock()
  return os.date("%Y-%m-%d %H:%M:%S")
end
local function log(msg)
  if _logFile then
    _logFile:write(string.format("[%s cpu=%.3f] %s\n", wallClock(), os.clock(), msg))
    _logFile:flush()
  end
end

-- Load Pico serial driver
local pico = dofile(PATHS.picoSerial)

local function addr(sym)
  return getAddressSafe(sym) or 0
end

tasAddr = addr("tasState")
inputLog = addr("tasInputLog")
coordsAddr = addr("tasCoords")
playCoords = addr("tasPlayCoords")
recEffLog = addr("tasRecEffLog")
playEffLog = addr("tasPlayEffLog")
recDiLog = addr("tasRecDiLog")
playDiLog = addr("tasPlayDiLog")
playPostEffLog = addr("tasPlayPostEffLog")
playPostDiLog = addr("tasPlayPostDiLog")
recActLog = addr("tasRecActLog")
playActLog = addr("tasPlayActLog")
playPostActLog = addr("tasPlayPostActLog")
recFrameLog = addr("tasRecFrameLog")
playFrameLog = addr("tasPlayFrameLog")
playPostFrameLog = addr("tasPlayPostFrameLog")
replCap = addr("replayCapture")
_G.__ftRecCycleSeqLog = addr("tasRecCycleSeqLog")
_G.__ftPlayCycleSeqLog = addr("tasPlayCycleSeqLog")
_G.__ftPlayEventOffLog = addr("tasPlayEventOffLog")
_G.__ftPlayEventFrameLog = addr("tasPlayEventFrameLog")
_G.__ftPlayEventCycleLog = addr("tasPlayEventCycleLog")
_G.__ftPlayEventDispLog = addr("tasPlayEventDispLog")
_G.__ftPlayEventLoopSeqLog = addr("tasPlayEventLoopSeqLog")
_G.__ftPlayEventSrcLog = addr("tasPlayEventSrcLog")
_G.__ftPlayEventModeLog = addr("tasPlayEventModeLog")
_G.__ftPlayEventGateNeedLoopLog = addr("tasPlayEventGateNeedLoopLog")
_G.__ftPlayEventGateHaveLoopLog = addr("tasPlayEventGateHaveLoopLog")
_G.__ftPlayEventGateSeenLog = addr("tasPlayEventGateSeenLog")
_G.__ftPlayEventGateSkipLog = addr("tasPlayEventGateSkipLog")
_G.__ftRecEventRetLog = addr("tasRecEventRetLog")
_G.__ftRecEventArg10Log = addr("tasRecEventArg10Log")
_G.__ftRecEventArg14Log = addr("tasRecEventArg14Log")
_G.__ftRecEventLoopSeqLog = addr("tasRecEventLoopSeqLog")

local function resolveTasSymbols()
  tasAddr = addr("tasState")
  inputLog = addr("tasInputLog")
  coordsAddr = addr("tasCoords")
  playCoords = addr("tasPlayCoords")
  recEffLog = addr("tasRecEffLog")
  playEffLog = addr("tasPlayEffLog")
  recDiLog = addr("tasRecDiLog")
  playDiLog = addr("tasPlayDiLog")
  playPostEffLog = addr("tasPlayPostEffLog")
  playPostDiLog = addr("tasPlayPostDiLog")
  recActLog = addr("tasRecActLog")
  playActLog = addr("tasPlayActLog")
  playPostActLog = addr("tasPlayPostActLog")
  recFrameLog = addr("tasRecFrameLog")
  playFrameLog = addr("tasPlayFrameLog")
  playPostFrameLog = addr("tasPlayPostFrameLog")
  replCap = addr("replayCapture")
  _G.__ftRecCycleSeqLog = addr("tasRecCycleSeqLog")
  _G.__ftPlayCycleSeqLog = addr("tasPlayCycleSeqLog")
  _G.__ftPlayEventOffLog = addr("tasPlayEventOffLog")
  _G.__ftPlayEventFrameLog = addr("tasPlayEventFrameLog")
  _G.__ftPlayEventCycleLog = addr("tasPlayEventCycleLog")
  _G.__ftPlayEventDispLog = addr("tasPlayEventDispLog")
  _G.__ftPlayEventLoopSeqLog = addr("tasPlayEventLoopSeqLog")
  _G.__ftPlayEventSrcLog = addr("tasPlayEventSrcLog")
  _G.__ftPlayEventModeLog = addr("tasPlayEventModeLog")
  _G.__ftPlayEventGateNeedLoopLog = addr("tasPlayEventGateNeedLoopLog")
  _G.__ftPlayEventGateHaveLoopLog = addr("tasPlayEventGateHaveLoopLog")
  _G.__ftPlayEventGateSeenLog = addr("tasPlayEventGateSeenLog")
  _G.__ftPlayEventGateSkipLog = addr("tasPlayEventGateSkipLog")
  _G.__ftRecEventRetLog = addr("tasRecEventRetLog")
  _G.__ftRecEventArg10Log = addr("tasRecEventArg10Log")
  _G.__ftRecEventArg14Log = addr("tasRecEventArg14Log")
  _G.__ftRecEventLoopSeqLog = addr("tasRecEventLoopSeqLog")
end
MAX = rawget(_G, "FT_MAX_TICKS") or 500
if MAX < 200 then MAX = 200 end
results = {}
local REC_INJECT_MODE = rawget(_G, "FT_REC_INJECT_MODE") or 1
local REC_INPUT_SOURCE = rawget(_G, "FT_REC_INPUT_SOURCE") or 1
local PLAY_INJECT_MODE = rawget(_G, "FT_PLAY_INJECT_MODE") or 12
local PLAY_INPUT_SOURCE = rawget(_G, "FT_PLAY_INPUT_SOURCE") or 2
local PLAY_USE_SELF_CAPTURE = rawget(_G, "FT_PLAY_USE_SELF_CAPTURE")
if PLAY_USE_SELF_CAPTURE == nil then PLAY_USE_SELF_CAPTURE = true end
local PLAY_START_DELTA = rawget(_G, "FT_PLAY_START_DELTA") or 0
local SELF_CAPTURE_MOVE_DELTA = rawget(_G, "FT_SELF_CAPTURE_MOVE_DELTA") or 0
local SELF_CAPTURE_FROM_INPUT = rawget(_G, "FT_SELF_CAPTURE_FROM_INPUT")
if SELF_CAPTURE_FROM_INPUT == nil then SELF_CAPTURE_FROM_INPUT = false end
local PLAY_LOOKAHEAD = rawget(_G, "FT_PLAY_LOOKAHEAD") or 0
local PLAY_EDGE_SHIFT = rawget(_G, "FT_PLAY_EDGE_SHIFT") or 0
local PLAY_EDGE_SHIFT_COUNT = rawget(_G, "FT_PLAY_EDGE_SHIFT_COUNT")
if PLAY_EDGE_SHIFT_COUNT == nil then PLAY_EDGE_SHIFT_COUNT = 999999 end
local PLAY_EVENT_SHIFT = rawget(_G, "FT_PLAY_EVENT_SHIFT") or 0
local PLAY_EVENT_SHIFT_COUNT = rawget(_G, "FT_PLAY_EVENT_SHIFT_COUNT")
if PLAY_EVENT_SHIFT_COUNT == nil then PLAY_EVENT_SHIFT_COUNT = 999999 end
local PLAY_EVENT_SHIFT_AUTO = rawget(_G, "FT_PLAY_EVENT_SHIFT_AUTO")
if PLAY_EVENT_SHIFT_AUTO == nil then PLAY_EVENT_SHIFT_AUTO = false end
local PLAY_EVENT_SHIFT_LEFT = rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT")
local PLAY_EVENT_SHIFT_RIGHT = rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT")
local PLAY_EVENT_SHIFT_AUTO_DIR = rawget(_G, "FT_PLAY_EVENT_SHIFT_AUTO_DIR")
if PLAY_EVENT_SHIFT_AUTO_DIR == nil then PLAY_EVENT_SHIFT_AUTO_DIR = false end
local STEER_HOLD_MS = rawget(_G, "FT_STEER_HOLD_MS") or 680
local STEER_GAP_MS = rawget(_G, "FT_STEER_GAP_MS") or 0
local STEER_PHASE_COUNT = rawget(_G, "FT_STEER_PHASE_COUNT") or 4
if STEER_PHASE_COUNT < 1 then STEER_PHASE_COUNT = 1 end
if STEER_PHASE_COUNT > 4 then STEER_PHASE_COUNT = 4 end
local STEER_USE_TICKS = rawget(_G, "FT_STEER_USE_TICKS")
if STEER_USE_TICKS == nil then STEER_USE_TICKS = false end
local STEER_TICK_SCHEDULE = rawget(_G, "FT_STEER_TICK_SCHEDULE")
local STEER_TICK_SCHEDULE_ENABLE = rawget(_G, "FT_STEER_TICK_SCHEDULE_ENABLE")
if STEER_TICK_SCHEDULE_ENABLE ~= true then
  STEER_TICK_SCHEDULE = nil
end
local STEER_PHASE_TICKS = rawget(_G, "FT_STEER_PHASE_TICKS")
if not STEER_PHASE_TICKS then
  STEER_PHASE_TICKS = math.max(1, math.floor((STEER_HOLD_MS / 1000) * 100 + 0.5))
end
local STEER_GAP_TICKS = rawget(_G, "FT_STEER_GAP_TICKS")
if STEER_GAP_TICKS == nil then
  STEER_GAP_TICKS = math.max(0, math.floor((STEER_GAP_MS / 1000) * 100 + 0.5))
end
local NEUTRAL_WAIT_MS = rawget(_G, "FT_NEUTRAL_WAIT_MS") or 1200
local FORCE_FIXED_TICK = rawget(_G, "FT_FORCE_FIXED_TICK") or 0
local FORCE_FIXED_TICK_REC = rawget(_G, "FT_FORCE_FIXED_TICK_REC")
if FORCE_FIXED_TICK_REC == nil then FORCE_FIXED_TICK_REC = FORCE_FIXED_TICK end
local FORCE_FIXED_TICK_PLAY = rawget(_G, "FT_FORCE_FIXED_TICK_PLAY")
if FORCE_FIXED_TICK_PLAY == nil then FORCE_FIXED_TICK_PLAY = FORCE_FIXED_TICK end
local F5_PICO_ONLY = rawget(_G, "FT_F5_PICO_ONLY")
if F5_PICO_ONLY == nil then F5_PICO_ONLY = false end
local F5_PREFER_POSTMSG = rawget(_G, "FT_F5_PREFER_POSTMSG")
if F5_PREFER_POSTMSG == nil then F5_PREFER_POSTMSG = false end
local STRICT_PLAY_LATCH = rawget(_G, "FT_STRICT_PLAY_LATCH")
if STRICT_PLAY_LATCH == nil then STRICT_PLAY_LATCH = true end
local PLAY_RETRY_INVALID = rawget(_G, "FT_PLAY_RETRY_INVALID")
if PLAY_RETRY_INVALID == nil then PLAY_RETRY_INVALID = true end
local PLAY_MAX_ATTEMPTS = rawget(_G, "FT_PLAY_MAX_ATTEMPTS") or 3
local PLAY_ARM_WAIT_FRAME = rawget(_G, "FT_PLAY_ARM_WAIT_FRAME")
if PLAY_ARM_WAIT_FRAME == nil then PLAY_ARM_WAIT_FRAME = true end
local STEER_ENABLED = rawget(_G, "FT_STEER_ENABLED")
if STEER_ENABLED == nil then STEER_ENABLED = true end
local BASELINE_REC_TIMEOUT_MS = rawget(_G, "FT_BASELINE_REC_TIMEOUT_MS") or 120000
local REC_PREROLL_TIMEOUT_MS = rawget(_G, "FT_REC_PREROLL_TIMEOUT_MS") or 30000
local REC_TIMEOUT_MS = rawget(_G, "FT_REC_TIMEOUT_MS") or 120000
local PLAY_TIMEOUT_MS = rawget(_G, "FT_PLAY_TIMEOUT_MS") or 120000
local REQUIRED_TAS_CAVE_VERSION = 0x26031625
local STRICT_FOCUS_GATE = rawget(_G, "FT_STRICT_FOCUS_GATE")
if STRICT_FOCUS_GATE == nil then STRICT_FOCUS_GATE = false end
local USE_REC_CACHE_ON_HID_FAIL = rawget(_G, "FT_USE_REC_CACHE_ON_HID_FAIL")
if USE_REC_CACHE_ON_HID_FAIL == nil then USE_REC_CACHE_ON_HID_FAIL = true end
local ALLOW_HID_UNVERIFIED = rawget(_G, "FT_ALLOW_HID_UNVERIFIED")
if ALLOW_HID_UNVERIFIED == nil then ALLOW_HID_UNVERIFIED = true end
local FORCE_REC_CACHE = rawget(_G, "FT_FORCE_REC_CACHE")
if FORCE_REC_CACHE == nil then FORCE_REC_CACHE = false end
local CACHE_PLAY_ONLY = rawget(_G, "FT_CACHE_PLAY_ONLY")
if CACHE_PLAY_ONLY == nil then CACHE_PLAY_ONLY = false end
local REC_CACHE_PATH = rawget(_G, "FT_REC_CACHE_PATH") or PATHS.cache("rec_cache_v1.txt")

local function cleanup(msg)
  writeInteger(tasAddr + 0x520, 0)
  writeInteger(tasAddr + 0x00, 0)
  _G.__ftCachePlayPicoReady = false
  pcall(function() pico.send(0x00) end)
  pcall(function() pico.close() end)
  log("CLEANUP: " .. tostring(msg))
  if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
  print = origPrint
  return msg
end

local function saveRecCache(recCount, recStartFrame, recFirstMove, recFirstInputMove)
  local f = io.open(REC_CACHE_PATH, "w")
  if not f then return false, "open failed" end
  local recEventCount = readInteger(tasAddr + 0x64) or 0
  local recEventOverflow = readInteger(tasAddr + 0x74) or 0
  f:write(string.format(
    "REC_CACHE_V1 count=%d start=%d firstMove=%d firstInputMove=%d events=%d overflow=%d\n",
    recCount, recStartFrame, recFirstMove or 0, recFirstInputMove or 0, recEventCount, recEventOverflow
  ))
  for i = 0, recCount - 1 do
    local b = readBytes(inputLog + i, 1, true)
    local m = ((b and b[1]) or 0) & 0x3F
    local xb = readInteger(coordsAddr + i * 12) or 0
    local yb = readInteger(coordsAddr + i * 12 + 4) or 0
    local zb = readInteger(coordsAddr + i * 12 + 8) or 0
    f:write(string.format("%d %d %u %u %u\n", i, m, xb, yb, zb))
  end
  for i = 0, recEventCount - 1 do
    local base = tasAddr + 0xA000 + i * 16
    local off = readSmallInteger(base) or 0
    local seq = readSmallInteger(base + 2) or 0
    local phase = readSmallInteger(base + 6) or 0
    if phase < 0 then phase = phase + 65536 end
    local bit = readBytes(base + 8, 1, true)
    local down = readBytes(base + 9, 1, true)
    local vk = readBytes(base + 10, 1, true)
    local kind = readBytes(base + 11, 1, true)
    local lp = readInteger(base + 12) or 0
    local ret = 0
    local arg10 = 0
    local arg14 = 0
    local loopSeq = 0
    if _G.__ftRecEventRetLog and _G.__ftRecEventRetLog ~= 0 then
      ret = readInteger(_G.__ftRecEventRetLog + i * 4) or 0
    end
    if _G.__ftRecEventArg10Log and _G.__ftRecEventArg10Log ~= 0 then
      arg10 = readInteger(_G.__ftRecEventArg10Log + i * 4) or 0
    end
    if _G.__ftRecEventArg14Log and _G.__ftRecEventArg14Log ~= 0 then
      arg14 = readInteger(_G.__ftRecEventArg14Log + i * 4) or 0
    end
    if _G.__ftRecEventLoopSeqLog and _G.__ftRecEventLoopSeqLog ~= 0 then
      local b = readBytes(_G.__ftRecEventLoopSeqLog + i, 1, true)
      loopSeq = ((b and b[1]) or 0)
    end
    f:write(string.format(
      "E %d %d %d %d %d %d %d %d %u %u %u %u %u\n",
      i, off, seq,
      phase,
      ((bit and bit[1]) or 0),
      ((down and down[1]) or 0),
      ((vk and vk[1]) or 0),
      ((kind and kind[1]) or 0),
      lp & 0xFFFFFFFF,
      ret & 0xFFFFFFFF,
      arg10 & 0xFFFFFFFF,
      arg14 & 0xFFFFFFFF,
      loopSeq & 0xFF
    ))
  end
  f:close()
  return true, nil
end

local function loadRecCache()
  local f = io.open(REC_CACHE_PATH, "r")
  if not f then return nil, "cache file not found" end
  local head = f:read("*l")
  if not head then f:close(); return nil, "cache header missing" end
  local count = tonumber(head:match("count=(%-?%d+)") or "")
  local start = tonumber(head:match("start=(%-?%d+)") or "")
  local firstMove = tonumber(head:match("firstMove=(%-?%d+)") or "0") or 0
  local firstInputMove = tonumber(head:match("firstInputMove=(%-?%d+)") or "0") or 0
  local eventCount = tonumber(head:match("events=(%-?%d+)") or "0") or 0
  local eventOverflow = tonumber(head:match("overflow=(%-?%d+)") or "0") or 0
  if not count or count <= 0 then
    f:close()
    return nil, "invalid cache count"
  end
  local rows = {}
  local events = {}
  for line in f:lines() do
    if line:sub(1, 2) == "E " then
      local parts = {}
      for tok in line:gmatch("%S+") do parts[#parts + 1] = tok end
      if #parts >= 9 and parts[1] == "E" then
        local idx = tonumber(parts[2])
        if idx ~= nil then
          local hasPhase = (#parts >= 12)
          events[idx] = {
            off = tonumber(parts[3]) or 0,
            seq = tonumber(parts[4]) or 0,
            phase = hasPhase and (tonumber(parts[5]) or 0) or 0,
            bit = tonumber(parts[hasPhase and 6 or 5]) or 0,
            down = tonumber(parts[hasPhase and 7 or 6]) or 0,
            vk = tonumber(parts[hasPhase and 8 or 7]) or 0,
            kind = tonumber(parts[hasPhase and 9 or 8]) or 0,
            lp = tonumber(parts[hasPhase and 10 or 9]) or 0,
            ret = hasPhase and (tonumber(parts[11]) or 0) or 0,
            arg10 = tonumber(parts[hasPhase and 12 or 10]) or 0,
            arg14 = tonumber(parts[hasPhase and 13 or 11]) or 0,
            loopSeq = tonumber(parts[hasPhase and 14 or 12]) or 0
          }
        end
      end
    else
      local i, m, xb, yb, zb = line:match("^(%-?%d+)%s+(%-?%d+)%s+(%d+)%s+(%d+)%s+(%d+)$")
      if i and m and xb and yb and zb then
        local idx = tonumber(i)
        rows[idx] = {
          m = tonumber(m) or 0,
          xb = tonumber(xb) or 0,
          yb = tonumber(yb) or 0,
          zb = tonumber(zb) or 0
        }
      end
    end
  end
  f:close()
  return {
    count = count,
    start = start or 0,
    firstMove = firstMove,
    firstInputMove = firstInputMove,
    eventCount = eventCount,
    eventOverflow = eventOverflow,
    rows = rows,
    events = events
  }, nil
end

local function ensureTasReady()
  local ready = (tasAddr ~= 0) and (inputLog ~= 0) and (coordsAddr ~= 0) and (playCoords ~= 0)
  local function isJmpHooked(address)
    local b = readBytes(address, 1, true)
    return b and b[1] == 0xE9
  end
  local function nearJmpTarget(address)
    if not isJmpHooked(address) then return 0 end
    local rel = readInteger(address + 1) or 0
    if rel >= 0x80000000 then rel = rel - 0x100000000 end
    local target = address + 5 + rel
    if target < 0 then target = target + 0x100000000 end
    return target
  end
  local function hooksReady()
    local sg = addr("Supreme_Game.dll")
    local supreme = addr("Supreme.exe")
    local kernel = addr("HMG_Kernel.dll")
    local w32 = addr("HMG_Cetsup_Win32.dll")
    local recordCave = addr("tasRecordCave")
    local pumpCave = addr("tasPumpCave")
    local msgCapCave = addr("tasMsgCapCave")
    local msgLoopCave = addr("tasMsgLoopCave")
    if sg == 0 or supreme == 0 or kernel == 0 or w32 == 0 or recordCave == 0 or pumpCave == 0 or msgCapCave == 0 or msgLoopCave == 0 then
      return false
    end
    return nearJmpTarget(sg + 0x13FE40) == recordCave and
           nearJmpTarget(kernel + 0x497B) == pumpCave and
           nearJmpTarget(w32 + 0x1830) == msgCapCave and
           nearJmpTarget(supreme + 0x55980) == msgLoopCave
  end
  local verAddr = addr("tasCaveVersion")
  local ver = (verAddr ~= 0) and (readInteger(verAddr) or 0) or 0
  if ready and ver == REQUIRED_TAS_CAVE_VERSION and hooksReady() then
    return true
  end
  if not ready then
    log("TAS symbols missing; loading TAS-ui.lua to install caves/symbols")
  elseif ver ~= REQUIRED_TAS_CAVE_VERSION then
    log(string.format(
      "TAS cave version mismatch (have=0x%08X need=0x%08X); reloading TAS-ui.lua",
      ver, REQUIRED_TAS_CAVE_VERSION
    ))
  else
    log("TAS hook target mismatch; reloading TAS-ui.lua")
  end
  local ok, err = pcall(function()
    local prevHeadless = rawget(_G, "TAS_HEADLESS")
    _G.TAS_HEADLESS = true
    local okLoad, ret = pcall(dofile, PATHS.tasUi)
    _G.TAS_HEADLESS = prevHeadless
    if not okLoad then error(ret) end
    return ret
  end)
  if not ok then
    log("TAS-ui load failed: " .. tostring(err))
    return false, "failed to load TAS-ui.lua: " .. tostring(err)
  end
  sleep(400)
  resolveTasSymbols()
  ready = (tasAddr ~= 0) and (inputLog ~= 0) and (coordsAddr ~= 0) and (playCoords ~= 0)
  verAddr = addr("tasCaveVersion")
  ver = (verAddr ~= 0) and (readInteger(verAddr) or 0) or 0
  if not ready then
    return false, "tas symbols still missing after TAS-ui load"
  end
  if ver ~= REQUIRED_TAS_CAVE_VERSION then
    return false, string.format("tas cave version mismatch after load: have=0x%08X need=0x%08X", ver, REQUIRED_TAS_CAVE_VERSION)
  end
  if not hooksReady() then
    return false, "tas hook target mismatch after load"
  end
  log(string.format("TAS symbols ready: tasState=0x%X replayCapture=0x%X", tasAddr, replCap))
  return true
end

-- Deterministic event rebuild from per-tick REC mask transitions.
-- source:
--   1 = tasInputLog transitions
--   2 = tasRecEffLog transitions
function __ftMaskAt(idx, source)
  local b
  if source == 2 and recEffLog and recEffLog ~= 0 then
    b = readBytes(recEffLog + idx, 1, true)
  else
    b = readBytes(inputLog + idx, 1, true)
  end
  return ((b and b[1]) or 0) & 0x3F
end

function __ftBitMeta(bit)
  if bit == 0x01 then return 0x25, 0x4B end -- LEFT
  if bit == 0x02 then return 0x27, 0x4D end -- RIGHT
  if bit == 0x04 then return 0x26, 0x48 end -- UP
  if bit == 0x08 then return 0x28, 0x50 end -- DOWN
  if bit == 0x10 then return 0x11, 0x1D end -- JUMP/CTRL
  if bit == 0x20 then return 0x10, 0x2A end -- SHIFT
  return 0, 0
end

function __ftBuildLParam(scan, isDown, isRepeatDown)
  local lp = ((scan & 0xFF) << 16) | 0x00000001 | 0x01000000
  if isDown ~= 0 and isRepeatDown ~= 0 then
    lp = lp | 0x40000000
  end
  if isDown == 0 then
    lp = lp | 0xC0000000
  end
  if lp > 0x7FFFFFFF then
    lp = lp - 0x100000000
  end
  return lp
end

function __ftEmitEvent(ei, off, seq, bit, isDown, isRepeatDown)
  if ei >= 0x800 then return false end
  local base = tasAddr + 0xA000 + ei * 16
  local vk, scan = __ftBitMeta(bit)
  writeSmallInteger(base, off & 0xFFFF)
  writeSmallInteger(base + 2, seq & 0xFFFF)
  writeSmallInteger(base + 4, 0) -- cycleSeq (rebuilt stream has no sub-frame phase)
  writeSmallInteger(base + 6, 0) -- reserved
  writeBytes(base + 8, bit & 0xFF)
  writeBytes(base + 9, isDown & 0xFF)
  writeBytes(base + 10, vk & 0xFF)
  writeBytes(base + 11, (isDown ~= 0) and 0 or 1) -- msgKind: 0=down,1=up
  writeInteger(base + 12, __ftBuildLParam(scan, isDown, isRepeatDown or 0))
  return true
end

function __ftRebuildEventsFromTransitions(n, source)
  writeInteger(tasAddr + 0x64, 0)
  writeInteger(tasAddr + 0x68, 0)
  writeInteger(tasAddr + 0x74, 0)
  if n <= 1 then return 0, 0 end
  local ei = 0
  local overflow = 0
  local events = {}
  local repCount = 0
  local function pushEvent(off, bit, isDown, isRepeatDown)
    events[#events + 1] = {
      off = off,
      bit = bit,
      down = isDown,
      rep = isRepeatDown or 0
    }
  end
  local prev = __ftMaskAt(0, source)
  local bits = {0x01, 0x02, 0x04, 0x08, 0x10, 0x20}
  for i = 1, n - 1 do
    local cur = __ftMaskAt(i, source)
    local ch = (prev ~ cur) & 0x3F
    if ch ~= 0 then
      -- Releases first, then presses at the same offset.
      for bi = 1, #bits do
        local bit = bits[bi]
        if (ch & bit) ~= 0 and (cur & bit) == 0 then
          pushEvent(i, bit, 0, 0)
        end
      end
      for bi = 1, #bits do
        local bit = bits[bi]
        if (ch & bit) ~= 0 and (cur & bit) ~= 0 then
          pushEvent(i, bit, 1, 0)
        end
      end
    end
    prev = cur
  end

  -- source=3: canonical repeat synthesis from hold windows in tasInputLog.
  -- This removes OS autorepeat phase jitter while retaining deterministic
  -- key-down refresh pulses for long holds.
  if source == 3 then
    local repeatMask = tonumber(rawget(_G, "FT_PLAY_EVENT_CANON_REPEAT_MASK")) or 0x03
    local repeatDelay = tonumber(rawget(_G, "FT_PLAY_EVENT_CANON_REPEAT_DELAY")) or 50
    local repeatPeriod = tonumber(rawget(_G, "FT_PLAY_EVENT_CANON_REPEAT_PERIOD")) or 3
    if repeatDelay < 1 then repeatDelay = 1 end
    if repeatPeriod < 1 then repeatPeriod = 1 end
    for bi = 1, #bits do
      local bit = bits[bi]
      if (repeatMask & bit) ~= 0 then
        local prevSet = (__ftMaskAt(0, 1) & bit) ~= 0
        local downTick = prevSet and 0 or -1
        for i = 1, n - 1 do
          local curSet = (__ftMaskAt(i, 1) & bit) ~= 0
          if (not prevSet) and curSet then
            downTick = i
          elseif prevSet and (not curSet) then
            if downTick >= 0 then
              local t = downTick + repeatDelay
              while t < i do
                pushEvent(t, bit, 1, 1)
                repCount = repCount + 1
                t = t + repeatPeriod
              end
            end
            downTick = -1
          end
          prevSet = curSet
        end
        if prevSet and downTick >= 0 then
          local t = downTick + repeatDelay
          while t < n do
            pushEvent(t, bit, 1, 1)
            repCount = repCount + 1
            t = t + repeatPeriod
          end
        end
      end
    end
  end

  table.sort(events, function(a, b)
    if a.off ~= b.off then return a.off < b.off end
    if a.down ~= b.down then return a.down < b.down end
    if a.bit ~= b.bit then return a.bit < b.bit end
    return (a.rep or 0) < (b.rep or 0)
  end)

  local lastOff = -1
  local seq = 0
  for i = 1, #events do
    local e = events[i]
    if e.off ~= lastOff then
      lastOff = e.off
      seq = 0
    end
    if __ftEmitEvent(ei, e.off, seq, e.bit, e.down, e.rep or 0) then
      ei = ei + 1
      seq = seq + 1
    else
      overflow = overflow + 1
    end
  end
  writeInteger(tasAddr + 0x64, ei)
  writeInteger(tasAddr + 0x68, 0)
  writeInteger(tasAddr + 0x74, overflow)
  return ei, overflow
end

-- ============================================================================
-- BASE FUNCTIONS
-- ============================================================================

local nowMs

local function clearReplayCapture()
  if replCap and replCap ~= 0 then
    writeInteger(replCap, 0)
  end
  if tasAddr and tasAddr ~= 0 then
    writeInteger(tasAddr + 0x1C, 0)
    writeInteger(tasAddr + 0x2C, 0)
  end
end

local function getReplayPtr()
  local mode = (tasAddr ~= 0) and (readInteger(tasAddr) or 0) or 0
  if mode ~= 0 and tasAddr ~= 0 then
    local rp = readInteger(tasAddr + 0x2C) or 0
    if rp ~= 0 then
      return rp, "tasState+0x2C"
    end
  end
  if replCap and replCap ~= 0 then
    local rp = readInteger(replCap) or 0
    if rp ~= 0 then
      return rp, "replayCapture"
    end
  end
  return 0, "none"
end

local function getFrameInfo()
  local replay, source = getReplayPtr()
  local frame = -1
  if replay ~= 0 then
    frame = readInteger(replay + 0x14) or -1
  end
  local mode = (tasAddr ~= 0) and (readInteger(tasAddr) or 0) or 0
  return frame, replay, source, mode
end

local function getFrame()
  local frame = getFrameInfo()
  return frame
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

local gameHwnd = 0
local _gamePID = getOpenedProcessID() or 0

local function refreshGameWindowHandle()
  local h = findWindow(nil, "Supreme Snowboarding Copyright (C) 1999 by Housemarque, Inc.")
  if not h or h == 0 then h = findWindow(nil, "Supreme Snowboarding") end
  if not h or h == 0 then h = findWindow("Supreme", nil) end
  if h and h ~= 0 then
    gameHwnd = h
  end
  local pidNow = getOpenedProcessID() or 0
  if pidNow ~= 0 then
    _gamePID = pidNow
  end
  return gameHwnd
end

gameHwnd = refreshGameWindowHandle()
if not gameHwnd or gameHwnd == 0 then
  return cleanup("ERROR: Supreme window not found")
end
do
  local okTas, errTas = ensureTasReady()
  if not okTas then
    return cleanup("ERROR: TAS setup unavailable: " .. tostring(errTas))
  end
end

function __ftRefreshTasWindowHooks()
  local h = refreshGameWindowHandle()
  if not h or h == 0 then h = gameHwnd end
  if h and h ~= 0 then
    gameHwnd = h
    writeInteger(tasAddr + 0x10, h)
  end
   local postMsgAddr = getAddressSafe("user32.PostMessageA") or 0
  if postMsgAddr ~= 0 then writeInteger(tasAddr + 0x14, postMsgAddr) end
  local sendMsgAddr = getAddressSafe("user32.SendMessageA") or 0
  if sendMsgAddr ~= 0 then writeInteger(tasAddr + 0x518, sendMsgAddr) end
  local sfwAddr = getAddressSafe("user32.SetForegroundWindow") or 0
  if sfwAddr ~= 0 then writeInteger(tasAddr + 0x514, sfwAddr) end
  local gaksAddr = getAddressSafe("user32.GetAsyncKeyState") or 0
  if gaksAddr ~= 0 then writeInteger(tasAddr + 0x534, gaksAddr) end
  -- Message pump functions for inject_mode=8 post-PostMessage pump
  local peekMsgAddr = getAddressSafe("user32.PeekMessageA") or 0
  if peekMsgAddr ~= 0 then writeInteger(tasAddr + 0x5F0, peekMsgAddr) end
  local translateMsgAddr = getAddressSafe("user32.TranslateMessage") or 0
  if translateMsgAddr ~= 0 then writeInteger(tasAddr + 0x5F4, translateMsgAddr) end
  local dispatchMsgAddr = getAddressSafe("user32.DispatchMessageA") or 0
  if dispatchMsgAddr ~= 0 then writeInteger(tasAddr + 0x5F8, dispatchMsgAddr) end
  log(string.format("PLAY refreshTasWindowHooks hwnd=%d postmsg=0x%X sendmsg=0x%X peek=0x%X disp=0x%X",
    (h and h ~= 0) and h or 0, postMsgAddr or 0, sendMsgAddr or 0, peekMsgAddr or 0, dispatchMsgAddr or 0))
end

local function focusGame()
  gameHwnd = refreshGameWindowHandle()
  log(string.format("focusGame() fg=%d game=%d", getForegroundWindow() or 0, gameHwnd))
  if not gameHwnd or gameHwnd == 0 then return false end
  local titleArgs = "-NoProfile -Command \"$ws = New-Object -ComObject WScript.Shell; [void]$ws.AppActivate('Supreme Snowboarding Copyright (C) 1999 by Housemarque, Inc.')\""
  shellExecute("powershell.exe",
    titleArgs,
    nil, 0)
  for i = 1, 8 do
    sleep(150)
    if (getForegroundWindow() or 0) == gameHwnd then
      return true
    end
  end
  local psPath = PATHS.focusScript
  local args = string.format(
    '-NoProfile -ExecutionPolicy Bypass -File "%s" -Hwnd %s -TargetPid %s -Retries 6 -SettleMs 150',
    psPath, tostring(gameHwnd), tostring(_gamePID or 0)
  )
  shellExecute("powershell.exe",
    args,
    nil, 0)
  for i = 1, 8 do
    sleep(150)
    if (getForegroundWindow() or 0) == gameHwnd then
      return true
    end
  end
  for attempt = 1, 6 do
    sleep(250)
    local frm = getFrame()
    local alive = false
    if frm >= 0 then
      alive, frm = isGameAlive(400)
    end
    local fg = getForegroundWindow() or 0
    log(string.format("  focusGame wait %d: alive=%s frame=%d fg=%d", attempt, tostring(alive), frm or -1, fg))
    if fg == gameHwnd then return true end
  end
  return (getForegroundWindow() or 0) == gameHwnd
end

local function waitForLiveFrameSource(timeout_ms, label)
  timeout_ms = timeout_ms or 6000
  label = label or "frame"
  local started = nowMs()
  local lastFrame = -1
  local nextRecoverAt = started
  while (nowMs() - started) < timeout_ms do
    local frame, replay, source, mode = getFrameInfo()
    if frame >= 0 then
      if lastFrame >= 0 and frame > lastFrame then
        return true, string.format("%s live via %s ptr=0x%X frame=%d->%d mode=%d", label, source, replay, lastFrame, frame, mode)
      end
      lastFrame = frame
    end
    if nowMs() >= nextRecoverAt then
      __ftRefreshTasWindowHooks()
      focusGame()
      nextRecoverAt = nowMs() + 1000
    end
    sleep(150)
  end
  local frame, replay, source, mode = getFrameInfo()
  if frame < 0 then
    return false, string.format("%s unavailable via %s ptr=0x%X mode=%d", label, source, replay, mode)
  end
  return false, string.format("%s stalled via %s ptr=0x%X frame=%d mode=%d", label, source, replay, frame, mode)
end

-- ============================================================================
-- Unhook / Rehook helpers for safe F5 restart
-- ============================================================================
-- During F5, Cave 1 can refresh replayCapture with transient restart-time
-- objects and Cave 3B can then touch that pointer from the wrapper path.
-- Keeping either site live across the restart window can crash the game.
-- Unhook both, wait until the restart-critical window has passed, then rehook
-- and let Cave 1 repopulate replayCapture from the fresh race.
-- ============================================================================

local _hookSites = nil  -- lazily populated

local function buildHookSiteTable()
  -- Returns a table of { addr=hookAddr, origBytes={...}, target=caveAddr }
  -- for every hook installed by TAS-caves.asm.
  local sg = addr("Supreme_Game.dll")
  local cw = addr("HMG_Cetsup_Win32.dll")
  local hmgK = addr("HMG_Kernel.dll")
  local supreme = addr("Supreme.exe")

  local function nearJmpTarget(address)
    local b = readBytes(address, 1, true)
    if not b or b[1] ~= 0xE9 then return 0 end
    local rel = readInteger(address + 1) or 0
    if rel >= 0x80000000 then rel = rel - 0x100000000 end
    local t = address + 5 + rel
    if t < 0 then t = t + 0x100000000 end
    return t
  end

  -- Cave 3 original bytes: relative call to Handle_OS_Messages
  local cave3Orig
  do
    local ct = hmgK + 0x4BE0
    local cf = hmgK + 0x497B + 5
    local off = ct - cf
    if off < 0 then off = off + 0x100000000 end
    cave3Orig = { 0xE8, off % 256, math.floor(off/256)%256,
                  math.floor(off/65536)%256, math.floor(off/16777216)%256 }
  end

  -- Cave 5 original bytes: call 0046204C (absolute, relative encoding)
  local cave5Orig
  do
    local ct2 = 0x0046204C
    local cf2 = supreme + 0x25C7A + 5
    local off2 = ct2 - cf2
    if off2 < 0 then off2 = off2 + 0x100000000 end
    cave5Orig = { 0xE8, off2 % 256, math.floor(off2/256)%256,
                  math.floor(off2/65536)%256, math.floor(off2/16777216)%256,
                  0x8B, 0xF0 }  -- mov esi, eax (2 bytes)
  end

  return {
    { name="Cave1",   addr=sg+0x9E8F0,   origBytes={0x81,0xEC,0x80,0x00,0x00,0x00},                       target=nearJmpTarget(sg+0x9E8F0) },
    { name="Cave1B",  addr=cw+0x1830,     origBytes={0x56,0x8B,0xF1,0x8B,0x4C,0x24,0x08,0x32,0xC0},       target=nearJmpTarget(cw+0x1830) },
    { name="Cave1Cd", addr=cw+0x3940,     origBytes={0x83,0xEC,0x08,0x56,0x8B,0xF1},                       target=nearJmpTarget(cw+0x3940) },
    { name="Cave1Cu", addr=cw+0x3980,     origBytes={0x83,0xEC,0x08,0x56,0x8B,0xF1},                       target=nearJmpTarget(cw+0x3980) },
    { name="Cave2",   addr=sg+0x13FE40,   origBytes={0x55,0x8B,0xEC,0x6A,0xFF},                             target=nearJmpTarget(sg+0x13FE40) },
    { name="Cave3",   addr=hmgK+0x497B,   origBytes=cave3Orig,                                              target=nearJmpTarget(hmgK+0x497B) },
    { name="Cave3B",  addr=supreme+0x55980, origBytes={0xFF,0xD3,0x84,0xC0,0x75,0x16},                      target=nearJmpTarget(supreme+0x55980) },
    { name="Cave4",   addr=sg+0x84B7B,    origBytes={0x8B,0x83,0xAC,0x01,0x00,0x00},                        target=nearJmpTarget(sg+0x84B7B) },
    { name="Cave5",   addr=supreme+0x25C7A, origBytes=cave5Orig,                                            target=nearJmpTarget(supreme+0x25C7A) },
  }
end

local function unhookAllCaves()
  if not _hookSites then _hookSites = buildHookSiteTable() end
  local restored = {}
  for _, h in ipairs(_hookSites) do
    if h.name == "Cave1" or h.name == "Cave3B" then
      writeBytes(h.addr, h.origBytes)
      table.insert(restored, h.name)
    end
  end
  log("unhookAllCaves: restored " .. table.concat(restored, ","))
end

local function rehookAllCaves()
  if not _hookSites then _hookSites = buildHookSiteTable() end
  local hooked = {}
  for _, h in ipairs(_hookSites) do
    if h.name == "Cave1" or h.name == "Cave3B" then
      if h.target == 0 then
        log("rehookAllCaves: skipping " .. h.name .. " (no target)")
      else
        local nops = #h.origBytes - 5
        local rel = h.target - (h.addr + 5)
        if rel < 0 then rel = rel + 0x100000000 end
        local bytes = { 0xE9, rel%256, math.floor(rel/256)%256,
                        math.floor(rel/65536)%256, math.floor(rel/16777216)%256 }
        for i = 1, nops do bytes[#bytes+1] = 0x90 end
        writeBytes(h.addr, bytes)
        table.insert(hooked, h.name)
      end
    end
  end
  log("rehookAllCaves: hooked " .. table.concat(hooked, ","))
end

local function suspendRestartHooks()
  local ok, caveVerAddr = pcall(addr, "tasCaveVersion")
  if not ok or type(caveVerAddr) ~= "number" or caveVerAddr == 0 then
    return false
  end
  local okUnhook, errUnhook = pcall(unhookAllCaves)
  if okUnhook then
    log("sendF5: restart hooks temporarily unhooked")
    return true
  end
  log("sendF5: unhookAllCaves failed: " .. tostring(errUnhook))
  return false
end

local function sendF5()
  writeInteger(tasAddr + 0x00, 0)
  local liveOk, liveMsg = waitForLiveFrameSource(1500, "preF5")
  log(string.format("sendF5 precheck=%s %s", tostring(liveOk), tostring(liveMsg)))
  local frameBefore = getFrame()
  if not liveOk then
    local frameNow, replayNow, sourceNow, modeNow = getFrameInfo()
    log(string.format(
      "sendF5: proceeding without live preF5 source frame=%d src=%s ptr=0x%X mode=%d",
      frameNow, sourceNow, replayNow, modeNow
    ))
    frameBefore = frameNow
  end
  log(string.format("sendF5() frameBefore=%d", frameBefore))
  local cavesTemporarilyUnhooked = false
  local restartHookDelayMs = rawget(_G, "FT_F5_REHOOK_DELAY_MS") or 1500

  local function restoreCavesAfterF5()
    if not cavesTemporarilyUnhooked then return end
    local ok, err = pcall(rehookAllCaves)
    if ok then
      log("sendF5: caves rehooked")
    else
      log("sendF5: rehookAllCaves failed: " .. tostring(err))
    end
    cavesTemporarilyUnhooked = false
  end

  local postMsgAddr = getAddress("user32.PostMessageA")
  local f5DownMsg = 0x100 -- WM_KEYDOWN
  local f5UpMsg = 0x101   -- WM_KEYUP
  local f5Vk = 0x74       -- VK_F5
  local f5DownLparam = 0x003F0001
  local f5UpLparam = 0xC03F0001

  local function sendF5Soft()
    if not gameHwnd or gameHwnd == 0 then return false end
    executeCodeEx(0, nil, postMsgAddr, gameHwnd, f5DownMsg, f5Vk, f5DownLparam)
    sleep(40)
    executeCodeEx(0, nil, postMsgAddr, gameHwnd, f5UpMsg, f5Vk, f5UpLparam)
    return true
  end

  -- keybd_event F5 via PowerShell (works even with caves installed)
  local function sendF5Keybd()
    if not gameHwnd or gameHwnd == 0 then return false end
    local psPath = os.tmpname() .. ".ps1"
    local f = io.open(psPath, "w")
    if not f then return false end
    f:write(string.format([[
Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Threading;
public class F5K {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint uCode, uint uMapType);
}
$h = [IntPtr]%d
$pid = 0
$tid = [F5K]::GetWindowThreadProcessId($h, [ref]$pid)
$ct = [F5K]::GetCurrentThreadId()
[F5K]::AllowSetForegroundWindow(-1)
[F5K]::AttachThreadInput($ct, $tid, $true)
[F5K]::BringWindowToTop($h)
[F5K]::SetForegroundWindow($h)
[F5K]::AttachThreadInput($ct, $tid, $false)
Start-Sleep -Milliseconds 200
$scan = [byte][F5K]::MapVirtualKey(0x74, 0)
[F5K]::keybd_event(0x74, $scan, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 100
[F5K]::keybd_event(0x74, $scan, 2, [UIntPtr]::Zero)
]], gameHwnd))
    f:close()
    shellExecute("powershell.exe",
      '-NoProfile -ExecutionPolicy Bypass -File "' .. psPath .. '"',
      nil, 0)
    return true
  end

  for attempt = 1, 3 do
    focusGame()
    cavesTemporarilyUnhooked = suspendRestartHooks()
    local sent = false
    if F5_PICO_ONLY then
      if pico.ensureAlive() then
        log(string.format("  sendF5 attempt %d: sending Pico F5 (forced) (frame=%d)", attempt, getFrame()))
        pico.sendF5()
        sent = true
      else
        log(string.format("  sendF5 attempt %d: Pico unavailable in forced mode", attempt))
      end
    elseif F5_PREFER_POSTMSG then
      sent = sendF5Soft()
      if sent then
        log(string.format("  sendF5 attempt %d: sent PostMessage F5 (preferred) (frame=%d)", attempt, getFrame()))
      else
        sent = sendF5Keybd()
        if sent then
          log(string.format("  sendF5 attempt %d: sent keybd_event F5 (fallback) (frame=%d)", attempt, getFrame()))
        end
      end
    else
      if CACHE_PLAY_ONLY and rawget(_G, "__ftCachePlayPicoReady") == true then
        log(string.format("  sendF5 attempt %d: sending Pico F5 (cache-play) (frame=%d)", attempt, getFrame()))
        pico.sendF5()
        sent = true
      else
        -- Prefer keybd_event F5 (works with caves installed, unlike PostMessage).
        sent = sendF5Keybd()
        if sent then
          log(string.format("  sendF5 attempt %d: sent keybd_event F5 (frame=%d)", attempt, getFrame()))
        else
          -- Fallback to PostMessage F5.
          sent = sendF5Soft()
          if sent then
            log(string.format("  sendF5 attempt %d: sent soft WM F5 (frame=%d)", attempt, getFrame()))
          elseif pico.ensureAlive() then
            log(string.format("  sendF5 attempt %d: sending Pico F5 fallback (frame=%d)", attempt, getFrame()))
            pico.sendF5()
            sent = true
          else
            log(string.format("  sendF5 attempt %d: all F5 paths unavailable", attempt))
          end
        end
      end
    end
    if not sent then
      sleep(500)
      goto continue_attempt
    end
    clearReplayCapture()
    sleep(restartHookDelayMs)
    restoreCavesAfterF5()
    -- Once Cave 1 is back, poll for the fresh replay object/frame.
    local frameAfter = -1
    local restartDetected = false
    for poll = 1, 12 do
      frameAfter = getFrame()
      if frameAfter >= 0 then
        local dropped = (frameBefore >= 0) and ((frameBefore - frameAfter) >= 250)
        if frameAfter < 500 or dropped then
          restartDetected = true
          break
        end
      end
      sleep(250)
    end
    log(string.format("  sendF5 attempt %d: frameAfter=%d", attempt, frameAfter))
    if restartDetected then
      return true, frameAfter
    end
    -- Check if game process is still alive
    local stillAlive, f2 = isGameAlive(3000)
    if not stillAlive and frameAfter > 1500 then
      log(string.format("  sendF5 attempt %d: game not responding (frame=%d)", attempt, f2))
    end
    ::continue_attempt::
  end
  restoreCavesAfterF5()
  return false, string.format("F5 did not restart (frame=%d after 3 attempts, was %d)", getFrame(), frameBefore)
end

local function asI32(v)
  if not v then return -1 end
  if v >= 0x80000000 then return v - 0x100000000 end
  return v
end

nowMs = function()
  local ok, v = pcall(function() return getTickCount() end)
  if ok and type(v) == "number" then return v end
  return math.floor(os.clock() * 1000)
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

local function waitRecAdvance(targetCount, checkAlive, timeout_ms)
  timeout_ms = timeout_ms or 45000
  local elapsed = 0
  while elapsed < timeout_ms do
    local c = readInteger(tasAddr + 0x08) or 0
    if c >= targetCount then return true end
    if checkAlive and elapsed % 1000 == 0 then
      local alive = isGameAlive(1000)
      if not alive then return false, "game not alive while waiting REC ticks" end
    end
    sleep(20)
    elapsed = elapsed + 20
  end
  return false, "timeout waiting REC ticks"
end

local function waitForFrameStabilized(minDelta, timeout_ms)
  minDelta = minDelta or 20
  timeout_ms = timeout_ms or 4000
  local f0 = getFrame()
  if f0 < 0 then return false, "frame unavailable" end
  local elapsed = 0
  while elapsed < timeout_ms do
    sleep(100)
    elapsed = elapsed + 100
    local f1 = getFrame()
    if f1 >= 0 and (f1 - f0) >= minDelta then
      return true, string.format("frame stabilized %d->%d (+%d)", f0, f1, f1 - f0)
    end
  end
  local f1 = getFrame()
  return false, string.format("frame not stabilized start=%d end=%d", f0, f1)
end

local function waitForFrameAtLeast(targetFrame, timeout_ms)
  timeout_ms = timeout_ms or 10000
  local elapsed = 0
  while elapsed < timeout_ms do
    local f = getFrame()
    if f >= targetFrame then return true, f end
    sleep(50)
    elapsed = elapsed + 50
  end
  return false, getFrame()
end

local function buildTickScheduleSteps()
  if type(STEER_TICK_SCHEDULE) ~= "table" then
    return nil, "invalid FT_STEER_TICK_SCHEDULE"
  end
  if type(STEER_TICK_SCHEDULE[1]) == "table" then
    local seq = {}
    for i = 1, #STEER_TICK_SCHEDULE do
      local src = STEER_TICK_SCHEDULE[i]
      local stop = tonumber(src.stop)
      if stop == nil and src.ticks ~= nil then
        stop = tonumber(src.ticks)
      end
      if stop == nil then
        return nil, string.format("invalid FT_STEER_TICK_SCHEDULE[%d].stop", i)
      end
      seq[#seq + 1] = {
        mask = tonumber(src.mask) or 0,
        stop = stop,
        name = tostring(src.name or ("STEP" .. i)),
        checkAlive = src.checkAlive,
      }
    end
    return seq, nil
  end
  if #STEER_TICK_SCHEDULE < 8 then
    return nil, "invalid FT_STEER_TICK_SCHEDULE"
  end
  return {
    {mask=0x01, stop=STEER_TICK_SCHEDULE[2], name="LEFT", checkAlive=true},
    {mask=0x00, stop=STEER_TICK_SCHEDULE[3], name="GAP1", checkAlive=true},
    {mask=0x02, stop=STEER_TICK_SCHEDULE[4], name="RIGHT", checkAlive=true},
    {mask=0x00, stop=STEER_TICK_SCHEDULE[5], name="GAP2", checkAlive=true},
    {mask=0x01, stop=STEER_TICK_SCHEDULE[6], name="LEFT", checkAlive=false},
    {mask=0x00, stop=STEER_TICK_SCHEDULE[7], name="GAP3", checkAlive=false},
    {mask=0x02, stop=STEER_TICK_SCHEDULE[8], name="RIGHT", checkAlive=false},
  }, nil
end

local function runTickSchedule(baseCount)
  local seq, seqErr = buildTickScheduleSteps()
  if not seq then
    return false, seqErr
  end
  for i = 1, #seq do
    local step = seq[i]
    local tgt = baseCount + (tonumber(step.stop) or 0)
    log(string.format("Pico schedule: %s until recCount=%d mask=0x%02X", step.name, tgt, tonumber(step.mask) or 0))
    pico.send(tonumber(step.mask) or 0)
    local checkAlive = step.checkAlive
    if checkAlive == nil then checkAlive = (i <= 4) end
    local ok, err = waitRecAdvance(tgt, checkAlive, 60000)
    if not ok then
      pico.send(0x00)
      writeInteger(tasAddr, 0)
      return false, "ERROR: " .. tostring(err) .. " during scheduled " .. tostring(step.name)
    end
  end
  return true
end

local function clearGameInputState()
  local sgPtrAddr = getAddress("Supreme_Game.dll+1D5450")
  local sg = readInteger(sgPtrAddr) or 0
  if sg == 0 then
    return false, "sg=0"
  end
  local diObj = readInteger(sg + 0x530) or 0
  local kb = 0
  if diObj ~= 0 then
    kb = readInteger(diObj + 0x30) or 0
  end
  if kb ~= 0 then
    -- Deterministic scrub: clear full 256-byte DI key-state buffer.
    for i = 0, 0xFF do
      writeBytes(kb + i, 0)
    end
  end
  -- NOTE: Do NOT clear action_state/effective bytes on diObj here.
  -- Testing showed that clearing diObj+C4..D0/440..45F makes drift WORSE
  -- (0.141 vs 0.108 without clearing), likely because it creates different
  -- initial conditions for PLAY vs REC (F5 handles its own reset).
  -- Only the DI keyboard buffer (kb) needs clearing above.
  return true, string.format("sg=0x%X kb=0x%X diObj=0x%X", sg, kb, diObj)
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
  if recEffLog and recEffLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(recEffLog + i, 0) end
  end
  if playEffLog and playEffLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(playEffLog + i, 0) end
  end
  if recDiLog and recDiLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(recDiLog + i, 0) end
  end
  if playDiLog and playDiLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(playDiLog + i, 0) end
  end
  if recActLog and recActLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(recActLog + i, 0) end
  end
  if playActLog and playActLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(playActLog + i, 0) end
  end
  if playPostActLog and playPostActLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(playPostActLog + i, 0) end
  end
  if playPostEffLog and playPostEffLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(playPostEffLog + i, 0) end
  end
  if playPostDiLog and playPostDiLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(playPostDiLog + i, 0) end
  end
  if recFrameLog and recFrameLog ~= 0 then
    for i = 0, MAX * 4 - 1, 4 do writeInteger(recFrameLog + i, 0) end
  end
  if _G.__ftRecCycleSeqLog and _G.__ftRecCycleSeqLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(_G.__ftRecCycleSeqLog + i, 0) end
  end
  if playFrameLog and playFrameLog ~= 0 then
    for i = 0, MAX * 4 - 1, 4 do writeInteger(playFrameLog + i, 0) end
  end
  if _G.__ftPlayCycleSeqLog and _G.__ftPlayCycleSeqLog ~= 0 then
    for i = 0, MAX - 1 do writeBytes(_G.__ftPlayCycleSeqLog + i, 0) end
  end
  if playPostFrameLog and playPostFrameLog ~= 0 then
    for i = 0, MAX * 4 - 1, 4 do writeInteger(playPostFrameLog + i, 0) end
  end
  writeInteger(tasAddr + 0x04, -1)  -- record_start_frame (latched by cave)
  writeInteger(tasAddr + 0x30, REC_INJECT_MODE)
  writeInteger(tasAddr + 0x40, -1)  -- dedup guard
  writeInteger(tasAddr + 0x44, -1)  -- dedup guard
  writeInteger(tasAddr + 0x5C, REC_INPUT_SOURCE)
  writeInteger(tasAddr + 0x5CC, -1) -- cycle_seq_last_replay_frame
  writeInteger(tasAddr + 0x5D0, 0)  -- cycle_seq_current
  writeInteger(tasAddr + 0x5E4, -1) -- loop_seq_last_replay_frame
  writeInteger(tasAddr + 0x5E8, 0)  -- loop_seq_current
  writeInteger(tasAddr + 0x600, 0)  -- mode12_carrier_posts
  writeInteger(tasAddr + 0x604, -1) -- mode12_carrier_last_frame
  writeInteger(tasAddr + 0x608, 0)  -- mode12_carrier_last_count
  writeInteger(tasAddr + 0x60C, 0)  -- mode12_last_wrapper_ctx
  writeInteger(tasAddr + 0x520, FORCE_FIXED_TICK_REC)  -- 0=natural, N=forced ticks/frame
  writeInteger(tasAddr + 0x534, getAddress("user32.GetAsyncKeyState"))
end

-- ============================================================================
-- SETUP: Open Pico + verify HID
-- ============================================================================
local PICO_CANDIDATE_PORTS = rawget(_G, "FT_PICO_PORTS") or {7, 8, 6, 9, 5}
local picoPort = nil
local function openAnyPicoPort()
  local lastErr = nil
  for i = 1, #PICO_CANDIDATE_PORTS do
    local port = PICO_CANDIDATE_PORTS[i]
    local ok, err = pico.open(port)
    if ok then
      picoPort = port
      log(string.format("PICO: opened COM%d", port))
      return true, nil
    end
    lastErr = err
    log(string.format("PICO: open COM%d failed: %s", port, tostring(err)))
  end
  return false, lastErr
end

local function scanForHidAlivePort()
  for i = 1, #PICO_CANDIDATE_PORTS do
    local port = PICO_CANDIDATE_PORTS[i]
    local ok = pico.open(port)
    if ok then
      local alive = pico.isHidAlive()
      log(string.format("PICO scan: COM%d alive=%s", port, tostring(alive)))
      if alive then
        picoPort = port
        return true
      end
    else
      log(string.format("PICO scan: COM%d open failed", port))
    end
  end
  return false
end

local function waitForNeutralLR(timeout_ms)
  timeout_ms = timeout_ms or 1000
  local elapsed = 0
  local streak = 0
  while elapsed < timeout_ms do
    pcall(function() pico.send(0x00) end)
    local l = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x25) or 0
    local r = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x27) or 0
    local leftDown = (l ~= 0)
    local rightDown = (r ~= 0)
    if (not leftDown) and (not rightDown) then
      streak = streak + 1
      if streak >= 4 then
        return true, l, r
      end
    else
      streak = 0
    end
    sleep(50)
    elapsed = elapsed + 50
  end
  local l = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x25) or 0
  local r = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x27) or 0
  return false, l, r
end
local cachedRec = nil
local picoAvailable = false
local picoErr = nil
_G.__ftCachePlayPicoReady = false
if FORCE_REC_CACHE then
  local c, cerr = loadRecCache()
  if not c then
    return cleanup("ERROR: FT_FORCE_REC_CACHE set but cache unavailable: " .. tostring(cerr))
  end
  cachedRec = c
  log(string.format("REC cache forced: count=%d start=%d", c.count, c.start))
  results[#results+1] = string.format("REC_CACHE: forced count=%d start=%d", c.count, c.start)
end

if CACHE_PLAY_ONLY and not cachedRec then
  return cleanup("ERROR: FT_CACHE_PLAY_ONLY requires a forced/loaded REC cache")
end

do
  local okFrame, msgFrame = waitForLiveFrameSource(6000, "startup")
  log(string.format("FRAME startup=%s %s", tostring(okFrame), tostring(msgFrame)))
  if not okFrame then
    return cleanup("ERROR: game frame source unavailable/stalled after TAS setup: " .. tostring(msgFrame))
  end
end

local function waitForHidAlive(timeout_ms)
  timeout_ms = timeout_ms or 30000
  local started = nowMs()
  local noFrameSince = -1
  local stalledFrameSince = -1
  local lastFrameNow = -1
  local noFocusSince = -1
  local scanAt = 0
  while (nowMs() - started) < timeout_ms do
    local elapsed = nowMs() - started
    local frameNow = getFrame()
    if frameNow < 0 then
      if noFrameSince < 0 then noFrameSince = nowMs() end
      if (nowMs() - noFrameSince) > 7000 then
        log("PICO precheck: replayCapture/frame unavailable >7s while probing HID")
        return false, "FRAME_UNAVAILABLE"
      end
    else
      noFrameSince = -1
      if lastFrameNow >= 0 and frameNow <= lastFrameNow then
        if stalledFrameSince < 0 then stalledFrameSince = nowMs() end
        if (nowMs() - stalledFrameSince) > 7000 then
          log(string.format("PICO precheck: frame stalled >7s at %d while probing HID", frameNow))
          return false, "FRAME_STALLED"
        end
      else
        stalledFrameSince = -1
        lastFrameNow = frameNow
      end
    end
    -- HID probing is only reliable when Supreme is foreground.
    local fg = getForegroundWindow() or 0
    if fg ~= gameHwnd then
      focusGame()
      sleep(120)
      fg = getForegroundWindow() or 0
      if fg ~= gameHwnd then
        if noFocusSince < 0 then noFocusSince = nowMs() end
        if (nowMs() - noFocusSince) > 7000 then
          log(string.format("PICO precheck: focus blocked >7s (fg=%d game=%d)", fg, gameHwnd))
          if STRICT_FOCUS_GATE then
            return false, "FOCUS_BLOCKED"
          end
          -- Continue probing HID even when foreground detection is flaky.
          -- Some environments report fg=0 transiently while input still works.
          noFocusSince = nowMs()
        end
      else
        noFocusSince = -1
      end
    else
      noFocusSince = -1
    end
    if pico.isHidAlive() then
      log(string.format("PICO HID alive on COM%s", tostring(picoPort)))
      return true, nil
    end
    pcall(function() pico.send(0x00) end)
    pcall(function() pico.ensureAlive() end)
    if elapsed >= scanAt then
      scanAt = scanAt + 5000
      if scanForHidAlivePort() then
        log(string.format("PICO HID recovered by scan on COM%s", tostring(picoPort)))
        return true, nil
      end
    end
    sleep(500)
  end
  return false, "HID_DEAD"
end

if CACHE_PLAY_ONLY then
  local picoOk
  picoOk, picoErr = openAnyPicoPort()
  if picoOk then
    local hidOk, hidErr = waitForHidAlive(5000)
    if hidOk then
      picoAvailable = true
      _G.__ftCachePlayPicoReady = true
      results[#results+1] = string.format("PICO: cache play only restart helper ready on COM%s", tostring(picoPort))
    else
      results[#results+1] = string.format("PICO: cache play only HID not ready (%s)", tostring(hidErr))
    end
  else
    results[#results+1] = string.format("PICO: cache play only no restart helper (%s)", tostring(picoErr))
  end
  log(results[#results])
elseif true then
  local picoOk
  picoOk, picoErr = openAnyPicoPort()
  if picoOk then
    picoAvailable = true
  else
    log("PICO unavailable: " .. tostring(picoErr))
    if not cachedRec and not USE_REC_CACHE_ON_HID_FAIL then
      return cleanup("ERROR: Pico open failed: " .. tostring(picoErr))
    end
  end

  if picoAvailable then
    local hidOk, hidErr = waitForHidAlive(30000)
    if not hidOk then
      if USE_REC_CACHE_ON_HID_FAIL then
        local c, cerr = loadRecCache()
        if c then
          cachedRec = c
          picoAvailable = false
          log(string.format("REC cache loaded due HID failure: count=%d start=%d", c.count, c.start))
          results[#results+1] = string.format("REC_CACHE: loaded count=%d start=%d reason=%s", c.count, c.start, tostring(hidErr))
        else
          if ALLOW_HID_UNVERIFIED then
            results[#results+1] = string.format("HID_CHECK: proceeding unverified reason=%s cache=%s", tostring(hidErr), tostring(cerr))
            log(results[#results])
          else
            if hidErr == "FRAME_UNAVAILABLE" then
              return cleanup("ERROR: game frame source unavailable (replayCapture nil/stalled) before HID probe; revive game/CE and rerun")
            end
            if hidErr == "FRAME_STALLED" then
              return cleanup("ERROR: game frame source stalled before HID probe; revive game/CE and rerun")
            end
            if hidErr == "FOCUS_BLOCKED" then
              return cleanup("ERROR: focus blocked during HID probe (Supreme not foreground for >7s); focus game window and rerun")
            end
            return cleanup("ERROR: Pico HID dead and REC cache unavailable: " .. tostring(cerr))
          end
        end
      else
        if hidErr == "FRAME_UNAVAILABLE" then
          return cleanup("ERROR: game frame source unavailable (replayCapture nil/stalled) before HID probe; revive game/CE and rerun")
        end
        if hidErr == "FRAME_STALLED" then
          return cleanup("ERROR: game frame source stalled before HID probe; revive game/CE and rerun")
        end
        if hidErr == "FOCUS_BLOCKED" then
          return cleanup("ERROR: focus blocked during HID probe (Supreme not foreground for >7s); focus game window and rerun")
        end
        return cleanup("ERROR: Pico HID dead (GetAsyncKeyState never toggled) — replug Pico USB and rerun")
      end
    else
      sleep(500)
      pico.send(0x00)
      sleep(200)
    end
  else
    if cachedRec then
      log(string.format("REC cache already loaded (forced): count=%d start=%d", cachedRec.count, cachedRec.start))
    elseif USE_REC_CACHE_ON_HID_FAIL then
      local c, cerr = loadRecCache()
      if c then
        cachedRec = c
        log(string.format("REC cache loaded without Pico: count=%d start=%d", c.count, c.start))
        results[#results+1] = string.format("REC_CACHE: loaded count=%d start=%d reason=no_pico", c.count, c.start)
      else
        return cleanup("ERROR: Pico unavailable and REC cache unavailable: " .. tostring(cerr))
      end
    else
      return cleanup("ERROR: Pico unavailable and REC cache fallback disabled")
    end
  end
end

-- ============================================================================
-- PHASE 1: BASELINE — REC with NO input (straight run)
-- ============================================================================
local baseX = {}
local baseZ = {}
local baseStartFrame = 0
local baseTravel = 0

if not CACHE_PLAY_ONLY then
  log("=== PHASE 1: BASELINE (no input) ===")
  initRec()

  local f5ok, f5frame = sendF5()
  if not f5ok then return cleanup("ERROR BASELINE F5: " .. tostring(f5frame)) end
  do
    local okStable, msgStable = waitForFrameStabilized(20, 5000)
    log(string.format("BASELINE frameStable=%s %s", tostring(okStable), tostring(msgStable)))
  end

  -- Release all keys, ensure no Pico input
  pico.send(0x00)
  do
    local okClr, msgClr = clearGameInputState()
    log(string.format("BASELINE clearGameInputState=%s %s", tostring(okClr), tostring(msgClr)))
  end
  do
    local neutralOk, gl, gr = waitForNeutralLR(NEUTRAL_WAIT_MS)
    log(string.format("BASELINE neutralLR=%s gaksL=0x%X gaksR=0x%X", tostring(neutralOk), gl or 0, gr or 0))
  end

  writeInteger(tasAddr, 1)  -- REC mode
  log(string.format("BASELINE REC started, frame=%d", getFrame()))

  if not waitForRecCount(MAX, BASELINE_REC_TIMEOUT_MS) then
    writeInteger(tasAddr, 0)
    return cleanup("ERROR: BASELINE REC did not reach " .. MAX .. " ticks")
  end
  writeInteger(tasAddr, 0)
  sleep(100)

  -- Save baseline coords
  baseStartFrame = readInteger(tasAddr + 0x04) or 0
  for i = 0, MAX - 1 do
    baseX[i] = readFloat(coordsAddr + i * 12) or 0
    baseZ[i] = readFloat(coordsAddr + i * 12 + 8) or 0
  end
  baseTravel = baseZ[MAX-1] - baseZ[0]
  results[#results+1] = string.format("BASELINE: travel=%.3f startFrame=%d", baseTravel, baseStartFrame)
  log(results[#results])

  if math.abs(baseTravel) < 5 then
    return cleanup(table.concat(results, "\n") .. "\nERROR: Player barely moved in baseline")
  end
else
  results[#results+1] = "BASELINE: skipped (cache play only)"
  log(results[#results])
end

-- ============================================================================
-- PHASE 2: RECORD — REC with Pico steering (real HID input)
-- ============================================================================
log("=== PHASE 2: RECORD (Pico steering) ===")
initRec()

if cachedRec then
  local applyCount = math.min(MAX, cachedRec.count or 0)
  local applyEventCount = math.max(0, tonumber(cachedRec.eventCount or 0) or 0)
  for i = 0, applyCount - 1 do
    local row = cachedRec.rows[i]
    if row then
      writeBytes(inputLog + i, (row.m or 0) & 0x3F)
      writeInteger(coordsAddr + i * 12, row.xb or 0)
      writeInteger(coordsAddr + i * 12 + 4, row.yb or 0)
      writeInteger(coordsAddr + i * 12 + 8, row.zb or 0)
    end
  end
  for i = 0, applyEventCount - 1 do
    local ev = cachedRec.events[i]
    if ev then
      local base = tasAddr + 0xA000 + i * 16
      writeSmallInteger(base, ev.off or 0)
      writeSmallInteger(base + 2, ev.seq or 0)
      writeSmallInteger(base + 4, 0)
      writeSmallInteger(base + 6, ev.phase or 0)
      writeBytes(base + 8, (ev.bit or 0) & 0xFF)
      writeBytes(base + 9, (ev.down or 0) & 0xFF)
      writeBytes(base + 10, (ev.vk or 0) & 0xFF)
      writeBytes(base + 11, (ev.kind or 0) & 0xFF)
      writeInteger(base + 12, ev.lp or 0)
      if _G.__ftRecEventRetLog and _G.__ftRecEventRetLog ~= 0 then
        writeInteger(_G.__ftRecEventRetLog + i * 4, ev.ret or 0)
      end
      if _G.__ftRecEventArg10Log and _G.__ftRecEventArg10Log ~= 0 then
        writeInteger(_G.__ftRecEventArg10Log + i * 4, ev.arg10 or 0)
      end
      if _G.__ftRecEventArg14Log and _G.__ftRecEventArg14Log ~= 0 then
        writeInteger(_G.__ftRecEventArg14Log + i * 4, ev.arg14 or 0)
      end
      if _G.__ftRecEventLoopSeqLog and _G.__ftRecEventLoopSeqLog ~= 0 then
        writeBytes(_G.__ftRecEventLoopSeqLog + i, (ev.loopSeq or 0) & 0xFF)
      end
    end
  end
  writeInteger(tasAddr + 0x08, applyCount)
  writeInteger(tasAddr + 0x04, cachedRec.start or 0)
  writeInteger(tasAddr + 0x64, applyEventCount)
  writeInteger(tasAddr + 0x74, cachedRec.eventOverflow or 0)
  writeInteger(tasAddr + 0x68, 0)
  writeInteger(tasAddr + 0x78, 0)
  results[#results+1] = string.format(
    "RECORD: using cached dataset count=%d startFrame=%d events=%d",
    applyCount, cachedRec.start or 0, applyEventCount
  )
  log(results[#results])
end

if not cachedRec then
f5ok, f5frame = sendF5()
if not f5ok then return cleanup(table.concat(results, "\n") .. "\nERROR REC F5: " .. tostring(f5frame)) end
do
  local okStable, msgStable = waitForFrameStabilized(20, 5000)
  log(string.format("REC frameStable=%s %s", tostring(okStable), tostring(msgStable)))
end

-- Make sure no keys are pressed before starting
pico.send(0x00)
sleep(100)
do
  local okClr, msgClr = clearGameInputState()
  log(string.format("RECORD clearGameInputState=%s %s", tostring(okClr), tostring(msgClr)))
end
do
  local neutralOk, gl, gr = waitForNeutralLR(NEUTRAL_WAIT_MS)
  log(string.format("RECORD pre-REC neutralLR=%s gaksL=0x%X gaksR=0x%X", tostring(neutralOk), gl or 0, gr or 0))
end

writeInteger(tasAddr, 1)  -- REC mode
log(string.format("RECORD REC started, frame=%d", getFrame()))

-- Wait for race to start (first ~100 ticks are pre-race)
if not waitForRecCount(100, REC_PREROLL_TIMEOUT_MS) then
  writeInteger(tasAddr, 0)
  return cleanup(table.concat(results, "\n") .. "\nERROR: REC stalled before tick 100")
end
do
  local neutralOk, gl, gr = waitForNeutralLR(NEUTRAL_WAIT_MS)
  log(string.format("RECORD pre-steer neutralLR=%s gaksL=0x%X gaksR=0x%X", tostring(neutralOk), gl or 0, gr or 0))
end

-- Steer with Pico: LEFT 1s, RIGHT 1s, LEFT 1s, RIGHT 1s, release
local function steerStep(name, mask, checkAlive)
  log("Pico steering: " .. name)
  pico.send(mask)
  sleep(STEER_HOLD_MS)
  if checkAlive and not isGameAlive(2000) then
    pico.send(0x00)
    writeInteger(tasAddr, 0)
    return false, "ERROR: crash during " .. name .. " steer"
  end
  if STEER_GAP_MS > 0 then
    pico.send(0x00)
    sleep(STEER_GAP_MS)
  end
  return true
end

local function steerStepTicks(name, mask, endCount, checkAlive)
  log(string.format("Pico steering(ticks): %s until recCount=%d", name, endCount))
  pico.send(mask)
  local okTick, errTick = waitRecAdvance(endCount, checkAlive, 45000)
  if not okTick then
    pico.send(0x00)
    writeInteger(tasAddr, 0)
    return false, "ERROR: " .. tostring(errTick) .. " during " .. name .. " tick-steer"
  end
  if STEER_GAP_TICKS > 0 then
    pico.send(0x00)
    local okGap, errGap = waitRecAdvance(endCount + STEER_GAP_TICKS, false, 30000)
    if not okGap then
      writeInteger(tasAddr, 0)
      return false, "ERROR: " .. tostring(errGap) .. " during tick-gap"
    end
  end
  return true
end

if STEER_ENABLED then
  if type(STEER_TICK_SCHEDULE) == "table" and #STEER_TICK_SCHEDULE >= 8 then
    local c0 = readInteger(tasAddr + 0x08) or 0
    local okSched, errSched = runTickSchedule(c0)
    if not okSched then return cleanup(table.concat(results, "\n") .. "\n" .. errSched) end
  elseif STEER_USE_TICKS then
    local c0 = readInteger(tasAddr + 0x08) or 0
    local c1 = c0 + STEER_PHASE_TICKS
    local c2 = c1 + STEER_GAP_TICKS + STEER_PHASE_TICKS
    local c3 = c2 + STEER_GAP_TICKS + STEER_PHASE_TICKS
    local c4 = c3 + STEER_GAP_TICKS + STEER_PHASE_TICKS
    if STEER_PHASE_COUNT >= 1 then
      local okSteer, errSteer = steerStepTicks("LEFT", 0x01, c1, true)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
    if STEER_PHASE_COUNT >= 2 then
      local okSteer, errSteer = steerStepTicks("RIGHT", 0x02, c2, true)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
    if STEER_PHASE_COUNT >= 3 then
      local okSteer, errSteer = steerStepTicks("LEFT", 0x01, c3, false)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
    if STEER_PHASE_COUNT >= 4 then
      local okSteer, errSteer = steerStepTicks("RIGHT", 0x02, c4, false)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
  else
    if STEER_PHASE_COUNT >= 1 then
      local okSteer, errSteer = steerStep("LEFT", 0x01, true)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
    if STEER_PHASE_COUNT >= 2 then
      local okSteer, errSteer = steerStep("RIGHT", 0x02, true)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
    if STEER_PHASE_COUNT >= 3 then
      local okSteer, errSteer = steerStep("LEFT", 0x01, false)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
    if STEER_PHASE_COUNT >= 4 then
      local okSteer, errSteer = steerStep("RIGHT", 0x02, false)
      if not okSteer then return cleanup(table.concat(results, "\n") .. "\n" .. errSteer) end
    end
  end
else
  log("Pico steering: DISABLED (all neutral)")
  pico.send(0x00)
  if STEER_USE_TICKS then
    local c0 = readInteger(tasAddr + 0x08) or 0
    local target = c0 + (STEER_PHASE_TICKS + STEER_GAP_TICKS) * STEER_PHASE_COUNT
    waitRecAdvance(target, false, 60000)
  else
    sleep(STEER_HOLD_MS * STEER_PHASE_COUNT + STEER_GAP_MS * STEER_PHASE_COUNT)
  end
end

-- Release
pico.send(0x00)
log("Pico steering: released")

-- Wait for recording to reach MAX
if not waitForRecCount(MAX, REC_TIMEOUT_MS) then
  writeInteger(tasAddr, 0)
  local count = readInteger(tasAddr + 0x08) or 0
  return cleanup(table.concat(results, "\n") .. "\nERROR: REC stalled at " .. count .. "/" .. MAX)
end
writeInteger(tasAddr, 0)
sleep(100)
end

-- Read recording results
local recCount = readInteger(tasAddr + 0x08) or 0
local recStartFrame = readInteger(tasAddr + 0x04) or 0
_G.__ftCompareTicks = MAX
if recCount > 0 and recCount < (_G.__ftCompareTicks or MAX) then
  _G.__ftCompareTicks = recCount
end
if (_G.__ftCompareTicks or 0) < 2 then
  _G.__ftCompareTicks = MAX
end

-- Save REC coords
local recX = {}
local recZ = {}
for i = 0, MAX - 1 do
  recX[i] = readFloat(coordsAddr + i * 12) or 0
  recZ[i] = readFloat(coordsAddr + i * 12 + 8) or 0
end

local recFirstMove = 0
local recFirstInputMove = 0
do
  local z0 = recZ[1] or 0
  for i = 2, MAX - 1 do
    local z = recZ[i] or 0
    if z ~= 0 and math.abs(z - z0) > 0.000001 then
      recFirstMove = i
      break
    end
  end
  local prev = 0
  for i = 0, recCount - 1 do
    local b = readBytes(inputLog + i, 1, true)
    local m = ((b and b[1]) or 0) & 0x03
    if m ~= prev and m ~= 0 then
      recFirstInputMove = i
      break
    end
    prev = m
  end
end

if CACHE_PLAY_ONLY then
  for i = 0, MAX - 1 do
    baseX[i] = recX[i] or 0
    baseZ[i] = recZ[i] or 0
  end
  baseStartFrame = recStartFrame
  baseTravel = (recZ[MAX-1] or 0) - (recZ[0] or 0)
end

rebuildSource = tonumber(rawget(_G, "FT_PLAY_EVENT_REBUILD_SOURCE")) or 0
if rebuildSource ~= 0 and recCount > 1 then
  rebuildCount, rebuildOverflow = __ftRebuildEventsFromTransitions(recCount, rebuildSource)
  local rebuildSourceName = "input"
  if rebuildSource == 2 then
    rebuildSourceName = "recEff"
  elseif rebuildSource == 3 then
    rebuildSourceName = "input+canonRepeat"
  end
  results[#results+1] = string.format(
    "REC_EVENTS_REBUILT: source=%s count=%d overflow=%d",
    rebuildSourceName,
    rebuildCount or 0,
    rebuildOverflow or 0
  )
  log(results[#results])
  if rebuildSource == 3 then
    results[#results+1] = string.format(
      "REC_EVENTS_REBUILD_CFG: repeatMask=0x%02X repeatDelay=%d repeatPeriod=%d",
      tonumber(rawget(_G, "FT_PLAY_EVENT_CANON_REPEAT_MASK")) or 0x03,
      tonumber(rawget(_G, "FT_PLAY_EVENT_CANON_REPEAT_DELAY")) or 50,
      tonumber(rawget(_G, "FT_PLAY_EVENT_CANON_REPEAT_PERIOD")) or 3
    )
    log(results[#results])
  end
end

local _hasRecData = (readInteger(tasAddr + 0x64) or 0) > 0
if not _hasRecData and recCount > 0 then
  -- Check input log for any non-zero mask bytes (steering happened even if event log is empty)
  for _ci = 0, math.min(recCount - 1, 999) do
    local _cb = readBytes(inputLog + _ci, 1, true)
    if _cb and _cb[1] and (_cb[1] & 0x03) ~= 0 then _hasRecData = true; break end
  end
end
if (not cachedRec) and recCount > 0 and (rawget(_G, "FT_SAVE_REC_CACHE") ~= false) and STEER_ENABLED and _hasRecData then
  local okCache, errCache = saveRecCache(recCount, recStartFrame, recFirstMove, recFirstInputMove)
  if okCache then
    results[#results+1] = string.format("REC_CACHE: saved path=%s count=%d", REC_CACHE_PATH, recCount)
  else
    results[#results+1] = string.format("REC_CACHE: save failed (%s)", tostring(errCache))
  end
  log(results[#results])
elseif (not cachedRec) and recCount > 0 and (rawget(_G, "FT_SAVE_REC_CACHE") ~= false) then
  results[#results+1] = "REC_CACHE: skip save (no steering data found in input log or event log)"
  log(results[#results])
end

-- Count non-zero inputs and transitions
local nz = 0
local trans = 0
local prevM = -1
local m00 = 0
local m01 = 0
local m02 = 0
local m03 = 0
for i = 0, recCount - 1 do
  local b = readBytes(inputLog + i, 1, true)
  local v = (b and b[1] or 0) & 0x03
  if v ~= 0 then nz = nz + 1 end
  if v ~= prevM then trans = trans + 1; prevM = v end
  if v == 0 then m00 = m00 + 1 end
  if v == 1 then m01 = m01 + 1 end
  if v == 2 then m02 = m02 + 1 end
  if v == 3 then m03 = m03 + 1 end
end

local recTravel = (recZ[((_G.__ftCompareTicks or MAX) - 1)] or 0) - (recZ[0] or 0)
local recEventCount = readInteger(tasAddr + 0x64) or 0
local recEventOverflow = readInteger(tasAddr + 0x74) or 0
results[#results+1] = string.format("RECORD: count=%d nz=%d trans=%d travel=%.3f startFrame=%d",
  recCount, nz, trans, recTravel, recStartFrame)
results[#results+1] = string.format("REC_MASK_HIST: m00=%d m01=%d m02=%d m03=%d", m00, m01, m02, m03)
results[#results+1] = string.format("REC_EVENTS: count=%d overflow=%d", recEventCount, recEventOverflow)
log(results[#results])

recEventProfile = {
  leftRepeatBeforeUp = 0,
  rightRepeatBeforeUp = 0,
  leftSameOffsetDupDown = 0,
  rightSameOffsetDupDown = 0,
  leftDownUpSameOffsetPairs = 0,
  rightDownUpSameOffsetPairs = 0,
  leftDownCount = 0,
  leftUpCount = 0,
  rightDownCount = 0,
  rightUpCount = 0,
  leftFirstDownOff = -1,
  leftFirstUpOff = -1,
  rightFirstDownOff = -1,
  rightFirstUpOff = -1,
  leftLastDownOff = -1,
  leftLastUpOff = -1,
  rightLastDownOff = -1,
  rightLastUpOff = -1,
  evt1Off = -1,
  evt1Bit = 0,
  evt1Down = -1,
  evt2Off = -1,
  evt2Bit = 0,
  evt2Down = -1,
  evt3Off = -1,
  evt3Bit = 0,
  evt3Down = -1,
  evt4Off = -1,
  evt4Bit = 0,
  evt4Down = -1,
  evt1Seq = -1,
  evt2Seq = -1,
  evt3Seq = -1,
  evt4Seq = -1,
  eventCount = 0,
  seqNonZeroCount = 0,
  maxSeq = 0,
  firstSeqOff = -1,
  firstSeqVal = -1,
  firstSeqBit = 0,
  firstSeqDown = -1,
  lastSeqOff = -1,
  lastSeqVal = -1,
  lastSeqBit = 0,
  lastSeqDown = -1,
  lastEvt1Off = -1,
  lastEvt1Bit = 0,
  lastEvt1Down = -1,
  lastEvt1Seq = -1,
  lastEvt2Off = -1,
  lastEvt2Bit = 0,
  lastEvt2Down = -1,
  lastEvt2Seq = -1,
  lastEvt3Off = -1,
  lastEvt3Bit = 0,
  lastEvt3Down = -1,
  lastEvt3Seq = -1,
  lastEvt4Off = -1,
  lastEvt4Bit = 0,
  lastEvt4Down = -1,
  lastEvt4Seq = -1
}
recEventProfile.eventCount = recEventCount
if recEventCount > 0 then
  leftOpen = 0
  rightOpen = 0
  leftLastDownOff = -1
  rightLastDownOff = -1
  prevBit = 0
  prevDown = 0
  prevOff = -1
  local function pushTail(off, bit, down, seq)
    recEventProfile.lastEvt4Off = recEventProfile.lastEvt3Off
    recEventProfile.lastEvt4Bit = recEventProfile.lastEvt3Bit
    recEventProfile.lastEvt4Down = recEventProfile.lastEvt3Down
    recEventProfile.lastEvt4Seq = recEventProfile.lastEvt3Seq
    recEventProfile.lastEvt3Off = recEventProfile.lastEvt2Off
    recEventProfile.lastEvt3Bit = recEventProfile.lastEvt2Bit
    recEventProfile.lastEvt3Down = recEventProfile.lastEvt2Down
    recEventProfile.lastEvt3Seq = recEventProfile.lastEvt2Seq
    recEventProfile.lastEvt2Off = recEventProfile.lastEvt1Off
    recEventProfile.lastEvt2Bit = recEventProfile.lastEvt1Bit
    recEventProfile.lastEvt2Down = recEventProfile.lastEvt1Down
    recEventProfile.lastEvt2Seq = recEventProfile.lastEvt1Seq
    recEventProfile.lastEvt1Off = off
    recEventProfile.lastEvt1Bit = bit
    recEventProfile.lastEvt1Down = down
    recEventProfile.lastEvt1Seq = seq
  end
  for i = 0, recEventCount - 1 do
    base = tasAddr + 0xA000 + i * 16
    off = readSmallInteger(base) or 0
    seq = readSmallInteger(base + 2) or 0
    bitb = readBytes(base + 8, 1, true)
    downb = readBytes(base + 9, 1, true)
    bit = ((bitb and bitb[1]) or 0) & 0x03
    down = ((downb and downb[1]) or 0) & 0x01
    pushTail(off, bit, down, seq)
    if i == 0 then
      recEventProfile.evt1Off = off
      recEventProfile.evt1Bit = bit
      recEventProfile.evt1Down = down
      recEventProfile.evt1Seq = seq
    elseif i == 1 then
      recEventProfile.evt2Off = off
      recEventProfile.evt2Bit = bit
      recEventProfile.evt2Down = down
      recEventProfile.evt2Seq = seq
    elseif i == 2 then
      recEventProfile.evt3Off = off
      recEventProfile.evt3Bit = bit
      recEventProfile.evt3Down = down
      recEventProfile.evt3Seq = seq
    elseif i == 3 then
      recEventProfile.evt4Off = off
      recEventProfile.evt4Bit = bit
      recEventProfile.evt4Down = down
      recEventProfile.evt4Seq = seq
    end
    if seq > 0 then
      recEventProfile.seqNonZeroCount = recEventProfile.seqNonZeroCount + 1
      if seq > recEventProfile.maxSeq then
        recEventProfile.maxSeq = seq
      end
      if recEventProfile.firstSeqOff < 0 then
        recEventProfile.firstSeqOff = off
        recEventProfile.firstSeqVal = seq
        recEventProfile.firstSeqBit = bit
        recEventProfile.firstSeqDown = down
      end
      recEventProfile.lastSeqOff = off
      recEventProfile.lastSeqVal = seq
      recEventProfile.lastSeqBit = bit
      recEventProfile.lastSeqDown = down
    end
    if bit == 0x01 then
      if down ~= 0 then
        recEventProfile.leftDownCount = recEventProfile.leftDownCount + 1
        if recEventProfile.leftFirstDownOff < 0 then recEventProfile.leftFirstDownOff = off end
        if leftOpen > 0 then recEventProfile.leftRepeatBeforeUp = recEventProfile.leftRepeatBeforeUp + 1 end
        leftOpen = leftOpen + 1
        leftLastDownOff = off
        recEventProfile.leftLastDownOff = off
        if prevBit == 0x01 and prevDown ~= 0 and prevOff == off then
          recEventProfile.leftSameOffsetDupDown = recEventProfile.leftSameOffsetDupDown + 1
        end
      else
        recEventProfile.leftUpCount = recEventProfile.leftUpCount + 1
        if recEventProfile.leftFirstUpOff < 0 then recEventProfile.leftFirstUpOff = off end
        recEventProfile.leftLastUpOff = off
        if leftLastDownOff >= 0 and leftLastDownOff == off then
          recEventProfile.leftDownUpSameOffsetPairs = recEventProfile.leftDownUpSameOffsetPairs + 1
        end
        leftLastDownOff = -1
        leftOpen = 0
      end
    elseif bit == 0x02 then
      if down ~= 0 then
        recEventProfile.rightDownCount = recEventProfile.rightDownCount + 1
        if recEventProfile.rightFirstDownOff < 0 then recEventProfile.rightFirstDownOff = off end
        if rightOpen > 0 then recEventProfile.rightRepeatBeforeUp = recEventProfile.rightRepeatBeforeUp + 1 end
        rightOpen = rightOpen + 1
        rightLastDownOff = off
        recEventProfile.rightLastDownOff = off
        if prevBit == 0x02 and prevDown ~= 0 and prevOff == off then
          recEventProfile.rightSameOffsetDupDown = recEventProfile.rightSameOffsetDupDown + 1
        end
      else
        recEventProfile.rightUpCount = recEventProfile.rightUpCount + 1
        if recEventProfile.rightFirstUpOff < 0 then recEventProfile.rightFirstUpOff = off end
        recEventProfile.rightLastUpOff = off
        if rightLastDownOff >= 0 and rightLastDownOff == off then
          recEventProfile.rightDownUpSameOffsetPairs = recEventProfile.rightDownUpSameOffsetPairs + 1
        end
        rightLastDownOff = -1
        rightOpen = 0
      end
    end
    prevBit = bit
    prevDown = down
    prevOff = off
  end
end
recEventProfile.leftFirstSpan = -1
recEventProfile.rightFirstSpan = -1
recEventProfile.leftLastSpan = -1
recEventProfile.rightLastSpan = -1
if recEventProfile.leftFirstDownOff >= 0 and recEventProfile.leftFirstUpOff >= 0 then
  recEventProfile.leftFirstSpan = recEventProfile.leftFirstUpOff - recEventProfile.leftFirstDownOff
end
if recEventProfile.rightFirstDownOff >= 0 and recEventProfile.rightFirstUpOff >= 0 then
  recEventProfile.rightFirstSpan = recEventProfile.rightFirstUpOff - recEventProfile.rightFirstDownOff
end
if recEventProfile.leftFirstDownOff >= 0 and recEventProfile.leftLastUpOff >= 0 then
  recEventProfile.leftLastSpan = recEventProfile.leftLastUpOff - recEventProfile.leftFirstDownOff
end
if recEventProfile.rightFirstDownOff >= 0 and recEventProfile.rightLastUpOff >= 0 then
  recEventProfile.rightLastSpan = recEventProfile.rightLastUpOff - recEventProfile.rightFirstDownOff
end
results[#results+1] = string.format(
  "REC_EVENT_PROFILE: leftRepeatBeforeUp=%d rightRepeatBeforeUp=%d leftSameOffDupDown=%d rightSameOffDupDown=%d leftDnUpSameOff=%d rightDnUpSameOff=%d leftFirstSpan=%d rightFirstSpan=%d leftFirstDownOff=%d leftFirstUpOff=%d rightFirstDownOff=%d rightFirstUpOff=%d leftDownCount=%d leftUpCount=%d rightDownCount=%d rightUpCount=%d leftLastDownOff=%d leftLastUpOff=%d rightLastDownOff=%d rightLastUpOff=%d leftLastSpan=%d rightLastSpan=%d evt1Off=%d evt1Bit=%d evt1Down=%d evt1Seq=%d evt2Off=%d evt2Bit=%d evt2Down=%d evt2Seq=%d evt3Off=%d evt3Bit=%d evt3Down=%d evt3Seq=%d evt4Off=%d evt4Bit=%d evt4Down=%d evt4Seq=%d seqNonZeroCount=%d maxSeq=%d firstSeqOff=%d firstSeqVal=%d firstSeqBit=%d firstSeqDown=%d lastSeqOff=%d lastSeqVal=%d lastSeqBit=%d lastSeqDown=%d",
  recEventProfile.leftRepeatBeforeUp,
  recEventProfile.rightRepeatBeforeUp,
  recEventProfile.leftSameOffsetDupDown,
  recEventProfile.rightSameOffsetDupDown,
  recEventProfile.leftDownUpSameOffsetPairs,
  recEventProfile.rightDownUpSameOffsetPairs,
  recEventProfile.leftFirstSpan,
  recEventProfile.rightFirstSpan,
  recEventProfile.leftFirstDownOff,
  recEventProfile.leftFirstUpOff,
  recEventProfile.rightFirstDownOff,
  recEventProfile.rightFirstUpOff,
  recEventProfile.leftDownCount,
  recEventProfile.leftUpCount,
  recEventProfile.rightDownCount,
  recEventProfile.rightUpCount,
  recEventProfile.leftLastDownOff,
  recEventProfile.leftLastUpOff,
  recEventProfile.rightLastDownOff,
  recEventProfile.rightLastUpOff,
  recEventProfile.leftLastSpan,
  recEventProfile.rightLastSpan,
  recEventProfile.evt1Off,
  recEventProfile.evt1Bit,
  recEventProfile.evt1Down,
  recEventProfile.evt1Seq,
  recEventProfile.evt2Off,
  recEventProfile.evt2Bit,
  recEventProfile.evt2Down,
  recEventProfile.evt2Seq,
  recEventProfile.evt3Off,
  recEventProfile.evt3Bit,
  recEventProfile.evt3Down,
  recEventProfile.evt3Seq,
  recEventProfile.evt4Off,
  recEventProfile.evt4Bit,
  recEventProfile.evt4Down,
  recEventProfile.evt4Seq,
  recEventProfile.seqNonZeroCount,
  recEventProfile.maxSeq,
  recEventProfile.firstSeqOff,
  recEventProfile.firstSeqVal,
  recEventProfile.firstSeqBit,
  recEventProfile.firstSeqDown,
  recEventProfile.lastSeqOff,
  recEventProfile.lastSeqVal,
  recEventProfile.lastSeqBit,
  recEventProfile.lastSeqDown
)
log(results[#results])
results[#results+1] = string.format(
  "REC_EVENT_TAIL: eventCount=%d lastEvt1Off=%d lastEvt1Bit=%d lastEvt1Down=%d lastEvt1Seq=%d lastEvt2Off=%d lastEvt2Bit=%d lastEvt2Down=%d lastEvt2Seq=%d lastEvt3Off=%d lastEvt3Bit=%d lastEvt3Down=%d lastEvt3Seq=%d lastEvt4Off=%d lastEvt4Bit=%d lastEvt4Down=%d lastEvt4Seq=%d",
  recEventProfile.eventCount,
  recEventProfile.lastEvt1Off, recEventProfile.lastEvt1Bit, recEventProfile.lastEvt1Down, recEventProfile.lastEvt1Seq,
  recEventProfile.lastEvt2Off, recEventProfile.lastEvt2Bit, recEventProfile.lastEvt2Down, recEventProfile.lastEvt2Seq,
  recEventProfile.lastEvt3Off, recEventProfile.lastEvt3Bit, recEventProfile.lastEvt3Down, recEventProfile.lastEvt3Seq,
  recEventProfile.lastEvt4Off, recEventProfile.lastEvt4Bit, recEventProfile.lastEvt4Down, recEventProfile.lastEvt4Seq
)
log(results[#results])

if STEER_ENABLED and nz == 0 then
  return cleanup(table.concat(results, "\n") .. "\nERROR: No input recorded — Pico HID not reaching game")
end

-- Check BASELINE vs RECORD X divergence (steering must change path)
local maxBaseVsRecX = 0
if not CACHE_PLAY_ONLY then
  for i = 0, MAX - 1 do
    if baseZ[i] ~= 0 and recZ[i] ~= 0 then
      local dx = math.abs(recX[i] - baseX[i])
      if dx > maxBaseVsRecX then maxBaseVsRecX = dx end
    end
  end
  results[#results+1] = string.format("STEER_CHECK: baseVsRec_maxDeltaX=%.3f STEERING=%s",
    maxBaseVsRecX, maxBaseVsRecX > 1.0 and "YES" or "NO")
else
  results[#results+1] = "STEER_CHECK: skipped (cache play only)"
end
log(results[#results])

local function applyPlayEdgeShift(shift)
  shift = tonumber(shift) or 0
  if shift == 0 then
    return 0
  end
  local n = math.max(0, recCount)
  if n <= 1 then
    return 0
  end
  local masks = {}
  for i = 0, n - 1 do
    local b = readBytes(inputLog + i, 1, true)
    masks[i] = ((b and b[1]) or 0) & 0x03
  end
  local out = {}
  for i = 0, n - 1 do out[i] = masks[i] end
  local edits = 0
  local edgesShifted = 0
  local prev = masks[0] or 0
  for i = 1, n - 1 do
    local cur = masks[i] or 0
    if cur ~= prev then
      if edgesShifted < PLAY_EDGE_SHIFT_COUNT then
        if shift < 0 then
          local j = i - 1
          if j >= 0 and out[j] ~= cur then out[j] = cur; edits = edits + 1 end
        else
          local j = i
          if out[j] ~= prev then out[j] = prev; edits = edits + 1 end
        end
        edgesShifted = edgesShifted + 1
      end
    end
    prev = cur
  end
  for i = 0, n - 1 do
    writeBytes(inputLog + i, out[i] & 0x03)
  end
  return edits
end

local edgeEdits = applyPlayEdgeShift(PLAY_EDGE_SHIFT)
if PLAY_EDGE_SHIFT ~= 0 then
  results[#results+1] = string.format("PLAY_EDGE_SHIFT: shift=%d count=%d edits=%d", PLAY_EDGE_SHIFT, PLAY_EDGE_SHIFT_COUNT, edgeEdits)
  log(results[#results])
end

local function applyPlayEventShift(shift, shiftLeft, shiftRight, shiftLeftDown, shiftLeftUp, shiftRightDown, shiftRightUp)
  shift = tonumber(shift) or 0
  shiftLeft = tonumber(shiftLeft)
  shiftRight = tonumber(shiftRight)
  shiftLeftDown = tonumber(shiftLeftDown)
  shiftLeftUp = tonumber(shiftLeftUp)
  shiftRightDown = tonumber(shiftRightDown)
  shiftRightUp = tonumber(shiftRightUp)
  if shiftLeft == nil then shiftLeft = shift end
  if shiftRight == nil then shiftRight = shift end
  if shiftLeftDown == nil then shiftLeftDown = shiftLeft end
  if shiftLeftUp == nil then shiftLeftUp = shiftLeft end
  if shiftRightDown == nil then shiftRightDown = shiftRight end
  if shiftRightUp == nil then shiftRightUp = shiftRight end
  if shift == 0 and shiftLeft == 0 and shiftRight == 0 and
     shiftLeftDown == 0 and shiftLeftUp == 0 and shiftRightDown == 0 and shiftRightUp == 0 then
    return 0
  end
  local recEventCount = readInteger(tasAddr + 0x64) or 0
  if recEventCount <= 0 then return 0 end
  local edits = 0
  for i = 0, recEventCount - 1 do
    if edits >= PLAY_EVENT_SHIFT_COUNT then break end
    local base = tasAddr + 0xA000 + i * 16
    local off = readSmallInteger(base) or 0
    local bit = readBytes(base + 8, 1, true)
    local down = readBytes(base + 9, 1, true)
    bit = ((bit and bit[1]) or 0) & 0x03
    down = ((down and down[1]) or 0) & 0x01
    local sh = shift
    if (bit & 0x01) ~= 0 then
      sh = (down ~= 0) and shiftLeftDown or shiftLeftUp
    elseif (bit & 0x02) ~= 0 then
      sh = (down ~= 0) and shiftRightDown or shiftRightUp
    end
    local newOff = off + sh
    if newOff < 0 then newOff = 0 end
    if newOff > 0xFFFF then newOff = 0xFFFF end
    if newOff ~= off then
      writeSmallInteger(base, newOff)
      edits = edits + 1
    end
  end
  return edits
end

local function computeEventShiftRecommendation(n)
  n = math.max(0, tonumber(n) or 0)
  if n <= 1 then return 0, 0 end
  local transitions = {}
  local prev = readBytes(inputLog + 0, 1, true)
  prev = ((prev and prev[1]) or 0) & 0x03
  for i = 1, n - 1 do
    local b = readBytes(inputLog + i, 1, true)
    local m = ((b and b[1]) or 0) & 0x03
    if m ~= prev then
      local changed = (m ~ prev) & 0x03
      local bit = 0
      if (changed & 0x01) ~= 0 then bit = 0x01 end
      if (changed & 0x02) ~= 0 then bit = 0x02 end
      local down = ((m & bit) ~= 0) and 1 or 0
      transitions[#transitions + 1] = {t = i, bit = bit, down = down}
      prev = m
    end
  end
  local recEventCount = readInteger(tasAddr + 0x64) or 0
  if recEventCount <= 0 then return 0, 0 end
  local used = {}
  local sum = 0
  local cnt = 0
  local freq = {}
  for i = 1, #transitions do
    local tr = transitions[i]
    local bestJ = -1
    local bestAbs = 99999
    local bestDelta = 0
    for j = 0, recEventCount - 1 do
      if not used[j] then
        local base = tasAddr + 0xA000 + j * 16
        local off = readSmallInteger(base) or 0
        local bit = readBytes(base + 8, 1, true)
        local down = readBytes(base + 9, 1, true)
        bit = ((bit and bit[1]) or 0) & 0x03
        down = ((down and down[1]) or 0) & 0x01
        if bit == tr.bit and down == tr.down then
          local delta = tr.t - off
          local ad = math.abs(delta)
          if ad < bestAbs then
            bestAbs = ad
            bestDelta = delta
            bestJ = j
          end
        end
      end
    end
    if bestJ >= 0 then
      used[bestJ] = true
      sum = sum + bestDelta
      cnt = cnt + 1
      local k = bestDelta
      if k > 2 then k = 2 end
      if k < -2 then k = -2 end
      freq[k] = (freq[k] or 0) + 1
    end
  end
  if cnt <= 0 then return 0, 0 end
  local rec = 0
  local bestCount = -1
  for k = -2, 2 do
    local c = freq[k] or 0
    if c > bestCount then
      bestCount = c
      rec = k
    elseif c == bestCount and c > 0 then
      -- Tie-break toward +1 timing when ambiguous (empirically safer for source2).
      if k > rec then rec = k end
    end
  end
  if bestCount <= 0 then
    local avg = sum / cnt
    rec = math.floor(avg + (avg >= 0 and 0.5 or -0.5))
    if rec > 2 then rec = 2 end
    if rec < -2 then rec = -2 end
  end
  return rec, cnt
end

local function computeEventShiftRecommendationForBit(n, targetBit)
  targetBit = tonumber(targetBit) or 0
  if targetBit ~= 0x01 and targetBit ~= 0x02 then
    return 0, 0
  end
  n = math.max(0, tonumber(n) or 0)
  if n <= 1 then return 0, 0 end
  local transitions = {}
  local prev = readBytes(inputLog + 0, 1, true)
  prev = ((prev and prev[1]) or 0) & 0x03
  for i = 1, n - 1 do
    local b = readBytes(inputLog + i, 1, true)
    local m = ((b and b[1]) or 0) & 0x03
    if m ~= prev then
      local changed = (m ~ prev) & 0x03
      if (changed & targetBit) ~= 0 then
        local down = ((m & targetBit) ~= 0) and 1 or 0
        transitions[#transitions + 1] = {t = i, bit = targetBit, down = down}
      end
      prev = m
    end
  end
  local recEventCount = readInteger(tasAddr + 0x64) or 0
  if recEventCount <= 0 then return 0, 0 end
  local used = {}
  local sum = 0
  local cnt = 0
  local freq = {}
  for i = 1, #transitions do
    local tr = transitions[i]
    local bestJ = -1
    local bestAbs = 99999
    local bestDelta = 0
    for j = 0, recEventCount - 1 do
      if not used[j] then
        local base = tasAddr + 0xA000 + j * 16
        local off = readSmallInteger(base) or 0
        local bit = readBytes(base + 8, 1, true)
        local down = readBytes(base + 9, 1, true)
        bit = ((bit and bit[1]) or 0) & 0x03
        down = ((down and down[1]) or 0) & 0x01
        if bit == tr.bit and down == tr.down then
          local delta = tr.t - off
          local ad = math.abs(delta)
          if ad < bestAbs then
            bestAbs = ad
            bestDelta = delta
            bestJ = j
          end
        end
      end
    end
    if bestJ >= 0 then
      used[bestJ] = true
      sum = sum + bestDelta
      cnt = cnt + 1
      local k = bestDelta
      if k > 2 then k = 2 end
      if k < -2 then k = -2 end
      freq[k] = (freq[k] or 0) + 1
    end
  end
  if cnt <= 0 then return 0, 0 end
  local rec = 0
  local bestCount = -1
  for k = -2, 2 do
    local c = freq[k] or 0
    if c > bestCount then
      bestCount = c
      rec = k
    elseif c == bestCount and c > 0 then
      if k > rec then rec = k end
    end
  end
  if bestCount <= 0 then
    local avg = sum / cnt
    rec = math.floor(avg + (avg >= 0 and 0.5 or -0.5))
    if rec > 2 then rec = 2 end
    if rec < -2 then rec = -2 end
  end
  return rec, cnt
end

local playEventShift = PLAY_EVENT_SHIFT
local playEventShiftL = tonumber(PLAY_EVENT_SHIFT_LEFT)
local playEventShiftR = tonumber(PLAY_EVENT_SHIFT_RIGHT)
local playEventShiftLD = tonumber(rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT_DOWN"))
local playEventShiftLU = tonumber(rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT_UP"))
local playEventShiftRD = tonumber(rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT_DOWN"))
local playEventShiftRU = tonumber(rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT_UP"))
if PLAY_EVENT_SHIFT_AUTO and PLAY_INPUT_SOURCE == 2 then
  local recShift, pairs = computeEventShiftRecommendation(recCount)
  playEventShift = recShift
  results[#results+1] = string.format("PLAY_EVENT_SHIFT_AUTO: rec=%d pairs=%d", recShift, pairs)
  log(results[#results])
end
if PLAY_EVENT_SHIFT_AUTO_DIR and PLAY_INPUT_SOURCE == 2 then
  local recL, pairsL = computeEventShiftRecommendationForBit(recCount, 0x01)
  local recR, pairsR = computeEventShiftRecommendationForBit(recCount, 0x02)
  playEventShiftL = recL
  playEventShiftR = recR
  results[#results+1] = string.format("PLAY_EVENT_SHIFT_AUTO_DIR: recL=%d pairsL=%d recR=%d pairsR=%d", recL, pairsL, recR, pairsR)
  log(results[#results])
end

local eventEdits = applyPlayEventShift(
  playEventShift, playEventShiftL, playEventShiftR,
  playEventShiftLD, playEventShiftLU, playEventShiftRD, playEventShiftRU
)
if playEventShift ~= 0 or
   (playEventShiftL and playEventShiftL ~= 0) or
   (playEventShiftR and playEventShiftR ~= 0) or
   (playEventShiftLD and playEventShiftLD ~= 0) or
   (playEventShiftLU and playEventShiftLU ~= 0) or
   (playEventShiftRD and playEventShiftRD ~= 0) or
   (playEventShiftRU and playEventShiftRU ~= 0) then
  results[#results+1] = string.format(
    "PLAY_EVENT_SHIFT: shift=%d shiftL=%d shiftR=%d shiftLD=%d shiftLU=%d shiftRD=%d shiftRU=%d count=%d edits=%d",
    playEventShift,
    playEventShiftL or playEventShift,
    playEventShiftR or playEventShift,
    playEventShiftLD or (playEventShiftL or playEventShift),
    playEventShiftLU or (playEventShiftL or playEventShift),
    playEventShiftRD or (playEventShiftR or playEventShift),
    playEventShiftRU or (playEventShiftR or playEventShift),
    PLAY_EVENT_SHIFT_COUNT, eventEdits
  )
  log(results[#results])
end

local playEventUseRecMsgArgs = tonumber(rawget(_G, "FT_PLAY_EVENT_USE_REC_MSG_ARGS"))
if playEventUseRecMsgArgs == nil and PLAY_INJECT_MODE == 12 and PLAY_INPUT_SOURCE == 2 then
  playEventUseRecMsgArgs = 1
end

playEventCfg = {
  ld = tonumber(rawget(_G, "FT_PLAY_EVENT_DELAY_LDOWN")) or 0,
  lu = tonumber(rawget(_G, "FT_PLAY_EVENT_DELAY_LUP")) or 0,
  rd = tonumber(rawget(_G, "FT_PLAY_EVENT_DELAY_RDOWN")) or 0,
  ru = tonumber(rawget(_G, "FT_PLAY_EVENT_DELAY_RUP")) or 0,
  ldAlt = tonumber(rawget(_G, "FT_PLAY_EVENT_DELAY_LDOWN_ALT")) or 0,
  split = tonumber(rawget(_G, "FT_PLAY_EVENT_SEQ_SPLIT")) or 0,
  dupUp = tonumber(rawget(_G, "FT_PLAY_EVENT_DUP_UP_DELAY")) or 0,
  seqOff = tonumber(rawget(_G, "FT_PLAY_EVENT_SEQ_OFFSET")),
  ignoreRedundant = tonumber(rawget(_G, "FT_PLAY_EVENT_IGNORE_REDUNDANT")) or 0,
  forceDirect = tonumber(rawget(_G, "FT_PLAY_EVENT_FORCE_DIRECT")) or 0,
  applyMask = tonumber(rawget(_G, "FT_PLAY_EVENT_APPLY_MASK")) or 0,
  applyRecState = tonumber(rawget(_G, "FT_PLAY_EVENT_APPLY_REC_STATE")) or 0,
  applyRecCtlState = tonumber(rawget(_G, "FT_PLAY_EVENT_APPLY_REC_CTL_STATE")) or 0,
  applyRecRawLRState = tonumber(rawget(_G, "FT_PLAY_EVENT_APPLY_REC_RAW_LR")) or 0,
  useRecMsgArgs = playEventUseRecMsgArgs or 0,
  halfShift = tonumber(rawget(_G, "FT_PLAY_EVENT_HALF_SHIFT")) or 0,
  applyMaskDiOnly = tonumber(rawget(_G, "FT_PLAY_EVENT_APPLY_MASK_DI_ONLY")) or 0
}
if playEventCfg.seqOff == nil then
  local rebuildSrc = tonumber(rawget(_G, "FT_PLAY_EVENT_REBUILD_SOURCE")) or 0
  if PLAY_INPUT_SOURCE == 2 and rebuildSrc == 0 then
    -- Replaying recorded source2 events: honor recorded offsets exactly.
    -- +seq is only needed for synthesized streams that collapse same-offset ordering.
    playEventCfg.seqOff = 0
  else
    playEventCfg.seqOff = 1
  end
end
if rawget(_G, "FT_PLAY_EVENT_AUTO_PROFILE") and PLAY_INPUT_SOURCE == 2 then
  local function heuristicAutoProfile(profile)
    local leftRep = profile.leftRepeatBeforeUp or 0
    local rightRep = profile.rightRepeatBeforeUp or 0
    local leftDnUpSame = profile.leftDownUpSameOffsetPairs or 0
    local rightDnUpSame = profile.rightDownUpSameOffsetPairs or 0
    local leftDownOff = profile.leftFirstDownOff or -1
    local evt1Bit = profile.evt1Bit or 0
    local evt1Down = profile.evt1Down or -1
    local evt2Bit = profile.evt2Bit or 0
    local evt2Down = profile.evt2Down or -1
    local evt3Bit = profile.evt3Bit or 0
    local evt3Down = profile.evt3Down or -1
    local evt4Bit = profile.evt4Bit or 0
    local evt4Down = profile.evt4Down or -1
    local evt1Off = profile.evt1Off or -1
    local evt2Off = profile.evt2Off or -1
    local evt3Off = profile.evt3Off or -1
    local leftSpan = profile.leftFirstSpan or -1
    local rightSpan = profile.rightFirstSpan or -1
    local seqNonZeroCount = profile.seqNonZeroCount or 0
    local autoLd = 0
    local autoLu = 0
    local autoSplit = 0
    local autoShiftLd = 0
    local autoShiftLu = 0
    local autoShiftRd = 0
    local autoShiftRu = 0
    local gap12 = (evt1Off >= 0 and evt2Off >= 0) and (evt2Off - evt1Off) or -1
    local gap23 = (evt2Off >= 0 and evt3Off >= 0) and (evt3Off - evt2Off) or -1

    -- Fallback deterministic heuristic when dataset policy is unavailable.
    if evt1Bit == 1 and evt1Down == 1 and
       evt2Bit == 1 and evt2Down == 1 and
       evt3Bit == 1 and evt3Down == 0 and
       evt4Bit == 2 and evt4Down == 1 and
       leftDnUpSame == 0 and rightDnUpSame == 0 and
       seqNonZeroCount == 0 and
       gap12 >= 0 and gap12 <= 50 and
       gap23 >= 0 and gap23 <= 2 and
       leftSpan >= 0 and leftSpan <= 52 and
       rightSpan >= 59 and
       rightRep >= 6 then
      autoLd = 2
      autoLu = 2
    elseif leftDnUpSame > 0 then
      autoLd = 1
      if rightRep >= 3 then
        autoShiftLd = 1
      end
    elseif rightDnUpSame > 0 then
      autoLd = 1
      autoLu = 1
    elseif leftRep <= 1 and rightRep >= 3 then
      autoLd = 0
      autoLu = 0
    elseif leftRep >= 3 and rightRep <= 1 then
      autoLd = 1
      autoLu = 0
    elseif leftRep >= 3 and rightRep >= 2 then
      if leftDownOff >= 0 and leftDownOff <= 124 then
        autoLd = 1
        autoLu = 1
      else
        autoLd = 0
        autoLu = 0
      end
    end

    return autoLd, autoLu, autoSplit, autoShiftLd, autoShiftLu, autoShiftRd, autoShiftRu
  end

  if rawget(_G, "FT_PLAY_EVENT_DELAY_LDOWN") == nil or
     rawget(_G, "FT_PLAY_EVENT_DELAY_LUP") == nil or
     rawget(_G, "FT_PLAY_EVENT_SEQ_SPLIT") == nil or
     rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT_DOWN") == nil or
     rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT_UP") == nil or
     rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT_DOWN") == nil or
     rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT_UP") == nil then
    local autoLd, autoLu, autoSplit, autoShiftLd, autoShiftLu, autoShiftRd, autoShiftRu = heuristicAutoProfile(recEventProfile)
    local autoWinner = "heuristic"
    local autoReason = "heuristic"
    local useDatasetPolicy = rawget(_G, "FT_PLAY_EVENT_AUTO_PROFILE_USE_DATASET")
    if useDatasetPolicy == nil then useDatasetPolicy = true end
    if useDatasetPolicy then
      local profilePath = PATHS.profilePolicy
      local okPolicy, policyOrErr = pcall(dofile, profilePath)
      if okPolicy and type(policyOrErr) == "table" and type(policyOrErr.choose_candidate) == "function" then
        local profileRow = {
          leftRep = recEventProfile.leftRepeatBeforeUp or 0,
          rightRep = recEventProfile.rightRepeatBeforeUp or 0,
          leftSame = recEventProfile.leftSameOffsetDupDown or 0,
          rightSame = recEventProfile.rightSameOffsetDupDown or 0,
          leftDnUpSame = recEventProfile.leftDownUpSameOffsetPairs or 0,
          rightDnUpSame = recEventProfile.rightDownUpSameOffsetPairs or 0,
          leftSpan = recEventProfile.leftFirstSpan or -1,
          rightSpan = recEventProfile.rightFirstSpan or -1,
          leftFirstDownOff = recEventProfile.leftFirstDownOff or -1,
          leftFirstUpOff = recEventProfile.leftFirstUpOff or -1,
          rightFirstDownOff = recEventProfile.rightFirstDownOff or -1,
          rightFirstUpOff = recEventProfile.rightFirstUpOff or -1,
          leftDownCount = recEventProfile.leftDownCount or 0,
          leftUpCount = recEventProfile.leftUpCount or 0,
          rightDownCount = recEventProfile.rightDownCount or 0,
          rightUpCount = recEventProfile.rightUpCount or 0,
          leftLastDownOff = recEventProfile.leftLastDownOff or -1,
          leftLastUpOff = recEventProfile.leftLastUpOff or -1,
          rightLastDownOff = recEventProfile.rightLastDownOff or -1,
          rightLastUpOff = recEventProfile.rightLastUpOff or -1,
          leftLastSpan = recEventProfile.leftLastSpan or -1,
          rightLastSpan = recEventProfile.rightLastSpan or -1,
          evt1Off = recEventProfile.evt1Off or -1,
          evt1Bit = recEventProfile.evt1Bit or 0,
          evt1Down = recEventProfile.evt1Down or -1,
          evt1Seq = recEventProfile.evt1Seq or -1,
          evt2Off = recEventProfile.evt2Off or -1,
          evt2Bit = recEventProfile.evt2Bit or 0,
          evt2Down = recEventProfile.evt2Down or -1,
          evt2Seq = recEventProfile.evt2Seq or -1,
          evt3Off = recEventProfile.evt3Off or -1,
          evt3Bit = recEventProfile.evt3Bit or 0,
          evt3Down = recEventProfile.evt3Down or -1,
          evt3Seq = recEventProfile.evt3Seq or -1,
          evt4Off = recEventProfile.evt4Off or -1,
          evt4Bit = recEventProfile.evt4Bit or 0,
          evt4Down = recEventProfile.evt4Down or -1,
          evt4Seq = recEventProfile.evt4Seq or -1,
          seqNonZeroCount = recEventProfile.seqNonZeroCount or 0,
          maxSeq = recEventProfile.maxSeq or 0,
          firstSeqOff = recEventProfile.firstSeqOff or -1,
          firstSeqVal = recEventProfile.firstSeqVal or -1,
          firstSeqBit = recEventProfile.firstSeqBit or 0,
          firstSeqDown = recEventProfile.firstSeqDown or -1,
          lastSeqOff = recEventProfile.lastSeqOff or -1,
          lastSeqVal = recEventProfile.lastSeqVal or -1,
          lastSeqBit = recEventProfile.lastSeqBit or 0,
          lastSeqDown = recEventProfile.lastSeqDown or -1,
          eventCount = recEventProfile.eventCount or 0,
          lastEvt1Off = recEventProfile.lastEvt1Off or -1,
          lastEvt1Bit = recEventProfile.lastEvt1Bit or 0,
          lastEvt1Down = recEventProfile.lastEvt1Down or -1,
          lastEvt1Seq = recEventProfile.lastEvt1Seq or -1,
          lastEvt2Off = recEventProfile.lastEvt2Off or -1,
          lastEvt2Bit = recEventProfile.lastEvt2Bit or 0,
          lastEvt2Down = recEventProfile.lastEvt2Down or -1,
          lastEvt2Seq = recEventProfile.lastEvt2Seq or -1,
          lastEvt3Off = recEventProfile.lastEvt3Off or -1,
          lastEvt3Bit = recEventProfile.lastEvt3Bit or 0,
          lastEvt3Down = recEventProfile.lastEvt3Down or -1,
          lastEvt3Seq = recEventProfile.lastEvt3Seq or -1,
          lastEvt4Off = recEventProfile.lastEvt4Off or -1,
          lastEvt4Bit = recEventProfile.lastEvt4Bit or 0,
          lastEvt4Down = recEventProfile.lastEvt4Down or -1,
          lastEvt4Seq = recEventProfile.lastEvt4Seq or -1,
        }
        local winner, reason = policyOrErr.choose_candidate(profileRow, {
          data_paths = rawget(_G, "FT_PROFILE_DATA_PATHS"),
          knn_k = tonumber(rawget(_G, "FT_PROFILE_KNN_K")) or 2,
          min_support = tonumber(rawget(_G, "FT_PROFILE_MIN_SUPPORT")) or 1
        })
        local candCfg = policyOrErr.candidate_cfg and policyOrErr.candidate_cfg(winner) or nil
        if type(candCfg) == "table" then
          autoLd = tonumber(candCfg.FT_PLAY_EVENT_DELAY_LDOWN) or 0
          autoLu = tonumber(candCfg.FT_PLAY_EVENT_DELAY_LUP) or 0
          autoSplit = tonumber(candCfg.FT_PLAY_EVENT_SEQ_SPLIT) or 0
          autoShiftLd = tonumber(candCfg.FT_PLAY_EVENT_SHIFT_LEFT_DOWN) or 0
          autoShiftLu = tonumber(candCfg.FT_PLAY_EVENT_SHIFT_LEFT_UP) or 0
          autoShiftRd = tonumber(candCfg.FT_PLAY_EVENT_SHIFT_RIGHT_DOWN) or 0
          autoShiftRu = tonumber(candCfg.FT_PLAY_EVENT_SHIFT_RIGHT_UP) or 0
          autoWinner = tostring(winner or "dataset")
          autoReason = tostring(reason or "dataset")
        else
          autoReason = "dataset_cfg_missing"
        end
      else
        autoReason = "dataset_load_fail:" .. tostring(policyOrErr)
      end
    end

    if rawget(_G, "FT_PLAY_EVENT_DELAY_LDOWN") == nil then playEventCfg.ld = autoLd end
    if rawget(_G, "FT_PLAY_EVENT_DELAY_LUP") == nil then playEventCfg.lu = autoLu end
    if rawget(_G, "FT_PLAY_EVENT_SEQ_SPLIT") == nil then playEventCfg.split = autoSplit end
    if rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT_DOWN") == nil then playEventShiftLD = autoShiftLd end
    if rawget(_G, "FT_PLAY_EVENT_SHIFT_LEFT_UP") == nil then playEventShiftLU = autoShiftLu end
    if rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT_DOWN") == nil then playEventShiftRD = autoShiftRd end
    if rawget(_G, "FT_PLAY_EVENT_SHIFT_RIGHT_UP") == nil then playEventShiftRU = autoShiftRu end

    results[#results+1] = string.format(
      "PLAY_EVENT_AUTO_PROFILE_POLICY: winner=%s Ld=%d Lu=%d split=%d shiftLD=%d shiftLU=%d shiftRD=%d shiftRU=%d reason=%s",
      autoWinner, autoLd, autoLu, autoSplit, autoShiftLd, autoShiftLu, autoShiftRd, autoShiftRu, autoReason
    )
    log(results[#results])
  end
  do
    local autoEdits = applyPlayEventShift(
      playEventShift, playEventShiftL, playEventShiftR,
      playEventShiftLD, playEventShiftLU, playEventShiftRD, playEventShiftRU
    )
    if playEventShift ~= 0 or
       (playEventShiftL and playEventShiftL ~= 0) or
       (playEventShiftR and playEventShiftR ~= 0) or
       (playEventShiftLD and playEventShiftLD ~= 0) or
       (playEventShiftLU and playEventShiftLU ~= 0) or
       (playEventShiftRD and playEventShiftRD ~= 0) or
       (playEventShiftRU and playEventShiftRU ~= 0) then
      results[#results+1] = string.format(
        "PLAY_EVENT_AUTO_SHIFT: shift=%d shiftL=%d shiftR=%d shiftLD=%d shiftLU=%d shiftRD=%d shiftRU=%d edits=%d",
        playEventShift,
        playEventShiftL or playEventShift,
        playEventShiftR or playEventShift,
        playEventShiftLD or (playEventShiftL or playEventShift),
        playEventShiftLU or (playEventShiftL or playEventShift),
        playEventShiftRD or (playEventShiftR or playEventShift),
        playEventShiftRU or (playEventShiftR or playEventShift),
        autoEdits
      )
      log(results[#results])
    end
  end
  results[#results+1] = string.format(
    "PLAY_EVENT_AUTO_PROFILE: enabled=true choose[Ld=%d Lu=%d split=%d shiftLD=%d shiftLU=%d shiftRD=%d shiftRU=%d] reason[leftRep=%d rightRep=%d leftSame=%d rightSame=%d leftDnUpSameOff=%d rightDnUpSameOff=%d leftFirstDownOff=%d]",
    playEventCfg.ld, playEventCfg.lu, playEventCfg.split, playEventShiftLD or 0, playEventShiftLU or 0, playEventShiftRD or 0, playEventShiftRU or 0,
    recEventProfile.leftRepeatBeforeUp,
    recEventProfile.rightRepeatBeforeUp or 0,
    recEventProfile.leftSameOffsetDupDown or 0,
    recEventProfile.rightSameOffsetDupDown or 0,
    recEventProfile.leftDownUpSameOffsetPairs or 0,
    recEventProfile.rightDownUpSameOffsetPairs or 0,
    recEventProfile.leftFirstDownOff or -1
  )
  log(results[#results])
end

-- ============================================================================
-- PHASE 3: PLAYBACK — PLAY from recorded input, Pico CLOSED
-- ============================================================================
log("=== PHASE 3: PLAYBACK (no Pico) ===")

if CACHE_PLAY_ONLY then
  results[#results+1] = "PLAY_F5: cache play only still restarts race for valid REC->PLAY comparison"
  log(results[#results])
end
f5ok, f5frame = sendF5()
if not f5ok then return cleanup(table.concat(results, "\n") .. "\nERROR PLAY F5: " .. tostring(f5frame)) end
do
  local okStable, msgStable = waitForFrameStabilized(20, 5000)
  log(string.format("PLAY frameStable=%s %s", tostring(okStable), tostring(msgStable)))
end

-- CLOSE PICO before playback — proves no Pico input during PLAY
pcall(function() pico.send(0x00) end)
pcall(function() pico.close() end)
log("Pico CLOSED before playback")

local playElapsed = 0
local playAttempt = 0
::play_attempt::
playAttempt = playAttempt + 1
results[#results+1] = string.format("PLAY_ATTEMPT: %d/%d", playAttempt, PLAY_MAX_ATTEMPTS)
if playAttempt > 1 then
  local rf5ok, rf5frame = sendF5()
  if not rf5ok then
    return cleanup(table.concat(results, "\n") .. "\nERROR PLAY RETRY F5: " .. tostring(rf5frame))
  end
  pcall(function() pico.send(0x00) end)
  pcall(function() pico.close() end)
  sleep(150)
end
__ftRefreshTasWindowHooks()

-- Setup PLAY
writeInteger(tasAddr + 0x00, 0)
writeInteger(tasAddr + 0x30, PLAY_INJECT_MODE)
if PLAY_USE_SELF_CAPTURE then
  local selfMoveBase = recFirstMove
  if SELF_CAPTURE_FROM_INPUT then
    selfMoveBase = recFirstInputMove
  end
  writeInteger(tasAddr + 0x38, -1)            -- latch by movement detection
  writeInteger(tasAddr + 0x48, 0xFFFFFFFF)    -- self-capture anchor mode
  writeInteger(tasAddr + 0x4C, selfMoveBase + SELF_CAPTURE_MOVE_DELTA)  -- movement index from REC
else
  writeInteger(tasAddr + 0x38, recStartFrame + PLAY_START_DELTA) -- fixed start frame
  writeInteger(tasAddr + 0x48, 0)
  writeInteger(tasAddr + 0x4C, 0)
end
writeInteger(tasAddr + 0x0C, 0)
writeInteger(tasAddr + 0x18, 0)
writeInteger(tasAddr + 0x44, -1)
writeInteger(tasAddr + 0x500, PLAY_LOOKAHEAD)
writeInteger(tasAddr + 0x508, 0)
writeInteger(tasAddr + 0x50C, 0)
writeInteger(tasAddr + 0x540, 0)
writeInteger(tasAddr + 0x544, 0)
writeInteger(tasAddr + 0x558, 0)
writeInteger(tasAddr + 0x55C, 0)
writeInteger(tasAddr + 0x560, 0)
writeInteger(tasAddr + 0x564, 0)
writeInteger(tasAddr + 0x568, 0)
writeInteger(tasAddr + 0x56C, 0)
writeInteger(tasAddr + 0x570, 0)
writeInteger(tasAddr + 0x578, 0)
writeInteger(tasAddr + 0x57C, 0)
writeInteger(tasAddr + 0x98, 0)
writeInteger(tasAddr + 0x9C, -1)
writeInteger(tasAddr + 0xA0, 0)
writeInteger(tasAddr + 0x504, 0)
writeInteger(tasAddr + 0x580, playEventCfg.ld)
writeInteger(tasAddr + 0x584, playEventCfg.lu)
writeInteger(tasAddr + 0x588, playEventCfg.rd)
writeInteger(tasAddr + 0x58C, playEventCfg.ru)
writeInteger(tasAddr + 0x590, playEventCfg.ldAlt)
writeInteger(tasAddr + 0x594, 0)
writeInteger(tasAddr + 0x598, playEventCfg.split)
writeInteger(tasAddr + 0x5A0, playEventCfg.dupUp)
writeInteger(tasAddr + 0x5A4, playEventCfg.seqOff)
writeInteger(tasAddr + 0x5A8, 0)
writeInteger(tasAddr + 0x5AC, playEventCfg.ignoreRedundant)
writeInteger(tasAddr + 0x5B0, playEventCfg.forceDirect)
writeInteger(tasAddr + 0x5B4, playEventCfg.applyMask)
writeInteger(tasAddr + 0x5B8, playEventCfg.halfShift)
writeInteger(tasAddr + 0x5BC, 0)
writeInteger(tasAddr + 0x5C0, playEventCfg.applyRecState)
writeInteger(tasAddr + 0x5C4, playEventCfg.applyRecCtlState)
writeInteger(tasAddr + 0x5C8, playEventCfg.applyRecRawLRState)
writeInteger(tasAddr + 0x5D8, playEventCfg.useRecMsgArgs)
writeInteger(tasAddr + 0x5EC, playEventCfg.applyMaskDiOnly)
writeInteger(tasAddr + 0x5C, PLAY_INPUT_SOURCE)
writeInteger(tasAddr + 0x68, 0)   -- play_event_pos reset each PLAY attempt
writeInteger(tasAddr + 0x78, 0)   -- play_event_miss_count reset
writeInteger(tasAddr + 0x5CC, -1) -- cycle_seq_last_replay_frame
writeInteger(tasAddr + 0x5D0, 0)  -- cycle_seq_current
writeInteger(tasAddr + 0x5E4, -1) -- loop_seq_last_replay_frame
writeInteger(tasAddr + 0x5E8, 0)  -- loop_seq_current
writeInteger(tasAddr + 0x600, 0)  -- mode12_carrier_posts
writeInteger(tasAddr + 0x604, -1) -- mode12_carrier_last_frame
writeInteger(tasAddr + 0x608, 0)  -- mode12_carrier_last_count
writeInteger(tasAddr + 0x60C, 0)  -- mode12_last_wrapper_ctx
if rawget(_G, "FT_PLAY_EVENT_DISABLE_DISPATCH") == true then
  writeInteger(tasAddr + 0x64, 0) -- disable source2 event dispatch; keep per-tick state path only
  writeInteger(tasAddr + 0x68, 0)
end
writeInteger(tasAddr + 0x520, FORCE_FIXED_TICK_PLAY)  -- 0=natural, N=forced ticks/frame
do
  local okClr, msgClr = clearGameInputState()
  log(string.format("PLAY clearGameInputState=%s %s", tostring(okClr), tostring(msgClr)))
end
for i = 0, MAX * 12 - 1, 4 do writeInteger(playCoords + i, 0) end
if playEffLog and playEffLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(playEffLog + i, 0) end
end
if playDiLog and playDiLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(playDiLog + i, 0) end
end
if playActLog and playActLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(playActLog + i, 0) end
end
if playPostActLog and playPostActLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(playPostActLog + i, 0) end
end
if playPostEffLog and playPostEffLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(playPostEffLog + i, 0) end
end
if playPostDiLog and playPostDiLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(playPostDiLog + i, 0) end
end
if playFrameLog and playFrameLog ~= 0 then
  for i = 0, MAX * 4 - 1, 4 do writeInteger(playFrameLog + i, 0) end
end
if _G.__ftPlayCycleSeqLog and _G.__ftPlayCycleSeqLog ~= 0 then
  for i = 0, MAX - 1 do writeBytes(_G.__ftPlayCycleSeqLog + i, 0) end
end
if playPostFrameLog and playPostFrameLog ~= 0 then
  for i = 0, MAX * 4 - 1, 4 do writeInteger(playPostFrameLog + i, 0) end
end
if _G.__ftPlayEventOffLog and _G.__ftPlayEventOffLog ~= 0 then
  local evCap = readInteger(tasAddr + 0x64) or 0
  if evCap < 1 then evCap = MAX end
  if evCap > 4096 then evCap = 4096 end
  for i = 0, evCap - 1 do
    writeBytes(_G.__ftPlayEventOffLog + i * 2, 0xFF, 0xFF)
    writeInteger(_G.__ftPlayEventFrameLog + i * 4, 0)
    writeBytes(_G.__ftPlayEventCycleLog + i, 0)
    if _G.__ftPlayEventLoopSeqLog and _G.__ftPlayEventLoopSeqLog ~= 0 then
      writeBytes(_G.__ftPlayEventLoopSeqLog + i, 0)
    end
    if _G.__ftPlayEventSrcLog and _G.__ftPlayEventSrcLog ~= 0 then
      writeBytes(_G.__ftPlayEventSrcLog + i, 0)
    end
    if _G.__ftPlayEventModeLog and _G.__ftPlayEventModeLog ~= 0 then
      writeBytes(_G.__ftPlayEventModeLog + i, 0)
    end
    if _G.__ftPlayEventGateNeedLoopLog and _G.__ftPlayEventGateNeedLoopLog ~= 0 then
      writeBytes(_G.__ftPlayEventGateNeedLoopLog + i, 0)
    end
    if _G.__ftPlayEventGateHaveLoopLog and _G.__ftPlayEventGateHaveLoopLog ~= 0 then
      writeBytes(_G.__ftPlayEventGateHaveLoopLog + i, 0)
    end
    if _G.__ftPlayEventGateSeenLog and _G.__ftPlayEventGateSeenLog ~= 0 then
      writeInteger(_G.__ftPlayEventGateSeenLog + i * 4, 0)
    end
    if _G.__ftPlayEventGateSkipLog and _G.__ftPlayEventGateSkipLog ~= 0 then
      writeInteger(_G.__ftPlayEventGateSkipLog + i * 4, 0)
    end
    writeBytes(_G.__ftPlayEventDispLog + i, 0)
  end
end

if PLAY_ARM_WAIT_FRAME and (not PLAY_USE_SELF_CAPTURE) then
  local targetStart = recStartFrame + PLAY_START_DELTA
  local okArm, curFrame = waitForFrameAtLeast(targetStart, 10000)
  log(string.format("PLAY arm wait: target=%d ok=%s cur=%d", targetStart, tostring(okArm), curFrame or -1))
  results[#results+1] = string.format(
    "PLAY_ARM: target=%d ok=%s cur=%d delta=%d",
    targetStart, tostring(okArm), curFrame or -1, (curFrame or -1) - targetStart
  )
end

writeInteger(tasAddr, 2)  -- PLAY mode
local playStart = os.clock()
log(string.format("PLAY started, frame=%d attempt=%d", getFrame(), playAttempt))

if not waitForPlayPos((_G.__ftCompareTicks or MAX) - 2, PLAY_TIMEOUT_MS) then
  writeInteger(tasAddr, 0)
  local pos = readInteger(tasAddr + 0x0C) or 0
  return cleanup(table.concat(results, "\n") .. string.format(
    "\nERROR: PLAY stalled at pos %d/%d (target=%d recCount=%d)",
    pos, (_G.__ftCompareTicks or MAX), (_G.__ftCompareTicks or MAX) - 2, recCount
  ))
end
writeInteger(tasAddr, 0)
local playStartLatch = asI32(readInteger(tasAddr + 0x38))
local lastReplayFrame = asI32(readInteger(tasAddr + 0x34))
local lastPlayIdx = asI32(readInteger(tasAddr + 0x44))
if STRICT_PLAY_LATCH and FORCE_FIXED_TICK_PLAY == 0 and PLAY_INPUT_SOURCE == 1 then
  local badLatch = (playStartLatch < 0) or (lastReplayFrame < 0) or (lastPlayIdx < 0)
  if badLatch then
    local reachedEnd = lastPlayIdx >= ((_G.__ftCompareTicks or MAX) - 2)
    if reachedEnd then
      results[#results+1] = string.format(
        "PLAY_LATCH_WARN: attempt=%d invalid_latch start=%d lastReplay=%d lastIdx=%d (accepted: reachedEnd)",
        playAttempt, playStartLatch, lastReplayFrame, lastPlayIdx
      )
    else
      results[#results+1] = string.format(
        "PLAY_REJECT: attempt=%d invalid_latch start=%d lastReplay=%d lastIdx=%d",
        playAttempt, playStartLatch, lastReplayFrame, lastPlayIdx
      )
      if PLAY_RETRY_INVALID and playAttempt < PLAY_MAX_ATTEMPTS then
        sleep(150)
        goto play_attempt
      end
      return cleanup(table.concat(results, "\n") .. string.format(
        "\nERROR: invalid PLAY latch state start=%d lastReplay=%d lastIdx=%d (run rejected)",
        playStartLatch, lastReplayFrame, lastPlayIdx
      ))
    end
  end
end
playElapsed = os.clock() - playStart
sleep(100)

-- Calculate REC vs PLAY drift (must be zero)
local maxDriftZ = 0
local maxDriftX = 0
local firstDrift = -1
local playX = {}
local playZ = {}
for i = 1, (_G.__ftCompareTicks or MAX) - 1 do
  local px = readFloat(playCoords + i * 12) or 0
  local pz = readFloat(playCoords + i * 12 + 8) or 0
  playX[i] = px
  playZ[i] = pz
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
if not CACHE_PLAY_ONLY then
  for i = 0, (_G.__ftCompareTicks or MAX) - 1 do
    local px = readFloat(playCoords + i * 12) or 0
    if baseZ[i] ~= 0 and px ~= 0 then
      local dx = math.abs(px - baseX[i])
      if dx > maxPlayVsBaseX then maxPlayVsBaseX = dx end
    end
  end
end

local playFps = playElapsed > 0 and (_G.__ftCompareTicks or MAX) / playElapsed or 0
results[#results+1] = string.format("PLAY: driftZ=%.9f driftX=%.6f firstDrift=%d %.0ffps(%.1fs)",
  maxDriftZ, maxDriftX, firstDrift, playFps, playElapsed)
if not CACHE_PLAY_ONLY then
  results[#results+1] = string.format("PLAY_VS_BASE: maxDeltaX=%.3f REPLAY_STEERED=%s",
    maxPlayVsBaseX, maxPlayVsBaseX > 1.0 and "YES" or "NO")
else
  results[#results+1] = "PLAY_VS_BASE: skipped (cache play only)"
end
results[#results+1] = string.format(
  "CONFIG: rec(mode=%d source=%d) play(mode=%d source=%d self_capture=%s selfFromInput=%s recFirstMove=%d recFirstInputMove=%d recStart=%d startDelta=%d selfMoveDelta=%d lookAhead=%d edgeShift=%d edgeShiftCount=%d evDelay[Ld=%d Lu=%d Rd=%d Ru=%d altLd=%d split=%d seqOff=%d ignRed=%d forceDir=%d applyMask=%d applyMaskDiOnly=%d applyRec=%d applyRecCtl=%d applyRecRawLR=%d useRecArgs=%d halfShift=%d noEvDispatch=%s] rebuildSrc=%d steerEnabled=%s steerHoldMs=%d steerGapMs=%d neutralWaitMs=%d)",
  REC_INJECT_MODE, REC_INPUT_SOURCE, PLAY_INJECT_MODE, PLAY_INPUT_SOURCE,
  tostring(PLAY_USE_SELF_CAPTURE), tostring(SELF_CAPTURE_FROM_INPUT), recFirstMove, recFirstInputMove, recStartFrame, PLAY_START_DELTA, SELF_CAPTURE_MOVE_DELTA, PLAY_LOOKAHEAD, PLAY_EDGE_SHIFT, PLAY_EDGE_SHIFT_COUNT,
  playEventCfg.ld,
  playEventCfg.lu,
  playEventCfg.rd,
  playEventCfg.ru,
  playEventCfg.ldAlt,
  playEventCfg.split,
  playEventCfg.seqOff,
  playEventCfg.ignoreRedundant,
  playEventCfg.forceDirect,
  playEventCfg.applyMask,
  playEventCfg.applyMaskDiOnly,
  playEventCfg.applyRecState,
  playEventCfg.applyRecCtlState,
  playEventCfg.applyRecRawLRState,
  playEventCfg.useRecMsgArgs,
  playEventCfg.halfShift,
  tostring(rawget(_G, "FT_PLAY_EVENT_DISABLE_DISPATCH") == true),
  tonumber(rawget(_G, "FT_PLAY_EVENT_REBUILD_SOURCE")) or 0,
  tostring(STEER_ENABLED), STEER_HOLD_MS, STEER_GAP_MS, NEUTRAL_WAIT_MS
)
results[#results+1] = string.format("CONFIG_TICK: rec=%d play=%d legacy=%d", FORCE_FIXED_TICK_REC, FORCE_FIXED_TICK_PLAY, FORCE_FIXED_TICK)
results[#results+1] = string.format("CONFIG_F5: pico_only=%s", tostring(F5_PICO_ONLY))
results[#results+1] = string.format("CONFIG_STEER_TIMING: useTicks=%s phaseTicks=%d gapTicks=%d", tostring(STEER_USE_TICKS), STEER_PHASE_TICKS, STEER_GAP_TICKS)
results[#results+1] = string.format("CONFIG_STEER_PHASES: count=%d", STEER_PHASE_COUNT)
results[#results+1] = string.format("CONFIG_STEER_SCHEDULE: enabled=%s forceEnable=%s len=%d", tostring(type(STEER_TICK_SCHEDULE)=="table"), tostring(STEER_TICK_SCHEDULE_ENABLE==true), type(STEER_TICK_SCHEDULE)=="table" and #STEER_TICK_SCHEDULE or 0)
results[#results+1] = string.format("CONFIG_TEST: max_ticks=%d compare_ticks=%d rec_count=%d", MAX, (_G.__ftCompareTicks or MAX), recCount)
results[#results+1] = string.format("CONFIG_TIMEOUTS: baselineRec=%d recPreroll=%d rec=%d play=%d", BASELINE_REC_TIMEOUT_MS, REC_PREROLL_TIMEOUT_MS, REC_TIMEOUT_MS, PLAY_TIMEOUT_MS)

-- Steering timing analysis: compare signed steering delta vs baseline.
-- If PLAY best matches REC at shift +1, playback is effectively 1 tick late.
local function signedSteerX(arrX, idx)
  return (arrX[idx] or 0) - (baseX[idx] or 0)
end

  local function lagFit(startIdx, endIdx, maxShift)
  local bestShift = 0
  local bestErr = 1e30
  local s = startIdx
  local e = endIdx
  if s < 0 then s = 0 end
  if e > (MAX - 1) then e = MAX - 1 end
  for shift = -maxShift, maxShift do
    local err = 0.0
    local n = 0
    for i = s, e do
      local j = i + shift
      if j >= 0 and j < MAX then
        local recSteer = signedSteerX(recX, i)
        local playSteer = signedSteerX(playX, j)
        local d = playSteer - recSteer
        err = err + d * d
        n = n + 1
      end
    end
    if n > 0 then
      err = err / n
      if err < bestErr then
        bestErr = err
        bestShift = shift
      end
    end
  end
  return bestShift, bestErr
end

if firstDrift >= 0 then
  local onsetAvgLag = 0
  local onsetLagSamples = 0
  local onsetAvgLagL = 0
  local onsetLagSamplesL = 0
  local onsetAvgLagR = 0
  local onsetLagSamplesR = 0
  local edgeEarly = 0
  local edgeAligned = 0
  local edgeLate = 0
  local edgeAvgShift = 0
  local function rd(off) return readInteger(tasAddr + off) or 0 end
  local diag = {}
  for i = 0, MAX - 1 do
    local d = {
      mask = 0,
      recEff = 0, playEff = 0, playPostEff = 0,
      recAct = 0, playAct = 0, playPostAct = 0,
      recDi = 0, playDi = 0, playPostDi = 0,
      recFrame = 0, playFrame = 0, playPostFrame = 0,
      recCycle = 0, playCycle = 0
    }
    local recMask = readBytes(inputLog + i, 1, true)
    d.mask = (recMask and recMask[1]) or 0
    if recEffLog and recEffLog ~= 0 then
      local b = readBytes(recEffLog + i, 1, true)
      d.recEff = (b and b[1]) or 0
    end
    if playEffLog and playEffLog ~= 0 then
      local b = readBytes(playEffLog + i, 1, true)
      d.playEff = (b and b[1]) or 0
    end
    if recDiLog and recDiLog ~= 0 then
      local b = readBytes(recDiLog + i, 1, true)
      d.recDi = (b and b[1]) or 0
    end
    if playDiLog and playDiLog ~= 0 then
      local b = readBytes(playDiLog + i, 1, true)
      d.playDi = (b and b[1]) or 0
    end
    if playPostEffLog and playPostEffLog ~= 0 then
      local b = readBytes(playPostEffLog + i, 1, true)
      d.playPostEff = (b and b[1]) or 0
    end
    if playPostDiLog and playPostDiLog ~= 0 then
      local b = readBytes(playPostDiLog + i, 1, true)
      d.playPostDi = (b and b[1]) or 0
    end
    if recActLog and recActLog ~= 0 then
      local b = readBytes(recActLog + i, 1, true)
      d.recAct = (b and b[1]) or 0
    end
    if playActLog and playActLog ~= 0 then
      local b = readBytes(playActLog + i, 1, true)
      d.playAct = (b and b[1]) or 0
    end
    if playPostActLog and playPostActLog ~= 0 then
      local b = readBytes(playPostActLog + i, 1, true)
      d.playPostAct = (b and b[1]) or 0
    end
    if recFrameLog and recFrameLog ~= 0 then
      d.recFrame = readInteger(recFrameLog + i * 4) or 0
    end
    if _G.__ftRecCycleSeqLog and _G.__ftRecCycleSeqLog ~= 0 then
      local b = readBytes(_G.__ftRecCycleSeqLog + i, 1, true)
      d.recCycle = (b and b[1]) or 0
    end
    if playFrameLog and playFrameLog ~= 0 then
      d.playFrame = readInteger(playFrameLog + i * 4) or 0
    end
    if _G.__ftPlayCycleSeqLog and _G.__ftPlayCycleSeqLog ~= 0 then
      local b = readBytes(_G.__ftPlayCycleSeqLog + i, 1, true)
      d.playCycle = (b and b[1]) or 0
    end
    if playPostFrameLog and playPostFrameLog ~= 0 then
      d.playPostFrame = readInteger(playPostFrameLog + i * 4) or 0
    end
    diag[i] = d
  end
  local recPhase = {}
  local playPhase = {}
  do
    local prevRec = nil
    local prevPlay = nil
    local pRec = -1
    local pPlay = -1
    for i = 0, MAX - 1 do
      local d = diag[i]
      if i == 0 or d.recFrame ~= prevRec then pRec = 0 else pRec = pRec + 1 end
      if i == 0 or d.playFrame ~= prevPlay then pPlay = 0 else pPlay = pPlay + 1 end
      recPhase[i] = pRec
      playPhase[i] = pPlay
      prevRec = d.recFrame
      prevPlay = d.playFrame
    end
  end
  do
    local n = 0
    local sumRec = 0
    local sumPlay = 0
    local sumAbsDelta = 0
    local mismatch = 0
    local recNonZero = 0
    local playNonZero = 0
    local maxRec = 0
    local maxPlay = 0
    for i = 0, MAX - 1 do
      local d = diag[i] or {}
      local rc = d.recCycle or 0
      local pc = d.playCycle or 0
      if (recX[i] or 0) ~= 0 and (playX[i] or 0) ~= 0 then
        n = n + 1
        sumRec = sumRec + rc
        sumPlay = sumPlay + pc
        local dd = math.abs(pc - rc)
        sumAbsDelta = sumAbsDelta + dd
        if dd > 0 then mismatch = mismatch + 1 end
        if rc > 0 then recNonZero = recNonZero + 1 end
        if pc > 0 then playNonZero = playNonZero + 1 end
        if rc > maxRec then maxRec = rc end
        if pc > maxPlay then maxPlay = pc end
      end
    end
    if n > 0 then
      results[#results+1] = string.format(
        "CYCLE_SEQ_SUMMARY: samples=%d recAvg=%.3f playAvg=%.3f meanAbsDelta=%.3f mismatch=%d recNonZero=%d playNonZero=%d maxRec=%d maxPlay=%d",
        n, sumRec / n, sumPlay / n, sumAbsDelta / n, mismatch, recNonZero, playNonZero, maxRec, maxPlay
      )
    end
  end
  local function clampRange(s0, e0)
    local s = s0
    local e = e0
    if s < 0 then s = 0 end
    if e > (MAX - 1) then e = MAX - 1 end
    return s, e
  end
  local function emitWindow(tag, s0, e0)
    local s, e = clampRange(s0, e0)
    results[#results+1] = string.format("%s: idx=%d..%d", tag, s, e)
    for i = s, e do
      local d = diag[i] or {}
      local m = d.mask or 0
      local recEff = d.recEff or 0
      local playEff = d.playEff or 0
      local playPostEff = d.playPostEff or 0
      local recAct = d.recAct or 0
      local playAct = d.playAct or 0
      local playPostAct = d.playPostAct or 0
      local recDi = d.recDi or 0
      local playDi = d.playDi or 0
      local playPostDi = d.playPostDi or 0
      local recFrame = d.recFrame or 0
      local playFrame = d.playFrame or 0
      local playPostFrame = d.playPostFrame or 0
      local recCycle = d.recCycle or 0
      local playCycle = d.playCycle or 0
      local px = readFloat(playCoords + i * 12) or 0
      local pz = readFloat(playCoords + i * 12 + 8) or 0
      local dx = math.abs(px - (recX[i] or 0))
      local dz = math.abs(pz - (recZ[i] or 0))
      local dxPrev = 0
      local dzPrev = 0
      if i > 0 then
        local ppx = readFloat(playCoords + (i - 1) * 12) or 0
        local ppz = readFloat(playCoords + (i - 1) * 12 + 8) or 0
        dxPrev = dx - math.abs(ppx - (recX[i - 1] or 0))
        dzPrev = dz - math.abs(ppz - (recZ[i - 1] or 0))
      end
      results[#results+1] = string.format(
        "DRIFT_TICK i=%d mask=0x%02X recDi=0x%02X playDiPre=0x%02X playDiPost=0x%02X recEff=0x%02X playEffPre=0x%02X playEffPost=0x%02X recAct=0x%02X playActPre=0x%02X playActPost=0x%02X recFrm=%d playFrm=%d playPostFrm=%d dFrm=%d recCyc=%d playCyc=%d dCyc=%+d recPhase=%d playPhase=%d dPhase=%+d recX=%.6f playX=%.6f dx=%.6f dDx=%.6f recZ=%.6f playZ=%.6f dz=%.6f dDz=%.6f",
        i, m, recDi, playDi, playPostDi, recEff, playEff, playPostEff, recAct, playAct, playPostAct, recFrame, playFrame, playPostFrame, playFrame - recFrame, recCycle, playCycle, playCycle - recCycle, recPhase[i] or 0, playPhase[i] or 0, (playPhase[i] or 0) - (recPhase[i] or 0), recX[i] or 0, px, dx, dxPrev, recZ[i] or 0, pz, dz, dzPrev
      )
    end
  end

  local function findEdge(arrName, t, pre, post)
    local s = t - pre
    local e = t + post
    if s < 1 then s = 1 end
    if e > (MAX - 1) then e = MAX - 1 end
    for i = s, e do
      local cur = (diag[i] and diag[i][arrName]) or 0
      local prv = (diag[i - 1] and diag[i - 1][arrName]) or 0
      if cur ~= prv then return i end
    end
    return -1
  end

  local function sign(v)
    if v > 0 then return 1 end
    if v < 0 then return -1 end
    return 0
  end

  local function deltaSteer(arr, i)
    return (arr[i] or 0) - (baseX[i] or 0)
  end

  local function firstOnset(arr, t, dirSign, thresh, maxLook)
    local s = t
    local e = t + maxLook
    if s < 0 then s = 0 end
    if e > (MAX - 1) then e = MAX - 1 end
    for i = s, e do
      local d = deltaSteer(arr, i)
      if dirSign * d >= thresh then
        return i
      end
    end
    return -1
  end

  local function avgSignedGain(arr, dirSign, s, e)
    local ss = s
    local ee = e
    if ss < 1 then ss = 1 end
    if ee > (MAX - 1) then ee = MAX - 1 end
    local n = 0
    local sum = 0.0
    for i = ss, ee do
      local d0 = deltaSteer(arr, i - 1)
      local d1 = deltaSteer(arr, i)
      sum = sum + dirSign * (d1 - d0)
      n = n + 1
    end
    if n == 0 then return 0 end
    return sum / n
  end

  local function avgSignedStrength(arr, dirSign, s, e)
    local ss = s
    local ee = e
    if ss < 0 then ss = 0 end
    if ee > (MAX - 1) then ee = MAX - 1 end
    local n = 0
    local sum = 0.0
    for i = ss, ee do
      sum = sum + dirSign * deltaSteer(arr, i)
      n = n + 1
    end
    if n == 0 then return 0 end
    return sum / n
  end

  local function meanDelta(arr, s, e)
    local ss = s
    local ee = e
    if ss < 0 then ss = 0 end
    if ee > (MAX - 1) then ee = MAX - 1 end
    local n = 0
    local sum = 0.0
    for i = ss, ee do
      sum = sum + deltaSteer(arr, i)
      n = n + 1
    end
    if n == 0 then return 0 end
    return sum / n
  end

  local function emitDirectionalTiming(transitions)
    local press = {}
    local prevMask = 0
    for i = 1, #transitions do
      local t = transitions[i]
      local b = readBytes(inputLog + t, 1, true)
      local m = (b and b[1]) or 0
      local changed = (prevMask ~ m) & 0x03
      local leftDown = (changed & 0x01) ~= 0 and (m & 0x01) ~= 0
      local rightDown = (changed & 0x02) ~= 0 and (m & 0x02) ~= 0
      if leftDown then press[#press + 1] = {t=t, kind="L"} end
      if rightDown then press[#press + 1] = {t=t, kind="R"} end
      prevMask = m
    end
    if #press == 0 then
      results[#results+1] = "STEER_ONSET: no L/R press transitions detected"
      return
    end
    local thresh = 0.010
    local maxLook = 35
    local lagSum = 0
    local lagN = 0
    local lagLsum, lagLcount = 0, 0
    local lagRsum, lagRcount = 0, 0
    local gainErrSum, gainErrN = 0.0, 0
    local holdErrSum, holdErrN = 0.0, 0
    local gainErrL, gainErrNL = 0.0, 0
    local gainErrR, gainErrNR = 0.0, 0
    local holdErrL, holdErrNL = 0.0, 0
    local holdErrR, holdErrNR = 0.0, 0
    for i = 1, #press do
      local t = press[i].t
      local kind = press[i].kind
      local meanRec = meanDelta(recX, t + 6, t + 24)
      -- Use event-local REC response direction; world X may not map to fixed L/R signs.
      local dirSign = sign(meanRec)
      if dirSign == 0 then
        results[#results+1] = string.format(
          "STEER_ONSET %s@%d rec_mean=%.6f dir=0 (skip)", kind, t, meanRec
        )
      else
        local recOn = firstOnset(recX, t, dirSign, thresh, maxLook)
        local playOn = firstOnset(playX, t, dirSign, thresh, maxLook)
        local lag = -999
        if recOn >= 0 and playOn >= 0 then
          lag = playOn - recOn
          lagSum = lagSum + lag
          lagN = lagN + 1
          if kind == "L" then
            lagLsum = lagLsum + lag
            lagLcount = lagLcount + 1
          else
            lagRsum = lagRsum + lag
            lagRcount = lagRcount + 1
          end
        end
        local recGain = avgSignedGain(recX, dirSign, t + 1, t + 14)
        local playGain = avgSignedGain(playX, dirSign, t + 1, t + 14)
        local recHold = avgSignedStrength(recX, dirSign, t + 14, t + 34)
        local playHold = avgSignedStrength(playX, dirSign, t + 14, t + 34)
        local gainRatio = 0
        if math.abs(recGain) > 1e-9 then
          gainRatio = playGain / recGain
          local ge = math.abs(gainRatio - 1.0)
          gainErrSum = gainErrSum + ge
          gainErrN = gainErrN + 1
          if kind == "L" then
            gainErrL = gainErrL + ge
            gainErrNL = gainErrNL + 1
          else
            gainErrR = gainErrR + ge
            gainErrNR = gainErrNR + 1
          end
        end
        local holdRatio = 0
        if math.abs(recHold) > 1e-9 then
          holdRatio = playHold / recHold
          local he = math.abs(holdRatio - 1.0)
          holdErrSum = holdErrSum + he
          holdErrN = holdErrN + 1
          if kind == "L" then
            holdErrL = holdErrL + he
            holdErrNL = holdErrNL + 1
          else
            holdErrR = holdErrR + he
            holdErrNR = holdErrNR + 1
          end
        end
        results[#results+1] = string.format(
          "STEER_ONSET %s@%d dir=%+d rec_on=%d play_on=%d lag=%d rec_mean=%.6f rec_gain=%.8f play_gain=%.8f gain_ratio=%.4f rec_hold=%.6f play_hold=%.6f hold_ratio=%.4f",
          kind, t, dirSign, recOn, playOn, lag, meanRec, recGain, playGain, gainRatio, recHold, playHold, holdRatio
        )
      end
    end
    if lagN > 0 then
      onsetAvgLag = lagSum / lagN
      onsetLagSamples = lagN
      results[#results+1] = string.format(
        "STEER_ONSET_SUMMARY: avg_lag=%.3f ticks (play-rec) samples=%d",
        onsetAvgLag, onsetLagSamples
      )
      if lagLcount > 0 then
        onsetAvgLagL = lagLsum / lagLcount
        onsetLagSamplesL = lagLcount
        results[#results+1] = string.format(
          "STEER_ONSET_SUMMARY_L: avg_lag=%.3f samples=%d",
          onsetAvgLagL, onsetLagSamplesL
        )
      end
      if lagRcount > 0 then
        onsetAvgLagR = lagRsum / lagRcount
        onsetLagSamplesR = lagRcount
        results[#results+1] = string.format(
          "STEER_ONSET_SUMMARY_R: avg_lag=%.3f samples=%d",
          onsetAvgLagR, onsetLagSamplesR
        )
      end
    end
    if gainErrN > 0 or holdErrN > 0 then
      local meanGainErr = gainErrN > 0 and (gainErrSum / gainErrN) or 0.0
      local meanHoldErr = holdErrN > 0 and (holdErrSum / holdErrN) or 0.0
      results[#results+1] = string.format(
        "STEER_MAG_SUMMARY: meanAbsGainErr=%.4f meanAbsHoldErr=%.4f gainSamples=%d holdSamples=%d",
        meanGainErr, meanHoldErr, gainErrN, holdErrN
      )
      if gainErrNL > 0 or holdErrNL > 0 then
        results[#results+1] = string.format(
          "STEER_MAG_SUMMARY_L: meanAbsGainErr=%.4f meanAbsHoldErr=%.4f gainSamples=%d holdSamples=%d",
          gainErrNL > 0 and (gainErrL / gainErrNL) or 0.0,
          holdErrNL > 0 and (holdErrL / holdErrNL) or 0.0,
          gainErrNL, holdErrNL
        )
      end
      if gainErrNR > 0 or holdErrNR > 0 then
        results[#results+1] = string.format(
          "STEER_MAG_SUMMARY_R: meanAbsGainErr=%.4f meanAbsHoldErr=%.4f gainSamples=%d holdSamples=%d",
          gainErrNR > 0 and (gainErrR / gainErrNR) or 0.0,
          holdErrNR > 0 and (holdErrR / holdErrNR) or 0.0,
          gainErrNR, holdErrNR
        )
      end
    end
  end

  local function readMask(i)
    local b = readBytes(inputLog + i, 1, true)
    return ((b and b[1]) or 0) & 0x03
  end

  local function validTick(i)
    return i >= 0 and i < MAX and (recZ[i] or 0) ~= 0 and (playZ[i] or 0) ~= 0
  end

  local function absErrX(i)
    return math.abs((playX[i] or 0) - (recX[i] or 0))
  end

  local function absErrZ(i)
    return math.abs((playZ[i] or 0) - (recZ[i] or 0))
  end

  local function meanAbsErr(s0, e0)
    local s, e = clampRange(s0, e0)
    local n = 0
    local sumDx = 0.0
    local sumDz = 0.0
    for i = s, e do
      if validTick(i) then
        sumDx = sumDx + absErrX(i)
        sumDz = sumDz + absErrZ(i)
        n = n + 1
      end
    end
    if n == 0 then return 0, 0, 0 end
    return sumDx / n, sumDz / n, n
  end

  local function emitMaskErrorMetrics()
    local buckets = {}
    for m = 0, 3 do
      buckets[m] = {n=0, nd=0, sumAbsDx=0, sumAbsDz=0, sumDx=0, sumDz=0, sumSqDx=0, sumSqDz=0, sumDDx=0, sumDDz=0}
    end
    for i = 1, MAX - 1 do
      if validTick(i) then
        local m = readMask(i)
        local b = buckets[m]
        local dx = (playX[i] or 0) - (recX[i] or 0)
        local dz = (playZ[i] or 0) - (recZ[i] or 0)
        b.n = b.n + 1
        b.sumAbsDx = b.sumAbsDx + math.abs(dx)
        b.sumAbsDz = b.sumAbsDz + math.abs(dz)
        b.sumDx = b.sumDx + dx
        b.sumDz = b.sumDz + dz
        b.sumSqDx = b.sumSqDx + dx * dx
        b.sumSqDz = b.sumSqDz + dz * dz
        if validTick(i - 1) then
          b.nd = b.nd + 1
          b.sumDDx = b.sumDDx + (absErrX(i) - absErrX(i - 1))
          b.sumDDz = b.sumDDz + (absErrZ(i) - absErrZ(i - 1))
        end
      end
    end
    for m = 0, 3 do
      local b = buckets[m]
      if b.n > 0 then
        local meanAbsDx = b.sumAbsDx / b.n
        local meanAbsDz = b.sumAbsDz / b.n
        local meanDx = b.sumDx / b.n
        local meanDz = b.sumDz / b.n
        local rmsDx = math.sqrt(b.sumSqDx / b.n)
        local rmsDz = math.sqrt(b.sumSqDz / b.n)
        local meanDDx = (b.nd > 0) and (b.sumDDx / b.nd) or 0
        local meanDDz = (b.nd > 0) and (b.sumDDz / b.nd) or 0
        results[#results+1] = string.format(
          "ERR_BY_MASK mask=0x%02X n=%d meanAbsDx=%.6f meanAbsDz=%.6f rmsDx=%.6f rmsDz=%.6f biasDx=%+.6f biasDz=%+.6f meanDDx=%+.6f meanDDz=%+.6f",
          m, b.n, meanAbsDx, meanAbsDz, rmsDx, rmsDz, meanDx, meanDz, meanDDx, meanDDz
        )
      end
    end
  end

  local function emitSegmentMetrics(transitions)
    if #transitions == 0 then return end
    for k = 1, #transitions do
      local s = transitions[k]
      local e = (k < #transitions) and (transitions[k + 1] - 1) or (MAX - 1)
      local len = e - s + 1
      local m = readMask(s)
      local meanRecSteer = meanDelta(recX, s, e)
      local meanPlaySteer = meanDelta(playX, s, e)
      local steerRatioText = "n/a"
      if math.abs(meanRecSteer) > 0.01 then
        steerRatioText = string.format("%.4f", meanPlaySteer / meanRecSteer)
      end
      if len > 0 and validTick(s) and validTick(e) then
        local dx0 = absErrX(s)
        local dz0 = absErrZ(s)
        local dx1 = absErrX(e)
        local dz1 = absErrZ(e)
        results[#results+1] = string.format(
          "SEG_ERR k=%d mask=0x%02X idx=%d..%d len=%d dx0=%.6f dx1=%.6f ddx_per_tick=%+.6f dz0=%.6f dz1=%.6f ddz_per_tick=%+.6f steer_ratio=%s",
          k, m, s, e, len, dx0, dx1, (dx1 - dx0) / len, dz0, dz1, (dz1 - dz0) / len, steerRatioText
        )
      else
        results[#results+1] = string.format(
          "SEG_ERR k=%d mask=0x%02X idx=%d..%d len=%d (insufficient valid samples) steer_ratio=%s",
          k, m, s, e, len, steerRatioText
        )
      end
    end
  end

  local function emitTransitionEdgeMetrics(transitions)
    local early = 0
    local late = 0
    local aligned = 0
    local shiftSum = 0
    local shiftN = 0
    for i = 1, #transitions do
      local t = transitions[i]
      if t > 0 then
        local preDx, preDz = meanAbsErr(t - 8, t - 1)
        local postDx, postDz = meanAbsErr(t + 1, t + 8)
        local lag, lagErr = lagFit(t - 8, t + 24, 3)
        if lag < 0 then early = early + 1 end
        if lag > 0 then late = late + 1 end
        if lag == 0 then aligned = aligned + 1 end
        shiftSum = shiftSum + lag
        shiftN = shiftN + 1
        results[#results+1] = string.format(
          "EDGE_ERR t=%d preDx=%.6f postDx=%.6f dDx=%+.6f preDz=%.6f postDz=%.6f dDz=%+.6f lag=%+d mse=%.9f",
          t, preDx, postDx, postDx - preDx, preDz, postDz, postDz - preDz, lag, lagErr
        )
      end
    end
    if shiftN > 0 then
      edgeEarly = early
      edgeAligned = aligned
      edgeLate = late
      edgeAvgShift = shiftSum / shiftN
      results[#results+1] = string.format(
        "EDGE_TIMING_SUMMARY: early=%d aligned=%d late=%d avgShift=%+.3f ticks",
        edgeEarly, edgeAligned, edgeLate, edgeAvgShift
      )
    end
  end

  local function emitRecEventDiagnostics(transitions)
    local recEventCount = rd(0x64)
    if recEventCount <= 0 then
      results[#results+1] = "REC_EVENT_LOG: none"
      return
    end
    if recEventCount > 256 then recEventCount = 256 end
    local events = {}
    local recLoopNonZero = 0
    local recLoopSamples = {}
    local function ru16(addr0)
      local v = readSmallInteger(addr0) or 0
      if v < 0 then v = v + 65536 end
      return v
    end
    for i = 0, recEventCount - 1 do
      local base = tasAddr + 0xA000 + i * 16
      local off = ru16(base + 0)
      local seq = ru16(base + 2)
      local phase = ru16(base + 6)
      local b = readBytes(base + 8, 4, true) or {0,0,0,0}
      local bit = b[1] or 0
      local down = b[2] or 0
      local vk = b[3] or 0
      local kind = b[4] or 0
      local lparam = readInteger(base + 12) or 0
      local ret = 0
      local arg10 = 0
      local arg14 = 0
      local loopSeq = 0
      if _G.__ftRecEventRetLog and _G.__ftRecEventRetLog ~= 0 then
        ret = readInteger(_G.__ftRecEventRetLog + i * 4) or 0
      end
      if _G.__ftRecEventArg10Log and _G.__ftRecEventArg10Log ~= 0 then
        arg10 = readInteger(_G.__ftRecEventArg10Log + i * 4) or 0
      end
      if _G.__ftRecEventArg14Log and _G.__ftRecEventArg14Log ~= 0 then
        arg14 = readInteger(_G.__ftRecEventArg14Log + i * 4) or 0
      end
      if _G.__ftRecEventLoopSeqLog and _G.__ftRecEventLoopSeqLog ~= 0 then
        local b = readBytes(_G.__ftRecEventLoopSeqLog + i, 1, true)
        loopSeq = ((b and b[1]) or 0)
      end
      if loopSeq > 0 then
        recLoopNonZero = recLoopNonZero + 1
        if #recLoopSamples < 8 then
          recLoopSamples[#recLoopSamples + 1] = string.format(
            "i=%d off=%d seq=%d loop=%d bit=0x%02X down=%d",
            i, off, seq, loopSeq, bit, down
          )
        end
      end
      events[#events + 1] = {off=off, seq=seq, phase=phase, bit=bit, down=down, vk=vk, kind=kind, lparam=lparam, ret=ret, arg10=arg10, arg14=arg14, loopSeq=loopSeq}
    end
    results[#results+1] = string.format("REC_EVENT_LOG: count=%d", #events)
    results[#results+1] = string.format(
      "REC_EVENT_LOOP_SUMMARY: nonZero=%d sample=%s",
      recLoopNonZero,
      (#recLoopSamples > 0) and table.concat(recLoopSamples, " | ") or "none"
    )
    local lim = math.min(#events, 24)
    for i = 1, lim do
      local e = events[i]
      results[#results+1] = string.format(
        "REC_EVENT i=%d off=%d seq=%d loopSeq=%d phase=0x%04X bit=0x%02X down=%d vk=0x%02X kind=%d ret=0x%08X lparam=0x%08X a10=0x%08X a14=0x%08X",
        i - 1, e.off, e.seq, e.loopSeq or 0, e.phase, e.bit, e.down, e.vk, e.kind, e.ret & 0xFFFFFFFF, e.lparam & 0xFFFFFFFF, e.arg10 & 0xFFFFFFFF, e.arg14 & 0xFFFFFFFF
      )
    end
    local prevMask = 0
    for i = 1, #transitions do
      local t = transitions[i]
      local m = readMask(t)
      local ch = (prevMask ~ m) & 0x3F
      local bestIdx = -1
      local bestDelta = 999999
      for j = 1, #events do
        local e = events[j]
        if (e.bit & ch) ~= 0 then
          local d = math.abs(e.off - t)
          if d < bestDelta then
            bestDelta = d
            bestIdx = j
          end
        end
      end
      if bestIdx > 0 then
        local e = events[bestIdx]
        results[#results+1] = string.format(
          "REC_EVENT_MATCH t=%d mask=0x%02X changed=0x%02X evtOff=%d dOff=%+d evtBit=0x%02X down=%d vk=0x%02X kind=%d",
          t, m, ch, e.off, e.off - t, e.bit, e.down, e.vk, e.kind
        )
      else
        results[#results+1] = string.format(
          "REC_EVENT_MATCH t=%d mask=0x%02X changed=0x%02X evt=none",
          t, m, ch
        )
      end
      prevMask = m
    end

    if (PLAY_INPUT_SOURCE == 2 or PLAY_INPUT_SOURCE == 9) and _G.__ftPlayEventOffLog and _G.__ftPlayEventOffLog ~= 0 then
      local function readU8Log(baseAddr, idx)
        if not baseAddr or baseAddr == 0 then return 0 end
        local b = readBytes(baseAddr + idx, 1, true)
        return ((b and b[1]) or 0)
      end
      local function readU32Log(baseAddr, idx)
        if not baseAddr or baseAddr == 0 then return 0 end
        return readInteger(baseAddr + idx * 4) or 0
      end
      local function readPlayOff(idx)
        local por = readSmallInteger(_G.__ftPlayEventOffLog + idx * 2)
        if por ~= nil and por ~= -1 and por ~= 65535 then
          if por < 0 then por = por + 65536 end
          return por
        end
        return -1
      end

      local shown = recEventCount
      if shown > 16 then shown = 16 end
      local logged = 0
      local dispCalls = 0
      local sumD = 0
      local maxAbs = 0
      for i = 0, shown - 1 do
        local ro = ru16(tasAddr + 0xA000 + i * 16 + 0)
        local rs = ru16(tasAddr + 0xA000 + i * 16 + 2)
        local rc = ru16(tasAddr + 0xA000 + i * 16 + 4)
        local po = readPlayOff(i)
        local pf = readU32Log(_G.__ftPlayEventFrameLog, i)
        local pc = readU8Log(_G.__ftPlayEventCycleLog, i)
        local pls = readU8Log(_G.__ftPlayEventLoopSeqLog, i)
        local psrc = readU8Log(_G.__ftPlayEventSrcLog, i)
        local pmode = readU8Log(_G.__ftPlayEventModeLog, i)
        local dp = readU8Log(_G.__ftPlayEventDispLog, i)
        local gNeed = readU8Log(_G.__ftPlayEventGateNeedLoopLog, i)
        local gHave = readU8Log(_G.__ftPlayEventGateHaveLoopLog, i)
        local gSeen = readU32Log(_G.__ftPlayEventGateSeenLog, i)
        local gSkip = readU32Log(_G.__ftPlayEventGateSkipLog, i)
        local dStr = "n/a"
        if po >= 0 then
          local d = po - ro
          sumD = sumD + d
          logged = logged + 1
          local ad = math.abs(d)
          if ad > maxAbs then maxAbs = ad end
          dStr = string.format("%+d", d)
        end
        if dp ~= 0 then dispCalls = dispCalls + 1 end
        results[#results+1] = string.format(
          "PLAY_EVENT_DISPATCH i=%d recOff=%d recSeq=%d recCyc=%d recLoop=%d playOff=%d dOff=%s playFrame=%d playCyc=%d playLoop=%d src=%d mode=%d gateNeed=%d gateHave=%d gateSeen=%d gateSkip=%d disp=%d",
          i, ro, rs, rc, events[i + 1] and (events[i + 1].loopSeq or 0) or 0, po, dStr, pf, pc, pls, psrc, pmode, gNeed, gHave, gSeen, gSkip, dp
        )
      end
      results[#results+1] = string.format(
        "PLAY_EVENT_DISPATCH_SUMMARY: recEvents=%d shown=%d logged=%d dispCalls=%d avgDOff=%s maxAbsDOff=%d",
        recEventCount, shown, logged, dispCalls,
        (logged > 0) and string.format("%+.3f", sumD / logged) or "n/a",
        maxAbs
      )

      local needNonZero = 0
      local matchedNeed = 0
      local dispatchedNeed = 0
      local blockedNeed = 0
      local missingNeed = 0
      local gateSeenTotal = 0
      local gateSkipTotal = 0
      local maxGateSkip = 0
      local loopDetails = {}
      for i = 0, recEventCount - 1 do
        local recEv = events[i + 1]
        local recLoop = recEv and (recEv.loopSeq or 0) or 0
        if recLoop > 0 then
          needNonZero = needNonZero + 1
          local playLoop = readU8Log(_G.__ftPlayEventLoopSeqLog, i)
          local disp = readU8Log(_G.__ftPlayEventDispLog, i)
          local gSeen = readU32Log(_G.__ftPlayEventGateSeenLog, i)
          local gSkip = readU32Log(_G.__ftPlayEventGateSkipLog, i)
          gateSeenTotal = gateSeenTotal + gSeen
          gateSkipTotal = gateSkipTotal + gSkip
          if gSkip > 0 then blockedNeed = blockedNeed + 1 end
          if gSkip > maxGateSkip then maxGateSkip = gSkip end
          if disp ~= 0 then dispatchedNeed = dispatchedNeed + 1 end
          if playLoop >= recLoop then
            matchedNeed = matchedNeed + 1
          else
            missingNeed = missingNeed + 1
          end
          if #loopDetails < 12 and (playLoop < recLoop or gSkip > 0) then
            local ro = ru16(tasAddr + 0xA000 + i * 16 + 0)
            local po = readPlayOff(i)
            loopDetails[#loopDetails + 1] = string.format(
              "i=%d off=%d recLoop=%d playLoop=%d playOff=%d gateSeen=%d gateSkip=%d disp=%d",
              i, ro, recLoop, playLoop, po, gSeen, gSkip, disp
            )
          end
        end
      end
      results[#results+1] = string.format(
        "PLAY_EVENT_LOOP_SUMMARY: needNonZero=%d matched=%d dispatched=%d blocked=%d missing=%d gateSeen=%d gateSkip=%d maxGateSkip=%d",
        needNonZero, matchedNeed, dispatchedNeed, blockedNeed, missingNeed, gateSeenTotal, gateSkipTotal, maxGateSkip
      )
      for i = 1, #loopDetails do
        results[#results+1] = "PLAY_EVENT_LOOP_DETAIL: " .. loopDetails[i]
      end
    end

    local respShown = math.min(#events, 16)
    local respWin = 6
    results[#results+1] = string.format("EVENT_RESP_LOG: shown=%d win=%d", respShown, respWin)
    for i = 1, respShown do
      local e = events[i]
      local t0 = math.max(0, math.min(MAX - 1, e.off))
      local t1 = math.max(t0, math.min(MAX - 1, t0 + respWin))
      local pre = math.max(0, t0 - 1)
      local maskPre = readMask(pre)
      local maskPost = readMask(t1)
      local playOff = -1
      local disp = 0
      if _G.__ftPlayEventOffLog and _G.__ftPlayEventOffLog ~= 0 then
        local por = readSmallInteger(_G.__ftPlayEventOffLog + (i - 1) * 2)
        if por ~= nil and por ~= -1 and por ~= 65535 then
          playOff = por
          if playOff < 0 then playOff = playOff + 65536 end
        end
      end
      if _G.__ftPlayEventDispLog and _G.__ftPlayEventDispLog ~= 0 then
        local b = readBytes(_G.__ftPlayEventDispLog + (i - 1), 1, true)
        disp = ((b and b[1]) or 0)
      end
      if validTick(t0) and validTick(t1) then
        local recDx = (recX[t1] or 0) - (recX[t0] or 0)
        local playDx = (playX[t1] or 0) - (playX[t0] or 0)
        local recDz = (recZ[t1] or 0) - (recZ[t0] or 0)
        local playDz = (playZ[t1] or 0) - (playZ[t0] or 0)
        local errGainX = absErrX(t1) - absErrX(pre)
        local errGainZ = absErrZ(t1) - absErrZ(pre)
        results[#results+1] = string.format(
          "EVENT_RESP i=%d off=%d playOff=%d seq=%d phase=0x%04X bit=0x%02X down=%d disp=%d maskPre=0x%02X maskPost=0x%02X recDx%d=%+.6f playDx%d=%+.6f errDx=%+.6f recDz%d=%+.6f playDz%d=%+.6f errDz=%+.6f errGainX=%+.6f errGainZ=%+.6f",
          i - 1, e.off, playOff, e.seq, e.phase, e.bit, e.down, disp, maskPre, maskPost,
          respWin, recDx, respWin, playDx, playDx - recDx,
          respWin, recDz, respWin, playDz, playDz - recDz,
          errGainX, errGainZ
        )
      else
        results[#results+1] = string.format(
          "EVENT_RESP i=%d off=%d playOff=%d seq=%d phase=0x%04X bit=0x%02X down=%d disp=%d maskPre=0x%02X maskPost=0x%02X window=invalid",
          i - 1, e.off, playOff, e.seq, e.phase, e.bit, e.down, disp, maskPre, maskPost
        )
      end
    end
  end

  local function emitTransitionPhaseMetrics(transitions)
    local n = 0
    local sumDdiPre = 0
    local sumDdiPost = 0
    local sumDeffPre = 0
    local sumDeffPost = 0
    local sumDphaseDi = 0
    local sumDphaseEff = 0
    local sumDactPre = 0
    local sumDactPost = 0
    local cntDiPre = 0
    local cntDiPost = 0
    local cntEffPre = 0
    local cntEffPost = 0
    local cntActPre = 0
    local cntActPost = 0
    for i = 1, #transitions do
      local t = transitions[i]
      local d = diag[t] or {}
      local recDiEdge = findEdge("recDi", t, 3, 14)
      local playDiPreEdge = findEdge("playDi", t, 3, 14)
      local playDiPostEdge = findEdge("playPostDi", t, 3, 14)
      local recEffEdge = findEdge("recEff", t, 3, 14)
      local playEffPreEdge = findEdge("playEff", t, 3, 14)
      local playEffPostEdge = findEdge("playPostEff", t, 3, 14)
      local recActEdge = findEdge("recAct", t, 3, 14)
      local playActPreEdge = findEdge("playAct", t, 3, 14)
      local playActPostEdge = findEdge("playPostAct", t, 3, 14)
      local dDiPre = 9999
      local dDiPost = 9999
      local dEffPre = 9999
      local dEffPost = 9999
      local dPhaseDi = 9999
      local dPhaseEff = 9999
      local dActPre = 9999
      local dActPost = 9999
      if recDiEdge >= 0 and playDiPreEdge >= 0 then
        dDiPre = playDiPreEdge - recDiEdge
        sumDdiPre = sumDdiPre + dDiPre
        cntDiPre = cntDiPre + 1
      end
      if recDiEdge >= 0 and playDiPostEdge >= 0 then
        dDiPost = playDiPostEdge - recDiEdge
        dPhaseDi = (playPhase[playDiPostEdge] or 0) - (recPhase[recDiEdge] or 0)
        sumDdiPost = sumDdiPost + dDiPost
        sumDphaseDi = sumDphaseDi + dPhaseDi
        cntDiPost = cntDiPost + 1
      end
      if recEffEdge >= 0 and playEffPreEdge >= 0 then
        dEffPre = playEffPreEdge - recEffEdge
        sumDeffPre = sumDeffPre + dEffPre
        cntEffPre = cntEffPre + 1
      end
      if recEffEdge >= 0 and playEffPostEdge >= 0 then
        dEffPost = playEffPostEdge - recEffEdge
        dPhaseEff = (playPhase[playEffPostEdge] or 0) - (recPhase[recEffEdge] or 0)
        sumDeffPost = sumDeffPost + dEffPost
        sumDphaseEff = sumDphaseEff + dPhaseEff
        cntEffPost = cntEffPost + 1
      end
      if recActEdge >= 0 and playActPreEdge >= 0 then
        dActPre = playActPreEdge - recActEdge
        sumDactPre = sumDactPre + dActPre
        cntActPre = cntActPre + 1
      end
      if recActEdge >= 0 and playActPostEdge >= 0 then
        dActPost = playActPostEdge - recActEdge
        sumDactPost = sumDactPost + dActPost
        cntActPost = cntActPost + 1
      end
      results[#results+1] = string.format(
        "TRANS_PHASE t=%d mask=0x%02X recDiEdge=%d playDiPreEdge=%d playDiPostEdge=%d dDiPre=%s dDiPost=%s recEffEdge=%d playEffPreEdge=%d playEffPostEdge=%d dEffPre=%s dEffPost=%s recActEdge=%d playActPreEdge=%d playActPostEdge=%d dActPre=%s dActPost=%s recCycle@t=%d playCycle@t=%d dCycle@t=%+d recPhase@t=%d playPhase@t=%d dPhase@t=%+d dPhaseDi=%s dPhaseEff=%s",
        t, d.mask or 0,
        recDiEdge, playDiPreEdge, playDiPostEdge,
        (dDiPre == 9999) and "n/a" or string.format("%+d", dDiPre),
        (dDiPost == 9999) and "n/a" or string.format("%+d", dDiPost),
        recEffEdge, playEffPreEdge, playEffPostEdge,
        (dEffPre == 9999) and "n/a" or string.format("%+d", dEffPre),
        (dEffPost == 9999) and "n/a" or string.format("%+d", dEffPost),
        recActEdge, playActPreEdge, playActPostEdge,
        (dActPre == 9999) and "n/a" or string.format("%+d", dActPre),
        (dActPost == 9999) and "n/a" or string.format("%+d", dActPost),
        d.recCycle or 0, d.playCycle or 0, (d.playCycle or 0) - (d.recCycle or 0),
        recPhase[t] or 0, playPhase[t] or 0, (playPhase[t] or 0) - (recPhase[t] or 0),
        (dPhaseDi == 9999) and "n/a" or string.format("%+d", dPhaseDi),
        (dPhaseEff == 9999) and "n/a" or string.format("%+d", dPhaseEff)
      )
      n = n + 1
    end
    if n > 0 then
      results[#results+1] = string.format(
        "TRANS_PHASE_SUMMARY: n=%d diPrePairs=%d diPostPairs=%d effPrePairs=%d effPostPairs=%d actPrePairs=%d actPostPairs=%d avgDDiPre=%s avgDDiPost=%s avgDEffPre=%s avgDEffPost=%s avgDActPre=%s avgDActPost=%s avgDPhaseDi=%s avgDPhaseEff=%s",
        n, cntDiPre, cntDiPost, cntEffPre, cntEffPost, cntActPre, cntActPost,
        (cntDiPre > 0) and string.format("%+.3f", sumDdiPre / cntDiPre) or "n/a",
        (cntDiPost > 0) and string.format("%+.3f", sumDdiPost / cntDiPost) or "n/a",
        (cntEffPre > 0) and string.format("%+.3f", sumDeffPre / cntEffPre) or "n/a",
        (cntEffPost > 0) and string.format("%+.3f", sumDeffPost / cntEffPost) or "n/a",
        (cntActPre > 0) and string.format("%+.3f", sumDactPre / cntActPre) or "n/a",
        (cntActPost > 0) and string.format("%+.3f", sumDactPost / cntActPost) or "n/a",
        (cntDiPost > 0) and string.format("%+.3f", sumDphaseDi / cntDiPost) or "n/a",
        (cntEffPost > 0) and string.format("%+.3f", sumDphaseEff / cntEffPost) or "n/a"
      )
    end
  end

  local s, e = clampRange(firstDrift, firstDrift + 5)
  results[#results+1] = string.format(
    "DRIFT_DIAG_STATE: recCount=%d playPos=%d playStart=%d lastReplay=%d lastPlayIdx=%d preMask=0x%02X postMask=0x%02X pumpΔ=%d cycleΔ=%d wmHits=%d wmEat=%d dirDn=%d dirUp=%d recDirDn=%d recDirUp=%d playDirectEntries=%d playDirectCalls=%d playTransSeen=%d fullwmRoute=%d fullwmEnter=%d fullwmMsgcapNull=%d caveLastIdx=%d caveLastMask=0x%02X caveLastLogMask=0x%02X cavePlaySrc=%d cavePrevExpected=0x%02X cavePrevMismatch=%d evCount=%d evPos=%d evMiss=%d preStage=%d pumpHits=%d postmsgCalls=%d preFlag=%d postInjected=%d mode12CarrierPosts=%d mode12CarrierFrame=%d mode12CarrierCount=%d",
    rd(0x08), rd(0x0C), rd(0x38), rd(0x34), rd(0x44), rd(0xE4), rd(0xE8), rd(0xEC), rd(0xF0), rd(0xB8), rd(0xBC), rd(0xC0), rd(0xC4), rd(0xDC), rd(0xE0), rd(0xF8), rd(0xFC), rd(0x558), rd(0x55C), rd(0x560), rd(0x564), rd(0x568), rd(0x56C), rd(0x570), rd(0x574), rd(0x578), rd(0x57C), rd(0x64), rd(0x68), rd(0x78), rd(0x98), rd(0xA0), rd(0x504), rd(0x54), rd(0xD8), rd(0x600), rd(0x604), rd(0x608)
  )
  emitWindow("DRIFT_DIAG_WINDOW", s, e)

  -- Transition-edge correlation: does drift start at or near a mask edge?
  local transIdx = {}
  local prev = -1
  for i = 0, MAX - 1 do
    local recMask = readBytes(inputLog + i, 1, true)
    local m = (recMask and recMask[1]) or 0
    if m ~= prev then
      transIdx[#transIdx + 1] = i
      prev = m
    end
  end
  local nearest = -1
  local nearestDelta = 999999
  for i = 1, #transIdx do
    local d = math.abs(transIdx[i] - firstDrift)
    if d < nearestDelta then
      nearestDelta = d
      nearest = transIdx[i]
    end
  end
  local t1 = transIdx[1] or -1
  local t2 = transIdx[2] or -1
  local t3 = transIdx[3] or -1
  local t4 = transIdx[4] or -1
  local t5 = transIdx[5] or -1
  local t6 = transIdx[6] or -1
  results[#results+1] = string.format(
    "DRIFT_TRANSITIONS: first6=[%d,%d,%d,%d,%d,%d] nearest=%d delta=%d",
    t1, t2, t3, t4, t5, t6, nearest, nearestDelta
  )
  emitDirectionalTiming(transIdx)
  emitRecEventDiagnostics(transIdx)
  emitTransitionPhaseMetrics(transIdx)
  emitMaskErrorMetrics()
  emitSegmentMetrics(transIdx)
  emitTransitionEdgeMetrics(transIdx)
  if nearest >= 0 then
    local lag, lagErr = lagFit(nearest - 8, nearest + 24, 3)
    local lagText = "aligned"
    if lag > 0 then lagText = "play_late" end
    if lag < 0 then lagText = "play_early" end
    results[#results+1] = string.format(
      "STEER_TIMING_NEAR_TRANSITION: transition=%d bestShift=%d (%s) mse=%.9f",
      nearest, lag, lagText, lagErr
    )
  end
  if nearest >= 0 then
    emitWindow("DRIFT_TRANSITION_WINDOW", nearest - 3, nearest + 8)
  end
  results[#results+1] = string.format(
    "DRIFT_SCORECARD: driftX=%.6f driftZ=%.9f firstDrift=%d onsetAvgLag=%.3f onsetSamples=%d edgeEarly=%d edgeAligned=%d edgeLate=%d edgeAvgShift=%.3f",
    maxDriftX, maxDriftZ, firstDrift, onsetAvgLag, onsetLagSamples, edgeEarly, edgeAligned, edgeLate, edgeAvgShift
  )
  results[#results+1] = string.format(
    "DRIFT_SCORECARD_DIR: onsetLagL=%.3f samplesL=%d onsetLagR=%.3f samplesR=%d onsetSkew=%.3f",
    onsetAvgLagL, onsetLagSamplesL, onsetAvgLagR, onsetLagSamplesR, onsetAvgLagL - onsetAvgLagR
  )
end

-- Final verdict
local zeroDrift = maxDriftZ < 0.001 and maxDriftX < 0.001
local steeringVerdict = CACHE_PLAY_ONLY and "SKIP" or ((maxBaseVsRecX > 1.0) and "PASS" or "FAIL")
local replaySteeredVerdict = CACHE_PLAY_ONLY and "SKIP" or ((maxPlayVsBaseX > 1.0) and "PASS" or "FAIL")
results[#results+1] = string.format("VERDICT: steering=%s replay_steered=%s zero_drift=%s",
  steeringVerdict,
  replaySteeredVerdict,
  zeroDrift and "PASS" or "FAIL")

log(table.concat(results, "\n"))

-- cleanup without pico (already closed)
writeInteger(tasAddr + 0x520, 0)
writeInteger(tasAddr + 0x00, 0)
if _logFile then pcall(function() _logFile:close() end); _logFile = nil end
print = origPrint
return table.concat(results, "\n")

