-- Hardware-key probe (uses PostMessage to inject WM_KEYDOWN/UP for steering).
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

-- DI buffer offsets for tracked keys (scan codes)
local DI = { LEFT=0x3A, RIGHT=0x3B, UP=0x38, DOWN=0x39, CTRL=0x28, LCTRL=0x27, SHIFT=0x24, LSHIFT=0x25 }

local function getDIBufBase()
  local sg = getAddressSafe("Supreme_Game.dll")
  if not sg then return nil end
  local p1 = readInteger(sg + 0x1D5450)
  if not p1 or p1 == 0 then return nil end
  local p2 = readInteger(p1 + 0x530)
  if not p2 or p2 == 0 then return nil end
  return readInteger(p2 + 0x30)
end

local function writeDIKey(base, vk, down)
  if not base or base == 0 then return end
  local off
  if vk == 0x25 then off = DI.LEFT
  elseif vk == 0x27 then off = DI.RIGHT
  elseif vk == 0x26 then off = DI.UP
  elseif vk == 0x28 then off = DI.DOWN
  elseif vk == 0x11 then off = DI.CTRL
  elseif vk == 0xA2 then off = DI.LCTRL
  elseif vk == 0x10 then off = DI.SHIFT
  elseif vk == 0xA0 then off = DI.LSHIFT
  else return end
  writeBytes(base + off, down and 1 or 0)
end

local function clearDIKeys(base)
  if not base or base == 0 then return end
  writeBytes(base + DI.LEFT, 0)
  writeBytes(base + DI.RIGHT, 0)
  writeBytes(base + DI.UP, 0)
  writeBytes(base + DI.DOWN, 0)
  writeBytes(base + DI.CTRL, 0)
  writeBytes(base + DI.LCTRL, 0)
  writeBytes(base + DI.SHIFT, 0)
  writeBytes(base + DI.LSHIFT, 0)
end

local function getActionCtx()
  local sg = getAddressSafe("Supreme_Game.dll")
  if not sg then return nil end
  local ctx = readInteger(sg + 0x1D5450)
  if not ctx or ctx == 0 then return nil end
  return ctx
end

local function writeActionKey(ctx, vk, down)
  if not ctx or ctx == 0 then return end
  local v = down and 1 or 0
  if vk == VK.LEFT then
    writeInteger(ctx + 0xC4, v); writeBytes(ctx + 0x455, v)
  elseif vk == VK.RIGHT then
    writeInteger(ctx + 0xCC, v); writeBytes(ctx + 0x457, v)
  elseif vk == VK.UP then
    writeInteger(ctx + 0xC8, v); writeBytes(ctx + 0x456, v)
  elseif vk == VK.DOWN then
    writeInteger(ctx + 0xD0, v); writeBytes(ctx + 0x458, v)
  elseif vk == VK.CTRL or vk == VK.LCTRL then
    writeInteger(ctx + 0x74, v); writeBytes(ctx + 0x441, v)
  elseif vk == VK.SHIFT or vk == VK.LSHIFT then
    writeInteger(ctx + 0x70, v); writeBytes(ctx + 0x440, v)
  end
end

local function clearActionKeys(ctx)
  if not ctx or ctx == 0 then return end
  writeInteger(ctx + 0xC4, 0); writeBytes(ctx + 0x455, 0)
  writeInteger(ctx + 0xCC, 0); writeBytes(ctx + 0x457, 0)
  writeInteger(ctx + 0xC8, 0); writeBytes(ctx + 0x456, 0)
  writeInteger(ctx + 0xD0, 0); writeBytes(ctx + 0x458, 0)
  writeInteger(ctx + 0x74, 0); writeBytes(ctx + 0x441, 0)
  writeInteger(ctx + 0x70, 0); writeBytes(ctx + 0x440, 0)
end

local j = {
  done = false,
  ok = false,
  state = "init",
  msg = "start",
  version = 7,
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
  debugLog = {},
}
if not j.playSource then j.playSource = j.recSource end

