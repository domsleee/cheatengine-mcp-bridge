-- ============================================================================
-- TAS UI for Supreme Snowboarding v1.035
-- ============================================================================
-- Full recording/playback UI with coordinate tracking and drift comparison.
--
-- Prerequisites: Game must be running and attached in CE.
-- This script installs all code caves and allocations automatically.
--
-- Usage:
--   1. Start a race
--   2. Click REC — sends F5 to restart, records from frame 0
--   3. Play the run, click STOP when done
--   4. Click PLAY — sends F5 to restart, plays back from frame 0
--   5. Watch Drift numbers — should be 0.0000 if deterministic
--
-- Playback path in this UI:
--   Full WinMsg injection (method-22 style) from the Handle_OS_Messages hook
--   using inject_mode=2 in TAS-caves.asm.
-- ============================================================================

-- Cleanup previous UI
if tasForm then tasForm.destroy() end
if tasTimer then tasTimer.Enabled = false; tasTimer.destroy() end

-- ============================================================================
-- STEP 1: Allocations
-- ============================================================================

local function ensureSymbol(name, size)
  local addr = nil
  if type(getAddressSafe) == "function" then
    addr = getAddressSafe(name)
  else
    local ok, resolved = pcall(getAddress, name)
    if ok then addr = resolved end
  end
  if addr and addr ~= 0 then return addr end
  local script = string.format(
    "alloc(%s, %d)\nregistersymbol(%s)", name, size, name)
  autoAssemble(script)
  return getAddress(name)
end

local tasState = ensureSymbol("tasState", 65536)    -- 64KB
local tasCoords = ensureSymbol("tasCoords", 524288) -- 512KB

-- Zero tasState header
for i = 0, 0x5F do
  writeBytes(tasState + i, 0)
end

-- ============================================================================
-- STEP 2: Install Code Caves
-- ============================================================================

local function readTextFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  return data
end

local function getScriptDir()
  local src = debug.getinfo(1, "S").source or ""
  if src:sub(1, 1) ~= "@" then return nil end
  local full = src:sub(2)
  return full:match("^(.*)[/\\][^/\\]+$")
end

local function isJmpHooked(address)
  local b = readBytes(address, 1)
  return b == 0xE9
end

local function cavesAlreadyInstalled()
  local function safeAddr(name)
    if type(getAddressSafe) == "function" then
      return getAddressSafe(name)
    end
    local ok, a = pcall(getAddress, name)
    if ok then return a end
    return nil
  end

  local sg = getAddress("Supreme_Game.dll")
  local kernel = getAddress("HMG_Kernel.dll")
  local w32 = getAddress("HMG_Cetsup_Win32.dll")
  local msgCap = safeAddr("tasMsgCap") or 0
  if not sg or sg == 0 or not kernel or kernel == 0 or not w32 or w32 == 0 then
    return false
  end
  return isJmpHooked(sg + 0x9E8F0) and
         isJmpHooked(sg + 0x13FE40) and
         isJmpHooked(kernel + 0x4EF4) and
         isJmpHooked(w32 + 0x1830) and
         msgCap ~= 0
end

local function installCavesFromFile()
  if cavesAlreadyInstalled() then
    print("TAS caves already installed")
    return true
  end

  local candidates = {}
  local scriptDir = getScriptDir()
  if scriptDir then table.insert(candidates, scriptDir .. "\\TAS-caves.asm") end
  table.insert(candidates, "tasks\\TAS-caves.asm")
  table.insert(candidates, "TAS-caves.asm")

  local asmText, asmPath = nil, nil
  for _, path in ipairs(candidates) do
    local data = readTextFile(path)
    if data then
      asmText = data
      asmPath = path
      break
    end
  end

  if not asmText then
    print("Could not find TAS-caves.asm. Tried:")
    for _, path in ipairs(candidates) do print("  " .. path) end
    return false
  end

  local ok, err = pcall(autoAssemble, asmText)
  if not ok then
    print("Failed to install TAS caves from: " .. asmPath)
    print(tostring(err))
    return false
  end

  print("Installed TAS caves from: " .. asmPath)
  return true
end

if not installCavesFromFile() then
  error("TAS cave install failed")
