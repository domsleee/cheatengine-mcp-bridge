-- _drift_regression_suite.lua
-- Fixed-pattern REC->PLAY regression suite for drift validation.
--
-- Each case:
-- 1) records a live run with a scripted steering pattern
-- 2) saves the recording to its own cache file
-- 3) replays that saved cache with the current deterministic structural rule

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest
local CACHE_DIR = PATHS.regressionCacheDir
local LOG_PATH = PATHS.log("drift_regression_suite.log")
local CSV_PATH = PATHS.data("drift_regression_suite.csv")

local REG_MAX_TICKS = tonumber(rawget(_G, "FT_REG_MAX_TICKS")) or 420
local REG_REPLAY_REPEATS = tonumber(rawget(_G, "FT_REG_REPLAY_REPEATS")) or 2
local DEFAULT_HOLD_TICKS = tonumber(rawget(_G, "FT_REG_HOLD_TICKS")) or 56
local DEFAULT_GAP_TICKS = tonumber(rawget(_G, "FT_REG_GAP_TICKS")) or 0
local REG_BRANCH = tostring(rawget(_G, "FT_REG_BRANCH") or "mode12")

local function slog(msg)
  local f = io.open(LOG_PATH, "a")
  if f then
    f:write(msg .. "\n")
    f:close()
  end
end

local function truncateLog()
  local f = io.open(LOG_PATH, "w")
  if f then f:close() end
end

local function writeCsvHeader()
  local f = io.open(CSV_PATH, "w")
  if not f then return end
  f:write("case_name,pattern,cache_path,live_driftX,live_driftZ,live_zero,live_reason,replay_driftX,replay_driftZ,replay_zero,replay_reason,replay_passes,replay_runs,leftRep,rightRep,leftDnUpSame,rightDnUpSame,leftSpan,rightSpan,seqNonZeroCount\n")
  f:close()
end

local function appendCsv(row)
  local f = io.open(CSV_PATH, "a")
  if not f then return end
  f:write(row .. "\n")
  f:close()
end

local function qcsv(v)
  local s = tostring(v or "")
  s = s:gsub("\"", "\"\"")
  return "\"" .. s .. "\""
end

local function pnum(text, patt, def)
  local v = tostring(text or ""):match(patt)
  if not v then return def end
  local n = tonumber(v)
  if n == nil then return def end
  return n
end

local function slugify(s)
  s = tostring(s or ""):lower()
  s = s:gsub("[^%w]+", "_")
  s = s:gsub("^_+", "")
  s = s:gsub("_+$", "")
  if #s == 0 then s = "case" end
  return s
end

local function buildSteps(case)
  local steps = {}
  local stop = 0
  if type(case.steps) == "table" and #case.steps > 0 then
    for i = 1, #case.steps do
      local src = case.steps[i]
      local ticks = tonumber(src.ticks) or DEFAULT_HOLD_TICKS
      stop = stop + ticks
      steps[#steps + 1] = {
        name = tostring(src.name or ("STEP" .. i)),
        mask = tonumber(src.mask) or 0,
        stop = stop,
        checkAlive = (src.checkAlive ~= false),
      }
    end
    return steps
  end

  local pattern = tostring(case.pattern or "")
  local holdTicks = tonumber(case.holdTicks) or DEFAULT_HOLD_TICKS
  local gapTicks = tonumber(case.gapTicks)
  if gapTicks == nil then gapTicks = DEFAULT_GAP_TICKS end
  for i = 1, #pattern do
    local ch = pattern:sub(i, i)
    local mask = 0
    local name = "NEUTRAL"
    if ch == "L" then
      mask = 0x01
      name = "LEFT"
    elseif ch == "R" then
      mask = 0x02
      name = "RIGHT"
    else
      error("unsupported pattern token: " .. tostring(ch))
    end
    stop = stop + holdTicks
    steps[#steps + 1] = {
      name = string.format("%s%d", name, i),
      mask = mask,
      stop = stop,
      checkAlive = (i <= 2),
    }
    if gapTicks > 0 and i < #pattern then
      stop = stop + gapTicks
      steps[#steps + 1] = {
        name = string.format("GAP%d", i),
        mask = 0x00,
        stop = stop,
        checkAlive = (i <= 2),
      }
    end
  end
  return steps