local function dbg(msg)
  j.debugLog[#j.debugLog + 1] = string.format("[%d] %s", getTickCount() - j.t0, msg)
end
_G.__tasHwProbe = j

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

-- VK → scan code + lParam mapping for PostMessage-based key injection.
-- lParam encodes scan code at bits 16-23 and repeat/extended flags.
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

-- Send WM_KEYDOWN or WM_KEYUP via PostMessage to the game window.
-- This bypasses focus requirements and gets captured by the Win32+1830 hook.
local function sendKey(vk, down)
  local lp = VK_LP[vk]
  if not lp then return end
  if down then
    send(0x100, vk, lp.down)
  else
    send(0x101, vk, lp.up)
  end
end

local function releaseAll()
  -- Release via PostMessage to game window (matches sendKey input path)
  pcall(function()
    sendKey(VK.LEFT, false); sendKey(VK.RIGHT, false)
    sendKey(VK.UP, false); sendKey(VK.DOWN, false)
    sendKey(VK.CTRL, false); sendKey(VK.LCTRL, false)
    sendKey(VK.SHIFT, false); sendKey(VK.LSHIFT, false)
  end)
end

local function endErr(m)
  j.done = true
  j.ok = false
  j.msg = "ERR " .. tostring(m)
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  releaseAll()
end

local function endOk(m)
  j.done = true
  j.ok = true
  j.msg = m
  if j.timer then
    pcall(function() j.timer.Enabled = false end)
    pcall(function() j.timer.destroy() end)
  end
  releaseAll()
end

-- keybdEventAddr resolved in init state to ensure CE symbol tables are ready
local keybdEventAddr = 0

local function sendF5()
  -- Try keybd_event (for DirectInput path) + PostMessage (for WM path).
  -- SetForegroundWindow brings game to front so keybd_event goes to it.
  if j.setFg and j.setFg ~= 0 and j.hwnd and j.hwnd ~= 0 then
    executeCodeEx(0, nil, j.setFg, j.hwnd)
  end
  sleep(100)
  -- PostMessage for the WM path
  send(0x100, VK.F5, 0x003F0001)
  -- keybd_event for the DI path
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

local function beginRestart(nextState)
  j.oldReplayPtr = getReplayPtr()
  j.oldFrame = getReplayFrame()
  j.peakFrame = j.oldFrame   -- track highest frame seen to detect real decrease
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

  -- Track peak frame to detect a real restart (frame must decrease)
  if frame > (j.peakFrame or 0) then j.peakFrame = frame end

  local ptrRestart = (rp ~= 0 and (j.oldReplayPtr == 0 or rp ~= j.oldReplayPtr))
  -- Real restart: frame decreased significantly from peak (not just from initial)
  local frameReset = (j.peakFrame > 30 and frame < 30)
  local early = (frame >= 0 and frame < 30)
  local ptrSeen = (rp ~= 0)
  -- Only settle if frame actually went below 30 (indicates real restart)
  local settled = (elapsed >= 900 and early and ptrSeen)
  -- Force after longer wait but still require frame decrease evidence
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
  writeInteger(j.tasState + 0x5C, j.recSource)
  writeInteger(j.tasState + 0x60, 0)
  writeInteger(j.tasState + 0x64, 0)
  writeInteger(j.tasState + 0x68, 0)
  writeInteger(j.tasState + 0x6C, 0)
  writeInteger(j.tasState + 0x70, -1)
  writeInteger(j.tasState + 0x74, 0)
  writeInteger(j.tasState + 0x78, 0)
  writeInteger(j.tasState + 0x80, 0) -- cave2_injecting
  writeInteger(j.tasState + 0x94, 0)
  writeInteger(j.tasState + 0x98, 0)
  writeInteger(j.tasState + 0x9C, -1)
  writeInteger(j.tasState + 0xA0, 0)
  writeInteger(j.tasState + 0xA4, 0)
  writeInteger(j.tasState + 0xA8, 0)
  writeInteger(j.tasState + 0xAC, 0)
  writeInteger(j.tasState + 0xB0, 0)
  writeInteger(j.tasState + 0xB4, 0)
  writeInteger(j.tasState + 0xB8, 0) -- diag_rec_wm_key_hits
  writeInteger(j.tasState + 0xBC, 0) -- diag_rec_wm_eat_hits
  writeInteger(j.tasState + 0xC0, 0) -- diag_direct_down_hits
  writeInteger(j.tasState + 0xC4, 0) -- diag_direct_up_hits
  writeInteger(j.tasState + 0xD0, 0) -- diag_rec_wm_inject_bypass_hits
  writeInteger(j.tasState + 0xDC, 0) -- diag_rec_direct_down_total
  writeInteger(j.tasState + 0xE0, 0) -- diag_rec_direct_up_total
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
  -- Clear replayCapture so Cave 1 picks up fresh pointer after restart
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

      writeInteger(j.tasState + 0x10, j.hwnd)
      writeInteger(j.tasState + 0x14, j.postMsg)
      resetStateForRecord()

      releaseAll()
      forceFocus()
      dbg(string.format("init: hwnd=0x%X keybdEvent=0x%X sendF5", j.hwnd, keybdEventAddr))
      -- Capture frame BEFORE sendF5 (sendF5 sleeps, so restart may complete inside it)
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
        j.currentMask = 0
        if j.recSource == 8 then
          j.actionCtx = getActionCtx()
          if not j.actionCtx or j.actionCtx == 0 then
            endErr("no action ctx"); return
          end
          clearActionKeys(j.actionCtx)
        else
          -- Resolve DI buffer for writing keys (same path as real hardware)
          j.diBuf = getDIBufBase()
          if not j.diBuf or j.diBuf == 0 then
            endErr("no DI buffer base"); return
          end
          clearDIKeys(j.diBuf)
        end
        forceFocus()
        writeInteger(j.tasState + 0x60, 0)  -- clear WM live mask
        writeInteger(j.tasState + 0x00, 1)
        j.recordingTick = getTickCount()
        j.state = "recording"
        j.msg = "recording"
        if j.recSource == 8 then
          dbg(string.format("wait_rec: restart detected frame=%d actionCtx=0x%X", frame, j.actionCtx or 0))
        else
          dbg(string.format("wait_rec: restart detected frame=%d diBuf=0x%X", frame, j.diBuf or 0))
        end
      end)
      return
    end

    if j.state == "recording" then
      local count = readInteger(j.tasState + 0x08) or 0
      while j.edgePos <= #j.edges and count >= j.edges[j.edgePos][1] do
        local e = j.edges[j.edgePos]
        local vk = e[2]
        local down = e[3]
        -- Track current key state for continuous refresh
        if not j.diKeyState then j.diKeyState = {} end
        j.diKeyState[vk] = down
        j.edgeApplied[#j.edgeApplied + 1] = string.format("%d:%s%s", count, (vk == VK.LEFT) and "L" or "R", down and "d" or "u")
        j.edgePos = j.edgePos + 1
      end
      -- Continuously refresh DI buffer with current key states every tick.
      -- Real hardware DI polls every frame, keeping key bytes populated.
      -- Cave 2 suppresses them each frame, so we must re-write them continuously
      -- to match what real hardware does (keys stay down between edges).
      if j.diKeyState then
        if j.recSource == 8 then
          for vk, down in pairs(j.diKeyState) do
            writeActionKey(j.actionCtx, vk, down)
          end
        else
          for vk, down in pairs(j.diKeyState) do
            writeDIKey(j.diBuf, vk, down)
          end
        end
      end

      if count >= j.target then
        dbg(string.format("recording: target reached count=%d edges=%s", count, table.concat(j.edgeApplied, ",")))
        if j.recSource == 8 then
          clearActionKeys(j.actionCtx)
        else
          clearDIKeys(j.diBuf)               -- release all DI keys
        end
        writeInteger(j.tasState + 0x60, 0)  -- clear WM live mask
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
        -- Capture frame BEFORE sendF5 (sendF5 sleeps, restart may complete inside it)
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
        writeInteger(j.tasState + 0x00, 2)
        j.playTick = getTickCount()
        j.state = "playing"
        j.msg = "playing"
        dbg(string.format("wait_play: restart detected frame=%d", frame))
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
      if getTickCount() - j.playTick > 35000 then
        endErr("play timeout")
      end
      return
    end

    if j.state == "analyze" then
      -- Use recorded count from REC phase; tasState+0x08 may be 0 after playback
      local count = j.recordedCount or readInteger(j.tasState + 0x08) or 0
      local fm = math.max(0, j.recFirstMove or 0)
      local firstInput = -1
      local transitions = 0
      local prev = 0
      local firstDrift = -1
      local maxDrift = 0
      local maxFrame = -1

      -- Gate 0: Hardcoded reference coordinates — verify player actually moves
      -- downhill after restart. Comprehensive Z trajectory for first ~9 seconds.
      -- Early frames (pre-input) are consistent across all runs (tight tolerance).
      -- Later frames vary by steering pattern (wider tolerance).
      -- Catches: player stuck, game not restarted, coord buffer empty.
      local REF = {
        -- Pre-movement: player at start position (Z ~52.83)
        { frame=50,  z=52.83, tol=0.5 },    -- stationary at start
        { frame=100, z=52.83, tol=0.5 },    -- still at start
        { frame=150, z=52.83, tol=0.5 },    -- still at start
        { frame=200, z=52.83, tol=0.5 },    -- still at start
        { frame=250, z=52.83, tol=0.5 },    -- still at start
        -- Movement begins (~frame 296): Z increases as player goes downhill
        { frame=300, z=53.11, tol=1.0 },    -- just started moving
        { frame=350, z=55.82, tol=2.0 },    -- accelerating downhill
        { frame=400, z=59.04, tol=3.0 },    -- steering begins, wider tolerance
        { frame=450, z=62.87, tol=4.0 },    -- mid-slope, steering varies
        { frame=500, z=68.02, tol=5.0 },    -- well downhill
        { frame=550, z=73.82, tol=5.0 },    -- continuing
        { frame=600, z=80.11, tol=6.0 },    -- deep downhill
        { frame=650, z=86.55, tol=6.0 },    -- approaching bottom
        { frame=700, z=93.00, tol=10.0 },   -- late run (steering-dependent trajectory)
        { frame=750, z=99.65, tol=12.0 },   -- late run (steering-dependent)
        { frame=800, z=106.67, tol=15.0 },  -- near end (steering can slow player)
        { frame=850, z=114.07, tol=20.0 },  -- near end (wide: steering causes slowdown)
        { frame=900, z=121.61, tol=25.0 },  -- end of run (wide: steering-dependent)
      }
      for phase, label in ipairs({"rec", "play"}) do
        local base = (phase == 1) and j.tasCoords or j.tasPlayCoords
        for _, r in ipairs(REF) do
          if r.frame < count and r.frame >= fm then
            local z = readFloat(base + r.frame * 12 + 8) or 0
            if z == 0 then
              endErr(string.format("player not moving: %s f%d z=0 (coord buffer empty)", label, r.frame))
              return
            end
            if math.abs(z - r.z) > r.tol then
              endErr(string.format(
                "player position mismatch: %s f%d z=%.3f expected=%.3f±%.1f (game not restarted or player stuck)",
                label, r.frame, z, r.z, r.tol))
              return
            end
          end
        end
        -- Also verify Z is increasing (player going downhill) using frames
        -- after firstMove to avoid zero-coord region
        local zCheckStart = math.max(fm, 295)
        if count > 400 and zCheckStart < 400 then
          local zS = readFloat(base + zCheckStart * 12 + 8) or 0
          local z400 = readFloat(base + 400 * 12 + 8) or 0
          if zS ~= 0 and z400 ~= 0 and (z400 - zS) < 1.0 then
            endErr(string.format(
              "player not moving downhill: %s z[%d]=%.3f z400=%.3f delta=%.3f (need >1.0)",
              label, zCheckStart, zS, z400, z400 - zS))
            return
          end
        end
      end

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
          -- Note: cross-window sign consistency (all LEFTs same direction) is NOT
          -- checked because the game's downhill physics means LEFT can produce +X
          -- or -X depending on player facing and slope. What matters is that each
          -- window's rec and play signs match.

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
  j.busy = false
  if not ok then
    endErr(err)
  end
end

return "STARTED hw-left probe"