end

-- ============================================================================
-- STEP 3: Helper Functions
-- ============================================================================

local postMsgAddr = getAddress("user32.PostMessageA")
local hwnd = findWindow(nil, "Supreme Snowboarding")
if not hwnd or hwnd == 0 then hwnd = findWindow("Supreme", nil) end

-- Write hwnd and PostMessageA to tasState for the cave
writeInteger(tasState + 0x10, hwnd)
writeInteger(tasState + 0x14, postMsgAddr)
writeInteger(tasState + 0x30, 2)   -- inject_mode: 2=full WinMsg (method 22 primary)
writeInteger(tasState + 0x34, -1)  -- last replay frame gate

local function getReplayPtr()
  local rc = getAddress("replayCapture")
  if not rc or rc == 0 then return nil end
  local ptr = readInteger(rc)
  if not ptr or ptr == 0 then return nil end
  return ptr
end

local function getPlayerAndFrame()
  local rp = readInteger(tasState + 0x2C)  -- replay ptr from cave
  local pp = readInteger(tasState + 0x1C)  -- player ptr from cave
  local frame = 0
  if rp and rp ~= 0 then frame = readInteger(rp + 0x14) or 0 end
  return pp, rp, frame
end

local function fastZero(addr, size)
  local chunk = {}
  for i = 1, 256 do chunk[i] = 0 end
  local pos = 0
  while pos < size do
    local remaining = size - pos
    local writeSize = math.min(256, remaining)
    if writeSize < 256 then
      local small = {}
      for i = 1, writeSize do small[i] = 0 end
      writeBytes(addr + pos, small)
    else
      writeBytes(addr + pos, chunk)
    end
    pos = pos + writeSize
  end
end

local function sendF5()
  if not hwnd or hwnd == 0 then return end
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x100, 0x74, 0x003F0001)  -- F5 keydown
  sleep(50)
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x74, 0xC03F0001)  -- F5 keyup
end

local function releaseAllKeys()
  if not hwnd or hwnd == 0 then return end
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x25, 0xC14B0001) -- LEFT up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x27, 0xC14D0001) -- RIGHT up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x26, 0xC1480001) -- UP up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x28, 0xC1500001) -- DOWN up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0xA2, 0xC01D0001) -- LCTRL up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x11, 0xC01D0001) -- CTRL up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x10, 0xC02A0001) -- SHIFT up
  executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0xA0, 0xC02A0001) -- LSHIFT up
end

local function bitmaskToString(mask)
  local s = ""
  if mask & 1  ~= 0 then s = s .. "L" else s = s .. "." end
  if mask & 2  ~= 0 then s = s .. "R" else s = s .. "." end
  if mask & 4  ~= 0 then s = s .. "U" else s = s .. "." end
  if mask & 8  ~= 0 then s = s .. "D" else s = s .. "." end
  if mask & 16 ~= 0 then s = s .. "J" else s = s .. "." end
  if mask & 32 ~= 0 then s = s .. "S" else s = s .. "." end
  return s
end

-- ============================================================================
-- STEP 4: Build UI
-- ============================================================================

local f = createForm(false)
tasForm = f
f.Caption = "TAS Controller"
f.Width = 380
f.Height = 340
f.Position = "poScreenCenter"

local y = 8
local function addLabel(caption)
  local lbl = createLabel(f)
  lbl.Left = 10; lbl.Top = y; lbl.Width = 360
  lbl.Font.Name = "Consolas"; lbl.Font.Size = 10
  lbl.Caption = caption
  y = y + 20
  return lbl
end

local lblStatus   = addLabel("Status: IDLE")
local lblRaceFrame = addLabel("Race:  frame 0  (0.00s)")
local lblTasFrame  = addLabel("TAS:   frame 0  (0.00s)")
local lblRecInfo   = addLabel("Rec:   0 frames")
local lblInput     = addLabel("Input: ......")
local lblActual    = addLabel("Actual:   0.0, 0.0, 0.0")
local lblExpected  = addLabel("Expected: 0.0, 0.0, 0.0")
local lblDrift     = addLabel("Drift: 0.0000")
y = y + 5

