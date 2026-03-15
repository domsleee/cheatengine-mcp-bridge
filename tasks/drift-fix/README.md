# Drift Fix Workspace

Active REC/PLAY drift investigation material lives here.

The folder is split by role so the root stays focused on runnable harness code.

## Layout

- root `*.lua` files: active harnesses, regression runners, and drift utilities
- `docs/`: stable spec, current branch notes, system/runtime models, and decision history
- `experiments/`: side workflows and autonomous tooling that are not the source of truth
- `data/`: generated CSV datasets
- `logs/`: run logs and experiment session logs
- `caches/`: saved REC caches and fixed-pattern regression fixtures

Shared utilities that are still used outside drift work remain at `tasks/`, notably `_focus_hwnd.ps1`, `TAS-ui.lua`, `TAS-caves.asm`, and `pico/`.

## Core Docs

- `tasks/drift-fix/docs/goal_and_branch.md`
- `tasks/drift-fix/docs/system_map.md`
- `tasks/drift-fix/docs/game_runtime_model.md`
- `tasks/drift-fix/docs/tas_state_map.md`
- `tasks/drift-fix/docs/decision_log.md`
- `tasks/drift-fix/docs/full_drift_test_plan.md`

## Experiments

`tasks/drift-fix/experiments/agent-loop/agent_loop.nu` is a Ralph-style unattended loop for repeated agent passes on this workspace.

- It supports `codex`, `claude`, and `copilot` backends.
- It uses `tasks/drift-fix/experiments/agent-loop/agent_loop_prompt.md` as the per-iteration instructions template.
- It uses `tasks/drift-fix/experiments/agent-loop/agent_loop_memory.md` as the compact handoff between fresh agent invocations.
- It writes per-session logs under `tasks/drift-fix/logs/agent-loop/`.
- It runs `skills/revive-supreme/scripts/revive-supreme.nu` before every real agent iteration, so each pass starts from a fresh game/CE process state.

Examples:

```text
nu tasks/drift-fix/experiments/agent-loop/agent_loop.nu --backend codex --iterations 10
nu tasks/drift-fix/experiments/agent-loop/agent_loop.nu --backend claude --model sonnet --iterations 10
nu tasks/drift-fix/experiments/agent-loop/agent_loop.nu --backend copilot --model gpt-5.3-codex --iterations 10
nu tasks/drift-fix/experiments/agent-loop/agent_loop.nu --backend codex --until-done
nu tasks/drift-fix/experiments/agent-loop/agent_loop.nu --backend codex --until-done --max-iterations 25
```

Pass backend-specific flags after `--`, for example:

```text
nu tasks/drift-fix/experiments/agent-loop/agent_loop.nu --backend codex --iterations 5 --backend-args-json "[\"--add-dir\",\"C:\\Users\\user\\.codex\\memories\"]"
```

Notes:

- `--until-done` keeps iterating until the agent ends with `AGENT_LOOP_STATUS: done`.
- `--max-iterations 0` means no cap in `--until-done` mode; set a positive value if you want a safety limit.
