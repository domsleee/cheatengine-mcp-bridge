-- _drift_sweep.lua: systematic REC->PLAY drift sweep/ranking harness
--
-- Runs _full_drift_test.lua across candidate timing configs and summarizes:
-- - median drift (primary objective)
-- - onset lag / edge shift consistency
-- - pass counts

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest
local LOG_PATH = PATHS.log("drift_sweep.log")

local REPEATS = rawget(_G, "DRIFT_SWEEP_REPEATS") or 1
local START_DELTA_MIN = rawget(_G, "DRIFT_SWEEP_START_MIN") or -2
local START_DELTA_MAX = rawget(_G, "DRIFT_SWEEP_START_MAX") or 2
local SELF_MOVE_DELTA_MIN = rawget(_G, "DRIFT_SWEEP_SELF_MIN") or -2
local SELF_MOVE_DELTA_MAX = rawget(_G, "DRIFT_SWEEP_SELF_MAX") or 2
local STEER_GAP_MIN = rawget(_G, "DRIFT_SWEEP_GAP_MIN") or 0
local STEER_GAP_MAX = rawget(_G, "DRIFT_SWEEP_GAP_MAX") or 0
local STEER_GAP_STEP = rawget(_G, "DRIFT_SWEEP_GAP_STEP") or 25
local SWEEP_STEER_HOLD_MS = rawget(_G, "DRIFT_SWEEP_STEER_HOLD_MS") or 1000
local SWEEP_NEUTRAL_WAIT_MS = rawget(_G, "DRIFT_SWEEP_NEUTRAL_WAIT_MS") or 1200
local SWEEP_STEER_ENABLED = rawget(_G, "DRIFT_SWEEP_STEER_ENABLED")
if SWEEP_STEER_ENABLED == nil then SWEEP_STEER_ENABLED = true end
local REC_SOURCES_CSV = rawget(_G, "DRIFT_SWEEP_REC_SOURCES_CSV") or "0"
local PLAY_SOURCES_CSV = rawget(_G, "DRIFT_SWEEP_PLAY_SOURCES_CSV") or "0"
local INCLUDE_SELF_CAPTURE = rawget(_G, "DRIFT_SWEEP_INCLUDE_SELF_CAPTURE")
if INCLUDE_SELF_CAPTURE == nil then INCLUDE_SELF_CAPTURE = true end

local logf = io.open(LOG_PATH, "w")
local function slog(msg)
  if logf then
    logf:write(msg .. "\n")
    logf:flush()
  end
end

local function parseNumber(s, patt)
  local v = s:match(patt)
  if not v then return nil end
  return tonumber(v)
end