-- Buttons
local function makeBtn(caption, left, width)
  local btn = createButton(f)
  btn.Left = left; btn.Top = y; btn.Width = width; btn.Height = 32
  btn.Caption = caption
  return btn
end

local btnRec  = makeBtn("REC",  10, 80)
local btnStop = makeBtn("STOP", 100, 80)
local btnPlay = makeBtn("PLAY", 190, 80)
local btnDump = makeBtn("Dump", 280, 80)
y = y + 40
f.Height = y + 10

-- ============================================================================
-- STEP 5: Button Logic
-- ============================================================================

local restartWatchTimer = nil

local function waitForRestart(callback)
  -- Save current replay pointer, send F5, watch for pointer to change
  local oldReplayPtr = getReplayPtr()
  lblStatus.Caption = "Status: RESTARTING..."

  sendF5()

  if restartWatchTimer then restartWatchTimer.Enabled = false; restartWatchTimer.destroy() end
  restartWatchTimer = createTimer(nil)
  restartWatchTimer.Interval = 20
  local elapsed = 0
  restartWatchTimer.OnTimer = function()
    elapsed = elapsed + 20
    if elapsed > 5000 then
      -- Timeout
      restartWatchTimer.Enabled = false; restartWatchTimer.destroy()
      restartWatchTimer = nil
      lblStatus.Caption = "Status: RESTART TIMEOUT"
      return
    end
    local newPtr = getReplayPtr()
    if newPtr and newPtr ~= oldReplayPtr then
      local _, _, frame = getPlayerAndFrame()
      if frame < 100 then
        restartWatchTimer.Enabled = false; restartWatchTimer.destroy()
        restartWatchTimer = nil
        callback(frame)
      end
    end
  end
end

btnRec.OnClick = function()
  -- Clear input log and coords
  fastZero(tasState + 0x100, 40000)
  fastZero(tasCoords, 40000 * 12)

  -- Clear header
  writeInteger(tasState + 0x00, 0)  -- mode off
  writeInteger(tasState + 0x04, 0)  -- start frame
  writeInteger(tasState + 0x08, 0)  -- count
  writeInteger(tasState + 0x0C, 0)  -- playback pos
  writeInteger(tasState + 0x18, 0)  -- prev mask
  writeInteger(tasState + 0x30, 2)  -- full WinMsg mode
  writeInteger(tasState + 0x34, -1) -- last replay frame gate
  writeInteger(tasState + 0x50, 0)  -- debug

  releaseAllKeys()
  waitForRestart(function(frame)
    writeInteger(tasState + 0x04, frame)  -- start frame
    writeInteger(tasState + 0x00, 1)      -- mode = RECORDING
    lblStatus.Caption = "Status: RECORDING"
  end)
end

btnStop.OnClick = function()
  releaseAllKeys()
  writeInteger(tasState + 0x00, 0)  -- mode = OFF
  writeInteger(tasState + 0x18, 0)  -- prev mask
  writeInteger(tasState + 0x34, -1) -- frame gate reset
  lblStatus.Caption = "Status: STOPPED"
end

btnPlay.OnClick = function()
  local count = readInteger(tasState + 0x08)
  if count == 0 then
    lblStatus.Caption = "Status: NO RECORDING"
    return
  end

  writeInteger(tasState + 0x0C, 0)  -- playback position = 0
  writeInteger(tasState + 0x18, 0)  -- prev mask = 0
  writeInteger(tasState + 0x30, 2)  -- full WinMsg mode
  writeInteger(tasState + 0x34, -1) -- frame gate reset

  -- Refresh hwnd/PostMessage in case they changed
  local h = findWindow(nil, "Supreme Snowboarding")
  if not h or h == 0 then h = findWindow("Supreme", nil) end
  hwnd = h
  writeInteger(tasState + 0x10, hwnd)
  writeInteger(tasState + 0x14, getAddress("user32.PostMessageA"))

  releaseAllKeys()
  waitForRestart(function(frame)
    writeInteger(tasState + 0x04, frame)  -- start frame
    writeInteger(tasState + 0x34, -1)     -- process first frame immediately
    writeInteger(tasState + 0x00, 2)      -- mode = PLAYBACK
    lblStatus.Caption = "Status: PLAYING"
  end)
