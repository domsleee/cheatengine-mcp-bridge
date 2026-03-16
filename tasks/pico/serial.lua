-- pico/serial.lua: CE Lua serial driver for Pico HID keyboard spoofer
-- Usage:
--   local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
--   pico.open(6)       -- open COM6 (the Pico data port)
--   pico.send(0x01)    -- press LEFT
--   pico.send(0x00)    -- release all keys
--   pico.releaseAll()  -- safety release (0xFF)
--   pico.close()
--
-- Health-check:
--   pico.isHidAlive()  -- true if HID keyboard actually delivers keystrokes (GAKS check)
--   pico.ensureAlive() -- reopen COM handle if stale; returns false if replug needed
--
-- DANGER ZONE (never called automatically — these KILL HID):
--   pnputil /restart-device  — restores COM but permanently kills HID
--   pnputil /remove-device   — creates duplicate devices, renumbers COM ports
--   These require a physical replug to recover from.

local PicoSerial = {}
PicoSerial.handle = nil
PicoSerial.comPort = nil
PicoSerial.logPath = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\pico.log"
PicoSerial.logHandle = nil

local function wallClock()
  return os.date("%Y-%m-%d %H:%M:%S")
end

local function picoLog(msg)
  if not PicoSerial.logHandle then
    PicoSerial.logHandle = io.open(PicoSerial.logPath, "a")
    if PicoSerial.logHandle then
      PicoSerial.logHandle:write(string.format("\n=== session %s cpu=%.3fs ===\n", wallClock(), os.clock()))
    end
  end
  if PicoSerial.logHandle then
    PicoSerial.logHandle:write(string.format("[%s cpu=%.3fs] %s\n", wallClock(), os.clock(), msg))
    PicoSerial.logHandle:flush()
  end
end

function PicoSerial.open(comPort)
  if PicoSerial.handle then
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
  end
  picoLog("open COM" .. tostring(comPort))
  local path = "\\\\.\\COM" .. tostring(comPort)
  local h, err = io.open(path, "wb")
  if not h then
    picoLog("OPEN FAILED: " .. tostring(err))
    return false, "Failed to open " .. path .. ": " .. tostring(err)
  end
  PicoSerial.handle = h
  PicoSerial.comPort = comPort
  picoLog("opened OK")
  return true
end

function PicoSerial.close()
  picoLog("close")
  if PicoSerial.handle then
    pcall(function()
      PicoSerial.handle:write(string.char(0xFF))
      PicoSerial.handle:flush()
    end)
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
  end
  if PicoSerial.logHandle then
    pcall(function() PicoSerial.logHandle:close() end)
    PicoSerial.logHandle = nil
  end
end

function PicoSerial.send(mask)
  if not PicoSerial.handle then
    picoLog(string.format("send(0x%02X) FAILED: no handle", mask))
    return false
  end
  local ok, err = pcall(function()
    PicoSerial.handle:write(string.char(mask))
    PicoSerial.handle:flush()
  end)
  if not ok then
    picoLog(string.format("send(0x%02X) WRITE ERROR: %s", mask, tostring(err)))
    -- Mark handle as dead so ensureAlive() knows to reopen
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
  else
    picoLog(string.format("send(0x%02X) ok", mask))
  end
  return ok
end

function PicoSerial.releaseAll()
  return PicoSerial.send(0xFF)
end

function PicoSerial.sendF5()
  picoLog("sendF5 start")
  PicoSerial.send(0x40)
  sleep(200)
  PicoSerial.send(0x00)
  picoLog("sendF5 done")
end

-- Check if the COM port handle can write (does NOT check HID).
function PicoSerial.isAlive()
  if not PicoSerial.handle then return false end
  local ok = pcall(function()
    PicoSerial.handle:write(string.char(0x00))
    PicoSerial.handle:flush()
  end)
  return ok
end

