# 22P Zero-Drift Fix Plan (Full Handoff Spec)

## 1) Objective
Build a deterministic `22P` REC->PLAY path that reaches zero drift consistently, without regressing `22`.

Success means:
1. Position drift stays at zero (within epsilon) across repeated runs.
2. Input edge timing is reproducible at game-acceptance granularity, not just per-frame mask granularity.
3. `22` baseline remains unchanged and still passes.

## 2) Current Evidence (Why Existing 22P Still Fails)
Observed repeatedly:
1. `playMis=0` while drift still grows.
2. Drift starts near key edges, often shortly after first keydown.
3. `22` can pass zero drift in same environment.

Interpretation:
1. Playback reproduces recorded frame masks correctly.
2. Frame masks are missing timing information needed by physics integration.
3. The missing variable is intra-frame event order/timing (message queue jitter + dispatch sequence).

Conclusion:
Mask log parity is necessary but not sufficient. We must record/replay event sequence timing from the actual game acceptance path.

## 3) Constraints and Guardrails
1. Do not modify `22` playback semantics.
2. Keep legacy 22P mask mode available as fallback while developing event mode.
3. Keep load order controlled to reduce crashes:
   1. load `tasks/TAS-ui.lua`
   2. load `tasks/input-tester.lua`
4. Use one diagnostic run at a time (no large sweeps while unstable).
5. Use window `400..500` minimum, as requested.

## 4) High-Level Fix Architecture
Introduce a new 22P event mode:
1. Record edges at WinMsg handler acceptance point (`HMG_Cetsup_Win32.dll+1830`).
2. Store precise event stream: frame + in-frame order + key + up/down + message params.
3. Replay that stream at same replay frame and same order.
4. Keep frame-mask logging as debug shadow only.

This removes the lossy conversion from events -> mask-only timeline.

## 5) Data Model (Exact)

### 5.1 Event record format
Use fixed-size struct for fast cave writes:
1. `u16 frameOffset`
2. `u16 dispatchSeq`
3. `u8 bitMask` (resolved TAS bit: L/R/U/D/JUMP/SHIFT)
4. `u8 isDown` (1 down, 0 up)
5. `u8 vk`
6. `u8 msgKind` (`WM_KEYDOWN`/`WM_KEYUP`/SYS variants normalized)
7. `u32 lParam`

Size: 12 bytes/event.

### 5.2 `tasState` additions
Reserve stable fields:
1. `+0x5C rec_input_source` (`0=buffer`, `1=wm_live`, `2=wm_events`)
2. `+0x60 rec_wm_live_mask`
3. `+0x64 rec_event_count`
4. `+0x68 play_event_pos`
5. `+0x6C rec_dispatch_seq` (current in-frame sequence counter)
6. `+0x70 rec_last_frame_seen`
7. `+0x74 rec_event_overflow_count`
8. `+0x78 play_event_miss_count`
9. `+0xA000 event_log_base`

### 5.3 Capacity
1. `max_events = floor((state_size - 0xA000)/12)` with hard cap.
2. Guard writes; on overflow increment `rec_event_overflow_count` and stop appending.

## 6) Hook and Capture Behavior

### 6.1 Capture point
Use existing WinMsg capture cave at `+1830` because this is where input is accepted/translated for gameplay.

### 6.2 Sequence numbering
Per replay frame:
1. Read current replay frame.
2. If frame changed from `rec_last_frame_seen`, set `rec_dispatch_seq = 0`, update last frame.
3. For every accepted edge append event with current seq, then increment seq.

### 6.3 Edge filtering
Only log keys relevant to TAS bitmask mapping:
1. LEFT/RIGHT/UP/DOWN
2. CTRL/LCTRL => JUMP bit
3. SHIFT/LSHIFT => SHIFT bit

### 6.4 State reset points
On REC start:
1. zero `rec_event_count`, `play_event_pos`, overflow/miss counters
2. set `rec_last_frame_seen = -1`
3. set `rec_dispatch_seq = 0`
4. clear event buffer region

On PLAY start:
1. zero `play_event_pos`, `play_event_miss_count`
2. reset previous mask tracker for compatibility logic

## 7) Event Playback Behavior

### 7.1 Timing anchor
Use existing `play_start_frame` latch logic so event offsets align with current replay base.

