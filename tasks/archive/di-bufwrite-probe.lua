-- DI buffer-write probe (Option 3: DI bufwrite + direct handlers).
-- Records by writing key states to the DirectInput buffer (same path as real
-- hardware with source=1, wmKeyHits=0), then plays back with inject_mode=3
-- (bufwrite + direct handlers) and reports drift metrics.
--
-- Based on hw-left-probe.lua architecture.
--
-- Optional globals before dofile():
--   __tasDiBwTargetCount (default 900)

if _G.__tasDiBwProbe and _G.__tasDiBwProbe.timer then
  pcall(function() _G.__tasDiBwProbe.timer.Enabled = false end)
  pcall(function() _G.__tasDiBwProbe.timer.destroy() end)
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

-- DI buffer byte offsets (relative to buffer base)
local DI = {
  LEFT  = 0x3A,  -- scan 0x4B → buffer+0x3A
  RIGHT = 0x3B,  -- scan 0x4D → buffer+0x3B (note: these are adjacent, not at scan code)
  UP    = 0x38,  -- scan 0x48 → buffer+0x38
  DOWN  = 0x39,  -- scan 0x50 → buffer+0x39
  CTRL  = 0x0F,  -- scan 0x1D → buffer+0x0F
  SHIFT = 0x24,  -- scan 0x2A → buffer+0x24
  LSHIFT = 0x25, -- LSHIFT → buffer+0x25
}

-- Map VK to DI buffer offset(s)
local VK_TO_DI = {
  [VK.LEFT]  = { DI.LEFT },
  [VK.RIGHT] = { DI.RIGHT },
  [VK.UP]    = { DI.UP },
  [VK.DOWN]  = { DI.DOWN },
  [VK.CTRL]  = { DI.CTRL },
  [VK.LCTRL] = { DI.CTRL },
  [VK.SHIFT] = { DI.SHIFT, DI.LSHIFT },
  [VK.LSHIFT]= { DI.SHIFT, DI.LSHIFT },
}

local j = {
  done = false,
  ok = false,
  state = "init",
  msg = "start",
  version = 1,
  t0 = getTickCount(),
  eps = 1e-6,
  target = tonumber(_G.__tasDiBwTargetCount) or 900,
  recSource = 1,         -- source=1: WM live-mask with DI fallback (wmKeyHits=0 → DI path)
  playSource = 1,        -- keep same source for symmetry
  injectMode = 3,        -- Option 3: bufwrite + direct handlers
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
  debugLog = {},
  diBufBase = nil,
}

