-- Synthetic playback-only test for inject_mode=5 (action-state writes).
-- Builds input[] directly, runs PLAY with source=8/inject=5, and checks turn response.

if _G.__action5Synth and _G.__action5Synth.timer then
  pcall(function() _G.__action5Synth.timer.Enabled = false end)
  pcall(function() _G.__action5Synth.timer.destroy() end)
end

local j = {
  done = false, state = "init", msg = "start", t0 = getTickCount(),
  target = 900,
  edges = {
    {352, 1, true}, {408, 1, false},
    {471, 2, true}, {519, 2, false},
    {580, 1, true}, {628, 1, false},
    {683, 2, true}, {726, 2, false},
  }
}
_G.__action5Synth = j

local function nz(v)
  return v and v ~= 0 and v or nil
end

local function setFg(hwnd)
  local f = getAddressSafe("user32.SetForegroundWindow") or 0
  if f ~= 0 and hwnd and hwnd ~= 0 then pcall(function() executeCodeEx(0, nil, f, hwnd) end) end
end

local function sendF5(hwnd, post)
  local k = getAddressSafe("user32.keybd_event") or 0
  setFg(hwnd); sleep(100)
  executeCodeEx(0, nil, post, hwnd, 0x100, 0x74, 0x003F0001)
  if k ~= 0 then executeCodeEx(0, nil, k, 0x74, 0x3F, 0, 0) end
  sleep(100)
  executeCodeEx(0, nil, post, hwnd, 0x101, 0x74, 0xC03F0001)
  if k ~= 0 then executeCodeEx(0, nil, k, 0x74, 0x3F, 2, 0) end
end

j.timer = createTimer(nil)
j.timer.Interval = 5
j.timer.OnTimer = function()
  if j.busy or j.done then return end
  j.busy = true
  local ok, err = pcall(function()
    if j.state == "init" then
      j.ts = getAddressSafe("tasState") or 0
      j.tpc = getAddressSafe("tasPlayCoords") or 0
      j.rc = getAddressSafe("replayCapture") or 0
      if j.ts == 0 or j.tpc == 0 or j.rc == 0 then j.done = true; j.msg = "ERR missing symbols"; return end

      local hwnd = nz(readInteger(j.ts + 0x10)) or nz(findWindow(nil, "Supreme Snowboarding")) or nz(findWindow("Supreme", nil))
      local post = nz(readInteger(j.ts + 0x14)) or nz(getAddressSafe("user32.PostMessageA")) or 0
      if not hwnd or hwnd == 0 or not post or post == 0 then j.done = true; j.msg = "ERR hwnd/post"; return end
      j.hwnd, j.post = hwnd, post
      writeInteger(j.ts + 0x10, hwnd)
      writeInteger(j.ts + 0x14, post)

      -- Reset state
      writeInteger(j.ts + 0x00, 0)
      writeInteger(j.ts + 0x04, -1)
      writeInteger(j.ts + 0x08, j.target)
      writeInteger(j.ts + 0x0C, 0)
      writeInteger(j.ts + 0x18, 0)
      writeInteger(j.ts + 0x30, 5) -- inject_mode=5
      writeInteger(j.ts + 0x34, -1)
      writeInteger(j.ts + 0x38, -1)
      writeInteger(j.ts + 0x3C, -1)
      writeInteger(j.ts + 0x40, -1)
      writeInteger(j.ts + 0x44, -1)
      writeInteger(j.ts + 0x48, 0xFFFFFFFF)
      writeInteger(j.ts + 0x4C, 352)
      writeInteger(j.ts + 0x5C, 8) -- source=8 action-state sample/play
      writeInteger(j.ts + 0x68, 0)
      writeInteger(j.ts + 0x78, 0)
      writeInteger(j.ts + 0xAC, 0)
      writeInteger(j.ts + 0xB0, 0)
      writeInteger(j.ts + 0xF8, 0)
      writeInteger(j.ts + 0xFC, 0)
      if j.rc ~= 0 then writeInteger(j.rc, 0) end

      -- Build input log
      local mask, ei = 0, 1
      for i = 0, j.target - 1 do
        while ei <= #j.edges and i >= j.edges[ei][1] do
          local bit = j.edges[ei][2]
          local down = j.edges[ei][3]
          if down then mask = mask | bit else mask = mask & (~bit & 0xFF) end
          ei = ei + 1
        end
        writeBytes(j.ts + 0x100 + i, mask)
      end

      -- Clear play coords
      local z = {}; for i = 1, 256 do z[i] = 0 end
      for pos = 0, j.target * 12 + 255, 256 do writeBytes(j.tpc + pos, z) end

      -- Restart, then start playback near frame 0.
      sendF5(j.hwnd, j.post)
      j.waitTick = getTickCount()
      j.state = "wait_play"
      return
    end

    if j.state == "wait_play" then
      local rp = readInteger(j.rc) or 0
      local f = (rp ~= 0) and (readInteger(rp + 0x14) or 0) or 0
      local elapsed = getTickCount() - j.waitTick
      if elapsed > 1000 and rp ~= 0 and f < 30 then
        writeInteger(j.ts + 0x34, -1)
        writeInteger(j.ts + 0x00, 2)
        j.playTick = getTickCount()
        j.state = "playing"
      elseif elapsed > 6000 then
        -- Fallback: start anyway if replay pointer capture is late.
        writeInteger(j.ts + 0x34, -1)
        writeInteger(j.ts + 0x00, 2)
        j.playTick = getTickCount()
        j.state = "playing"
      end
      return
    end

    if j.state == "playing" then
      local mode = readInteger(j.ts + 0x00) or 0
      if mode == 0 then
        j.state = "analyze"
      elseif getTickCount() - j.playTick > 60000 then
        j.done = true; j.msg = "ERR play timeout"
      end
      return
    end

    if j.state == "analyze" then
      local windows = {
        {352, 408, "L"}, {471, 519, "R"}, {580, 628, "L"}, {683, 726, "R"}
      }
      local okTurns = 0
      local lines = {}
      for _, w in ipairs(windows) do
        local s, e, side = w[1], w[2], w[3]
        local px0 = readFloat(j.tpc + s * 12) or 0
        local px1 = readFloat(j.tpc + e * 12) or 0
        local dx = px1 - px0
        if math.abs(dx) > 0.02 then okTurns = okTurns + 1 end
        lines[#lines + 1] = string.format("%s[%d..%d] playDx=%.4f", side, s, e, dx)
      end
      j.done = true
      j.msg = string.format(
        "mode=%d src=%d lastPlayIndex=%d turns=%d/4 fullwm=%d direct=%d nullfb=%d | %s",
        readInteger(j.ts + 0x30) or -1,
        readInteger(j.ts + 0x5C) or -1,
        readInteger(j.ts + 0x44) or -1,
        okTurns,
        readInteger(j.ts + 0xAC) or 0,
        readInteger(j.ts + 0xF8) or 0,
        readInteger(j.ts + 0xB0) or 0,
        table.concat(lines, "; ")
      )
      j.timer.Enabled = false
      pcall(function() j.timer.destroy() end)
      return
    end
  end)
  j.busy = false
  if not ok then
    j.done = true
    j.msg = "ERR: " .. tostring(err)
    j.timer.Enabled = false
    pcall(function() j.timer.destroy() end)
  end
end

return "STARTED action5-synth"
