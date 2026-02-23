-- Offset probe: Record once with LEFT at frames 700-760, then play back
-- multiple times with shifted input logs to find which offset eliminates drift.
-- Tests offsets: -2, -1, 0, +1, +2

if _G.__tasOffsetProbe and _G.__tasOffsetProbe.timer then
  pcall(function() _G.__tasOffsetProbe.timer.Enabled = false end)
  pcall(function() _G.__tasOffsetProbe.timer.destroy() end)
end

local j = {
  done = false, ok = false, state = "init", msg = "start",
  t0 = getTickCount(),
  target = 1000, idle = 700, release = 760, eps = 1e-6,
  offsets = {-2, -1, 0, 1, 2},
  offsetIdx = 1,
  results = {},
  origInput = nil,  -- saved input log from recording
}
_G.__tasOffsetProbe = j

local function endErr(m)
  j.done = true; j.ok = false; j.msg = "ERR " .. tostring(m)
  if j.timer then pcall(function() j.timer.Enabled = false end); pcall(function() j.timer.destroy() end) end
end
local function endOk(m)
  j.done = true; j.ok = true; j.msg = m
  if j.timer then pcall(function() j.timer.Enabled = false end); pcall(function() j.timer.destroy() end) end
end

local function fastZero(addr, size)
  local chunk = {}
  for i = 1, 256 do chunk[i] = 0 end
  local pos = 0
  while pos < size do
    local n = math.min(256, size - pos)
    if n == 256 then writeBytes(addr + pos, chunk)
    else local s = {}; for i = 1, n do s[i] = 0 end; writeBytes(addr + pos, s) end
    pos = pos + n
  end
end

local function readCoord(base, idx)
  local o = base + idx * 12
  return readFloat(o) or 0, readFloat(o + 4) or 0, readFloat(o + 8) or 0
end
local function dist(ax, ay, az, bx, by, bz)
  local dx, dy, dz = ax - bx, ay - by, az - bz
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end
local function getReplayPtr()
  local p = readInteger(j.replayCapture); if not p or p == 0 then return 0 end; return p
end
local function getReplayFrame()
  local rp = getReplayPtr(); if rp == 0 then return 0 end; return readInteger(rp + 0x14) or 0
end
local function send(msg, vk, lp)
  executeCodeEx(0, nil, j.postMsg, j.hwnd, msg, vk, lp)
end
local function leftDown() send(0x100, 0x25, 0x014B0001) end
local function leftUp() send(0x101, 0x25, 0xC14B0001) end
local function sendF5()
  send(0x100, 0x74, 0x003F0001); sleep(50); send(0x101, 0x74, 0xC03F0001)
end
local function releaseAllKeys()
  send(0x101, 0x25, 0xC14B0001); send(0x101, 0x27, 0xC14D0001)
  send(0x101, 0x26, 0xC1480001); send(0x101, 0x28, 0xC1500001)
  send(0x101, 0xA2, 0xC01D0001); send(0x101, 0x11, 0xC01D0001)
  send(0x101, 0x10, 0xC02A0001); send(0x101, 0xA0, 0xC02A0001)
end

local function beginRestart(ns)
  j.oldReplayPtr = getReplayPtr(); j.oldFrame = getReplayFrame()
  j.sawCandidate = false; j.candidateFrame = 0; j.candidateTime = 0
  j.restartTick = getTickCount(); j.state = ns
end
local function tickRestart(nextFn)
  local now = getTickCount(); local elapsed = now - j.restartTick
  local rp = getReplayPtr(); local frame = getReplayFrame()
  local ptrRestart = (rp ~= 0 and (j.oldReplayPtr == 0 or rp ~= j.oldReplayPtr))
  local frameReset = (j.oldFrame > 0 and frame + 40 < j.oldFrame)
  local early = (frame >= 0 and frame < 120); local ptrSeen = (rp ~= 0)
  local settled = (elapsed >= 900 and early and ptrSeen)
  local forced = (elapsed >= 2200 and (early or ptrSeen))
  local hit = (ptrRestart and early) or frameReset or settled or forced
  if hit and not j.sawCandidate then
    j.sawCandidate = true; j.candidateFrame = frame; j.candidateTime = now; return
  end
  if j.sawCandidate then
    if frame > j.candidateFrame or (now - j.candidateTime) >= 150 then nextFn(frame); return end
  end
  if elapsed > 8000 then endErr("restart timeout " .. j.state) end
