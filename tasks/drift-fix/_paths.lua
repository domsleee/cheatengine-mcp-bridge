local function scriptDir()
  local src = debug.getinfo(1, "S").source or ""
  src = src:gsub("^@", "")
  src = src:gsub("/", "\\")
  return src:match("^(.*)\\[^\\]+$") or "."
end

local function joinPath(...)
  local parts = { ... }
  local out = tostring(parts[1] or ""):gsub("/", "\\")
  for i = 2, #parts do
    local part = tostring(parts[i] or ""):gsub("/", "\\")
    out = out:gsub("\\+$", "")
    part = part:gsub("^\\+", "")
    out = out .. "\\" .. part
  end
  return out
end

local driftRoot = scriptDir()
local tasksRoot = driftRoot:match("^(.*)\\drift%-fix$")
if not tasksRoot then
  error("_paths.lua must live under tasks\\drift-fix")
end

local repoRoot = tasksRoot:match("^(.*)\\tasks$")
if not repoRoot then
  error("_paths.lua expected parent tasks directory")
end

local M = {
  repoRoot = repoRoot,
  tasksRoot = tasksRoot,
  driftRoot = driftRoot,
  dataDir = joinPath(driftRoot, "data"),
  logDir = joinPath(driftRoot, "logs"),
  cacheDir = joinPath(driftRoot, "caches"),
  regressionCacheDir = joinPath(driftRoot, "caches", "regression"),
  focusScript = joinPath(tasksRoot, "_focus_hwnd.ps1"),
  tasUi = joinPath(tasksRoot, "TAS-ui.lua"),
  picoSerial = joinPath(tasksRoot, "pico", "serial.lua"),
  fullDriftTest = joinPath(driftRoot, "_full_drift_test.lua"),
  profilePolicy = joinPath(driftRoot, "_profile_policy.lua"),
}

function M.data(name)
  return joinPath(M.dataDir, name)
end

function M.log(name)
  return joinPath(M.logDir, name)
end

function M.cache(name)
  return joinPath(M.cacheDir, name)
end

function M.regressionCache(name)
  return joinPath(M.regressionCacheDir, name)
end

return M
