-- _profile_policy_learn.lua
-- Active backfill loop for deterministic profile policy:
-- 1) run one live policy replay
-- 2) sweep fixed candidates on the same cache
-- 3) append the actual best candidate + scores into profile_dataset_v9.csv
--
-- This does not add runtime sweeping. It is an offline data collection loop
-- to improve the deterministic selector.

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest
local OUT_PATH = PATHS.data("profile_dataset_v9.csv")

local RUNS = tonumber(rawget(_G, "FT_POLICY_LEARN_RUNS")) or 5
if RUNS < 1 then RUNS = 1 end

local MAX_TICKS = tonumber(rawget(_G, "FT_POLICY_LEARN_MAX_TICKS")) or 200
local POLICY_K = tonumber(rawget(_G, "FT_POLICY_LEARN_K")) or 2
local POLICY_MIN_SUPPORT = tonumber(rawget(_G, "FT_POLICY_LEARN_MIN_SUPPORT")) or 1

local CANDS = {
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

local HEADER = "ts,leftRep,rightRep,leftSame,rightSame,leftDnUpSame,rightDnUpSame,leftSpan,rightSpan,leftFirstDownOff,leftFirstUpOff,rightFirstDownOff,rightFirstUpOff,leftDownCount,leftUpCount,rightDownCount,rightUpCount,leftLastDownOff,leftLastUpOff,rightLastDownOff,rightLastUpOff,leftLastSpan,rightLastSpan,evt1Off,evt1Bit,evt1Down,evt2Off,evt2Bit,evt2Down,evt3Off,evt3Bit,evt3Down,evt4Off,evt4Bit,evt4Down,winner,winnerScore,baseScore,ld1Score,ld1lu1Score,split1Score,ld1splitScore,ld1lu1splitScore,ldShift1Score,ldShift1Lu1Score,ldShift1Split1Score,luShift1Score,luShift1Split1Score,evt1Seq,evt2Seq,evt3Seq,evt4Seq,seqNonZeroCount,maxSeq,firstSeqOff,firstSeqVal,firstSeqBit,firstSeqDown,lastSeqOff,lastSeqVal,lastSeqBit,lastSeqDown,eventCount,lastEvt1Off,lastEvt1Bit,lastEvt1Down,lastEvt1Seq,lastEvt2Off,lastEvt2Bit,lastEvt2Down,lastEvt2Seq,lastEvt3Off,lastEvt3Bit,lastEvt3Down,lastEvt3Seq,lastEvt4Off,lastEvt4Bit,lastEvt4Down,lastEvt4Seq,ld2Score,ld2lu1Score,ld2lu2Score,ld2splitScore,ld2lu1splitScore,ld2lu2splitScore"

local function parseNum(text, patt, def)
  local v = tostring(text or ""):match(patt)
  if not v then return def end
  local n = tonumber(v)
  if n == nil then return def end
  return n
end

local function run(cfg)
  _G.FT_MAX_TICKS = MAX_TICKS
  _G.FT_FORCE_REC_CACHE = false
  _G.FT_USE_REC_CACHE_ON_HID_FAIL = true
  _G.FT_ALLOW_HID_UNVERIFIED = true
  _G.FT_REC_INPUT_SOURCE = 1
  _G.FT_PLAY_INPUT_SOURCE = 2
  _G.FT_REC_INJECT_MODE = 1
  _G.FT_PLAY_INJECT_MODE = 2
  _G.FT_PLAY_USE_SELF_CAPTURE = false
  _G.FT_SELF_CAPTURE_FROM_INPUT = false
  _G.FT_PLAY_START_DELTA = 0
  _G.FT_STEER_ENABLED = true
  _G.FT_PLAY_EVENT_REBUILD_SOURCE = 0
  _G.FT_PLAY_EVENT_CANON_REPEAT_MASK = nil
  _G.FT_PLAY_EVENT_CANON_REPEAT_DELAY = nil
  _G.FT_PLAY_EVENT_CANON_REPEAT_PERIOD = nil
  _G.FT_PLAY_EVENT_SEQ_OFFSET = 0
  _G.FT_PLAY_EVENT_DELAY_LDOWN = nil
  _G.FT_PLAY_EVENT_DELAY_LUP = nil
  _G.FT_PLAY_EVENT_DELAY_RDOWN = nil
  _G.FT_PLAY_EVENT_DELAY_RUP = nil
  _G.FT_PLAY_EVENT_DELAY_LDOWN_ALT = nil
  _G.FT_PLAY_EVENT_SEQ_SPLIT = nil
  _G.FT_PLAY_EVENT_DUP_UP_DELAY = 0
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
  _G.FT_PLAY_EDGE_SHIFT = 0
  _G.FT_PLAY_EVENT_IGNORE_REDUNDANT = 0
  _G.FT_FORCE_FIXED_TICK = 0
  _G.FT_FORCE_FIXED_TICK_REC = 0
  _G.FT_FORCE_FIXED_TICK_PLAY = 0
  _G.FT_STEER_PHASE_COUNT = 4
  _G.FT_STEER_USE_TICKS = false
  _G.FT_STEER_HOLD_MS = 680
  _G.FT_STEER_GAP_MS = 0
  _G.FT_STEER_TICK_SCHEDULE = nil
  _G.FT_STEER_TICK_SCHEDULE_ENABLE = false
  for k, v in pairs(cfg or {}) do
    _G[k] = v
  end
  return tostring(dofile(TEST_PATH) or "")
end

local function ensureHeader()
  local f = io.open(OUT_PATH, "r")
  if not f then
    f = io.open(OUT_PATH, "w")
    if not f then return end
    f:write(HEADER .. "\n")
    f:close()
    return
  end
  local first = f:read("*l") or ""
  local rest = f:read("*a") or ""
  f:close()
  if first == HEADER then return end
  f = io.open(OUT_PATH, "w")
  if not f then return end
  f:write(HEADER .. "\n")
  if rest ~= "" then
    f:write(rest)
  end
  f:close()
end

local function appendCsvRow(profile, winner, bestScore, scores)
  ensureHeader()
  local cols = {
    os.date("%Y-%m-%d %H:%M:%S"),
    profile.leftRep,
    profile.rightRep,
    profile.leftSame,
    profile.rightSame,
    profile.leftDnUpSame,
    profile.rightDnUpSame,
    profile.leftSpan,
    profile.rightSpan,
    profile.leftFirstDownOff,
    profile.leftFirstUpOff,
    profile.rightFirstDownOff,
    profile.rightFirstUpOff,
    profile.leftDownCount,
    profile.leftUpCount,
    profile.rightDownCount,
    profile.rightUpCount,
    profile.leftLastDownOff,
    profile.leftLastUpOff,
    profile.rightLastDownOff,
    profile.rightLastUpOff,
    profile.leftLastSpan,
    profile.rightLastSpan,
    profile.evt1Off,
    profile.evt1Bit,
    profile.evt1Down,
    profile.evt2Off,
    profile.evt2Bit,
    profile.evt2Down,
    profile.evt3Off,
    profile.evt3Bit,
    profile.evt3Down,
    profile.evt4Off,
    profile.evt4Bit,
    profile.evt4Down,
    winner,
    string.format("%.9f", bestScore),
    string.format("%.9f", scores.base or 999),
    string.format("%.9f", scores.ld1 or 999),
    string.format("%.9f", scores.ld1lu1 or 999),
    string.format("%.9f", scores.split1 or 999),
    string.format("%.9f", scores.ld1split or 999),
    string.format("%.9f", scores.ld1lu1split or 999),
    string.format("%.9f", scores.ldShift1 or 999),
    string.format("%.9f", scores.ldShift1Lu1 or 999),
    string.format("%.9f", scores.ldShift1Split1 or 999),
    string.format("%.9f", scores.luShift1 or 999),
    string.format("%.9f", scores.luShift1Split1 or 999),
    profile.evt1Seq,
    profile.evt2Seq,
    profile.evt3Seq,
    profile.evt4Seq,
    profile.seqNonZeroCount,
    profile.maxSeq,
    profile.firstSeqOff,
    profile.firstSeqVal,
    profile.firstSeqBit,
    profile.firstSeqDown,
    profile.lastSeqOff,
    profile.lastSeqVal,
    profile.lastSeqBit,
    profile.lastSeqDown,
    profile.eventCount,
    profile.lastEvt1Off,
    profile.lastEvt1Bit,
    profile.lastEvt1Down,
    profile.lastEvt1Seq,
    profile.lastEvt2Off,
    profile.lastEvt2Bit,
    profile.lastEvt2Down,
    profile.lastEvt2Seq,
    profile.lastEvt3Off,
    profile.lastEvt3Bit,
    profile.lastEvt3Down,
    profile.lastEvt3Seq,
    profile.lastEvt4Off,
    profile.lastEvt4Bit,
    profile.lastEvt4Down,
    profile.lastEvt4Seq,
    string.format("%.9f", scores.ld2 or 999),
    string.format("%.9f", scores.ld2lu1 or 999),
    string.format("%.9f", scores.ld2lu2 or 999),
    string.format("%.9f", scores.ld2split or 999),
    string.format("%.9f", scores.ld2lu1split or 999),
    string.format("%.9f", scores.ld2lu2split or 999),
  }
  for i = 1, #cols do
    cols[i] = tostring(cols[i])
  end
  local f = io.open(OUT_PATH, "a")
  if not f then return false end
  f:write(table.concat(cols, ",") .. "\n")
  f:close()
  return true
end

local function parseProfile(text)
  return {
    leftRep = parseNum(text, "leftRepeatBeforeUp=(%-?%d+)", -1),
    rightRep = parseNum(text, "rightRepeatBeforeUp=(%-?%d+)", -1),
    leftSame = parseNum(text, "leftSameOffDupDown=(%-?%d+)", -1),
    rightSame = parseNum(text, "rightSameOffDupDown=(%-?%d+)", -1),
    leftDnUpSame = parseNum(text, "leftDnUpSameOff=(%-?%d+)", -1),
    rightDnUpSame = parseNum(text, "rightDnUpSameOff=(%-?%d+)", -1),
    leftSpan = parseNum(text, "leftFirstSpan=(%-?%d+)", -1),
    rightSpan = parseNum(text, "rightFirstSpan=(%-?%d+)", -1),
    leftFirstDownOff = parseNum(text, "leftFirstDownOff=(%-?%d+)", -1),
    leftFirstUpOff = parseNum(text, "leftFirstUpOff=(%-?%d+)", -1),
    rightFirstDownOff = parseNum(text, "rightFirstDownOff=(%-?%d+)", -1),
    rightFirstUpOff = parseNum(text, "rightFirstUpOff=(%-?%d+)", -1),
    leftDownCount = parseNum(text, "leftDownCount=(%-?%d+)", -1),
    leftUpCount = parseNum(text, "leftUpCount=(%-?%d+)", -1),
    rightDownCount = parseNum(text, "rightDownCount=(%-?%d+)", -1),
    rightUpCount = parseNum(text, "rightUpCount=(%-?%d+)", -1),
    leftLastDownOff = parseNum(text, "leftLastDownOff=(%-?%d+)", -1),
    leftLastUpOff = parseNum(text, "leftLastUpOff=(%-?%d+)", -1),
    rightLastDownOff = parseNum(text, "rightLastDownOff=(%-?%d+)", -1),
    rightLastUpOff = parseNum(text, "rightLastUpOff=(%-?%d+)", -1),
    leftLastSpan = parseNum(text, "leftLastSpan=(%-?%d+)", -1),
    rightLastSpan = parseNum(text, "rightLastSpan=(%-?%d+)", -1),
    evt1Off = parseNum(text, "evt1Off=(%-?%d+)", -1),
    evt1Bit = parseNum(text, "evt1Bit=(%-?%d+)", 0),
    evt1Down = parseNum(text, "evt1Down=(%-?%d+)", -1),
    evt2Off = parseNum(text, "evt2Off=(%-?%d+)", -1),
    evt2Bit = parseNum(text, "evt2Bit=(%-?%d+)", 0),
    evt2Down = parseNum(text, "evt2Down=(%-?%d+)", -1),
    evt3Off = parseNum(text, "evt3Off=(%-?%d+)", -1),
    evt3Bit = parseNum(text, "evt3Bit=(%-?%d+)", 0),
    evt3Down = parseNum(text, "evt3Down=(%-?%d+)", -1),
    evt4Off = parseNum(text, "evt4Off=(%-?%d+)", -1),
    evt4Bit = parseNum(text, "evt4Bit=(%-?%d+)", 0),
    evt4Down = parseNum(text, "evt4Down=(%-?%d+)", -1),
    evt1Seq = parseNum(text, "evt1Seq=(%-?%d+)", -1),
    evt2Seq = parseNum(text, "evt2Seq=(%-?%d+)", -1),
    evt3Seq = parseNum(text, "evt3Seq=(%-?%d+)", -1),
    evt4Seq = parseNum(text, "evt4Seq=(%-?%d+)", -1),
    seqNonZeroCount = parseNum(text, "seqNonZeroCount=(%-?%d+)", 0),
    maxSeq = parseNum(text, "maxSeq=(%-?%d+)", 0),
    firstSeqOff = parseNum(text, "firstSeqOff=(%-?%d+)", -1),
    firstSeqVal = parseNum(text, "firstSeqVal=(%-?%d+)", -1),
    firstSeqBit = parseNum(text, "firstSeqBit=(%-?%d+)", 0),
    firstSeqDown = parseNum(text, "firstSeqDown=(%-?%d+)", -1),
    lastSeqOff = parseNum(text, "lastSeqOff=(%-?%d+)", -1),
    lastSeqVal = parseNum(text, "lastSeqVal=(%-?%d+)", -1),
    lastSeqBit = parseNum(text, "lastSeqBit=(%-?%d+)", 0),
    lastSeqDown = parseNum(text, "lastSeqDown=(%-?%d+)", -1),
    eventCount = parseNum(text, "eventCount=(%-?%d+)", -1),
    lastEvt1Off = parseNum(text, "lastEvt1Off=(%-?%d+)", -1),
    lastEvt1Bit = parseNum(text, "lastEvt1Bit=(%-?%d+)", 0),
    lastEvt1Down = parseNum(text, "lastEvt1Down=(%-?%d+)", -1),
    lastEvt1Seq = parseNum(text, "lastEvt1Seq=(%-?%d+)", -1),
    lastEvt2Off = parseNum(text, "lastEvt2Off=(%-?%d+)", -1),
    lastEvt2Bit = parseNum(text, "lastEvt2Bit=(%-?%d+)", 0),
    lastEvt2Down = parseNum(text, "lastEvt2Down=(%-?%d+)", -1),
    lastEvt2Seq = parseNum(text, "lastEvt2Seq=(%-?%d+)", -1),
    lastEvt3Off = parseNum(text, "lastEvt3Off=(%-?%d+)", -1),
    lastEvt3Bit = parseNum(text, "lastEvt3Bit=(%-?%d+)", 0),
    lastEvt3Down = parseNum(text, "lastEvt3Down=(%-?%d+)", -1),
    lastEvt3Seq = parseNum(text, "lastEvt3Seq=(%-?%d+)", -1),
    lastEvt4Off = parseNum(text, "lastEvt4Off=(%-?%d+)", -1),
    lastEvt4Bit = parseNum(text, "lastEvt4Bit=(%-?%d+)", 0),
    lastEvt4Down = parseNum(text, "lastEvt4Down=(%-?%d+)", -1),
    lastEvt4Seq = parseNum(text, "lastEvt4Seq=(%-?%d+)", -1),
  }
end

local function parseDrift(text)
  local dx = parseNum(text, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)", 999)
  local dz = parseNum(text, "PLAY:%s+driftZ=([%-%d%.eE]+)", 999)
  local pass = tostring(text):find("zero_drift=PASS", 1, true) ~= nil
  return dx, dz, math.max(math.abs(dx), math.abs(dz)), pass
end

local function parsePolicyChoice(text)
  local winner = tostring(text):match("PLAY_EVENT_AUTO_PROFILE_POLICY:%s+winner=([^%s]+)")
  local reason = tostring(text):match("PLAY_EVENT_AUTO_PROFILE_POLICY:[^\n]-reason=([^\n]+)")
  if not winner then winner = "n/a" end
  if not reason then reason = "n/a" end
  return winner, reason
end

local function parseError(text)
  local s = tostring(text or "")
  return s:match("ERROR:[^\n]*") or s:match("LUA_ERROR:[^\n]*")
end

local out = {}
local exactZero = 0
local backfilled = 0

for i = 1, RUNS do
  local liveText = run({
    FT_FORCE_REC_CACHE = false,
    FT_PLAY_EVENT_AUTO_PROFILE = true,
    FT_PLAY_EVENT_AUTO_PROFILE_USE_DATASET = true,
    FT_PROFILE_KNN_K = POLICY_K,
    FT_PROFILE_MIN_SUPPORT = POLICY_MIN_SUPPORT,
  })
  local profile = parseProfile(liveText)
  local policyWinner, policyReason = parsePolicyChoice(liveText)
  local liveDx, liveDz, liveScore, livePass = parseDrift(liveText)
  local liveErr = parseError(liveText)
  local liveValid = (profile.leftRep or -1) >= 0 and liveScore < 900 and (liveErr == nil)
  if livePass then exactZero = exactZero + 1 end

  out[#out + 1] = string.format(
    "LIVE %d/%d: valid=%s policy=%s pass=%s driftX=%.6f driftZ=%.9f score=%.9f reason=%s profile[L=%d R=%d Ldu=%d Rdu=%d spanL=%d spanR=%d evt=[%d,%d,%d,%d/%d,%d,%d,%d] seq=[%d,%d,%d,%d nz=%d max=%d first=%d/%d/%d/%d last=%d/%d/%d/%d]]",
    i, RUNS, tostring(liveValid), policyWinner, tostring(livePass), liveDx, liveDz, liveScore, policyReason,
    profile.leftRep, profile.rightRep, profile.leftDnUpSame, profile.rightDnUpSame, profile.leftSpan, profile.rightSpan,
    profile.evt1Off, profile.evt2Off, profile.evt3Off, profile.evt4Off,
    profile.evt1Down, profile.evt2Down, profile.evt3Down, profile.evt4Down,
    profile.evt1Seq, profile.evt2Seq, profile.evt3Seq, profile.evt4Seq,
    profile.seqNonZeroCount, profile.maxSeq,
    profile.firstSeqOff, profile.firstSeqVal, profile.firstSeqBit, profile.firstSeqDown,
    profile.lastSeqOff, profile.lastSeqVal, profile.lastSeqBit, profile.lastSeqDown
  )
  if liveErr then
    out[#out + 1] = string.format("LIVE %d/%d: error=%s", i, RUNS, liveErr)
  end
  if not liveValid then
    out[#out + 1] = string.format("LIVE %d/%d: skipped backfill due invalid live sample", i, RUNS)
    goto continue_run
  end

  local bestName, bestScore, bestPass = nil, 1e30, false
  local scores = {}
  for ci = 1, #CANDS do
    local c = CANDS[ci]
    local cfg = { FT_FORCE_REC_CACHE = true, FT_PLAY_EVENT_AUTO_PROFILE = false }
    for k, v in pairs(c.cfg) do
      cfg[k] = v
    end
    local sweepText = run(cfg)
    local dx, dz, score, pass = parseDrift(sweepText)
    scores[c.name] = score
    out[#out + 1] = string.format(
      "SWEEP run=%d cand=%s pass=%s driftX=%.6f driftZ=%.9f score=%.9f",
      i, c.name, tostring(pass), dx, dz, score
    )
    if bestName == nil then
      bestName, bestScore, bestPass = c.name, score, pass
    elseif pass and not bestPass then
      bestName, bestScore, bestPass = c.name, score, pass
    elseif pass == bestPass and score < bestScore then
      bestName, bestScore, bestPass = c.name, score, pass
    end
  end

  if appendCsvRow(profile, bestName, bestScore, scores) then
    backfilled = backfilled + 1
  end

  out[#out + 1] = string.format(
    "BEST %d/%d: winner=%s pass=%s score=%.9f policy=%s match=%s",
    i, RUNS, tostring(bestName), tostring(bestPass), bestScore, policyWinner, tostring(bestName == policyWinner)
  )
  if not bestPass then
    out[#out + 1] = string.format("BEST %d/%d: no exact-zero candidate in current fixed set", i, RUNS)
  end
  ::continue_run::
end

out[#out + 1] = string.format(
  "SUMMARY: live_policy_zero=%d/%d rows_appended=%d out=%s",
  exactZero, RUNS, backfilled, OUT_PATH
)

return table.concat(out, "\n")
