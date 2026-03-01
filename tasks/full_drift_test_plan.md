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
nu skills/revive-supreme.nu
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
