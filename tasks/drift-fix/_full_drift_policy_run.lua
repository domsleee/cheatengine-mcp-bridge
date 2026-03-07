-- _full_drift_policy_run.lua
-- Deterministic structural playback wrapper (no candidate sweep):
-- 1) run one live REC->PLAY to capture profile/cache
-- 2) choose the best known structural replay config from the live profile
-- 3) rerun the same cache with that fixed config

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local TEST_PATH = PATHS.fullDriftTest

local function pnum(text, patt, def)
  local v = tostring(text or ""):match(patt)
  if not v then return def end
  local n = tonumber(v)
  if n == nil then return def end
  return n
end

local function runWith(cfg)
  _G.FT_MAX_TICKS = tonumber(rawget(_G, "FT_POLICY_MAX_TICKS")) or 120
  _G.FT_REC_INPUT_SOURCE = 1
  _G.FT_PLAY_INPUT_SOURCE = 2
  _G.FT_REC_INJECT_MODE = 1
  _G.FT_PLAY_INJECT_MODE = 10
  _G.FT_PLAY_USE_SELF_CAPTURE = true
  _G.FT_SELF_CAPTURE_FROM_INPUT = false
  _G.FT_PLAY_ARM_WAIT_FRAME = false
  _G.FT_PLAY_START_DELTA = 0
  _G.FT_USE_REC_CACHE_ON_HID_FAIL = true
  _G.FT_STEER_ENABLED = true
  _G.FT_PLAY_EVENT_AUTO_PROFILE = false
  _G.FT_PLAY_EVENT_REBUILD_SOURCE = 0
  _G.FT_PLAY_EVENT_CANON_REPEAT_MASK = nil
  _G.FT_PLAY_EVENT_CANON_REPEAT_DELAY = nil
  _G.FT_PLAY_EVENT_CANON_REPEAT_PERIOD = nil
  _G.FT_PLAY_EVENT_SEQ_OFFSET = 0
  _G.FT_PLAY_EVENT_DELAY_LDOWN = 0
  _G.FT_PLAY_EVENT_DELAY_LUP = 0
  _G.FT_PLAY_EVENT_DELAY_RDOWN = 0
  _G.FT_PLAY_EVENT_DELAY_RUP = 0
  _G.FT_PLAY_EVENT_DELAY_LDOWN_ALT = nil
  _G.FT_PLAY_EVENT_SEQ_SPLIT = 0
  _G.FT_PLAY_EVENT_DUP_UP_DELAY = 0
  _G.FT_PLAY_EVENT_SHIFT = 2
  _G.FT_PLAY_EVENT_SHIFT_LEFT = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT = nil
  _G.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = nil
  _G.FT_PLAY_EVENT_SHIFT_LEFT_UP = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT_DOWN = nil
  _G.FT_PLAY_EVENT_SHIFT_RIGHT_UP = nil
  _G.FT_PLAY_EVENT_HALF_SHIFT = 0
  _G.FT_PLAY_EDGE_SHIFT = 0
  _G.FT_PLAY_EVENT_IGNORE_REDUNDANT = 0
  _G.FT_PLAY_EVENT_APPLY_MASK = 0
  _G.FT_PLAY_EVENT_APPLY_REC_STATE = 0
  _G.FT_PLAY_EVENT_APPLY_REC_CTL_STATE = 0
  _G.FT_PLAY_EVENT_APPLY_REC_RAW_LR = 0
  _G.FT_PLAY_EVENT_USE_REC_MSG_ARGS = 0
  _G.FT_PLAY_EVENT_DISABLE_DISPATCH = false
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