end

local function parseProfile(text)
  return {
    leftRep = pnum(text, "leftRepeatBeforeUp=(%-?%d+)", 0),
    rightRep = pnum(text, "rightRepeatBeforeUp=(%-?%d+)", 0),
    leftDnUpSame = pnum(text, "leftDnUpSameOff=(%-?%d+)", 0),
    rightDnUpSame = pnum(text, "rightDnUpSameOff=(%-?%d+)", 0),
    leftSpan = pnum(text, "leftFirstSpan=(%-?%d+)", -1),
    rightSpan = pnum(text, "rightFirstSpan=(%-?%d+)", -1),
    seqNonZeroCount = pnum(text, "seqNonZeroCount=(%-?%d+)", 0),
  }
end

local function chooseStructuralCfg(profile, branchOverride)
  local branch = branchOverride or "mode12"
  if branch == "mode10" then
    local cfg = {
      FT_PLAY_INJECT_MODE = 10,
      FT_PLAY_USE_SELF_CAPTURE = true,
      FT_SELF_CAPTURE_FROM_INPUT = false,
      FT_PLAY_ARM_WAIT_FRAME = false,
      FT_PLAY_EVENT_SHIFT = 2,
      FT_PLAY_EVENT_USE_REC_MSG_ARGS = 0,
    }
    local reason = "mode10_sync_wm_shift2"
    if (profile.leftDnUpSame or 0) == 0 and
       (profile.rightDnUpSame or 0) == 0 and
       (profile.seqNonZeroCount or 0) == 0 then
      cfg.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 2
      cfg.FT_PLAY_EVENT_SHIFT_LEFT_UP = 1
      cfg.FT_PLAY_EVENT_SHIFT_RIGHT_DOWN = 2
      cfg.FT_PLAY_EVENT_SHIFT_RIGHT_UP = 2
      reason = "mode10_sync_wm_shift2_lu1"
    end
    return cfg, reason
  end
  -- mode6 (proven zero-drift pipeline: Cave 2 inject + BB3B10 observer)
  if branch == "mode6" then
    local cfg = {
      FT_REC_INJECT_MODE = 6,
      FT_REC_INPUT_SOURCE = 0,
      FT_PLAY_INJECT_MODE = 6,
      FT_PLAY_INPUT_SOURCE = 0,
      FT_PLAY_USE_SELF_CAPTURE = false,
      FT_SELF_CAPTURE_FROM_INPUT = false,
      FT_PLAY_ARM_WAIT_FRAME = true,
      FT_PLAY_EVENT_FORCE_DIRECT = 2,
      FT_PLAY_EVENT_USE_REC_MSG_ARGS = 1,
      FT_PLAY_EVENT_SHIFT = 0,
      FT_FORCE_FIXED_TICK = 0,
      FT_FORCE_FIXED_TICK_REC = 0,
      FT_FORCE_FIXED_TICK_PLAY = 0,
    }
    local reason = "mode6_bb3b10_direct"
    return cfg, reason
  end
  -- mode12 (primary investigation branch)
  local cfg = {
    FT_PLAY_INJECT_MODE = 12,
    FT_PLAY_USE_SELF_CAPTURE = true,
    FT_SELF_CAPTURE_FROM_INPUT = false,
    FT_PLAY_ARM_WAIT_FRAME = false,
    FT_PLAY_EVENT_SHIFT = 0,
    FT_PLAY_EVENT_USE_REC_MSG_ARGS = 1,
  }
  local reason = "mode12_wrapper_useRecArgs"
  return cfg, reason
end

