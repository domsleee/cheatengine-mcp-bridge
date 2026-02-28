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

function PicoSerial.open(comPort)
  if PicoSerial.handle then
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
  end
  local path = "\\\\.\\COM" .. tostring(comPort)
  local h, err = io.open(path, "wb")
  if not h then
    h, err = io.open("COM" .. tostring(comPort), "wb")
  end
  if not h then
    return false, "Failed to open " .. path .. ": " .. tostring(err)
  end
  PicoSerial.handle = h
  PicoSerial.comPort = comPort
  -- print("[pico] opened COM" .. tostring(comPort))
  return true
end

function PicoSerial.close()
  if PicoSerial.handle then
    pcall(function()
      PicoSerial.handle:write(string.char(0xFF))
      PicoSerial.handle:flush()
    end)
    pcall(function() PicoSerial.handle:close() end)
    PicoSerial.handle = nil
    -- print("[pico] closed")
  end
end

function PicoSerial.send(mask)
  if not PicoSerial.handle then return false end
  local ok, err = pcall(function()
    PicoSerial.handle:write(string.char(mask))
    PicoSerial.handle:flush()
  end)
  return ok
end

function PicoSerial.releaseAll()
  return PicoSerial.send(0xFF)
end

function PicoSerial.sendF5()
  -- F5 = bit 6 (0x40). Press briefly, then release.
  PicoSerial.send(0x40)
  sleep(200)
  PicoSerial.send(0x00)
end

return PicoSerial