local function dbg(msg)
  j.debugLog[#j.debugLog + 1] = string.format("[%d] %s", getTickCount() - j.t0, msg)
end
_G.__tasDiBwProbe = j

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

-- Resolve DI buffer base: [SG+0x1D5450]+0x530+0x30
local function getDIBufferBase()
  local sg = getAddressSafe("Supreme_Game.dll")
  if not sg then return nil end
  local p1 = readInteger(sg + 0x1D5450)
  if not p1 or p1 == 0 then return nil end
  local p2 = readInteger(p1 + 0x530)
  if not p2 or p2 == 0 then return nil end
  return readInteger(p2 + 0x30)
end

-- Write a key state to the DI buffer
local function writeDIKey(base, vk, down)
  local offsets = VK_TO_DI[vk]
  if not offsets or not base or base == 0 then return end
  local val = down and 1 or 0
  for _, off in ipairs(offsets) do
    writeBytes(base + off, val)
  end
end

-- Release all keys in DI buffer
local function releaseDIAll(base)
  if not base or base == 0 then return end
  for _, offsets in pairs(VK_TO_DI) do
    for _, off in ipairs(offsets) do
      writeBytes(base + off, 0)
    end
  end
end

-- PostMessage-based key sending for F5 restart
local function send(msg, vk, lp)
  executeCodeEx(0, nil, j.postMsg, j.hwnd, msg, vk, lp)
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
    pcall(function()
      executeCodeEx(0, nil, j.setFg, j.hwnd)
    end)
  end
end

local function endErr(m)
  j.done = true
  j.ok = false
  j.msg = "ERR " .. tostring(m)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  local base = getDIBufferBase()
  if base then releaseDIAll(base) end
end

local function endOk(m)
  j.done = true
  j.ok = true
  j.msg = m
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  local base = getDIBufferBase()
  if base then releaseDIAll(base) end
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
  local forced = (elapsed >= 4000 and ptrSeen and frame < (j.peakFrame - 30))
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
  writeInteger(j.tasState + 0x5C, j.recSource)  -- source=1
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
  writeInteger(j.tasState + 0xB8, 0) -- diag_rec_wm_key_hits — leave 0 (no WM keys)
  writeInteger(j.tasState + 0xBC, 0)
  writeInteger(j.tasState + 0xC0, 0)
  writeInteger(j.tasState + 0xC4, 0)
  writeInteger(j.tasState + 0xD0, 0)
  writeInteger(j.tasState + 0xDC, 0)
  writeInteger(j.tasState + 0xE0, 0)
  -- Zero input log and coord buffers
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
  -- Zero BOTH coordinate buffers to prevent stale data from prior runs.
  -- Without this, the probe reads old play coords and reports false zero drift.
  local chunk = {}
  for i = 1, 256 do chunk[i] = 0 end
  local coordSize = j.target * 12 + 256  -- enough for target frames + margin
  for pos = 0, coordSize - 1, 256 do
    local n = math.min(256, coordSize - pos)
    if n < 256 then
      local small = {}; for i = 1, n do small[i] = 0 end
      writeBytes(j.tasCoords + pos, small)
      writeBytes(j.tasPlayCoords + pos, small)
    else
      writeBytes(j.tasCoords + pos, chunk)
      writeBytes(j.tasPlayCoords + pos, chunk)
    end
  end
end

local function resetStateForPlayback(recFirstMove)
  writeInteger(j.tasState + 0x0C, 0)
  writeInteger(j.tasState + 0x18, 0)
  writeInteger(j.tasState + 0x30, j.injectMode)  -- inject_mode=3
  writeInteger(j.tasState + 0x34, -1)
  writeInteger(j.tasState + 0x38, -1)
  writeInteger(j.tasState + 0x3C, -1)
  writeInteger(j.tasState + 0x40, -1)
  writeInteger(j.tasState + 0x44, -1)
  writeInteger(j.tasState + 0x5C, j.playSource)   -- source=1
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
j.timer.Interval = 1
j.timer.OnTimer = function()
  if j.busy then return end
  j.busy = true
  local ok, err = pcall(function()
    if j.done then j.busy = false; return end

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
      keybdEventAddr = getAddressSafe("user32.keybd_event") or 0
      j.hwnd = readInteger(j.tasState + 0x10) or findWindow(nil, "Supreme Snowboarding") or findWindow("Supreme", nil)
      if not j.hwnd or j.hwnd == 0 then
        endErr("missing hwnd")
        return
      end

      -- Resolve DI buffer base
      j.diBufBase = getDIBufferBase()
      if not j.diBufBase or j.diBufBase == 0 then
        endErr("cannot resolve DI buffer base ([SG+1D5450]+530+30)")
        return
      end
      dbg(string.format("init: diBufBase=0x%X", j.diBufBase))

      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)
      resetStateForRecord()

      -- Release all DI keys
      releaseDIAll(j.diBufBase)
      forceFocus()
      dbg(string.format("init: hwnd=0x%X recSrc=%d playSrc=%d inj=%d sendF5",
        j.hwnd, j.recSource, j.playSource, j.injectMode))
      beginRestart("wait_rec")
      j.msg = "wait rec restart"
      sendF5()
      dbg(string.format("init: post-F5 oldFrame=%d peakFrame=%d", j.oldFrame or -1, j.peakFrame or -1))
      return
    end

    if j.state == "wait_rec" then
      tickRestart(function(frame)
        j.edgePos = 1
        j.edgeApplied = {}
        -- Re-resolve DI buffer base (may change after restart)
        j.diBufBase = getDIBufferBase()
        if not j.diBufBase or j.diBufBase == 0 then
          endErr("DI buffer base lost after restart")
          return
        end
        releaseDIAll(j.diBufBase)
        forceFocus()
        writeInteger(j.tasState + 0x60, 0)  -- clear WM live mask
        writeInteger(j.tasState + 0x00, 1)  -- mode = RECORDING
        j.recordingTick = getTickCount()
        j.state = "recording"
        j.msg = "recording"
        dbg(string.format("wait_rec: restart detected frame=%d diBuf=0x%X", frame, j.diBufBase))
      end)
      return
    end

    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0

      -- Apply edge events by writing directly to DI buffer.
      -- wmKeyHits stays 0 → cave source=1 falls back to buffer sampling.
      while j.edgePos <= #j.edges and count >= j.edges[j.edgePos][1] do
        local e = j.edges[j.edgePos]
        local vk = e[2]
        local down = e[3]

        -- Write to DI buffer (simulates real keyboard pressing keys)
        local base = j.diBufBase
        if base and base ~= 0 then
          writeDIKey(base, vk, down)
        end
        -- Do NOT touch tasState+0x60 (WM live mask)
        -- Do NOT touch tasState+0xB8 (wmKeyHits) — leave at 0

        local keyName = (vk == VK.LEFT) and "L" or "R"
        j.edgeApplied[#j.edgeApplied + 1] = string.format("%d:%s%s", count, keyName, down and "d" or "u")
        j.edgePos = j.edgePos + 1
      end

      if count >= j.target then
        dbg(string.format("recording: target reached count=%d edges=%s", count, table.concat(j.edgeApplied, ",")))
        -- Release all DI keys
        local base = j.diBufBase
        if base and base ~= 0 then releaseDIAll(base) end
        writeInteger(j.tasState + 0x00, 0)   -- mode = OFF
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
        beginRestart("wait_play")
        j.msg = "wait play restart"
        sendF5()
        return
      end

      if getTickCount() - j.recordingTick > 35000 then
        endErr("record timeout count=" .. tostring(count))
      end
      return
    end

    if j.state == "wait_play" then
      tickRestart(function(frame)
        forceFocus()
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x00, 2)  -- mode = PLAYBACK
        j.playTick = getTickCount()
        j.state = "playing"
        j.msg = "playing"
        dbg(string.format("wait_play: restart detected frame=%d injectMode=%d", frame, j.injectMode))
      end)
      return
    end

    if j.state == "playing" then
      local mode = readInteger(j.tasState + 0x00) or 0
      if mode == 0 then
        dbg("playing: mode went to 0, entering analyze")
        j.state = "analyze"
        j.msg = "analyze"
        return
      end
      local playTimeout = math.max(35000, (j.recordedCount or 900) * 15 + 10000)
      if getTickCount() - j.playTick > playTimeout then
        endErr("play timeout count=" .. tostring(j.recordedCount))
      end
      return
    end

    if j.state == "analyze" then
      local count = j.recordedCount or readInteger(j.tasState + 0x08) or 0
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

      -- Sanity: verify play coords were actually written (not stale zeros)
      local playWritten = false
      for i = fm, math.min(fm + 20, count - 1) do
        local px, py, pz = readCoord(j.tasPlayCoords, i)
        if px ~= 0 or py ~= 0 or pz ~= 0 then
          playWritten = true
          break
        end
      end
      if not playWritten then
        endErr(string.format(
          "play coords all zero at firstMove=%d — Cave2 never wrote play coordinates (play_start latch failed?)",
          fm
        ))
        return
      end

      -- Also verify rec coords were written
      local recWritten = false
      for i = 0, math.min(20, count - 1) do
        local rx, ry, rz = readCoord(j.tasCoords, i)
        if rx ~= 0 or ry ~= 0 or rz ~= 0 then
          recWritten = true
          break
        end
      end
      if not recWritten then
        endErr("rec coords all zero — recording failed to capture coordinates")
        return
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
      local directDown = readInteger(j.tasState + 0xC0) or 0
      local directUp = readInteger(j.tasState + 0xC4) or 0

      if firstInput < 0 or transitions <= 0 then
        endErr(string.format(
          "no input effect recorded (firstInput=%d transitions=%d)",
          firstInput, transitions
        ))
        return
      end

      -- Turn-response gate: check steering windows produce X response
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

      local MIN_TURN_DX_REC = 0.005
      local MIN_TURN_DX_PLAY = 0.005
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
        "OK recSrc=%d playSrc=%d inj=%d count=%d firstMove=%d firstInput=%d transitions=%d firstDrift=%d maxDrift=%.9f at=%d events=%d evMiss=%d pump=%d wm=%d directDown=%d directUp=%d turns=%s edges=%s",
        j.recSource, j.playSource, j.injectMode, count, fm, firstInput, transitions,
        firstDrift, maxDrift, maxFrame, evCount, evMiss, diagPump, diagWm,
        directDown, directUp,
        table.concat(turnSummary, ";"),
        table.concat(j.edgeApplied, ",")
      ))
      return
    end
  end)
  j.busy = false
  if not ok then
    endErr(err)
  end
end

return "STARTED di-bufwrite probe"
