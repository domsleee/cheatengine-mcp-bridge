-- Idle-left probe:
-- Record: no input until frame 700, hold LEFT until 760, stop at 1000.
-- Playback and report first input frame vs first drift frame.

if _G.__tasIdleLeftProbe and _G.__tasIdleLeftProbe.timer then
  pcall(function() _G.__tasIdleLeftProbe.timer.Enabled = false end)
end

local j = {
  done = false,
  ok = false,
  state = "init",
  msg = "start",
  t0 = getTickCount(),
  target = 1000,
  idle = 700,
  release = 760,
  eps = 1e-6,
}
_G.__tasIdleLeftProbe = j

local function endErr(m)
  j.done = true
  j.ok = false
  j.msg = "ERR " .. tostring(m)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
end

local function endOk(m)
  j.done = true
  j.ok = true
  j.msg = m
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
end

local function fastZero(addr, size)
  -- Use CE's built-in memrec fill via auto-assemble trick or just writeBytes batch
  local t = {}
  for i = 1, math.min(size, 4096) do t[i] = 0 end
  local pos = 0
  while pos < size do
    local n = math.min(#t, size - pos)
    if n == #t then
      writeBytes(addr + pos, t)
    else
      local s = {}
      for i = 1, n do s[i] = 0 end
      writeBytes(addr + pos, s)
    end
    pos = pos + n
  end
end

local function readCoord(base, idx)
  local o = base + idx * 12
  return readFloat(o) or 0, readFloat(o + 4) or 0, readFloat(o + 8) or 0
end

local function dist(ax, ay, az, bx, by, bz)
  local dx = ax - bx
  local dy = ay - by
  local dz = az - bz
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function getReplayPtr()
  local p = readInteger(j.replayCapture)
  if not p or p == 0 then return 0 end
  return p
end

local function getReplayFrame()
  local rp = getReplayPtr()
  if rp == 0 then return 0 end
  return readInteger(rp + 0x14) or 0
end

local function send(msg, vk, lp)
  executeCodeEx(0, nil, j.postMsg, j.hwnd, msg, vk, lp)
end

local function leftDown()
  send(0x100, 0x25, 0x014B0001)
end

local function leftUp()
  send(0x101, 0x25, 0xC14B0001)
end

local function sendF5()
  send(0x100, 0x74, 0x003F0001)
  -- F5 up sent from timer after delay (no sleep here)
end

local function releaseAllKeys()
  send(0x101, 0x25, 0xC14B0001)
  send(0x101, 0x27, 0xC14D0001)
  send(0x101, 0x26, 0xC1480001)
  send(0x101, 0x28, 0xC1500001)
  send(0x101, 0xA2, 0xC01D0001)
  send(0x101, 0x11, 0xC01D0001)
  send(0x101, 0x10, 0xC02A0001)
  send(0x101, 0xA0, 0xC02A0001)
end

local function beginRestart(nextState)
  j.oldReplayPtr = getReplayPtr()
  j.oldFrame = getReplayFrame()
  j.sawCandidate = false
  j.candidateFrame = 0
  j.candidateTime = 0
  j.restartTick = getTickCount()
  j.state = nextState
end

local function tickRestart(nextFn)
  local now = getTickCount()
  local elapsed = now - j.restartTick
  local rp = getReplayPtr()
  local frame = getReplayFrame()

  local ptrRestart = (rp ~= 0 and (j.oldReplayPtr == 0 or rp ~= j.oldReplayPtr))
  local frameReset = (j.oldFrame > 0 and frame + 40 < j.oldFrame)
  local early = (frame >= 0 and frame < 120)
  local ptrSeen = (rp ~= 0)
  local settled = (elapsed >= 900 and early and ptrSeen)
  local forced = (elapsed >= 2200 and (early or ptrSeen))
  local hit = (ptrRestart and early) or frameReset or settled or forced

  if hit and not j.sawCandidate then
    j.sawCandidate = true
    j.candidateFrame = frame
    j.candidateTime = now
    return
  end

  if j.sawCandidate then
    if frame > j.candidateFrame or (now - j.candidateTime) >= 150 then
      nextFn(frame)
      return
    end
  end

  if elapsed > 8000 then
    endErr("restart timeout state=" .. tostring(j.state) .. " frame=" .. tostring(frame))
  end
end

local function sampleUi()
  local now = getTickCount()
  if now - (j.lastUiSample or 0) < 50 then return end
  j.lastUiSample = now

  local count = readInteger(j.tasState + 0x08) or 0
  local idx = readInteger(j.tasState + 0x0C) or 0
  local pub = readInteger(j.tasState + 0x3C) or -1
  if pub == idx and idx >= 0 and idx < count then
    local rx, ry, rz = readCoord(j.tasCoords, idx)
    local px, py, pz = readCoord(j.tasPlayCoords, idx)
    local dd = dist(px, py, pz, rx, ry, rz)
    if dd > (j.maxUi or 0) then j.maxUi = dd end
    if (j.firstUi or -1) < 0 and dd > j.eps then j.firstUi = idx end
  end
end

j.timer = createTimer(nil)
j.timer.Interval = 10
j.timer.OnTimer = function()
  local ok, err = pcall(function()
    if j.done then return end

    if j.state == "init" then
      j.tasState = getAddressSafe("tasState") or 0
      j.tasCoords = getAddressSafe("tasCoords") or 0
      j.tasPlayCoords = getAddressSafe("tasPlayCoords") or 0
      j.replayCapture = getAddressSafe("replayCapture") or 0
      if j.tasState == 0 or j.tasCoords == 0 or j.tasPlayCoords == 0 or j.replayCapture == 0 then
        endErr("missing symbols")
        return
      end

      j.postMsg = readInteger(j.tasState + 0x14) or getAddress("user32.PostMessageA")
      j.hwnd = readInteger(j.tasState + 0x10) or findWindow(nil, "Supreme Snowboarding") or findWindow("Supreme", nil)
      if not j.hwnd or j.hwnd == 0 then
        endErr("missing hwnd")
        return
      end

      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)

      -- Input log is overwritten during recording; no need to pre-zero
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

      -- Queue key releases + F5 to send one per timer tick (avoid blocking)
      j.sendQueue = {
        {0x101, 0x25, 0xC14B0001}, {0x101, 0x27, 0xC14D0001},
        {0x101, 0x26, 0xC1480001}, {0x101, 0x28, 0xC1500001},
        {0x101, 0xA2, 0xC01D0001}, {0x101, 0x11, 0xC01D0001},
        {0x101, 0x10, 0xC02A0001}, {0x101, 0xA0, 0xC02A0001},
        {0x100, 0x74, 0x003F0001},  -- F5 down
      }
      j.sendIdx = 1
      j.state = "send_queue"
      j.msg = "sending keys"
      return
    end

    if j.state == "send_queue" then
      if j.sendIdx <= #j.sendQueue then
        local m = j.sendQueue[j.sendIdx]
        send(m[1], m[2], m[3])
        j.sendIdx = j.sendIdx + 1
      else
        -- All sent, wait for F5 up
        j.f5Tick = getTickCount()
        j.state = "wait_f5up_rec"
        j.msg = "wait f5 up"
      end
      return
    end

    if j.state == "wait_f5up_rec" then
      if getTickCount() - j.f5Tick >= 80 then
        send(0x101, 0x74, 0xC03F0001)
        beginRestart("wait_rec")
        j.msg = "wait rec restart"
      end
      return
    end

    if j.state == "wait_rec" then
      tickRestart(function(_frame)
        j.downSent = false
        j.upSent = false
        writeInteger(j.tasState + 0x00, 1)
        j.recordingTick = getTickCount()
        j.state = "recording"
        j.msg = "recording"
      end)
      return
    end

    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0
      if (not j.downSent) and count >= j.idle then
        leftDown()
        j.downSent = true
        j.downFrame = count
      end
      if j.downSent and (not j.upSent) and count >= j.release then
        leftUp()
        j.upSent = true
        j.upFrame = count
      end

      if count >= j.target then
        leftUp()
        releaseAllKeys()
        writeInteger(j.tasState + 0x00, 0)
        writeInteger(j.tasState + 0x18, 0)
        writeInteger(j.tasState + 0x34, -1)
        j.recordedCount = readInteger(j.tasState + 0x08) or 0

        writeInteger(j.tasState + 0x0C, 0)
        writeInteger(j.tasState + 0x18, 0)
        writeInteger(j.tasState + 0x30, 2)
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x38, -1)
        writeInteger(j.tasState + 0x3C, -1)
        writeInteger(j.tasState + 0x40, -1)
        writeInteger(j.tasState + 0x44, -1)

        -- Movement-detection alignment: find first frame where Z changes
        local recFirstMove = -1
        local initZ = readInteger(j.tasCoords + 8)  -- Z bits of frame 0
        for fi = 1, j.recordedCount - 1 do
          local zb = readInteger(j.tasCoords + fi * 12 + 8)
          if zb ~= initZ then recFirstMove = fi; break end
        end
        if recFirstMove > 0 then
          writeInteger(j.tasState + 0x48, 0xFFFFFFFF)  -- self-capture mode
          writeInteger(j.tasState + 0x4C, recFirstMove)
        else
          writeInteger(j.tasState + 0x48, 0)
          writeInteger(j.tasState + 0x4C, 0)
        end
        j.recFirstMove = recFirstMove

        releaseAllKeys()
        sendF5()
        j.f5Tick = getTickCount()
        j.state = "wait_f5up_play"
        j.msg = "wait f5 up (play)"
        return
      end

      if getTickCount() - j.recordingTick > 30000 then
        endErr("record timeout count=" .. tostring(count))
      end
      return
    end

    if j.state == "wait_f5up_play" then
      if getTickCount() - j.f5Tick >= 80 then
        send(0x101, 0x74, 0xC03F0001)
        beginRestart("wait_play")
        j.msg = "wait play restart"
      end
      return
    end

    if j.state == "wait_play" then
      tickRestart(function(_frame)
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x00, 2)
        j.playTick = getTickCount()
        j.lastUiSample = 0
        j.firstUi = -1
        j.maxUi = 0
        j.state = "playing"
        j.msg = "playing"
      end)
      return
    end

    if j.state == "playing" then
      sampleUi()
      local mode = readInteger(j.tasState + 0x00) or 0
      if mode == 0 then
        j.state = "analyze"
        j.msg = "analyze"
        return
      end
      if getTickCount() - j.playTick > 30000 then
        endErr("play timeout")
      end
      return
    end

    if j.state == "analyze" then
      local count = readInteger(j.tasState + 0x08) or j.recordedCount or 0
      local fm = math.max(0, j.recFirstMove or 0)  -- skip pre-latch frames
      local firstInput = -1
      local firstTruth = -1
      local maxTruth = 0
      local preMaxTruth = 0

      for i = fm, count - 1 do
        local b = readBytes(j.tasState + 0x100 + i, 1) or 0
        if firstInput < 0 and (b & 1) ~= 0 then firstInput = i end

        local rx, ry, rz = readCoord(j.tasCoords, i)
        local px, py, pz = readCoord(j.tasPlayCoords, i)
        local dd = dist(px, py, pz, rx, ry, rz)
        if dd > maxTruth then maxTruth = dd end
        if firstTruth < 0 and dd > j.eps then firstTruth = i end
      end

      if firstInput > 0 then
        for i = fm, firstInput - 1 do
          local rx, ry, rz = readCoord(j.tasCoords, i)
          local px, py, pz = readCoord(j.tasPlayCoords, i)
          local dd = dist(px, py, pz, rx, ry, rz)
          if dd > preMaxTruth then preMaxTruth = dd end
        end
      end

      endOk(string.format(
        "OK c=%d fm=%d fi=%d downAt=%d upAt=%d fDrift=%d mDrift=%.9f preMax=%.9f",
        count,
        fm,
        firstInput,
        j.downFrame or -1,
        j.upFrame or -1,
        firstTruth,
        maxTruth,
        preMaxTruth
      ))
      return
    end
  end)

  if not ok then
    endErr(err)
  end
end

return "STARTED idle-left probe"
