---
name: revive-supreme
description: Restart Supreme Snowboarding and Cheat Engine into a clean attached state. Use when you need a fresh baseline before installing caves, running the drift harness, recovering from stale game or CE state, or when Supreme.exe appears to have crashed, died, or become unusable. Prefer this skill over running supreme.ps1 directly.
---

# Revive Supreme

Run the revive entrypoint, not the raw game launcher.

## Use

Run:

```powershell
nu C:/Users/user/git/cheatengine-mcp-bridge/skills/revive-supreme/scripts/revive-supreme.nu
```

Use this skill immediately if the game process or window disappears, an `Unknown exception` crash leaves the run unusable, or the current CE/game state is no longer trustworthy.

## Contract

- Kill all running Cheat Engine instances.
- Launch a fresh Supreme process and navigate into a race.
- Restart Cheat Engine so it auto-attaches to the new game.
- Treat all prior CE allocations, caves, symbols, and Lua globals as destroyed.

## Guardrails

- Do not run `supreme.ps1` directly for normal recovery flow. It requires `-FromRevive`.
- Do not reorder the restart sequence unless you are explicitly repairing the bootstrap itself.
- After revive completes, reinstall caves and re-run any task-specific Lua setup from scratch.
