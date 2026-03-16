-- ============================================================================
-- Diagnostic: Compare per-frame REC vs PLAY state logs
-- ============================================================================
-- Run via CE Lua (evaluate_lua) AFTER a REC/PLAY cycle completes.
-- Reads the per-frame state snapshots captured by Cave 2 and reports
-- every frame where REC and PLAY state diverges.
--
-- Requires caves to be installed (TAS-caves.asm symbols must exist).
-- ============================================================================

local function addr(name)
  local ok, a = pcall(getAddress, name)
  if ok and a and a ~= 0 then return a end
  return nil
end

local tasState     = addr("tasState")
local inputLog     = addr("tasInputLog")
local recDiLog     = addr("tasRecDiLog")
local playDiLog    = addr("tasPlayDiLog")
local playPostDi   = addr("tasPlayPostDiLog")
local recEffLog    = addr("tasRecEffLog")
local playEffLog   = addr("tasPlayEffLog")
local playPostEff  = addr("tasPlayPostEffLog")
local recActLog    = addr("tasRecActLog")
local playActLog   = addr("tasPlayActLog")
local playPostAct  = addr("tasPlayPostActLog")
local recCtl15C    = addr("tasRecCtl15CLog")
local recCtl160    = addr("tasRecCtl160Log")
local recCtl174    = addr("tasRecCtl174Log")
local recFrameLog  = addr("tasRecFrameLog")
local playFrameLog = addr("tasPlayFrameLog")
local recDiRawLR   = addr("tasRecDiRawLRLog")
local recEffRawLR  = addr("tasRecEffRawLRLog")
local recActRawLR  = addr("tasRecActRawLRLog")

if not tasState then return "ERROR: tasState not found (caves not installed?)" end
if not inputLog then return "ERROR: tasInputLog not found" end

local recCount = readInteger(tasState + 0x08) or 0
if recCount == 0 then return "ERROR: recorded_count is 0 — nothing to compare" end
if recCount > 40000 then recCount = 40000 end

local function rb(base, i)
  if not base then return -1 end
  return readBytes(base + i, 1) or -1
end

local function ri(base, i)
  if not base then return -1 end
  return readInteger(base + i * 4) or -1
end

local function maskStr(m)
  if m < 0 then return "?" end
  local s = ""
  s = s .. (bit.band(m, 1)  ~= 0 and "L" or ".")
  s = s .. (bit.band(m, 2)  ~= 0 and "R" or ".")
  s = s .. (bit.band(m, 4)  ~= 0 and "U" or ".")
  s = s .. (bit.band(m, 8)  ~= 0 and "D" or ".")
  s = s .. (bit.band(m, 16) ~= 0 and "J" or ".")
  s = s .. (bit.band(m, 32) ~= 0 and "S" or ".")
  return s
end

