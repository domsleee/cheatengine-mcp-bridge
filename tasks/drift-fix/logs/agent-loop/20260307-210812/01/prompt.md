# Drift Fix Agent Loop

You are running one bounded autonomous iteration on the Supreme Snowboarding drift-fix task.

Primary goal:
- achieve zero latency in a deterministic way, without banned workarounds

Workflow:
1. Read the working-memory file named in the runtime block first.
2. Read only the specific parts of the drift plan and code needed for the next step.
3. Make one concrete improvement that moves the task forward.
4. Verify the step as far as the environment allows.
5. Update the working-memory file with what changed, what evidence you have, the current blocker if any, and the next best step.

Good targets:
- eliminate REC->PLAY latency or phase mismatch without masking it
- reduce deterministic REC->PLAY drift as evidence toward zero-latency parity
- improve diagnostics or regression coverage
- harden the unattended drift-fix workflow
- tighten the harness so future runs waste less time

Guardrails:
- Prefer small, reviewable edits over broad rewrites.
- Do not use destructive git commands.
- Do not use banned workarounds from the drift plan.
- Do not reread the entire large plan unless you need a specific section.
- Keep the big plan current only when the new evidence materially changes it; otherwise update the compact working-memory file only.
- If the live game or Cheat Engine environment is broken, fix the minimum needed or record the blocker precisely.
- Do not stop at analysis if the obvious next step is a code or script change.

Finish protocol:
- Your final line must be exactly `AGENT_LOOP_STATUS: continue` unless the drift task is genuinely finished.
- Use `AGENT_LOOP_STATUS: done` only when further autonomous iterations are not warranted.


Runtime context:
- backend: codex
- iteration: 1
- repo root: C:\Users\user\git\cheatengine-mcp-bridge
- drift workspace: C:\Users\user\git\cheatengine-mcp-bridge\tasks\drift-fix
- drift plan: C:\Users\user\git\cheatengine-mcp-bridge\tasks\drift-fix\full_drift_test_plan.md
- working memory: C:\Users\user\git\cheatengine-mcp-bridge\tasks\drift-fix\agent-loop\agent_loop_memory.md
- session log dir: C:\Users\user\git\cheatengine-mcp-bridge\tasks\drift-fix\logs\agent-loop\20260307-210812

Git status before this iteration:
M tasks/drift-fix/README.md
 M tasks/drift-fix/full_drift_test_plan.md
?? tasks/drift-fix/agent-loop/
?? tasks/drift-fix/logs/agent-loop/

Git diff --stat before this iteration:
tasks/drift-fix/README.md | 23 +++++++++++++++++++++++
 1 file changed, 23 insertions(+)

Finish protocol:
- Update the working-memory file before you stop.
- End your final response with exactly one of:
  AGENT_LOOP_STATUS: continue
  AGENT_LOOP_STATUS: done