### 7.2 Consume algorithm
At each replay tick:
1. compute current `offset = replayFrame - play_start_frame`
2. while `play_event_pos < rec_event_count` and `event.offset == offset`:
   1. inject event (`full WinMsg` preferred)
   2. advance `play_event_pos`
3. if `event.offset < offset`, count as missed event and advance with `play_event_miss_count++`.

### 7.3 Injection path
Prefer full WinMsg call (`+1830`) using recorded message shape:
1. `uMsg` from `msgKind` normalized to keydown/keyup
2. `wParam` from `vk`
3. `lParam` from recorded `lParam`

Fallback:
If context missing, fallback to direct handler with equivalent scan/vk.

## 8) Lua API Changes

### 8.1 `run22PRecordPlayMulti` params
Add explicit mode selector:
1. `recordMode = "mask" | "event"` default `"event"` after stable.
2. `playMode = "mask" | "event"` for A/B tests.

### 8.2 Return payload additions
Return structured diagnostics:
1. `eventCount`
2. `eventOverflowCount`
3. `playEventMissCount`
4. `firstEventDelta` (rec vs play frame/seq)
5. `edgeAttribution[]`:
   1. edge id
   2. rec frame/seq
   3. play frame/seq
   4. buffer flip frame
   5. motion response frame

## 9) Diagnostic Protocol

### 9.1 Required baseline checks
Before every change:
1. load scripts in safe order
2. run `22` baseline
3. verify no hook conflicts

### 9.2 22P validation loop
For each build:
1. run one `22P` with `400..500`
2. inspect:
   1. `firstDrift`, `maxDrift`
   2. `recMis`, `playMis`
   3. event counters
   4. first edge deltas
3. run 5 repeats once single run looks good.

### 9.3 Pass criteria
Across 5 repeats:
1. `firstDrift=-1`
2. `maxDrift<=epsilon`
3. `playMis=0`
4. `eventOverflowCount=0`
5. `playEventMissCount=0`

## 10) Phased Execution Plan (Commit Strategy)

### Phase A: Harness safety
1. Ensure version constants aligned.
2. Keep load order explicit and documented.
3. Commit.

### Phase B: Event data plumbing
1. Add state fields and event struct storage.
2. Add reset/init logic.
3. Commit.

### Phase C: Event recorder
1. Append events at `+1830`.
2. Add overflow guards and seq logic.
3. Emit debug counters.
4. Commit.

### Phase D: Event playback
1. Add consumer in playback path.
2. Inject full WinMsg events in recorded order.
3. Keep legacy mask path untouched.
4. Commit.

### Phase E: Diagnostics
1. Add edge delta telemetry.
2. Add detailed summary output.
3. Commit.

### Phase F: Stabilization
1. Run repeated tests.
2. Tune only if deltas show systematic +/-1 frame.
3. Default `22P` to event mode after passing.
4. Commit.

## 11) Known Failure Modes and Mitigations
1. Crash from bad register preservation in caves:
   1. verify overwritten bytes replay exactly
   2. preserve/restore clobbered regs before jump back
2. Hook collision:
   1. detect foreign `E9` hooks and fail fast with clear message
   2. do not blindly overwrite unknown hooks
3. Replay pointer null:
   1. guard all recorder/playback logic
   2. return structured error instead of partial writes
4. Restart non-determinism:
   1. keep restart logic conservative
   2. avoid aggressive timeout tuning during core fix

## 12) Minimum Code Touch Map
Primary files:
1. `tasks/TAS-caves.asm`
2. `tasks/input-tester.lua`
3. `tasks/TAS-ui.lua` (only version/default toggles)

Areas to modify:
1. WinMsg capture cave (`+1830`) event append
2. record/play mode branch in TAS cycle cave
3. `run22PRecordPlayMulti` mode controls and reporting

Areas to avoid touching:
1. existing `22` baseline method behavior
2. unrelated risky method hooks unless needed for diagnostics

## 13) Final Acceptance Definition
The fix is done only when:
1. `22` remains stable and unchanged.
2. `22P` event mode produces zero drift repeatedly at `400..500`.
3. Diagnostics demonstrate edge timing parity (frame + seq), not just mask parity.
4. Crash frequency during normal load/run sequence is not increased.

## 14) Session Postmortem (Errors Made + Preventive Rules)

This section captures concrete mistakes from this debugging session so a future model does not repeat them.

