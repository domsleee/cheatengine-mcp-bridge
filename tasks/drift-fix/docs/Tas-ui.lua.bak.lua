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
--   Diagnostic build currently defaults to mode-5 pre-pump PostMessage
--   when TAS_MODE5_DIAG_PLAYBACK=true.
-- ============================================================================

-- Cleanup previous UI
if tasTimer then pcall(function() tasTimer.Enabled = false end); pcall(function() tasTimer.destroy() end) end
tasTimer = nil
if restartWatchTimer then pcall(function() restartWatchTimer.Enabled = false end); pcall(function() restartWatchTimer.destroy() end) end
restartWatchTimer = nil
if tasForm then pcall(function() tasForm.destroy() end) end
tasForm = nil

-- Cleanup stale Pico serial handles from previous dofile() (prevents COM port leaks)
if _G._picoF5 then pcall(function() _G._picoF5.close() end); _G._picoF5 = nil end
if _G._picoSerial then pcall(function() _G._picoSerial.close() end); _G._picoSerial = nil end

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
local tasInputLog = nil  -- resolved after caves install (allocated by TAS-caves.asm)
local TAS_EVENT_LOG_BASE = 0xA000
local TAS_EVENT_LOG_BYTES = 0x6000 -- 64KB state tail reserved for event log
local TAS_22P_INPUT_SOURCE = 0      -- 0=buffer sample (mode 6 default)
local TAS_MODE5_DIAG_PLAYBACK = false -- keep stable default path (direct parity / source=6)
local TAS_BUFWRITE_PLAYBACK = false  -- Option 3: DI bufwrite + direct handlers (disabled: use fullwm)
local TAS_PURE_BUFWRITE = true        -- Mode 6 playback path (inject from recorded log)
local TAS_POSTMSG_PLAYBACK = false    -- Mode 8: PostMessage from Cave 2 (game thread)
local TAS_POSTMSG_LOOKAHEAD = 1       -- Mode 8: frames to look ahead (0=same frame, 1=next frame)
local TAS_HW_HID_PLAYBACK = false    -- Mode 7: hardware HID keyboard via Pico
local PICO_COM_PORT = 7               -- COM port number for Pico data serial (COM7 after re-enumeration)

-- Zero tasState header
for i = 0, 0x7F do
  writeBytes(tasState + i, 0)
end

-- ============================================================================
-- STEP 2: Install Code Caves
-- ============================================================================

local TAS_CAVE_VERSION = 0x26031625

local function safeAddr(name)
  if type(getAddressSafe) == "function" then
    return getAddressSafe(name)
  end
  local ok, a = pcall(getAddress, name)
  if ok then return a end
  return nil
end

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

local function nearJmpTarget(address)
  if not isJmpHooked(address) then return 0 end
  local rel = readInteger(address + 1) or 0
  if rel >= 0x80000000 then rel = rel - 0x100000000 end
  local target = address + 5 + rel
  if target < 0 then target = target + 0x100000000 end
  return target
end

local function cavesAlreadyInstalled()
  local sg = safeAddr("Supreme_Game.dll")
  local supreme = safeAddr("Supreme.exe")
  local kernel = safeAddr("HMG_Kernel.dll")
  local w32 = safeAddr("HMG_Cetsup_Win32.dll")
  local msgCap = safeAddr("tasMsgCap") or 0
  local recordCave = safeAddr("tasRecordCave") or 0
  local pumpCave = safeAddr("tasPumpCave") or 0
  local msgCapCave = safeAddr("tasMsgCapCave") or 0
  local msgLoopCave = safeAddr("tasMsgLoopCave") or 0
  local verAddr = safeAddr("tasCaveVersion") or 0
  local ver = (verAddr ~= 0) and (readInteger(verAddr) or 0) or 0
  if not sg or sg == 0 or not supreme or supreme == 0 or not kernel or kernel == 0 or not w32 or w32 == 0 then
    return false
  end
  return isJmpHooked(sg + 0x9E8F0) and
         isJmpHooked(sg + 0x13FE40) and
         isJmpHooked(kernel + 0x497B) and
         isJmpHooked(supreme + 0x55980) and
         isJmpHooked(w32 + 0x1830) and
         nearJmpTarget(sg + 0x13FE40) == recordCave and
         nearJmpTarget(kernel + 0x497B) == pumpCave and
         nearJmpTarget(supreme + 0x55980) == msgLoopCave and
         nearJmpTarget(w32 + 0x1830) == msgCapCave and
         msgCap ~= 0 and
         ver == TAS_CAVE_VERSION
end

