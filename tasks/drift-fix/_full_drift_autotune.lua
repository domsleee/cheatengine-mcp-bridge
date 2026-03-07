-- _full_drift_autotune.lua
-- Per-recording playback mode autotune wrapper for _full_drift_test.lua.
--
-- Flow:
-- 1) Run one live REC->PLAY pass to generate/update cache.
-- 2) Re-run PLAY on same cache under candidate configs.
-- 3) Pick best by: zero_drift PASS first, then min max(driftX,driftZ).

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest

local MAX_TICKS = tonumber(rawget(_G, "FT_TUNE_MAX_TICKS")) or 220
local LIVE_RETRIES = tonumber(rawget(_G, "FT_TUNE_LIVE_RETRIES")) or 3
if LIVE_RETRIES < 1 then LIVE_RETRIES = 1 end
local EXTENDED_SEARCH = rawget(_G, "FT_TUNE_EXTENDED_SEARCH")
if EXTENDED_SEARCH == nil then EXTENDED_SEARCH = true end
local CANDIDATES = {
  { name = "base", cfg = {} },
  { name = "ld1", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 1 } },
  { name = "ld2", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 2 } },
  { name = "ld1lu1", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 1, FT_PLAY_EVENT_DELAY_LUP = 1 } },
  { name = "ld2lu1", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 2, FT_PLAY_EVENT_DELAY_LUP = 1 } },
  { name = "ld2lu2", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 2, FT_PLAY_EVENT_DELAY_LUP = 2 } },
  { name = "split1", cfg = { FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "ld1split", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 1, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "ld1lu1split", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 1, FT_PLAY_EVENT_DELAY_LUP = 1, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "ld2split", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 2, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "ld2lu1split", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 2, FT_PLAY_EVENT_DELAY_LUP = 1, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "ld2lu2split", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 2, FT_PLAY_EVENT_DELAY_LUP = 2, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "ldShift1", cfg = { FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 1 } },
  { name = "ldShift1_lu1", cfg = { FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 1, FT_PLAY_EVENT_DELAY_LUP = 1 } },
  { name = "ldShift1_split1", cfg = { FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 1, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
  { name = "luShift1", cfg = { FT_PLAY_EVENT_SHIFT_LEFT_UP = 1 } },
  { name = "luShift1_split1", cfg = { FT_PLAY_EVENT_SHIFT_LEFT_UP = 1, FT_PLAY_EVENT_SEQ_SPLIT = 1 } },
}
local EXTRA_CANDIDATES = {
  { name = "base_edge_p1", cfg = { FT_PLAY_EDGE_SHIFT = 1 } },
  { name = "split1_edge_p1", cfg = { FT_PLAY_EVENT_SEQ_SPLIT = 1, FT_PLAY_EDGE_SHIFT = 1 } },
  { name = "ld1_edge_p1", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 1, FT_PLAY_EDGE_SHIFT = 1 } },
  { name = "ld1split_edge_p1", cfg = { FT_PLAY_EVENT_DELAY_LDOWN = 1, FT_PLAY_EVENT_SEQ_SPLIT = 1, FT_PLAY_EDGE_SHIFT = 1 } },
}

local function parseNum(text, patt)
  local v = tostring(text or ""):match(patt)
  if not v then return nil end
  return tonumber(v)
end

local function runFull(cfg, opts)
  opts = opts or {}
  _G.FT_MAX_TICKS = MAX_TICKS
  _G.FT_FORCE_REC_CACHE = false
  _G.FT_USE_REC_CACHE_ON_HID_FAIL = not (opts.require_live_hid == true)
  _G.FT_ALLOW_HID_UNVERIFIED = true
  _G.FT_REC_INPUT_SOURCE = 1
  _G.FT_PLAY_INPUT_SOURCE = 2
  _G.FT_REC_INJECT_MODE = 1
  _G.FT_PLAY_INJECT_MODE = 2
  _G.FT_STEER_ENABLED = true
  _G.FT_PLAY_START_DELTA = 0
  _G.FT_PLAY_LOOKAHEAD = 0
  _G.FT_PLAY_EDGE_SHIFT = 0
  _G.FT_PLAY_EDGE_SHIFT_COUNT = 999999
  _G.FT_PLAY_EVENT_AUTO_PROFILE = false
  _G.FT_PLAY_EVENT_REBUILD_SOURCE = 0
  _G.FT_PLAY_EVENT_CANON_REPEAT_MASK = nil
  _G.FT_PLAY_EVENT_CANON_REPEAT_DELAY = nil
  _G.FT_PLAY_EVENT_CANON_REPEAT_PERIOD = nil
  _G.FT_PLAY_EVENT_DELAY_LDOWN = nil
  _G.FT_PLAY_EVENT_DELAY_LUP = nil
  _G.FT_PLAY_EVENT_DELAY_RDOWN = nil
  _G.FT_PLAY_EVENT_DELAY_RUP = nil
  _G.FT_PLAY_EVENT_DELAY_LDOWN_ALT = nil
  _G.FT_PLAY_EVENT_SEQ_SPLIT = nil
  _G.FT_PLAY_EVENT_DUP_UP_DELAY = 0
  _G.FT_PLAY_EVENT_SEQ_OFFSET = 0
  _G.FT_PLAY_EVENT_APPLY_MASK = 0
  _G.FT_PLAY_EVENT_APPLY_REC_STATE = 0
  _G.FT_PLAY_EVENT_APPLY_REC_CTL_STATE = 0
  _G.FT_PLAY_EVENT_APPLY_REC_RAW_LR = 0
  _G.FT_PLAY_EVENT_USE_REC_MSG_ARGS = 0
  _G.FT_PLAY_EVENT_DISABLE_DISPATCH = false
  _G.FT_PLAY_EVENT_SHIFT = 0
  _G.FT_PLAY_EVENT_SHIFT_LEFT = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT = nil
  _G.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = nil
  _G.FT_PLAY_EVENT_SHIFT_LEFT_UP = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT_DOWN = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT_UP = nil
  _G.FT_FORCE_FIXED_TICK = 0
  _G.FT_FORCE_FIXED_TICK_REC = 0
  _G.FT_FORCE_FIXED_TICK_PLAY = 0
  _G.FT_STEER_PHASE_COUNT = 4
  _G.FT_STEER_USE_TICKS = false
  _G.FT_STEER_HOLD_MS = 680
  _G.FT_STEER_GAP_MS = 0
  _G.FT_STEER_TICK_SCHEDULE = nil
  _G.FT_STEER_TICK_SCHEDULE_ENABLE = false
  if cfg then
    for k, v in pairs(cfg) do
      _G[k] = v
    end
  end
  return tostring(dofile(TEST_PATH) or "")
end

local function parseResult(text)
  local driftX = parseNum(text, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)") or 999
  local driftZ = parseNum(text, "PLAY:%s+driftZ=([%-%d%.eE]+)") or 999
  local score = math.max(math.abs(driftX), math.abs(driftZ))
  local pass = tostring(text):find("zero_drift=PASS", 1, true) and true or false
  local verdict = tostring(text):match("VERDICT:[^\n]*") or "VERDICT:n/a"
  local profile = tostring(text):match("REC_EVENT_PROFILE:[^\n]*") or "REC_EVENT_PROFILE:n/a"
  local errorLine = tostring(text):match("ERROR:[^\n]*")
  local usedCache = tostring(text):find("REC_CACHE: loaded", 1, true) ~= nil or tostring(text):find("REC_CACHE: forced", 1, true) ~= nil
  local steeringPass = verdict:find("steering=PASS", 1, true) ~= nil
  local replaySteeredPass = verdict:find("replay_steered=PASS", 1, true) ~= nil
  return {
    driftX = driftX,
    driftZ = driftZ,
    score = score,
    pass = pass,
    verdict = verdict,
    profile = profile,
    errorLine = errorLine,
    usedCache = usedCache,
    steeringPass = steeringPass,
    replaySteeredPass = replaySteeredPass
  }
end

local out = {}

-- Step 1: live run(s) to refresh cache
local live = nil
for attempt = 1, LIVE_RETRIES do
  local liveText = runFull({ FT_FORCE_REC_CACHE = false }, { require_live_hid = true })
  local cur = parseResult(liveText)
  out[#out + 1] = string.format(
    "LIVE[%d/%d]: driftX=%.6f driftZ=%.9f pass=%s steer=%s replaySteered=%s cache=%s %s",
    attempt, LIVE_RETRIES,
    cur.driftX, cur.driftZ, tostring(cur.pass),
    tostring(cur.steeringPass), tostring(cur.replaySteeredPass),
    tostring(cur.usedCache), cur.profile
  )
  if cur.errorLine then
    out[#out + 1] = string.format("LIVE[%d] error: %s", attempt, cur.errorLine)
  end
  if (not cur.errorLine) and (not cur.usedCache) and cur.steeringPass then
    live = cur
    break
  end
  sleep(400)
end
if not live then
  out[#out + 1] = "LIVE_ABORT: unable to obtain valid live steering sample after retries"
  return table.concat(out, "\n")
end

-- Step 2: same-cache candidate sweep
local best = nil
local bestName = ""
local function evalCandidate(c)
  local cfg = { FT_FORCE_REC_CACHE = true }
  for k, v in pairs(c.cfg) do cfg[k] = v end
  local text = runFull(cfg, { require_live_hid = false })
  local r = parseResult(text)
  out[#out + 1] = string.format(
    "CAND %s: driftX=%.6f driftZ=%.9f pass=%s score=%.9f %s",
    c.name, r.driftX, r.driftZ, tostring(r.pass), r.score, r.verdict
  )

  if not best then
    best = r
    bestName = c.name
  else
    if r.pass and not best.pass then
      best = r
      bestName = c.name
    elseif r.pass == best.pass and r.score < best.score then
      best = r
      bestName = c.name
    end
  end
end

for i = 1, #CANDIDATES do
  evalCandidate(CANDIDATES[i])
end

if EXTENDED_SEARCH and (not best.pass) then
  out[#out + 1] = "EXTENDED: stage1 had no zero pass, probing edge-shift variants"
  for i = 1, #EXTRA_CANDIDATES do
    evalCandidate(EXTRA_CANDIDATES[i])
  end
end

out[#out + 1] = string.format(
  "BEST: %s driftX=%.6f driftZ=%.9f pass=%s score=%.9f",
  bestName, best.driftX, best.driftZ, tostring(best.pass), best.score
)

return table.concat(out, "\n")
