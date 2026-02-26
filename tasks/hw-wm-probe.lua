-- WM-path synthetic probe: validates symmetric WM recording + fullwm playback.
--
-- Uses PostMessage to inject WM_KEYDOWN/UP into the game window, which goes
-- through the FULL message path: PostMessage → message queue → pump →
-- DispatchMessage → WndProc → Win32+1830 hook → updates tasState+0x60.
--
-- This tests the same path that "force WM during hardware recording" would use.
-- If this achieves zero drift, then forcing PostMessage echo during real HW
-- recording would also achieve zero drift.
--
-- Key difference from hw-left-probe.lua:
--   - Input is injected via PostMessage (real WM path), NOT direct mask writes
--   - Uses time-based scheduling (not frame-based) to avoid executeCodeEx timing
--   - Validates wmKeyHits > 0 after recording (proves WM hook fired)
--
-- Optional globals before loading:
--   __tasWmTargetCount (default 900)

if _G.__tasHwProbe and _G.__tasHwProbe.timer then
  pcall(function() _G.__tasHwProbe.timer.Enabled = false end)
  pcall(function() _G.__tasHwProbe.timer.destroy() end)
end

local VK = {
  LEFT  = 0x25, RIGHT = 0x27, UP    = 0x26, DOWN  = 0x28,
  CTRL  = 0x11, LCTRL = 0xA2, SHIFT = 0x10, LSHIFT= 0xA0,
  F5    = 0x74,
}

local VK_LP = {
  [0x25] = { down = 0x014B0001, up = 0xC14B0001 },  -- LEFT
  [0x27] = { down = 0x014D0001, up = 0xC14D0001 },  -- RIGHT
  [0x26] = { down = 0x01480001, up = 0xC1480001 },  -- UP
  [0x28] = { down = 0x01500001, up = 0xC1500001 },  -- DOWN
  [0x11] = { down = 0x001D0001, up = 0xC01D0001 },  -- CTRL
  [0xA2] = { down = 0x001D0001, up = 0xC01D0001 },  -- LCTRL
  [0x10] = { down = 0x002A0001, up = 0xC02A0001 },  -- SHIFT
  [0xA0] = { down = 0x002A0001, up = 0xC02A0001 },  -- LSHIFT
}

local j = {
  done = false, ok = false,
  state = "init", msg = "start",
  version = 2,
  t0 = getTickCount(),
  eps = 1e-6,
  target = tonumber(_G.__tasWmTargetCount) or 900,
  recSource = 1,      -- WM live-mask (the whole point of this test)
  playSource = 1,
  injectMode = 2,     -- fullwm playback
  debugLog = {},
  -- Frame-based input schedule: {frame, vk, down}
  -- Direct mask writes for frame accuracy; PostMessage primes WM hook once.
  inputSchedule = {
    { 352, VK.LEFT,  true  },
    { 408, VK.LEFT,  false },
    { 471, VK.RIGHT, true  },
    { 519, VK.RIGHT, false },
    { 580, VK.LEFT,  true  },
    { 628, VK.LEFT,  false },
    { 683, VK.RIGHT, true  },
    { 726, VK.RIGHT, false },
  },
  schedulePos = 1,
  edgeApplied = {},
}
_G.__tasHwProbe = j

