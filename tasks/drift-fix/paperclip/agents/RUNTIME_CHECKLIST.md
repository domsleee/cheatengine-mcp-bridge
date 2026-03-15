# Agent Runtime Checklist

Prerequisites that must hold before any live Supreme Snowboarding / Cheat Engine work inside a Paperclip agent heartbeat.

## 1. Cheat Engine MCP Bridge

- **Endpoint**: `mcp__cheatengine__ping` must return `success: true`.
- **Dependency**: CE must be running and attached to Supreme.exe. The MCP bridge (v11.4+) must be loaded.
- If ping fails, use `/revive-supreme` to restart the full stack.

## 2. Revive Supreme Skill

- **Location**: `.claude/skills/revive-supreme/SKILL.md` (in the paperclip working directory).
- **Invoke**: `/revive-supreme` from any agent whose cwd is the paperclip directory.
- **What it does**: Kills CE, launches Supreme with `-p` (instant play), restarts CE with auto-attach, refocuses game window.
- **Post-revive**: All prior CE state is destroyed. Reinstall caves (`dofile TAS-ui.lua`) and re-run any Lua setup.

## 3. Agent Instructions

- Each agent must have an `instructionsFilePath` set via Paperclip so it loads its AGENTS.md on heartbeat.
- AGENTS.md should reference the revive-supreme skill and when to use it.

## 4. Pre-Work Gate

Before starting any CE/game work in a heartbeat:

1. Call `mcp__cheatengine__ping`. If it fails, run `/revive-supreme`.
2. After revive, ping again to confirm connectivity.
3. Only then proceed with cave installation, TAS recording, or live automation.
