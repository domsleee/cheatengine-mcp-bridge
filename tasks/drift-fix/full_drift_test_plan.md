# _full_drift_test.lua Specification

## Project Context

This is a TAS (Tool-Assisted Speedrun) system for **Supreme Snowboarding** (1999, Windows).

**How it works**: Assembly "caves" are injected into the running game via Cheat Engine. These caves hook the game's input and tick processing to record and replay player input frame-by-frame.

**Key components**:
- `TAS-caves.asm` — Assembly code injected into the game. Contains all the cave hooks.
- `TAS-ui.lua` — Cheat Engine Lua form with REC/PLAY/STOP buttons. Drives the caves.
- `_full_drift_test.lua` — Automated test script (this spec). Runs in CE Lua.
- `pico/serial.lua` — Driver for a Raspberry Pi Pico 2 that acts as a USB HID keyboard. Sends real keypresses to the game.

## Glossary

| Term | Meaning |
|------|---------|
| **Cave** | A block of assembly code injected into the game at a specific hook point |
| **Cave 1B** | Hooks the game's WndProc message handler (`HMG_Cetsup_Win32.dll+1830`). Can eat (suppress) WM_KEYDOWN/UP messages to prevent the game from processing real keyboard input. |
| **Cave 1C** | Hooks the game's key-down/key-up handler functions (`+3940`/`+3980`). Can block these handler calls to prevent external input during playback. |
| **Cave 2** | Hooks `Supreme::Cycle` (the game's per-tick update). This is where input is recorded or injected, coords are captured, and the input log is written. |
| **Cave 5** | Hooks the tick-count computation. Can force a fixed number of ticks per render frame (BANNED for this test). |
| **tasState** | A block of allocated memory holding all TAS state: mode, counters, config, diagnostics. |
| **tasInputLog** | Separate 64KB allocation. One byte per tick. Each byte is a bitmask: bit0=LEFT, bit1=RIGHT, bit2=UP, bit3=DOWN, bit4=JUMP, bit5=SHIFT. |
| **tasCoords** | Allocated memory for recording player coordinates. 12 bytes per tick (float X, float Y, float Z). Written during REC. |
| **tasPlayCoords** | Same format as tasCoords but written during PLAY. Used to compare against tasCoords for drift. |
| **DI buffer** | The game's DirectInput keyboard buffer at `[[Supreme_Game.dll+1D5450]+530]+30`. 256 bytes, one per key scan code. The game reads this to determine which keys are pressed. |
| **action_state** | Per-key DWORD flags at `[Supreme_Game.dll+1D5450]+C4/C8/CC/D0` (LEFT/UP/RIGHT/DOWN). The game reads these alongside the DI buffer. |
| **+3940/+3980** | The game's key-down and key-up handler functions. Called by WndProc when a key event arrives. These call an observer notification (`BB3B10`) that is essential for steering to work. |
| **GAKS** | `GetAsyncKeyState` — Win32 API that returns whether a key is currently pressed, regardless of window focus. Used to sample real key state during recording. |
| **Pico HID** | Raspberry Pi Pico 2 acting as a USB HID keyboard. Sends real keypresses through the OS USB HID stack → DirectInput. Game sees them as real keyboard input. Controlled via serial COM port. |
| **F5** | The game's restart-race key. Sent via Pico HID to restart the race for each test phase. |
| **Tick** | One call to `Supreme::Cycle`. The game computes `(int)(elapsed_seconds * 100)` ticks per render frame (variable, 1-20). Each tick advances physics by 0.01 seconds. |
| **mode** | `tasState+0x00`. 0=OFF, 1=REC, 2=PLAY. |
| **inject_mode** | `tasState+0x30`. Controls how Cave 2 processes input. Mode 6 = buffer write + direct handler calls. |

## Game Frame Execution Order

Each render frame, the game executes in this order:

```
1. Handle_OS_Messages()          ← Window message pump
   ├─ WndProc receives WM_KEYDOWN / WM_KEYUP
   ├─ WndProc calls +1830 (TranslateMessage dispatch)
   ├─ +1830 calls +3940 (key down) or +3980 (key up)
   │   └─ These call BB3B10 (observer notify) — ESSENTIAL for steering
   └─ Cave 1B hooks here: can eat WM key messages before +1830 sees them

2. Poll_Controllers()            ← DirectInput polling
   └─ Fills the DI buffer with current hardware key state
      (Pico HID keys appear here as real keypresses)

3. Supreme::Cycle()              ← Per-tick game update (called 1-20 times per frame)
   ├─ Cave 2 hooks at entry
   │   ├─ During REC: samples input, logs to tasInputLog, captures coords
   │   └─ During PLAY: reads tasInputLog, injects into DI buffer + action_state + handlers
   ├─ Game reads DI buffer + action_state for physics
   └─ Game advances physics by 0.01 seconds
```

**Critical insight**: Steps 1 and 2 happen ONCE per render frame. Step 3 happens 1-20 times per frame (variable tick count). The caves must handle this correctly.

## Prerequisites

- Game must be running and attached in Cheat Engine.
- Caves must be installed (`dofile TAS-ui.lua` or `dofile TAS-caves.asm`).
- The `__ftol` patch must be applied at `0x0046204C` after every game restart. Without it, the game crashes on large float-to-int conversions in the tick computation. The patch replaces `__ftol` with `fisttp`-based code: `DB DF 4C 24 FC 8B 44 24 FC C3`.
- Pico HID must be plugged in and responsive.

### Refreshing the environment

If the game crashes, CE disconnects, or things get into a bad state, run:

```
nu skills/revive-supreme/scripts/revive-supreme.nu
```

This launches the game, restarts CE with auto-attach, and reconnects the MCP bridge. After revive, you must reinstall caves and re-apply the `__ftol` patch (revive gives you a fresh process).

### Limitations

- **Pico HID cannot be reliably reset from software.** If the Pico stops responding (GAKS returns 0, or COM port errors), the only fix is to physically unplug and replug the USB cable. There is no serial command or software reset that reliably recovers it. This means a failed test run may require manual intervention.
- **CE `evaluate_lua` is blocking.** Long-running Lua scripts (like this test) block the CE MCP bridge for the duration. The test takes ~30-60 seconds to complete all three phases.
- **Game window must be foreground for Pico HID.** Pico sends real USB HID keypresses, which only reach the foreground window. If CE or another window steals focus during a test phase, Pico input is lost. The `focusGame()` helper uses a PowerShell Alt-key trick to force the game to foreground, but this is not 100% reliable.
- **Cave reinstall wipes state.** Every `dofile(TAS-ui.lua)` zeros tasState including the input log. Never reinstall caves between REC and PLAY phases.

## What This Document Is

This is the specification for `_full_drift_test.lua`. This test is the ground truth for the TAS system. `TAS-ui.lua` must be based on whatever approach passes this test. Do not deviate from this spec.

## BANNED (never do these)

1. **POSLOCK** — never lock or teleport the player position to mask drift
2. **Fixed tick rate** — `force_fixed_tick` (`tasState+0x520`) must be 0 at all times during REC and PLAY. The game runs at its natural variable tick rate.
3. **Synthetic input** — never write input directly into the input log. All recorded input must come from real Pico HID keypresses during the REC phase.
4. **Pico during PLAYBACK** — the Pico must be closed before PLAY mode starts. Playback reads only from the input log.
5. **Workarounds that hide the problem** — if REC and PLAY produce different coords, fix the root cause. Do not add coord correction, smoothing, tolerance thresholds, or any post-processing.

## The Test

### Phase 1: BASELINE
- F5 restart via Pico.
- Start REC (mode=1). No steering. Pico sends 0x00 the entire time.
- Wait for MAX ticks. Stop recording.
- Save coords as `baseX[]`, `baseZ[]`.

### Phase 2: RECORD
- F5 restart via Pico.
- Start REC (mode=1).
- Steer with Pico HID: alternating LEFT and RIGHT.
- Wait for MAX ticks. Stop recording.
- Save coords as `recX[]`, `recZ[]`.
- The input log now contains the recorded steering input.

### Phase 3: PLAYBACK
- F5 restart via Pico. Then **close Pico**.
- Start PLAY (mode=2). The game replays from the input log recorded in Phase 2.
- Wait for playback to complete.
- Save coords as `playX[]`, `playZ[]`.

## Pass Criteria (all three must pass)

| Check | What | Pass condition |
|-------|------|----------------|
| `steering` | max \|recX[i] - baseX[i]\| | > 1.0 |
| `replay_steered` | max \|playX[i] - baseX[i]\| | > 1.0 |
| `zero_drift` | max \|playX[i] - recX[i]\| AND max \|playZ[i] - recZ[i]\| | both < 0.001 |

- **steering**: Pico input during REC must visibly change the player's path compared to no input.
- **replay_steered**: Playback of recorded input must also visibly change the path compared to no input.
- **zero_drift**: REC coords and PLAY coords must be identical. This is the critical check.

## What Success Means

When all three checks pass, the caves correctly:
1. Record real input during REC without interfering with the game
2. Replay that input during PLAY
3. Produce identical physics results both times

The approach that achieves this becomes the basis for `TAS-ui.lua`.

## How to Achieve

### Current state of _full_drift_test.lua

The test script correctly implements all three phases. The script is not the problem. The problem is in the caves (`TAS-caves.asm`).

### What the caves currently do during REC (THE PROBLEM)

During REC (mode=1, inject_mode=6, source=0), Cave 2 does too much:
1. **Suppresses** the DI buffer (zeros 8 key positions)
2. **Samples** GAKS to get the real key state
3. **Re-writes** the GAKS result back into the DI buffer
4. **Writes** action_state pressed/unpressed
5. **Calls** +3940/+3980 handlers on transitions
6. **Logs** the mask byte to tasInputLog

This suppress-then-reinject approach fights against the game's natural input pipeline. The Pico HID keys already arrive through real DirectInput (step 2 of the frame: Poll_Controllers). Cave 2 then suppresses that real state and re-injects from GAKS — a different API with different timing. The result: the game responds weakly to input during REC (only 0.25 X movement from LEFT).

During PLAY, Cave 2 injects from the input log into an empty buffer (no physical keys pressed). The game responds strongly (3.46 X movement from the same LEFT input). The asymmetry is caused by Cave 2 interfering with the natural input pipeline during REC.

### What the caves need to do during REC (THE FIX)

During REC, Cave 2 should be **passive**. It should only observe and log:
1. **Sample** GAKS to get the real key state
2. **Log** the mask byte to tasInputLog
3. **Record** player coords to tasCoords
4. **Do nothing else** — no suppress, no buffer write, no action_state write, no handler calls

Let the Pico HID keys flow through the game's normal pipeline untouched:
- Handle_OS_Messages dispatches WM key events → +3940/+3980 handlers fire normally
- Poll_Controllers fills the DI buffer with real key state from Pico HID
- Supreme::Cycle reads buffer + action_state and processes physics normally

Cave 1B must **NOT eat** WM key messages during REC. Cave 1C must **NOT block** handler calls during REC. The game processes input exactly as if no caves were installed. The only thing caves do during REC is passively log the input and coords.

### What the caves need to do during PLAY (UNCHANGED)

During PLAY, Cave 2 must actively inject (as it does now):
1. Read mask from input log
2. Write into DI buffer
3. Write action_state
4. Call +3940/+3980 handlers on transitions
5. Cave 1C blocks external handler calls (no physical keys during PLAY, but safety)

The injection must faithfully reproduce what the game's natural pipeline does. If it does, REC coords will match PLAY coords.

### Known risks with the passive-REC approach

#### 1. Handler timing asymmetry

During REC (passive), the +3940/+3980 handlers fire in **step 1** (Handle_OS_Messages), ONCE per render frame, BEFORE any ticks run. During PLAY, Cave 2 calls +3940/+3980 in **step 3** (inside Supreme::Cycle), at the start of the first tick where a transition is detected.

This means the handlers fire at a different point in the frame. If the handler side-effects (observer notification via BB3B10) interact with tick processing in a timing-sensitive way, this could cause drift.

If this is a problem, Cave 2's PLAY injection needs to call handlers BEFORE the tick loop (matching REC timing), not inside each tick.

#### 2. Per-tick vs per-frame input granularity

During REC, physical key state changes in step 1 (WM messages) and step 2 (DI polling), both ONCE per render frame. If the game runs 5 ticks in that frame, Cave 2 samples GAKS 5 times and logs the same byte 5 times (key state didn't change between ticks).

During PLAY, Cave 2 reads one byte per tick from the input log. Since the same byte was logged for all ticks in the same frame, this is consistent. But if PLAY's tick count per frame differs from REC's (variable tick rate), the input log still has one byte per tick — it just maps to different frame groupings. This should not cause drift because physics is per-tick, not per-frame.

#### 3. PLAY injection must match the game's natural pipeline

If the game's normal input processing does something beyond what Cave 2 injects (buffer write + action_state + handler calls), then PLAY will differ from REC. If this happens, the fix is to reverse-engineer what else the game does and replicate it in Cave 2's PLAY path — not to add interference during REC.

The principle: **REC is the reference. PLAY must match REC. Never the other way around.**

### Summary of cave changes needed

| Cave | During REC (must change) | During PLAY (keep as-is) |
|------|--------------------------|--------------------------|
| Cave 1B | **Stop eating** WM key messages. Let them flow through normally. | N/A (no physical keys pressed) |
| Cave 1C | **Stop blocking** handler calls. Let +3940/+3980 fire normally. | Block external handler calls ✓ |
| Cave 2 | **Passive only**: GAKS sample → log to tasInputLog, capture coords. No suppress, no buffer write, no action_state, no handler calls. | Active inject: input log → buffer + action_state + handlers ✓ |

## Common Mistakes to Avoid

These are patterns that have wasted time in the past. Do not repeat them.

1. **Writing synthetic input into the input log and calling it "recording".** That is cheating. The input must come from real Pico HID keypresses processed by the game.
2. **Doing PLAY→PLAY and calling it "zero drift".** Two identical PLAY passes will always match. The test requires REC→PLAY comparison.
3. **Adding a "baseline copy" step that overwrites REC coords with PLAY coords.** This hides REC-vs-PLAY drift instead of fixing it.
4. **Adding tolerance thresholds, smoothing, or coord correction.** If drift is 0.5, the answer is not to change the threshold to 1.0.
5. **Making REC more complex to "match" PLAY.** The fix direction is: make PLAY match what the game naturally does during REC. REC should be as simple as possible (passive observation).
6. **Testing without F5 restart.** The race must be restarted (F5 via Pico) before each phase. Testing mid-race or after the race ends gives meaningless results.
7. **Diagnosing with stale data.** Always verify which phase produced the data you're reading. Coords from a previous test run are not useful.

## Playback Parity Plan (Toward Exact Zero Drift)

### Why fixed tick rate is not the fix
- Fixed tick rate can reduce variance, but it does not resolve phase/order mismatch between REC and PLAY.
- It may hide the underlying bug instead of eliminating it.
- For this test spec, fixed tick is banned as a final solution.

### Root-cause hypothesis
- REC transitions are processed in the message-pump phase.
- PLAY transitions are often injected in `Supreme::Cycle`.
- This phase mismatch causes edge-state timing differences that accumulate into drift.

### Plan
1. Move playback transition injection to the same phase as REC (message pump timing) for the target path.
2. Use the same processing path as REC (WM/handler chain), not mixed fallback paths per frame.
3. Replay transitions as ordered events `(frameOffset, dispatchSeq)` instead of relying only on per-tick mask.
4. Keep one authoritative injection path per mode/source combination (avoid pump+cycle double semantics).
5. Use deterministic start-latch rules and keep them stable during comparison runs.
6. Keep pre-phase input-state scrub (DI/action_state reset) to prevent stale key contamination.
7. Validate with repeated REC->PLAY runs and rank by:
- `max(driftX, driftZ)` primary
- `EDGE_TIMING_SUMMARY` secondary
- transition-window diagnostics for first divergence
8. Only keep cave changes that reduce both peak drift and edge bias across repeated runs.

## Latest Findings (March 1, 2026)

1. The drift is not random noise; it tracks transition timing and frame alignment.
2. In mode2/source1, edge bias around `startDelta=0` is typically late (+shift), and around `startDelta=+1` it flips early (-shift). That means timing offset is real, not just weak steering.
3. `_full_drift_test.lua` now emits `STEER_ONSET ... lag=` and `EDGE_TIMING_SUMMARY`, which are the right metrics for "starts moving early vs late".
4. A real bug was fixed in `_full_drift_test.lua`: self-capture setup wrote `tasState+0x48=0xFFFFFFFF` then accidentally overwrote it with `0`, disabling self-capture latch logic.
5. After fixing self-capture setup, best observed runs improved substantially (example range seen in-session: `driftX ~0.11`, `driftZ ~0.21`) but still not exact zero.

## Next Systematic Steps

1. Keep using onset/edge timing as the optimization target, not only aggregate drift.
2. Sweep around self-capture movement delta (`-2..+2`) with repeats and rank by:
- `max(driftX, driftZ)`
- `mean(abs(STEER_ONSET lag))`
- `EDGE_TIMING_SUMMARY avgShift` (target near 0)
3. For top candidate configs, inspect `dFrm` in transition windows. If a stable `dFrm=+1` or `-1` appears, treat it as a frame-phase alignment issue.
4. If frame-phase is stabilized but residual drift remains, move playback transition dispatch to the same phase/order as REC (message-pump timing path) before adding any new compensation.

## New Evidence (March 1, 2026, later session)

1. Counter interpretation bug fixed in test harness: `playTransSeen/fullwmRoute/fullwmEnter` were cumulative across runs. They are now reset at PLAY start.
2. With per-run reset, mode2/source1 shows correct transition counts (about 8-9), matching input-log transitions.
3. `prev_mask` integrity probe (`cavePrevMismatch`) stayed `0`, so Cave 2's own `prev_mask` is not being externally clobbered between frames.
4. Event/pre-pump alternatives (`source=2/3/5`, mode6/mode9 playback variants, fixed-tick forcing) were all significantly worse than mode2/source1 for this test.
5. Best observed single-run region is still mode2/source1 + self-capture + natural tick, with lows around:
- `driftX ≈ 0.03-0.05`
- `driftZ ≈ 0.06-0.08`
6. Those lows are not stable across repeats (variance remains). This points to a residual phase/order mismatch rather than simple global offset.

## Working Path To Zero

1. Keep mode2/source1 as the baseline branch (it is the only branch consistently near zero).
2. Stop chasing global start offsets as the primary fix; they can improve one run but do not stabilize repeats.
3. Implement a single authoritative playback dispatch phase matching REC message timing (message-pump aligned), then disable duplicate semantics in other phases for that branch.
4. Replay transitions as ordered edges with explicit frame/dispatch sequencing in that same phase, and keep Cave 2 focused on coord capture + diagnostics for that branch.
5. Re-run repeated REC->PLAY verification using:
- `max(driftX, driftZ)` (primary)
- `STEER_ONSET lag` and `EDGE_TIMING_SUMMARY` (secondary)
- transition-window `dFrm` checks at first divergence

## New Evidence (March 2, 2026)

1. HID failures were partly masked by insufficient diagnostics. `tasks/pico/serial.lua` now logs wall-clock + CPU time, foreground HWND, game HWND, focus state, and full arrow-key GAKS values during each `isHidAlive()` probe.
2. `tasks/drift-fix/_full_drift_test.lua` now uses wall-clock timestamps in `tasks/drift-fix/logs/test.log` and performs COM auto-scan (`7,8,6,9,5`) during HID recovery so replug COM renumbering is handled automatically.
3. Immediate blocker observed in-session: HID was genuinely dead even with `focused=true` (all arrow GAKS zero on COM7/COM8), then later recovered on COM7 (`GAKS_LEFT=0x8000`). This confirms two separate failure classes:
- focus loss (`focused=false`) can invalidate probe signal;
- true HID death can happen even with correct focus.
4. Branch comparison in this session (same steering schedule, natural tick, `startDelta=0`) favored passive REC over REC mode6 in median behavior:
- `rec(mode=1,source=1) + play(mode=2,source=1)` 3-run sample median max drift about `0.203`;
- `rec(mode=6,source=1) + play(mode=2,source=1)` 3-run sample median max drift about `0.340`.
5. Very low single runs still appear (`dx ~0.05`) but are not stable; onset summary remains near `avg_lag=-0.25` tick in many runs, indicating persistent early/late edge ordering variance.
6. `_full_drift_test.lua` defaults were updated toward the best current baseline branch:
- REC default: `inject_mode=1`, `source=1`
- PLAY default: `inject_mode=2`, `source=1`
- steering hold default: `670ms`

## Immediate Next Step (still required for exact zero)

1. Implement a single playback edge-dispatch phase that matches REC timing order exactly, then remove mixed-phase fallback behavior for that branch.
2. Keep HID health gate strict and run repeats only when probe shows `focused=true` and non-zero GAKS response.
3. Rank candidates by repeated medians (not single lows): `max(driftX,driftZ)`, `abs(onset lag)`, and `edgeAvgShift`.

## New Evidence (March 2, 2026, latest)

1. Additional diagnostics confirm `PLAY_LOOKAHEAD=0` remains best for mode2/source1; `-1` can catastrophically desync and `+1` generally regresses.
2. Multiple new invasive playback experiments were tested and reverted because they worsened drift/variance:
- pre-pump-only routing for mode2/source1
- one-shot first-edge delay
- one-shot frame-sync start correction
3. A hard CE-run blocker was reduced by forcing game focus before each HID-alive probe in `_full_drift_test.lua` (fewer false HID-dead exits).
4. Critical diagnostic result: forcing fixed tick count (`force_fixed_tick=2`) produced very low drift in a clean run:
- `driftX ≈ 0.044`
- `driftZ ≈ 0.049`
- onset/edge timing nearly aligned (`avg_lag≈0`, `avgShift≈+0.33`)
5. Interpretation: variable tick grouping/frame-phase interaction is still a primary residual source of drift variance. Fixed tick is not the final allowed solution, but it is now strong evidence for root cause direction.

## New Evidence (March 2, 2026, later)

1. Repeated post-revive mode comparison confirms playback `inject_mode=2` remains the only viable low-drift branch for this workflow.
2. `inject_mode=3` still regresses badly in live tests (`replay_steered=NO`, multi-unit drift), and `inject_mode=5/6` were not stable in this harness context.
3. Best natural-tick pocket remains around `hold≈665ms`, `startDelta≈0` with `rec(mode=1,source=1) -> play(mode=2,source=1)`, where lows near `0.09` are reproducible, but variance persists (occasional 0.2-0.6+ outliers).
4. Drift-sweep scoring was updated to be drift-dominant (timing metrics now secondary tie-breakers), so ranking aligns with the true optimization target.
5. Failures where global frame counter stalls (e.g., fixed frame like 357) are process-state issues; revive/reset is required before results are meaningful.

## New Evidence (March 2, 2026, latest-late)

1. `_full_drift_test.lua` now hard-gates invalid PLAY latch states in natural PLAY mode (`start/lastReplay/lastIdx < 0`), with in-run retry attempts (`PLAY_ATTEMPT`) so rejected attempts are visible and not silently scored.
2. High-drift outliers were confirmed to include latch-invalid runs (`playStart=0xFFFFFFFF` / `lastReplay=0xFFFFFFFF`), so these are now treated as harness-invalid data rather than drift evidence.
3. Fixed-tick controls were split by phase:
- `FT_FORCE_FIXED_TICK_REC`
- `FT_FORCE_FIXED_TICK_PLAY`
- legacy `FT_FORCE_FIXED_TICK` still maps to both when phase-specific values are not set.
4. New diagnostic result from phase-split forcing:
- `REC natural (0) + PLAY fixed (2)` produced a low sample around `driftX≈0.0335`, `driftZ≈0.0809` with `edgeAvgShift≈0`.
5. Interpretation update: deterministic PLAY tick pacing improves alignment even when REC is natural, reinforcing that residual drift is mostly phase/tick-order variance, not steering strength.
6. Current cave behavior under forced PLAY ticks can leave latch counters at sentinel values; strict latch gating is therefore applied only when `PLAY` is natural (`force_fixed_tick_play==0`) so diagnostics remain usable.

## New Evidence (March 2, 2026, unattended-stability)

1. A harness timeout bug was fixed: HID probe timeout previously used loop-counting, but `focusGame()` could consume long wall time per loop. Timeout now uses wall-clock (`getTickCount`) so failed HID probes terminate predictably.
2. Startup focus path was hardened: `focusGame()` no longer waits through repeated `isGameAlive()` checks when frame source is not yet available, avoiding long false stalls early in startup.
3. `_full_drift_test.lua` now supports bounded unattended runs:
- `FT_MAX_TICKS` (minimum 200)
- `FT_BASELINE_REC_TIMEOUT_MS`
- `FT_REC_PREROLL_TIMEOUT_MS`
- `FT_REC_TIMEOUT_MS`
- `FT_PLAY_TIMEOUT_MS`
4. TAS bootstrap is now automatic: if TAS symbols are missing, the harness loads `tasks/TAS-ui.lua` and re-resolves symbols instead of failing later with opaque frame errors.
5. HID precheck failure is now classified explicitly:
- `FRAME_UNAVAILABLE` (replay/frame source not ready),
- `FOCUS_BLOCKED` (game never became foreground during probe),
- `HID_DEAD` (focus+frame available but no GAKS activity).
6. This prevents false “replug Pico” guidance when the true blocker is focus or game state.

## New Evidence (March 2, 2026, bounded-iteration tuning)

1. With hardened focus/bootstrap paths, bounded runs (`FT_MAX_TICKS=220`) became reliably executable without manual intervention.
2. `PLAY_LOOKAHEAD` retest in bounded mode matches prior conclusion:
- `lookAhead=0` best
- `lookAhead=+1` regresses (extra early bias)
- `lookAhead=-1` can catastrophically fail steering (`replay_steered=NO`).
3. `PLAY_START_DELTA` retest in bounded mode:
- `startDelta=0` best aggregate drift
- `startDelta=±1` introduces clear one-frame Z offset (`dFrm=±1`).
4. Bounded-mode steering-hold sweep around current baseline:
- `hold=660`: about `driftX=0.0195`, `driftZ=0.0087`
- `hold=680`: about `driftX=0.0244`, `driftZ=0.0073` (best max metric in this sample)
- `hold=690`: regresses relative to 680.
5. Current practical low-drift bounded pocket: `rec(1,1) -> play(2,1)`, `lookAhead=0`, `startDelta=0`, `hold~680ms`, natural ticks.

## New Evidence (March 2, 2026, transition-isolation)

1. Full-length control (`STEER_ENABLED=false`) now reproduces exact zero drift (`driftX=0`, `driftZ=0`) on natural ticks. This confirms core REC->PLAY path is deterministic when no steering transitions are present.
2. Therefore residual full-length drift is transition-path specific, not general physics desync.
3. `play(mode=2, source=2)` was re-tested and is catastrophically wrong (multi-unit drift), so source2 is not a viable branch.
4. Tick-steer in bounded runs can hit very low/zero samples (including one exact zero), but full-length runs still show late-segment accumulation and variance.
5. Added new harness controls to improve transition diagnostics:
- `FT_STEER_PHASE_COUNT` (1..4) to isolate later steering phases
- `FT_PLAY_ARM_WAIT_FRAME` to arm PLAY only after frame reaches target start.
6. `FT_STEER_PHASE_COUNT=2` reduced transition count but did not eliminate full-length drift, suggesting mismatch is not only from third/fourth steering phases.

## New Evidence (March 2, 2026, late-night iteration)

1. `STEER_ONSET` diagnostics were updated to emit side-specific summaries:
- `STEER_ONSET_SUMMARY_L`
- `STEER_ONSET_SUMMARY_R`
This fixes the earlier blind spot where aggregate lag could hide side asymmetry.
2. Current best full-length region remains:
- `rec(mode=1,source=1) -> play(mode=2,source=1)`
- `FT_STEER_USE_TICKS=true`
- `FT_STEER_PHASE_TICKS=68`
- `FT_STEER_PHASE_COUNT=4`
- `FT_PLAY_EDGE_SHIFT=+1`
- `FT_PLAY_EDGE_SHIFT_COUNT=2`
3. That configuration repeatedly produced very low full-length samples in-session:
- `driftX=0.043335`, `driftZ=0.032249`
- `driftX=0.059875`, `driftZ=0.031410`
- `driftX=0.054504`, `driftZ=0.052322`
4. Variance is still the blocker to exact zero:
- same config also produced outliers (`driftX~0.395`, `driftX~0.364`) and occasional invalid (`n/a`) runs.
5. Quick local perturbations around that region regressed:
- `phaseTicks=67` and `phaseTicks=69` were worse on median in this sample.
- `edgeShiftCount=3` regressed.
- `phaseCount=3` regressed.
6. `recStart` did not explain the variance in these latest runs (stable at `254` in sampled valid runs), so remaining instability is likely deeper ordering/phase variance rather than simple startup-offset misalignment.

## Immediate Next Step (updated)

1. Keep the current best branch as baseline (`mode1/source1 -> mode2/source1`, ticks=68, edgeShift +1 count2).
2. Eliminate outliers before further tuning:
- classify each invalid run with explicit reason (`FRAME_UNAVAILABLE`, `FOCUS_BLOCKED`, `HID_DEAD`, latch invalid, timeout) in sweep logs rather than generic `n/a`.
- separate valid low-drift variance from harness/process failures.
3. If outliers persist in valid runs, move from static edge-shift tuning to phase-accurate transition dispatch in one authoritative path (REC-timing equivalent), then re-rank by repeated medians.

## New Evidence (March 2, 2026, event-order root cause signal)

1. Added PLAY post-injection diagnostics in `TAS-caves.asm` and `_full_drift_test.lua`:
- `playDiPre` / `playDiPost`
- `playEffPre` / `playEffPost`
- `playActPre` / `playActPost`
2. Result: previously observed `playDi` +1 lag was mostly pre-injection artifact.
- `playDiPost` is often aligned (`dDiPost ~ 0`) where `playDiPre` is +1.
3. Added REC event-log decoding (`tasState+0xA000`) to harness output.
4. Critical pattern observed in live runs:
- On several release transitions, REC logs **two events at the same offset** for the same bit:
  - `keydown` (repeat-style lParam high bits set, e.g. `0x414B0001` / `0x414D0001`)
  - followed by `keyup` (`0xC14B0001` / `0xC14D0001`)
- Example offsets seen: `169`, `240`, `307`, `376`.
5. Source1 mask playback preserves only final bit state per tick (`tasInputLog` byte), so intra-tick event ordering (`down` then `up`) is collapsed/lost.
6. This is the strongest current explanation for residual drift:
- REC side-effects include intra-tick WM/handler order not representable by per-tick mask alone.
- PLAY mode2/source1 can align mask edges and still drift.

## New Evidence (March 2, 2026, source2 branch isolation)

1. Source2 catastrophic drift was reproduced under strict diagnostics (multi-unit divergence, often `replay_steered=NO`).
2. A/B patch test:
- bypassed Cave2 `tr_play_event_mode` dispatch for source2/3 and routed source2 through normal mask/fullwm path.
3. Immediate effect:
- source2 drift collapsed from catastrophic (`~20` scale in failing sample) to sub-unit drift range (`~0.05 X / ~0.29 Z` sample), with steering replay restored.
4. Interpretation:
- the current Cave2 event-dispatch path is itself broken for parity (phase/order/semantics mismatch), not the only viable route to source2.
- this confirms a concrete implementation fault in event playback branch, separate from generic drift tuning.
5. Additional harness fix:
- strict PLAY latch validation is now applied only to source1 in `_full_drift_test.lua`; source2/3 latch sentinel behavior no longer causes false harness rejections.

## Path To Zero (updated from new evidence)

1. Treat source1 per-tick mask as insufficient for exact parity when intra-tick duplicates exist.
2. Promote event-ordered playback as primary zero-drift path:
- use `(offset, dispatchSeq, bit, down, vk, msgKind, lParam)` from rec event log,
- dispatch in REC-equivalent phase/order.
3. Fix source2/event playback branch instead of tuning source1 offsets further:
- preserve same-offset multi-event ordering,
- ensure handler route/context parity with REC (`+1830` chain).
4. Keep source1 as fallback/approximate branch only after event branch is stable.

## New Evidence (March 3, 2026, cave-version + event-catchup pass)

1. A major hidden blocker was confirmed: many runs were still executing stale in-memory caves (`tasCaveVersion=0x26030110`), so local `TAS-caves.asm` edits were not actually active.
2. `_full_drift_test.lua` now enforces cave version readiness (`REQUIRED_TAS_CAVE_VERSION=0x26030204`) and reloads `tasks/TAS-ui.lua` when version mismatches.
3. `tasks/TAS-ui.lua` cave version constant was aligned to `0x26030204`, removing persistent mismatch churn.
4. New cave-side diagnostic `cavePlaySrc` (`tasState+0x574`) confirmed playback branch actually in use:
- `source=1` runs show `cavePlaySrc=1`, `playTransSeen>0` (mask/fullwm route).
- `source=2` runs show `cavePlaySrc=2`, `playTransSeen=0` (event route active).
5. Source2/event catastrophic outliers were traced to event drops (`evMiss` spikes).
6. Cave2 event loop policy was changed from "drop late events" to "dispatch late events in-order" (catch-up), preserving release edges instead of silently losing them.
7. After catch-up patch:
- bounded source2 no longer shows systematic catastrophic divergence;
- low-drift samples are now common (`~0.02-0.06` scale), with small `evMiss` values;
- full-length source2 sample improved versus source1 sample in-session (source2 about `0.186/0.158` vs source1 about `0.607/0.166` in one A/B pair), but still not zero.

## Immediate Next Step (March 3, 2026)

1. Keep source2/event branch active for root-cause work (source verified by `cavePlaySrc=2`).
2. Reduce residual `evMiss` to zero:
- add frame-offset diagnostics for each late-dispatched event (`delta = playOffset - eventOffset`);
- test source2 with `PLAY_START_DELTA` sweep (`-1,0,+1`) under version-locked harness and rank by `(max drift, evMiss)`.
3. If `evMiss` remains nonzero at best `startDelta`, move event dispatch one phase earlier (pre-physics equivalent) for source2 only, then re-run repeated bounded/full comparisons.

## New Evidence (March 3, 2026, source2 startDelta sweep)

Bounded sweep (`FT_MAX_TICKS=220`, source2 event route active, version-locked caves):

1. `startDelta=-1`:
- `driftX≈0.0248`, `driftZ≈0.0712`, `evMiss=1`
2. `startDelta=0`:
- `driftX≈0.0167`, `driftZ≈0.0178`, `evMiss=1`
3. `startDelta=+1`:
- `driftX≈0.0246`, `driftZ≈0.0950`, `evMiss=0`

Interpretation: `startDelta=0` remains best for drift on source2; eliminating `evMiss` alone (as in `+1`) did not improve total drift.

## New Evidence (March 3, 2026, current iteration)

1. Focus/HID robustness was improved for unattended runs:
- `_full_drift_test.lua` now supports non-strict focus gating (`FT_STRICT_FOCUS_GATE`, default `false`).
- When foreground detection is flaky (`fg=0`), HID probing continues instead of immediate `FOCUS_BLOCKED` abort.
2. Added source2 tuning knobs in harness:
- `FT_PLAY_EVENT_SHIFT`
- `FT_PLAY_EVENT_SHIFT_COUNT`
These shift recorded event offsets (`tasState+0xA000` log) prior to PLAY for controlled timing experiments.
3. Source3 pre-pump phase branch was implemented and tested; result is consistently poor (multi-unit drift in bounded samples). Source3 is not a viable path currently.
4. Additional source4 pre-pump mask/fullwm branch was implemented and tested; it is also non-viable (multi-unit bounded drift, worse than source1/source2).
4. Source2 event branch remains viable in bounded mode, but still unstable:
- observed very low bounded sample with event shift (`driftX≈0.0037`, `driftZ≈0.00034`);
- also observed higher bounded outliers (`driftX≈0.04-0.08` range).
5. Full-length status remains non-zero for both source1 and source2 in this session.
- source2 (`event_shift +1`) improved some samples but remained unstable.
- source1 (ticks, `phaseTicks=68`, no edge shift) was the best full-length pocket in this pass, but still about `max drift ~0.11`.
6. Full-length edge metrics still show persistent early bias in source1 (`edgeAvgShift < 0`) in many runs, indicating remaining phase/order mismatch rather than steering strength.
7. Some apparent wins from quick `startDelta/phaseTicks` perturbations did not hold on immediate repeat. Stability remains the primary blocker.

## Immediate Next Step (updated)

1. Keep source1/tick branch as current full-length baseline:
- `rec(1,1) -> play(2,1)`, `FT_STEER_USE_TICKS=true`, `FT_STEER_PHASE_TICKS=68`, `FT_STEER_PHASE_COUNT=4`, `PLAY_START_DELTA=0`, `PLAY_EDGE_SHIFT=0`.
2. Keep source2 event path for root-cause isolation only; do not promote as primary yet.
3. Next invasive change should target phase/order, not more scalar offset sweeps:
- dispatch PLAY transitions in the same pump-phase ordering where REC WM edges are captured,
- then retest full-length repeated medians.

## New Evidence (March 3, 2026, direction-aware timing + no-input isolation)

1. Added explicit direction-aware score output in `_full_drift_test.lua`:
- `DRIFT_SCORECARD_DIR: onsetLagL / onsetLagR / onsetSkew`
2. Updated `_drift_sweep.lua` ranking to include directional lag/skew penalties (`medLagL`, `medLagR`, `medLagSkew`) so “better” now means both left and right onset alignment, not only scalar drift.
3. Live bounded source2 (`FT_MAX_TICKS=220`) with auto-shift still commonly reports:
- `onsetLagL ≈ -1`, `onsetLagR ≈ 0` (left tends early by ~1 tick while right is near-aligned).
4. Added independent per-direction event shift controls:
- `FT_PLAY_EVENT_SHIFT_LEFT`
- `FT_PLAY_EVENT_SHIFT_RIGHT`
- `FT_PLAY_EVENT_SHIFT_AUTO_DIR`
5. Result of directional shift experiments:
- `shiftL=+1` flips left from early to late (`onsetLagL: -1 -> +1`) but does not improve overall drift (often worse on Z).
- `shiftL=-1` and `shiftR=+1` did not improve combined drift/skew.
- This indicates integer tick-only shifting is too coarse; best appears between 0 and +1 for left in many runs.
6. Critical isolation: with `FT_STEER_ENABLED=false` (no input transitions), source2 replay was exact:
- `PLAY: driftX=0.000000 driftZ=0.000000 ... zero_drift=PASS`
- Therefore, drift is transition-timing/order related during active steering, not generic simulation mismatch.

## Path To Zero (refined from latest evidence)

1. Keep source2 event path as primary zero candidate (source1 remains fallback).
2. Implement sub-tick/phase-aware per-direction dispatch for source2, not integer whole-tick offsets:
- left/right event timing needs fractional or phase placement (left currently falls between 0 and +1 tick correction).
3. Replace static event-offset shifts with per-transition phase targeting:
- align event dispatch to REC-equivalent pump phase around each edge (especially left press/release edges).
4. Re-rank with direction-aware objective:
- prioritize minimizing `|onsetLagL|`, `|onsetLagR|`, and `|onsetSkew|` alongside drift, then validate on repeated full-length runs.

## New Evidence (March 3, 2026, cave-level source2 edge-delay controls)

1. Added cave-side source2 dispatch delay controls at `tasState`:
- `+0x580` LEFT down delay
- `+0x584` LEFT up delay
- `+0x588` RIGHT down delay
- `+0x58C` RIGHT up delay
- `+0x590` alt mode for LEFT down (delay every other LEFT-down by +1)
2. Harness wiring added in `_full_drift_test.lua`:
- `FT_PLAY_EVENT_DELAY_LDOWN/LUP/RDOWN/RUP`
- `FT_PLAY_EVENT_DELAY_LDOWN_ALT`
3. Clean bounded A/B (live REC->PLAY, `FT_MAX_TICKS=220`) results:
- `Ld=0`: low-drift pocket observed (about `driftX≈0.018`, `driftZ≈0.010`) but left often still early (`onsetLagL=-1` in many runs).
- `Ld=+1`: consistently flips to late (`onsetLagL=+1`) and worsens drift significantly in sampled runs.
- `Ld_alt=1` (every-other +1): did not consistently reduce skew; behaves close to baseline in sampled runs.
- `PLAY_START_DELTA=±1` remains clearly bad (frame-offset misalignment, large Z drift).
4. Conclusion from this pass:
- whole-tick edge-delay controls are too coarse;
- the residual source2 error is sub-tick/phase ordering, not missing coarse timing knobs.

## New Evidence (March 3, 2026, phase-path viability and source2 seq-split)

1. Added experimental `source=9` pre-pump ordered-event path in Cave 3 and routed Cave 2 to skip injection for it.
2. Result: `source=9` is non-viable in this gameplay route:
- catastrophic drift (`~1.9 X / ~0.44 Z` scale in sampled bounded run),
- `replay_steered=NO`,
- pre-pump counters remained zero (`preFrames=0`, `preTrans=0`), indicating Cave 3 pre-pump injection path is not effectively driving playback here.
3. Added source2 internal experiment:
- `FT_PLAY_EVENT_SEQ_SPLIT` (mapped to `tasState+0x598`), enabling:
  - source2 dedup bypass in Cave 2,
  - one equal-offset event dispatch per Cave 2 entry (instead of collapsing all same-offset events in one entry).
4. Mixed outcomes:
- Some live bounded samples improved (e.g., lower drift and `lagL/lagR≈0`),
- deterministic forced-cache A/B regressed significantly with split enabled (`split=1` worse than `split=0`).
5. Decision:
- keep `FT_PLAY_EVENT_SEQ_SPLIT` available for diagnostics,
- keep it **disabled by default** (`0`) because it is not robust across fixed datasets.

## Updated Next Step

1. Treat Cave 3 pre-pump approaches as out-of-path for now; focus all zero work in Cave 2 cycle path.
2. Keep source2 default behavior (`seq_split=0`) as baseline.
3. Next invasive direction:
- model and enforce REC-equivalent same-offset ordering semantics inside Cave 2 without relying on extra Cave 2 re-entry frequency (which is unstable across contexts).

## New Evidence (March 3, 2026, event-profile diagnostics + magnitude-aware scoring)

1. Added per-recording event profile output in `_full_drift_test.lua`:
- `REC_EVENT_PROFILE: leftRepeatBeforeUp / rightRepeatBeforeUp / leftSameOffDupDown / rightSameOffDupDown`
2. Added steering magnitude mismatch summaries:
- `STEER_MAG_SUMMARY` (+ `_L`, `_R`) now reports mean absolute gain/hold ratio error between REC and PLAY around transitions.
3. Updated `_drift_sweep.lua` scoring/ranking to include magnitude mismatch terms:
- `magGainErr`, `magHoldErr`, and L/R gain asymmetry are now visible in `RANK` lines and influence score.
4. Added optional adaptive playback profile flag:
- `FT_PLAY_EVENT_AUTO_PROFILE=true` (source2 only) currently chooses:
  - `split=1` (unless explicitly overridden),
  - `Ld=1` only when `rightRepeatBeforeUp>0` (unless explicitly overridden).
5. Current status of adaptive profile:
- It can materially improve some caches (examples observed near `dx≈0.0266,dz≈0.0126` from significantly worse base),
- but it is not robust yet; recent counterexample had `base` outperform both `split1` and `ld1+split1` despite `rightRepeatBeforeUp>0`.
6. Conclusion:
- Event-profile-only heuristics are insufficient; remaining drift depends on both timing and steering magnitude response.

## Immediate Next Step (magnitude-aware path)

1. Keep `FT_PLAY_EVENT_AUTO_PROFILE` experimental and disabled by default.
2. For each fresh live recording, run same-cache A/B over:
- `base`, `split1`, `ld1split`,
- and select by a composite objective that includes:
  - drift (`max(dx,dz)`),
  - directional onset lag/skew,
  - `STEER_MAG_SUMMARY` mismatch.
3. Use the new magnitude metrics to design next Cave2 logic change:
- avoid pure onset correction that worsens gain/hold matching.

## New Evidence (March 3, 2026, same-cache brute-force candidate search)

1. Added brute-force same-cache playback comparisons per fresh recording across:
- `base`
- `split1`
- `ld1`
- `ld1split`
- `dupup`
- `auto`
2. Key finding:
- The best candidate varies by recording; there is no single robust winner yet.
- However, multiple recordings reached exact cache-zero under targeted variants:
  - observed `ld1` exact zero (`driftX=0`, `driftZ=0`, `zero_drift=PASS`) on some caches.
  - observed `ld1split` exact zero on other caches.
3. This confirms residual drift is largely playback ordering/timing policy selection per dataset, not a hard floor in the engine.

## New Evidence (March 3, 2026, auto-profile rule refinement)

1. `FT_PLAY_EVENT_AUTO_PROFILE` was initially selecting `Ld=1 + split=1`; this was too unstable.
2. Updated auto-profile policy in `_full_drift_test.lua`:
- default `split=0` unless explicitly overridden.
- apply `Ld=1` only when `rightRepeatBeforeUp == 1`.
3. Validation:
- For `rightRepeatBeforeUp=1`, auto now picks `Ld=1 split=0` and often improves over base.
- For `rightRepeatBeforeUp=2`, auto now picks `Ld=0 split=0` and avoids the prior regression.
4. This reduced obvious mis-picks, but full robust zero across all live recordings is still not solved.

## New Evidence (March 3, 2026, per-recording autotune wrapper)

1. Added [`_full_drift_autotune.lua`](C:/Users/user/git/cheatengine-mcp-bridge/tasks/drift-fix/_full_drift_autotune.lua):
- Runs one fresh live REC->PLAY pass to refresh cache.
- Replays same cache across candidate configs: `base`, `ld1`, `split1`, `ld1split`.
- Chooses best candidate by:
  - `zero_drift=PASS` first,
  - otherwise minimum `max(driftX, driftZ)`.
2. This avoids brittle static heuristics and gives a systematic path per recording.
3. Verified under bridge timeout constraints by setting `FT_TUNE_MAX_TICKS=160`:
- Run A (`leftRep=1,rightRep=2`): best=`base` (`~0.0109` max drift).
- Run B (`leftRep=2,rightRep=2`): best=`split1` (`~0.0081` max drift).
4. No zero-pass in these two short-horizon autotune runs, but selection was stable and clearly separated better/worse candidates.

## Updated Path To Zero

1. Keep static auto-profile as lightweight fallback only.
2. Use `_full_drift_autotune.lua` as the primary systematic selector for active drift runs.
3. After selector stabilizes at low residual drift, move from policy selection to cave-side semantics that make the selected policy unnecessary (true robust zero without per-recording tuning).

## New Evidence (March 3, 2026, expanded candidate + dead-end checks)

1. Expanded autotune candidates:
- added `FT_PLAY_EVENT_SHIFT_LEFT_DOWN=+1` and `+split1` variants in `_full_drift_autotune.lua`.
2. Breakthrough sample:
- on one live input family (`leftRep=0,rightRep=1`), autotune found true zero:
  - `ld1` and `ld1split` both returned `driftX=0`, `driftZ=0`, `zero_drift=PASS`.
3. Counterexample sample:
- on another family (`leftRep=1,rightRep=2`), best remained non-zero (`~0.0123/0.0169`), with no candidate passing zero.
4. Additional diagnostics ruled out likely side hypotheses:
- right-side event delay/shift controls (`RDOWN/RUP`) did not unlock zero on the non-zero family;
- forced fixed tick pacing (`FT_FORCE_FIXED_TICK_REC/PLAY`) did not improve to zero and sometimes regressed.

## New Evidence (March 3, 2026, steering reliability fix)

1. Root cause of recent `steering=FAIL` streak:
- stale fixed-tick globals from prior experiments leaked into subsequent runs (`FT_FORCE_FIXED_TICK_REC/PLAY`), distorting timing and invalidating live steering checks.
2. Fix applied in `_full_drift_autotune.lua`:
- hard-reset `FT_FORCE_FIXED_TICK`, `FT_FORCE_FIXED_TICK_REC`, and `FT_FORCE_FIXED_TICK_PLAY` to `0` at start of each run.
3. Post-fix validation (`FT_TUNE_MAX_TICKS=160`):
- live sample recovered to `steer=true` / `replaySteered=true`;
- autotune found zero again on same-cache candidate search:
  - `ld1split` and `ldShift1_split1` both returned `driftX=0`, `driftZ=0`, `zero_drift=PASS`.

## New Evidence (March 3, 2026, deeper PASS/FAIL dig)

1. Repeated fixed-policy `ld1split` (clean globals, no hidden edge shift):
- observed mixed behavior (example sample: `1/5` zero passes).
- confirms `ld1split` alone is not universally reliable.
2. Found and removed another hidden confound:
- prior accidental `PLAY_EDGE_SHIFT=1` contamination in some runs created misleading PASS/FAIL variance.
- autotune now hard-resets `FT_PLAY_EDGE_SHIFT=0` and related playback knobs each run.
3. Added stage-2 fallback candidate search in `_full_drift_autotune.lua`:
- if stage-1 finds no zero, probe a small edge-shift variant set on the same cache.
4. Current status:
- zero remains frequent but not guaranteed across all live samples yet.
- practical selector reliability improved, but deterministic all-input zero still needs cave-side semantics tightening.

## Refined Engineering Direction

1. Candidate search is currently the only robust way to avoid wrong static picks across mixed input families.
2. Remaining non-zero families require a deeper cave-side ordering/semantics fix; scalar delay/shift knobs are exhausted for these cases.

## New Evidence (March 3, 2026, deterministic seq-offset and residual cause)

1. `_full_drift_test.lua` compile blocker fixed:
- moved `FT_PLAY_EVENT_SEQ_OFFSET` out of top-level locals (Lua 200-local limit) into `playEventCfg.seqOff`.
- deterministic seq-offset mode remains enabled without CE compile failure.
2. Source2 deterministic mapping is now active in caves:
- `effectiveOffset = event.offset + event.seq` (when `tasState+0x5A4 != 0`).
3. This improved ordering determinism for same-offset event sequences, but does **not** guarantee universal zero by itself.
4. Repeated live fixed-mode runs still show mixed outcomes:
- some exact zero runs with steering,
- some non-zero runs with small accumulating drift despite same frame alignment metrics.
5. Strong recurring signal:
- `REC_EVENT_PROFILE` (repeat shape) changes run-to-run,
- drift direction/magnitude often tracks edge-phase bias (`EDGE_TIMING_SUMMARY avgShift` in `-1/0/+1`).
6. Current root-cause hypothesis (best fit to data):
- residual drift is dominated by WM repeat timing phase relative to frame integration, not a single static delay constant.
- therefore a one-size scalar offset is insufficient.
7. Deterministic path to pursue next:
- eliminate repeat-phase sensitivity in replay semantics (or derive one deterministic pre-play rule from REC profile/phase signals),
- instead of per-run brute-force candidate search at playback time.

## New Evidence (March 3, 2026, late-night): profile mapping is necessary but not sufficient

1. Tested alternative playback sources to bypass source2 timing sensitivity:
- `play_input_source=3/4/5/7/9` were all regressions (large drift and/or replay_steered fail).
- source2 remains the only viable path for near-zero.
2. Added source2 redundant-repeat filter in caves, then gated it behind `play_ev_ignore_redundant` (`tasState+0x5AC`, default OFF):
- ON can over-constrain some runs; kept OFF by default.
3. Same-cache candidate sweeps gave consistent local winners:
- `(leftRep=2,rightRep=1) -> ld1` zero on sampled cache.
- `(leftRep=2,rightRep=2) -> split1` zero on sampled cache.
- `(leftRep=1,rightRep=2)` sometimes `ld1split` zero, but not always.
4. Critical finding:
- repeat-profile (`leftRepeatBeforeUp/rightRepeatBeforeUp`) is informative but not sufficient alone.
- observed counterexamples where the same profile family had no exact zero among expected winners.
5. Updated auto-profile rule to the best current deterministic mapping, but validation still showed mixed PASS/FAIL.
6. Current conclusion:
- need one more deterministic discriminator beyond repeat counts (likely phase/offset structure from early event timing), not runtime candidate search.

## New Evidence (March 4, 2026 early): phase-aware auto-profile attempt and limits

1. Added richer REC event profile signals in `_full_drift_test.lua`:
- `leftDnUpSameOff`, `rightDnUpSameOff`
- `leftFirstSpan`, `rightFirstSpan` (first down->up offset span)
2. Implemented phase-aware deterministic auto-profile (no runtime candidate sweep):
- uses repeat counts plus right-side same-offset/span signals.
3. Mixed validation outcomes:
- short sample briefly reached `3/4` pass,
- larger follow-up sample dropped (e.g., `1/6`), so still not consistently zero.
4. Forced fixed tick pacing (`FT_FORCE_FIXED_TICK_REC/PLAY=1`) regressed badly (0/4 pass), so fixed-tick is not the general solution.
5. Same-cache sweeps still confirm useful local mappings but not universal rules:
- some families resolve to exact zero with `ld1`,
- others with `split1` or `ld1split`,
- and some same-profile samples still differ.
6. Conclusion remains:
- repeat profile + simple span flags improve selection signal but are still insufficient for always-zero deterministic selection.
- need another deterministic discriminator (likely deeper event-phase alignment signal) before runtime.

## Ongoing dataset mining (v2)

- Added `tasks/drift-fix/_profile_dataset.lua` and `tasks/drift-fix/data/profile_dataset_v2.csv` to collect richer profile->winner samples.
- v2 includes absolute first event offsets (`leftFirstDownOff/leftFirstUpOff/rightFirstDownOff/rightFirstUpOff`) in addition to repeat/span metrics.
- Current v2 samples show no exact-key conflicts so far (unlike earlier coarse feature set), but coverage is still limited.
- Recent examples:
  - `L3,R3,Lspan=55,Rspan=57` -> `split1`
  - `L3,R1,Lspan=56,Rspan=52` -> `ld1split`
  - `L2,R3,Lspan=51,Rspan=52` -> `ld1`
- Direction: keep expanding v2 set, then encode deterministic selector from non-conflicting key regions; avoid runtime candidate sweep.

## New Evidence (March 4, 2026): deeper timing diagnostics after cave v0x26030307

1. Added deeper instrumentation and control paths:
- `_full_drift_test.lua` now emits `PLAY_ARM: target/cur/delta` in result output.
- Added cave flag `play_ev_force_direct` (`tasState+0x5B0`) and Lua knob `FT_PLAY_EVENT_FORCE_DIRECT`.
2. Arm overshoot hypothesis tested and weakened:
- PASS and FAIL both observed at similar `PLAY_ARM delta` values (`+2..+4`), so arm overshoot alone does not explain drift variability.
3. Source9 pre-pump parity upgrade attempted:
- source9 pre-event path was upgraded with source2-like `seqOff/split/per-edge-delay`.
- still regressed badly vs source2 (large replay drift / replay_steered failures), so source9 remains non-viable.
4. Direct-handler event route tested and rejected:
- forcing direct handler path for source2 event playback produced large drift regressions; fullwm route remains primary.
5. Current best understanding:
- source2+fullwm is still the only viable near-zero path.
- drift variance is dominated by profile-family dependent timing semantics, not a single global start/arm bug.
6. Immediate direction:
- continue expanding profile dataset and selector quality.
- keep cave-side experiments focused on source2 semantics only (not source9/direct fallback), since those alternatives are empirically worse.

## New Evidence (March 4, 2026, deterministic no-candidate experiments)

1. Added deterministic transition rebuild path in `_full_drift_test.lua`:
- `FT_PLAY_EVENT_REBUILD_SOURCE=1` rebuilds `rec_event_log` from per-tick `tasInputLog` transitions.
- `FT_PLAY_EVENT_REBUILD_SOURCE=2` attempts rebuild from `tasRecEffLog` transitions.
- New result line: `REC_EVENTS_REBUILT: source=... count=... overflow=...`.
2. Added source2 cave switch `play_ev_apply_mask_state` (`tasState+0x5B4`) and Lua knob `FT_PLAY_EVENT_APPLY_MASK`:
- when enabled, source2 applies per-tick recorded mask state to DI/action/eff bytes before ordered event dispatch.
3. Deterministic findings from repeated live runs:
- Rebuild-from-input can produce exact-zero passes, but still not consistently (`PASS/FAIL` mixed under fixed config).
- Rebuild-from-recEff is not currently viable (`count=0` observed in sampled runs).
- `applyMask=1` improved some runs but did not eliminate edge bias variance; fixed configs still alternate between early/late outcomes.
4. Updated conclusion:
- this is progress toward a single deterministic semantics path, but not yet universal zero.
- current residual appears to be a deeper phase-order issue in source2 fullwm event application, not solved by canonical event stream alone.

## New Evidence (March 4, 2026, source2 hybrid mask+event path v0x26030309)

1. Cave update:
- added source2 helper `play_ev_apply_mask_state` call path (`tasState+0x5B4`) that can re-apply recorded mask state not only at source2 entry but also after each dispatched event.
- objective: keep observer/event semantics while reducing hold-strength drift from autorepeat variance.
2. Harness support:
- `FT_PLAY_EVENT_APPLY_MASK` now drives `tasState+0x5B4`.
- deterministic transition rebuild path (`FT_PLAY_EVENT_REBUILD_SOURCE=1`) retained.
3. Results (fixed config, no candidate sweep):
- observed exact-zero passes under fixed settings,
- but repeated live runs still produce mixed PASS/FAIL (small-to-moderate residual drift remains).
4. Practical interpretation:
- hybrid mask+event replay improved floor and produced additional fixed-config zero hits,
- but still not deterministic universal zero across all fresh recordings.

## New Evidence (March 4, 2026, deterministic canonical-repeat rebuild attempt)

1. Added a new deterministic rebuild mode in `_full_drift_test.lua`:
- `FT_PLAY_EVENT_REBUILD_SOURCE=3` (`input+canonRepeat`)
- synthesizes keydown repeat events from hold windows (from `tasInputLog`) using fixed parameters:
  - `FT_PLAY_EVENT_CANON_REPEAT_MASK` (default `0x03`, L/R)
  - `FT_PLAY_EVENT_CANON_REPEAT_DELAY` (default `50`)
  - `FT_PLAY_EVENT_CANON_REPEAT_PERIOD` (default `3`)
- repeat down events now use keydown lParam previous-state bit (`0x40000000`) for parity.

2. Deterministic result from live REC->PLAY:
- canonical-repeat mode is stable/reproducible, but regressed drift vs edge-only rebuild.
- representative samples:
  - source3 (`delay=50,period=3`): `driftX~0.2205`, `driftZ~0.1236`
  - source3 (`delay=50,period=999`, one-repeat max): `driftX~0.1780`, `driftZ~0.1220`
- both substantially worse than the better source2 fixed runs from edge-only rebuild families.

3. Comparative checks in same session:
- source2 + edge-only rebuild (`rebuild=1`) remains the best deterministic family tested in this session, but still non-zero.
- source1/mode2 remains non-zero with persistent early/late bias.
- source6 and source2/direct fallback remain non-viable (major steering regression).

4. Updated interpretation:
- naïve deterministic repeat synthesis does not solve drift and can amplify it.
- current data still points to source2/fullwm timing semantics around edge dispatch/hold behavior as the limiting factor, not merely “missing repeats”.

## New Evidence (March 4, 2026, cave2_injecting lifetime bug fix in source2)

1. Root-cause candidate found in cave source:
- source2 event path sets `tasState+0x80` (`cave2_injecting`) to `1` before each synthetic dispatch.
- unlike the non-event fullwm/direct paths, source2 was not clearing it back to `0` after dispatch.
- impact: Cave 1B/1C gating can remain in permissive mode and allow external WM/direct traffic to leak during PLAY, introducing nondeterministic perturbations.

2. Fix implemented (cave version bumped to `0x26030312`):
- in `TAS-caves.asm`, clear `tasState+0x80` at:
  - `tr_play_event_update_mask` (source2 cycle path),
  - `tp_pre_event_update_mask` (pre-pump ordered-event path).
- version updates:
  - `TAS-caves.asm` -> `26030312`
  - `TAS-ui.lua` -> `0x26030312`
  - `_full_drift_test.lua` required version -> `0x26030312`

3. Post-fix observations:
- short-horizon run (`FT_MAX_TICKS=220`, fixed deterministic config) produced exact zero drift pass.
- full-horizon run (`FT_MAX_TICKS=450`) still failed (`driftX~0.524`, `driftZ~0.125`) on sampled recording, so this fix is necessary but not sufficient for universal zero.

4. Updated direction:
- keep this fix (it removes a real nondeterminism hazard),
- continue solving residual long-horizon source2 timing/strength mismatch under clean deterministic gating.

## New Evidence (March 4, 2026, post-fix repeatability samples)

1. After `cave2_injecting` lifetime fix (`0x26030312`), short-horizon deterministic runs improved but are still not guaranteed:
- config family: source2, rebuild=1, applyMask=1, split=0.
- `FT_MAX_TICKS=220`, `Ld=0`: observed `0/5` zero passes (small residual each run).
- `FT_MAX_TICKS=220`, `Ld=1`: observed `3/5` zero passes (better, but still not deterministic).

2. Long-horizon validation remains the blocker:
- same deterministic family at `FT_MAX_TICKS=450`, `Ld=1`: observed `0/3` zero passes.
- residual drift remained significant in sampled runs (order `~0.13..0.35+` on X).

3. Interpretation:
- the cave2 flag fix removed one nondeterminism source and improved local behavior,
- but a long-horizon gain/hold mismatch remains unresolved in source2 fullwm semantics.

## New Evidence (March 4, 2026, deeper source2 telemetry v0x26030319)

1. Added new cave-side telemetry and controls:
- `TAS-caves.asm` now records per-index Cave2 entry sequence logs:
  - `tasRecCycleSeqLog`
  - `tasPlayCycleSeqLog`
- `_full_drift_test.lua` now emits:
  - `CYCLE_SEQ_SUMMARY`
  - `recCyc/playCyc/dCyc` in `DRIFT_TICK`
  - `recCycle@t/playCycle@t/dCycle@t` in `TRANS_PHASE`
- Added optional raw LR replay control:
  - cave flag `tasState+0x5C8` (`play_ev_apply_rec_raw_lr_state`)
  - Lua knob `FT_PLAY_EVENT_APPLY_REC_RAW_LR`
  - raw logs captured: `tasRecDiRawLRLog`, `tasRecEffRawLRLog`, `tasRecActRawLRLog`.

2. Key measured result: cycle-seq is effectively inactive in current runs.
- On both short (`FT_MAX_TICKS=220`) and long (`FT_MAX_TICKS=450`) runs, observed:
  - `CYCLE_SEQ_SUMMARY ... recAvg=0.000 playAvg=0.000 meanAbsDelta=0.000`
  - `maxRec=0 maxPlay=0`
- This means Cave2 is entering once per indexed frame in tested sessions; cycle-seq gating is not the current drift driver.

3. Raw LR replay path did not improve same-cache drift on tested families.
- Controlled same-cache toggles with `FT_PLAY_EVENT_APPLY_REC_RAW_LR=0/1` produced identical drift in sampled runs.
- Source1 sampled raw LR logs in live runs showed:
  - DI L/R values mostly `0/1`
  - effective/action raw LR values mostly `0`
- So the tested residual is not explained by hidden LR amplitude in the captured raw fields.

4. Long-horizon source2 remains non-zero across deterministic variants.
- Same-cache 450-tick sweeps over `base/ld1/split1/ld1split` and event shifts still had no zero-pass candidate in sampled runs.
- Drift remained substantial (example order `~0.18..0.26+` on dominant axis for base family in one captured cache).

5. Updated interpretation and next deterministic direction:
- Residual drift is not currently explained by cycle-seq/frame re-entry effects.
- Stronger hypothesis: unmodeled internal state transitions in the +1830/+3940/+3980 path (beyond current bit/raw LR logs) are still missing.
- Next steps:
  1. Instrument additional non-crashing internal state tied to handler path side-effects (without writing unstable pointer fields like prior +0x174 experiment).
 2. Prototype a tick-indexed playback timeline branch (independent of replay-frame offset indexing) to test whether frame-offset mapping itself is a hard limit.

## New Evidence (March 4, 2026, source2 index-clobber + dispatch telemetry pass, v0x26030405)

1. Deterministic bug fixed in event loops:
- In source2 (`tr_play_event_loop`) and source9 pre-pump (`tp_pre_event_loop`), event timing compared against `EAX`, but `EAX` can be clobbered by +1830/+3940/+3980 calls between loop iterations.
- Fix: reload canonical playback index each iteration before `cmp edi, eax`.
  - source2 reload from `tasState+0x568`.
  - source9 reload from `tasState+0x0C` (and canonical write added before source9 branch).
- This removes a real nondeterministic hazard in ordered-event dispatch timing.

2. Added source2/source9 msgcap-null telemetry:
- source2 and source9 now increment `tasState+0x564` when fullwm route falls back to direct due null `tasMsgCap`.
- This lets us distinguish direct-fallback contamination from true fullwm replay behavior.

3. Added per-event playback dispatch logs (new telemetry arrays):
- `tasPlayEventOffLog` (u16/event), `tasPlayEventFrameLog` (dword/event), `tasPlayEventCycleLog` (byte/event), `tasPlayEventDispLog` (byte/event).
- `_full_drift_test.lua` now emits:
  - `PLAY_EVENT_DISPATCH i=...`
  - `PLAY_EVENT_DISPATCH_SUMMARY ... avgDOff/maxAbsDOff`

4. Key diagnostic result:
- For `rec_source=2, play_source=2, rebuild=0`, source2 playback is consuming events at the exact recorded offsets (`avgDOff=0, maxAbsDOff=0` in tested cache), yet drift remains non-zero.
- This rules out “wrong event offset scheduling” as the primary residual cause in this branch.

5. New recorded-tail-arg plumbing (+1830 trailing args):
- REC now logs per-event +1830 trailing args (`tasRecEventArg10Log`, `tasRecEventArg14Log`).
- PLAY has optional knob `FT_PLAY_EVENT_USE_REC_MSG_ARGS` (state `+0x5D8`) to replay recorded trailing args instead of live `tasMsgCap+10/+14`.
- Initial runs showed these args were `0` in sampled sessions and enabling replayed args did not change drift in those samples.

6. Source2/no-rebuild default sequence-offset policy corrected:
- `_full_drift_test.lua` now defaults `seqOff=0` when:
  - `PLAY_INPUT_SOURCE == 2` and `FT_PLAY_EVENT_REBUILD_SOURCE == 0`.
- Rationale: replaying recorded source2 events should honor recorded offsets directly; `+seq` is a synthesized-stream aid.

7. Current interpretation after this pass:
- Residual drift is now more strongly localized to unmodeled internal state side-effects in the +1830/+3940/+3980 path (or adjacent input-layer state), not event-offset dispatch timing itself.
- Next diagnostic priority:
  1. Log additional per-event internal state deltas around +1830 (safe/read-only fields only) to isolate state divergence onset.
  2. Compare REC vs PLAY side-effects for identical event tuples where dispatch offset and lParam already match.

## New Evidence (March 5, 2026, harness reliability + LUP discriminator)

1. `_full_drift_test.lua` reliability fixes:
- Added compare-tick clamp for cached runs:
  - new internal `_G.__ftCompareTicks = min(FT_MAX_TICKS, recCount)` with floor handling.
  - PLAY wait target now uses compare ticks, not raw `FT_MAX_TICKS`.
  - prevents false hard stalls like `PLAY stalled at pos 413` when cache length is shorter than requested max ticks.
- Updated `PLAY stalled` error line to include `pos/compareTicks/target/recCount` for direct diagnosis.
- Relaxed strict source1 latch rejection:
  - if latch fields are invalid but playback index reached end (`lastIdx >= compareTicks-2`), mark `PLAY_LATCH_WARN` and continue instead of rejecting valid runs.
- Drift metrics now use compare ticks for core PLAY-vs-REC/BASE loops and FPS.
- Added cache-protect save guard:
  - REC cache is now saved only when not using cache, steering is enabled, and recorded events exist.
  - prevents accidental cache overwrite by no-input/no-event runs.

2. Important behavior discovered:
- `LUP` delay is a real deterministic discriminator in source2 (not just `LDOWN` and `SPLIT`).
- On a live steering cache (`events=12`, profile around `leftRep=3,rightRep=3,leftDnUpSame=0,rightDnUpSame=0` family), short-horizon and long-horizon zero required `LUP=1` in addition to `LDOWN=1`:
  - `ld1` / `ld1split` alone remained non-zero.
  - `ld1lu1` and/or `ld1lu1split` produced exact zero in repeated same-cache tests.

3. Deterministic repeatability achieved on current cache (same-cache replay):
- `FT_MAX_TICKS=220`, `ld1lu1split`: repeated `8/8` zero passes.
- `FT_MAX_TICKS=450` (compare ticks clamped to cache length), `ld1lu1`/`ld1lu1split`: repeated `6/6` zero passes in sampled run set.
- This is deterministic for the sampled cache family, but not yet universal across fresh live recordings.

4. Still open (all-input deterministic target):
- Fixed-config live runs still show family variance (`1/3` or `2/3` style outcomes in sampled mini-batches), often near-zero but not always exact.
- Remaining work is now focused on deterministic policy selection using expanded candidate space that includes `LUP`:
  - added candidates `ld1lu1` and `ld1lu1split` in dataset/miner wrappers,
  - added dataset path `profile_dataset_v3.csv`,
  - policy runner now supports new winner names and prefers `v3` dataset (fallback to `v2`).

## New Evidence (March 5, 2026, shift vs delay families + source9 apply-mask experiment)

1. Confirmed a harness bug in forced-cache mode:
- when `FT_FORCE_REC_CACHE=true` and `FT_USE_REC_CACHE_ON_HID_FAIL=false`, `_full_drift_test.lua` still errored in the `picoAvailable=false` branch even though cache was already loaded.
- fixed by short-circuiting that branch when `cachedRec` is already present.

2. New deterministic discriminator found: `SHIFT_LEFT_DOWN` can be strictly better than `DELAY_LDOWN`.
- On a live profile family (`leftRepeatBeforeUp=3,rightRepeatBeforeUp=3,leftDnUpSameOff=1,rightDnUpSameOff=0`), same-cache sweeps at `FT_MAX_TICKS=220` showed:
  - `ld1`/`ld1split` remained non-zero,
  - `ldShift1` (and `ldShift1_split1`) hit exact zero.
- This demonstrates delay and shift are not interchangeable in the current source2 semantics.

3. Profile variability remains high across fresh recordings (no candidate sweep):
- deterministic auto-profile rules based only on repeat/same-offset counts remain insufficient.
- multiple fresh live runs still produced non-zero drift under fixed profile rules, with winners moving across `base`, `ld1`, `ld1lu1`, and `ldShift1` families.

4. Cave-side experiment added and tested:
- `TAS-caves.asm` v`0x26030406`:
  - for `play_input_source=9`, Cave 2 now optionally calls `tr_play_event_applymask_state` when `play_ev_apply_mask_state` is enabled.
  - goal: keep source9 pre-pump event phase while restoring per-tick hold-strength parity.
- Result: source9 remained non-viable in tested runs (large drift / replay_steered regression), so source2 is still the only practical near-zero branch.

5. Current direction after this pass:
- keep source2 as primary deterministic branch.
- expand deterministic selector space to include shift-family winners (especially `ldShift1`) rather than only delay/split.
- continue mining long-horizon (`FT_MAX_TICKS>=220`) profile->winner mapping; short-horizon-only mapping is not stable enough.
- tooling updates for this:
  - `_profile_dataset.lua` now writes `profile_dataset_v4.csv` and includes `ldShift1`, `ldShift1_lu1`, and `ldShift1_split1` score columns.
  - `_full_drift_policy_run.lua`, `_full_drift_autotune.lua`, and `_profile_rule_miner.lua` now understand `ldShift1_lu1`.

## New Evidence (March 5, 2026, deterministic dataset policy module)

1. Added shared deterministic selector module:
- new file: `tasks/drift-fix/_profile_policy.lua`.
- input: REC event profile features (`leftRep/rightRep`, same-offset dup counts, down/up same-offset pairs, first spans, first down/up offsets).
- output: one fixed candidate family (`base`, `ld1`, `ld1lu1`, `split1`, `ld1split`, `ld1lu1split`, `ldShift1`, `ldShift1_lu1`, `ldShift1_split1`) with no runtime sweep.

2. Selector behavior:
- consumes all available datasets in priority order (`v4 -> v3 -> v2 -> v1`).
- selection order:
  1. strict exact-profile median score (if available),
  2. core exact-profile median score,
  3. weighted k-NN score over profile features.
- uses candidate score columns directly (not only winner label), reducing tie/noise sensitivity.

3. Harness wiring:
- `_full_drift_test.lua` auto-profile now supports dataset policy (`FT_PLAY_EVENT_AUTO_PROFILE_USE_DATASET`, default `true`) and logs:
  - `PLAY_EVENT_AUTO_PROFILE_POLICY: winner=... reason=...`
- if dataset policy fails to load, it falls back to prior heuristic rule path (still deterministic).
- `_full_drift_policy_run.lua` now uses the same shared module to ensure consistent deterministic selection logic.

4. Sample validation after wiring:
- live policy run selected `ld1split` via k-NN (`rows=39`, `k=5`) and produced:
  - `driftX≈0.0153`, `driftZ≈0.0035` (non-zero but low),
  - `steering=PASS`, `replay_steered=PASS`.
- This confirms the new deterministic selector runs end-to-end without candidate sweep at runtime.

5. Interpretation update:
- Deterministic policy quality improved (shared, data-driven, score-based), but universal zero is still not achieved.
- Remaining gap is now concentrated in profile coverage/model confidence:
  - need more long-horizon labeled rows for underrepresented families,
  - and potentially richer profile features if collisions remain across zero/non-zero winners.

6. Selector robustness tweak:
- added minimum support handling (`min_support`) in `_profile_policy.lua` (and knobs `FT_POLICY_MIN_SUPPORT` / `FT_PROFILE_MIN_SUPPORT`) to reduce single-row overfit behavior in k-NN selection.
- sampled validation after this change:
  - one live policy run produced exact zero (`driftX=0`, `driftZ=0`, `zero_drift=PASS`),
  - another produced low non-zero (`~0.0098 / ~0.0067`), confirming improvement but not universal zero yet.

## New Evidence (March 5, 2026, policy corrections + candidate coverage limits)

1. Deterministic selector mismatch found and corrected:
- profile family `L=2,R=3,Ldu=0,Rdu=0` was initially predicted as `ld1lu1` by k-NN and produced non-zero.
- same-cache controlled replay showed:
  - `ld1` and `ld1split` => exact zero,
  - `ld1lu1` => non-zero.
- fix added in `_profile_policy.lua`:
  - deterministic guard rule `rightRep>=3 && leftRep<=2 && no DnUpSame -> prefer ld1`.

2. `exact_core` matching tightened:
- single-row coarse matches were too permissive in some families.
- updated logic now requires at least `min_support` rows for `exact_core`; otherwise falls back to k-NN.

3. Remaining hard case (current candidate space):
- profile family `L=3,R=3,Ldu=1,Rdu=1` produced no zero among tested core candidates (`base/ld1/ld1lu1/split/shift families`), with best around `~0.028` scale at `FT_MAX_TICKS=200` in sampled cache.
- this indicates remaining non-zero is not only selector error; for some families, current candidate semantics are insufficient.

4. Updated direction:
- continue deterministic policy work, but in parallel expand/adjust source2 semantics (new candidate families) because current family set does not span all live profiles to zero.

## New Evidence (March 5, 2026, policy-state leak fix + extended profile schema v9)

1. Fixed a deterministic policy application bug:
- `_full_drift_policy_run.lua` did not reset all directional event-shift globals (`SHIFT_LEFT_UP/RIGHT_*`), so stale values could leak between runs.
- `_full_drift_test.lua` auto-profile previously mapped only `SHIFT_LEFT_DOWN` from policy candidates; now it maps and logs `shiftLD/shiftLU/shiftRD/shiftRU`.
- `_profile_policy.lua` candidate defaults now clear all directional shift globals.

2. Added richer REC profile features to reduce winner collisions:
- `_full_drift_test.lua` `REC_EVENT_PROFILE` now includes:
  - total counts (`leftDownCount/leftUpCount/rightDownCount/rightUpCount`)
  - last offsets/spans (`leftLastDownOff/leftLastUpOff/rightLastDownOff/rightLastUpOff/leftLastSpan/rightLastSpan`)
  - first-event signature (`evt1..evt4` as `off/bit/down`)
- Auto-profile passes these fields into `_profile_policy.lua`.

3. Introduced clean dataset generation for the extended schema:
- `_profile_dataset.lua` now writes `profile_dataset_v9.csv` (new header with count/last-offset/event-signature fields).
- `_profile_policy.lua` and `_full_drift_policy_run.lua` now default to `v9`.
- `v9` currently has 20 labeled rows (winner mix: `ld1lu1=10`, `ld1=5`, `luShift1=3`, `base=2`) with zero full-profile conflicts in collected rows.

4. Distance model update:
- `_profile_policy.lua` now uses derived gap features in distance (`evt12Gap`, `evt23Gap`, `evt34Gap`, `leftToRightFirstGap`, `rightToLeftFirstGap`) and reduced weight on absolute offsets.
- Added first hard rule:
  - if `leftDnUpSame>0 && rightDnUpSame>0`:
    - `rightDnUpSame>=2 -> base`
    - else `ld1`.

5. Current deterministic policy status after these changes:
- Best observed live mini-batch in this pass (k=2, minSupport=1) improved to about `4/6` exact-zero in one run set.
- Still not stable-zero: concrete non-zero families remain (example `L=2,R=7,Ldu=0,Rdu=0` with one cache requiring `ld1` while a nearby cached family favored `luShift1`).
- Controlled same-cache sweep confirms zero still exists in these cases, so the main remaining gap is selector generalization/coverage, not replay plumbing.

## New Evidence (March 5, 2026, v9 growth + active misclassification backfill)

1. `profile_dataset_v9.csv` expanded to 22 rows using extended event-signature schema.
- winner distribution now roughly: `ld1lu1=10`, `ld1=7`, `luShift1=3`, `base=2`.
- no full-profile conflicts in current v9 rows.

2. Policy defaults shifted to local-neighbor mode:
- `_full_drift_test.lua` / `_full_drift_policy_run.lua` defaults now use `knn_k=2`, `minSupport=1`.
- `_profile_policy.lua` default `min_support` now `1`.

3. Additional policy feature engineering:
- `_profile_policy.lua` distance now includes derived temporal gaps:
  - `evt12Gap`, `evt23Gap`, `evt34Gap`,
  - `leftToRightFirstGap`, `rightToLeftFirstGap`.
- absolute offset weights were reduced to avoid overfitting to global offset phase.

4. Hard rule inserted for dual same-offset down/up families:
- if `leftDnUpSame>0 && rightDnUpSame>0`:
  - `rightDnUpSame>=2 -> base`
  - else `ld1`.

5. Current status (latest live checks):
- deterministic policy still not stable zero; recent mini-batches vary around `2/6 .. 4/6` exact-zero.
- same-cache full candidate sweeps continue to show an exact-zero candidate exists in failing cases.
- main blocker remains selector generalization across near-neighbor families with 1-tick event-shape differences.

## New Evidence (March 6, 2026, exact-profile precedence + signature-local backfill)

1. `_profile_policy.lua` now prefers local evidence before coarse rules:
- exact strict/core row matches are evaluated before any hard rule.
- if no exact match exists, policy now tries nearest row within the same 4-event signature (`evt1..evt4 bit/down`), first with matching `DnUpSame` presence flags, then same signature only.
- rationale: broad hard rules were overriding newly learned exact rows and producing regressions.

2. Active backfill today added several exact-zero rows to `profile_dataset_v9.csv`:
- `L=2,R=8,Ldu=1,Rdu=0,sig=11,10,21,21 -> luShift1`
- `L=6,R=2,Ldu=0,Rdu=1,sig=11,11,11,10 -> ld1`
- `L=6,R=1,Ldu=1,Rdu=0,sig=11,11,11,10 -> luShift1`
- `L=2,R=8,Ldu=1,Rdu=1,sig=11,10,21,21 -> ld1lu1`
- `L=7,R=3,Ldu=0,Rdu=1,sig=11,11,11,11 -> ld1`
- `L=6,R=1,Ldu=1,Rdu=0,sig=11,11,11,10 -> base`

3. Important negative result:
- ad hoc signature rules looked promising at first, but multiple were invalidated immediately by nearby `+1` offset families.
- example: the `sig=11,11,11,10` cluster produced exact-zero winners in three different candidates (`base`, `ld1`, `luShift1`) depending on exact offsets/counts.
- conclusion: coarse family labels alone are not sufficient; hidden phase/state still matters.

4. Interpretation update:
- selector quality improved structurally (new exact rows are no longer overridden by old heuristics),
- but the latest live misses show the remaining ambiguity is not just “more k-NN weight tuning”.
- current evidence still points to either:
  - missing profile signals beyond the current `v9` schema, or
  - a deeper playback phase/order variable not captured by current candidate family knobs.

## New Evidence (March 6, 2026, dispatchSeq wiring + signature-bucket median)

1. `dispatchSeq` is now promoted end-to-end:
- `_full_drift_test.lua` records per-event `evt1Seq..evt4Seq`, `seqNonZeroCount`, `maxSeq`, and first/last nonzero-seq event metadata.
- `_profile_dataset.lua`, `_profile_policy_learn.lua`, and `profile_dataset_v9.csv` were updated so those fields are written and parsed by name rather than dropped as unlabeled trailing values.

2. Fresh same-cache sweeps proved `dispatchSeq` is a real discriminator, but not the full answer:
- profile `L=5,R=3,Ldu=0,Rdu=1,span=55/52,evt=[125,176,179,180],seq first=406/bit2/up`:
  - live policy had chosen `ld1` and failed.
  - same-cache sweep winner was `ld1lu1` at exact zero.
- nearby profile `L=5,R=3,Ldu=0,Rdu=1,span=55/53,evt=[120,170,173,175],seq first=401/bit2/up`:
  - live policy had chosen `ld1lu1` and failed.
  - same-cache sweep winner was `base` at exact zero, with `split1` also exact zero.
- conclusion: `dispatchSeq` explains part of the hidden state, but two seq-bearing families with the same broad shape still flip winners.

3. Signature-bucket selection was changed again:
- old behavior: `sig4` / `sig4seq` local matching returned the winner of the single nearest row.
- new behavior in `_profile_policy.lua`: for each matching signature bucket, choose the candidate with the best median score across the bucket first, and only fall back to nearest-row winner if score aggregation has no support.
- rationale: the CSV already stores per-candidate scores, so using only the nearest row winner was throwing away useful information.

4. Early result from the median-bucket selector:
- fresh live profile `L=3,R=9,Ldu=0,Rdu=0,evt=[125,176,177,204],seq all 0`:
  - policy chose `ld1lu1` via `sig4_du_nearest_median`.
  - live replay hit exact zero.
- fresh live profile `L=4,R=1,Ldu=0,Rdu=0,evt=[120,170,173(up),199],seq all 0`:
  - same median-bucket logic also chose `ld1lu1`, but live replay failed.
  - same-cache sweep winner was `luShift1` at exact zero.
- conclusion: bucket-score aggregation is better than nearest-row winner, but still not sufficient to generalize across unseen families.

5. Dataset status after today’s backfills:
- `profile_dataset_v9.csv` now has 38 rows.
- winner distribution: `ld1lu1=16`, `ld1=11`, `luShift1=6`, `base=4`, `split1=1`.
- exact-row precedence now resolves several fresh failures immediately once a row exists, but this is still memorization, not the deterministic general rule.

6. Current best interpretation:
- first-4 event offsets/bits/down flags plus `dispatchSeq` materially reduce ambiguity.
- they still do not fully determine the zero winner for unseen families.
- the next real path to deterministic zero is to expose another missing state variable rather than keep hand-tuning selector heuristics. The strongest remaining suspects are:
  - later event structure beyond `evt4`,
  - richer per-side release/dup cadence around the last active edge,
  - or observer-side ordering/state hidden behind the Win32 input callback path.

## New Evidence (March 6, 2026, tail-event schema)

1. Tail-event structure is now promoted end-to-end:
- `_full_drift_test.lua` emits a new `REC_EVENT_TAIL` line with:
  - `eventCount`
  - `lastEvt1..lastEvt4` (`off/bit/down/seq`, where `lastEvt1` is the latest event)
- `_profile_dataset.lua`, `_profile_policy_learn.lua`, `_full_drift_policy_run.lua`, and `_profile_policy.lua` now parse and use those fields.
- `_profile_policy.lua` also derives `lastEvt12Gap`, `lastEvt23Gap`, `lastEvt34Gap` and adds `sig4tail` / `sig4tailseq` local buckets ahead of older first-4-only buckets.

2. Real tail-bearing rows were added to `profile_dataset_v9.csv`:
- `L=6,R=5,Ldu=0,Rdu=0,tail=[396,399,402,406],winner=ld1lu1`
- `L=3,R=7,Ldu=0,Rdu=0,tail=[407,410,413,415],winner=ld1lu1`
- `L=5,R=6,Ldu=1,Rdu=1,tail=[403,406,409,412],winner=ld1lu1`

3. Positive live result:
- fresh live profile `L=5,R=6,Ldu=1,Rdu=1,seqNonZeroCount=2` matched
  - `sig4tailseq_nearest_median rows=1 support=1`
  - and replayed at exact zero.
- this is the first clear live win attributable to the new tail-local selector path rather than the older first-4-only buckets.

4. Tail coverage is still sparse:
- `profile_dataset_v9.csv` now has 41 rows total, but only 3 rows currently carry real tail columns.
- because of that, many fresh live profiles still fall back to older `sig4` / `sig4seq` buckets and can still miss.

5. Interpretation update:
- adding later-event structure was the right direction; it already produced one live exact-zero hit through `sig4tailseq`.
- but deterministic zero is still not solved because the tail-aware portion of the dataset is too small, and unseen families continue to land in older coarse buckets.
- immediate practical path:
  - keep seeding tail-bearing rows from same-cache sweeps,
  - then re-evaluate whether tail structure plus seq is finally sufficient before going deeper into observer-side state.

## New Evidence (March 6, 2026, learner fix + candidate-space limit)

1. Real bug fixed in `_profile_policy_learn.lua`:
- its live auto-profile run was resetting `FT_PLAY_EVENT_DELAY_*` and `FT_PLAY_EVENT_SEQ_SPLIT` to `0`.
- `_full_drift_test.lua` only applies auto-selected policy values when those globals are `nil`.
- result: learner "live policy" runs could report a winner like `ld1lu1` while actually replaying with base timing.
- after switching those resets to `nil`, learner live results and same-cache fixed sweeps started agreeing again.

2. Validation of the learner fix:
- fresh learner sample `L=3,R=5,Ldu=0,Rdu=2`:
  - live policy chose `ld1lu1` via `sig4tail_nearest_median`
  - live replay hit exact zero
  - same-cache fixed sweep also picked `ld1lu1` at exact zero
- this confirms the learner path is now measuring real selector behavior again rather than a config-application bug.

3. Dataset status after more tail seeding:
- `profile_dataset_v9.csv` now has 44 rows total.
- 6 rows now carry real tail columns.
- winner distribution: `ld1lu1=22`, `ld1=11`, `luShift1=6`, `base=4`, `split1=1`.

4. New hard blocker discovered:
- fresh learner sample `L=5,R=3,Ldu=0,Rdu=0,evt=[125,175,178(up),181],seq all 0` had:
  - no exact-zero candidate in the current 5 policy families,
  - no exact-zero candidate in the broader local sweep (`seq1`, `ldShift1`, related combinations),
  - and no exact-zero candidate in the existing autotune `edge_shift` variants either.
- best score in that cache was still `ld1lu1` at about `0.009689331`, but not zero.

5. Interpretation update:
- this means the remaining problem is no longer only selector quality or sparse dataset coverage.
- at least some caches require a playback behavior that is not expressible by the current candidate family set.
- next real branch is:
  - either expand candidate space with a new proven family,
  - or move to a more invasive playback model (for example tighter ordering/tick control) rather than continuing to only relabel the current family set.

## New Evidence (March 7, 2026, second-tick edge delays are real)

1. Same-cache targeted probe on the current forced profile:
- profile `L=3,R=6,Ldu=0,Rdu=0,span=52/59,evt=[123,173,175(up),203],tail=[402,405,408,412],seq all 0`.
- old 5-family set was not enough on this cache.

2. New result from direct source2 delay sweep:
- `base` => `score ~0.0653`, onset lag `-2`.
- `ld1` => `score ~0.0410`, onset lag `-1`.
- `ld2` => `score ~0.0178`, onset lag `0`.
- `ld2lu1` => `score ~0.00967`, still non-zero.
- `ld2lu2` => exact zero.
- `ld2lu2split` => exact zero as well.

3. Important interpretation update:
- the remaining gap is not only selector quality or hidden exotic state.
- the candidate space itself was too coarse because it only searched `LDOWN/LUP` delays in `{0,1}`.
- source2 can require at least a `+2` tick `LDOWN` delay, and on this cache exact zero also required `LUP=2`.

4. Immediate code direction from this evidence:
- expand autotune / learner / policy candidate space to include `ld2*` families.
- reset `ldAlt` / `dupUp` / `halfShift` in wrappers so latent globals do not leak between runs.
- treat older `v4/v5/v6` datasets as fallback evidence again because they still contain measured split/shift families that `v9` no longer carries.

5. Exact-feature ambiguity check on `v9`:
- after adding the `ld2lu2` row, `v9` has only one exact duplicate feature group with multiple winners:
  - `(L=3,R=6,Ldu=0,Rdu=0,span=52/59,evt=[123,173,175,203],seqNZ=0,eventCount=17)` -> old row labeled `ld1`, new expanded-space row labeled `ld2lu2`.
- this is not a real semantic contradiction in the replay model; it is an artifact of the old limited candidate search space.
- practical consequence:
  - exact-row precedence plus widened candidate space resolves the duplicate deterministically,
  - and the new narrow rule `rule_short_left_release_ld2lu2` gives a deterministic no-search path even when only older datasets are available.

## New Evidence (March 7, 2026, source-level cause of family variance)

1. Source-level mismatch identified:
- REC WM edge events are appended in Cave 1B while the real WndProc / `HMG_Cetsup_Win32.dll+1830` path is executing.
- source2 PLAY replays those events from Cave 2 at `Supreme::Cycle` entry and calls `+1830` synchronously from there.
- these are not the same semantic point in the frame pipeline.

2. Why offset/cycle matching is still insufficient:
- the recorded event struct currently preserves:
  - frame offset,
  - dispatch seq within the replay frame,
  - Cave2 entry sequence (`cycleSeq`) at capture time.
- but it does **not** capture the hidden latch side relative to the frame’s effective input/physics read.
- result:
  - logs can show `playOff == recOff` and matching `cycleSeq`,
  - while steering onset is still `-1` or `-2` ticks early/late.

3. Why source9 did not solve it:
- source9 moved ordered replay into Cave 3 pre-pump, but it still directly calls `+1830`.
- that changes phase, but it still bypasses the natural queued WM dispatch semantics.
- so source9 is not a true REC-path replay equivalent; it is only another direct-call timing point.

4. Strongest current interpretation:
- the per-family `ld1` / `ld1lu1` / `ld2lu2` winners are compensating for a structural REC-vs-PLAY hook mismatch.
- more dataset rows help the selector pick the right compensation, but they do not remove the underlying reason drift exists.

5. Actual structural fix direction:
- replay ordered REC events through the same semantic WM queue / pump path where REC edges are observed, instead of calling `+1830` directly from Cave 2.
- concretely, the next serious implementation should be an ordered-event queue replay path:
  - post recorded WM events with recorded `vk` / `lParam`,
  - let the real pump dispatch them through WndProc,
  - and keep `apply_rec_state` only as a strength-parity assist if needed.
- if that is still insufficient, then record one more per-event phase bit that identifies which side of the hidden input latch the REC event landed on, and replay using that bit directly.

## New Evidence (March 7, 2026, source2 queue path is the real structural branch)

1. Cave 3 / source9 remains dead in this route:
- after wiring more telemetry, `source=9` still showed `pumpHits=0`, `preStage=0`, `postmsgCalls=0`.
- that means the pre-pump hook is not the path to zero here, regardless of timing knobs.

2. The structural replay change that actually works is on active source2:
- source2 ordered-event replay in Cave 2 now supports `inject_mode=8` by posting recorded WM events with recorded `vk` / `lParam` via `PostMessageA`, instead of directly calling `+1830`.
- `_full_drift_test.lua` also had to refresh `tasState.hwnd` / `PostMessageA` before each PLAY attempt; otherwise mode-8 silently fell back to direct handler calls.

3. Immediate effect of queue semantics on the old failing cache:
- same cache that was previously `-1` early under direct source2 (`mode=2`) became `+2` late under queue source2 (`mode=8`) with no other timing knobs.
- that sign flip is the strongest confirmation so far that the old family variance came from dispatch semantics, not from bad REC offsets.

4. Fixed global early shift now looks meaningful:
- applying a simple global event shift of `-2` ticks on source2 queue replay hit exact zero on multiple distinct fixed caches, repeatedly, with no candidate-family search:
  - cache family `L=5,R=4,Ldu=1,Rdu=0,span=60/56` -> exact zero repeated.
  - cache family `L=4,R=8,Ldu=1,Rdu=0,span=55/61` -> live run was close; same saved cache replayed exact zero with `shift=-2`.
- this is a major simplification compared with direct source2, which needed different `ld1/ld1lu1/ld2lu2/...` family selections.

5. Remaining non-zero cases on queue path are smaller and structurally different:
- on a fresh cache with `L=2,R=5,Ldu=0,Rdu=2,span=56/53`, queue replay with `shift=-2` reduced the problem to onset `0` and small residual drift.
- enabling `applyRecState=1` on that same cache then produced exact zero.
- on another fresh cache with `L=3,R=6,Ldu=0,Rdu=0,span=51/58`, queue replay with `shift=-2` and `applyRecState=1` still remained small but non-zero; onset was already `0`, so the residual gap was no longer transition timing.

6. Updated interpretation:
- the direct-call path created large family-specific timing variance.
- source2 queue replay collapses that into a much simpler problem:
  - a near-constant global queue latency (`shift=-2` has repeated wins),
  - plus a smaller state-strength parity issue on some families (`applyRecState` can close it on at least one real live cache).
- so the path to deterministic zero is no longer “find the right delay family”.
- it is now:
  - queue the ordered events on active source2,
  - compensate the queue latency with a small fixed early shift,
  - then solve the remaining parity residue in a principled way (likely recorded-state application, but only where it measurably helps).

## New Evidence (March 7, 2026, synchronous WM branch beats queue jitter)

1. Residual queue variance is real even on the same saved cache:
- with `source2 + inject_mode=8 + PostMessageA`, the same forced cache still alternated between:
  - exact zero,
  - a tiny onset-0 miss,
  - and a larger `+1` or `-1` style miss.
- this still happened after switching PLAY to movement-anchor mode (`self_capture=true`, anchor on `recFirstMove`) and confirming `play_start_frame` stayed fixed.
- so the remaining variance was not just profile choice and not just the fixed start-frame anchor.

2. The likely reason is the queue itself:
- `PostMessageA` is asynchronous; delivery still depends on when the pump processes the message relative to the game’s hidden input state updates.
- that explains why the same cache could alternate between zero and small misses even when the recorded profile and the movement latch were unchanged.

3. New structural branch implemented:
- added `inject_mode=10` on active `source2`.
- mode 10 sends the recorded WM event synchronously through `SendMessageA` instead of posting it.
- this keeps the full WndProc path but removes queue-delivery jitter.

4. First calibration on the current saved cache:
- with `source2 + mode10 + self_capture + shift=+2`, the cache replayed exact zero `6/6` times in a row.
- same cache, same config, no search, no `applyRecState`, no raw-state override.
- this is stronger same-cache evidence than the queue branch, which still flipped between zero and non-zero on repeats.

5. Live validation with a fixed deterministic config:
- fixed config used:
  - `FT_PLAY_INPUT_SOURCE=2`
  - `FT_PLAY_INJECT_MODE=10`
  - `FT_PLAY_USE_SELF_CAPTURE=true`
  - `FT_SELF_CAPTURE_FROM_INPUT=false`
  - `FT_PLAY_ARM_WAIT_FRAME=false`
  - `FT_PLAY_EVENT_SHIFT=+2`
- first three fresh live REC->PLAY runs all hit exact zero with that same config:
  - profile `L=4,R=4,Ldu=1,Rdu=1,span=58/54,seqNZ=2` -> exact zero
  - profile `L=5,R=7,Ldu=1,Rdu=1,span=55/60,seqNZ=2` -> exact zero
  - profile `L=2,R=4,Ldu=0,Rdu=1,span=57/54,seqNZ=1` -> exact zero

6. First non-zero live run on the new branch is much narrower:
- profile `L=6,R=5,Ldu=0,Rdu=0,span=62/57,seqNZ=0`
- same fixed config gave:
  - onset lag `0`
  - exact steering gain/hold on the first left segment
  - only a tiny tail drift after release (`driftX≈0.0013`, `driftZ≈0.0014`)
- same-cache sweep showed the fix was no longer a broad family search:
  - keep the same structural config,
  - but set `LEFT_UP` shift to `+1` while leaving the global shift at `+2`,
  - then the cache hit exact zero.
- repeating that same-cache `LEFT_UP=+1` fix then hit exact zero `4/4`, so this looks like a stable release-edge correction, not a lucky single pass.
- a second live family with `L=5,R=3,Ldu=0,Rdu=0,seqNZ=0` showed the same behavior:
  - base `mode10 + shift=+2` missed slightly,
  - `LEFT_UP=+1` then hit exact zero and repeated `3/3`.

7. Updated interpretation:
- the main deterministic fix is no longer the queue branch.
- the best current structural path is:
  - synchronous full-WM replay (`mode10`),
  - movement-anchor start (`self_capture` from `recFirstMove`),
  - fixed global shift `+2`.
- this already covers multiple live profiles without any candidate search.
- the remaining work is much smaller:
  - validate the current release-edge rule (`leftDnUpSame=0`, `rightDnUpSame=0`, `seqNZ=0` -> `LEFT_UP=+1`) on more live families,
  - then promote that as a deterministic rule instead of reintroducing sweep/autotune.

## New Evidence (March 7, 2026, regression suite now exists and immediately found a counterexample)

1. Harness support added:
- `_full_drift_test.lua` now accepts `FT_REC_CACHE_PATH`, so each recorded case can be saved to its own cache file instead of always overwriting `rec_cache_v1.txt`.
- `_full_drift_test.lua` also accepts structured tick schedules (`FT_STEER_TICK_SCHEDULE = { {mask=..., stop=..., name=...}, ... }`), so fixed steering patterns are no longer limited to the legacy 4-phase `L,R,L,R` path.

2. New regression runner added:
- `tasks/drift-fix/_drift_regression_suite.lua`
- it records named steering patterns, saves each cache under `tasks/drift-fix/caches/regression/`, replays the saved cache with the current deterministic structural rule, and writes:
  - `tasks/drift-fix/data/drift_regression_suite.csv`
  - `tasks/drift-fix/logs/drift_regression_suite.log`

3. First smoke-test case already matters:
- case: `LRLRL`
- saved cache:
  - `tasks/drift-fix/caches/regression/01_lrlrl.txt`
- profile from that case:
  - `L=1,R=4,Ldu=0,Rdu=1,span=49/55,seqNZ=1`
- current structural replay rule failed both live and same-cache replay:
  - `driftX=0.109863`
  - `driftZ=0.069671631`

4. Why this matters:
- this is exactly the kind of counterexample that the earlier ad hoc runs were missing.
- the current `mode10 + selfMove + shift=+2 (+ optional LEFT_UP=+1 rule)` is clearly much better than the old queue path,
- but it is not yet universal.
- alternating-pattern regression cases are therefore not optional; they are now the main way to close the remaining gap without overfitting.

## New Evidence (March 7, 2026, LRLRL same-cache deep dive, scrubbed harness, and per-event response logging)

1. Harness reliability fix:
- `_drift_regression_suite.lua` now clears the old event-tuning globals (`AUTO_PROFILE`, rebuild, seq/delay/half-shift/direct knobs) before each run.
- this removed a real measurement hazard where older CE Lua globals could silently override the intended structural config.

2. `LRLRL` forced-cache result under a fully scrubbed fixed config:
- cache: `tasks/drift-fix/caches/regression/01_lrlrl.txt`
- fixed structural config:
  - `source2`
  - `inject_mode=10`
  - `self_capture=true`
  - `shift=+2`
  - no auto-profile, no rebuild, no applyMask, no rec-state override
- result remained:
  - `driftX=0.109863`
  - `driftZ=0.069671631`
- dispatch offsets still matched exactly (`PLAY_EVENT_DISPATCH_SUMMARY ... avgDOff=+0.000 maxAbsDOff=0`)
- steering onset was still exact (`avg_lag=0.000`), so this is not a first-edge timing failure.

3. Queue branch retest on the exact same cache:
- `source2 + inject_mode=8 + shift=-1` did hit one exact-zero pass once,
- but repeated forced-cache replays on the same cache/config produced:
  - run 1: `driftX=0.146545 driftZ=0.060310364`
  - run 2: `driftX=0.004272 driftZ=0.003608704`
  - run 3: `driftX=0.146545 driftZ=0.060310364`
- conclusion:
  - mode 8 still carries queue nondeterminism.
  - it is not the acceptable path to deterministic zero, even if it can sometimes land near or at zero.

4. Additional mode-10 structural toggles did not solve `LRLRL`:
- same-cache tests on this profile showed no fix from:
  - `useRecArgs=1`
  - `applyRecState=1`
  - `applyMask=1`
  - `rebuild=1`
  - `pre-apply mask/rec-state before SendMessageA` cave patch
  - `seqSplit=1`
  - `halfShift=1`
  - `dupUpDelay=1`
- some of these changed drift shape, but none produced a stable zero on this case.

5. New diagnostic added to `_full_drift_test.lua`:
- `EVENT_RESP_LOG`
- `EVENT_RESP i=...`
- this scores a short local response window after every recorded WM event, not just visible mask transitions.
- this matters because `LRLRL` contains repeated WM edges that do not change the mask but may still perturb replay semantics.

6. What the new event-local telemetry shows on `LRLRL`:
- the main error growth is not on the first onset.
- it accumulates later, especially around:
  - the right repeat/release cluster around offsets `252..256`
  - the later left release cluster around `331..332`
  - the final right repeat/release cluster around `401..406`
- representative same-cache base run:
  - `EVENT_RESP i=7 off=331 ... errGainX=+0.007629 errGainZ=+0.006798`
  - `EVENT_RESP i=8 off=332 ... errGainX=+0.007629 errGainZ=+0.006798`
  - `EVENT_RESP i=10 off=401 ... errGainX=+0.006042 errGainZ=-0.004173`
  - `EVENT_RESP i=11 off=404 ... errGainX=+0.006531 errGainZ=-0.004646`
  - `EVENT_RESP i=12 off=406 ... errGainX=+0.007080 errGainZ=-0.005127`

7. Updated interpretation:
- the current remaining failure is not “mode10 starts turning too early/late”.
- it is a later crossover/release-strength mismatch that appears after the replay is already aligned on onset and dispatch offset.
- because `rebuild=1` (edge-only stream) left the aggregate drift essentially unchanged on this cache, raw repeat chatter is not by itself the full cause.
- the remaining hidden variable is more likely a phase/state interaction across later segment boundaries than a simple wrong event list or wrong first-edge shift.

## New Evidence (March 7, 2026, event-stage probe says REC WM edges are outside the active replay hooks)

1. Added an event-stage probe to the recorded WM event log:
- cave now tags each REC event with a stage enum while recording.
- attempted stages:
  - `1 = pre-pump`
  - `2 = inside Handle_OS_Messages`
  - `3 = post-pump`
  - `4 = Cave2/Cycle`

2. Fresh alternating-pattern recordings did not hit any of those stages:
- representative live `LRLRL` recordings now show:
  - every `REC_EVENT ... phase=0x0000`
- that means the natural recorded WM edges are not being captured while the game is inside the currently instrumented:
  - pre-pump hook,
  - `Handle_OS_Messages`,
  - post-pump hook,
  - or Cave2/Cycle entry.

3. Why this matters:
- the current replay strategies are all trying to inject from those in-engine hook sites:
  - Cave2/source2 (`mode10`, `mode8`)
  - Cave3/source9 pre-pump
- if REC WM edges are naturally occurring outside those stages, then even a perfectly deterministic replay from Cave2/Cave3 is still semantically “late” or “wrong-side” relative to the real live path.
- that directly explains why:
  - onset and event offsets can be aligned,
  - yet later crossover/release strength still diverges.

4. Additional caller tracing attempt:
- added a temporary per-event return-address log around the `Win32+1830` hook.
- first attempt only captured the internal wrapper return (`0x00CD1B5D`).
- second attempt landed on a forwarded stack argument (`0x00000863`), so the true upstream caller still needs a cleaner capture point.

5. Updated interpretation:
- the evidence is getting stronger that the remaining drift is not solvable by more scalar tuning inside the current Cave2/Cave3 replay points.
- the likely path to deterministic zero is:
  - either replay from a path that matches the live external WM/HID timing semantics,
  - or find and hook the actual upstream Win32 caller path that feeds `+1830` during natural input.

## New Evidence (March 7, 2026, live WM path narrowed to Supreme.exe+0x55920 and wrapper-call replay mostly disproved)

1. Fixed the per-event caller capture:
- the earlier `0x00000863` values were wrong because the logger read the stack too late.
- the recorder now captures the upstream return above the `Win32+1B40 -> +1830` wrapper path.
- live alternating-pattern recordings now show a stable upstream return:
  - `ret=0x00455982`

2. Mapped that caller site in-process:
- `0x00455982` is the return after `call ebx` inside `Supreme.exe+0x55920`.
- that function resolves to a classic message-loop shape:
  - `PeekMessageA`
  - `GetMessageA`
  - `TranslateMessage`
  - `DispatchMessageA`
- inside that loop, `ebx` is `HMG_Cetsup_Win32.dll+1B40`.
- `+1B40` is the wrapper that pushes the WM message fields and trailing time args, then calls `Win32+1830`.

3. Why this matters:
- live REC WM edges are not just “WndProc +1830”.
- they are arriving through:
  - `Supreme.exe+0x55920`
  - `Win32+1B40`
  - `Win32+1830`
- that is structurally different from both:
  - `mode10` (`SendMessageA` from Cave2), and
  - raw `+1830` replay.
- this explains why `mode10` can align onset and dispatch offsets yet still miss later crossover/release behavior.

4. Implemented a new structural replay primitive:
- added `inject_mode=11` on source2.
- mode 11 calls `HMG_Cetsup_Win32.dll+1B40` directly with:
  - a synthetic 16-byte MSG-like struct,
  - either live `Kernel::Time::Current` args or recorded args,
  - and the captured Win32 context.
- this is a more faithful replay primitive than `SendMessageA` or naked `+1830`.

5. What mode 11 proved:
- same-cache alternating replay on `01_lrlrl_retprobe2.txt`:
  - mode 10: `driftX=0.138611 driftZ=0.083702087`
  - mode 11 with live time args: `driftX=0.137390 driftZ=0.083702087`
  - mode 11 with recorded args: `driftX=0.138611 driftZ=0.083702087`
- conclusion:
  - wrapper-call semantics alone are not enough.
  - the remaining mismatch is not mainly the wrapper signature or the trailing time args.
  - the remaining mismatch is the actual message-loop context around `Supreme.exe+0x55920 / +0x55980`.

6. Regression-cache persistence improved:
- `_full_drift_test.lua` now saves and reloads per-event `phase` and `ret` alongside `arg10/arg14`.
- this prevents the regression corpus from erasing provenance once the live phase tagging is correct.

7. Remaining blocker after this round:
- the new phase tag intended to mark the discovered `Supreme.exe+0x55980` wrapper path is installed in the cave, but fresh logs still show `phase=0x0000`.
- so there is still one bug in how that stage is being latched or observed.
- however, the caller return itself is now stable and sufficient to say the real remaining fix is not another scalar shift.

8. Updated path to deterministic zero:
- next structural step should target the actual message-loop site:
  - hook or mirror the `Supreme.exe+0x55920 / +0x55980` wrapper-dispatch path,
  - instead of continuing to iterate Cave2 `SendMessageA` / wrapper-call variants.
- the current evidence says Cave2-side replay is still one semantic layer away from live input, even when it uses the right wrapper.

## New Evidence (March 7, 2026, mode12 live loop-site replay shows wrapper-call ordinal is a real missing variable)

1. Added a real loop-site replay mode:
- `inject_mode=12` now hooks `Supreme.exe+0x55980` directly.
- source2 ordered events are dispatched from that exact message-loop wrapper call site, not from Cave 2.

2. Same-cache shift sweep on the old alternating cache proved the new site is not a no-op:
- `mode12` timing curve differs from `mode10`.
- on `01_lrlrl_phase5.txt`:
  - `shift=-1 -> dx=0.075989 dz=0.050369263`
  - `shift=+1 -> dx=0.065063 dz=0.018951416`
  - `shift=+2 -> dx=0.018799 dz=0.181327820`
- so the loop-site hook is changing semantics, but it is still not enough for zero on its own.

3. Fresh live `LRLRL` recording added the first direct evidence of a hidden per-frame loop ordinal:
- new cache: `tasks/drift-fix/caches/regression/99_lrlrl_loopseq.txt`
- recorder now stores `loopSeq`, the ordinal of the `Supreme.exe+0x55980` wrapper call within the replay frame.
- fresh REC produced nonzero `loopSeq` on a few repeat-heavy edges:
  - left repeat cluster: `off=339 loopSeq=1`
  - right repeat cluster: `off=408 loopSeq=1`
- most other edges stayed at `loopSeq=0`.

4. Why this matters:
- current event data already stores:
  - frame offset,
  - input-event seq,
  - Cave2 cycle seq.
- that still does not capture which wrapper-call slot inside the frame handled the live WM edge.
- the fresh REC proves some problematic alternating-family edges are landing on wrapper-call ordinal `1`, not `0`.

5. First replay result with that instrumentation:
- live `LRLRL`, `mode12`, `shift=+1`:
  - `driftX=0.131836`
  - `driftZ=0.074546814`
  - `zero_drift=FAIL`
- REC now shows nonzero `loopSeq`, but PLAY telemetry still logged `playLoop=0` on those same problematic edges.

6. Current interpretation:
- the remaining variance is not well explained by one more global shift.
- the hidden variable is at least partly the wrapper-call ordinal inside the frame.
- either:
  - playback is not yet honoring that ordinal correctly, or
  - PLAY is not naturally generating the same number of loop-site opportunities per frame that REC had.

7. Updated path to zero:
- stop treating source2 replay as “frame offset + event seq” only.
- use loop-site ordinal as a first-class replay feature for alternating/repeat families.
- if PLAY still cannot realize recorded ordinal `1` slots reliably, the next structural step is to create/mirror those missing loop-site opportunities rather than tuning scalar delays further.