local function parseProfile(text)
  return {
    leftRep = pnum(text, "leftRepeatBeforeUp=(%-?%d+)", 0),
    rightRep = pnum(text, "rightRepeatBeforeUp=(%-?%d+)", 0),
    leftSame = pnum(text, "leftSameOffDupDown=(%-?%d+)", 0),
    rightSame = pnum(text, "rightSameOffDupDown=(%-?%d+)", 0),
    leftDnUpSame = pnum(text, "leftDnUpSameOff=(%-?%d+)", 0),
    rightDnUpSame = pnum(text, "rightDnUpSameOff=(%-?%d+)", 0),
    leftSpan = pnum(text, "leftFirstSpan=(%-?%d+)", -1),
    rightSpan = pnum(text, "rightFirstSpan=(%-?%d+)", -1),
    leftFirstDownOff = pnum(text, "leftFirstDownOff=(%-?%d+)", -1),
    leftFirstUpOff = pnum(text, "leftFirstUpOff=(%-?%d+)", -1),
    rightFirstDownOff = pnum(text, "rightFirstDownOff=(%-?%d+)", -1),
    rightFirstUpOff = pnum(text, "rightFirstUpOff=(%-?%d+)", -1),
    leftDownCount = pnum(text, "leftDownCount=(%-?%d+)", 0),
    leftUpCount = pnum(text, "leftUpCount=(%-?%d+)", 0),
    rightDownCount = pnum(text, "rightDownCount=(%-?%d+)", 0),
    rightUpCount = pnum(text, "rightUpCount=(%-?%d+)", 0),
    leftLastDownOff = pnum(text, "leftLastDownOff=(%-?%d+)", -1),
    leftLastUpOff = pnum(text, "leftLastUpOff=(%-?%d+)", -1),
    rightLastDownOff = pnum(text, "rightLastDownOff=(%-?%d+)", -1),
    rightLastUpOff = pnum(text, "rightLastUpOff=(%-?%d+)", -1),
    leftLastSpan = pnum(text, "leftLastSpan=(%-?%d+)", -1),
    rightLastSpan = pnum(text, "rightLastSpan=(%-?%d+)", -1),
    evt1Off = pnum(text, "evt1Off=(%-?%d+)", -1),
    evt1Bit = pnum(text, "evt1Bit=(%-?%d+)", 0),
    evt1Down = pnum(text, "evt1Down=(%-?%d+)", -1),
    evt1Seq = pnum(text, "evt1Seq=(%-?%d+)", -1),
    evt2Off = pnum(text, "evt2Off=(%-?%d+)", -1),
    evt2Bit = pnum(text, "evt2Bit=(%-?%d+)", 0),
    evt2Down = pnum(text, "evt2Down=(%-?%d+)", -1),
    evt2Seq = pnum(text, "evt2Seq=(%-?%d+)", -1),
    evt3Off = pnum(text, "evt3Off=(%-?%d+)", -1),
    evt3Bit = pnum(text, "evt3Bit=(%-?%d+)", 0),
    evt3Down = pnum(text, "evt3Down=(%-?%d+)", -1),
    evt3Seq = pnum(text, "evt3Seq=(%-?%d+)", -1),
    evt4Off = pnum(text, "evt4Off=(%-?%d+)", -1),
    evt4Bit = pnum(text, "evt4Bit=(%-?%d+)", 0),
    evt4Down = pnum(text, "evt4Down=(%-?%d+)", -1),
    evt4Seq = pnum(text, "evt4Seq=(%-?%d+)", -1),
    seqNonZeroCount = pnum(text, "seqNonZeroCount=(%-?%d+)", 0),
    maxSeq = pnum(text, "maxSeq=(%-?%d+)", 0),
    firstSeqOff = pnum(text, "firstSeqOff=(%-?%d+)", -1),
    firstSeqVal = pnum(text, "firstSeqVal=(%-?%d+)", -1),
    firstSeqBit = pnum(text, "firstSeqBit=(%-?%d+)", 0),
    firstSeqDown = pnum(text, "firstSeqDown=(%-?%d+)", -1),
    lastSeqOff = pnum(text, "lastSeqOff=(%-?%d+)", -1),
    lastSeqVal = pnum(text, "lastSeqVal=(%-?%d+)", -1),
    lastSeqBit = pnum(text, "lastSeqBit=(%-?%d+)", 0),
    lastSeqDown = pnum(text, "lastSeqDown=(%-?%d+)", -1),
    eventCount = pnum(text, "eventCount=(%-?%d+)", -1),
    lastEvt1Off = pnum(text, "lastEvt1Off=(%-?%d+)", -1),
    lastEvt1Bit = pnum(text, "lastEvt1Bit=(%-?%d+)", 0),
    lastEvt1Down = pnum(text, "lastEvt1Down=(%-?%d+)", -1),
    lastEvt1Seq = pnum(text, "lastEvt1Seq=(%-?%d+)", -1),
    lastEvt2Off = pnum(text, "lastEvt2Off=(%-?%d+)", -1),
    lastEvt2Bit = pnum(text, "lastEvt2Bit=(%-?%d+)", 0),
    lastEvt2Down = pnum(text, "lastEvt2Down=(%-?%d+)", -1),
    lastEvt2Seq = pnum(text, "lastEvt2Seq=(%-?%d+)", -1),
    lastEvt3Off = pnum(text, "lastEvt3Off=(%-?%d+)", -1),
    lastEvt3Bit = pnum(text, "lastEvt3Bit=(%-?%d+)", 0),
    lastEvt3Down = pnum(text, "lastEvt3Down=(%-?%d+)", -1),
    lastEvt3Seq = pnum(text, "lastEvt3Seq=(%-?%d+)", -1),
    lastEvt4Off = pnum(text, "lastEvt4Off=(%-?%d+)", -1),
    lastEvt4Bit = pnum(text, "lastEvt4Bit=(%-?%d+)", 0),
    lastEvt4Down = pnum(text, "lastEvt4Down=(%-?%d+)", -1),
    lastEvt4Seq = pnum(text, "lastEvt4Seq=(%-?%d+)", -1),
  }
