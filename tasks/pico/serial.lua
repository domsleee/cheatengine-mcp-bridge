-- pico/serial.lua: CE Lua serial driver for Pico HID keyboard spoofer
-- Usage:
--   local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
--   pico.open(5)       -- open COM5 (the Pico data port)
--   pico.send(0x01)    -- press LEFT
--   pico.send(0x00)    -- release all keys
--   pico.releaseAll()  -- safety release (0xFF)
--   pico.close()

local PicoSerial = {}
PicoSerial.handle = nil
PicoSerial.comPort = nil  -- detected: COM5 on this machine
PicoSerial.logPath = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\pico.log"
PicoSerial.logHandle = nil

local function picoLog(msg)
  if not PicoSerial.logHandle then
    PicoSerial.logHandle = io.open(PicoSerial.logPath, "w")
  end
  if PicoSerial.logHandle then
    PicoSerial.logHandle:write(string.format("[%.3f] %s\n", os.clock(), msg))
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
    picoLog("path1 failed: " .. tostring(err) .. ", trying fallback")
    h, err = io.open("COM" .. tostring(comPort), "wb")
  end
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

return PicoSerial
