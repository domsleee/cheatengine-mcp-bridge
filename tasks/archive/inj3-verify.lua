-- inject_mode=3 verification: record with steering edges, play back, dump raw coords
-- Reports whether PLAY coordinates show actual steering (X delta != 0)
-- Does NOT use the probe's broken drift calculation

if _G.__inj3v and _G.__inj3v.timer then
  pcall(function() _G.__inj3v.timer.Enabled = false end)
  pcall(function() _G.__inj3v.timer.destroy() end)
end

local VK = { LEFT=0x25, RIGHT=0x27, F5=0x74 }
local DI_LEFT, DI_RIGHT = 0x3A, 0x3B

local j = {
  done=false, state="init", msg="start", t0=getTickCount(),
  target=900,
  edges={
    {352, "L", true},
    {408, "L", false},
    {471, "R", true},
    {519, "R", false},
    {580, "L", true},
    {628, "L", false},
    {683, "R", true},
    {726, "R", false},
  },
  edgePos=1, edgeApplied={},
}
_G.__inj3v = j

local function getDIBuf()
  local sg = getAddressSafe("Supreme_Game.dll")
  if not sg then return nil end
  local p1 = readInteger(sg + 0x1D5450)
  if not p1 or p1 == 0 then return nil end
  local p2 = readInteger(p1 + 0x530)
  if not p2 or p2 == 0 then return nil end
  return readInteger(p2 + 0x30)
end

local function writeDI(base, key, down)
  if not base or base == 0 then return end
  local off = (key == "L") and DI_LEFT or DI_RIGHT
  writeBytes(base + off, down and 1 or 0)
end

local function clearDI(base)
  if not base or base == 0 then return end
  writeBytes(base + DI_LEFT, 0)
  writeBytes(base + DI_RIGHT, 0)
  writeBytes(base + 0x38, 0)  -- UP
  writeBytes(base + 0x39, 0)  -- DOWN
  writeBytes(base + 0x27, 0)  -- CTRL
  writeBytes(base + 0x28, 0)  -- LCTRL
  writeBytes(base + 0x24, 0)  -- SHIFT
  writeBytes(base + 0x25, 0)  -- LSHIFT
end

