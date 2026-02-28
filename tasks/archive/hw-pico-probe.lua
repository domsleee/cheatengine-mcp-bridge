-- Hardware Pico HID probe: records with real USB keyboard input via Pico,
-- plays back with inject_mode=6 (pure buffer write), measures drift.
--
-- Globals before dofile():
--   __picoComPort    (default 6)
--   __picoInjectMode (default 6, playback mode)
--   __picoTargetCount (default 900)

if _G.__picoProbe and _G.__picoProbe.timer then
  pcall(function() _G.__picoProbe.timer.Enabled = false end)
  pcall(function() _G.__picoProbe.timer.destroy() end)
end

local VK_F5 = 0x74

-- *** EDIT THESE DEFAULTS for MCP bridge (globals don't cross Lua threads) ***
local PROBE_INJECT_MODE = 8   -- playback inject mode (8=PostMessage from Cave 2)
local PROBE_COM_PORT    = 6   -- Pico COM port
local PROBE_TARGET      = 900 -- recording frame target
local PROBE_LOOKAHEAD   = 1   -- mode-8 PostMessage lookAhead (frames)

local j = {
  done = false,
  ok = false,
  state = "init",
  msg = "start",
  t0 = getTickCount(),
  target = PROBE_TARGET,
  injectMode = PROBE_INJECT_MODE,
  comPort = PROBE_COM_PORT,
  picoLookAhead = PROBE_LOOKAHEAD,
  playSource = 0,  -- playback source (0=buffer sample)
  -- L/R/L/R steering pattern (same as hw-left-probe)
  -- Override with __picoEdges = {} for no-input baseline
  edges = _G.__picoEdges or {
    {352, 0x01, "Ld"},   -- LEFT on (bit 0)
    {408, 0x00, "Lu"},   -- release
    {471, 0x02, "Rd"},   -- RIGHT on (bit 1)
    {519, 0x00, "Ru"},   -- release
    {580, 0x01, "Ld"},   -- LEFT on
    {628, 0x00, "Lu"},   -- release
    {683, 0x02, "Rd"},   -- RIGHT on
    {726, 0x00, "Ru"},   -- release
  },
  edgePos = 1,
  edgeApplied = {},
  debugLog = {},
  currentMask = 0,
}
_G.__picoProbe = j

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
  if not p or p == 0 then return 0 end
  return p
end

local function getReplayFrame()
  local rp = getReplayPtr()
  if rp == 0 then return 0 end
  return readInteger(rp + 0x14) or 0
end

local function sendWM(msg, vk, lp)
  executeCodeEx(0, nil, j.postMsg, j.hwnd, msg, vk, lp)
end

local function sendF5()
  if j.setFg and j.setFg ~= 0 and j.hwnd and j.hwnd ~= 0 then
    executeCodeEx(0, nil, j.setFg, j.hwnd)
  end
  sleep(100)
  sendWM(0x100, VK_F5, 0x003F0001)
  if j.keybdEvent and j.keybdEvent ~= 0 then
    executeCodeEx(0, nil, j.keybdEvent, 0x74, 0x3F, 0, 0)
  end
  sleep(100)
  sendWM(0x101, VK_F5, 0xC03F0001)
  if j.keybdEvent and j.keybdEvent ~= 0 then
    executeCodeEx(0, nil, j.keybdEvent, 0x74, 0x3F, 2, 0)
  end
  sleep(50)
end

-- Memory-mapped probe result for cross-thread access:
-- tasState+0x520: probe status (0=running, 1=done-ok, 2=done-err)
-- tasState+0x524: inject_mode used
-- tasState+0x528: max drift (as integer bits via writeInteger of float)
-- tasState+0x52C: transitions count
-- tasState+0x530: PostMessage calls from cave (diag +0x504)
local function writeProbeResult(ok)
  if j.tasState and j.tasState ~= 0 then
    writeInteger(j.tasState + 0x520, ok and 1 or 2)
    writeInteger(j.tasState + 0x524, j.injectMode or 0)
  end
end

local function endErr(m)
  j.done = true; j.ok = false; j.msg = "ERR " .. tostring(m)
  writeProbeResult(false)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  if j.pico then pcall(function() j.pico.releaseAll(); j.pico.close() end) end
end

local function endOk(m)
  j.done = true; j.ok = true; j.msg = m
  writeProbeResult(true)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  if j.pico then pcall(function() j.pico.releaseAll(); j.pico.close() end) end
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

  if elapsed > 8000 then endErr("restart timeout state=" .. tostring(j.state)) end
end

local function resetStateForRecord()
  writeInteger(j.tasState + 0x520, 0)  -- probe running
  writeInteger(j.tasState + 0x524, j.injectMode)  -- probe inject mode
  writeInteger(j.tasState + 0x528, 0)  -- max drift
  writeInteger(j.tasState + 0x52C, 0)  -- transitions
  writeInteger(j.tasState + 0x530, 0)  -- PostMessage calls
  writeInteger(j.tasState + 0x00, 0)
  writeInteger(j.tasState + 0x04, -1)
  writeInteger(j.tasState + 0x08, 0)
  writeInteger(j.tasState + 0x0C, 0)
  writeInteger(j.tasState + 0x18, 0)
  writeInteger(j.tasState + 0x30, j.injectMode)
  writeInteger(j.tasState + 0x34, -1)
  writeInteger(j.tasState + 0x38, -1)
  writeInteger(j.tasState + 0x3C, -1)
  writeInteger(j.tasState + 0x40, -1)
  writeInteger(j.tasState + 0x44, -1)
  writeInteger(j.tasState + 0x48, 0)
  writeInteger(j.tasState + 0x4C, 0)
  writeInteger(j.tasState + 0xD4, 0)
  writeInteger(j.tasState + 0x5C, 0)  -- rec_input_source=0 (buffer sample)
  writeInteger(j.tasState + 0x60, 0)
  writeInteger(j.tasState + 0x64, 0)
  writeInteger(j.tasState + 0x68, 0)
  writeInteger(j.tasState + 0x6C, 0)
  writeInteger(j.tasState + 0x70, -1)
  writeInteger(j.tasState + 0x74, 0)
  writeInteger(j.tasState + 0x78, 0)
  writeInteger(j.tasState + 0x80, 0)
  -- Zero input log
  local chunk = {}; for i = 1, 256 do chunk[i] = 0 end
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
  writeInteger(j.tasState + 0x5C, j.playSource or 0)  -- playback source
  writeInteger(j.tasState + 0x68, 0)
  writeInteger(j.tasState + 0x78, 0)
  writeInteger(j.tasState + 0x500, j.picoLookAhead or 1)  -- mode-8 PostMessage lookAhead
  writeInteger(j.tasState + 0x504, 0)  -- diag_postmsg_calls reset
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

    -- ====================== INIT ======================
    if j.state == "init" then
      j.tasState = getAddressSafe("tasState") or 0
      j.tasCoords = getAddressSafe("tasCoords") or 0
      j.tasPlayCoords = getAddressSafe("tasPlayCoords") or 0
      j.replayCapture = getAddressSafe("replayCapture") or 0
      if j.tasState == 0 or j.tasCoords == 0 or j.tasPlayCoords == 0 or j.replayCapture == 0 then
        endErr("missing symbols"); return
      end

      j.hwnd = findWindow("Supreme", nil) or findWindow(nil, "Supreme Snowboarding") or 0
      if j.hwnd == 0 then endErr("missing hwnd"); return end

      j.postMsg = getAddress("user32.PostMessageA")
      j.setFg = getAddressSafe("user32.SetForegroundWindow") or 0
      j.keybdEvent = getAddressSafe("user32.keybd_event") or 0

      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)

      -- Open Pico serial
      local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
      local pOk, pErr = pico.open(j.comPort)
      if not pOk then endErr("pico open: " .. tostring(pErr)); return end
      j.pico = pico
      pico.releaseAll()

      resetStateForRecord()
      dbg(string.format("init: hwnd=0x%X pico=COM%d injectMode=%d", j.hwnd, j.comPort, j.injectMode))

      beginRestart("wait_rec")
      j.msg = "wait rec restart"
      sendF5()
      return
    end

    -- ====================== WAIT REC ======================
    if j.state == "wait_rec" then
      tickRestart(function(frame)
        j.edgePos = 1
        j.edgeApplied = {}
        j.currentMask = 0
        j.pico.releaseAll()
        writeInteger(j.tasState + 0x60, 0)
        writeInteger(j.tasState + 0x00, 1)  -- mode = RECORDING
        j.recordingTick = getTickCount()
        j.state = "recording"
        j.msg = "recording (pico)"
        dbg(string.format("recording started at frame=%d", frame))
      end)
      return
    end

    -- ====================== RECORDING ======================
    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0

      -- Apply edges based on recorded frame count
      while j.edgePos <= #j.edges and count >= j.edges[j.edgePos][1] do
        local e = j.edges[j.edgePos]
        local mask = e[2]
        local label = e[3]
        j.currentMask = mask
        j.pico.send(mask)
        j.edgeApplied[#j.edgeApplied + 1] = string.format("%d:%s", count, label)
        j.edgePos = j.edgePos + 1
      end

      -- Continuously re-send current mask (Pico has 500ms timeout safety)
      -- Re-send every ~100ms to keep keys held
      if not j.lastPicoSend or (getTickCount() - j.lastPicoSend) > 80 then
        j.pico.send(j.currentMask)
        j.lastPicoSend = getTickCount()
      end

      if count >= j.target then
        dbg(string.format("recording done: count=%d edges=%s", count, table.concat(j.edgeApplied, ",")))
        j.pico.releaseAll()
        j.currentMask = 0
        writeInteger(j.tasState + 0x00, 0)  -- mode = OFF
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
        resetStateForPlayback(recFirstMove)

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

    -- ====================== WAIT PLAY ======================
    if j.state == "wait_play" then
      tickRestart(function(frame)
        -- Close Pico during playback unless mode 7 (Pico replays keys)
        if j.injectMode ~= 7 then
          j.pico.releaseAll()
          j.pico.close()
          j.pico = nil
        else
          j.pico.releaseAll()
          j.picoLastPos = -1
        end
        writeInteger(j.tasState + 0x34, -1)
        writeInteger(j.tasState + 0x00, 2)  -- mode = PLAYBACK
        j.playTick = getTickCount()
        j.state = "playing"
        j.msg = "playing (mode " .. j.injectMode .. ")"
        dbg(string.format("playback started at frame=%d injectMode=%d", frame, j.injectMode))
      end)
      return
    end

    -- ====================== PLAYING ======================
    if j.state == "playing" then
      local mode = readInteger(j.tasState + 0x00) or 0
      if mode == 0 then
        dbg("playback finished, analyzing")
        if j.pico then j.pico.releaseAll() end
        j.state = "analyze"
        j.msg = "analyze"
        return
      end
      -- Mode 7: drive Pico from input log at each frame advance
      -- Read NEXT frame's mask (one frame ahead) to compensate for USB HID latency
      if j.injectMode == 7 and j.pico then
        local pos = readInteger(j.tasState + 0x0C) or 0
        if pos ~= j.picoLastPos then
          j.picoLastPos = pos
          local count = readInteger(j.tasState + 0x08) or 0
          local lookAhead = pos + (j.picoLookAhead or 0)
          if lookAhead < count then
            local mask = readBytes(j.tasState + 0x100 + lookAhead, 1) or 0
            j.pico.send(mask)
          else
            j.pico.releaseAll()
          end
        end
      end
      if getTickCount() - j.playTick > 35000 then endErr("play timeout") end
      return
    end

    -- ====================== ANALYZE ======================
    if j.state == "analyze" then
      local count = j.recordedCount or readInteger(j.tasState + 0x08) or 0
      local fm = math.max(0, j.recFirstMove or 0)
      local firstInput = -1
      local transitions = 0
      local prev = 0
      local firstDrift = -1
      local maxDrift = 0
      local maxFrame = -1
      local eps = 1e-6

      -- Count transitions and find first input
      for i = 0, count - 1 do
        local b = readBytes(j.tasState + 0x100 + i, 1) or 0
        if firstInput < 0 and b ~= 0 then firstInput = i end
        if b ~= prev then transitions = transitions + 1; prev = b end
      end

      -- Compute drift
      for i = fm, count - 1 do
        local rx, ry, rz = readCoord(j.tasCoords, i)
        local px, py, pz = readCoord(j.tasPlayCoords, i)
        local d = dist(px, py, pz, rx, ry, rz)
        if firstDrift < 0 and d > eps then firstDrift = i end
        if d > maxDrift then maxDrift = d; maxFrame = i end
      end

      -- Turn windows
      local turnSummary = {}
      local turnWindows = {
        {side="L", s=352, e=408},
        {side="R", s=471, e=519},
        {side="L", s=580, e=628},
        {side="R", s=683, e=726},
      }
      for _, tw in ipairs(turnWindows) do
        local s, e = math.max(0, tw.s), math.min(count-1, tw.e)
        if e > s then
          local rx0 = readFloat(j.tasCoords + s * 12) or 0
          local rx1 = readFloat(j.tasCoords + e * 12) or 0
          local px0 = readFloat(j.tasPlayCoords + s * 12) or 0
          local px1 = readFloat(j.tasPlayCoords + e * 12) or 0
          turnSummary[#turnSummary+1] = string.format("%s[%d..%d] recDx=%.4f playDx=%.4f",
            tw.side, s, e, rx1-rx0, px1-px0)
        end
      end

      -- GATE 1: Input was recorded
      if firstInput < 0 or transitions <= 0 then
        endErr(string.format("GATE1 no input (firstInput=%d trans=%d)", firstInput, transitions))
        return
      end

      -- GATE 2: Player actually moves downhill (Z increases) in both rec and play
      local MIN_Z_DELTA = 10.0
      for phase, label in ipairs({"rec", "play"}) do
        local base = (phase == 1) and j.tasCoords or j.tasPlayCoords
        local z400 = readFloat(base + 400 * 12 + 8) or 0
        local z700 = readFloat(base + 700 * 12 + 8) or 0
        local zDelta = z700 - z400
        if z400 == 0 or z700 == 0 then
          endErr(string.format("GATE2 %s coords empty z400=%.3f z700=%.3f", label, z400, z700))
          return
        end
        if zDelta < MIN_Z_DELTA then
          endErr(string.format("GATE2 %s not moving: z400=%.3f z700=%.3f delta=%.3f (need>%.1f)", label, z400, z700, zDelta, MIN_Z_DELTA))
          return
        end
      end

      -- GATE 3: Steering has effect — X displacement during turn windows is measurable
      -- and rec/play signs match (player turns in same direction)
      local MIN_TURN_DX = 0.005
      local turnOk = true
      local turnFail = ""
      local strongTurns = 0
      for _, tw in ipairs(turnWindows) do
        local s, e = math.max(0, tw.s), math.min(count-1, tw.e)
        if e <= s then goto continue end
        local rx0 = readFloat(j.tasCoords + s * 12) or 0
        local rx1 = readFloat(j.tasCoords + e * 12) or 0
        local px0 = readFloat(j.tasPlayCoords + s * 12) or 0
        local px1 = readFloat(j.tasPlayCoords + e * 12) or 0
        local recDx = rx1 - rx0
        local playDx = px1 - px0
        -- At least the later turns (R1, L2, R2) should show strong steering
        if math.abs(recDx) > 0.1 then strongTurns = strongTurns + 1 end
        if math.abs(recDx) > MIN_TURN_DX and math.abs(playDx) > MIN_TURN_DX then
          if sign(recDx) ~= sign(playDx) then
            turnOk = false
            turnFail = string.format("%s[%d..%d] sign mismatch rec=%.4f play=%.4f", tw.side, s, e, recDx, playDx)
          end
        end
        ::continue::
      end
      if strongTurns < 2 then
        turnOk = false
        turnFail = string.format("only %d strong turns (need>=2), steering may not be working", strongTurns)
      end
      if not turnOk then
        endErr(string.format("GATE3 steering: %s turns=%s", turnFail, table.concat(turnSummary, ";")))
        return
      end

      -- Sample drift at key frames for detailed report
      local driftSamples = {}
      for _, f in ipairs({300,400,500,600,700,800,899}) do
        if f < count and f >= fm then
          local rx, ry, rz = readCoord(j.tasCoords, f)
          local px, py, pz = readCoord(j.tasPlayCoords, f)
          local d = dist(px, py, pz, rx, ry, rz)
          driftSamples[#driftSamples+1] = string.format("f%d:%.6f", f, d)
        end
      end

      -- Write results to memory for cross-thread polling
      writeFloat(j.tasState + 0x528, maxDrift)
      writeInteger(j.tasState + 0x52C, transitions)
      writeInteger(j.tasState + 0x530, readInteger(j.tasState + 0x504) or 0)

      endOk(string.format(
        "inj=%d count=%d firstMove=%d firstInput=%d trans=%d firstDrift=%d maxDrift=%.9f at=%d turns=%s drift=[%s] edges=%s",
        j.injectMode, count, fm, firstInput, transitions, firstDrift, maxDrift, maxFrame,
        table.concat(turnSummary, ";"),
        table.concat(driftSamples, ","),
        table.concat(j.edgeApplied, ",")
      ))
      return
    end
  end)
  j.busy = false
  if not ok then endErr(err) end
end

return "STARTED pico probe"
