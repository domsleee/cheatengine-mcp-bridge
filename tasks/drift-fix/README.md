# Drift Fix Workspace

Active REC/PLAY drift investigation material lives here.

- Lua harnesses and notes stay in `tasks/drift-fix/`
- generated CSV datasets stay in `tasks/drift-fix/data/`
- run logs stay in `tasks/drift-fix/logs/`
- saved REC caches stay in `tasks/drift-fix/caches/`
- fixed-pattern regression caches stay in `tasks/drift-fix/caches/regression/`

Shared utilities that are still used outside drift work remain at `tasks/`, notably `_focus_hwnd.ps1`, `TAS-ui.lua`, `TAS-caves.asm`, and `pico/`.

## Agent Loop

`tasks/drift-fix/agent-loop/agent_loop.nu` is a Ralph-style unattended loop for repeated agent passes on this workspace.

- It supports `codex`, `claude`, and `copilot` backends.
- It uses `tasks/drift-fix/agent-loop/agent_loop_prompt.md` as the per-iteration instructions template.
- It uses `tasks/drift-fix/agent-loop/agent_loop_memory.md` as the compact handoff between fresh agent invocations.
- It writes per-session logs under `tasks/drift-fix/logs/agent-loop/`.

Examples:

```text
nu tasks/drift-fix/agent-loop/agent_loop.nu --backend codex --iterations 10
nu tasks/drift-fix/agent-loop/agent_loop.nu --backend claude --model sonnet --iterations 10
nu tasks/drift-fix/agent-loop/agent_loop.nu --backend copilot --model gpt-5.3-codex --iterations 10
```

Pass backend-specific flags after `--`, for example:

```text
nu tasks/drift-fix/agent-loop/agent_loop.nu --backend codex --iterations 5 --backend-args-json "[\"--add-dir\",\"C:\\Users\\user\\.codex\\memories\"]"
```
