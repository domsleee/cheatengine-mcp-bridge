# Supreme Drift System Map

## Purpose

This file is the working system map for the REC->PLAY drift investigation.

It is meant to answer four questions quickly:

1. What are the critical subsystems?
2. Which file owns each subsystem?
3. Which `tasState` fields and logs each subsystem reads/writes?
4. Which parts are understood vs still need live verification?

This is intentionally narrower than `full_drift_test_plan.md`.

## Canonical Sources

- Harness spec and research log: `full_drift_test_plan.md`
- Goal and current branch: `goal_and_branch.md`
- Game/runtime model: `game_runtime_model.md`
- Control-surface map: `tas_state_map.md`
- Main harness: `tasks/drift-fix/_full_drift_test.lua`
- Regression runner: `tasks/drift-fix/_drift_regression_suite.lua`
- Cave implementation: `tasks/TAS-caves.asm`
- UI bootstrap and operator path: `tasks/TAS-ui.lua`
- Experimental handoff memory: `../experiments/agent-loop/agent_loop_memory.md`

## Runtime Model

At a high level the system is:

1. `TAS-ui.lua` installs caves and seeds function pointers / HWND / initial `tasState`.
2. `_full_drift_test.lua` drives a 3-phase run:
   - baseline REC
   - steered REC
   - PLAY from the recorded log
3. `TAS-caves.asm` hooks the game and implements:
   - input capture
   - playback dispatch
   - coord capture
   - diagnostics
4. The harness compares:
   - baseline vs REC to prove steering happened
   - REC vs PLAY to measure drift

## Main Subsystems

### 1. Bootstrap / Cave Install

Owner:
- `tasks/TAS-ui.lua`
- `tasks/drift-fix/_full_drift_test.lua`

Responsibility:
- install or verify cave version
- resolve CE symbols
- seed HWND and Win32 function pointers into `tasState`
- verify the game is alive enough to test

Important state:
- `tasState+0x10` HWND
- `tasState+0x14` `PostMessageA`
- `tasState+0x514` `SetForegroundWindow`
- `tasState+0x518` `SendMessageA`
- `tasState+0x534` `GetAsyncKeyState`
- `tasState+0x5F0/0x5F4/0x5F8` message-pump helpers
- `tasCaveVersion`

Current understanding:
- understood statically
- still needs live confirmation after each revive because all symbols and allocations are destroyed

### 2. Restart / F5 Safety Path

Owner:
- `tasks/drift-fix/_full_drift_test.lua`
- `tasks/TAS-ui.lua`

Responsibility:
- restart race safely without stale replay pointers or wrapper-hook crashes
- temporarily unhook restart-sensitive caves
- wait for fresh frame source before continuing

Critical code:
- `_full_drift_test.lua`: `buildHookSiteTable`, `unhookAllCaves`, `rehookAllCaves`, `sendF5`

Sensitive hooks:
- Cave 1
- Cave 3B (`Supreme.exe+0x55980`)

Current understanding:
- harness-level behavior is understood
- restart semantics are separate from drift semantics and should be treated as a gate

### 3. Pico / HID Input Path

Owner:
- `tasks/drift-fix/_full_drift_test.lua`
- `tasks/pico/serial.lua`

Responsibility:
- open Pico serial port
- verify HID liveness
- drive real steering during REC
- stay out of the way during PLAY

Important behavior:
- REC should use real HID input
- PLAY must close Pico and replay only from captured logs/cache

Current understanding:
- harness side is understood
- HID reliability remains environmental, not purely algorithmic

### 4. REC Capture Path

Owner:
- `tasks/TAS-caves.asm`
- driven by `_full_drift_test.lua`

Responsibility:
- record input per tick
- record coords per tick
- record event metadata and diagnostics

Key outputs:
- `tasInputLog`
- `tasCoords`
- `tasRec*` logs
- event stream at `tasState+0xA000`

Current investigation target:
- confirm which REC modes are passive vs invasive in the live cave
- verify exactly where WM/event metadata is captured relative to game phases

### 5. REC Cache / Event Model