local out = {}
local function emit(s) out[#out + 1] = s end

emit(string.format("=== REC vs PLAY state comparison (%d frames) ===", recCount))

-- Summary counters
local diMismatch, effMismatch, actMismatch = 0, 0, 0
local postDiMismatch, postEffMismatch, postActMismatch = 0, 0, 0
local frameMismatch = 0
local firstDiMismatchFrame = -1
local firstEffMismatchFrame = -1
local firstActMismatchFrame = -1

-- Per-frame detail (limited to first 50 mismatches to avoid huge output)
local detailCount = 0
local maxDetails = 50

for i = 0, recCount - 1 do
  local inp = rb(inputLog, i)
  local rDi = rb(recDiLog, i)
  local pDi = rb(playDiLog, i)       -- PLAY pre-injection
  local pPostDi = rb(playPostDi, i)  -- PLAY post-injection
  local rEff = rb(recEffLog, i)
  local pEff = rb(playEffLog, i)
  local pPostEff = rb(playPostEff, i)
  local rAct = rb(recActLog, i)
  local pAct = rb(playActLog, i)
  local pPostAct = rb(playPostAct, i)
  local rFrame = ri(recFrameLog, i)
  local pFrame = ri(playFrameLog, i)

  -- Compare REC state (at Cycle entry) with PLAY post-injection state
  -- This is the meaningful comparison: what state did physics see?
  local diDiff = (rDi ~= pPostDi) and (rDi >= 0 and pPostDi >= 0)
  local effDiff = (rEff ~= pPostEff) and (rEff >= 0 and pPostEff >= 0)
  local actDiff = (rAct ~= pPostAct) and (rAct >= 0 and pPostAct >= 0)
  local frameDiff = (rFrame ~= pFrame) and (rFrame >= 0 and pFrame >= 0)

  -- Also compare pre-injection PLAY state (should be "stale" from prev frame)
  local preDiDiff = (rDi ~= pDi) and (rDi >= 0 and pDi >= 0)

  if diDiff then
    diMismatch = diMismatch + 1
    if firstDiMismatchFrame < 0 then firstDiMismatchFrame = i end
  end
  if effDiff then
    effMismatch = effMismatch + 1
    if firstEffMismatchFrame < 0 then firstEffMismatchFrame = i end
  end
  if actDiff then
    actMismatch = actMismatch + 1
    if firstActMismatchFrame < 0 then firstActMismatchFrame = i end
  end
  if pPostDi >= 0 and rDi >= 0 and pPostDi ~= rDi then
    postDiMismatch = postDiMismatch + 1
  end
  if pPostEff >= 0 and rEff >= 0 and pPostEff ~= rEff then
    postEffMismatch = postEffMismatch + 1
  end
  if pPostAct >= 0 and rAct >= 0 and pPostAct ~= rAct then
    postActMismatch = postActMismatch + 1
  end
  if frameDiff then frameMismatch = frameMismatch + 1 end

  if (diDiff or effDiff or actDiff) and detailCount < maxDetails then
    detailCount = detailCount + 1
    emit(string.format(
      "  f%d inp=%s rDi=%s pPostDi=%s rEff=%s pPostEff=%s rAct=%s pPostAct=%s rF=%d pF=%d",
      i, maskStr(inp),
      maskStr(rDi), maskStr(pPostDi),
      maskStr(rEff), maskStr(pPostEff),
      maskStr(rAct), maskStr(pPostAct),
      rFrame, pFrame
    ))
  end
end

emit("")
emit("--- Summary ---")
emit(string.format("Total frames: %d", recCount))
emit(string.format("DI buffer mismatches (REC@entry vs PLAY@post): %d (first: f%d)", diMismatch, firstDiMismatchFrame))
emit(string.format("Effective mismatches (REC@entry vs PLAY@post):  %d (first: f%d)", effMismatch, firstEffMismatchFrame))
emit(string.format("Action-state mismatches (REC@entry vs PLAY@post): %d (first: f%d)", actMismatch, firstActMismatchFrame))
emit(string.format("Replay frame mismatches: %d", frameMismatch))

-- Control helper analysis (REC-only, no PLAY equivalent yet)
if recCtl15C then
  local ctlNonZero = 0
  local ctlTransitions = 0
  local prevCtl = 0
  for i = 0, recCount - 1 do
    local v = ri(recCtl15C, i)
    if v ~= 0 and v > 0 then ctlNonZero = ctlNonZero + 1 end
    if v ~= prevCtl then ctlTransitions = ctlTransitions + 1 end
    prevCtl = v
  end
  emit(string.format("Control helper +15C: %d nonzero frames, %d transitions", ctlNonZero, ctlTransitions))
end

-- Transition analysis: when does mask change?
local recTransitions = 0
local playTransitions = 0
local prevRecMask = 0
local transitionFrames = {}
for i = 0, recCount - 1 do
  local inp = rb(inputLog, i)
  if inp ~= prevRecMask then
    recTransitions = recTransitions + 1
    transitionFrames[#transitionFrames + 1] = string.format("f%d: %s->%s", i, maskStr(prevRecMask), maskStr(inp))
  end
  prevRecMask = inp
end
emit(string.format("Input transitions: %d", recTransitions))
if #transitionFrames <= 20 then
  for _, t in ipairs(transitionFrames) do
    emit("  " .. t)
  end
end

-- DI raw L/R byte analysis (detect non-0x80 values during REC)
if recDiRawLR then
  local nonStandard = 0
  for i = 0, math.min(recCount - 1, 999) do
    local lVal = readBytes(recDiRawLR + i * 2, 1) or 0
    local rVal = readBytes(recDiRawLR + i * 2 + 1, 1) or 0
    if (lVal ~= 0 and lVal ~= 0x80) or (rVal ~= 0 and rVal ~= 0x80) then
      nonStandard = nonStandard + 1
      if nonStandard <= 5 then
        emit(string.format("  f%d: raw DI L=0x%02X R=0x%02X (non-standard)", i, lVal, rVal))
      end
    end
  end
  if nonStandard > 0 then
    emit(string.format("WARNING: %d frames with non-0x80 DI byte values during REC", nonStandard))
  end
end

emit("=== END ===")
return table.concat(out, "\n")
