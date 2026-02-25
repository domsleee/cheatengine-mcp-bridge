-- Hardware-key probe (uses CE keyDown/keyUp, not PostMessage for steering).
-- Records a short L/N/R/N/L/N/R/N steering pattern, then plays back and
-- reports drift metrics.
--
-- Optional globals before dofile():
--   __tasHwRecSource   (default 0)
--   __tasHwPlaySource  (default = rec source)
--   __tasHwInjectMode  (default 2)
--   __tasHwTargetCount (default 900)

if _G.__tasHwProbe and _G.__tasHwProbe.timer then
  pcall(function() _G.__tasHwProbe.timer.Enabled = false end)
  pcall(function() _G.__tasHwProbe.timer.destroy() end)
end

local VK = {
  LEFT = 0x25,
  RIGHT = 0x27,
  UP = 0x26,
  DOWN = 0x28,
  CTRL = 0x11,
  LCTRL = 0xA2,
  SHIFT = 0x10,
  LSHIFT = 0xA0,
  F5 = 0x74
}

local j = {
  done = false,
  ok = false,
  state = "init",
  msg = "start",
  t0 = getTickCount(),
  eps = 1e-6,
  target = tonumber(_G.__tasHwTargetCount) or 900,
  recSource = tonumber(_G.__tasHwRecSource) or 0,
  playSource = tonumber(_G.__tasHwPlaySource),
  injectMode = tonumber(_G.__tasHwInjectMode) or 2,
  edges = {
    {352, VK.LEFT, true},
    {408, VK.LEFT, false},
    {471, VK.RIGHT, true},
    {519, VK.RIGHT, false},
    {580, VK.LEFT, true},
    {628, VK.LEFT, false},
    {683, VK.RIGHT, true},
    {726, VK.RIGHT, false},
  },
  edgePos = 1,
  edgeApplied = {},
}
if not j.playSource then j.playSource = j.recSource end
_G.__tasHwProbe = j

local function endErr(m)
  j.done = true
  j.ok = false
  j.msg = "ERR " .. tostring(m)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  keyUp(VK.LEFT); keyUp(VK.RIGHT); keyUp(VK.UP); keyUp(VK.DOWN)
  keyUp(VK.CTRL); keyUp(VK.LCTRL); keyUp(VK.SHIFT); keyUp(VK.LSHIFT)
end

local function endOk(m)
  j.done = true
  j.ok = true
  j.msg = m
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  keyUp(VK.LEFT); keyUp(VK.RIGHT); keyUp(VK.UP); keyUp(VK.DOWN)
  keyUp(VK.CTRL); keyUp(VK.LCTRL); keyUp(VK.SHIFT); keyUp(VK.LSHIFT)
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

local function sign(v)
  if v > 0 then return 1 end
  if v < 0 then return -1 end
  return 0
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

local function sendF5()
  send(0x100, VK.F5, 0x003F0001)
end

local function forceFocus()
  if j.setFg and j.hwnd and j.hwnd ~= 0 then
    pcall(function()
      executeCodeEx(0, nil, j.setFg, j.hwnd)
    end)
  end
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
    endErr("restart timeout state=" .. tostring(j.state))
  end
end

local function resetStateForRecord()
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
  writeInteger(j.tasState + 0x48, 0)
  writeInteger(j.tasState + 0x4C, 0)
  writeInteger(j.tasState + 0xD4, 0)
  writeInteger(j.tasState + 0x5C, j.recSource)
  writeInteger(j.tasState + 0x60, 0)
  writeInteger(j.tasState + 0x64, 0)
  writeInteger(j.tasState + 0x68, 0)
  writeInteger(j.tasState + 0x6C, 0)
  writeInteger(j.tasState + 0x70, -1)
  writeInteger(j.tasState + 0x74, 0)
  writeInteger(j.tasState + 0x78, 0)
  writeInteger(j.tasState + 0x94, 0)
  writeInteger(j.tasState + 0x98, 0)
  writeInteger(j.tasState + 0x9C, -1)
  writeInteger(j.tasState + 0xA0, 0)
  writeInteger(j.tasState + 0xA4, 0)
  writeInteger(j.tasState + 0xA8, 0)
  writeInteger(j.tasState + 0xAC, 0)
  writeInteger(j.tasState + 0xB0, 0)
  writeInteger(j.tasState + 0xB4, 0)
end