-- Check if the Pico HID keyboard is actually delivering keystrokes to the OS.
-- Sends a LEFT press via serial, checks GetAsyncKeyState, then releases.
-- This is the real health check — COM can be alive while HID is dead.
function PicoSerial.isHidAlive()
  if not PicoSerial.handle then return false end

  local fg = getForegroundWindow and getForegroundWindow() or 0
  local gameHwnd = findWindow and (findWindow("Supreme", nil) or 0) or 0
  picoLog(string.format("isHidAlive: begin COM%s fg=%s game=%s focused=%s",
    tostring(PicoSerial.comPort), tostring(fg), tostring(gameHwnd), tostring(fg == gameHwnd)))

  local attempts = 3
  local gaksLast = 0
  for i = 1, attempts do
    local sendOk = pcall(function()
      PicoSerial.handle:write(string.char(0x01))  -- bit0 = LEFT
      PicoSerial.handle:flush()
    end)
    if not sendOk then
      picoLog("isHidAlive: send failed")
      return false
    end

    sleep(150 + (i - 1) * 50)
    local gaksL = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x25) or 0
    local gaksR = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x27) or 0
    local gaksU = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x26) or 0
    local gaksD = executeCodeEx(0, nil, getAddress("GetAsyncKeyState"), 0x28) or 0
    gaksLast = gaksL

    pcall(function()
      PicoSerial.handle:write(string.char(0x00))
      PicoSerial.handle:flush()
    end)
    sleep(60)

    local hidAlive = (gaksL ~= 0)
    picoLog(string.format("isHidAlive[%d/%d]: L=0x%X R=0x%X U=0x%X D=0x%X alive=%s",
      i, attempts, gaksL, gaksR, gaksU, gaksD, tostring(hidAlive)))
    if hidAlive then
      return true
    end
  end
  picoLog(string.format("isHidAlive: final failure GAKS_LEFT=0x%X", gaksLast))
  return false
end

-- Reopen a stale COM handle. Tries reopen first, then softReconnect.
-- Returns true if COM port is writable and HID is alive after recovery.
function PicoSerial.ensureAlive()
  if PicoSerial.isAlive() then
    -- COM works — but is HID alive too?
    if PicoSerial.isHidAlive() then return true end
    -- COM alive but HID dead — try soft reconnect
    picoLog("ensureAlive: COM alive but HID dead, trying softReconnect")
    return PicoSerial.softReconnect()
  end

  local port = PicoSerial.comPort
  if not port then
    picoLog("ensureAlive: no comPort set")
    return false
  end

  picoLog("ensureAlive: COM handle dead, reopening")
  local ok = PicoSerial.open(port)
  if ok and PicoSerial.isAlive() then
    picoLog("ensureAlive: COM recovered via reopen")
    if PicoSerial.isHidAlive() then
      picoLog("ensureAlive: HID also alive")
      return true
    end
    -- COM works but HID dead — try soft reconnect
    picoLog("ensureAlive: HID dead after reopen, trying softReconnect")
    return PicoSerial.softReconnect()
  end

  -- COM can't reopen — try soft reconnect anyway (may still reach Pico)
  picoLog("ensureAlive: reopen failed, trying softReconnect as last resort")
  return PicoSerial.softReconnect()
end

