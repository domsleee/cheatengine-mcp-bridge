-- pico_steer.lua: Standalone Pico steering for use DURING TAS-UI REC
-- Usage (from CE MCP evaluate_lua):
--   dofile("...\\pico_steer.lua")               -- opens Pico, returns "ready"
--   _picoSteer.left()                            -- press LEFT
--   _picoSteer.right()                           -- press RIGHT
--   _picoSteer.up()                              -- press UP
--   _picoSteer.down()                            -- press DOWN
--   _picoSteer.send(mask)                        -- raw bitmask (bit0=L,1=R,2=U,3=D,4=J,5=S)
--   _picoSteer.release()                         -- release all
--   _picoSteer.close()                           -- cleanup
--
-- The TAS-UI must already be in REC mode (it releases Pico after F5).
-- This script opens Pico on a fresh handle for steering only.

if _G._picoSteer and _G._picoSteer._pico then
  pcall(function() _G._picoSteer._pico.close() end)
end

local pico = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
local opened = false
for _, port in ipairs({7, 8, 6, 9}) do
  local ok = pico.open(port)
  if ok then opened = true; break end
  pico.close()
end
if not opened then
  return "ERROR: Pico open failed (tried COM6-9)"
end

pico.send(0x00)  -- release all

_G._picoSteer = {
  _pico = pico,
  send = function(mask) pico.send(mask) end,
  left = function() pico.send(0x01) end,
  right = function() pico.send(0x02) end,
  up = function() pico.send(0x04) end,
  down = function() pico.send(0x08) end,
  release = function() pico.send(0x00) end,
  close = function()
    pico.send(0x00)
    pico.close()
    _G._picoSteer = nil
  end,
}

return "ready"
