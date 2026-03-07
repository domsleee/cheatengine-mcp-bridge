-- _profile_dataset.lua
-- Collect one or more live profile samples and same-cache candidate outcomes.
-- Appends CSV rows to drift-fix/data/profile_dataset_v9.csv for offline rule mining.

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest
local OUT_PATH = PATHS.data("profile_dataset_v9.csv")

local SAMPLES = tonumber(rawget(_G, "FT_PROFILE_DATASET_SAMPLES")) or 1
if SAMPLES < 1 then SAMPLES = 1 end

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
  _G.FT_MAX_TICKS = tonumber(rawget(_G, "FT_PROFILE_DATASET_MAX_TICKS")) or 120
  _G.FT_REC_INPUT_SOURCE = 1
  _G.FT_PLAY_INPUT_SOURCE = 2
  _G.FT_PLAY_USE_SELF_CAPTURE = false
  _G.FT_SELF_CAPTURE_FROM_INPUT = false
  _G.FT_PLAY_START_DELTA = 0
  _G.FT_USE_REC_CACHE_ON_HID_FAIL = true
  _G.FT_STEER_ENABLED = true
  _G.FT_PLAY_EVENT_AUTO_PROFILE = false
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
  for k, v in pairs(cfg or {}) do _G[k] = v end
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

local function appendLine(line)
  local f = io.open(OUT_PATH, "a")
  if not f then return false end
  f:write(line .. "\n")
  f:close()
  return true
end

local out = {}
ensureHeader()