-- Soft USB reconnect: sends 0xFD to Pico, which toggles D+ pullup to
-- simulate a physical unplug/replug. Host sees real disconnect/reconnect
-- and fully re-enumerates USB HID. COM port stays on the same number.
-- This is the primary HID recovery method — no physical replug needed.
function PicoSerial.softReconnect()
  picoLog("softReconnect: sending 0xFD")

  if PicoSerial.handle then
    local ok = pcall(function()
      PicoSerial.handle:write(string.char(0xFD))
      PicoSerial.handle:flush()
    end)
    if not ok then
      picoLog("softReconnect: send failed, trying fresh open")
      pcall(function() PicoSerial.handle:close() end)
      PicoSerial.handle = nil
      local port = PicoSerial.comPort
      if port then
        local h = io.open("\\\\.\\COM" .. tostring(port), "wb")
        if h then
          pcall(function()
            h:write(string.char(0xFD))
            h:flush()
            h:close()
          end)
        end
      end
    end
  else
    local port = PicoSerial.comPort
    if port then
      local h = io.open("\\\\.\\COM" .. tostring(port), "wb")
      if h then
        pcall(function()
          h:write(string.char(0xFD))
          h:flush()
          h:close()
        end)
      end
    end
  end

  -- Close handle — USB disconnects during this period
  if PicoSerial.handle then
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
  end

  -- Wait for USB disconnect + re-enumeration (D+ toggle ~300ms + enum ~2s)
  picoLog("softReconnect: waiting for USB re-enumeration")
  sleep(4000)

  -- Reopen on same port (soft reconnect preserves port number)
  local port = PicoSerial.comPort
  if not port then return false end

  local ok = PicoSerial.open(port)
  if ok then
    picoLog("softReconnect: reopened on COM" .. tostring(port))
    sleep(500)  -- let HID stack settle
    if PicoSerial.isHidAlive() then
      picoLog("softReconnect: HID alive — full recovery!")
      sleep(300)
      PicoSerial.send(0x00)
      sleep(100)
      return true
    else
      picoLog("softReconnect: COM works but HID still dead")
    end
  end

  -- Try nearby ports as fallback
  for tryPort = port - 2, port + 2 do
    if tryPort > 0 and tryPort ~= port then
      ok = PicoSerial.open(tryPort)
      if ok then
        picoLog("softReconnect: found Pico on COM" .. tostring(tryPort))
        PicoSerial.comPort = tryPort
        if PicoSerial.isHidAlive() then
          picoLog("softReconnect: HID alive on COM" .. tostring(tryPort))
          sleep(300)
          PicoSerial.send(0x00)
          sleep(100)
          return true
        end
      end
    end
  end

  picoLog("softReconnect: failed")
  return false
end

-- Hardware reset: sends 0xFE with D+ pullup disconnect before MCU reset.
-- More aggressive than softReconnect — resets all CircuitPython state.
-- COM port may change number after reset — tries original port first.
function PicoSerial.hardReset()
  picoLog("hardReset: sending 0xFE (D+ disconnect + MCU reset)")

  -- Try to send reset command on current handle (may be stale)
  if PicoSerial.handle then
    pcall(function()
      PicoSerial.handle:write(string.char(0xFE))
      PicoSerial.handle:flush()
    end)
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
  else
    -- No handle — try a quick open just to send 0xFE
    local port = PicoSerial.comPort
    if port then
      local h = io.open("\\\\.\\COM" .. tostring(port), "wb")
      if h then
        pcall(function()
          h:write(string.char(0xFE))
          h:flush()
          h:close()
        end)
      end
    end
  end

  -- Wait for USB re-enumeration (D+ disconnect + MCU reset + boot)
  picoLog("hardReset: waiting for USB re-enumeration")
  sleep(5000)

  -- Try to reopen on the same port
  local port = PicoSerial.comPort
  if not port then return false end

  local ok = PicoSerial.open(port)
  if ok then
    picoLog("hardReset: reopened on COM" .. tostring(port))
    -- Verify HID is alive
    if PicoSerial.isHidAlive() then
      picoLog("hardReset: HID alive — full recovery!")
      sleep(300)  -- let isHidAlive LEFT press clear
      PicoSerial.send(0x00)
      sleep(100)
      return true
    else
      picoLog("hardReset: COM works but HID still dead")
      return false
    end
  end

  -- COM port may have changed — try nearby ports
  for tryPort = port - 2, port + 2 do
    if tryPort > 0 and tryPort ~= port then
      ok = PicoSerial.open(tryPort)
      if ok then
        picoLog("hardReset: found Pico on COM" .. tostring(tryPort))
        PicoSerial.comPort = tryPort
        if PicoSerial.isHidAlive() then
          picoLog("hardReset: HID alive on COM" .. tostring(tryPort))
          sleep(300)
          PicoSerial.send(0x00)
          sleep(100)
          return true
        end
      end
    end
  end

  picoLog("hardReset: failed — physical replug needed")
  return false
end

return PicoSerial
