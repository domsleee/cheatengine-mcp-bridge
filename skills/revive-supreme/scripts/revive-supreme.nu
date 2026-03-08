#!/usr/bin/env nu

let script_dir = if "FILE_PWD" in ($env | columns) { $env.FILE_PWD } else { $env.PWD }
let supreme_ps1 = ($script_dir | path join "supreme.ps1")

if not ($supreme_ps1 | path exists) {
  error make { msg: $"supreme.ps1 not found at ($supreme_ps1)" }
}

# Revive Supreme: kills the running game, relaunches it fresh, then restarts
# Cheat Engine with auto-attach. ALL prior state is destroyed — code caves,
# allocations, symbols, Lua globals, and the game process itself are gone.
# After this script completes, CE is already attached to the new game process
# (no need to wait for attach). Re-install any caves/scripts from scratch.
http get http://localhost:6680/kill-ce
pwsh -NoProfile -File $supreme_ps1 -FromRevive
http get http://localhost:6680/restart-ce

# CE steals focus on start, which freezes the game (WaitForSingleObject pause).
# Re-focus the Supreme window so the game resumes.
sleep 1sec
pwsh -NoProfile -Command "Add-Type @'
using System; using System.Runtime.InteropServices;
public class F { [DllImport(\"user32.dll\")] public static extern bool SetForegroundWindow(IntPtr h); }
'@; $h = (Get-Process -Name Supreme -EA SilentlyContinue).MainWindowHandle; if($h){[F]::SetForegroundWindow($h)|Out-Null; Write-Host \"Refocused game (hwnd=$h)\"} else {Write-Host 'WARN: no Supreme window'}"