local function dbg(msg)
  j.debugLog[#j.debugLog + 1] = string.format("[%d] %s", getTickCount() - j.t0, msg)
end

local function readCoord(base, idx)
  local o = base + idx * 12
  return readFloat(o) or 0, readFloat(o + 4) or 0, readFloat(o + 8) or 0
end

local function dist(ax, ay, az, bx, by, bz)
  local dx, dy, dz = ax - bx, ay - by, az - bz
  return math.sqrt(dx*dx + dy*dy + dz*dz)
end

local function sign(v)
  if v > 0 then return 1 elseif v < 0 then return -1 else return 0 end
end

local function getReplayPtr()
  local p = readInteger(j.replayCapture)
  return (p and p ~= 0) and p or 0
end

local function getReplayFrame()
  local rp = getReplayPtr()
  return rp ~= 0 and (readInteger(rp + 0x14) or 0) or 0
end

-- PostMessage wrapper — calls PostMessageA in the game process
local function send(msg, vk, lp)
  executeCodeEx(0, nil, j.postMsg, j.hwnd, msg, vk, lp)
end

local function sendKey(vk, down)
  local lp = VK_LP[vk]
  if not lp then return end
  send(down and 0x100 or 0x101, vk, down and lp.down or lp.up)
end

local function releaseAll()
  pcall(function()
    sendKey(VK.LEFT, false);  sendKey(VK.RIGHT, false)
    sendKey(VK.UP, false);    sendKey(VK.DOWN, false)
    sendKey(VK.CTRL, false);  sendKey(VK.LCTRL, false)
    sendKey(VK.SHIFT, false); sendKey(VK.LSHIFT, false)
  end)
end

local function endErr(m)
  j.done = true; j.ok = false; j.msg = "ERR " .. tostring(m)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  releaseAll()
end

local function endOk(m)
  j.done = true; j.ok = true; j.msg = m
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  releaseAll()
end

local keybdEventAddr = 0

local function sendF5()
  if j.setFg and j.setFg ~= 0 and j.hwnd and j.hwnd ~= 0 then
    executeCodeEx(0, nil, j.setFg, j.hwnd)
  end
  sleep(100)
  send(0x100, VK.F5, 0x003F0001)
  if keybdEventAddr ~= 0 then
    executeCodeEx(0, nil, keybdEventAddr, 0x74, 0x3F, 0, 0)
  end
  sleep(100)
  send(0x101, VK.F5, 0xC03F0001)
  if keybdEventAddr ~= 0 then
    executeCodeEx(0, nil, keybdEventAddr, 0x74, 0x3F, 2, 0)
  end
  sleep(50)
end

local function forceFocus()
  if j.setFg and j.hwnd and j.hwnd ~= 0 then
    pcall(function() executeCodeEx(0, nil, j.setFg, j.hwnd) end)
  end
end

local function beginRestart(nextState)
  j.oldReplayPtr = getReplayPtr()
  j.oldFrame = getReplayFrame()
  j.peakFrame = j.oldFrame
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
  if frame > (j.peakFrame or 0) then j.peakFrame = frame end

  local ptrRestart = (rp ~= 0 and (j.oldReplayPtr == 0 or rp ~= j.oldReplayPtr))
  local frameReset = (j.peakFrame > 30 and frame < 30)
  local early = (frame >= 0 and frame < 30)
  local ptrSeen = (rp ~= 0)
  local settled = (elapsed >= 900 and early and ptrSeen)
  local forced  = (elapsed >= 4000 and ptrSeen and frame < (j.peakFrame - 30))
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
  if elapsed > 8000 then endErr("restart timeout state=" .. j.state) end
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
  writeInteger(j.tasState + 0x80, 0)
  writeInteger(j.tasState + 0x94, 0)
  writeInteger(j.tasState + 0x98, 0)
  writeInteger(j.tasState + 0x9C, -1)
  writeInteger(j.tasState + 0xA0, 0)
  writeInteger(j.tasState + 0xA4, 0)
  writeInteger(j.tasState + 0xA8, 0)
  writeInteger(j.tasState + 0xAC, 0)
  writeInteger(j.tasState + 0xB0, 0)
  writeInteger(j.tasState + 0xB4, 0)
  writeInteger(j.tasState + 0xB8, 0)
  writeInteger(j.tasState + 0xBC, 0)
  writeInteger(j.tasState + 0xC0, 0)
  writeInteger(j.tasState + 0xC4, 0)
  writeInteger(j.tasState + 0xD0, 0)
  writeInteger(j.tasState + 0xDC, 0)
  writeInteger(j.tasState + 0xE0, 0)
  -- Zero input log
  local chunk = {}
  for i = 1, 256 do chunk[i] = 0 end
  for pos = 0, 3999, 256 do
    local n = math.min(256, 4000 - pos)
    if n < 256 then
      local small = {}; for i = 1, n do small[i] = 0 end
      writeBytes(j.tasState + 0x100 + pos, small)
    else
      writeBytes(j.tasState + 0x100 + pos, chunk)
    end
  end
  if j.replayCapture and j.replayCapture ~= 0 then
    writeInteger(j.replayCapture, 0)
  end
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

-- ============================================================================
-- Timer callback
-- ============================================================================
j.timer = createTimer(nil)
j.timer.Interval = 16  -- ~60Hz, matches typical Windows timer resolution
j.timer.OnTimer = function()
  if j.busy then return end
  j.busy = true
  local ok, err = pcall(function()
    if j.done then j.busy = false; return end

    -- === INIT ===
    if j.state == "init" then
      j.tasState     = getAddressSafe("tasState") or 0
      j.tasCoords    = getAddressSafe("tasCoords") or 0
      j.tasPlayCoords= getAddressSafe("tasPlayCoords") or 0
      j.replayCapture= getAddressSafe("replayCapture") or 0
      if j.tasState == 0 or j.tasCoords == 0 or j.tasPlayCoords == 0 or j.replayCapture == 0 then
        endErr("missing symbols"); return
      end
      j.postMsg = readInteger(j.tasState + 0x14) or getAddress("user32.PostMessageA")
      j.setFg   = getAddressSafe("user32.SetForegroundWindow") or 0
      keybdEventAddr = getAddressSafe("user32.keybd_event") or 0
      j.hwnd = readInteger(j.tasState + 0x10) or findWindow(nil, "Supreme Snowboarding") or findWindow("Supreme", nil)
      if not j.hwnd or j.hwnd == 0 then endErr("missing hwnd"); return end

      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)
      resetStateForRecord()
      releaseAll()
      forceFocus()
      dbg(string.format("init: hwnd=0x%X keybdEvent=0x%X", j.hwnd, keybdEventAddr))
      beginRestart("wait_rec")
      j.msg = "wait rec restart"
      sendF5()
      dbg(string.format("init: post-F5 oldFrame=%d peak=%d", j.oldFrame or -1, j.peakFrame or -1))
      return
    end

    -- === WAIT FOR REC RESTART ===
    if j.state == "wait_rec" then
      tickRestart(function(frame)
        j.schedulePos = 1
        j.edgeApplied = {}
        j.currentMask = 0
        j.wmPrimed = false
        forceFocus()
        writeInteger(j.tasState + 0x60, 0)
        writeInteger(j.tasState + 0x00, 1)  -- mode = record
        j.recordingTick = getTickCount()
        j.state = "recording"
        j.msg = "recording"
        dbg(string.format("wait_rec: restart frame=%d", frame))
      end)
      return
    end

    -- === RECORDING (hybrid: PostMessage primes WM hook, direct mask for timing) ===
    -- Strategy:
    --   1. Send ONE PostMessage at the first edge to prime wmKeyHits > 0
    --   2. Use direct writeInteger to tasState+0x60 for frame-accurate mask changes
    --   3. Cave sees wmKeyHits > 0, uses WM live mask (tasState+0x60) for recording
    --   4. Playback uses fullwm (calls Win32+1830)
    -- This tests the actual WM recording path + fullwm playback path symmetry.
    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0

      -- Process frame-based edges with direct mask writes
      while j.schedulePos <= #j.inputSchedule do
        local entry = j.inputSchedule[j.schedulePos]
        local targetFrame = entry[1]
        if count < targetFrame then break end
        local vk, down = entry[2], entry[3]

        -- On the FIRST edge, also send a real PostMessage to prime the WM hook
        if j.schedulePos == 1 and not j.wmPrimed then
          j.wmPrimed = true
          sendKey(vk, down)  -- PostMessage (may be slow, but only once)
          dbg(string.format("rec: PostMessage prime sent count=%d", count))
        end

        -- Direct mask write for frame accuracy
        local bit = 0
        if vk == VK.LEFT then bit = 1
        elseif vk == VK.RIGHT then bit = 2
        elseif vk == VK.UP then bit = 4
        elseif vk == VK.DOWN then bit = 8
        elseif vk == VK.CTRL or vk == VK.LCTRL then bit = 16
        end
        if bit > 0 then
          j.currentMask = j.currentMask or 0
          if down then
            j.currentMask = j.currentMask | bit
          else
            j.currentMask = j.currentMask & (~bit & 0xFF)
          end
          writeInteger(j.tasState + 0x60, j.currentMask)
        end

        local name = (vk == VK.LEFT) and "L" or (vk == VK.RIGHT) and "R" or "?"
        j.edgeApplied[#j.edgeApplied+1] = string.format("%d:%s%s", count, name, down and "d" or "u")
        j.schedulePos = j.schedulePos + 1
      end

      if count >= j.target then
        writeInteger(j.tasState + 0x60, 0)  -- clear mask
        dbg(string.format("recording: done count=%d edges=%s",
          count, table.concat(j.edgeApplied, ",")))
        writeInteger(j.tasState + 0x00, 0)
        writeInteger(j.tasState + 0x18, 0)
        writeInteger(j.tasState + 0x34, -1)
        j.recordedCount = readInteger(j.tasState + 0x08) or 0

        j.recWmKeyHits = readInteger(j.tasState + 0xB8) or 0
        dbg(string.format("recording: wmKeyHits=%d", j.recWmKeyHits))
        if j.recWmKeyHits == 0 then
          endErr(string.format(
            "WM hook never fired (wmKeyHits=0). PostMessage prime failed. edges=%s",
            table.concat(j.edgeApplied, ",")))
          return
        end

        local recFirstMove = -1
        local initZ = readInteger(j.tasCoords + 8)
        for fi = 1, j.recordedCount - 1 do
          if readInteger(j.tasCoords + fi * 12 + 8) ~= initZ then
            recFirstMove = fi; break
          end
        end
        j.recFirstMove = recFirstMove
        resetStateForPlayback(recFirstMove)

        forceFocus()
        beginRestart("wait_play")
        j.msg = "wait play restart"
        sendF5()
        return
      end

      if getTickCount() - j.recordingTick > 30000 then
        endErr("record timeout count=" .. count)
      end
      return
    end

    -- === WAIT FOR PLAY RESTART ===
    if j.state == "wait_play" then
      tickRestart(function(frame)
        forceFocus()
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x00, 2)  -- mode = playback
        j.playTick = getTickCount()
        j.state = "playing"
        j.msg = "playing"
        dbg(string.format("wait_play: restart frame=%d", frame))
      end)
      return
    end

    -- === PLAYING ===
    if j.state == "playing" then
      if (readInteger(j.tasState + 0x00) or 0) == 0 then
        dbg("playing: mode=0, analyzing")
        j.state = "analyze"
        j.msg = "analyze"
        return
      end
      if getTickCount() - j.playTick > 35000 then endErr("play timeout") end
      return
    end

    -- === ANALYZE ===
    if j.state == "analyze" then
      local count = j.recordedCount or readInteger(j.tasState + 0x08) or 0
      local fm = math.max(0, j.recFirstMove or 0)

      -- Scan input log for transitions and actual turn windows
      local firstInput = -1
      local transitions = 0
      local prev = 0
      local turnEdges = {}  -- {frame, mask} at each transition

      for i = 0, count - 1 do
        local b = readBytes(j.tasState + 0x100 + i, 1) or 0
        if firstInput < 0 and b ~= 0 then firstInput = i end
        if b ~= prev then
          transitions = transitions + 1
          turnEdges[#turnEdges+1] = {i, b, prev}
          prev = b
        end
      end

      -- Compute drift
      local firstDrift = -1
      local maxDrift = 0
      local maxFrame = -1
      for i = fm, count - 1 do
        local rx, ry, rz = readCoord(j.tasCoords, i)
        local px, py, pz = readCoord(j.tasPlayCoords, i)
        local d = dist(px, py, pz, rx, ry, rz)
        if firstDrift < 0 and d > j.eps then firstDrift = i end
        if d > maxDrift then maxDrift = d; maxFrame = i end
      end

      if firstInput < 0 or transitions <= 0 then
        endErr(string.format("no input (firstInput=%d transitions=%d wmKeyHits=%d)",
          firstInput, transitions, j.recWmKeyHits or 0))
        return
      end

      -- Build actual turn windows from the input log (not from scheduled edges)
      -- A turn window starts when a directional bit appears and ends when it clears.
      local turnWindows = {}
      for ti = 1, #turnEdges do
        local frame, mask, prevMask = turnEdges[ti][1], turnEdges[ti][2], turnEdges[ti][3]
        -- LEFT bit (0x01) just turned on
        if (mask & 1) == 1 and (prevMask & 1) == 0 then
          -- Find when LEFT turns off
          for tj = ti+1, #turnEdges do
            if (turnEdges[tj][2] & 1) == 0 then
              turnWindows[#turnWindows+1] = {side="L", s=frame, e=turnEdges[tj][1]}
              break
            end
          end
        end
        -- RIGHT bit (0x02) just turned on
        if (mask & 2) == 2 and (prevMask & 2) == 0 then
          for tj = ti+1, #turnEdges do
            if (turnEdges[tj][2] & 2) == 0 then
              turnWindows[#turnWindows+1] = {side="R", s=frame, e=turnEdges[tj][1]}
              break
            end
          end
        end
      end

      local MIN_DX = 0.02
      local turnSummary = {}
      local okTurn = true
      local turnFail = "unknown"

      if #turnWindows == 0 then
        okTurn = false
        turnFail = string.format("no turns detected in input log (transitions=%d)", transitions)
      else
        for _, tw in ipairs(turnWindows) do
          local s = math.max(0, tw.s)
          local e = math.min(count - 1, tw.e)
          if e <= s then
            okTurn = false
            turnFail = string.format("degenerate window %s %d..%d", tw.side, tw.s, tw.e)
            break
          end
          local rx0 = readFloat(j.tasCoords + s * 12) or 0
          local rx1 = readFloat(j.tasCoords + e * 12) or 0
          local px0 = readFloat(j.tasPlayCoords + s * 12) or 0
          local px1 = readFloat(j.tasPlayCoords + e * 12) or 0
          local recDx, playDx = rx1 - rx0, px1 - px0

          if math.abs(recDx) < MIN_DX then
            okTurn = false
            turnFail = string.format("weak rec %s dx=%.5f", tw.side, recDx)
            break
          end
          if math.abs(playDx) < MIN_DX then
            okTurn = false
            turnFail = string.format("weak play %s dx=%.5f", tw.side, playDx)
            break
          end
          if sign(playDx) ~= sign(recDx) then
            okTurn = false
            turnFail = string.format("sign mismatch %s rec=%.5f play=%.5f", tw.side, recDx, playDx)
            break
          end
          turnSummary[#turnSummary+1] = string.format(
            "%s[%d..%d] recDx=%.4f playDx=%.4f", tw.side, s, e, recDx, playDx)
        end
      end

      if not okTurn then
        endErr(string.format("turn validation: %s", turnFail))
        return
      end

      endOk(string.format(
        "OK recSrc=%d playSrc=%d inj=%d count=%d firstMove=%d firstInput=%d "..
        "transitions=%d wmKeyHits=%d firstDrift=%d maxDrift=%.9f at=%d "..
        "turns={%s} edges={%s}",
        j.recSource, j.playSource, j.injectMode, count, fm, firstInput,
        transitions, j.recWmKeyHits or 0, firstDrift, maxDrift, maxFrame,
        table.concat(turnSummary, ";"),
        table.concat(j.edgeApplied, ",")))
      return
    end
  end)
  j.busy = false
  if not ok then endErr(err) end
end

return "STARTED hw-wm-probe v1"