j.timer = createTimer(nil)
j.timer.Interval = 1
j.timer.OnTimer = function()
  if j.busy or j.done then return end
  j.busy = true
  local ok, err = pcall(function()

    if j.state == "init" then
      j.ts = getAddressSafe("tasState")
      j.tc = getAddressSafe("tasCoords")
      j.tpc = getAddressSafe("tasPlayCoords")
      j.rc = getAddressSafe("replayCapture")
      if not j.ts or j.ts==0 or not j.tc or j.tc==0 or not j.tpc or j.tpc==0 then
        j.done=true; j.msg="ERR missing symbols"; return
      end
      j.hwnd = readInteger(j.ts + 0x10) or findWindow(nil, "Supreme Snowboarding") or findWindow("Supreme", nil)
      j.postMsg = readInteger(j.ts + 0x14) or getAddress("user32.PostMessageA")
      j.setFg = getAddressSafe("user32.SetForegroundWindow") or 0

      j.diBuf = getDIBuf()
      if not j.diBuf or j.diBuf == 0 then
        j.done=true; j.msg="ERR no DI buffer"; return
      end

      -- Zero everything
      writeInteger(j.ts + 0x00, 0)
      writeInteger(j.ts + 0x04, -1)
      writeInteger(j.ts + 0x08, 0)
      writeInteger(j.ts + 0x0C, 0)
      writeInteger(j.ts + 0x18, 0)
      writeInteger(j.ts + 0x30, 2)  -- will set to 3 for playback
      writeInteger(j.ts + 0x34, -1)
      writeInteger(j.ts + 0x38, -1)
      writeInteger(j.ts + 0x48, 0)
      writeInteger(j.ts + 0x4C, 0)
      writeInteger(j.ts + 0x5C, 1)  -- source=1
      writeInteger(j.ts + 0x60, 0)
      writeInteger(j.ts + 0x80, 0)
      writeInteger(j.ts + 0xB8, 0)
      writeInteger(j.ts + 0xC0, 0)
      writeInteger(j.ts + 0xC4, 0)
      writeInteger(j.ts + 0xD4, 0)
      writeInteger(j.ts + 0xF8, 0)
      writeInteger(j.ts + 0xFC, 0)
      if j.rc and j.rc ~= 0 then writeInteger(j.rc, 0) end

      -- Zero input log
      local z = {}; for i=1,256 do z[i]=0 end
      for pos=0,3999,256 do
        local n = math.min(256, 4000-pos)
        if n<256 then
          local s={}; for i=1,n do s[i]=0 end
          writeBytes(j.ts+0x100+pos, s)
        else
          writeBytes(j.ts+0x100+pos, z)
        end
      end

      -- Zero coord buffers
      local csize = j.target * 12 + 256
      for pos=0,csize-1,256 do
        local n = math.min(256, csize-pos)
        if n<256 then
          local s={}; for i=1,n do s[i]=0 end
          writeBytes(j.tc+pos, s)
          writeBytes(j.tpc+pos, s)
        else
          writeBytes(j.tc+pos, z)
          writeBytes(j.tpc+pos, z)
        end
      end

      clearDI(j.diBuf)

      -- Send F5 to restart
      if j.setFg ~= 0 and j.hwnd and j.hwnd ~= 0 then
        pcall(function() executeCodeEx(0, nil, j.setFg, j.hwnd) end)
      end
      sleep(100)
      executeCodeEx(0, nil, j.postMsg, j.hwnd, 0x100, VK.F5, 0x003F0001)
      sleep(100)
      executeCodeEx(0, nil, j.postMsg, j.hwnd, 0x101, VK.F5, 0xC03F0001)
      sleep(50)

      j.restartTick = getTickCount()
      j.state = "wait_rec"
      j.msg = "wait_rec"
      return
    end

    if j.state == "wait_rec" then
      local elapsed = getTickCount() - j.restartTick
      local rp = (j.rc and j.rc ~= 0) and (readInteger(j.rc) or 0) or 0
      local frame = 0
      if rp ~= 0 then frame = readInteger(rp + 0x14) or 0 end
      if elapsed > 1200 and rp ~= 0 and frame < 30 then
        j.diBuf = getDIBuf()
        if not j.diBuf or j.diBuf == 0 then
          j.done=true; j.msg="ERR DI buffer lost"; return
        end
        clearDI(j.diBuf)
        writeInteger(j.ts + 0x60, 0)
        writeInteger(j.ts + 0x00, 1)  -- REC
        j.recTick = getTickCount()
        j.state = "recording"
        j.msg = "recording"
        return
      end
      if elapsed > 8000 then j.done=true; j.msg="ERR rec restart timeout" end
      return
    end

    if j.state == "recording" then
      local count = readInteger(j.ts + 0x08) or 0
      while j.edgePos <= #j.edges and count >= j.edges[j.edgePos][1] do
        local e = j.edges[j.edgePos]
        writeDI(j.diBuf, e[2], e[3])
        j.edgeApplied[#j.edgeApplied+1] = string.format("%d:%s%s", count, e[2], e[3] and "d" or "u")
        j.edgePos = j.edgePos + 1
      end
      if count >= j.target then
        clearDI(j.diBuf)
        writeInteger(j.ts + 0x00, 0)
        writeInteger(j.ts + 0x18, 0)
        j.recCount = readInteger(j.ts + 0x08) or 0

        -- Set up for playback
        writeInteger(j.ts + 0x30, 3)  -- inject_mode=3
        writeInteger(j.ts + 0x34, -1)
        writeInteger(j.ts + 0x38, -1)
        writeInteger(j.ts + 0x48, 0)
        writeInteger(j.ts + 0x4C, 0)
        writeInteger(j.ts + 0x5C, 1)
        writeInteger(j.ts + 0xF8, 0)
        writeInteger(j.ts + 0xFC, 0)

        -- F5 restart for playback
        if j.setFg ~= 0 then pcall(function() executeCodeEx(0, nil, j.setFg, j.hwnd) end) end
        sleep(100)
        executeCodeEx(0, nil, j.postMsg, j.hwnd, 0x100, VK.F5, 0x003F0001)
        sleep(100)
        executeCodeEx(0, nil, j.postMsg, j.hwnd, 0x101, VK.F5, 0xC03F0001)

        j.restartTick = getTickCount()
        j.state = "wait_play"
        j.msg = "wait_play"
        return
      end
      if getTickCount() - j.recTick > 35000 then
        j.done=true; j.msg="ERR rec timeout count="..count
      end
      return
    end

    if j.state == "wait_play" then
      local elapsed = getTickCount() - j.restartTick
      local rp = (j.rc and j.rc ~= 0) and (readInteger(j.rc) or 0) or 0
      local frame = 0
      if rp ~= 0 then frame = readInteger(rp + 0x14) or 0 end
      if elapsed > 1200 and rp ~= 0 and frame < 30 then
        writeInteger(j.ts + 0x34, -1)
        writeInteger(j.ts + 0x00, 2)  -- PLAY
        j.playTick = getTickCount()
        j.state = "playing"
        j.msg = "playing"
        return
      end
      if elapsed > 8000 then j.done=true; j.msg="ERR play restart timeout" end
      return
    end

    if j.state == "playing" then
      local mode = readInteger(j.ts + 0x00) or 0
      if mode == 0 then
        j.state = "analyze"
        j.msg = "analyzing"
        return
      end
      if getTickCount() - j.playTick > 45000 then
        j.done=true; j.msg="ERR play timeout"
      end
      return
    end

    if j.state == "analyze" then
      local count = j.recCount or 0
      local lines = {}
      lines[#lines+1] = string.format("count=%d edges=%s", count, table.concat(j.edgeApplied,","))
      lines[#lines+1] = string.format("inject=%d src=%d", readInteger(j.ts+0x30) or -1, readInteger(j.ts+0x5C) or -1)
      lines[#lines+1] = string.format("directEntries=%d directCalls=%d", readInteger(j.ts+0xF8) or 0, readInteger(j.ts+0xFC) or 0)
      lines[#lines+1] = string.format("cave1c_blockDown=%d blockUp=%d", readInteger(j.ts+0xC0) or 0, readInteger(j.ts+0xC4) or 0)

      -- Dump coordinates at key frames
      lines[#lines+1] = ""
      lines[#lines+1] = "=== COORDINATE DUMP ==="
      local samples = {0, 50, 100, 200, 293, 300, 340, 352, 360, 380, 400, 420, 450, 471, 490, 510, 530, 550, 580, 600, 628, 660, 683, 710, 726, 750, 800, 850, 899}
      for _, fi in ipairs(samples) do
        if fi < count then
          local rx = readFloat(j.tc + fi*12) or 0
          local px = readFloat(j.tpc + fi*12) or 0
          local rz = readFloat(j.tc + fi*12 + 8) or 0
          local pz = readFloat(j.tpc + fi*12 + 8) or 0
          local xdiff = px - rx
          lines[#lines+1] = string.format("f%03d: recX=%8.3f playX=%8.3f xDiff=%+.4f  recZ=%8.3f playZ=%8.3f", fi, rx, px, xdiff, rz, pz)
        end
      end

      -- Detect steering: check X delta during steering windows
      lines[#lines+1] = ""
      lines[#lines+1] = "=== STEERING CHECK ==="
      local windows = {{352,408,"L"},{471,519,"R"},{580,628,"L"},{683,726,"R"}}
      local anyRecSteer = false
      local anyPlaySteer = false
      for _, w in ipairs(windows) do
        local s, e, dir = w[1], w[2], w[3]
        if s < count and e < count then
          local rxs = readFloat(j.tc + s*12) or 0
          local rxe = readFloat(j.tc + e*12) or 0
          local pxs = readFloat(j.tpc + s*12) or 0
          local pxe = readFloat(j.tpc + e*12) or 0
          local recDx = rxe - rxs
          local playDx = pxe - pxs
          if math.abs(recDx) > 0.005 then anyRecSteer = true end
          if math.abs(playDx) > 0.005 then anyPlaySteer = true end
          lines[#lines+1] = string.format("%s[%d..%d]: recDx=%+.4f playDx=%+.4f %s",
            dir, s, e, recDx, playDx,
            (math.abs(playDx) > 0.005) and "STEER" or "NO_STEER")
        end
      end
      lines[#lines+1] = ""
      lines[#lines+1] = string.format("REC_STEERED=%s  PLAY_STEERED=%s",
        anyRecSteer and "YES" or "NO",
        anyPlaySteer and "YES" or "NO")

      -- Max drift
      local maxDrift = 0
      local maxFrame = -1
      for i = 0, count-1 do
        local rx = readFloat(j.tc + i*12) or 0
        local ry = readFloat(j.tc + i*12+4) or 0
        local rz = readFloat(j.tc + i*12+8) or 0
        local px = readFloat(j.tpc + i*12) or 0
        local py = readFloat(j.tpc + i*12+4) or 0
        local pz = readFloat(j.tpc + i*12+8) or 0
        -- Skip frames where either is zero (unlatch'd)
        if (rx ~= 0 or ry ~= 0 or rz ~= 0) and (px ~= 0 or py ~= 0 or pz ~= 0) then
          local d = math.sqrt((px-rx)^2 + (py-ry)^2 + (pz-rz)^2)
          if d > maxDrift then maxDrift = d; maxFrame = i end
        end
      end
      lines[#lines+1] = string.format("maxDrift=%.9f at frame %d", maxDrift, maxFrame)

      j.done = true
      j.msg = table.concat(lines, "\n")
      j.timer.Enabled = false
      pcall(function() j.timer.destroy() end)
      return
    end

  end)
  j.busy = false
  if not ok then j.done=true; j.msg="ERR: "..tostring(err) end
end

return "started inj3-verify"