local function applyBaseCfg(cachePath, steps)
  _G.FT_REC_CACHE_PATH = cachePath
  _G.FT_MAX_TICKS = REG_MAX_TICKS
  _G.FT_REC_INPUT_SOURCE = 1
  _G.FT_PLAY_INPUT_SOURCE = 2
  _G.FT_REC_INJECT_MODE = 1
  _G.FT_PLAY_INJECT_MODE = 12
  _G.FT_PLAY_EVENT_AUTO_PROFILE = false
  _G.FT_PLAY_EVENT_SHIFT_AUTO = false
  _G.FT_PLAY_EVENT_SHIFT_AUTO_DIR = false
  _G.FT_PLAY_EVENT_REBUILD_SOURCE = 0
  _G.FT_PLAY_USE_SELF_CAPTURE = true
  _G.FT_SELF_CAPTURE_FROM_INPUT = false
  _G.FT_PLAY_ARM_WAIT_FRAME = false
  _G.FT_PLAY_START_DELTA = 0
  _G.FT_STEER_ENABLED = true
  _G.FT_STEER_USE_TICKS = false
  _G.FT_STEER_TICK_SCHEDULE_ENABLE = true
  _G.FT_STEER_TICK_SCHEDULE = steps
  _G.FT_USE_REC_CACHE_ON_HID_FAIL = false
  _G.FT_ALLOW_HID_UNVERIFIED = false
  _G.FT_PLAY_EVENT_SHIFT = 0
  _G.FT_PLAY_EVENT_SHIFT_LEFT = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT = nil
  _G.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = nil
  _G.FT_PLAY_EVENT_SHIFT_LEFT_UP = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT_DOWN = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT_UP = nil
  _G.FT_PLAY_EVENT_SEQ_SPLIT = 0
  _G.FT_PLAY_EVENT_SEQ_OFFSET = 0
  _G.FT_PLAY_EVENT_DELAY_LDOWN = 0
  _G.FT_PLAY_EVENT_DELAY_LUP = 0
  _G.FT_PLAY_EVENT_DELAY_RDOWN = 0
  _G.FT_PLAY_EVENT_DELAY_RUP = 0
  _G.FT_PLAY_EVENT_DELAY_LDOWN_ALT = nil
  _G.FT_PLAY_EVENT_DUP_UP_DELAY = 0
  _G.FT_PLAY_EVENT_HALF_SHIFT = 0
  _G.FT_PLAY_EVENT_IGNORE_REDUNDANT = 0
  _G.FT_PLAY_EVENT_FORCE_DIRECT = 0
  _G.FT_PLAY_EVENT_APPLY_MASK = 0
  _G.FT_PLAY_EVENT_APPLY_REC_STATE = 0
  _G.FT_PLAY_EVENT_APPLY_REC_CTL_STATE = 0
  _G.FT_PLAY_EVENT_APPLY_REC_RAW_LR = 0
  _G.FT_PLAY_EVENT_USE_REC_MSG_ARGS = 1
  _G.FT_PLAY_EVENT_DISABLE_DISPATCH = false
  _G.FT_FORCE_FIXED_TICK = 0
  _G.FT_FORCE_FIXED_TICK_REC = 0
  _G.FT_FORCE_FIXED_TICK_PLAY = 0
  _G.FT_F5_PICO_ONLY = true
end

local function runHarness(cachePath, steps, forceCache, extraCfg)
  applyBaseCfg(cachePath, steps)
  _G.FT_FORCE_REC_CACHE = forceCache and true or false
  if type(extraCfg) == "table" then
    for k, v in pairs(extraCfg) do
      _G[k] = v
    end
  end
  return tostring(dofile(TEST_PATH) or "")
end

local function parseVerdict(text)
  local driftX = pnum(text, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)", 999)
  local driftZ = pnum(text, "PLAY:%s+driftZ=([%-%d%.eE]+)", 999)
  local zero = tostring(text or ""):find("VERDICT: steering=PASS replay_steered=PASS zero_drift=PASS", 1, true) ~= nil
  return driftX, driftZ, zero
end

local CASES = rawget(_G, "FT_REG_CASES") or {
  { name = "L", pattern = "L" },
  { name = "R", pattern = "R" },
  { name = "LR", pattern = "LR" },
  { name = "RL", pattern = "RL" },
  { name = "LRL", pattern = "LRL" },
  { name = "RLR", pattern = "RLR" },
  { name = "LRLRL", pattern = "LRLRL" },
  { name = "RLRLR", pattern = "RLRLR" },
  { name = "LRLRL_short", pattern = "LRLRL", holdTicks = 36 },
  { name = "L_long_R_short_L", steps = {
      { name = "LEFT1", mask = 0x01, ticks = 72 },
      { name = "RIGHT2", mask = 0x02, ticks = 36 },
      { name = "LEFT3", mask = 0x01, ticks = 72 },
    }
  },
}

