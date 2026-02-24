#!/usr/bin/env nu

# Revive Supreme: launch the game then restart CE with auto-attach
let script_dir = if "FILE_PWD" in ($env | columns) { $env.FILE_PWD } else { $env.PWD }
let supreme_ps1 = ($script_dir | path join "supreme.ps1")

if not ($supreme_ps1 | path exists) {
  error make { msg: $"supreme.ps1 not found at ($supreme_ps1)" }
}

pwsh -NoProfile -File $supreme_ps1
http get http://localhost:6680/restart-ce