end

-- Save the original input log to a Lua table
local function saveOrigInput()
  j.origInput = {}
  for i = 0, j.recordedCount - 1 do
    j.origInput[i] = readBytes(j.tasState + 0x100 + i, 1) or 0
  end
end

-- Write a shifted input log: shift by 'off' frames
local function writeShiftedInput(off)
  for i = 0, j.recordedCount - 1 do
    local src = i - off  -- source frame in original
    local val = 0
    if src >= 0 and src < j.recordedCount then
      val = j.origInput[src] or 0
    end
    writeBytes(j.tasState + 0x100 + i, val)
  end
end

-- Analyze drift for current playback
local function analyzeDrift()
  local count = j.recordedCount or 0
  local fm = math.max(0, j.recFirstMove or 0)
  local firstInput = -1
  local firstDrift = -1
  local maxDrift = 0

  for i = fm, count - 1 do
    local b = readBytes(j.tasState + 0x100 + i, 1) or 0
    if firstInput < 0 and (b & 1) ~= 0 then firstInput = i end

    local rx, ry, rz = readCoord(j.tasCoords, i)
    local px, py, pz = readCoord(j.tasPlayCoords, i)
    local dd = dist(px, py, pz, rx, ry, rz)
    if dd > maxDrift then maxDrift = dd end
    if firstDrift < 0 and dd > j.eps then firstDrift = i end
  end

  return firstInput, firstDrift, maxDrift
end

