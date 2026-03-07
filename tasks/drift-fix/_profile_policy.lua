-- _profile_policy.lua
-- Deterministic profile->candidate selection helper (no runtime replay sweep).

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")
local PATHS = dofile(THIS_DIR .. "\\_paths.lua")

local M = {}

local DEFAULT_DATA_PATHS = {
  PATHS.data("profile_dataset_v9.csv"),
  PATHS.data("profile_dataset_v6.csv"),
  PATHS.data("profile_dataset_v5.csv"),
  PATHS.data("profile_dataset_v4.csv"),
}

local CANDIDATES = {
  "base",
  "ld1",
  "ld2",
  "ld1lu1",
  "ld2lu1",
  "ld2lu2",
  "split1",
  "ld1split",
  "ld1lu1split",
  "ld2split",
  "ld2lu1split",
  "ld2lu2split",
  "ldShift1",
  "ldShift1_lu1",
  "ldShift1_split1",
  "luShift1",
  "luShift1_split1",
}

local FEATURE_WEIGHTS = {
  leftRep = 4,
  rightRep = 4,
  leftDnUpSame = 5,
  rightDnUpSame = 5,
  leftSpan = 3,
  rightSpan = 3,
  leftFirstDownOff = 2,
  leftFirstUpOff = 2,
  rightFirstDownOff = 2,
  rightFirstUpOff = 2,
  leftSame = 2,
  rightSame = 2,
  leftDownCount = 3,
  leftUpCount = 3,
  rightDownCount = 3,
  rightUpCount = 3,
  leftLastDownOff = 2,
  leftLastUpOff = 2,
  rightLastDownOff = 2,
  rightLastUpOff = 2,
  leftLastSpan = 4,
  rightLastSpan = 4,
  evt1Off = 2,
  evt1Bit = 6,
  evt1Down = 6,
  evt1Seq = 4,
  evt2Off = 2,
  evt2Bit = 5,
  evt2Down = 5,
  evt2Seq = 3,
  evt3Off = 2,
  evt3Bit = 4,
  evt3Down = 4,
  evt3Seq = 2,
  evt4Off = 2,
  evt4Bit = 3,
  evt4Down = 3,
  evt4Seq = 1,
  seqNonZeroCount = 7,
  maxSeq = 6,
  firstSeqOff = 4,
  firstSeqVal = 6,
  firstSeqBit = 4,
  firstSeqDown = 4,
  lastSeqOff = 4,
  lastSeqVal = 5,
  lastSeqBit = 4,
  lastSeqDown = 4,
  eventCount = 6,
  lastEvt1Off = 4,
  lastEvt1Bit = 6,
  lastEvt1Down = 6,
  lastEvt1Seq = 4,
  lastEvt2Off = 3,
  lastEvt2Bit = 5,
  lastEvt2Down = 5,
  lastEvt2Seq = 3,
  lastEvt3Off = 2,
  lastEvt3Bit = 4,
  lastEvt3Down = 4,
  lastEvt3Seq = 2,
  lastEvt4Off = 1,
  lastEvt4Bit = 3,
  lastEvt4Down = 3,
  lastEvt4Seq = 1,
  evt12Gap = 7,
  evt23Gap = 7,
  evt34Gap = 7,
  lastEvt12Gap = 7,
  lastEvt23Gap = 7,
  lastEvt34Gap = 7,
  leftToRightFirstGap = 6,
  rightToLeftFirstGap = 6,
}