local function uninstallCavesBestEffort()
  local sg = safeAddr("Supreme_Game.dll") or 0
  local supreme = safeAddr("Supreme.exe") or 0
  local kernel = safeAddr("HMG_Kernel.dll") or 0
  local w32 = safeAddr("HMG_Cetsup_Win32.dll") or 0

  -- Restore original bytes first, then free symbols.
  pcall(function()
    if sg ~= 0 then
      writeBytes(sg + 0x9E8F0, 0x81, 0xEC, 0x80, 0x00, 0x00, 0x00)
      writeBytes(sg + 0x13FE40, 0x55, 0x8B, 0xEC, 0x6A, 0xFF)
    end
    if supreme ~= 0 then
      writeBytes(supreme + 0x55980, 0xFF, 0xD3, 0x84, 0xC0, 0x75, 0x16)
    end
    if kernel ~= 0 then
      writeBytes(kernel + 0x497B, 0xE8, 0x60, 0x02, 0x00, 0x00)
      writeBytes(kernel + 0x4EF4, 0xE8, 0xE7, 0xFC, 0xFF, 0xFF) -- legacy hook site
      writeBytes(kernel + 0x4BE0, 0x56, 0x8B, 0xF1, 0xE8, 0xC8, 0xFF, 0xFF, 0xFF)
    end
    if w32 ~= 0 then
      writeBytes(w32 + 0x1830, 0x56, 0x8B, 0xF1, 0x8B, 0x4C, 0x24, 0x08, 0x32, 0xC0)
      writeBytes(w32 + 0x3940, 0x83, 0xEC, 0x08, 0x56, 0x8B, 0xF1)
      writeBytes(w32 + 0x3980, 0x83, 0xEC, 0x08, 0x56, 0x8B, 0xF1)
    end
  end)

  local sym = {
    "tasCaveVersion",
    "replayCapture",
    "replayCave",
    "tasPlayCoords",
    "tasMsgCap",
    "tasMsgCapCave",
    "tasDirectDownCave",
    "tasDirectUpCave",
    "tasRecordCave",
    "tasInputLog",
    "tasPumpCave",
    "tasPumpEntryCave",
    "tasMsgLoopCave",
    "tasWrapCallScratch",
    "tasRecEventRetLog",
    "tasRecEventArg10Log",
    "tasRecEventArg14Log",
    "tasRecEventLoopSeqLog",
    "tasPlayEventLoopSeqLog",
    "tasPlayEventSrcLog",
    "tasPlayEventModeLog",
    "tasPlayEventGateNeedLoopLog",
    "tasPlayEventGateHaveLoopLog",
    "tasPlayEventGateSeenLog",
    "tasPlayEventGateSkipLog"
  }
  local lines = {}
  for _, s in ipairs(sym) do
    local a = safeAddr(s)
    if a and a ~= 0 then
      lines[#lines + 1] = "unregistersymbol(" .. s .. ")"
      lines[#lines + 1] = "dealloc(" .. s .. ")"
    end
  end
  if #lines > 0 then
    pcall(autoAssemble, table.concat(lines, "\n"))
  end
end

local function installCavesFromFile()
  if cavesAlreadyInstalled() then
    -- print("TAS caves already installed (version " .. tostring(TAS_CAVE_VERSION) .. ")")
    return true
  end

  local candidates = {}
  local scriptDir = getScriptDir()
  if scriptDir then table.insert(candidates, scriptDir .. "\\TAS-caves.asm") end
  table.insert(candidates, "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\TAS-caves.asm")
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

  uninstallCavesBestEffort()

  local ok, ret, extra = pcall(autoAssemble, asmText)
  if not ok or ret == false then
    print("Failed to install TAS caves from: " .. asmPath)
    if not ok then
      print(tostring(ret))
    else
      print(tostring(extra or "autoAssemble returned false"))
    end
    return false
  end

  local verAddr = safeAddr("tasCaveVersion") or 0
  local ver = (verAddr ~= 0) and (readInteger(verAddr) or 0) or 0
  -- print("Installed TAS caves from: " .. asmPath .. " (version " .. tostring(ver) .. ")")
  return true
end

-- Install/upgrade caves when version mismatches
local existingVer = safeAddr("tasCaveVersion")
if existingVer and existingVer ~= 0 then
  local ver = readInteger(existingVer) or 0
  if ver == TAS_CAVE_VERSION then
    -- print(string.format("TAS caves already installed (version 0x%08X), skipping install", ver))
  else
    -- print(string.format("TAS cave version mismatch (have 0x%08X need 0x%08X), reinstalling", ver, TAS_CAVE_VERSION))
    if not installCavesFromFile() then
      error("TAS cave install failed")
    end
  end
else
  if not installCavesFromFile() then
    error("TAS cave install failed")
  end
end

-- Resolve tasInputLog (allocated by TAS-caves.asm, separate from tasState)
tasInputLog = safeAddr("tasInputLog") or 0
if tasInputLog == 0 then error("tasInputLog symbol not found after cave install") end

-- ============================================================================
-- STEP 3: Helper Functions
-- ============================================================================

local postMsgAddr = getAddress("user32.PostMessageA")
local sendMsgAddr = getAddress("user32.SendMessageA")
local hwnd = findWindow(nil, "Supreme Snowboarding")
if not hwnd or hwnd == 0 then
  hwnd = findWindow(nil, "Supreme Snowboarding Copyright (C) 1999 by Housemarque, Inc.")
end
if not hwnd or hwnd == 0 then hwnd = findWindow("Supreme", nil) end

-- Write hwnd and PostMessageA to tasState for the cave
writeInteger(tasState + 0x10, hwnd)
writeInteger(tasState + 0x14, postMsgAddr)
writeInteger(tasState + 0x518, sendMsgAddr)
-- Store SetForegroundWindow address for Cave 2 focus helper
local sfwAddr = getAddress("user32.SetForegroundWindow")
writeInteger(tasState + 0x514, sfwAddr)
writeInteger(tasState + 0x510, 0)  -- no focus request pending
-- Store GetAsyncKeyState address for Cave 2 REC mode 6 source 0
local gaksAddr = getAddress("user32.GetAsyncKeyState")
writeInteger(tasState + 0x534, gaksAddr)
-- Force PLAY mode-6 to call BB3B10 observer directly (force_direct=2)
-- 0=fullwm(+1830), 1=direct(+3940/+3980, wrong args), 2=BB3B10 direct
writeInteger(tasState + 0x5B0, 2)
-- Store message pump function pointers for inject_mode=8 post-PostMessage pump
local peekMsgAddr = getAddress("user32.PeekMessageA")
writeInteger(tasState + 0x5F0, peekMsgAddr)
local translateMsgAddr = getAddress("user32.TranslateMessage")
writeInteger(tasState + 0x5F4, translateMsgAddr)
local dispatchMsgAddr = getAddress("user32.DispatchMessageA")
writeInteger(tasState + 0x5F8, dispatchMsgAddr)
writeInteger(tasState + 0x600, 0)  -- mode12_carrier_posts
writeInteger(tasState + 0x604, -1) -- mode12_carrier_last_frame
writeInteger(tasState + 0x608, 0)  -- mode12_carrier_last_count
writeInteger(tasState + 0x60C, 0)  -- mode12_last_wrapper_ctx
writeInteger(tasState + 0x5D8, 0)  -- play_ev_use_rec_msg_args
writeInteger(tasState + 0x520, 0)  -- force fixed ticks OFF at load (enabled when REC/PLAY starts)
writeInteger(tasState + 0x648, 0)  -- tick_replay_mode OFF at load
writeInteger(tasState + 0x530, 0)  -- tick_log_index reset
writeInteger(tasState + 0x650, 0)  -- cave5_last_esi
writeInteger(tasState + 0x654, 0)  -- tick_override_next (budget)
-- Segment fields (Milestone 4: segment-based TAS workflow)
writeInteger(tasState + 0x700, 0)  -- segment_index
writeInteger(tasState + 0x704, 0)  -- segment_start_frame
writeInteger(tasState + 0x708, 0)  -- continue_from_frame (0=disabled)
writeInteger(tasState + 0x70C, 0)  -- segment_count
writeInteger(tasState + 0x710, 0)  -- snapshot_size
writeInteger(tasState + 0x714, 0)  -- snapshot_flags
writeInteger(tasState + 0x718, 0)  -- snapshot_buffer_ptr
writeInteger(tasState + 0x71C, 0)  -- snapshot_buffer_capacity
-- Zero segment_boundaries[32] (256 bytes at +0x720)
for i = 0, 63 do writeInteger(tasState + 0x720 + i * 4, 0) end
writeInteger(tasState + 0x30, TAS_POSTMSG_PLAYBACK and 8 or (TAS_PURE_BUFWRITE and 6 or 2))   -- inject_mode: 8=PostMsg, 6=pure bufwrite, 2=full WinMsg
writeInteger(tasState + 0x500, TAS_POSTMSG_LOOKAHEAD)  -- mode-8 lookAhead
writeInteger(tasState + 0x34, -1)  -- last replay frame gate
writeInteger(tasState + 0x04, -1)  -- record_start_frame (latched by cave)
writeInteger(tasState + 0x38, -1)  -- play_start_frame (latched by cave)
writeInteger(tasState + 0x3C, -1)  -- play_coords_index publish latch
writeInteger(tasState + 0x40, -1)  -- last_rec_offset dedup guard
writeInteger(tasState + 0x44, -1)  -- last_play_index dedup guard
writeInteger(tasState + 0x48, 0)   -- anchor_z_bits (movement detection)
writeInteger(tasState + 0x4C, 0)   -- rec_first_move
writeInteger(tasState + 0x5C, TAS_22P_INPUT_SOURCE)
writeInteger(tasState + 0xD4, 0)   -- src1_wm_force_latch
writeInteger(tasState + 0xD8, 0)   -- postpump_injected
writeInteger(tasState + 0xDC, 0)   -- diag_rec_direct_down_total
writeInteger(tasState + 0xE0, 0)   -- diag_rec_direct_up_total
writeInteger(tasState + 0xE4, 0)   -- diag_rec_prepump_mask
writeInteger(tasState + 0xE8, 0)   -- diag_rec_postpump_mask
writeInteger(tasState + 0xEC, 0)   -- diag_rec_buf_changed_in_pump
writeInteger(tasState + 0xF0, 0)   -- diag_rec_buf_changed_post_pump
writeInteger(tasState + 0xF4, 0)   -- diag_rec_direct_last_ret
writeInteger(tasState + 0xF8, 0)   -- diag_m3_pump_writes
writeInteger(tasState + 0xFC, 0)   -- diag_m3_cave2_prebuf
writeInteger(tasState + 0x60, 0)   -- rec_wm_live_mask
writeInteger(tasState + 0x64, 0)   -- rec_event_count
writeInteger(tasState + 0x68, 0)   -- play_event_pos
writeInteger(tasState + 0x6C, 0)   -- rec_dispatch_seq
writeInteger(tasState + 0x70, -1)  -- rec_last_frame_seen
writeInteger(tasState + 0x74, 0)   -- rec_event_overflow_count
writeInteger(tasState + 0x78, 0)   -- play_event_miss_count
writeInteger(tasState + 0x94, 0)   -- diag_post_transitions
writeInteger(tasState + 0x98, 0)   -- diag_post_frames
writeInteger(tasState + 0x9C, -1)  -- pre_frame_gate
writeInteger(tasState + 0xA0, 0)   -- diag_pump_hits
writeInteger(tasState + 0xA4, 0)   -- diag_mode5_wm_hits
writeInteger(tasState + 0xA8, 0)   -- diag_rec_fullwm_inject_count
writeInteger(tasState + 0xAC, 0)   -- diag_mode5_last_vk
writeInteger(tasState + 0xB0, 0)   -- diag_mode5_last_ret
writeInteger(tasState + 0xB4, 0)   -- diag_mode5_ret_hits
writeInteger(tasState + 0xB8, 0)   -- diag_rec_wm_key_hits
writeInteger(tasState + 0xBC, 0)   -- diag_rec_wm_eat_hits
writeInteger(tasState + 0xC0, 0)   -- diag_direct_down_hits
writeInteger(tasState + 0xC4, 0)   -- diag_direct_up_hits
writeInteger(tasState + 0xC8, 0)   -- diag_direct_last_ret
writeInteger(tasState + 0xCC, 0)   -- diag_direct_ret_hits
writeInteger(tasState + 0xD0, 0)   -- diag_rec_wm_inject_bypass_hits
local tasPlayCoords = safeAddr("tasPlayCoords") or 0

local function getReplayPtr()
  local rc = safeAddr("replayCapture")
  if not rc or rc == 0 then return nil end
  local ptr = readInteger(rc)
  if not ptr or ptr == 0 then return nil end
  return ptr
end

local function getPlayerAndFrame()
  -- Try cave's stored replay ptr first, fall back to replayCapture
  local rp = readInteger(tasState + 0x2C)  -- replay ptr from cave
  if not rp or rp == 0 then
    rp = getReplayPtr()  -- fall back to replayCapture alloc
  end
  local pp = readInteger(tasState + 0x1C)  -- player ptr from cave
  local frame = 0
  if rp and rp ~= 0 then frame = readInteger(rp + 0x14) or 0 end
  return pp, rp, frame
end

-- Health check: is the game alive and ticking?
-- Returns true + frame if frame counter advances within timeout_ms (default 3s).
-- Returns false + last_frame if stuck (game crashed or race ended).
-- NOTE: Game ticks slowly (~8fps) when unfocused — use at least 3000ms.
local function isGameAlive(timeout_ms)
  timeout_ms = timeout_ms or 3000  -- 3 seconds minimum for slow frame rates
  local _, _, f1 = getPlayerAndFrame()
  f1 = f1 or 0
  local elapsed = 0
  while elapsed < timeout_ms do
    sleep(100)
    elapsed = elapsed + 100
    local _, _, f2 = getPlayerAndFrame()
    f2 = f2 or 0
    if f2 > f1 then return true, f2 end
  end
  return false, f1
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

local setForegroundAddr = getAddress("user32.SetForegroundWindow") or 0
local keybdEventAddr = getAddress("user32.keybd_event") or 0

local function focusGame()
  -- Focus the game window so Pico HID keys reach the game's DirectInput.
  if not hwnd or hwnd == 0 then return false end

  -- Fast path: direct SetForegroundWindow from CE process (has foreground rights
  -- because the user just clicked a button in the CE UI).
  if setForegroundAddr ~= 0 then
    -- Alt-key trick to unlock SetForegroundWindow when CE doesn't own foreground
    if keybdEventAddr ~= 0 then
      pcall(function()
        executeCodeEx(0, nil, keybdEventAddr, 0x12, 0, 0, 0)       -- Alt down
        executeCodeEx(0, nil, keybdEventAddr, 0x12, 0, 0x0002, 0)  -- Alt up (KEYEVENTF_KEYUP)
      end)
    end
    pcall(function() executeCodeEx(0, nil, setForegroundAddr, hwnd) end)
    sleep(100)
    if getForegroundWindow() == hwnd then return true end
  end

  -- Fallback: PowerShell helper with thread-attach + Alt-key trick
  local gamePID = getOpenedProcessID()
  local psPath = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1"
  local args = string.format(
    '-NoProfile -ExecutionPolicy Bypass -File "%s" -Hwnd %s -TargetPid %s -Retries 6 -SettleMs 200',
    psPath, tostring(hwnd), tostring(gamePID or 0)
  )
  shellExecute("powershell.exe",
    args,
    nil, 0)
  -- Wait for PowerShell to actually focus the game
  for i = 1, 8 do
    sleep(500)
    if getForegroundWindow() == hwnd then return true end
  end
  return getForegroundWindow() == hwnd
end

_G._picoF5 = _G._picoF5 or nil  -- lazily opened Pico serial for F5 (global for cleanup across reloads)
local _restartHookSites = nil

local function buildRestartHookSiteTable()
  local sg = safeAddr("Supreme_Game.dll") or 0
  local supreme = safeAddr("Supreme.exe") or 0
  if sg == 0 or supreme == 0 then return {} end
  return {
    { name="Cave1",  addr=sg + 0x9E8F0, origBytes={0x81,0xEC,0x80,0x00,0x00,0x00}, target=nearJmpTarget(sg + 0x9E8F0) },
    { name="Cave3B", addr=supreme + 0x55980, origBytes={0xFF,0xD3,0x84,0xC0,0x75,0x16}, target=nearJmpTarget(supreme + 0x55980) },
  }
end

local function suspendRestartHooks()
  if not _restartHookSites then
    _restartHookSites = buildRestartHookSiteTable()
  end
  local suspended = false
  for _, h in ipairs(_restartHookSites) do
    if h.addr ~= 0 and h.target ~= 0 then
      writeBytes(h.addr, h.origBytes)
      suspended = true
    end
  end
  return suspended
end

local function resumeRestartHooks()
  if not _restartHookSites then return end
  for _, h in ipairs(_restartHookSites) do
    if h.addr ~= 0 and h.target ~= 0 then
      local nops = #h.origBytes - 5
      local rel = h.target - (h.addr + 5)
      if rel < 0 then rel = rel + 0x100000000 end
      local bytes = {
        0xE9,
        rel % 256,
        math.floor(rel / 256) % 256,
        math.floor(rel / 65536) % 256,
        math.floor(rel / 16777216) % 256,
      }
      for i = 1, nops do bytes[#bytes + 1] = 0x90 end
      writeBytes(h.addr, bytes)
    end
  end
end

local function sendF5()
  -- Send F5 via Pico HID and VERIFY the game actually restarted.
  -- Returns: true, frame  if restart confirmed (frame < 500)
  --          false, reason if restart failed
  if not PICO_COM_PORT then return false, "no PICO_COM_PORT" end

  -- Get current frame before F5
  local _, _, frameBefore = getPlayerAndFrame()
  frameBefore = frameBefore or 0

  -- Check game is alive before attempting F5 (3s for slow frame rates)
  local alive, _ = isGameAlive(3000)
  if not alive and frameBefore > 500 then
    -- Frame stuck at high value — game crashed or race ended
    return false, string.format("game not ticking (frame stuck at %d)", frameBefore)
  end

  -- Open Pico lazily (try configured port first, then nearby ports)
  if not _G._picoF5 then
    local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
    local opened = false
    -- Avoid probing likely console CDC ports (commonly +1 from data port).
    -- Console can interpret binary bytes (e.g., 0x03) as control chars.
    for _, port in ipairs({PICO_COM_PORT, PICO_COM_PORT-1, PICO_COM_PORT-2}) do
      if port and port > 0 then
      local ok = pico.open(port)
      if ok then opened = true; break end
      pico.close()
      end
    end
    if not opened then return false, "Pico open failed on COM" .. PICO_COM_PORT .. " and nearby" end
    _G._picoF5 = pico
  end

  -- COM-only health check (no HID probe — it presses LEFT which can interfere).
  -- If COM is dead, try to reopen. If HID is dead, sendF5 will fail to restart and retry.
  if not _G._picoF5.isAlive() then
    local port = _G._picoF5.comPort or PICO_COM_PORT
    local reopened = _G._picoF5.open(port)
    if not reopened or not _G._picoF5.isAlive() then
      return false, "Pico COM dead — replug USB"
    end
  end

  local restartRehookDelayMs = 1500
  for attempt = 1, 3 do
    -- Focus game (Pico HID only reaches foreground window)
    if not focusGame() then
      print(string.format("[TAS] focusGame failed on attempt %d (fg=%d, game=%d)",
        attempt, getForegroundWindow() or 0, hwnd))
    end
    local hooksSuspended = suspendRestartHooks()

    -- Send F5
    _G._picoF5.sendF5()
    local rc = safeAddr("replayCapture")
    if rc and rc ~= 0 then
      writeInteger(rc, 0)
    end
    sleep(restartRehookDelayMs)
    if hooksSuspended then
      resumeRestartHooks()
    end

    -- Verify: frame counter should have dropped below 500 (fresh race)
    local frameAfter = -1
    for poll = 1, 12 do
      local _, _, f = getPlayerAndFrame()
      frameAfter = f or -1
      if frameAfter >= 0 then
        local dropped = (frameBefore >= 0) and ((frameBefore - frameAfter) >= 250)
        if frameAfter < 500 or dropped then
          return true, frameAfter
        end
      end
      sleep(250)
    end

    -- Check if game is still alive (3s for slow frame rates)
    local stillAlive, f = isGameAlive(3000)
    if not stillAlive then
      return false, string.format("game crashed (frame stuck at %d after F5 attempt %d)", f, attempt)
    end
  end

  local _, _, frameFinal = getPlayerAndFrame()
  return false, string.format("frame still %d after 3 attempts (was %d)", frameFinal or 0, frameBefore)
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
-- STEP 4: Build UI  (skipped when TAS_HEADLESS is true)
-- ============================================================================

if not TAS_HEADLESS then

local tasClosing = false

local f = createForm(false)
tasForm = f
f.Caption = "TAS Controller"
f.Width = 380
f.Height = 340
f.Position = "poScreenCenter"

f.OnClose = function(sender)
  tasClosing = true
  if tasTimer then pcall(function() tasTimer.Enabled = false end) end
  if restartWatchTimer then pcall(function() restartWatchTimer.Enabled = false end) end
  return caFree  -- let CE free the form
end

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
local lblMaxDrift  = addLabel("Max Drift: 0.0000")
local lblConfig    = addLabel("Config: ---")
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
local btnTest = makeBtn("TEST", 10, 80)
y = y + 40
local lblTestResult = addLabel("Test: ---")
lblTestResult.Font.Size = 9

-- PosLock not needed — zero drift achieved with mode 6 + Cave 1C blocking
local chkPosLock = { Checked = false }  -- stub for existing references
f.Height = y + 10

-- ============================================================================
-- STEP 5: Button Logic
-- ============================================================================

local restartWatchTimer = nil
local maxDriftValue = 0.0

local function resetMaxDrift()
  maxDriftValue = 0.0
  lblMaxDrift.Caption = "Max Drift: 0.0000"
  lblMaxDrift.Font.Color = 0x000000
end

local function waitForRestart(callback)
  -- Send F5 via Pico, verify restart, then call callback(frame).
  -- sendF5() handles focus + Pico + verification internally.
  lblStatus.Caption = "Status: RESTARTING..."

  -- sendF5 is blocking (uses sleep internally) so we run it in a timer
  -- to not block the CE UI thread.
  if restartWatchTimer then restartWatchTimer.Enabled = false; restartWatchTimer.destroy() end
  restartWatchTimer = createTimer(nil)
  restartWatchTimer.Interval = 100  -- fire once after 100ms to let UI update
  local phase = 0
  local f5ok = false
  local f5frame = 0
  local f5reason = ""

  restartWatchTimer.OnTimer = function()
    if phase == 0 then
      -- Phase 0: call sendF5 (blocking, ~5-8 seconds with retries)
      phase = 1
      restartWatchTimer.Enabled = false
      f5ok, f5frame = sendF5()
      if not f5ok then
        f5reason = tostring(f5frame)  -- second return is reason string on failure
        f5frame = 0
      end
      -- Re-enable timer for phase 1
      restartWatchTimer.Interval = 50
      restartWatchTimer.Enabled = true
    elseif phase == 1 then
      -- Phase 1: check result
      restartWatchTimer.Enabled = false
      restartWatchTimer.destroy()
      restartWatchTimer = nil

      if not f5ok then
        writeInteger(tasState + 0x520, 0)  -- force fixed ticks OFF
        lblStatus.Caption = "Status: RESTART FAILED (" .. f5reason .. ")"
        return
      end

      -- Release Pico COM port so external steering tools can use it during REC
      if _G._picoF5 then
        pcall(function() _G._picoF5.send(0x00) end)  -- release all keys
        pcall(function() _G._picoF5.close() end)
        _G._picoF5 = nil
      end

      -- Wait for frame to advance past initial transient
      local _, _, frame = getPlayerAndFrame()
      frame = frame or f5frame
      callback(math.max(0, frame))
    end
  end
end

btnRec.OnClick = function()
  resetMaxDrift()

  -- Clear input log and coords
  fastZero(tasInputLog, 40000)
  fastZero(tasState + TAS_EVENT_LOG_BASE, TAS_EVENT_LOG_BYTES)
  fastZero(tasCoords, 40000 * 12)
  local playCoords = safeAddr("tasPlayCoords")
  if playCoords and playCoords ~= 0 then
    fastZero(playCoords, 40000 * 12)
  end

  -- Clear header
  writeInteger(tasState + 0x00, 0)  -- mode off
  writeInteger(tasState + 0x04, -1) -- record start frame (latched by cave)
  writeInteger(tasState + 0x08, 0)  -- count
  writeInteger(tasState + 0x0C, 0)  -- playback pos
  writeInteger(tasState + 0x18, 0)  -- prev mask
  writeInteger(tasState + 0x30, 6)  -- inject_mode=6 (proven zero-drift config)
  writeInteger(tasState + 0x5B0, 2) -- force_direct=2 (proven zero-drift config)
  writeInteger(tasState + 0x34, -1) -- last replay frame gate
  writeInteger(tasState + 0x38, -1) -- play_start_frame
  writeInteger(tasState + 0x3C, -1) -- play_coords_index
  writeInteger(tasState + 0x40, -1) -- last_rec_offset dedup guard
  writeInteger(tasState + 0x44, -1) -- last_play_index dedup guard
  writeInteger(tasState + 0x48, 0)  -- anchor_z_bits (cleared for recording)
  writeInteger(tasState + 0x4C, 0)  -- rec_first_move (cleared for recording)
  writeInteger(tasState + 0x50, 0)  -- debug
  writeInteger(tasState + 0xD4, 0)  -- src1_wm_force_latch reset
  writeInteger(tasState + 0xD8, 0)  -- postpump_injected reset
  writeInteger(tasState + 0xDC, 0)  -- diag_rec_direct_down_total reset
  writeInteger(tasState + 0xE0, 0)  -- diag_rec_direct_up_total reset
  writeInteger(tasState + 0xE4, 0)  -- diag_rec_prepump_mask reset
  writeInteger(tasState + 0xE8, 0)  -- diag_rec_postpump_mask reset
  writeInteger(tasState + 0xEC, 0)  -- diag_rec_buf_changed_in_pump reset
  writeInteger(tasState + 0xF0, 0)  -- diag_rec_buf_changed_post_pump reset
  writeInteger(tasState + 0xF4, 0)  -- diag_rec_direct_last_ret reset
  writeInteger(tasState + 0xF8, 0)  -- diag_m3_pump_writes reset
  writeInteger(tasState + 0xFC, 0)  -- diag_m3_cave2_prebuf reset
  writeInteger(tasState + 0x5C, TAS_22P_INPUT_SOURCE)
  writeInteger(tasState + 0x60, 0)  -- rec_wm_live_mask reset
  writeInteger(tasState + 0x64, 0)  -- rec_event_count reset
  writeInteger(tasState + 0x68, 0)  -- play_event_pos reset
  writeInteger(tasState + 0x6C, 0)  -- rec_dispatch_seq reset
  writeInteger(tasState + 0x70, -1) -- rec_last_frame_seen reset
  writeInteger(tasState + 0x74, 0)  -- rec_event_overflow_count reset
  writeInteger(tasState + 0x78, 0)  -- play_event_miss_count reset
  writeInteger(tasState + 0x94, 0)  -- diag_post_transitions reset
  writeInteger(tasState + 0x98, 0)  -- diag_post_frames reset
  writeInteger(tasState + 0x9C, -1) -- pre_frame_gate reset
  writeInteger(tasState + 0xA0, 0)  -- diag_pump_hits reset
  writeInteger(tasState + 0xA4, 0)  -- diag_mode5_wm_hits reset
  writeInteger(tasState + 0xA8, 0)  -- diag_rec_fullwm_inject_count reset
  writeInteger(tasState + 0xAC, 0)  -- diag_play_fullwm_entries reset
  writeInteger(tasState + 0xB0, 0)  -- diag_play_msgcap_null_fallbacks reset
  writeInteger(tasState + 0xB4, 0)  -- diag_mode5_ret_hits reset
  writeInteger(tasState + 0xB8, 0)  -- diag_rec_wm_key_hits reset
  writeInteger(tasState + 0xBC, 0)  -- diag_rec_wm_eat_hits reset
  writeInteger(tasState + 0xC0, 0)  -- diag_direct_down_hits reset
  writeInteger(tasState + 0xC4, 0)  -- diag_direct_up_hits reset
  writeInteger(tasState + 0xC8, 0)  -- diag_direct_last_ret reset
  writeInteger(tasState + 0xCC, 0)  -- diag_direct_ret_hits reset
  writeInteger(tasState + 0xD0, 0)  -- diag_rec_wm_inject_bypass_hits reset
  writeInteger(tasState + 0x600, 0) -- mode12_carrier_posts reset
  writeInteger(tasState + 0x604, -1) -- mode12_carrier_last_frame reset
  writeInteger(tasState + 0x608, 0) -- mode12_carrier_last_count reset
  writeInteger(tasState + 0x60C, 0) -- mode12_last_wrapper_ctx reset
  writeInteger(tasState + 0x620, 0) -- rec_prepump_gaks_mask reset
  -- Segment fields reset (fresh recording = segment 0)
  writeInteger(tasState + 0x700, 0)  -- segment_index = 0
  writeInteger(tasState + 0x704, 0)  -- segment_start_frame = 0
  writeInteger(tasState + 0x708, 0)  -- continue_from_frame = 0 (disabled)
  writeInteger(tasState + 0x70C, 0)  -- segment_count = 0
  writeInteger(tasState + 0x710, 0)  -- snapshot_size = 0
  writeInteger(tasState + 0x714, 0)  -- snapshot_flags = 0

  -- Clear replay pointers so sendF5 doesn't read stale frame data
  writeInteger(tasState + 0x2C, 0)  -- cave replay ptr
  writeInteger(tasState + 0x1C, 0)  -- cave player ptr
  local rc = safeAddr("replayCapture")
  if rc and rc ~= 0 then writeInteger(rc, 0) end

  releaseAllKeys()
  writeInteger(tasState + 0x520, 0)  -- fft OFF (proven zero-drift config)
  writeInteger(tasState + 0x530, 0)  -- tick_log_index reset
  writeInteger(tasState + 0x648, 0)  -- tick_replay_mode OFF (fft=0 means natural ticks)
  waitForRestart(function(_frame)
    writeInteger(tasState + 0x00, 1)      -- mode = RECORDING
    lblStatus.Caption = "Status: RECORDING"
  end)
end

btnStop.OnClick = function()
  -- Pico cleanup
  if _G._picoPlayTimer then
    _G._picoPlayTimer.Enabled = false
    _G._picoPlayTimer.destroy()
    _G._picoPlayTimer = nil
  end
  if _G._picoSerial then
    _G._picoSerial.releaseAll()
    _G._picoSerial.close()
    _G._picoSerial = nil
  end
  releaseAllKeys()
  writeInteger(tasState + 0x00, 0)  -- mode = OFF
  writeInteger(tasState + 0x520, 0)  -- force fixed ticks OFF
  writeInteger(tasState + 0x648, 0)  -- tick_replay_mode OFF
  -- Clear replayCapture so Cave 1 picks up a fresh pointer (avoids stale deref)
  local rc = safeAddr("replayCapture")
  if rc and rc ~= 0 then writeInteger(rc, 0) end
  writeInteger(tasState + 0x18, 0)  -- prev mask
  writeInteger(tasState + 0x34, -1) -- frame gate reset
  writeInteger(tasState + 0x60, 0)  -- rec_wm_live_mask reset
  writeInteger(tasState + 0x68, 0)  -- play_event_pos reset
  writeInteger(tasState + 0x78, 0)  -- play_event_miss_count reset
  writeInteger(tasState + 0x94, 0)  -- diag_post_transitions reset
  writeInteger(tasState + 0x98, 0)  -- diag_post_frames reset
  writeInteger(tasState + 0x9C, -1) -- pre_frame_gate reset
  writeInteger(tasState + 0xA0, 0)  -- diag_pump_hits reset
  writeInteger(tasState + 0xA4, 0)  -- diag_mode5_wm_hits reset
  writeInteger(tasState + 0xA8, 0)  -- diag_rec_fullwm_inject_count reset
  writeInteger(tasState + 0xAC, 0)  -- diag_play_fullwm_entries reset
  writeInteger(tasState + 0xB0, 0)  -- diag_play_msgcap_null_fallbacks reset
  writeInteger(tasState + 0xB4, 0)  -- diag_mode5_ret_hits reset
  writeInteger(tasState + 0xB8, 0)  -- diag_rec_wm_key_hits reset
  writeInteger(tasState + 0xBC, 0)  -- diag_rec_wm_eat_hits reset
  writeInteger(tasState + 0xC0, 0)  -- diag_direct_down_hits reset
  writeInteger(tasState + 0xC4, 0)  -- diag_direct_up_hits reset
  writeInteger(tasState + 0xC8, 0)  -- diag_direct_last_ret reset
  writeInteger(tasState + 0xCC, 0)  -- diag_direct_ret_hits reset
  writeInteger(tasState + 0xD0, 0)  -- diag_rec_wm_inject_bypass_hits reset
  writeInteger(tasState + 0x600, 0) -- mode12_carrier_posts reset
  writeInteger(tasState + 0x604, -1) -- mode12_carrier_last_frame reset
  writeInteger(tasState + 0x608, 0) -- mode12_carrier_last_count reset
  writeInteger(tasState + 0x60C, 0) -- mode12_last_wrapper_ctx reset
  writeInteger(tasState + 0x5D8, 0) -- play_ev_use_rec_msg_args reset
  lblStatus.Caption = "Status: STOPPED"
end

btnPlay.OnClick = function()
  local count = readInteger(tasState + 0x08)
  if count == 0 then
    lblStatus.Caption = "Status: NO RECORDING"
    return
  end

  -- Proven zero-drift config (SSB-21 acceptance test)
  local playInjectMode = 6   -- pure buffer write
  local playInputSource = 0  -- DI buffer sample

  resetMaxDrift()

  -- Zero play coords buffer so stale data doesn't pollute drift
  local playCoords = safeAddr("tasPlayCoords")
  if playCoords and playCoords ~= 0 then
    fastZero(playCoords, count * 12)
  end

  writeInteger(tasState + 0x0C, 0)  -- playback position = 0
  writeInteger(tasState + 0x18, 0)  -- prev mask = 0
  writeInteger(tasState + 0x30, playInjectMode)
  writeInteger(tasState + 0x34, -1) -- frame gate reset
  writeInteger(tasState + 0x38, -1) -- play_start_frame pending restart
  writeInteger(tasState + 0x3C, -1) -- play_coords_index pending publish
  writeInteger(tasState + 0x40, -1) -- last_rec_offset dedup guard
  writeInteger(tasState + 0x44, -1) -- last_play_index dedup guard
  writeInteger(tasState + 0x5C, playInputSource)
  writeInteger(tasState + 0x8C, 0)  -- play_buf_readback reset
  writeInteger(tasState + 0x90, 0)  -- play_buf_mismatch reset
  writeInteger(tasState + 0x60, 0)  -- rec_wm_live_mask reset
  writeInteger(tasState + 0x68, 0)  -- play_event_pos reset
  writeInteger(tasState + 0x78, 0)  -- play_event_miss_count reset
  writeInteger(tasState + 0x94, 0)  -- diag_post_transitions reset
  writeInteger(tasState + 0x98, 0)  -- diag_post_frames reset
  writeInteger(tasState + 0x9C, -1) -- pre_frame_gate reset
  writeInteger(tasState + 0xA0, 0)  -- diag_pump_hits reset
  writeInteger(tasState + 0xA4, 0)  -- diag_mode5_wm_hits reset
  writeInteger(tasState + 0xA8, 0)  -- diag_rec_fullwm_inject_count reset
  writeInteger(tasState + 0xAC, 0)  -- diag_play_fullwm_entries reset
  writeInteger(tasState + 0xB0, 0)  -- diag_play_msgcap_null_fallbacks reset
  writeInteger(tasState + 0xB4, 0)  -- diag_mode5_ret_hits reset
  writeInteger(tasState + 0xC0, 0)  -- diag_direct_down_hits reset
  writeInteger(tasState + 0xC4, 0)  -- diag_direct_up_hits reset
  writeInteger(tasState + 0xC8, 0)  -- diag_direct_last_ret reset
  writeInteger(tasState + 0xCC, 0)  -- diag_direct_ret_hits reset
  writeInteger(tasState + 0xF8, 0)  -- diag_m3_pump_writes reset
  writeInteger(tasState + 0xFC, 0)  -- diag_m3_cave2_prebuf reset
  writeInteger(tasState + 0x500, TAS_POSTMSG_LOOKAHEAD)  -- mode-8 lookAhead
  writeInteger(tasState + 0x504, 0)  -- diag_postmsg_calls reset
  writeInteger(tasState + 0x600, 0)  -- mode12_carrier_posts reset
  writeInteger(tasState + 0x604, -1) -- mode12_carrier_last_frame reset
  writeInteger(tasState + 0x608, 0)  -- mode12_carrier_last_count reset
  writeInteger(tasState + 0x60C, 0)  -- mode12_last_wrapper_ctx reset
  writeInteger(tasState + 0x5D8, 1)  -- use_rec_msg_args (proven zero-drift config)
  writeInteger(tasState + 0x5B0, 2)  -- force_direct=2 (BB3B10 observer calls during PLAY)
  writeInteger(tasState + 0x508, chkPosLock.Checked and 1 or 0)  -- position lock (Cave 4)
  writeInteger(tasState + 0x50C, 0)  -- poslock diag counter reset

  -- Movement-detection alignment: find first frame where Z changes in recording
  local recFirstMove = -1
  local initZ_bits = readInteger(tasCoords + 8)  -- Z of frame 0
  for i = 1, count - 1 do
    local z_bits = readInteger(tasCoords + i * 12 + 8)
    if z_bits ~= initZ_bits then
      recFirstMove = i
      break
    end
  end

  -- self_capture=false: use fixed start frame from REC (proven zero-drift config)
  local recStartFrame = readInteger(tasState + 0x04) or 0
  writeInteger(tasState + 0x38, recStartFrame) -- fixed play_start_frame from REC
  writeInteger(tasState + 0x48, 0)             -- anchor_z_bits disabled (no self-capture)
  writeInteger(tasState + 0x4C, recFirstMove)  -- rec_first_move (diagnostic only)

  -- Refresh hwnd/PostMessage in case they changed
  local h = findWindow(nil, "Supreme Snowboarding")
  if not h or h == 0 then
    h = findWindow(nil, "Supreme Snowboarding Copyright (C) 1999 by Housemarque, Inc.")
  end
  if not h or h == 0 then h = findWindow("Supreme", nil) end
  hwnd = h
  writeInteger(tasState + 0x10, hwnd)
  writeInteger(tasState + 0x14, getAddress("user32.PostMessageA"))
  writeInteger(tasState + 0x518, getAddress("user32.SendMessageA"))
  tasPlayCoords = safeAddr("tasPlayCoords") or 0

  -- Clear replay pointers so sendF5 doesn't read stale frame data
  writeInteger(tasState + 0x2C, 0)  -- cave replay ptr
  writeInteger(tasState + 0x1C, 0)  -- cave player ptr
  local rc = safeAddr("replayCapture")
  if rc and rc ~= 0 then writeInteger(rc, 0) end

  -- Close Pico serial before playback (proven zero-drift config: Pico closed during PLAY)
  if _G._picoSerial then
    pcall(function() _G._picoSerial.releaseAll() end)
    pcall(function() _G._picoSerial.close() end)
    _G._picoSerial = nil
  end

  releaseAllKeys()
  writeInteger(tasState + 0x520, 0)  -- fft OFF (proven zero-drift config)
  writeInteger(tasState + 0x530, 0)  -- tick_log_index reset
  writeInteger(tasState + 0x648, 0)  -- tick_replay_mode OFF (fft=0 means natural ticks)
  waitForRestart(function(_frame)
    -- Arm-wait: wait for frame to reach recStartFrame before enabling PLAY
    if recStartFrame > 0 then
      local deadline = os.clock() + 10  -- 10s timeout
      while os.clock() < deadline do
        local _, _, curFrame = getPlayerAndFrame()
        if curFrame and curFrame >= recStartFrame then break end
        sleep(10)
      end
    end
    writeInteger(tasState + 0x34, -1)     -- process first frame immediately
    writeInteger(tasState + 0x00, 2)      -- mode = PLAYBACK
    lblStatus.Caption = "Status: PLAYING"
  end)
end

btnDump.OnClick = function()
  local count = readInteger(tasState + 0x08)
  local recFirstMove = readInteger(tasState + 0x4C) or 0
  local eventCount = readInteger(tasState + 0x64) or 0
  local eventOverflow = readInteger(tasState + 0x74) or 0
  local playEventMiss = readInteger(tasState + 0x78) or 0
  local playCoords = safeAddr("tasPlayCoords") or 0
  local recInputSrc = readInteger(tasState + 0x5C) or -1
  local diagBuf = readInteger(tasState + 0x84) or -1
  local diagWm = readInteger(tasState + 0x88) or -1
  local diagPostTransitions = readInteger(tasState + 0x94) or 0
  local diagPostFrames = readInteger(tasState + 0x98) or 0
  local diagPreFrameGate = readInteger(tasState + 0x9C) or -1
  local diagPumpHits = readInteger(tasState + 0xA0) or 0
  local diagMode5WmHits = readInteger(tasState + 0xA4) or 0
  local diagRecFullwmInjCount = readInteger(tasState + 0xA8) or 0
  local diagMode5LastVk = readInteger(tasState + 0xAC) or 0
  local diagMode5LastRet = readInteger(tasState + 0xB0) or 0
  local diagMode5RetHits = readInteger(tasState + 0xB4) or 0
  local diagRecWmHits = readInteger(tasState + 0xB8) or 0
  local diagRecWmEatHits = readInteger(tasState + 0xBC) or 0
  local diagRecWmInjectBypassHits = readInteger(tasState + 0xD0) or 0
  local diagRecWmLeakHits = diagRecWmHits - diagRecWmEatHits - diagRecWmInjectBypassHits
  if diagRecWmLeakHits < 0 then diagRecWmLeakHits = 0 end
  local diagDirectDownHits = readInteger(tasState + 0xC0) or 0
  local diagDirectUpHits = readInteger(tasState + 0xC4) or 0
  local diagDirectLastRet = readInteger(tasState + 0xC8) or 0
  local diagDirectRetHits = readInteger(tasState + 0xCC) or 0
  local result = "============ BEGIN DUMP ============\n"
  result = result .. string.format(
    "Recording: %d frames (%.2fs)  firstMove=%d  events=%d overflow=%d playEventMiss=%d\n",
    count, count / 100.0, recFirstMove, eventCount, eventOverflow, playEventMiss
  )
  local playBufReadback = readInteger(tasState + 0x8C) or -1
  local playBufMismatch = readInteger(tasState + 0x90) or -1
  result = result .. string.format(
    "recInputSrc=%d  lastDiagBuf=0x%02X  lastDiagWm=0x%02X  playBufMismatch=%d  lastReadback=0x%02X\n",
    recInputSrc, diagBuf, diagWm, playBufMismatch, playBufReadback
  )
  result = result .. string.format(
    "mode5Diag: pumpHits=%d  postFrames=%d  postTransitions=%d  preFrameGate=%d  wmHits=%d  fullwmInjCount=%d  lastVk=0x%X  lastRet=0x%X  retHits=%d\n\n",
    diagPumpHits, diagPostFrames, diagPostTransitions, diagPreFrameGate, diagMode5WmHits, diagRecFullwmInjCount, diagMode5LastVk, diagMode5LastRet, diagMode5RetHits
  )
  result = result .. string.format(
    "recWmDiag: wmKeyHits=%d  eatHits=%d  injectBypassHits=%d  leakHits=%d\n\n",
    diagRecWmHits, diagRecWmEatHits, diagRecWmInjectBypassHits, diagRecWmLeakHits
  )
  result = result .. string.format(
    "directDiag: downHits=%d  upHits=%d  lastRet=0x%X  retHits=%d\n",
    diagDirectDownHits, diagDirectUpHits, diagDirectLastRet, diagDirectRetHits
  )

  -- Timing diagnostics: where does real keyboard input arrive?
  local recDirectDownTotal = readInteger(tasState + 0xDC) or 0
  local recDirectUpTotal = readInteger(tasState + 0xE0) or 0
  local recPrepumpMask = readInteger(tasState + 0xE4) or 0
  local recPostpumpMask = readInteger(tasState + 0xE8) or 0
  local recBufChangedPump = readInteger(tasState + 0xEC) or 0
  local recBufChangedPostPump = readInteger(tasState + 0xF0) or 0
  local recDirectLastRet = readInteger(tasState + 0xF4) or 0
  result = result .. string.format(
    "recTimingDiag: directDown=%d directUp=%d lastRet=0x%X\n" ..
    "  lastPrePumpMask=0x%02X lastPostPumpMask=0x%02X\n" ..
    "  bufChangedInPump=%d  bufChangedPumpToCave2=%d\n\n",
    recDirectDownTotal, recDirectUpTotal, recDirectLastRet,
    recPrepumpMask, recPostpumpMask,
    recBufChangedPump, recBufChangedPostPump
  )

  -- Direct playback diagnostics
  local playDirectEntries = readInteger(tasState + 0xF8) or 0
  local playDirectCalls = readInteger(tasState + 0xFC) or 0
  if playDirectEntries > 0 or playDirectCalls > 0 then
    result = result .. string.format(
      "playDirectDiag: entries=%d  keyCalls=%d\n\n",
      playDirectEntries, playDirectCalls
    )
  end

  -- Position lock diagnostics
  local posLockEnabled = readInteger(tasState + 0x508) or 0
  local posLockHits = readInteger(tasState + 0x50C) or 0
  result = result .. string.format(
    "posLock: enabled=%d  hits=%d\n\n",
    posLockEnabled, posLockHits
  )

  -- Input transitions
  local prev = 0
  local transitions = 0
  local firstInput = -1
  for i = 0, count - 1 do
    local b = readBytes(tasInputLog + i, 1)
    if firstInput < 0 and b ~= 0 then firstInput = i end
    if b ~= prev then
      transitions = transitions + 1
      result = result .. string.format("Frame %5d: %s (0x%02X)\n",
        i, bitmaskToString(b), b)
      prev = b
    end
  end
  result = result .. string.format("\nTransitions: %d  firstInput: %d\n", transitions, firstInput)

  -- Position comparison (if play coords exist)
  if playCoords ~= 0 then
    local maxD, maxI = 0, -1
    local firstD = -1
    local fm = math.max(0, recFirstMove)
    local lastPlayIndex = readInteger(tasState + 0x44) or -1
    -- Validity gate: 0xFFFFFFFF means playback never ran
    if lastPlayIndex < 0 or lastPlayIndex >= 0x7FFFFFFF then
      result = result .. "\nPLAYBACK_NOT_STARTED (lastPlayIndex=0xFFFFFFFF) — no drift data available.\n"
      result = result .. "\n============ END DUMP ============\n"
      print(result)
      lblStatus.Caption = string.format("Dumped %d frames, %d transitions (no playback)", count, transitions)
      return
    end
    local driftEnd = count - 1
    if lastPlayIndex >= fm and lastPlayIndex < driftEnd then
      driftEnd = lastPlayIndex
    end

    -- Scan for drift
    if driftEnd >= fm then
      for i = fm, driftEnd do
        local rx = readFloat(tasCoords + i*12) or 0
        local ry = readFloat(tasCoords + i*12+4) or 0
        local rz = readFloat(tasCoords + i*12+8) or 0
        local px = readFloat(playCoords + i*12) or 0
        local py = readFloat(playCoords + i*12+4) or 0
        local pz = readFloat(playCoords + i*12+8) or 0
        local dx,dy,dz = px-rx, py-ry, pz-rz
        local d = math.sqrt(dx*dx + dy*dy + dz*dz)
        if d > 1e-6 and firstD < 0 then firstD = i end
        if d > maxD then maxD = d; maxI = i end
      end
    else
      firstD = -1
      maxD = 0
      maxI = -1
    end

    result = result .. string.format("\nDrift: firstDrift=%d  maxDrift=%.9f at frame %d\n", firstD, maxD, maxI)
    result = result .. string.format("DriftWindow: firstMove=%d  lastPlayIndex=%d  comparedEnd=%d\n", fm, lastPlayIndex, driftEnd)

    -- Show detail around first drift and at regular intervals
    if firstD > 0 then
      result = result .. "\n-- Around first drift --\n"
      for i = math.max(fm, firstD - 2), math.min(firstD + 5, driftEnd) do
        local rx = readFloat(tasCoords + i*12) or 0
        local ry = readFloat(tasCoords + i*12+4) or 0
        local rz = readFloat(tasCoords + i*12+8) or 0
        local px = readFloat(playCoords + i*12) or 0
        local py = readFloat(playCoords + i*12+4) or 0
        local pz = readFloat(playCoords + i*12+8) or 0
        local dx,dy,dz = px-rx, py-ry, pz-rz
        local d = math.sqrt(dx*dx + dy*dy + dz*dz)
        local b = readBytes(tasInputLog + i, 1) or 0
        result = result .. string.format("  [%d] %s d=%.9f  dXYZ=(%.6f, %.6f, %.6f)\n",
          i, bitmaskToString(b), d, dx, dy, dz)
      end
    end

    -- Sample at intervals
    result = result .. "\n-- Sampled positions --\n"
    if driftEnd >= fm then
      local step = math.max(1, math.floor((driftEnd - fm + 1) / 20))
      for i = fm, driftEnd, step do
        local rx = readFloat(tasCoords + i*12) or 0
        local ry = readFloat(tasCoords + i*12+4) or 0
        local rz = readFloat(tasCoords + i*12+8) or 0
        local px = readFloat(playCoords + i*12) or 0
        local py = readFloat(playCoords + i*12+4) or 0
        local pz = readFloat(playCoords + i*12+8) or 0
        local dx,dy,dz = px-rx, py-ry, pz-rz
        local d = math.sqrt(dx*dx + dy*dy + dz*dz)
        local b = readBytes(tasInputLog + i, 1) or 0
        result = result .. string.format("  [%d] %s d=%.6f  rec=(%.2f,%.2f,%.4f) play=(%.2f,%.2f,%.4f)\n",
          i, bitmaskToString(b), d, rx,ry,rz, px,py,pz)
      end
    end
  end

  result = result .. "\n============ END DUMP ============\n"
  print(result)
  lblStatus.Caption = string.format("Dumped %d frames, %d transitions", count, transitions)
end

-- ============================================================================
-- STEP 5B: Self-Test (TEST button) — 4-gate verification
-- ============================================================================
-- Runs an automated REC/PLAY cycle to verify zero drift.
-- Gate 0: REC with steering, verify player moves (transitions > 0)
-- Gate 1: Verify non-zero input detected (firstInputMove != -1)
-- Gate 2: PLAY from recorded input, verify steering replays
-- Gate 3: Compare REC vs PLAY coordinates, verify zero drift (maxDrift == 0.0)
--
-- The test uses a timer-driven state machine to avoid blocking CE's UI thread.
-- Requires: caves installed, game running + focused, Pico plugged in.

local selfTestTimer = nil
local SELFTEST_MAX_TICKS = 500  -- record 500 ticks (~5 seconds of gameplay)
local SELFTEST_STEER_TICKS = 68 -- ticks per steering phase (~680ms at 100 ticks/s)

local function selfTestCleanup(reason)
  writeInteger(tasState + 0x520, 0)  -- force fixed ticks OFF
  writeInteger(tasState + 0x00, 0)   -- mode OFF
  writeInteger(tasState + 0x648, 0)  -- tick_replay_mode OFF
  if _G._picoSerial then
    pcall(function() _G._picoSerial.releaseAll() end)
    pcall(function() _G._picoSerial.close() end)
    _G._picoSerial = nil
  end
  releaseAllKeys()
  if selfTestTimer then
    pcall(function() selfTestTimer.Enabled = false end)
    pcall(function() selfTestTimer.destroy() end)
    selfTestTimer = nil
  end
end

btnTest.OnClick = function()
  if selfTestTimer then
    selfTestCleanup("cancelled")
    lblStatus.Caption = "Status: TEST CANCELLED"
    lblTestResult.Caption = "Test: cancelled by user"
    return
  end

  -- Disable other buttons during test
  btnRec.Enabled = false
  btnPlay.Enabled = false
  btnDump.Enabled = false

  resetMaxDrift()
  lblTestResult.Caption = "Test: starting..."
  lblTestResult.Font.Color = 0x000000

  -- State machine
  local phase = "init_rec"   -- init_rec -> f5_rec -> arm_rec -> steer -> wait_rec -> read_rec ->
                              -- init_play -> f5_play -> arm_play -> wait_play -> evaluate
  local steerStep = 0        -- 0=neutral, 1=LEFT, 2=RIGHT, 3=LEFT, 4=RIGHT, 5=released
  local steerTarget = 0      -- tick count target for current steer phase
  local recX = {}
  local recZ = {}
  local recCount = 0
  local recStartFrame = 0
  local recTransitions = 0
  local recFirstInputMove = -1
  local f5Phase = 0          -- sub-phase for F5 restart
  local f5ok = false
  local f5frame = 0
  local waitStart = 0
  local gateResults = { false, false, false, false }
  local gateMessages = { "---", "---", "---", "---" }
  local picoPort = PICO_COM_PORT

  -- Open Pico serial for steering
  local function openPico()
    if _G._picoSerial then return true end
    local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
    for _, port in ipairs({picoPort, picoPort-1, picoPort-2}) do
      if port and port > 0 then
        if pico.open(port) then
          _G._picoSerial = pico
          return true
        end
        pico.close()
      end
    end
    return false
  end

  -- REC init helper (same setup as btnRec.OnClick)
  local function initRecState()
    fastZero(tasInputLog, SELFTEST_MAX_TICKS + 100)
    fastZero(tasState + TAS_EVENT_LOG_BASE, TAS_EVENT_LOG_BYTES)
    fastZero(tasCoords, (SELFTEST_MAX_TICKS + 100) * 12)
    local pc = safeAddr("tasPlayCoords")
    if pc and pc ~= 0 then fastZero(pc, (SELFTEST_MAX_TICKS + 100) * 12) end
    writeInteger(tasState + 0x00, 0)
    writeInteger(tasState + 0x04, -1)
    writeInteger(tasState + 0x08, 0)
    writeInteger(tasState + 0x0C, 0)
    writeInteger(tasState + 0x18, 0)
    writeInteger(tasState + 0x30, 6)   -- inject_mode=6
    writeInteger(tasState + 0x5B0, 2)  -- force_direct=2
    writeInteger(tasState + 0x34, -1)
    writeInteger(tasState + 0x38, -1)
    writeInteger(tasState + 0x3C, -1)
    writeInteger(tasState + 0x40, -1)
    writeInteger(tasState + 0x44, -1)
    writeInteger(tasState + 0x48, 0)
    writeInteger(tasState + 0x4C, 0)
    writeInteger(tasState + 0x50, 0)
    writeInteger(tasState + 0x5C, 0)   -- input_source=0
    writeInteger(tasState + 0x64, 0)   -- rec_event_count
    writeInteger(tasState + 0x68, 0)   -- play_event_pos
    writeInteger(tasState + 0x74, 0)   -- rec_event_overflow
    writeInteger(tasState + 0x78, 0)   -- play_event_miss
    writeInteger(tasState + 0x520, 0)  -- fft OFF
    writeInteger(tasState + 0x530, 0)
    writeInteger(tasState + 0x648, 0)
    writeInteger(tasState + 0x2C, 0)
    writeInteger(tasState + 0x1C, 0)
    local rc = safeAddr("replayCapture")
    if rc and rc ~= 0 then writeInteger(rc, 0) end
  end

  -- PLAY init helper (same setup as btnPlay.OnClick)
  local function initPlayState(count)
    local pc = safeAddr("tasPlayCoords")
    if pc and pc ~= 0 then fastZero(pc, count * 12) end
    writeInteger(tasState + 0x0C, 0)
    writeInteger(tasState + 0x18, 0)
    writeInteger(tasState + 0x30, 6)   -- inject_mode=6
    writeInteger(tasState + 0x34, -1)
    writeInteger(tasState + 0x38, -1)
    writeInteger(tasState + 0x3C, -1)
    writeInteger(tasState + 0x40, -1)
    writeInteger(tasState + 0x44, -1)
    writeInteger(tasState + 0x5C, 0)   -- input_source=0
    writeInteger(tasState + 0x68, 0)
    writeInteger(tasState + 0x78, 0)
    writeInteger(tasState + 0x5D8, 1)  -- use_rec_msg_args
    writeInteger(tasState + 0x5B0, 2)  -- force_direct=2
    writeInteger(tasState + 0x508, 0)  -- no poslock
    writeInteger(tasState + 0x520, 0)  -- fft OFF
    writeInteger(tasState + 0x530, 0)
    writeInteger(tasState + 0x648, 0)
    writeInteger(tasState + 0x2C, 0)
    writeInteger(tasState + 0x1C, 0)
    local rc = safeAddr("replayCapture")
    if rc and rc ~= 0 then writeInteger(rc, 0) end
    -- Set play_start_frame from recording
    local rs = readInteger(tasState + 0x04) or 0
    writeInteger(tasState + 0x38, rs)
    writeInteger(tasState + 0x48, 0)
    -- Find recFirstMove for play alignment
    local initZ_bits = readInteger(tasCoords + 8)
    local rfm = -1
    for i = 1, count - 1 do
      local z_bits = readInteger(tasCoords + i * 12 + 8)
      if z_bits ~= initZ_bits then rfm = i; break end
    end
    writeInteger(tasState + 0x4C, rfm)
    -- Refresh hwnd/PostMessage
    local h = findWindow(nil, "Supreme Snowboarding")
    if not h or h == 0 then h = findWindow(nil, "Supreme Snowboarding Copyright (C) 1999 by Housemarque, Inc.") end
    if not h or h == 0 then h = findWindow("Supreme", nil) end
    hwnd = h
    writeInteger(tasState + 0x10, hwnd)
    writeInteger(tasState + 0x14, getAddress("user32.PostMessageA"))
    writeInteger(tasState + 0x518, getAddress("user32.SendMessageA"))
  end

  local function finishTest()
    selfTestCleanup("done")
    btnRec.Enabled = true
    btnPlay.Enabled = true
    btnDump.Enabled = true
    local allPass = gateResults[1] and gateResults[2] and gateResults[3] and gateResults[4]
    local summary = string.format("G0:%s G1:%s G2:%s G3:%s",
      gateResults[1] and "PASS" or "FAIL",
      gateResults[2] and "PASS" or "FAIL",
      gateResults[3] and "PASS" or "FAIL",
      gateResults[4] and "PASS" or "FAIL")
    if allPass then
      lblTestResult.Caption = "Test: ALL PASS  " .. summary
      lblTestResult.Font.Color = 0x00AA00  -- green
      lblStatus.Caption = "Status: SELF-TEST PASSED"
    else
      lblTestResult.Caption = "Test: FAIL  " .. summary
      lblTestResult.Font.Color = 0x0000FF  -- red
      -- Show first failure detail
      for i = 1, 4 do
        if not gateResults[i] then
          lblStatus.Caption = "Status: Gate " .. (i-1) .. " FAIL: " .. gateMessages[i]
          break
        end
      end
    end
  end

  local function failTest(msg)
    selfTestCleanup("failed")
    btnRec.Enabled = true
    btnPlay.Enabled = true
    btnDump.Enabled = true
    lblTestResult.Caption = "Test: ERROR - " .. msg
    lblTestResult.Font.Color = 0x0000FF
    lblStatus.Caption = "Status: TEST ERROR"
  end

  selfTestTimer = createTimer(nil)
  selfTestTimer.Interval = 100

  selfTestTimer.OnTimer = function()
    local ok, err = pcall(function()

    -- === PHASE: init_rec ===
    if phase == "init_rec" then
      lblStatus.Caption = "Status: TEST - opening Pico..."
      if not openPico() then
        failTest("Pico open failed on COM" .. picoPort)
        return
      end
      lblStatus.Caption = "Status: TEST - init REC..."
      initRecState()
      releaseAllKeys()
      phase = "f5_rec"
      f5Phase = 0
      selfTestTimer.Interval = 100
      return
    end

    -- === PHASE: f5_rec (send F5 to restart race for recording) ===
    if phase == "f5_rec" then
      if f5Phase == 0 then
        selfTestTimer.Enabled = false
        -- Close _picoSerial before F5 (sendF5 uses its own _picoF5 handle on same COM)
        if _G._picoSerial then
          pcall(function() _G._picoSerial.send(0x00) end)
          pcall(function() _G._picoSerial.close() end)
          _G._picoSerial = nil
        end
        lblStatus.Caption = "Status: TEST - restarting (REC)..."
        f5ok, f5frame = sendF5()
        if not f5ok then
          failTest("F5 failed for REC: " .. tostring(f5frame))
          return
        end
        -- Close F5 pico handle, reopen for steering
        if _G._picoF5 then
          pcall(function() _G._picoF5.send(0x00) end)
          pcall(function() _G._picoF5.close() end)
          _G._picoF5 = nil
        end
        sleep(200)
        if not openPico() then
          failTest("Pico reopen failed after F5")
          return
        end
        phase = "arm_rec"
        selfTestTimer.Interval = 50
        selfTestTimer.Enabled = true
        return
      end
    end

    -- === PHASE: arm_rec (enable REC mode) ===
    if phase == "arm_rec" then
      writeInteger(tasState + 0x00, 1)  -- mode = REC
      lblStatus.Caption = "Status: TEST - REC pre-roll..."
      steerStep = 0
      waitStart = os.clock()
      phase = "steer_preroll"
      return
    end

    -- === PHASE: steer_preroll (wait for 100 ticks before steering) ===
    if phase == "steer_preroll" then
      local rc = readInteger(tasState + 0x08) or 0
      if rc >= 100 then
        phase = "steer"
        steerStep = 1
        waitStart = os.clock()
        steerTarget = rc + SELFTEST_STEER_TICKS
        if _G._picoSerial then _G._picoSerial.send(0x01) end  -- LEFT
        lblStatus.Caption = "Status: TEST - steering LEFT..."
        return
      end
      if os.clock() - waitStart > 30 then
        failTest("REC pre-roll timeout (stuck at " .. rc .. " ticks)")
        return
      end
    end

    -- === PHASE: steer (Pico HID L/R/L/R alternating) ===
    if phase == "steer" then
      local rc = readInteger(tasState + 0x08) or 0
      if rc >= steerTarget then
        steerStep = steerStep + 1
        if steerStep == 2 then
          steerTarget = rc + SELFTEST_STEER_TICKS
          if _G._picoSerial then _G._picoSerial.send(0x02) end  -- RIGHT
          lblStatus.Caption = "Status: TEST - steering RIGHT..."
        elseif steerStep == 3 then
          steerTarget = rc + SELFTEST_STEER_TICKS
          if _G._picoSerial then _G._picoSerial.send(0x01) end  -- LEFT
          lblStatus.Caption = "Status: TEST - steering LEFT..."
        elseif steerStep == 4 then
          steerTarget = rc + SELFTEST_STEER_TICKS
          if _G._picoSerial then _G._picoSerial.send(0x02) end  -- RIGHT
          lblStatus.Caption = "Status: TEST - steering RIGHT..."
        else
          -- Done steering, release and wait for MAX ticks
          if _G._picoSerial then _G._picoSerial.send(0x00) end  -- release
          lblStatus.Caption = "Status: TEST - finishing REC..."
          phase = "wait_rec"
          waitStart = os.clock()
        end
      end
      if os.clock() - waitStart > 60 then
        failTest("Steering timeout at step " .. steerStep)
        return
      end
      return
    end

    -- === PHASE: wait_rec (wait for rec to reach SELFTEST_MAX_TICKS) ===
    if phase == "wait_rec" then
      local rc = readInteger(tasState + 0x08) or 0
      if rc >= SELFTEST_MAX_TICKS then
        writeInteger(tasState + 0x00, 0)  -- mode OFF
        phase = "read_rec"
        return
      end
      if os.clock() - waitStart > 60 then
        writeInteger(tasState + 0x00, 0)
        failTest("REC timeout at " .. rc .. "/" .. SELFTEST_MAX_TICKS)
        return
      end
    end

    -- === PHASE: read_rec (read recording, evaluate Gate 0 + Gate 1) ===
    if phase == "read_rec" then
      recCount = readInteger(tasState + 0x08) or 0
      recStartFrame = readInteger(tasState + 0x04) or 0
      -- Close Pico before playback (proven zero-drift config)
      if _G._picoSerial then
        pcall(function() _G._picoSerial.releaseAll() end)
        pcall(function() _G._picoSerial.close() end)
        _G._picoSerial = nil
      end
      -- Read REC coords
      for i = 0, recCount - 1 do
        recX[i] = readFloat(tasCoords + i * 12) or 0
        recZ[i] = readFloat(tasCoords + i * 12 + 8) or 0
      end
      -- Count transitions and find first input move
      recTransitions = 0
      recFirstInputMove = -1
      local prevM = -1
      for i = 0, recCount - 1 do
        local b = readBytes(tasInputLog + i, 1) or 0
        local v = b & 0x3F
        if v ~= prevM then
          recTransitions = recTransitions + 1
          if prevM >= 0 and recFirstInputMove < 0 and v ~= 0 then
            recFirstInputMove = i
          end
          prevM = v
        end
      end

      -- Gate 0: Player moves during REC (Z travel > 5 units)
      local travel = math.abs((recZ[recCount - 1] or 0) - (recZ[0] or 0))
      if travel > 5 then
        gateResults[1] = true
        gateMessages[1] = string.format("travel=%.1f", travel)
      else
        gateMessages[1] = string.format("travel=%.1f (need >5)", travel)
      end

      -- Gate 1: Steering detected (transitions > 1, firstInputMove != -1)
      if recTransitions > 1 and recFirstInputMove >= 0 then
        gateResults[2] = true
        gateMessages[2] = string.format("trans=%d first=%d", recTransitions, recFirstInputMove)
      else
        gateMessages[2] = string.format("trans=%d first=%d (need trans>1, first>=0)",
          recTransitions, recFirstInputMove)
      end

      if not gateResults[1] or not gateResults[2] then
        -- Early exit: no point running PLAY if REC is bad
        gateMessages[3] = "skipped (REC failed)"
        gateMessages[4] = "skipped (REC failed)"
        finishTest()
        return
      end

      lblStatus.Caption = "Status: TEST - init PLAY..."
      phase = "init_play"
      return
    end

    -- === PHASE: init_play (set up playback) ===
    if phase == "init_play" then
      initPlayState(recCount)
      releaseAllKeys()
      phase = "f5_play"
      f5Phase = 0
      return
    end

    -- === PHASE: f5_play (send F5 to restart race for playback) ===
    if phase == "f5_play" then
      selfTestTimer.Enabled = false
      lblStatus.Caption = "Status: TEST - restarting (PLAY)..."
      f5ok, f5frame = sendF5()
      if not f5ok then
        gateMessages[3] = "F5 failed: " .. tostring(f5frame)
        gateMessages[4] = "skipped (PLAY F5 failed)"
        finishTest()
        return
      end
      -- Close F5 pico handle (not needed during PLAY)
      if _G._picoF5 then
        pcall(function() _G._picoF5.send(0x00) end)
        pcall(function() _G._picoF5.close() end)
        _G._picoF5 = nil
      end
      -- Arm-wait: wait for frame to reach recStartFrame
      if recStartFrame > 0 then
        local deadline = os.clock() + 10
        while os.clock() < deadline do
          local _, _, curFrame = getPlayerAndFrame()
          if curFrame and curFrame >= recStartFrame then break end
          sleep(10)
        end
      end
      writeInteger(tasState + 0x34, -1)
      writeInteger(tasState + 0x00, 2)  -- mode = PLAY
      lblStatus.Caption = "Status: TEST - PLAYING..."
      waitStart = os.clock()
      phase = "wait_play"
      selfTestTimer.Interval = 50
      selfTestTimer.Enabled = true
      return
    end

    -- === PHASE: wait_play (wait for playback to reach recCount) ===
    if phase == "wait_play" then
      local pp = readInteger(tasState + 0x0C) or 0
      if pp >= recCount then
        writeInteger(tasState + 0x00, 0)  -- mode OFF
        phase = "evaluate"
        return
      end
      -- Also check if frame stalled (race ended)
      local _, _, rf = getPlayerAndFrame()
      rf = rf or 0
      if os.clock() - waitStart > 60 then
        writeInteger(tasState + 0x00, 0)
        gateMessages[3] = string.format("PLAY timeout at %d/%d", pp, recCount)
        gateMessages[4] = "skipped (PLAY timeout)"
        finishTest()
        return
      end
    end

    -- === PHASE: evaluate (compare REC vs PLAY, compute drift) ===
    if phase == "evaluate" then
      local playCoords = safeAddr("tasPlayCoords") or 0
      if playCoords == 0 then
        gateMessages[3] = "no tasPlayCoords symbol"
        gateMessages[4] = "skipped"
        finishTest()
        return
      end

      -- Gate 2: PLAY produced movement (play coords differ from origin)
      local playTravel = 0
      local playZ0 = readFloat(playCoords + 8) or 0
      local playZN = readFloat(playCoords + (recCount - 1) * 12 + 8) or 0
      playTravel = math.abs(playZN - playZ0)
      -- Also check play coords have transitions (steering replayed)
      local playTrans = 0
      local pprev = -1
      for i = 0, recCount - 1 do
        local px = readFloat(playCoords + i * 12) or 0
        -- Quantize to detect movement
        local qi = math.floor(px * 10 + 0.5)
        if qi ~= pprev and pprev >= 0 then playTrans = playTrans + 1 end
        pprev = qi
      end

      if playTravel > 5 and playTrans > 0 then
        gateResults[3] = true
        gateMessages[3] = string.format("travel=%.1f xTrans=%d", playTravel, playTrans)
      else
        gateMessages[3] = string.format("travel=%.1f xTrans=%d (need travel>5, xTrans>0)",
          playTravel, playTrans)
      end

      -- Gate 3: Zero drift (compare REC vs PLAY coordinates)
      local maxDriftX = 0
      local maxDriftZ = 0
      local maxDrift = 0
      local driftStart = readInteger(tasState + 0x4C) or 0  -- recFirstMove
      if driftStart < 1 then driftStart = 1 end
      for i = driftStart, recCount - 1 do
        local rx = readFloat(tasCoords + i * 12) or 0
        local rz = readFloat(tasCoords + i * 12 + 8) or 0
        local px = readFloat(playCoords + i * 12) or 0
        local pz = readFloat(playCoords + i * 12 + 8) or 0
        local dx = math.abs(px - rx)
        local dz = math.abs(pz - rz)
        if dx > maxDriftX then maxDriftX = dx end
        if dz > maxDriftZ then maxDriftZ = dz end
        local d = math.sqrt(dx*dx + dz*dz)
        if d > maxDrift then maxDrift = d end
      end

      if maxDrift < 0.001 then
        gateResults[4] = true
        gateMessages[4] = string.format("maxDrift=%.9f", maxDrift)
      else
        gateMessages[4] = string.format("maxDrift=%.6f dX=%.6f dZ=%.6f (need <0.001)",
          maxDrift, maxDriftX, maxDriftZ)
      end

      finishTest()
      return
    end

    end) -- pcall
    if not ok then
      failTest(tostring(err))
    end
  end -- OnTimer
end -- btnTest.OnClick

-- ============================================================================
-- STEP 6: Update Timer
-- ============================================================================

-- Crash detection state: track frame counter stalls
-- Config validation: check live tasState fields against proven zero-drift config
local function validateConfig()
  local mode = readInteger(tasState + 0x00) or 0
  if mode == 0 then return "Config: idle", 0x808080 end

  local im  = readInteger(tasState + 0x30)  or -1 -- inject_mode
  local fft = readInteger(tasState + 0x520) or -1 -- force_fixed_tick
  local fd  = readInteger(tasState + 0x5B0) or -1 -- force_direct
  local is  = readInteger(tasState + 0x5C)  or -1 -- input_source
  local urma = readInteger(tasState + 0x5D8) or -1 -- use_rec_msg_args

  local problems = {}
  if im ~= 6 then table.insert(problems, string.format("im=%d!=6", im)) end
  if fft ~= 0 then table.insert(problems, string.format("fft=%d!=0", fft)) end
  if fd ~= 2 then table.insert(problems, string.format("fd=%d!=2", fd)) end
  if is ~= 0 then table.insert(problems, string.format("is=%d!=0", is)) end
  if mode == 2 and urma ~= 1 then table.insert(problems, string.format("urma=%d!=1", urma)) end

  local modeStr = mode == 1 and "REC" or mode == 2 and "PLAY" or tostring(mode)
  if #problems == 0 then
    return string.format("Config: %s im=%d fft=%d fd=%d", modeStr, im, fft, fd), 0x00AA00
  else
    return string.format("Config: WARN %s", table.concat(problems, ", ")), 0x0000FF
  end
end

local crashDetect_lastFrame = -1
local crashDetect_stallCount = 0
local CRASH_STALL_THRESHOLD = 40  -- 40 ticks * 50ms = 2 seconds of no frame advance

tasTimer = createTimer(nil)
tasTimer.Interval = 50  -- 20 FPS update

tasTimer.OnTimer = function()
  if tasClosing then return end
  local ok2, err2 = pcall(function()
  local player, replay, raceFrame = getPlayerAndFrame()

  -- Frame stall detection: if frame counter stops while in REC or PLAY mode,
  -- the race ended (or the game crashed). Stop recording/playback gracefully.
  local mode = readInteger(tasState + 0x00) or 0
  if mode == 1 or mode == 2 then
    if raceFrame == crashDetect_lastFrame and raceFrame ~= 0 then
      crashDetect_stallCount = crashDetect_stallCount + 1
      if crashDetect_stallCount >= CRASH_STALL_THRESHOLD then
        writeInteger(tasState + 0x00, 0) -- force mode OFF
        writeInteger(tasState + 0x520, 0) -- force fixed ticks OFF
        writeInteger(tasState + 0x648, 0) -- tick_replay_mode OFF
        if _G._picoSerial then pcall(function() _G._picoSerial.releaseAll() end) end
        local recCount = readInteger(tasState + 0x08) or 0
        if mode == 1 then
          lblStatus.Caption = string.format("Status: RACE ENDED (rec %d frames)", recCount)
        else
          lblStatus.Caption = "Status: RACE ENDED (playback stopped)"
        end
        crashDetect_stallCount = 0
      end
    else
      crashDetect_stallCount = 0
    end
    crashDetect_lastFrame = raceFrame
  else
    crashDetect_stallCount = 0
    crashDetect_lastFrame = -1
  end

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
    local playStart = readInteger(tasState + 0x38) or 0
    tasFrame = (playStart > 0) and (raceFrame - playStart) or playPos
  end
  lblTasFrame.Caption = string.format("TAS:   frame %d  (%.2fs)", tasFrame, tasFrame / 100.0)

  -- Rec info
  lblRecInfo.Caption = string.format("Rec:   %d frames (%.2fs)", recCount, recCount / 100.0)

  -- REC safety diagnostics: warn if recording looks dead
  if mode == 1 and recCount >= 200 then
    local hasTransitions = false
    local prevByte = 0
    for i = 0, math.min(recCount - 1, 399) do
      local b = readBytes(tasInputLog + i, 1) or 0
      if b ~= prevByte then hasTransitions = true; break end
      prevByte = b
    end
    if not hasTransitions then
      local wmHits = readInteger(tasState + 0xB8) or 0
      local directDown = readInteger(tasState + 0xC0) or 0
      local directUp = readInteger(tasState + 0xC4) or 0
      if wmHits == 0 and directDown == 0 and directUp == 0 then
        lblStatus.Caption = "Status: REC WARNING - no input detected!"
        lblStatus.Font.Color = 0x0000FF -- red
      else
        lblStatus.Caption = "Status: REC WARNING - 0 transitions"
        lblStatus.Font.Color = 0x0000FF
      end
    else
      if lblStatus.Caption:find("REC WARNING") then
        lblStatus.Caption = "Status: RECORDING"
        lblStatus.Font.Color = 0x000000
      end
    end
  end

  -- Input display
  local mask = 0
  if mode == 1 then mask = debugMask
  elseif mode == 2 and playPos > 0 and playPos <= recCount then
    mask = readBytes(tasInputLog + playPos - 1, 1)
  end
  lblInput.Caption = string.format("Input: %s (0x%02X)", bitmaskToString(mask), mask)

  -- Coordinates
  if player and player ~= 0 then
    local ax = readFloat(player + 0xF8) or 0
    local ay = readFloat(player + 0xFC) or 0
    local az = readFloat(player + 0x100) or 0
    lblActual.Caption = string.format("Actual:   %.1f, %.1f, %.1f", ax, ay, az)

    if mode == 2 then
      -- Compare recorded vs playback coordinates captured by the cave.
      -- Use the cave's published index (the latest frame it finished writing).
      -- Skip pre-latch frames where play coords are zeros.
      local published = readInteger(tasState + 0x3C) or -1
      local recFirstMove = readInteger(tasState + 0x4C) or 0
      if tasPlayCoords ~= 0 and published >= recFirstMove and published >= 0 and published < recCount then
        local idx = published
        -- With poslock (Cave 4), playCoords[N] captures the position that Cave 4
        -- wrote in the PREVIOUS cycle (frame N-1's recorded coords). Account for
        -- this one-frame structural lag by comparing to recCoords[idx-1].
        local posLockOn = (readInteger(tasState + 0x508) or 0) == 1
        local cmpIdx = (posLockOn and idx > 0) and (idx - 1) or idx
        local off = tasCoords + (cmpIdx * 12)
        local ex = readFloat(off) or 0
        local ey = readFloat(off + 4) or 0
        local ez = readFloat(off + 8) or 0
        lblExpected.Caption = string.format("Expected: %.1f, %.1f, %.1f (f%d)", ex, ey, ez, cmpIdx)

        local poff = tasPlayCoords + (idx * 12)
        local px = readFloat(poff) or 0
        local py = readFloat(poff + 4) or 0
        local pz = readFloat(poff + 8) or 0
        lblActual.Caption = string.format("Actual:   %.1f, %.1f, %.1f", px, py, pz)

        local dx = math.abs(px - ex)
        local dy = math.abs(py - ey)
        local dz = math.abs(pz - ez)
        local drift = math.sqrt(dx*dx + dy*dy + dz*dz)
        lblDrift.Caption = string.format("Drift: %.4f (f%d)", drift, idx)
        if drift > maxDriftValue then
          maxDriftValue = drift
          lblMaxDrift.Caption = string.format("Max Drift: %.4f", maxDriftValue)
          if maxDriftValue < 0.01 then
            lblMaxDrift.Font.Color = 0x00AA00
          elseif maxDriftValue < 1.0 then
            lblMaxDrift.Font.Color = 0x00AAAA
          else
            lblMaxDrift.Font.Color = 0x0000FF
          end
        end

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
        if tasPlayCoords == 0 then
          lblDrift.Caption = "Drift: no playCoords"
        elseif published < recFirstMove then
          lblDrift.Caption = string.format("Drift: aligning... (f%d < fm%d)", published, recFirstMove)
        elseif published < 0 then
          lblDrift.Caption = "Drift: waiting..."
        else
          lblDrift.Caption = "Drift: ---"
        end
        lblDrift.Font.Color = 0x000000
      end
    else
      lblExpected.Caption = "Expected: ---"
      lblDrift.Caption = "Drift: ---"
      lblDrift.Font.Color = 0x000000
    end
  end

  -- Config validation readout
  local cfgText, cfgColor = validateConfig()
  lblConfig.Caption = cfgText
  lblConfig.Font.Color = cfgColor

  -- Status auto-update
  if mode == 0 then
    local cur = lblStatus.Caption
    if cur:find("PLAYING") then
      lblStatus.Caption = "Status: FINISHED"
    elseif cur:find("RECORDING") then
      lblStatus.Caption = "Status: FINISHED"
    end
  end
  end) -- pcall
  if not ok2 then
    -- Form closed or UI element destroyed; stop timer
    if tasTimer then pcall(function() tasTimer.Enabled = false end) end
  end
end

f.show()
pcall(function()
  f.Position = "poScreenCenter"
  f.bringToFront()
  f.setFocus()
end)

end -- if not TAS_HEADLESS
-- print(string.format("TAS UI ready. hwnd=0x%X tasState=0x%X tasCoords=0x%X",
--   hwnd, tasState, tasCoords))