-- Start next playback trial (or finish if all done)
local function startNextTrial()
  if j.offsetIdx > #j.offsets then
    -- All trials done, format results
    local parts = {}
    for _, r in ipairs(j.results) do
      table.insert(parts, string.format("off=%+d: fi=%d fD=%d mD=%.9f",
        r.off, r.firstInput, r.firstDrift, r.maxDrift))
    end
    endOk("RESULTS c=" .. j.recordedCount .. " fm=" .. (j.recFirstMove or 0) .. "\n" .. table.concat(parts, "\n"))
    return
  end

  local off = j.offsets[j.offsetIdx]
  j.msg = string.format("trial %d/%d off=%+d: setup", j.offsetIdx, #j.offsets, off)

  -- Zero playback coords
  fastZero(j.tasPlayCoords, j.recordedCount * 12)

  -- Write shifted input log
  writeShiftedInput(off)

  -- Reset playback state
  writeInteger(j.tasState + 0x0C, 0)
  writeInteger(j.tasState + 0x18, 0)
  writeInteger(j.tasState + 0x30, 2)
  writeInteger(j.tasState + 0x34, -1)
  writeInteger(j.tasState + 0x38, -1)
  writeInteger(j.tasState + 0x3C, -1)
  writeInteger(j.tasState + 0x40, -1)
  writeInteger(j.tasState + 0x44, -1)

  -- Movement-detection alignment
  if j.recFirstMove and j.recFirstMove > 0 then
    writeInteger(j.tasState + 0x48, 0xFFFFFFFF)
    writeInteger(j.tasState + 0x4C, j.recFirstMove)
  else
    writeInteger(j.tasState + 0x48, 0)
    writeInteger(j.tasState + 0x4C, 0)
  end

  -- Restart game for playback
  releaseAllKeys()
  sendF5()
  beginRestart("wait_play")
end

j.timer = createTimer(nil)
j.timer.Interval = 10
j.timer.OnTimer = function()
  local ok2, err2 = pcall(function()
    if j.done then return end

    if j.state == "init" then
      j.tasState = getAddressSafe("tasState") or 0
      j.tasCoords = getAddressSafe("tasCoords") or 0
      j.tasPlayCoords = getAddressSafe("tasPlayCoords") or 0
      j.replayCapture = getAddressSafe("replayCapture") or 0
      if j.tasState == 0 or j.tasCoords == 0 or j.tasPlayCoords == 0 or j.replayCapture == 0 then
        endErr("missing symbols"); return
      end
      j.postMsg = readInteger(j.tasState + 0x14) or getAddress("user32.PostMessageA")
      j.hwnd = readInteger(j.tasState + 0x10) or findWindow(nil, "Supreme Snowboarding") or findWindow("Supreme", nil)
      if not j.hwnd or j.hwnd == 0 then endErr("missing hwnd"); return end
      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)

      fastZero(j.tasState + 0x100, 40000)
      fastZero(j.tasCoords, 40000 * 12)
      fastZero(j.tasPlayCoords, 40000 * 12)
      writeInteger(j.tasState + 0x00, 0)
      writeInteger(j.tasState + 0x04, -1)
      writeInteger(j.tasState + 0x08, 0)
      writeInteger(j.tasState + 0x0C, 0)
      writeInteger(j.tasState + 0x18, 0)
      writeInteger(j.tasState + 0x30, 2)
      writeInteger(j.tasState + 0x34, -1)
      writeInteger(j.tasState + 0x38, -1)
      writeInteger(j.tasState + 0x3C, -1)
      writeInteger(j.tasState + 0x40, -1)
      writeInteger(j.tasState + 0x44, -1)
      writeInteger(j.tasState + 0x50, 0)

      releaseAllKeys()
      sendF5()
      beginRestart("wait_rec")
      j.msg = "wait rec restart"
      return
    end

    if j.state == "wait_rec" then
      tickRestart(function()
        j.downSent = false; j.upSent = false
        writeInteger(j.tasState + 0x00, 1)
        j.recordingTick = getTickCount()
        j.state = "recording"; j.msg = "recording"
      end); return
    end

    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0
      if not j.downSent and count >= j.idle then
        leftDown(); j.downSent = true; j.downFrame = count
      end
      if j.downSent and not j.upSent and count >= j.release then
        leftUp(); j.upSent = true; j.upFrame = count
      end
      if count >= j.target then
        leftUp(); releaseAllKeys()
        writeInteger(j.tasState + 0x00, 0)
        writeInteger(j.tasState + 0x18, 0)
        writeInteger(j.tasState + 0x34, -1)
        j.recordedCount = readInteger(j.tasState + 0x08) or 0

        -- Find first movement frame
        local recFirstMove = -1
        local initZ = readInteger(j.tasCoords + 8)
        for fi = 1, j.recordedCount - 1 do
          local zb = readInteger(j.tasCoords + fi * 12 + 8)
          if zb ~= initZ then recFirstMove = fi; break end
        end
        j.recFirstMove = recFirstMove

        -- Save original input log
        saveOrigInput()

        -- Start first trial
        j.offsetIdx = 1
        startNextTrial()
        return
      end
      if getTickCount() - j.recordingTick > 30000 then endErr("rec timeout c=" .. count) end
      return
    end

    if j.state == "wait_play" then
      tickRestart(function()
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x00, 2)
        j.playTick = getTickCount()
        local off = j.offsets[j.offsetIdx]
        j.state = "playing"
        j.msg = string.format("trial %d/%d off=%+d: playing", j.offsetIdx, #j.offsets, off)
      end); return
    end

    if j.state == "playing" then
      local mode = readInteger(j.tasState + 0x00) or 0
      if mode == 0 then
        -- Playback finished, analyze
        local off = j.offsets[j.offsetIdx]
        local fi, fd, md = analyzeDrift()
        table.insert(j.results, { off = off, firstInput = fi, firstDrift = fd, maxDrift = md })
        j.msg = string.format("trial %d/%d off=%+d: fD=%d mD=%.6f", j.offsetIdx, #j.offsets, off, fd, md)

        -- Restore original input log for next trial
        for i = 0, j.recordedCount - 1 do
          writeBytes(j.tasState + 0x100 + i, j.origInput[i] or 0)
        end

        -- Next trial
        j.offsetIdx = j.offsetIdx + 1
        startNextTrial()
        return
      end
      if getTickCount() - j.playTick > 30000 then endErr("play timeout") end
      return
    end
  end)
  if not ok2 then endErr(err2) end
end

return "STARTED offset probe (5 trials)"