for s = 1, SAMPLES do
  local live = run({ FT_FORCE_REC_CACHE = false })

  local leftRep = parseNum(live, "leftRepeatBeforeUp=(%-?%d+)", -1)
  local rightRep = parseNum(live, "rightRepeatBeforeUp=(%-?%d+)", -1)
  local leftSame = parseNum(live, "leftSameOffDupDown=(%-?%d+)", -1)
  local rightSame = parseNum(live, "rightSameOffDupDown=(%-?%d+)", -1)
  local leftDnUpSame = parseNum(live, "leftDnUpSameOff=(%-?%d+)", -1)
  local rightDnUpSame = parseNum(live, "rightDnUpSameOff=(%-?%d+)", -1)
  local leftSpan = parseNum(live, "leftFirstSpan=(%-?%d+)", -1)
  local rightSpan = parseNum(live, "rightFirstSpan=(%-?%d+)", -1)
  local leftFirstDownOff = parseNum(live, "leftFirstDownOff=(%-?%d+)", -1)
  local leftFirstUpOff = parseNum(live, "leftFirstUpOff=(%-?%d+)", -1)
  local rightFirstDownOff = parseNum(live, "rightFirstDownOff=(%-?%d+)", -1)
  local rightFirstUpOff = parseNum(live, "rightFirstUpOff=(%-?%d+)", -1)
  local leftDownCount = parseNum(live, "leftDownCount=(%-?%d+)", -1)
  local leftUpCount = parseNum(live, "leftUpCount=(%-?%d+)", -1)
  local rightDownCount = parseNum(live, "rightDownCount=(%-?%d+)", -1)
  local rightUpCount = parseNum(live, "rightUpCount=(%-?%d+)", -1)
  local leftLastDownOff = parseNum(live, "leftLastDownOff=(%-?%d+)", -1)
  local leftLastUpOff = parseNum(live, "leftLastUpOff=(%-?%d+)", -1)
  local rightLastDownOff = parseNum(live, "rightLastDownOff=(%-?%d+)", -1)
  local rightLastUpOff = parseNum(live, "rightLastUpOff=(%-?%d+)", -1)
  local leftLastSpan = parseNum(live, "leftLastSpan=(%-?%d+)", -1)
  local rightLastSpan = parseNum(live, "rightLastSpan=(%-?%d+)", -1)
  local evt1Off = parseNum(live, "evt1Off=(%-?%d+)", -1)
  local evt1Bit = parseNum(live, "evt1Bit=(%-?%d+)", 0)
  local evt1Down = parseNum(live, "evt1Down=(%-?%d+)", -1)
  local evt1Seq = parseNum(live, "evt1Seq=(%-?%d+)", -1)
  local evt2Off = parseNum(live, "evt2Off=(%-?%d+)", -1)
  local evt2Bit = parseNum(live, "evt2Bit=(%-?%d+)", 0)
  local evt2Down = parseNum(live, "evt2Down=(%-?%d+)", -1)
  local evt2Seq = parseNum(live, "evt2Seq=(%-?%d+)", -1)
  local evt3Off = parseNum(live, "evt3Off=(%-?%d+)", -1)
  local evt3Bit = parseNum(live, "evt3Bit=(%-?%d+)", 0)
  local evt3Down = parseNum(live, "evt3Down=(%-?%d+)", -1)
  local evt3Seq = parseNum(live, "evt3Seq=(%-?%d+)", -1)
  local evt4Off = parseNum(live, "evt4Off=(%-?%d+)", -1)
  local evt4Bit = parseNum(live, "evt4Bit=(%-?%d+)", 0)
  local evt4Down = parseNum(live, "evt4Down=(%-?%d+)", -1)
  local evt4Seq = parseNum(live, "evt4Seq=(%-?%d+)", -1)
  local seqNonZeroCount = parseNum(live, "seqNonZeroCount=(%-?%d+)", -1)
  local maxSeq = parseNum(live, "maxSeq=(%-?%d+)", -1)
  local firstSeqOff = parseNum(live, "firstSeqOff=(%-?%d+)", -1)
  local firstSeqVal = parseNum(live, "firstSeqVal=(%-?%d+)", -1)
  local firstSeqBit = parseNum(live, "firstSeqBit=(%-?%d+)", 0)
  local firstSeqDown = parseNum(live, "firstSeqDown=(%-?%d+)", -1)
  local lastSeqOff = parseNum(live, "lastSeqOff=(%-?%d+)", -1)
  local lastSeqVal = parseNum(live, "lastSeqVal=(%-?%d+)", -1)
  local lastSeqBit = parseNum(live, "lastSeqBit=(%-?%d+)", 0)
  local lastSeqDown = parseNum(live, "lastSeqDown=(%-?%d+)", -1)
  local eventCount = parseNum(live, "eventCount=(%-?%d+)", -1)
  local lastEvt1Off = parseNum(live, "lastEvt1Off=(%-?%d+)", -1)
  local lastEvt1Bit = parseNum(live, "lastEvt1Bit=(%-?%d+)", 0)
  local lastEvt1Down = parseNum(live, "lastEvt1Down=(%-?%d+)", -1)
  local lastEvt1Seq = parseNum(live, "lastEvt1Seq=(%-?%d+)", -1)
  local lastEvt2Off = parseNum(live, "lastEvt2Off=(%-?%d+)", -1)
  local lastEvt2Bit = parseNum(live, "lastEvt2Bit=(%-?%d+)", 0)
  local lastEvt2Down = parseNum(live, "lastEvt2Down=(%-?%d+)", -1)
  local lastEvt2Seq = parseNum(live, "lastEvt2Seq=(%-?%d+)", -1)
  local lastEvt3Off = parseNum(live, "lastEvt3Off=(%-?%d+)", -1)
  local lastEvt3Bit = parseNum(live, "lastEvt3Bit=(%-?%d+)", 0)
  local lastEvt3Down = parseNum(live, "lastEvt3Down=(%-?%d+)", -1)
  local lastEvt3Seq = parseNum(live, "lastEvt3Seq=(%-?%d+)", -1)
  local lastEvt4Off = parseNum(live, "lastEvt4Off=(%-?%d+)", -1)
  local lastEvt4Bit = parseNum(live, "lastEvt4Bit=(%-?%d+)", 0)
  local lastEvt4Down = parseNum(live, "lastEvt4Down=(%-?%d+)", -1)
  local lastEvt4Seq = parseNum(live, "lastEvt4Seq=(%-?%d+)", -1)

  local scores = {}
  local bestName = ""
  local bestScore = 1e9
  local bestPass = false

  for i = 1, #CANDS do
    local c = CANDS[i]
    local cfg = { FT_FORCE_REC_CACHE = true }
    for k, v in pairs(c.cfg) do cfg[k] = v end
    local outText = run(cfg)
    local dx = parseNum(outText, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)", 999)
    local dz = parseNum(outText, "PLAY:%s+driftZ=([%-%d%.eE]+)", 999)
    local score = math.max(math.abs(dx), math.abs(dz))
    local pass = outText:find("zero_drift=PASS", 1, true) ~= nil
    scores[c.name] = score
    if bestName == "" then
      bestName = c.name
      bestScore = score
      bestPass = pass
    else
      if pass and not bestPass then
        bestName = c.name
        bestScore = score
        bestPass = true
      elseif pass == bestPass and score < bestScore then
        bestName = c.name
        bestScore = score
      end
    end
  end

  local ts = os.date("%Y-%m-%d %H:%M:%S")
  local cols = {
    ts,
    leftRep, rightRep, leftSame, rightSame, leftDnUpSame, rightDnUpSame, leftSpan, rightSpan,
    leftFirstDownOff, leftFirstUpOff, rightFirstDownOff, rightFirstUpOff,
    leftDownCount, leftUpCount, rightDownCount, rightUpCount,
    leftLastDownOff, leftLastUpOff, rightLastDownOff, rightLastUpOff,
    leftLastSpan, rightLastSpan,
    evt1Off, evt1Bit, evt1Down,
    evt2Off, evt2Bit, evt2Down,
    evt3Off, evt3Bit, evt3Down,
    evt4Off, evt4Bit, evt4Down,
    bestName,
    string.format("%.9f", bestScore),
    string.format("%.9f", scores.base or 999),
    string.format("%.9f", scores.ld1 or 999),
    string.format("%.9f", scores.ld1lu1 or 999),
    string.format("%.9f", scores.split1 or 999),
    string.format("%.9f", scores.ld1split or 999),
    string.format("%.9f", scores.ld1lu1split or 999),
    string.format("%.9f", scores.ldShift1 or 999),
    string.format("%.9f", scores.ldShift1_lu1 or 999),
    string.format("%.9f", scores.ldShift1_split1 or 999),
    string.format("%.9f", scores.luShift1 or 999),
    string.format("%.9f", scores.luShift1_split1 or 999),
    evt1Seq, evt2Seq, evt3Seq, evt4Seq,
    seqNonZeroCount, maxSeq,
    firstSeqOff, firstSeqVal, firstSeqBit, firstSeqDown,
    lastSeqOff, lastSeqVal, lastSeqBit, lastSeqDown,
    eventCount,
    lastEvt1Off, lastEvt1Bit, lastEvt1Down, lastEvt1Seq,
    lastEvt2Off, lastEvt2Bit, lastEvt2Down, lastEvt2Seq,
    lastEvt3Off, lastEvt3Bit, lastEvt3Down, lastEvt3Seq,
    lastEvt4Off, lastEvt4Bit, lastEvt4Down, lastEvt4Seq,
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
  local line = table.concat(cols, ",")
  appendLine(line)
  out[#out + 1] = string.format("SAMPLE %d: winner=%s score=%.9f profile[L=%d R=%d Lsame=%d Rsame=%d Ldu=%d Rdu=%d Lspan=%d Rspan=%d Ld=%d Lu=%d Rd=%d Ru=%d]",
    s, bestName, bestScore, leftRep, rightRep, leftSame, rightSame, leftDnUpSame, rightDnUpSame, leftSpan, rightSpan,
    leftFirstDownOff, leftFirstUpOff, rightFirstDownOff, rightFirstUpOff)
end

out[#out + 1] = "CSV: " .. OUT_PATH
return table.concat(out, "\n")
