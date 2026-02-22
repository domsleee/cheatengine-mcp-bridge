-- ============================================================================
-- Input Method Tester for Supreme Snowboarding v1.035
-- ============================================================================
-- Tests 8 different input injection methods to see which ones steer the player.
-- Each button holds LEFT for 5 seconds then releases.
--
-- RESULTS (tested 2026-02-22):
--   1. PostMessageA (single keydown)      — WORKS
--   2. PostMessageA (repeat every 20ms)   — WORKS
--   3. SendMessageA (synchronous)         — DOES NOT WORK
--   4. keybd_event (OS-level)             — DOES NOT WORK
--   5. Buffer write game_code [buf+0x3A]  — DOES NOT WORK
--   6. Buffer write VK-indexed [buf+0x25] — DOES NOT WORK
--   7. Both buffer offsets                — DOES NOT WORK
--   8. PostMessage + Buffer write combo   — WORKS (PostMessage is the active part)
--
-- Conclusion: PostMessage is the ONLY viable injection method.
-- ============================================================================

if testForm then testForm.destroy() end

local postMsgAddr = getAddress("user32.PostMessageA")
local sendMsgAddr = getAddress("user32.SendMessageA")
local keybdAddr = getAddress("user32.keybd_event")

local hwnd = findWindow(nil, "Supreme Snowboarding")
if not hwnd or hwnd == 0 then hwnd = findWindow("Supreme", nil) end

local f = createForm(false)
testForm = f
f.Caption = "Input Tester - HOLD LEFT 5s"
f.Width = 360
f.Height = 420
f.Position = "poScreenCenter"

local lblStatus = createLabel(f)
lblStatus.Left = 10; lblStatus.Top = 10; lblStatus.Width = 340
lblStatus.Caption = "Pick a method. Each holds LEFT for 5 seconds."
lblStatus.Font.Size = 9

local running = false
local DURATION_MS = 5000
local TICK_MS = 20

local function makeButton(parent, top, caption, startFn, tickFn, stopFn)
  local btn = createButton(parent)
  btn.Left = 10; btn.Top = top; btn.Width = 330; btn.Height = 34
  btn.Caption = caption
  btn.OnClick = function()
    if running then return end
    running = true
    lblStatus.Caption = "ACTIVE: " .. caption
    startFn()
    local t = createTimer(nil)
    t.Interval = TICK_MS
    local elapsed = 0
    t.OnTimer = function()
      elapsed = elapsed + TICK_MS
      if elapsed >= DURATION_MS then
        stopFn()
        t.Enabled = false; t.destroy()
        lblStatus.Caption = "Done: " .. caption
        running = false
        return
      end
      tickFn()
    end
  end
  return btn
end

local y = 35

-- Resolve key buffer
local inputObj = readInteger(getAddress("Supreme_Game.dll") + 0x1D5450)
local keyboard = readInteger(inputObj + 0x530)
local buffer = readInteger(keyboard + 0x30)

-- 1. PostMessageA - send keydown once, keyup at end
makeButton(f, y, "1. PostMessageA (single keydown)",
  function() executeCodeEx(0, nil, postMsgAddr, hwnd, 0x100, 0x25, 0x014B0001) end,
  function() end,
  function() executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x25, 0xC14B0001) end
)
y = y + 40

-- 2. PostMessageA - repeat keydown every tick
makeButton(f, y, "2. PostMessageA (repeat keydown 20ms)",
  function() end,
  function() executeCodeEx(0, nil, postMsgAddr, hwnd, 0x100, 0x25, 0x014B0001) end,
  function() executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x25, 0xC14B0001) end
)
y = y + 40

-- 3. SendMessageA - send keydown once
makeButton(f, y, "3. SendMessageA (single keydown)",
  function() executeCodeEx(0, nil, sendMsgAddr, hwnd, 0x100, 0x25, 0x014B0001) end,
  function() end,
  function() executeCodeEx(0, nil, sendMsgAddr, hwnd, 0x101, 0x25, 0xC14B0001) end
)
y = y + 40

-- 4. keybd_event
makeButton(f, y, "4. keybd_event (hold)",
  function() executeCodeEx(0, nil, keybdAddr, 0x25, 0x4B, 0x01, 0) end,
  function() end,
  function() executeCodeEx(0, nil, keybdAddr, 0x25, 0x4B, 0x03, 0) end
)
y = y + 40

-- 5. Direct buffer game_code [buf+0x3A] - force every tick
makeButton(f, y, "5. Buffer game_code [buf+0x3A]=1",
  function() writeBytes(buffer + 0x3A, 1) end,
  function() writeBytes(buffer + 0x3A, 1) end,
  function() writeBytes(buffer + 0x3A, 0) end
)
y = y + 40

-- 6. Direct buffer VK-indexed [buf+0x25] - force every tick
makeButton(f, y, "6. Buffer VK-indexed [buf+0x25]=1",
  function() writeBytes(buffer + 0x25, 1) end,
  function() writeBytes(buffer + 0x25, 1) end,
  function() writeBytes(buffer + 0x25, 0) end
)
y = y + 40

-- 7. Both buffer offsets
makeButton(f, y, "7. Buffer BOTH [+0x3A] and [+0x25]",
  function() writeBytes(buffer + 0x3A, 1); writeBytes(buffer + 0x25, 1) end,
  function() writeBytes(buffer + 0x3A, 1); writeBytes(buffer + 0x25, 1) end,
  function() writeBytes(buffer + 0x3A, 0); writeBytes(buffer + 0x25, 0) end
)
y = y + 40

-- 8. PostMessage + buffer write combo
makeButton(f, y, "8. PostMsg + Buffer [+0x3A] combo",
  function()
    executeCodeEx(0, nil, postMsgAddr, hwnd, 0x100, 0x25, 0x014B0001)
    writeBytes(buffer + 0x3A, 1)
  end,
  function() writeBytes(buffer + 0x3A, 1) end,
  function()
    writeBytes(buffer + 0x3A, 0)
    executeCodeEx(0, nil, postMsgAddr, hwnd, 0x101, 0x25, 0xC14B0001)
  end
)
y = y + 40

f.Height = y + 20
f.show()

print(string.format("Input tester ready. buf=0x%X hwnd=0x%X", buffer, hwnd))
