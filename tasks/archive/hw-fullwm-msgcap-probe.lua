-- Hardware fullwm/msgcap probe (lean version).
-- Run this, then do REC -> STOP -> PLAY in TAS UI.
-- Read _G.__hwFullwmProbe.msg when playback finishes.

if _G.__hwFullwmProbe and _G.__hwFullwmProbe.timer then
  pcall(function() _G.__hwFullwmProbe.timer.Enabled = false end)
  pcall(function() _G.__hwFullwmProbe.timer.destroy() end)
end

local ts = getAddressSafe("tasState")
local mc = getAddressSafe("tasMsgCap")
if not ts or ts == 0 then return "ERR: tasState missing" end
if not mc or mc == 0 then return "ERR: tasMsgCap missing" end

local function ri(a) return readInteger(a) or 0 end
local function snap(tag, mode, frame)
  return {
    tag = tag,
    mode = mode,
    frame = frame,
    thisp = ri(mc + 0x00),
    arg8 = ri(mc + 0x10),
    argc = ri(mc + 0x14),
    wmHits = ri(ts + 0xB8),
    eatHits = ri(ts + 0xBC),
    recFullwm = ri(ts + 0xA8),
    playFullwm = ri(ts + 0xAC),
    playNullFb = ri(ts + 0xB0),
    playDirect = ri(ts + 0xF8),
    injectMode = ri(ts + 0x30),
    inputSource = ri(ts + 0x5C),
  }
end

local p = {
  modePrev = ri(ts + 0x00),
  snaps = {},
  maxFullwm = 0,
  maxNullFb = 0,
  maxDirect = 0,
  mode2Seen = false,
  done = false,
  msg = "probe started",
}
_G.__hwFullwmProbe = p

p.timer = createTimer(nil)
p.timer.Enabled = false
p.timer.Interval = 10
p.timer.OnTimer = function()
  if p.done then return end
  local ok, err = pcall(function()
    local mode = ri(ts + 0x00)
    local frame = ri(ts + 0x0C)

    if mode == 2 then
      p.mode2Seen = true
      local fe = ri(ts + 0xAC)
      local nf = ri(ts + 0xB0)
      local de = ri(ts + 0xF8)
      if fe > p.maxFullwm then p.maxFullwm = fe end
      if nf > p.maxNullFb then p.maxNullFb = nf end
      if de > p.maxDirect then p.maxDirect = de end
    end

    if mode ~= p.modePrev then
      if mode == 1 then
        p.snaps[#p.snaps + 1] = snap("rec_start", mode, frame)
      elseif p.modePrev == 1 and mode == 0 then
        p.snaps[#p.snaps + 1] = snap("rec_stop", mode, frame)
      elseif mode == 2 then
        p.snaps[#p.snaps + 1] = snap("play_start", mode, frame)
      elseif p.modePrev == 2 and mode == 0 then
        p.snaps[#p.snaps + 1] = snap("play_stop", mode, frame)

        local recStop, playStart, playStop = nil, nil, nil
        for _, s in ipairs(p.snaps) do
          if s.tag == "rec_stop" then recStop = s end
          if s.tag == "play_start" then playStart = s end
          if s.tag == "play_stop" then playStop = s end
        end

        local lines = {}
        lines[#lines + 1] = "=== HW FULLWM MSGCAP PROBE ==="
        lines[#lines + 1] = string.format("mode2Seen=%s", tostring(p.mode2Seen))
        if playStart then
          lines[#lines + 1] = string.format(
            "playStart: inject_mode=%d input_source=%d frame=%d",
            playStart.injectMode, playStart.inputSource, playStart.frame)
        end
        lines[#lines + 1] = string.format(
          "playCounters: fullwmEntries=%d msgcapNullFallbacks=%d directEntries=%d",
          p.maxFullwm, p.maxNullFb, p.maxDirect)

        if recStop and playStart then
          local sameThis = (recStop.thisp == playStart.thisp)
          local sameArgs = (recStop.arg8 == playStart.arg8 and recStop.argc == playStart.argc)
          lines[#lines + 1] = string.format(
            "msgCap rec_stop -> play_start: this 0x%X -> 0x%X (%s), arg8 0x%X -> 0x%X, argC 0x%X -> 0x%X",
            recStop.thisp, playStart.thisp, sameThis and "same" or "changed",
            recStop.arg8, playStart.arg8, recStop.argc, playStart.argc)
          lines[#lines + 1] = string.format("msgCap args changed=%s", sameArgs and "no" or "yes")
        end

        if playStop then
          lines[#lines + 1] = string.format(
            "playStop: wmHits=%d eatHits=%d recFullwmInjectCount=%d playFullwmEntries=%d",
            playStop.wmHits, playStop.eatHits, playStop.recFullwm, playStop.playFullwm)
        end

        local verdict = "PASS: playback used fullwm path."
        if not playStart then
          verdict = "ERR: no play_start observed."
        elseif playStart.injectMode ~= 2 then
          verdict = "ERR: playback did not use inject_mode=2."
        elseif p.maxFullwm <= 0 then
          verdict = "ERR: fullwm playback path not entered."
        elseif p.maxNullFb > 0 then
          verdict = "WARN: tasMsgCap null fallback occurred during playback."
        elseif recStop and playStart then
          local sameThis = (recStop.thisp == playStart.thisp)
          local sameArgs = (recStop.arg8 == playStart.arg8 and recStop.argc == playStart.argc)
          local noWmRec = (recStop.wmHits == 0)
          if sameThis and sameArgs and noWmRec then
            verdict = "WARN: possible stale tasMsgCap (this/args unchanged and no WM captures during REC)."
          elseif sameThis and not sameArgs then
            verdict = "PASS: fullwm playback used; msgCap.this reused but args refreshed."
          elseif not sameThis then
            verdict = "PASS: fullwm playback used; msgCap.this refreshed across restart."
          end
        end
        lines[#lines + 1] = "verdict: " .. verdict

        p.msg = table.concat(lines, "\n")
        print(p.msg)
        p.done = true
        p.timer.Enabled = false
        pcall(function() p.timer.destroy() end)
      end

      p.modePrev = mode
    end
  end)

  if not ok then
    p.done = true
    p.msg = "ERR: " .. tostring(err)
    p.timer.Enabled = false
    pcall(function() p.timer.destroy() end)
  end
end

p.timer.Enabled = true
return "hw-fullwm-msgcap-probe running: do REC -> STOP -> PLAY, then read _G.__hwFullwmProbe.msg"
