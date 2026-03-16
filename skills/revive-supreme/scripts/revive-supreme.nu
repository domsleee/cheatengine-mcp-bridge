#!/usr/bin/env nu

let script_dir = if "FILE_PWD" in ($env | columns) { $env.FILE_PWD } else { $env.PWD }
let supreme_ps1 = ($script_dir | path join "supreme.ps1")
let repo_root = ($script_dir | path join ".." | path join ".." | path join ".." | path expand)
let focus_ps1 = ($repo_root | path join "tasks" | path join "_focus_hwnd.ps1")
let minimize_ps1 = ($script_dir | path join "minimize-ce-focus-game.ps1")

if not ($supreme_ps1 | path exists) {
  error make { msg: $"supreme.ps1 not found at ($supreme_ps1)" }
}

# Revive Supreme: kills the running game, relaunches it fresh, then restarts
# Cheat Engine with auto-attach. ALL prior state is destroyed — code caves,
# allocations, symbols, Lua globals, and the game process itself are gone.
# After this script completes, CE is already attached to the new game process
# (no need to wait for attach). Re-install any caves/scripts from scratch.

print "=== Step 1: Kill CE ==="
http get http://localhost:6680/kill-ce

print "=== Step 2: Launch game with -p (instant_play) ==="
pwsh -NoProfile -File $supreme_ps1 -FromRevive

print "=== Step 3: Restart CE (auto-attach, minimized) ==="
# CE steals focus on start, which freezes the game via the NVIDIA OpenGL
# driver's WaitForSingleObject pause. To prevent this, we start CE minimized
# and immediately refocus the game before the GL driver detects focus loss.
http get http://localhost:6680/restart-ce

print "=== Step 4: Minimize CE + Refocus game ==="
pwsh -NoProfile -File $minimize_ps1

# Additional focus attempts with settle time
sleep 500ms
if ($focus_ps1 | path exists) {
  pwsh -NoProfile -File $focus_ps1 -Retries 10 -SettleMs 100
}

# Verify game process is still running and supreme-service is reachable
print "=== Step 5: Verify game alive ==="
sleep 1sec
let game_procs = (ps | where name =~ "(?i)supreme" | where name !~ "service" | length)
if $game_procs > 0 {
  print $"Game process alive: ($game_procs) Supreme process found"
} else {
  print "WARN: No Supreme process found — game may have crashed during launch"
}

print "=== Revive complete ==="
