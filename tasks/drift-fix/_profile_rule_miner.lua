-- _profile_rule_miner.lua
-- Offline diagnostics to derive a deterministic policy from REC profile signals.
--
-- It does NOT apply tuning at runtime; it gathers evidence:
-- live capture -> same-cache candidate sweep -> profile -> winner mapping.

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest
local LOG_PATH = PATHS.log("profile_rule_miner.log")

local RUNS = tonumber(rawget(_G, "FT_RULE_MINER_RUNS")) or 12
if RUNS < 1 then RUNS = 1 end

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

local function parseNum(text, patt)
  local v = tostring(text or ""):match(patt)
  if not v then return nil end
  return tonumber(v)
end

local function resetBase()
  _G.FT_MAX_TICKS = tonumber(rawget(_G, "FT_TUNE_MAX_TICKS")) or 160
  _G.FT_FORCE_REC_CACHE = false
  _G.FT_USE_REC_CACHE_ON_HID_FAIL = false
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
  _G.FT_PLAY_EVENT_HALF_SHIFT = 0
  _G.FT_FORCE_FIXED_TICK = 0
  _G.FT_FORCE_FIXED_TICK_REC = 0
  _G.FT_FORCE_FIXED_TICK_PLAY = 0
  _G.FT_STEER_PHASE_COUNT = 4
  _G.FT_STEER_USE_TICKS = false
  _G.FT_STEER_HOLD_MS = 680
  _G.FT_STEER_GAP_MS = 0
  _G.FT_STEER_TICK_SCHEDULE = nil
  _G.FT_STEER_TICK_SCHEDULE_ENABLE = false
  _G.FT_PLAY_RETRY_INVALID = true
  _G.FT_PLAY_MAX_ATTEMPTS = 3
  _G.FT_STRICT_FOCUS_GATE = false
end

local function runWith(cfg)
  resetBase()
  if cfg then
    for k, v in pairs(cfg) do _G[k] = v end
  end
  return tostring(dofile(TEST_PATH) or "")
end

local function parseResult(text)
  local driftX = parseNum(text, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)") or 999
  local driftZ = parseNum(text, "PLAY:%s+driftZ=([%-%d%.eE]+)") or 999
  local score = math.max(math.abs(driftX), math.abs(driftZ))
  local pass = tostring(text):find("zero_drift=PASS", 1, true) ~= nil
  local verdict = tostring(text):match("VERDICT:[^\n]*") or "VERDICT:n/a"
  local profile = tostring(text):match("REC_EVENT_PROFILE:[^\n]*") or "REC_EVENT_PROFILE:n/a"
  local errorLine = tostring(text):match("ERROR:[^\n]*")
  return {
    driftX = driftX,
    driftZ = driftZ,
    score = score,
    pass = pass,
    verdict = verdict,
    profile = profile,
    errorLine = errorLine
  }
end

local profileWins = {}
local out = {}

for run = 1, RUNS do
  local liveText = runWith({ FT_FORCE_REC_CACHE = false, FT_USE_REC_CACHE_ON_HID_FAIL = false })
  local live = parseResult(liveText)
  out[#out + 1] = string.format(
    "LIVE %d: driftX=%.6f driftZ=%.9f pass=%s %s %s",
    run, live.driftX, live.driftZ, tostring(live.pass), live.profile, live.verdict
  )
  if live.errorLine then
    out[#out + 1] = string.format("LIVE %d ERROR: %s", run, live.errorLine)
  else
    local bestName = ""
    local best = nil
    for i = 1, #CANDIDATES do
      local c = CANDIDATES[i]
      local text = runWith((function()
        local cfg = { FT_FORCE_REC_CACHE = true, FT_USE_REC_CACHE_ON_HID_FAIL = true }
        for k, v in pairs(c.cfg) do cfg[k] = v end
        return cfg
      end)())
      local r = parseResult(text)
      out[#out + 1] = string.format(
        "CAND run=%d name=%s driftX=%.6f driftZ=%.9f pass=%s score=%.9f",
        run, c.name, r.driftX, r.driftZ, tostring(r.pass), r.score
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

    out[#out + 1] = string.format(
      "BEST run=%d profile=\"%s\" winner=%s pass=%s score=%.9f",
      run, live.profile, bestName, tostring(best and best.pass or false), best and best.score or 999
    )
    local key = live.profile
    profileWins[key] = profileWins[key] or {}
    profileWins[key][bestName] = (profileWins[key][bestName] or 0) + 1
  end

  sleep(300)
end

out[#out + 1] = "PROFILE_WIN_COUNTS:"
for profile, wins in pairs(profileWins) do
  local line = { "  " .. profile }
  for name, cnt in pairs(wins) do
    line[#line + 1] = string.format("%s=%d", name, cnt)
  end
  out[#out + 1] = table.concat(line, " | ")
end

local final = table.concat(out, "\n")
local f = io.open(LOG_PATH, "w")
if f then f:write(final); f:close() end
return final
