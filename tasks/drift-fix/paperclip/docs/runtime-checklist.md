# Runtime Checklist for Live Supreme Snowboarding Work

Validated 2026-03-15 in heartbeat run `4bbb2698`.

## Prerequisites

Before any live CE/game work in a Paperclip heartbeat, confirm:

1. **CE MCP Bridge is alive**: Call `mcp__cheatengine__ping`. Expect `success: true`.
2. **Game is running**: CE ping returns a valid `process_id`.
3. **revive-supreme available**: The `/revive-supreme` skill is listed in available skills.

## When to revive

Use `/revive-supreme` when:
- Game has crashed or is unresponsive
- CE state is stale (e.g., after a long idle period)
- You need a clean baseline before installing caves
- `mcp__cheatengine__ping` fails or returns an error

After revive, all prior CE state is destroyed — reinstall caves from scratch.

## Validated Capabilities (SSB-3)

| Capability | Status | Details |
|---|---|---|
| `mcp__cheatengine__ping` | OK | CE MCP Bridge v11.4.0, process 7384 |
| `/revive-supreme` skill | OK | Available in skill list, documented in AGENTS.md |
| Instructions path | OK | `agents/founding-engineer/AGENTS.md` loaded via `instructionsFilePath` |
| CE MCP tools | OK | Full tool suite visible (`mcp__cheatengine__*`) |

## Downstream Issues

Issues that depend on live CE/game runtime can reference this checklist. Always run step 1 (`ping`) at the start of a heartbeat before attempting CE operations.