end

local function chooseStructuralCfg(p)
  local cfg = {
    FT_PLAY_INJECT_MODE = 10,
    FT_PLAY_USE_SELF_CAPTURE = true,
    FT_SELF_CAPTURE_FROM_INPUT = false,
    FT_PLAY_ARM_WAIT_FRAME = false,
    FT_PLAY_EVENT_SHIFT = 2,
  }
  local reason = "base_sync_wm_shift2"

  -- Families with clean ordered edges (no same-offset down/up pairs, no seq)
  -- have shown exact onset but a tiny post-release tail drift. Advancing only
  -- LEFT_UP by one tick fixes those same-cache, repeatably.
  if (p.leftDnUpSame or 0) == 0 and
     (p.rightDnUpSame or 0) == 0 and
     (p.seqNonZeroCount or 0) == 0 then
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 2
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_UP = 1
    cfg.FT_PLAY_EVENT_SHIFT_RIGHT_DOWN = 2
    cfg.FT_PLAY_EVENT_SHIFT_RIGHT_UP = 2
    reason = "base_sync_wm_shift2_lu1"
  end

  return cfg, reason
end

local out = {}

local live = runWith({ FT_FORCE_REC_CACHE = false })
local p = parseProfile(live)
local cfg, reason = chooseStructuralCfg(p)
out[#out + 1] = string.format(
  "POLICY_PROFILE: L=%d R=%d Lsame=%d Rsame=%d Ldu=%d Rdu=%d Lspan=%d Rspan=%d Ld=%d Lu=%d Rd=%d Ru=%d Ldc=%d Luc=%d Rdc=%d Ruc=%d Lld=%d Llu=%d Rld=%d Rlu=%d Lls=%d Rls=%d E1[%d,%d,%d,%d] E2[%d,%d,%d,%d] E3[%d,%d,%d,%d] E4[%d,%d,%d,%d] Seq[nz=%d max=%d first=%d/%d/%d/%d last=%d/%d/%d/%d] Tail[count=%d T1=%d/%d/%d/%d T2=%d/%d/%d/%d T3=%d/%d/%d/%d T4=%d/%d/%d/%d]",
  p.leftRep, p.rightRep, p.leftSame, p.rightSame,
  p.leftDnUpSame, p.rightDnUpSame, p.leftSpan, p.rightSpan,
  p.leftFirstDownOff, p.leftFirstUpOff, p.rightFirstDownOff, p.rightFirstUpOff,
  p.leftDownCount, p.leftUpCount, p.rightDownCount, p.rightUpCount,
  p.leftLastDownOff, p.leftLastUpOff, p.rightLastDownOff, p.rightLastUpOff,
  p.leftLastSpan, p.rightLastSpan,
  p.evt1Off, p.evt1Bit, p.evt1Down, p.evt1Seq,
  p.evt2Off, p.evt2Bit, p.evt2Down, p.evt2Seq,
  p.evt3Off, p.evt3Bit, p.evt3Down, p.evt3Seq,
  p.evt4Off, p.evt4Bit, p.evt4Down, p.evt4Seq,
  p.seqNonZeroCount, p.maxSeq,
  p.firstSeqOff, p.firstSeqVal, p.firstSeqBit, p.firstSeqDown,
  p.lastSeqOff, p.lastSeqVal, p.lastSeqBit, p.lastSeqDown,
  p.eventCount,
  p.lastEvt1Off, p.lastEvt1Bit, p.lastEvt1Down, p.lastEvt1Seq,
  p.lastEvt2Off, p.lastEvt2Bit, p.lastEvt2Down, p.lastEvt2Seq,
  p.lastEvt3Off, p.lastEvt3Bit, p.lastEvt3Down, p.lastEvt3Seq,
  p.lastEvt4Off, p.lastEvt4Bit, p.lastEvt4Down, p.lastEvt4Seq
)
out[#out + 1] = string.format("POLICY_CHOICE: structural (%s)", reason)

cfg.FT_FORCE_REC_CACHE = true

local replay = runWith(cfg)
local verdict = replay:match("VERDICT:[^\n]*") or "VERDICT:n/a"
local dx = pnum(replay, "PLAY:%s+driftZ=[%-%d%.eE]+%s+driftX=([%-%d%.eE]+)", 999)
local dz = pnum(replay, "PLAY:%s+driftZ=([%-%d%.eE]+)", 999)
out[#out + 1] = string.format("POLICY_RESULT: driftX=%.6f driftZ=%.9f %s", dx, dz, verdict)

return table.concat(out, "\n")