local function resetStateForPlayback(recFirstMove)
  writeInteger(j.tasState + 0x0C, 0)
  writeInteger(j.tasState + 0x18, 0)
  writeInteger(j.tasState + 0x30, j.injectMode)
  writeInteger(j.tasState + 0x34, -1)
  writeInteger(j.tasState + 0x38, -1)
  writeInteger(j.tasState + 0x3C, -1)
  writeInteger(j.tasState + 0x40, -1)
  writeInteger(j.tasState + 0x44, -1)
  writeInteger(j.tasState + 0x5C, j.playSource)
  writeInteger(j.tasState + 0x68, 0)
  writeInteger(j.tasState + 0x78, 0)
  writeInteger(j.tasState + 0x94, 0)
  writeInteger(j.tasState + 0x98, 0)
  writeInteger(j.tasState + 0x9C, -1)
  writeInteger(j.tasState + 0xA0, 0)
  writeInteger(j.tasState + 0xA4, 0)
  writeInteger(j.tasState + 0xA8, 0)
  writeInteger(j.tasState + 0xAC, 0)
  writeInteger(j.tasState + 0xB0, 0)
  writeInteger(j.tasState + 0xB4, 0)
  if recFirstMove and recFirstMove > 0 then
    writeInteger(j.tasState + 0x48, 0xFFFFFFFF)
    writeInteger(j.tasState + 0x4C, recFirstMove)
  else
    writeInteger(j.tasState + 0x48, 0)
    writeInteger(j.tasState + 0x4C, 0)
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
      j.setFg = getAddressSafe("user32.SetForegroundWindow") or 0
      j.hwnd = readInteger(j.tasState + 0x10) or findWindow(nil, "Supreme Snowboarding") or findWindow("Supreme", nil)
      if not j.hwnd or j.hwnd == 0 then
        endErr("missing hwnd")
        return
      end

      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)
      resetStateForRecord()

      keyUp(VK.LEFT); keyUp(VK.RIGHT); keyUp(VK.UP); keyUp(VK.DOWN)
      keyUp(VK.CTRL); keyUp(VK.LCTRL); keyUp(VK.SHIFT); keyUp(VK.LSHIFT)
      forceFocus()
      sendF5()
      j.f5Tick = getTickCount()
      j.state = "wait_f5up_rec"
      j.msg = "wait f5 up (rec)"
      return
    end

    if j.state == "wait_f5up_rec" then
      if getTickCount() - j.f5Tick >= 80 then
        send(0x101, VK.F5, 0xC03F0001)
        beginRestart("wait_rec")
        j.msg = "wait rec restart"
      end
      return
    end

    if j.state == "wait_rec" then
      tickRestart(function()
        j.edgePos = 1
        j.edgeApplied = {}
        forceFocus()
        writeInteger(j.tasState + 0x00, 1)
        j.recordingTick = getTickCount()
        j.state = "recording"
        j.msg = "recording"
      end)
      return
    end

    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0
      while j.edgePos <= #j.edges and count >= j.edges[j.edgePos][1] do
        local e = j.edges[j.edgePos]
        local vk = e[2]
        local down = e[3]
        if down then keyDown(vk) else keyUp(vk) end
        j.edgeApplied[#j.edgeApplied + 1] = string.format("%d:%s%s", count, (vk == VK.LEFT) and "L" or "R", down and "d" or "u")
        j.edgePos = j.edgePos + 1
      end

      if count >= j.target then
        keyUp(VK.LEFT); keyUp(VK.RIGHT)
        writeInteger(j.tasState + 0x00, 0)
        writeInteger(j.tasState + 0x18, 0)
        writeInteger(j.tasState + 0x34, -1)
        j.recordedCount = readInteger(j.tasState + 0x08) or 0

        local recFirstMove = -1
        local initZ = readInteger(j.tasCoords + 8)
        for fi = 1, j.recordedCount - 1 do
          local zb = readInteger(j.tasCoords + fi * 12 + 8)
          if zb ~= initZ then
            recFirstMove = fi
            break
          end
        end
        j.recFirstMove = recFirstMove
        resetStateForPlayback(recFirstMove)

        forceFocus()
        sendF5()
        j.f5Tick = getTickCount()
        j.state = "wait_f5up_play"
        j.msg = "wait f5 up (play)"
        return
      end

      if getTickCount() - j.recordingTick > 35000 then
        endErr("record timeout count=" .. tostring(count))
      end
      return
    end

    if j.state == "wait_f5up_play" then
      if getTickCount() - j.f5Tick >= 80 then
        send(0x101, VK.F5, 0xC03F0001)
        beginRestart("wait_play")
        j.msg = "wait play restart"
      end
      return
    end

    if j.state == "wait_play" then
      tickRestart(function()
        forceFocus()
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x00, 2)
        j.playTick = getTickCount()
        j.state = "playing"
        j.msg = "playing"
      end)
      return
    end

    if j.state == "playing" then
      local mode = readInteger(j.tasState + 0x00) or 0
      if mode == 0 then
        j.state = "analyze"
        j.msg = "analyze"
        return
      end
      if getTickCount() - j.playTick > 35000 then
        endErr("play timeout")
      end
      return
    end

    if j.state == "analyze" then
      local count = readInteger(j.tasState + 0x08) or j.recordedCount or 0
      local fm = math.max(0, j.recFirstMove or 0)
      local firstInput = -1
      local transitions = 0
      local prev = 0
      local firstDrift = -1
      local maxDrift = 0
      local maxFrame = -1

      for i = 0, count - 1 do
        local b = readBytes(j.tasState + 0x100 + i, 1) or 0
        if firstInput < 0 and b ~= 0 then firstInput = i end
        if b ~= prev then
          transitions = transitions + 1
          prev = b
        end
      end

      for i = fm, count - 1 do
        local rx, ry, rz = readCoord(j.tasCoords, i)
        local px, py, pz = readCoord(j.tasPlayCoords, i)
        local d = dist(px, py, pz, rx, ry, rz)
        if firstDrift < 0 and d > j.eps then firstDrift = i end
        if d > maxDrift then
          maxDrift = d
          maxFrame = i
        end
      end

      local diagPump = readInteger(j.tasState + 0xA0) or 0
      local diagWm = readInteger(j.tasState + 0xA4) or 0
      local evCount = readInteger(j.tasState + 0x64) or 0
      local evMiss = readInteger(j.tasState + 0x78) or 0

      if firstInput < 0 or transitions <= 0 then
        endErr(string.format(
          "no input effect recorded (firstInput=%d transitions=%d)",
          firstInput, transitions
        ))
        return
      end

      -- Turn-response gate: synthetic run only passes if steering windows
      -- produce measurable left/right X response in both record and playback.
      local turnWindows = {}
      for idx = 1, #j.edges do
        local e = j.edges[idx]
        if e[3] == true and (e[2] == VK.LEFT or e[2] == VK.RIGHT) then
          local side = (e[2] == VK.LEFT) and "L" or "R"
          local stop = nil
          for jdx = idx + 1, #j.edges do
            local u = j.edges[jdx]
            if u[2] == e[2] and u[3] == false then
              stop = u[1]
              break
            end
          end
          if stop then
            turnWindows[#turnWindows + 1] = { side = side, s = e[1], e = stop }
          end
        end
      end

      local MIN_TURN_DX_REC = 0.03
      local MIN_TURN_DX_PLAY = 0.02
      local leftSign = 0
      local turnSummary = {}
      local okTurn = true
      local turnFail = "unknown"

      if #turnWindows == 0 then
        okTurn = false
        turnFail = "no turn windows"
      else
        for _, tw in ipairs(turnWindows) do
          local s = math.max(0, tw.s)
          local e = math.min(count - 1, tw.e)
          if e <= s then
            okTurn = false
            turnFail = string.format("invalid window %s %d..%d", tw.side, tw.s, tw.e)
            break
          end

          local rx0 = readFloat(j.tasCoords + s * 12) or 0
          local rx1 = readFloat(j.tasCoords + e * 12) or 0
          local px0 = readFloat(j.tasPlayCoords + s * 12) or 0
          local px1 = readFloat(j.tasPlayCoords + e * 12) or 0
          local recDx = rx1 - rx0
          local playDx = px1 - px0
          local recAbs = math.abs(recDx)
          local playAbs = math.abs(playDx)
          local recS = sign(recDx)
          local playS = sign(playDx)

          if recAbs < MIN_TURN_DX_REC then
            okTurn = false
            turnFail = string.format("weak rec turn %s dx=%.5f", tw.side, recDx)
            break
          end
          if playAbs < MIN_TURN_DX_PLAY then
            okTurn = false
            turnFail = string.format("weak play turn %s dx=%.5f", tw.side, playDx)
            break
          end
          if playS == 0 or playS ~= recS then
            okTurn = false
            turnFail = string.format(
              "play turn sign mismatch %s rec=%.5f play=%.5f",
              tw.side, recDx, playDx
            )
            break
          end

          if tw.side == "L" then
            if leftSign == 0 then
              leftSign = recS
            elseif recS ~= leftSign then
              okTurn = false
              turnFail = string.format("left sign inconsistency dx=%.5f", recDx)
              break
            end
          else
            if leftSign ~= 0 and recS == leftSign then
              okTurn = false
              turnFail = string.format("right sign not opposite dx=%.5f", recDx)
              break
            end
          end

          turnSummary[#turnSummary + 1] = string.format(
            "%s[%d..%d] recDx=%.4f playDx=%.4f",
            tw.side, s, e, recDx, playDx
          )
        end
      end

      if not okTurn then
        endErr(string.format("no turn response: %s", turnFail))
        return
      end

      endOk(string.format(
        "OK recSrc=%d playSrc=%d inj=%d count=%d firstMove=%d firstInput=%d transitions=%d firstDrift=%d maxDrift=%.9f at=%d events=%d evMiss=%d pump=%d wm=%d turns=%s edges=%s",
        j.recSource, j.playSource, j.injectMode, count, fm, firstInput, transitions,
        firstDrift, maxDrift, maxFrame, evCount, evMiss, diagPump, diagWm,
        table.concat(turnSummary, ";"),
        table.concat(j.edgeApplied, ",")
      ))
      return
    end
  end)
  if not ok then
    endErr(err)
  end
end

return "STARTED hw-left probe"