local function splitCsv(line)
  local t = {}
  for tok in tostring(line or ""):gmatch("([^,]+)") do
    t[#t + 1] = tok
  end
  return t
end

local function toNum(v, def)
  local n = tonumber(v)
  if n == nil then return def end
  return n
end

local function gap(a, b)
  if a == nil or b == nil then return -1 end
  if a < 0 or b < 0 then return -1 end
  return b - a
end

local function augmentFeatures(f)
  if type(f) ~= "table" then return f end
  local e1 = toNum(f.evt1Off, -1)
  local e2 = toNum(f.evt2Off, -1)
  local e3 = toNum(f.evt3Off, -1)
  local e4 = toNum(f.evt4Off, -1)
  local le1 = toNum(f.lastEvt1Off, -1)
  local le2 = toNum(f.lastEvt2Off, -1)
  local le3 = toNum(f.lastEvt3Off, -1)
  local le4 = toNum(f.lastEvt4Off, -1)
  local lfd = toNum(f.leftFirstDownOff, -1)
  local lfu = toNum(f.leftFirstUpOff, -1)
  local rfd = toNum(f.rightFirstDownOff, -1)
  local rfu = toNum(f.rightFirstUpOff, -1)
  f.evt12Gap = gap(e1, e2)
  f.evt23Gap = gap(e2, e3)
  f.evt34Gap = gap(e3, e4)
  f.lastEvt12Gap = gap(le2, le1)
  f.lastEvt23Gap = gap(le3, le2)
  f.lastEvt34Gap = gap(le4, le3)
  f.leftToRightFirstGap = gap(lfu, rfd)
  f.rightToLeftFirstGap = gap(rfu, lfd)
  return f
end

local function eventSig4(f)
  return string.format(
    "%d%d,%d%d,%d%d,%d%d",
    toNum(f.evt1Bit, 0), toNum(f.evt1Down, -1),
    toNum(f.evt2Bit, 0), toNum(f.evt2Down, -1),
    toNum(f.evt3Bit, 0), toNum(f.evt3Down, -1),
    toNum(f.evt4Bit, 0), toNum(f.evt4Down, -1)
  )
end

local function eventSig4Seq(f)
  return string.format(
    "%d%d:%d,%d%d:%d,%d%d:%d,%d%d:%d",
    toNum(f.evt1Bit, 0), toNum(f.evt1Down, -1), toNum(f.evt1Seq, -1),
    toNum(f.evt2Bit, 0), toNum(f.evt2Down, -1), toNum(f.evt2Seq, -1),
    toNum(f.evt3Bit, 0), toNum(f.evt3Down, -1), toNum(f.evt3Seq, -1),
    toNum(f.evt4Bit, 0), toNum(f.evt4Down, -1), toNum(f.evt4Seq, -1)
  )
end

local function eventTailSig4(f)
  return string.format(
    "%d%d,%d%d,%d%d,%d%d",
    toNum(f.lastEvt4Bit, 0), toNum(f.lastEvt4Down, -1),
    toNum(f.lastEvt3Bit, 0), toNum(f.lastEvt3Down, -1),
    toNum(f.lastEvt2Bit, 0), toNum(f.lastEvt2Down, -1),
    toNum(f.lastEvt1Bit, 0), toNum(f.lastEvt1Down, -1)
  )
end

local function eventTailSig4Seq(f)
  return string.format(
    "%d%d:%d,%d%d:%d,%d%d:%d,%d%d:%d",
    toNum(f.lastEvt4Bit, 0), toNum(f.lastEvt4Down, -1), toNum(f.lastEvt4Seq, -1),
    toNum(f.lastEvt3Bit, 0), toNum(f.lastEvt3Down, -1), toNum(f.lastEvt3Seq, -1),
    toNum(f.lastEvt2Bit, 0), toNum(f.lastEvt2Down, -1), toNum(f.lastEvt2Seq, -1),
    toNum(f.lastEvt1Bit, 0), toNum(f.lastEvt1Down, -1), toNum(f.lastEvt1Seq, -1)
  )
end

local function median(vals)
  if #vals == 0 then return nil end
  table.sort(vals)
  local n = #vals
  if (n % 2) == 1 then return vals[(n + 1) / 2] end
  return 0.5 * (vals[n / 2] + vals[n / 2 + 1])
end

local function featureDist(a, b)
  local d = 0
  for k, w in pairs(FEATURE_WEIGHTS) do
    local av = toNum(a[k], -1)
    local bv = toNum(b[k], -1)
    d = d + w * math.abs(av - bv)
  end
  return d
end

local function cfgForCandidate(name)
  local cfg = {
    FT_PLAY_EVENT_DELAY_LDOWN = 0,
    FT_PLAY_EVENT_DELAY_LUP = 0,
    FT_PLAY_EVENT_SEQ_SPLIT = 0,
    FT_PLAY_EVENT_SHIFT_LEFT = nil,
    FT_PLAY_EVENT_SHIFT_RIGHT = nil,
    FT_PLAY_EVENT_SHIFT_LEFT_DOWN = nil,
    FT_PLAY_EVENT_SHIFT_LEFT_UP = nil,
    FT_PLAY_EVENT_SHIFT_RIGHT_DOWN = nil,
    FT_PLAY_EVENT_SHIFT_RIGHT_UP = nil,
  }
  if name == "ld1" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 1
  elseif name == "ld2" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 2
  elseif name == "ld1lu1" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 1
    cfg.FT_PLAY_EVENT_DELAY_LUP = 1
  elseif name == "ld2lu1" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 2
    cfg.FT_PLAY_EVENT_DELAY_LUP = 1
  elseif name == "ld2lu2" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 2
    cfg.FT_PLAY_EVENT_DELAY_LUP = 2
  elseif name == "split1" then
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "ld1split" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 1
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "ld1lu1split" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 1
    cfg.FT_PLAY_EVENT_DELAY_LUP = 1
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "ld2split" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 2
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "ld2lu1split" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 2
    cfg.FT_PLAY_EVENT_DELAY_LUP = 1
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "ld2lu2split" then
    cfg.FT_PLAY_EVENT_DELAY_LDOWN = 2
    cfg.FT_PLAY_EVENT_DELAY_LUP = 2
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "ldShift1" then
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 1
  elseif name == "ldShift1_lu1" then
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 1
    cfg.FT_PLAY_EVENT_DELAY_LUP = 1
  elseif name == "ldShift1_split1" then
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_DOWN = 1
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  elseif name == "luShift1" then
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_UP = 1
  elseif name == "luShift1_split1" then
    cfg.FT_PLAY_EVENT_SHIFT_LEFT_UP = 1
    cfg.FT_PLAY_EVENT_SEQ_SPLIT = 1
  end
  return cfg
end

local function getScore(row, cand)
  local score = row.scores[cand]
  if score ~= nil then return score end
  if row.winner == cand then return row.winnerScore end
  return nil
end

local function parseDataset(paths)
  local rows = {}
  local filesUsed = {}
  for i = 1, #paths do
    local path = paths[i]
    local f = io.open(path, "r")
    if f then
      filesUsed[#filesUsed + 1] = path
      local header = f:read("*l")
      local idx = {}
      if header then
        local cols = splitCsv(header)
        for ci = 1, #cols do idx[cols[ci]] = ci end
      end
      for line in f:lines() do
        local c = splitCsv(line)
        local function col(name)
          local ci = idx[name]
          if not ci then return nil end
          return c[ci]
        end
        local row = {
          features = {
            leftRep = toNum(col("leftRep"), 0),
            rightRep = toNum(col("rightRep"), 0),
            leftSame = toNum(col("leftSame"), 0),
            rightSame = toNum(col("rightSame"), 0),
            leftDnUpSame = toNum(col("leftDnUpSame"), 0),
            rightDnUpSame = toNum(col("rightDnUpSame"), 0),
            leftSpan = toNum(col("leftSpan"), -1),
            rightSpan = toNum(col("rightSpan"), -1),
            leftFirstDownOff = toNum(col("leftFirstDownOff"), -1),
            leftFirstUpOff = toNum(col("leftFirstUpOff"), -1),
            rightFirstDownOff = toNum(col("rightFirstDownOff"), -1),
            rightFirstUpOff = toNum(col("rightFirstUpOff"), -1),
            leftDownCount = toNum(col("leftDownCount"), -1),
            leftUpCount = toNum(col("leftUpCount"), -1),
            rightDownCount = toNum(col("rightDownCount"), -1),
            rightUpCount = toNum(col("rightUpCount"), -1),
            leftLastDownOff = toNum(col("leftLastDownOff"), -1),
            leftLastUpOff = toNum(col("leftLastUpOff"), -1),
            rightLastDownOff = toNum(col("rightLastDownOff"), -1),
            rightLastUpOff = toNum(col("rightLastUpOff"), -1),
            leftLastSpan = toNum(col("leftLastSpan"), -1),
            rightLastSpan = toNum(col("rightLastSpan"), -1),
            evt1Off = toNum(col("evt1Off"), -1),
            evt1Bit = toNum(col("evt1Bit"), 0),
            evt1Down = toNum(col("evt1Down"), -1),
            evt1Seq = toNum(col("evt1Seq"), -1),
            evt2Off = toNum(col("evt2Off"), -1),
            evt2Bit = toNum(col("evt2Bit"), 0),
            evt2Down = toNum(col("evt2Down"), -1),
            evt2Seq = toNum(col("evt2Seq"), -1),
            evt3Off = toNum(col("evt3Off"), -1),
            evt3Bit = toNum(col("evt3Bit"), 0),
            evt3Down = toNum(col("evt3Down"), -1),
            evt3Seq = toNum(col("evt3Seq"), -1),
            evt4Off = toNum(col("evt4Off"), -1),
            evt4Bit = toNum(col("evt4Bit"), 0),
            evt4Down = toNum(col("evt4Down"), -1),
            evt4Seq = toNum(col("evt4Seq"), -1),
            seqNonZeroCount = toNum(col("seqNonZeroCount"), -1),
            maxSeq = toNum(col("maxSeq"), -1),
            firstSeqOff = toNum(col("firstSeqOff"), -1),
            firstSeqVal = toNum(col("firstSeqVal"), -1),
            firstSeqBit = toNum(col("firstSeqBit"), 0),
            firstSeqDown = toNum(col("firstSeqDown"), -1),
            lastSeqOff = toNum(col("lastSeqOff"), -1),
            lastSeqVal = toNum(col("lastSeqVal"), -1),
            lastSeqBit = toNum(col("lastSeqBit"), 0),
            lastSeqDown = toNum(col("lastSeqDown"), -1),
            eventCount = toNum(col("eventCount"), -1),
            lastEvt1Off = toNum(col("lastEvt1Off"), -1),
            lastEvt1Bit = toNum(col("lastEvt1Bit"), 0),
            lastEvt1Down = toNum(col("lastEvt1Down"), -1),
            lastEvt1Seq = toNum(col("lastEvt1Seq"), -1),
            lastEvt2Off = toNum(col("lastEvt2Off"), -1),
            lastEvt2Bit = toNum(col("lastEvt2Bit"), 0),
            lastEvt2Down = toNum(col("lastEvt2Down"), -1),
            lastEvt2Seq = toNum(col("lastEvt2Seq"), -1),
            lastEvt3Off = toNum(col("lastEvt3Off"), -1),
            lastEvt3Bit = toNum(col("lastEvt3Bit"), 0),
            lastEvt3Down = toNum(col("lastEvt3Down"), -1),
            lastEvt3Seq = toNum(col("lastEvt3Seq"), -1),
            lastEvt4Off = toNum(col("lastEvt4Off"), -1),
            lastEvt4Bit = toNum(col("lastEvt4Bit"), 0),
            lastEvt4Down = toNum(col("lastEvt4Down"), -1),
            lastEvt4Seq = toNum(col("lastEvt4Seq"), -1),
          },
          winner = col("winner") or "",
          winnerScore = toNum(col("winnerScore"), 999),
          scores = {
            base = toNum(col("baseScore"), nil),
            ld1 = toNum(col("ld1Score"), nil),
            ld1lu1 = toNum(col("ld1lu1Score"), nil),
            split1 = toNum(col("split1Score"), nil),
            ld1split = toNum(col("ld1splitScore"), nil),
            ld1lu1split = toNum(col("ld1lu1splitScore"), nil),
            ldShift1 = toNum(col("ldShift1Score"), nil),
            ldShift1_lu1 = toNum(col("ldShift1Lu1Score"), toNum(col("ldShift1_lu1Score"), nil)),
            ldShift1_split1 = toNum(col("ldShift1Split1Score"), toNum(col("ldShift1_split1Score"), nil)),
            luShift1 = toNum(col("luShift1Score"), nil),
            luShift1_split1 = toNum(col("luShift1Split1Score"), toNum(col("luShift1_split1Score"), nil)),
            ld2 = toNum(col("ld2Score"), nil),
            ld2lu1 = toNum(col("ld2lu1Score"), nil),
            ld2lu2 = toNum(col("ld2lu2Score"), nil),
            ld2split = toNum(col("ld2splitScore"), nil),
            ld2lu1split = toNum(col("ld2lu1splitScore"), nil),
            ld2lu2split = toNum(col("ld2lu2splitScore"), nil),
          }
        }
        row.features = augmentFeatures(row.features)
        rows[#rows + 1] = row
      end
      f:close()
    end
  end
  return rows, filesUsed
end

local function isExact(a, b, strict)
  if strict then
    return a.leftRep == b.leftRep and
           a.rightRep == b.rightRep and
           a.leftSame == b.leftSame and
           a.rightSame == b.rightSame and
           a.leftDnUpSame == b.leftDnUpSame and
           a.rightDnUpSame == b.rightDnUpSame and
           a.leftSpan == b.leftSpan and
           a.rightSpan == b.rightSpan and
           a.leftFirstDownOff == b.leftFirstDownOff and
           a.leftFirstUpOff == b.leftFirstUpOff and
           a.rightFirstDownOff == b.rightFirstDownOff and
           a.rightFirstUpOff == b.rightFirstUpOff and
           a.leftDownCount == b.leftDownCount and
           a.leftUpCount == b.leftUpCount and
           a.rightDownCount == b.rightDownCount and
           a.rightUpCount == b.rightUpCount and
           a.leftLastDownOff == b.leftLastDownOff and
           a.leftLastUpOff == b.leftLastUpOff and
           a.rightLastDownOff == b.rightLastDownOff and
           a.rightLastUpOff == b.rightLastUpOff and
           a.leftLastSpan == b.leftLastSpan and
           a.rightLastSpan == b.rightLastSpan and
           a.evt1Off == b.evt1Off and
           a.evt1Bit == b.evt1Bit and
           a.evt1Down == b.evt1Down and
           a.evt1Seq == b.evt1Seq and
           a.evt2Off == b.evt2Off and
           a.evt2Bit == b.evt2Bit and
           a.evt2Down == b.evt2Down and
           a.evt2Seq == b.evt2Seq and
           a.evt3Off == b.evt3Off and
           a.evt3Bit == b.evt3Bit and
           a.evt3Down == b.evt3Down and
           a.evt3Seq == b.evt3Seq and
           a.evt4Off == b.evt4Off and
           a.evt4Bit == b.evt4Bit and
           a.evt4Down == b.evt4Down and
           a.evt4Seq == b.evt4Seq and
           a.seqNonZeroCount == b.seqNonZeroCount and
           a.maxSeq == b.maxSeq and
           a.firstSeqOff == b.firstSeqOff and
           a.firstSeqVal == b.firstSeqVal and
           a.firstSeqBit == b.firstSeqBit and
           a.firstSeqDown == b.firstSeqDown and
           a.lastSeqOff == b.lastSeqOff and
           a.lastSeqVal == b.lastSeqVal and
           a.lastSeqBit == b.lastSeqBit and
           a.lastSeqDown == b.lastSeqDown and
           a.eventCount == b.eventCount and
           a.lastEvt1Off == b.lastEvt1Off and
           a.lastEvt1Bit == b.lastEvt1Bit and
           a.lastEvt1Down == b.lastEvt1Down and
           a.lastEvt1Seq == b.lastEvt1Seq and
           a.lastEvt2Off == b.lastEvt2Off and
           a.lastEvt2Bit == b.lastEvt2Bit and
           a.lastEvt2Down == b.lastEvt2Down and
           a.lastEvt2Seq == b.lastEvt2Seq and
           a.lastEvt3Off == b.lastEvt3Off and
           a.lastEvt3Bit == b.lastEvt3Bit and
           a.lastEvt3Down == b.lastEvt3Down and
           a.lastEvt3Seq == b.lastEvt3Seq and
           a.lastEvt4Off == b.lastEvt4Off and
           a.lastEvt4Bit == b.lastEvt4Bit and
           a.lastEvt4Down == b.lastEvt4Down and
           a.lastEvt4Seq == b.lastEvt4Seq
  end
  return a.leftRep == b.leftRep and
         a.rightRep == b.rightRep and
         a.leftDnUpSame == b.leftDnUpSame and
         a.rightDnUpSame == b.rightDnUpSame and
         a.leftSpan == b.leftSpan and
         a.rightSpan == b.rightSpan and
         a.leftDownCount == b.leftDownCount and
         a.leftUpCount == b.leftUpCount and
         a.rightDownCount == b.rightDownCount and
         a.rightUpCount == b.rightUpCount and
         a.leftLastSpan == b.leftLastSpan and
         a.rightLastSpan == b.rightLastSpan and
         a.seqNonZeroCount == b.seqNonZeroCount and
         a.maxSeq == b.maxSeq and
         a.eventCount == b.eventCount and
         a.evt1Bit == b.evt1Bit and
         a.evt1Down == b.evt1Down and
         a.evt1Seq == b.evt1Seq and
         a.evt2Bit == b.evt2Bit and
         a.evt2Down == b.evt2Down and
         a.evt2Seq == b.evt2Seq and
         a.lastEvt1Bit == b.lastEvt1Bit and
         a.lastEvt1Down == b.lastEvt1Down and
         a.lastEvt1Seq == b.lastEvt1Seq and
         a.lastEvt2Bit == b.lastEvt2Bit and
         a.lastEvt2Down == b.lastEvt2Down and
         a.lastEvt2Seq == b.lastEvt2Seq
end

local function chooseByMedianGroup(group, tag, filesUsed, minSupport)
  local bestName = nil
  local bestMed = 1e30
  local bestMean = 1e30
  local bestSupport = 0
  for ci = 1, #CANDIDATES do
    local cand = CANDIDATES[ci]
    local vals = {}
    local sum = 0
    for i = 1, #group do
      local s = getScore(group[i], cand)
      if s ~= nil then
        vals[#vals + 1] = s
        sum = sum + s
      end
    end
    local groupMinSupport = minSupport
    if #group < groupMinSupport then groupMinSupport = #group end
    if #vals >= groupMinSupport and #vals > 0 then
      local med = median(vals) or 999
      local mean = sum / #vals
      if med < bestMed or (med == bestMed and mean < bestMean) or (med == bestMed and mean == bestMean and #vals > bestSupport) then
        bestName = cand
        bestMed = med
        bestMean = mean
        bestSupport = #vals
      end
    end
  end
  if bestName then
    return bestName, string.format("%s rows=%d support=%d med=%.9f mean=%.9f minSup=%d files=%d", tag, #group, bestSupport, bestMed, bestMean, minSupport, #filesUsed)
  end
  return nil, nil
end

local function chooseExactRows(profile, rows, filesUsed, minSupport)
  local strict = {}
  local core = {}
  for i = 1, #rows do
    local r = rows[i]
    if isExact(profile, r.features, true) then
      strict[#strict + 1] = r
    elseif isExact(profile, r.features, false) then
      core[#core + 1] = r
    end
  end

  if #strict > 0 then
    local w, why = chooseByMedianGroup(strict, "exact_strict", filesUsed, minSupport)
    if w then return w, why end
  end
  if #core >= minSupport then
    local w, why = chooseByMedianGroup(core, "exact_core", filesUsed, minSupport)
    if w then return w, why end
  end
  return nil, nil
end

local function chooseNearestSignature(profile, rows, filesUsed, minSupport)
  local sig = eventSig4(profile)
  local sigSeq = eventSig4Seq(profile)
  local tailSig = eventTailSig4(profile)
  local tailSigSeq = eventTailSig4Seq(profile)
  local lduPos = toNum(profile.leftDnUpSame, 0) > 0
  local rduPos = toNum(profile.rightDnUpSame, 0) > 0
  local sigTailSeqSameDu = {}
  local sigTailSeqOnly = {}
  local sigTailSameDu = {}
  local sigTailOnly = {}
  local sigSeqSameDu = {}
  local sigSeqOnly = {}
  local sigSameDu = {}
  local sigOnly = {}
  for i = 1, #rows do
    local r = rows[i]
    if eventSig4Seq(r.features) == sigSeq and eventTailSig4Seq(r.features) == tailSigSeq then
      sigTailSeqOnly[#sigTailSeqOnly + 1] = r
      if (toNum(r.features.leftDnUpSame, 0) > 0) == lduPos and
         (toNum(r.features.rightDnUpSame, 0) > 0) == rduPos then
        sigTailSeqSameDu[#sigTailSeqSameDu + 1] = r
      end
    end
    if eventSig4(r.features) == sig and eventTailSig4(r.features) == tailSig then
      sigTailOnly[#sigTailOnly + 1] = r
      if (toNum(r.features.leftDnUpSame, 0) > 0) == lduPos and
         (toNum(r.features.rightDnUpSame, 0) > 0) == rduPos then
        sigTailSameDu[#sigTailSameDu + 1] = r
      end
    end
    if eventSig4Seq(r.features) == sigSeq then
      sigSeqOnly[#sigSeqOnly + 1] = r
      if (toNum(r.features.leftDnUpSame, 0) > 0) == lduPos and
         (toNum(r.features.rightDnUpSame, 0) > 0) == rduPos then
        sigSeqSameDu[#sigSeqSameDu + 1] = r
      end
    end
    if eventSig4(r.features) == sig then
      sigOnly[#sigOnly + 1] = r
      if (toNum(r.features.leftDnUpSame, 0) > 0) == lduPos and
         (toNum(r.features.rightDnUpSame, 0) > 0) == rduPos then
        sigSameDu[#sigSameDu + 1] = r
      end
    end
  end
  if minSupport == nil or minSupport < 1 then
    minSupport = 1
  end
  local function chooseNearest(group, tag)
    if #group == 0 then return nil, nil end
    local w, why = chooseByMedianGroup(group, tag .. "_median", filesUsed, minSupport)
    if w then
      return w, why
    end
    local bestRow = nil
    local bestDist = 1e30
    for i = 1, #group do
      local d = featureDist(profile, group[i].features)
      if d < bestDist then
        bestDist = d
        bestRow = group[i]
      end
    end
    if bestRow and bestRow.winner and bestRow.winner ~= "" then
      return bestRow.winner, string.format("%s rows=%d d0=%.3f files=%d", tag, #group, bestDist, #filesUsed)
    end
    return nil, nil
  end
  local w, why = chooseNearest(sigTailSeqSameDu, "sig4tailseq_du_nearest")
  if w then return w, why end
  w, why = chooseNearest(sigTailSeqOnly, "sig4tailseq_nearest")
  if w then return w, why end
  w, why = chooseNearest(sigTailSameDu, "sig4tail_du_nearest")
  if w then return w, why end
  w, why = chooseNearest(sigTailOnly, "sig4tail_nearest")
  if w then return w, why end
  w, why = chooseNearest(sigSeqSameDu, "sig4seq_du_nearest")
  if w then return w, why end
  w, why = chooseNearest(sigSeqOnly, "sig4seq_nearest")
  if w then return w, why end
  w, why = chooseNearest(sigSameDu, "sig4_du_nearest")
  if w then return w, why end
  return chooseNearest(sigOnly, "sig4_nearest")
end

local function chooseFromRows(profile, rows, filesUsed, knnK, minSupport)
  if #rows == 0 then
    return "ld1lu1", "dataset_missing rows=0"
  end
  if minSupport < 1 then minSupport = 1 end

  local drows = {}
  for i = 1, #rows do
    drows[#drows + 1] = {
      row = rows[i],
      d = featureDist(profile, rows[i].features)
    }
  end
  table.sort(drows, function(a, b) return a.d < b.d end)
  if knnK < 1 then knnK = 1 end
  if knnK > #drows then knnK = #drows end

  local bestName = "ld1lu1"
  local bestScore = 1e30
  local bestSupport = 0
  local knnMinSupport = minSupport
  if knnK < knnMinSupport then knnMinSupport = knnK end
  for ci = 1, #CANDIDATES do
    local cand = CANDIDATES[ci]
    local num = 0.0
    local den = 0.0
    local support = 0
    for i = 1, knnK do
      local s = getScore(drows[i].row, cand)
      if s ~= nil then
        local w = 1.0 / (1.0 + drows[i].d)
        num = num + w * s
        den = den + w
        support = support + 1
      end
    end
    if den > 0 then
      local score = num / den + (0.0001 * (knnK - support))
      if support < knnMinSupport then
        score = score + (0.02 * (knnMinSupport - support))
      end
      if score < bestScore or (score == bestScore and support > bestSupport) then
        bestScore = score
        bestSupport = support
        bestName = cand
      end
    end
  end
  return bestName, string.format(
    "knn k=%d rows=%d support=%d minSup=%d best=%.9f d0=%.3f files=%d",
    knnK, #rows, bestSupport, knnMinSupport, bestScore, drows[1] and drows[1].d or 999, #filesUsed
  )
end

function M.candidate_names()
  local out = {}
  for i = 1, #CANDIDATES do out[#out + 1] = CANDIDATES[i] end
  return out
end

function M.candidate_cfg(name)
  return cfgForCandidate(name)
end

function M.choose_candidate(profile, opts)
  opts = opts or {}
  local useRules = opts.use_rules
  if useRules == nil then useRules = true end
  local p = {}
  for kk, vv in pairs(profile or {}) do p[kk] = vv end
  p = augmentFeatures(p)
  local paths = opts.data_paths
  if type(paths) ~= "table" or #paths == 0 then
    paths = DEFAULT_DATA_PATHS
  end
  local k = tonumber(opts.knn_k) or 7
  if k < 1 then k = 1 end
  local minSupport = tonumber(opts.min_support) or 1
  if minSupport < 1 then minSupport = 1 end
  local rows, filesUsed = parseDataset(paths)
  local exactW, exactWhy = chooseExactRows(p, rows, filesUsed, minSupport)
  if exactW then return exactW, exactWhy end
  local sigW, sigWhy = chooseNearestSignature(p, rows, filesUsed, minSupport)
  if sigW then return sigW, sigWhy end
  if useRules then
    local evtLeftShortRelease =
      toNum(p.evt1Bit, 0) == 1 and toNum(p.evt1Down, -1) == 1 and
      toNum(p.evt2Bit, 0) == 1 and toNum(p.evt2Down, -1) == 1 and
      toNum(p.evt3Bit, 0) == 1 and toNum(p.evt3Down, -1) == 0 and
      toNum(p.evt4Bit, 0) == 2 and toNum(p.evt4Down, -1) == 1
    if evtLeftShortRelease and
       toNum(p.leftDnUpSame, 0) == 0 and
       toNum(p.rightDnUpSame, 0) == 0 and
       toNum(p.seqNonZeroCount, 0) == 0 and
       toNum(p.evt12Gap, 99) <= 50 and
       toNum(p.evt23Gap, 99) <= 2 and
       toNum(p.leftSpan, 99) <= 52 and
       toNum(p.rightSpan, -99) >= 59 and
       toNum(p.rightRep, 0) >= 6 then
      return "ld2lu2", string.format(
        "rule_short_left_release_ld2lu2 gap12=%d gap23=%d leftSpan=%d rightSpan=%d rightRep=%d",
        toNum(p.evt12Gap, -1), toNum(p.evt23Gap, -1),
        toNum(p.leftSpan, -1), toNum(p.rightSpan, -1), toNum(p.rightRep, -1)
      )
    end
    local ldu = toNum(p.leftDnUpSame, 0)
    local rdu = toNum(p.rightDnUpSame, 0)
    if ldu > 0 and rdu > 0 then
      if rdu >= 2 then
        return "base", string.format("rule_dual_dnup base ldu=%d rdu=%d", ldu, rdu)
      end
      return "ld1", string.format("rule_dual_dnup ld1 ldu=%d rdu=%d", ldu, rdu)
    end
  end
  return chooseFromRows(p, rows, filesUsed, k, minSupport)
end

return M
