# Drift Decision Log

## Purpose

This file is the history layer for the drift task.

It should record only decisions and the evidence that changed them.

It should not become:

- a full experiment dump
- a restatement of the current branch
- a replacement for raw logs, CSVs, or caches

Use:

- `goal_and_branch.md` for current direction
- `system_map.md` for TAS-side architecture
- `game_runtime_model.md` for game/runtime architecture
- `tas_state_map.md` for the control surface

## Entry Template

For each meaningful decision, add one short entry with:

1. Date
2. Branch/config
3. Question
4. Evidence
5. Decision
6. Consequence / next action

## Example Format

```md
## YYYY-MM-DD - Short Title

- Branch/config:
- Question:
- Evidence:
- Decision:
- Consequence:
```

## Entries

## 2026-03-15 - Rename Plan File To Acceptance Contract

- Branch/config:
  - documentation structure only
- Question:
  - should the old plan file remain a mixed notebook, or become a strict acceptance doc?
- Evidence:
  - the old `full_drift_test_plan.md` still mixed:
    - acceptance rules
    - implementation prescriptions
    - historical findings
  - the current note stack already has better homes for branch choice, architecture, and history
- Decision:
  - rename the contract file to `acceptance_criteria.md`
  - rewrite it as acceptance-only
  - move implementation and history concerns out to the other docs
- Consequence:
  - `goal_and_branch.md` now owns "what are we doing now?"
  - `acceptance_criteria.md` now owns "what counts as done?"

## 2026-03-15 - Restructure Drift Workspace By Role

- Branch/config:
  - workspace layout only
- Question:
  - how should `tasks/drift-fix/` be organized so runnable harness code, docs, and side experiments do not compete for attention?
- Evidence:
  - the root folder mixed:
    - active Lua harnesses
    - current investigation notes
    - autonomous loop tooling
  - `agent-loop/` is useful background tooling, but not part of the core drift workflow
- Decision:
  - move the note stack into `docs/`
  - move autonomous loop tooling into `experiments/`
  - leave the root focused on runnable harness scripts and immediate task files
- Consequence:
  - readers can now treat `docs/` as the canonical note stack
  - experimental automation is still available, but no longer looks like part of the mainline workflow

## 2026-03-15 - Split Notes By Role

- Branch/config:
  - documentation structure only
- Question:
  - how should the notes support the zero-drift goal instead of mixing spec, models, and history?
- Evidence:
  - the old `full_drift_test_plan.md` mixed stable spec, implementation advice, and dated research history
  - subagent review converged on separating:
    - goal/current branch
    - TAS system model
    - game runtime model
    - `tasState` map
    - decision history
- Decision:
  - create a role-based note stack instead of adding more content to the giant plan file
  - `goal_and_branch.md` is the first-read current-state file
  - `system_map.md` stays TAS-side
  - `game_runtime_model.md` stays game-side
  - `tas_state_map.md` is the operational control-surface map
  - `decision_log.md` becomes the history layer
- Consequence:
  - future dated evidence should move here instead of further expanding the acceptance contract

## 2026-03-15 - Live CE Confirms Wrapper Path Is Real

- Branch/config:
  - runtime model verification in live CE against `Supreme.exe`
- Question:
  - is the Supreme loop / wrapper path a real semantic layer, or just an over-read from old notes?
- Evidence:
  - live disassembly confirmed:
    - `Supreme.exe+0x55920` is an active message-loop region
    - `Supreme.exe+0x55980` is the `call ebx` wrapper-call site inside that loop
    - `ebx` resolves to `HMG_Cetsup_Win32.dll+0x1B40`
    - `+0x1B40` forwards a `MSG`-like struct plus two extra caller args into `+0x1830`
    - `+0x1830` does extra state work before calling `+3940/+3980`
  - live disassembly also confirmed gameplay-side helpers:
    - `Supreme_Game.dll+0xD0BA0`
    - `Supreme_Game.dll+0xD0BE0`
    - `Supreme_Game.dll+0xD0C00`
- Decision:
  - treat the wrapper/message-loop path as a real semantic layer, not a speculative theory
  - keep the note stack oriented around matching live semantics, not just reproducing visible key masks
- Consequence:
  - mode12 remains the stronger structural branch for investigation
  - direct handler replay should be treated as downstream-only and therefore potentially incomplete by design

## 2026-03-16 - Mode12 Wrapper Chain Verified Live

- Branch/config:
  - mode12/source2 + useRecArgs=1, force_fixed_tick=2, PostMessage REC (4 steering events)
- Question:
  - does the mode12 wrapper chain actually work end-to-end, and how does it compare to mode10?
- Evidence:
  - REC: 604 frames, 4 events (LEFT down/up, RIGHT down/up), 0 overflow
  - PLAY mode12:
    - all 4 events dispatched (`disp=1`), 0 misses
    - `mode=12`, `src=2` for all events
    - carrier mechanism active: 4 carriers posted, wrapCtx=0x2B4E048 (valid)
    - gate logs populated: `gateSeenLog` shows events were processed by wrapper site
    - maxDriftZ = 1.575
  - PLAY mode10 (same recording):
    - all 4 events dispatched (`disp=1`), 0 misses
    - `mode=10`, `src=2` for all events
    - no carrier mechanism, gate logs empty (gate not used in mode10)
    - maxDriftZ = 5.806
  - mode12 produces ~3.7x less drift than mode10 on identical input
  - note: non-zero drift in both is expected because REC used PostMessage (CE keyDown asymmetry), not Pico HID
- Decision:
  - mode12 wrapper chain is confirmed working and superior to mode10
  - gate/log fields (`tasPlayEventDispLog`, `tasPlayEventGateSeenLog`, `mode12_carrier_posts`, `mode12_last_wrapper_ctx`) all populate correctly during mode12 PLAY
  - mode10 remains a valid comparison branch but not the primary path
- Consequence:
  - repo alignment on mode12 is now verified at both code level (SSB-17) and runtime level (SSB-18)
  - next step: SSB-10 acceptance test with Pico HID (real input) and without force_fixed_tick