Owner:
- `tasks/drift-fix/_full_drift_test.lua`
- `tasks/drift-fix/_drift_regression_suite.lua`

Responsibility:
- persist a recording to disk
- reload it for deterministic replay experiments
- optionally rebuild ordered events from mask transitions

Key functions:
- `saveRecCache`
- `loadRecCache`
- `__ftRebuildEventsFromTransitions`

Current understanding:
- cache format is understood statically
- event provenance fields (`phase`, `ret`, `arg10`, `arg14`, `loopSeq`) are critical for replay experiments

### 6. PLAY Dispatch Path

Owner:
- `tasks/TAS-caves.asm`

Responsibility:
- convert recorded input/event state back into live game input effects
- capture playback coords and playback-side diagnostics

Core branch:
- source2 ordered-event replay in Cave 2 and related wrapper-site paths

Important modes called out in code/comments:
- mode 8: `PostMessage` path
- mode 10: `SendMessage` path
- mode 11: wrapper-call from Cave 2
- mode 12: replay from the real `Supreme.exe+0x55980` loop wrapper site

Critical labels:
- `tr_play_event_mode`
- `tr_play_event_applymask_state`
- `tr_play_event_postmsg`
- `tr_play_event_sendmsg`
- `tr_play_event_wrapmsg`
- `tp_mode12_*`

Current investigation target:
- determine which playback branch is actually the current main line
- trace exact ownership of:
  - event offset gating
  - loop ordinal gating
  - dispatch vs state-only application

### 7. Drift Diagnostics

Owner:
- `tasks/drift-fix/_full_drift_test.lua`
- backing logs in `tasks/TAS-caves.asm`

Responsibility:
- compute verdict metrics
- expose timing and phase mismatches
- emit event-local and transition-local evidence

Key outputs:
- `PLAY: driftZ=... driftX=...`
- `DRIFT_*`
- `PLAY_EVENT_*`
- `EVENT_RESP_*`
- `TRANS_PHASE_*`
- final `VERDICT`

Current understanding:
- diagnostics are rich enough to support root-cause work
- the main risk is mixing metrics from different playback branches or unstable runs

## Critical Sections To Deep-Dive

These are the sections that deserve direct static reading plus live disassembly / hook checks.

1. Restart-safe F5 flow
   - Why Cave 1 and Cave 3B must be suspended
   - When `replayCapture` becomes trustworthy again

2. REC event capture
   - Where event rows at `tasState+0xA000` are produced
   - How `phase`, `ret`, and `loopSeq` are latched

3. Source2 event dispatcher
   - How `play_event_pos` advances
   - When events are marked missed
   - When dispatch falls back to state-only behavior

4. Mode12 loop-site replay
   - How wrapper-call ordinal gating works
   - How carrier posts and fallback interact
   - Which conditions produce `disp=1` vs `disp=0`

5. Apply-mask / apply-rec-state side paths
   - Whether they are primary semantics or parity assists
   - Which branches call them before vs after dispatch

## Branch Alignment Problem

The repo currently points to different "main" playback branches depending on file:

- `_full_drift_test.lua` defaults are still legacy-friendly
- `_drift_regression_suite.lua` hardcodes `source2 + mode10`
- `agent_loop_memory.md` currently says the main line is `source2 + mode12 + useRecArgs=1`

Before interpreting new metrics, we should pick one authoritative branch and stamp it in all three places.

## Immediate Next Steps

1. Build a dedicated `tasState` map with offset, owner, meaning, and read/write sites.
2. Trace the exact cave labels for:
   - REC event capture
   - source2 dispatch loop
   - mode12 loop-site gate
3. Reconnect CE, reinstall caves, and verify the live hook sites and current bytes match the static map.
4. Record one end-to-end branch trace for the chosen playback path.

## Open Questions

1. Which playback branch should be treated as authoritative right now: mode10 or mode12?
2. Which REC path is the real reference path for current experiments?
3. Which `tasState` fields are now historical tuning baggage vs still semantically required?
4. Where exactly is the first divergence between:
   - recorded event existence
   - recorded event timing
   - actual dispatch
   - resulting physics response