local function median(arr)
  if #arr == 0 then return nil end
  table.sort(arr)
  local mid = math.floor(#arr / 2)
  if (#arr % 2) == 1 then
    return arr[mid + 1]
  end
  return (arr[mid] + arr[mid + 1]) / 2
end

local function abs(x) if x < 0 then return -x end return x end

local function parseCsvInts(s)
  local out = {}
  for tok in tostring(s):gmatch("[^,]+") do
    local v = tonumber(tok:match("^%s*(.-)%s*$"))
    if v ~= nil then out[#out + 1] = math.floor(v) end
  end
  if #out == 0 then out[1] = 0 end
  return out
end

local function parseOnsetLags(text)
  local lags = {}
  for lag in tostring(text):gmatch("STEER_ONSET%s+.-lag=([%+%-]?%d+)") do
    local v = tonumber(lag)
    if v ~= nil then
      lags[#lags + 1] = v
    end
  end
  return lags
end

local function parseFailureReason(text)
  local t = tostring(text or "")
  local errLine = t:match("ERROR:[^\n]*")
  if errLine and #errLine > 0 then return errLine end
  local luaErr = t:match("LUA_ERROR:[^\n]*")
  if luaErr and #luaErr > 0 then return luaErr end
  local short = t:gsub("[%c]+", " ")
  if #short > 180 then short = short:sub(1, 180) .. "..." end
  if #short == 0 then return "unknown" end
  return short
end

local function meanAbs(arr)
  if #arr == 0 then return nil end
  local sum = 0
  for i = 1, #arr do
    local v = arr[i]
    if v < 0 then v = -v end
    sum = sum + v
  end
  return sum / #arr
end

local function mkCase(name, useSelf, startDelta, selfMoveDelta, steerGapMs, steerHoldMs, recSource, playSource)
  return {
    name = name,
    useSelf = useSelf,
    startDelta = startDelta or 0,
    selfMoveDelta = selfMoveDelta or 0,
    steerGapMs = steerGapMs or 0,
    steerHoldMs = steerHoldMs or 1000,
    recSource = recSource or 0,
    playSource = playSource or 0
  }
end

local cases = {}
local recSources = parseCsvInts(REC_SOURCES_CSV)
local playSources = parseCsvInts(PLAY_SOURCES_CSV)
for rs = 1, #recSources do
  for ps = 1, #playSources do
    local recSource = recSources[rs]
    local playSource = playSources[ps]
    for g = STEER_GAP_MIN, STEER_GAP_MAX, STEER_GAP_STEP do
      cases[#cases + 1] = mkCase(
        string.format("baseline_r%d_p%d_gap%d", recSource, playSource, g),
        false, 0, 0, g, SWEEP_STEER_HOLD_MS, recSource, playSource
      )
      for d = START_DELTA_MIN, START_DELTA_MAX do
        if d ~= 0 then
          cases[#cases + 1] = mkCase(
            string.format("startDelta_%+d_r%d_p%d_gap%d", d, recSource, playSource, g),
            false, d, 0, g, SWEEP_STEER_HOLD_MS, recSource, playSource
          )
        end
      end
      if INCLUDE_SELF_CAPTURE then
        for d = SELF_MOVE_DELTA_MIN, SELF_MOVE_DELTA_MAX do
          cases[#cases + 1] = mkCase(
            string.format("selfCap_move_%+d_r%d_p%d_gap%d", d, recSource, playSource, g),
            true, 0, d, g, SWEEP_STEER_HOLD_MS, recSource, playSource
          )
        end
      end
    end
  end
end

slog(string.format("SWEEP_START repeats=%d cases=%d", REPEATS, #cases))
for i = 1, #cases do
  local c = cases[i]
  slog(string.format("CASE_DEF %d name=%s self=%s startDelta=%d selfMoveDelta=%d gapMs=%d holdMs=%d recSource=%d playSource=%d",
    i, c.name, tostring(c.useSelf), c.startDelta, c.selfMoveDelta, c.steerGapMs, c.steerHoldMs, c.recSource, c.playSource))
end

local summaries = {}

for ci = 1, #cases do
  local c = cases[ci]
  local drifts = {}
  local driftXs = {}
  local driftZs = {}
  local edgeShifts = {}
  local onsetLags = {}
  local onsetAbsLags = {}
  local onsetLagLs = {}
  local onsetLagRs = {}
  local onsetLagSkews = {}
  local magGainErrs = {}
  local magHoldErrs = {}
  local magGainErrLs = {}
  local magGainErrRs = {}
  local m03Counts = {}
  local passAll = 0
  local hardFail = 0
  local failReasons = {}

  slog(string.format("CASE_START name=%s", c.name))

  for r = 1, REPEATS do
    _G.FT_PLAY_USE_SELF_CAPTURE = c.useSelf
    _G.FT_PLAY_START_DELTA = c.startDelta
    _G.FT_SELF_CAPTURE_MOVE_DELTA = c.selfMoveDelta
    _G.FT_STEER_GAP_MS = c.steerGapMs
    _G.FT_STEER_HOLD_MS = c.steerHoldMs
    _G.FT_STEER_ENABLED = SWEEP_STEER_ENABLED
    _G.FT_NEUTRAL_WAIT_MS = SWEEP_NEUTRAL_WAIT_MS
    _G.FT_REC_INPUT_SOURCE = c.recSource
    _G.FT_PLAY_INPUT_SOURCE = c.playSource
    _G.FT_PLAY_EVENT_APPLY_MASK = 0
    _G.FT_PLAY_EVENT_APPLY_REC_STATE = 0
    _G.FT_PLAY_EVENT_APPLY_REC_CTL_STATE = 0
    _G.FT_PLAY_EVENT_APPLY_REC_RAW_LR = 0
    _G.FT_PLAY_EVENT_USE_REC_MSG_ARGS = 0
    _G.FT_PLAY_EVENT_DISABLE_DISPATCH = false

    local ok, out = pcall(function() return dofile(TEST_PATH) end)
    local text = ok and tostring(out or "") or ("LUA_ERROR: " .. tostring(out))

    local hasError = text:find("ERROR:", 1, true) ~= nil or text:find("LUA_ERROR:", 1, true) ~= nil
    local verdictPass = text:find("VERDICT: steering=PASS replay_steered=PASS zero_drift=PASS", 1, true) ~= nil
    local driftX = parseNumber(text, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)")
    local driftZ = parseNumber(text, "PLAY:%s+driftZ=([%-%d%.eE]+)")
    local edgeAvgShift = parseNumber(text, "DRIFT_SCORECARD:%s+.-edgeAvgShift=([%+%-%d%.eE]+)")
    local onsetAvgLag = parseNumber(text, "DRIFT_SCORECARD:%s+.-onsetAvgLag=([%+%-%d%.eE]+)")
    local onsetLagL = parseNumber(text, "DRIFT_SCORECARD_DIR:%s+onsetLagL=([%+%-%d%.eE]+)")
    local onsetLagR = parseNumber(text, "DRIFT_SCORECARD_DIR:%s+.-onsetLagR=([%+%-%d%.eE]+)")
    local onsetLagSkew = parseNumber(text, "DRIFT_SCORECARD_DIR:%s+.-onsetSkew=([%+%-%d%.eE]+)")
    local magGainErr = parseNumber(text, "STEER_MAG_SUMMARY:%s+meanAbsGainErr=([%+%-%d%.eE]+)")
    local magHoldErr = parseNumber(text, "STEER_MAG_SUMMARY:%s+.-meanAbsHoldErr=([%+%-%d%.eE]+)")
    local magGainErrL = parseNumber(text, "STEER_MAG_SUMMARY_L:%s+meanAbsGainErr=([%+%-%d%.eE]+)")
    local magGainErrR = parseNumber(text, "STEER_MAG_SUMMARY_R:%s+meanAbsGainErr=([%+%-%d%.eE]+)")
    local m03 = parseNumber(text, "REC_MASK_HIST:%s+.-m03=(%d+)")
    local onsetLagSeries = parseOnsetLags(text)
    local onsetAbs = meanAbs(onsetLagSeries)

    if hasError or not driftX or not driftZ then
      hardFail = hardFail + 1
      local why = parseFailureReason(text)
      failReasons[#failReasons + 1] = why
      slog(string.format("CASE_RUN name=%s run=%d status=FAIL error=true reason=%s", c.name, r, why))
    else
      local m = driftX
      if driftZ > m then m = driftZ end
      drifts[#drifts + 1] = m
      driftXs[#driftXs + 1] = driftX
      driftZs[#driftZs + 1] = driftZ
      if edgeAvgShift then edgeShifts[#edgeShifts + 1] = edgeAvgShift end
      if onsetAvgLag then onsetLags[#onsetLags + 1] = onsetAvgLag end
      if onsetAbs then onsetAbsLags[#onsetAbsLags + 1] = onsetAbs end
      if onsetLagL then onsetLagLs[#onsetLagLs + 1] = onsetLagL end
      if onsetLagR then onsetLagRs[#onsetLagRs + 1] = onsetLagR end
      if onsetLagSkew then onsetLagSkews[#onsetLagSkews + 1] = onsetLagSkew end
      if magGainErr then magGainErrs[#magGainErrs + 1] = magGainErr end
      if magHoldErr then magHoldErrs[#magHoldErrs + 1] = magHoldErr end
      if magGainErrL then magGainErrLs[#magGainErrLs + 1] = magGainErrL end
      if magGainErrR then magGainErrRs[#magGainErrRs + 1] = magGainErrR end
      if m03 then m03Counts[#m03Counts + 1] = m03 end
      if verdictPass then passAll = passAll + 1 end
      slog(string.format(
        "CASE_RUN name=%s run=%d status=OK drift=%.9f driftX=%.6f driftZ=%.9f onsetLag=%s onsetLagL=%s onsetLagR=%s onsetSkew=%s edgeShift=%s m03=%s pass=%s",
        c.name, r, m, driftX, driftZ,
        onsetAvgLag and string.format("%.3f", onsetAvgLag) or "n/a",
        onsetLagL and string.format("%.3f", onsetLagL) or "n/a",
        onsetLagR and string.format("%.3f", onsetLagR) or "n/a",
        onsetLagSkew and string.format("%.3f", onsetLagSkew) or "n/a",
        edgeAvgShift and string.format("%.3f", edgeAvgShift) or "n/a",
        m03 and string.format("%d", m03) or "n/a",
        tostring(verdictPass)
      ))
    end
  end

  local mDrift = median(drifts) or 1e30
  local mDx = median(driftXs) or 1e30
  local mDz = median(driftZs) or 1e30
  local mEdge = median(edgeShifts) or 0
  local mOnset = median(onsetLags) or 0
  local mAbsOnset = median(onsetAbsLags) or 0
  local mLagL = median(onsetLagLs) or 0
  local mLagR = median(onsetLagRs) or 0
  local mLagSkew = median(onsetLagSkews) or 0
  local mMagGainErr = median(magGainErrs) or 0
  local mMagHoldErr = median(magHoldErrs) or 0
  local mMagGainErrL = median(magGainErrLs) or 0
  local mMagGainErrR = median(magGainErrRs) or 0
  local mM03 = median(m03Counts) or 0
  -- Drift must dominate ranking. Timing metrics are secondary tie-breakers.
  -- Direction-specific onset timing (L/R) and skew are weighted so runs with
  -- opposite early/late behavior do not falsely rank as "better".
  local score =
    (1000.0 * mDrift) +
    (10.0 * mAbsOnset) +
    (7.0 * abs(mLagL)) +
    (7.0 * abs(mLagR)) +
    (9.0 * abs(mLagSkew)) +
    (6.0 * mMagGainErr) +
    (3.0 * mMagHoldErr) +
    (2.5 * abs(mMagGainErrL - mMagGainErrR)) +
    (4.0 * abs(mEdge)) +
    (0.001 * mM03) +
    hardFail * 100000

  summaries[#summaries + 1] = {
    name = c.name,
    runs = REPEATS,
    ok = #drifts,
    fail = hardFail,
    passAll = passAll,
    mDrift = mDrift,
    mDx = mDx,
    mDz = mDz,
    mEdge = mEdge,
    mOnset = mOnset,
    mAbsOnset = mAbsOnset,
    mLagL = mLagL,
    mLagR = mLagR,
    mLagSkew = mLagSkew,
    mMagGainErr = mMagGainErr,
    mMagHoldErr = mMagHoldErr,
    mMagGainErrL = mMagGainErrL,
    mMagGainErrR = mMagGainErrR,
    score = score,
    useSelf = c.useSelf,
    startDelta = c.startDelta,
    selfMoveDelta = c.selfMoveDelta,
    steerGapMs = c.steerGapMs,
    steerHoldMs = c.steerHoldMs,
    mM03 = mM03,
    failReasons = failReasons,
    recSource = c.recSource,
    playSource = c.playSource
  }
end

table.sort(summaries, function(a, b)
  if a.score == b.score then
    return a.name < b.name
  end
  return a.score < b.score
end)

local out = {}
out[#out + 1] = string.format("SWEEP_DONE repeats=%d cases=%d", REPEATS, #summaries)
for i = 1, #summaries do
  local s = summaries[i]
  out[#out + 1] = string.format(
    "RANK %d score=%.9f medDrift=%.9f medDx=%.6f medDz=%.9f medOnsetLag=%+.3f medAbsOnsetLag=%.3f medLagL=%+.3f medLagR=%+.3f medLagSkew=%+.3f magGainErr=%.4f magHoldErr=%.4f magGainErrL=%.4f magGainErrR=%.4f medEdgeShift=%+.3f medM03=%.1f pass=%d/%d ok=%d fail=%d cfg[self=%s,startDelta=%d,selfMoveDelta=%d,gapMs=%d,holdMs=%d,recSource=%d,playSource=%d] name=%s",
    i, s.score, s.mDrift, s.mDx, s.mDz, s.mOnset, s.mAbsOnset, s.mLagL, s.mLagR, s.mLagSkew, s.mMagGainErr, s.mMagHoldErr, s.mMagGainErrL, s.mMagGainErrR, s.mEdge, s.mM03, s.passAll, s.runs, s.ok, s.fail,
    tostring(s.useSelf), s.startDelta, s.selfMoveDelta, s.steerGapMs, s.steerHoldMs, s.recSource, s.playSource, s.name
  )
  if s.fail > 0 and s.failReasons and #s.failReasons > 0 then
    for j = 1, #s.failReasons do
      out[#out + 1] = string.format("RANK_FAIL name=%s idx=%d reason=%s", s.name, j, s.failReasons[j])
    end
  end
end

for i = 1, #out do slog(out[i]) end

if logf then pcall(function() logf:close() end); logf = nil end

-- Cleanup globals used by _full_drift_test.lua
_G.FT_PLAY_USE_SELF_CAPTURE = nil
_G.FT_PLAY_START_DELTA = nil
_G.FT_SELF_CAPTURE_MOVE_DELTA = nil
_G.FT_STEER_GAP_MS = nil
_G.FT_STEER_HOLD_MS = nil
_G.FT_STEER_ENABLED = nil
_G.FT_NEUTRAL_WAIT_MS = nil
_G.FT_REC_INPUT_SOURCE = nil
_G.FT_PLAY_INPUT_SOURCE = nil

return table.concat(out, "\n")