### 14.1 Error: Running with stale symbols after process relaunch
What happened:
1. After game/CE restart, old symbol addresses (`tasState`, `replayCapture`) were still referenced.
2. Calls succeeded superficially but pointed into stale memory.
3. This caused false diagnostics and instability.

Prevention:
1. On every process attach/relaunch, run a hard "freshness check" before any writes:
   1. confirm module bases non-zero
   2. confirm hook bytes at target addresses
   3. confirm symbol address reads sane values in current process
2. If stale, reload scripts in controlled order or clear symbols.
3. Never run methods if freshness check fails.

### 14.2 Error: Partial cave edits left assembly invalid
What happened:
1. `tasks/TAS-caves.asm` had declared labels without definitions.
2. `TAS-ui.lua` install failed due AA error.
3. Subsequent attempts produced confusing behavior and crashes.

Prevention:
1. Before runtime load, validate cave script assembles cleanly.
2. Do not leave partially transitioned branches/labels in working tree.
3. Make cave edits in small, compiling commits.
4. Keep one known-good cave revision available for rollback.

### 14.3 Error: Version mismatch forced repeated uninstall/reinstall
What happened:
1. `TAS-ui.lua` and `TAS-caves.asm` version constants diverged.
2. UI reload forced cave uninstall/reinstall each time.
3. Increased crash probability and state churn.

Prevention:
1. Treat version constants as a lockstep contract.
2. Any cave version bump must update UI constant in same commit.
3. Add preflight warning if versions mismatch before install.

### 14.4 Error: Over-aggressive restart logic changes
What happened:
1. Restart logic was tightened to strict replay-frame conditions.
2. In valid states where replay pointer was transient/zero, restarts falsely failed.
3. This blocked recording (`recorded_count=0`) and produced misleading conclusions.

Prevention:
1. Do not harden restart gates mid-investigation without fallback path.
2. Keep robust fallback detection (frame reset, replay ptr change, player change).
3. Separate "restart reliability" changes from "input drift" changes.

### 14.5 Error: Reloading scripts while unstable without guardrails
What happened:
1. Repeated script loads were attempted during unstable states.
2. Some loads triggered crashes or hook churn.

Prevention:
1. Use strict load protocol:
   1. read-only checks
   2. load `TAS-ui.lua`
   3. verify hooks
   4. load `input-tester.lua`
   5. verify API
2. Stop at first abnormal signal; do not chain more writes/hooks.
3. Ask user before high-risk reload after recent crash.

### 14.6 Error: Running concurrent tests while runtime busy
What happened:
1. Parallel calls caused `already running` and mixed-state failures.
2. Diagnostics became unreliable.

Prevention:
1. Run one method at a time.
2. Always call runtime reset between runs.
3. Never parallelize CE method execution; parallelize only static file reads.

### 14.7 Error: Timeout misuse during long sweeps
What happened:
1. Large parameter sweeps exceeded tool timeout window.
2. Partial/aborted runs increased confusion and instability.

Prevention:
1. Use single-run probes only while unstable.
2. Batch sweeps only after stable single-run behavior is established.
3. Keep each call below known timeout envelope.

### 14.8 Error: Testing outside valid gameplay context
What happened:
1. `inputObj`/`replayCapture` were null in menu/pause/non-run states.
2. Tests failed with context errors that were not code defects.

Prevention:
1. Pre-run context gate must pass:
   1. `inputObj != 0`
   2. replay pointer valid
   3. frame counter advancing
2. If gate fails, stop and request user to enter active run before proceeding.

### 14.9 Error: Conflating harness faults with algorithmic drift
What happened:
1. Hook/install/restart failures were mixed with drift analysis.
2. This delayed the actual recorder/playback timing diagnosis.

Prevention:
1. Two-stage workflow:
   1. harness health green
   2. drift analysis
2. If harness not green, do not interpret drift metrics.

### 14.10 Error: Not preserving user trust after crash events
What happened:
1. After crash reports, too many risky operations were attempted quickly.
2. User confidence dropped.

Prevention:
1. Switch to "slow mode" immediately after any crash.
2. Announce each step before execution.
3. Perform one operation, then report, then request go/no-go.

## 15) Operational Runbook (Mandatory for Future Model)

### 15.1 Preflight checklist (must pass before test)
1. CE attached to correct process.
2. Module bases resolved.
3. Hook bytes/status known.
4. Gameplay context valid (`inputObj`, replay ptr, frame advancing).
5. No active method running.