end

btnDump.OnClick = function()
  local count = readInteger(tasState + 0x08)
  local result = string.format("Recording: %d frames (%.2fs)\n\n", count, count / 100.0)

  local prev = 0
  local transitions = 0
  for i = 0, count - 1 do
    local b = readBytes(tasState + 0x100 + i, 1)
    if b ~= prev then
      transitions = transitions + 1
      result = result .. string.format("Frame %5d: %s (0x%02X)\n",
        i, bitmaskToString(b), b)
      prev = b
    end
  end
  result = result .. string.format("\nTotal transitions: %d\n", transitions)

  print(result)
  lblStatus.Caption = string.format("Dumped %d frames, %d transitions", count, transitions)
end

-- ============================================================================
-- STEP 6: Update Timer
-- ============================================================================

tasTimer = createTimer(nil)
tasTimer.Interval = 50  -- 20 FPS update

tasTimer.OnTimer = function()
  local player, replay, raceFrame = getPlayerAndFrame()

  local mode = readInteger(tasState + 0x00) or 0
  local startFrame = readInteger(tasState + 0x04) or 0
  local recCount = readInteger(tasState + 0x08) or 0
  local playPos = readInteger(tasState + 0x0C) or 0
  local debugMask = readInteger(tasState + 0x50) or 0
  raceFrame = raceFrame or 0

  -- Race frame/time
  lblRaceFrame.Caption = string.format("Race:  frame %d  (%.2fs)", raceFrame, raceFrame / 100.0)

  -- TAS frame/time
  local tasFrame = 0
  if mode == 1 then
    tasFrame = raceFrame - startFrame
  elseif mode == 2 then
    tasFrame = playPos
  end
  lblTasFrame.Caption = string.format("TAS:   frame %d  (%.2fs)", tasFrame, tasFrame / 100.0)

  -- Rec info
  lblRecInfo.Caption = string.format("Rec:   %d frames (%.2fs)", recCount, recCount / 100.0)

  -- Input display
  local mask = 0
  if mode == 1 then mask = debugMask
  elseif mode == 2 and playPos > 0 and playPos <= recCount then
    mask = readBytes(tasState + 0x100 + playPos - 1, 1)
  end
  lblInput.Caption = string.format("Input: %s (0x%02X)", bitmaskToString(mask), mask)

  -- Coordinates
  if player and player ~= 0 then
    local ax = readFloat(player + 0xF8) or 0
    local ay = readFloat(player + 0xFC) or 0
    local az = readFloat(player + 0x100) or 0
    lblActual.Caption = string.format("Actual:   %.1f, %.1f, %.1f", ax, ay, az)

    if mode == 2 then
      local ex = readFloat(tasState + 0x20) or 0
      local ey = readFloat(tasState + 0x24) or 0
      local ez = readFloat(tasState + 0x28) or 0
      lblExpected.Caption = string.format("Expected: %.1f, %.1f, %.1f", ex, ey, ez)

      local dx = math.abs(ax - ex)
      local dy = math.abs(ay - ey)
      local dz = math.abs(az - ez)
      local drift = math.sqrt(dx*dx + dy*dy + dz*dz)
      lblDrift.Caption = string.format("Drift: %.4f", drift)

      -- Color code drift
      if drift < 0.01 then
        lblDrift.Font.Color = 0x00AA00     -- green
      elseif drift < 1.0 then
        lblDrift.Font.Color = 0x00AAAA     -- yellow
      else
        lblDrift.Font.Color = 0x0000FF     -- red
      end
    else
      lblExpected.Caption = "Expected: ---"
      lblDrift.Caption = "Drift: ---"
      lblDrift.Font.Color = 0x000000
    end
  end

  -- Status auto-update
  if mode == 0 then
    local cur = lblStatus.Caption
    if cur:find("RECORDING") or cur:find("PLAYING") then
      lblStatus.Caption = "Status: FINISHED"
    end
  end
end

f.show()
print(string.format("TAS UI ready. hwnd=0x%X tasState=0x%X tasCoords=0x%X",
  hwnd, tasState, tasCoords))
