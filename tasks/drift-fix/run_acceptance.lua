-- Acceptance test launcher
-- Paste this into CE Lua Engine and click Execute.
-- Assumes caves are NOT yet installed (will install them).

-- Auto-detect repo root from this script or from known CE working dir
local repo
do
  local src = debug.getinfo(1, "S").source or ""
  src = src:gsub("^@", ""):gsub("/", "\\")
  local dir = src:match("^(.*)\\[^\\]+$")
  if dir then
    repo = dir:match("^(.*)\\tasks\\drift%-fix$")
  end
end
if not repo then
  -- Fallback: scan common locations
  for _, candidate in ipairs({
    "C:\\Users\\user\\git\\cheatengine-mcp-bridge",
    "C:\\cheatengine-mcp-bridge",
  }) do
    local f = io.open(candidate .. "\\tasks\\TAS-ui.lua", "r")
    if f then f:close(); repo = candidate; break end
  end
end
if not repo then
  error("Cannot find repo root. Run this file from tasks/drift-fix/ or set repo path manually.")
end

-- Install caves + TAS UI
dofile(repo .. "\\tasks\\TAS-ui.lua")

-- Acceptance config: fft=OFF, inject_mode=6, force_direct=2, Pico HID
FT_REC_INJECT_MODE = 6
FT_REC_INPUT_SOURCE = 0
FT_PLAY_INJECT_MODE = 6
FT_PLAY_INPUT_SOURCE = 0
FT_FORCE_FIXED_TICK = 0
FT_PLAY_EVENT_FORCE_DIRECT = 2
FT_PLAY_EVENT_USE_REC_MSG_ARGS = 1
FT_STEER_ENABLED = true
FT_F5_PICO_ONLY = true
FT_PLAY_USE_SELF_CAPTURE = false
FT_MAX_TICKS = 500

-- Run the test
dofile(repo .. "\\tasks\\drift-fix\\_full_drift_test.lua")