### 15.1.1 Exact preflight gates (hard pass/fail)
Fail immediately if any condition fails:
1. `process_name == Supreme_v1.035.exe`
2. `Supreme_Game.dll`, `HMG_Kernel.dll`, `HMG_Cetsup_Win32.dll` base != 0
3. If expecting clean state (before UI load):
   1. `SG+9E8F0 == 0x81`
   2. `SG+13FE40 == 0x55`
   3. `Kernel+4EF4 == 0xE8`
   4. `Win32+1830 == 0x56`
4. If expecting hooked state (after UI load):
   1. all four bytes above are `0xE9`
   2. `tasCaveVersion == 0x26022327`
5. Gameplay context gate (before running 22/22P):
   1. `inputObj != 0`
   2. replay pointer != 0
   3. replay frame changes over 200 ms sample window
6. Runtime gate:
   1. `running == false`
   2. `forceResetRuntime()` returns/does not error

### 15.2 Safe load sequence
1. Load `tasks/TAS-ui.lua`.
2. Verify cave version and hook bytes.
3. Load `tasks/input-tester.lua`.
4. Verify `inputLabApi` + target function exists.
5. Run one diagnostic.

### 15.2.1 Exact safe sequence with stop points
1. Run read-only status check.
2. Load `tasks/TAS-ui.lua`.
3. Re-check 4 hook bytes + cave version.
4. Stop and ask user `stable?` before next step.
5. Load `tasks/input-tester.lua`.
6. Verify:
   1. `type(inputLabApi)=='table'`
   2. `type(inputLabApi.run22PRecordPlayMulti)=='function'`
7. Stop and ask user `stable?` before running any method.
8. Run one method only: `run22PRecordPlayMulti(400,500,0.0001,...)`.
9. Do not run sweeps in same session until single-run is stable.

### 15.3 Failure triage order
1. If crash: stop writes, relaunch, preflight only.
2. If `recorded_count=0`: verify replay hook and restart behavior first.
3. If `playMis=0` + drift: prioritize event-timing model fix.
4. If hook conflict: restore original bytes, clean symbols, reapply once.

### 15.3.1 Exact signatures and required action
1. Signature: `recorded_count=0`
   1. Check `SG+9E8F0` first byte.
   2. If not `0xE9`, replay hook is missing: reload UI path only.
   3. If `0xE9` but replay ptr is 0: gameplay context invalid, do not patch code.
2. Signature: `record restart failed` or `restart timeout`
   1. Do not change recorder logic first.
   2. Validate restart path with baseline method once.
   3. If baseline restart fails too, treat as harness issue.
3. Signature: `playMis=0` and nonzero drift
   1. Do not adjust mask shifts as primary fix.
   2. Move to event-recorder/event-playback plan.
4. Signature: load crashes after script update
   1. Assume cave/install hazard.
   2. Validate `TAS-caves.asm` compiles and versions match before rerun.

### 15.4 Commit discipline
1. One concern per commit.
2. Keep rollback points:
   1. harness-safe
   2. recorder-event
   3. playback-event
3. Never bundle speculative cave changes with unrelated Lua changes.

### 15.5 Explicit do-not-do list (crash prevention)
1. Do not run `TAS-ui.lua` and `input-tester.lua` loads back-to-back after a crash without an intermediate hook/version check.
2. Do not run parallel CE method calls (`run22`, `run22P`, sweeps) in one step.
3. Do not interpret drift metrics when replay pointer is null.
4. Do not leave partial cave edits (undefined labels / incomplete branches) and then load UI.
5. Do not bump cave version in one file only.
6. Do not "fix" drift by blind global shift tuning before validating event timing parity.
7. Do not proceed after first abnormal signal; stop, classify, and only then continue.

### 15.6 Exact minimal command flow for next model
1. Preflight read-only checks.
2. Load `tasks/TAS-ui.lua`.
3. Verify hooks/version.
4. Load `tasks/input-tester.lua`.
5. Verify API symbols.
6. Run exactly:
   1. `inputLabApi.forceResetRuntime()`
   2. `inputLabApi.run22PRecordPlayMulti(400,500,0.0001, noteFn)`
7. Capture:
   1. `summary`
   2. `firstDrift`, `maxDrift`
   3. `recMis`, `playMis`
   4. transitions
8. If `playMis=0` with drift, branch immediately to event-mode implementation tasks (Phase B onward).