if REG_REPLAY_REPEATS < 1 then
  error("FT_REG_REPLAY_REPEATS must be >= 1 (was " .. tostring(REG_REPLAY_REPEATS) .. "). Replay validation requires at least one replay run.")
end

truncateLog()
writeCsvHeader()
slog(string.format("REGRESSION_START cases=%d replayRepeats=%d maxTicks=%d branch=%s", #CASES, REG_REPLAY_REPEATS, REG_MAX_TICKS, REG_BRANCH))

local summary = {}

for i = 1, #CASES do
  local case = CASES[i]
  local name = tostring(case.name or ("case_" .. i))
  local steps = buildSteps(case)
  local cachePath = string.format("%s\\%02d_%s.txt", CACHE_DIR, i, slugify(name))
  slog(string.format("CASE_START name=%s cache=%s", name, cachePath))

  -- For mode6, REC also needs inject_mode=6/input_source=0 (same pipeline as PLAY)
  local liveCfg = nil
  if REG_BRANCH == "mode6" then
    liveCfg = {
      FT_REC_INJECT_MODE = 6,
      FT_REC_INPUT_SOURCE = 0,
      FT_PLAY_INJECT_MODE = 6,
      FT_PLAY_INPUT_SOURCE = 0,
      FT_PLAY_USE_SELF_CAPTURE = false,
      FT_PLAY_ARM_WAIT_FRAME = true,
      FT_PLAY_EVENT_FORCE_DIRECT = 2,
      FT_FORCE_FIXED_TICK = 0,
      FT_FORCE_FIXED_TICK_REC = 0,
      FT_FORCE_FIXED_TICK_PLAY = 0,
    }
  end
  local liveOut = runHarness(cachePath, steps, false, liveCfg)
  local profile = parseProfile(liveOut)
  local liveDx, liveDz, liveZero = parseVerdict(liveOut)
  local replayCfg, replayReason = chooseStructuralCfg(profile, REG_BRANCH)

  local replayPasses = 0
  local replayRuns = {}
  for rr = 1, REG_REPLAY_REPEATS do
    local replayOut = runHarness(cachePath, steps, true, replayCfg)
    local dx, dz, zero = parseVerdict(replayOut)
    if zero then replayPasses = replayPasses + 1 end
    replayRuns[#replayRuns + 1] = { dx = dx, dz = dz, zero = zero }
  end
  local lastReplay = replayRuns[#replayRuns] or { dx = 999, dz = 999, zero = false }

  local row = table.concat({
    qcsv(name),
    qcsv(case.pattern or ""),
    qcsv(cachePath),
    qcsv(string.format("%.6f", liveDx)),
    qcsv(string.format("%.9f", liveDz)),
    qcsv(tostring(liveZero)),
    qcsv(replayReason),
    qcsv(string.format("%.6f", lastReplay.dx or 999)),
    qcsv(string.format("%.9f", lastReplay.dz or 999)),
    qcsv(tostring(lastReplay.zero)),
    qcsv(replayReason),
    qcsv(replayPasses),
    qcsv(REG_REPLAY_REPEATS),
    qcsv(profile.leftRep),
    qcsv(profile.rightRep),
    qcsv(profile.leftDnUpSame),
    qcsv(profile.rightDnUpSame),
    qcsv(profile.leftSpan),
    qcsv(profile.rightSpan),
    qcsv(profile.seqNonZeroCount),
  }, ",")
  appendCsv(row)

  summary[#summary + 1] = string.format(
    "%s live(%.6f,%.9f,%s) replay(%d/%d zero,%s,%.6f,%.9f) profile[L=%d R=%d Ldu=%d Rdu=%d span=%d/%d seqNZ=%d]",
    name,
    liveDx, liveDz, tostring(liveZero),
    replayPasses, REG_REPLAY_REPEATS, replayReason, lastReplay.dx or 999, lastReplay.dz or 999,
    profile.leftRep, profile.rightRep, profile.leftDnUpSame, profile.rightDnUpSame, profile.leftSpan, profile.rightSpan, profile.seqNonZeroCount
  )
  slog("CASE_DONE " .. summary[#summary])
end

slog("REGRESSION_DONE")
return table.concat(summary, "\n")
