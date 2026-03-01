-- _tas_ui_steer_test.lua: Full TAS-UI workflow test
-- REC with Pico steering → PLAY1 (baseline) → PLAY2 (verify zero drift)
local origPrint = print
print = function() end

local tas = getAddress("tasState")
local replCap = getAddress("replayCapture")
local coordsAddr = getAddress("tasCoords")
local playCoords = getAddress("tasPlayCoords")

local function getFrame()
  local r = readInteger(replCap); if not r or r == 0 then return -1 end
  return readInteger(r + 0x14) or -1
end
local function isGameAlive(t)
  t = t or 3000; local f1 = getFrame(); local e = 0
  while e < t do sleep(100); e = e + 100; if getFrame() > f1 then return true end end
  return false
end
local function cleanup(msg)
  writeInteger(tas + 0x520, 0); writeInteger(tas, 0)
  print = origPrint; return msg
end

local hwnd = findWindow('Supreme', nil)
if not hwnd or hwnd == 0 then return cleanup("no window") end
local pid = getOpenedProcessID()

local function focusAndF5(pico)
  local ps = "C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\_focus_hwnd.ps1"
  local f = io.open(ps, "w")
  f:write(string.format('Add-Type @"\nusing System; using System.Runtime.InteropServices;\npublic class WF {\n  [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);\n  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);\n  [DllImport("user32.dll")] public static extern void keybd_event(byte vk,byte s,uint f,UIntPtr e);\n}\n"@\n[WF]::AllowSetForegroundWindow(%d)\n[WF]::keybd_event(0x12,0,0,[UIntPtr]::Zero)\n[WF]::keybd_event(0x12,0,2,[UIntPtr]::Zero)\nStart-Sleep -Milliseconds 50\n[WF]::SetForegroundWindow([IntPtr]%d)\nStart-Sleep -Milliseconds 200\n[WF]::SetForegroundWindow([IntPtr]%d)\n', pid, hwnd, hwnd)); f:close()
  shellExecute("powershell.exe", '-NoProfile -ExecutionPolicy Bypass -File "' .. ps .. '"', nil, 0)
  for i = 1, 8 do sleep(500); if isGameAlive(1000) then break end end
  pico.sendF5(); sleep(2000)
  local fa = getFrame()
  if fa >= 0 and fa < 1500 then return true, fa end
  return false, fa
end

local function openPico()
  local p = dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\pico\\serial.lua")
  for _, port in ipairs({7, 8, 6}) do
    local ok = p.open(port); if ok then return p end; p.close()
  end
  return nil
end

-- ==================== PHASE 1: REC with Pico steering ====================
for i = 0, 0xFF do writeBytes(tas + i, 0) end
for i = 0, 2000 - 1 do writeBytes(getAddress("tasInputLog") +i, 0) end
for i = 0, 2000 * 12 - 1, 4 do writeInteger(coordsAddr + i, 0) end
writeInteger(tas + 0x04, -1); writeInteger(tas + 0x30, 6)
writeInteger(tas + 0x40, -1); writeInteger(tas + 0x44, -1)
writeInteger(tas + 0x5C, 0); writeInteger(tas + 0x520, 0)
writeInteger(tas + 0x534, getAddress("user32.GetAsyncKeyState"))

local pico = openPico()
if not pico then return cleanup("Pico open failed") end
pico.send(0x00); sleep(200)
local ok, f5f = focusAndF5(pico)
pico.send(0x00); pico.close()
if not ok then return cleanup("REC F5 fail frame=" .. tostring(f5f)) end

writeInteger(tas, 1) -- REC mode
sleep(500)

-- Reopen Pico for steering
pico = openPico()
if not pico then return cleanup("Steering Pico open failed") end
pico.send(0x01); sleep(1000) -- LEFT
if not isGameAlive(2000) then pico.send(0x00); pico.close(); return cleanup("crash during LEFT") end
pico.send(0x02); sleep(1000) -- RIGHT
if not isGameAlive(2000) then pico.send(0x00); pico.close(); return cleanup("crash during RIGHT") end
pico.send(0x00); sleep(500)  -- release

local w = 0
while w < 30000 do
  local c = readInteger(tas + 0x08) or 0; if c >= 400 then break end
  sleep(100); w = w + 100
end
local count = readInteger(tas + 0x08) or 0
local recStart = readInteger(tas + 0x04) or 0
writeInteger(tas, 0); pico.send(0x00); pico.close(); sleep(200)

local nz = 0; local trans = 0; local prev = -1
for i = 0, count-1 do
  local b = readBytes(getAddress("tasInputLog") +i, 1, true); local v = b and b[1] or 0
  if v ~= 0 then nz = nz + 1 end
  if v ~= prev then trans = trans + 1; prev = v end
end

local results = {string.format("REC: n=%d nz=%d tr=%d recStart=%d", count, nz, trans, recStart)}

-- ==================== PHASE 2: PLAY1 (baseline) ====================
local function runPlay(label)
  writeInteger(tas, 0); writeInteger(tas + 0x30, 6)
  writeInteger(tas + 0x38, recStart); writeInteger(tas + 0x0C, 0)
  writeInteger(tas + 0x18, 0); writeInteger(tas + 0x44, -1)
  writeInteger(tas + 0x48, 0); writeInteger(tas + 0x5C, 0)
  writeInteger(tas + 0x520, 0)
  for i = 0, count*12-1, 4 do writeInteger(playCoords + i, 0) end

  pico = openPico()
  if not pico then return label .. ": Pico fail" end
  pico.send(0x00); sleep(200)
  local pok, pf = focusAndF5(pico)
  pico.send(0x00); pico.close()
  if not pok then return label .. ": F5 fail" end

  writeInteger(tas, 2)
  local pw = 0
  while pw < 120000 do
    local pos = readInteger(tas + 0x0C) or 0; if pos >= count - 2 then break end
    sleep(100); pw = pw + 100
  end
  writeInteger(tas, 0); sleep(200)

  -- Drift vs coordsAddr
  local maxD = 0; local maxDx = 0; local firstDrift = -1
  for i = 1, count-1 do
    local rx = readFloat(coordsAddr + i*12); local rz = readFloat(coordsAddr + i*12 + 8)
    local px = readFloat(playCoords + i*12); local pz = readFloat(playCoords + i*12 + 8)
    if rz ~= 0 and pz ~= 0 then
      local dz = math.abs(pz - rz); local dx = math.abs(px - rx)
      if dz > maxD then maxD = dz end; if dx > maxDx then maxDx = dx end
      if firstDrift == -1 and (dz > 0.001 or dx > 0.001) then firstDrift = i end
    end
  end

  return string.format("%s: driftZ=%.9f driftX=%.6f firstDrift=%d", label, maxD, maxDx, firstDrift)
end

results[#results+1] = runPlay("PLAY1")

-- Copy playCoords → coordsAddr (baseline update)
for i = 0, count * 12 - 1, 4 do
  writeInteger(coordsAddr + i, readInteger(playCoords + i) or 0)
end

-- ==================== PHASE 3: PLAY2 (verify zero drift) ====================
results[#results+1] = runPlay("PLAY2")

return cleanup(table.concat(results, "\n"))
