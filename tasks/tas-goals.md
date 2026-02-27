# TAS Goals

## Goals

1. Gameplay is not impacted by recording
   - Recording with real keyboard input — player steers normally
   - **Game tick rate must remain unchanged** — forcing fixed tick count violates this goal
2. Playback reproduces the recorded moves — player steers during playback
3. Zero drift between recording and playback coordinates

## Current Status (2026-02-28, v0x26022732)

### ACHIEVED: Goal 2 + Goal 3 — Verified steering with zero drift
- **Steering verified**: Baseline test compares steered vs straight trajectories. maxZdiff=2.9 → STEERING WORKS.
- **Zero drift**: maxDrift=0.000000000 across 3 playback trials (hardware Pico test).
- Both REC and PLAY write buffer+action_state+handler_calls from Cave 2 (symmetric).
- Handler calls (+3940/+3980) essential for steering — buffer+action_state alone don't work.
- Cave 1C blocks external WM handler calls, allows Cave 2 handler calls via cave2_injecting flag.

### VIOLATION: Goal 1 — Fixed tick rate
Cave 5 (`force_fixed_tick=1`) forces 2 ticks per render frame, changing the game's natural
variable tick behavior. This must be solved — the TAS needs to work with the game's native tick rate.

### What needs fixing
- Remove fixed tick rate dependency (Goal 1 violation)
- Fix UI crash when pressing REC button (possibly stale from mode 6 changes)

## Previous Status (2026-02-26, v0x26022602)

### What works
- **Synthetic test**: maxDrift=0.000000000 with source=1, inject_mode=2 (fullwm)
- **Recording with real hardware keyboard**: WM messages arrive (wmKeyHits>0), WM live mask correctly tracks key presses, input log populated, coordinates recorded, fullwm injection fires during recording (10 injections for 10 transitions)
- **DI buffer suppression**: Working correctly — buffer always zero during source=1 recording
- **Cave 1B feedback loop fix**: cave2_injecting flag prevents WM mask contamination during injection

### What doesn't work yet
- **Hardware playback drift**: 7.12 drift observed on real hardware REC/PLAY cycle
- **Root cause UPDATE**: All hardware tests in the v0x26022515 session were actually using `inject_mode=3` (DI bufwrite+direct) due to `TAS_BUFWRITE_PLAYBACK=true` being left on in `TAS-ui.lua`. That earlier conclusion was invalid.
- **Status UPDATE (2026-02-26)**: true hardware `inject_mode=2` with corrected `TAS_BUFWRITE_PLAYBACK=false` **was tested** and still shows non-zero drift (latest clean run: `maxDrift=0.589401304`).
- **New hardware failure (2026-02-26, true inject_mode=2 test)**:
  - Run metrics: `inj=2 src=1 count=1499 recFirstMove=296 firstInput=371 transitions=12 lastPlayIndex=1498`
  - Drift: `firstDrift=374`, `maxDrift=15.283770999` at frame `1498`
  - Playback path was confirmed fullwm: `fullwmEntries=12`, `nullFallbacks=0`, `directEntries=0`
  - Recording diagnostics showed WM path was inactive: `wmHits=0`, `eatHits=0`, `recFullwmInj=0`
  - Interpretation: source-1 "always suppress + always fullwm inject" REC logic broke real hardware parity when WM traffic is absent. Restored source-1 fallback behavior in `TAS-caves.asm` (no suppress/no forced inject when `wmKeyHits==0`).
- **Follow-up hardware run (2026-02-26, after source-1 fallback restore)**:
  - Valid run metrics: `inj=2 src=1 count=1544 recFirstMove=297 firstInput=125 transitions=18 lastPlayIndex=1543`
  - Drift: `firstDrift=382`, `maxDrift=0.589401304` at frame `1543`
  - Playback path still fullwm-only: `fullwmEntries=16`, `nullFallbacks=0`, `directEntries=0`
  - Recording still non-WM: `wmHits=0`, `recFullwmInj=0`
  - User note: prior huge drift run was affected by hitting an object, so that specific magnitude is not a clean comparison.
  - Conclusion: **overall approach still does not achieve goal #3 (zero drift) on hardware**. The REC path remains DI/native while PLAY path is fullwm injection, so core path asymmetry is unresolved.
- **Action-state experiment (source=8, inject_mode=5) is currently failing synthetic gates**:
  - Playback-only synthetic (`tasks/action5-synth.lua`) with direct action-state writes:
    - Initial run: `turns=0/4` (no steering response)
    - After adding per-transition `+4DC0` calls from mode 5: `turns=1/4` (still fails)
  - Conclusion: direct state writes plus naive `+4DC0` pulses do not yet reproduce the full native key-processing behavior.
- **Action-state helper-call experiment (v0x26022602) still fails**:
  - Replaced mode-5 transition notifier with key-specific internal helper calls observed under `+1830` (`+3CB0/+3D10/+3CE0`) for LEFT/RIGHT.
  - This variant caused a playback stall at first transition in synthetic (timeout at `playPos=352`) when all helper calls were chained.
  - Reduced variant (`+3CB0` only) avoided immediate hard-stall but still failed to produce reliable steering in synthetic.
  - Current conclusion: calling these helpers from Cave 2 context is not yet a safe/complete substitute for the native `+1830` path.

### Key diagnostic findings (v0x26022513-0x26022515)

1. **cave2_injecting=0 in Lua diagnostic is a RED HERRING** — the flag is transient (microseconds), a 1ms Lua timer can't observe it. Added persistent counter at +0xA8 to track actual injection count.

2. **Coordinate off-by-one fixed** — hw-diag-capture.lua was reading `count*12` instead of `(count-1)*12`, producing zero coordinates. Fixed in v0x26022513.

3. **Hardware diagnostic dump (v0x26022513)**:
   - 566 frames captured during real keyboard recording
   - `bufMask=0x00` every frame (DI suppression working)
   - `wmKeyHits=10`, `eatHits=10` (WM messages arriving and being eaten)
   - `wmMask` correctly reflects LEFT (0x01) and RIGHT (0x02) presses
   - `inpNonZero=131` (input log populated)
   - `coordsNonZero=565` (coordinates recorded correctly)
   - `maxFullwmInjections=10` (injection fires for every transition)

4. **Playback diagnostic (v0x26022514)**:
   - `fullwmEntries=52` — fullwm path IS entered during playback (not direct fallback)
   - `nullFallbacks=0` — tasMsgCap is never null
   - `directEntries=0` — direct path never used
   - BUT: player doesn't steer during playback despite fullwm calls executing

5. **The asymmetry**: During recording, real keyboard input goes through:
   `OS → message queue → PeekMessage → DispatchMessage → WndProc → Win32+1830 → dispatch (+3B10) → +3940/+3980 → physics state`
   During playback, Cave 2 calls:
   `Win32+1830 directly (bypassing message queue/dispatch) → Cave 1B intercepts → ...`
   The direct call might not update the full physics state because it skips the WndProc/dispatch chain.

## Architecture

### Cave layout
- **Cave 1** (SG+0x9E8F0): Replay capture — captures replay object pointer
- **Cave 1B** (Win32+0x1830): WM context capture — captures `this` pointer and args for fullwm replay
- **Cave 1C** (Win32+0x3940/+0x3980): Direct handler blocking — blocks external +3940/+3980 calls during REC/PLAY
- **Cave 2** (SG+0x13FE40): TAS record/state — recording + playback injection at Supreme::Cycle entry
- **Cave 3** (Kernel+0x497B): Pump hook — hooks Handle_OS_Messages call

### Input layers
- **Layer 1 (DI Buffer)**: Written by DI hardware polling and +3940/+3980 handlers
- **Layer 2 (Action State)**: Updated by +1830→+4DC0. Read by physics for steering.
- **Translate** (Win32_Driver::Translate): Runs between pump exit and Supreme::Cycle. Calls GetDeviceState (updates DI buffer) then +3940/+3980 for transitions.

### Recording path (source=1, v0x26022512+)
1. Cave 2 entry: sample DI buffer → suppress (zero tracked bytes)
2. Check wmKeyHits: if >0, use WM live mask as desired mask
3. Compute changed bits (desired XOR prev)
4. If changed: inject via fullwm (+1830 call with tasMsgCap context)
5. Record mask to input log, capture coordinates

### Playback path (inject_mode=2)
1. Cave 2 entry: read input log for current frame
2. Compute changed bits (desired XOR prev)
3. If changed: check tasMsgCap non-null → inject via fullwm (+1830 call)
4. Capture play coordinates for drift comparison

## Synthetic Test (hw-left-probe.lua)

### What it does
1. Sends F5 to restart game, waits for frame reset
2. Records ~900 frames with DI buffer writes simulating keyboard
3. Sends F5 again, waits for frame reset
4. Plays back recorded input via inject_mode=2 (fullwm)
5. Validates 4 gates:
   - **Gate 0**: 18 hardcoded Z reference coordinates (frames 50-900) — catches no-move/no-restart
   - **Gate 1**: transitions > 0, firstInput detected
   - **Gate 2**: All 4 steering windows produce matching X displacement
   - **Gate 3**: maxDrift == 0.000000000

### Why synthetic passes but hardware fails
The synthetic test uses PostMessage to deliver WM_KEYDOWN/UP to the game window. These messages go through the full `PeekMessage → DispatchMessage → WndProc → Win32+1830` chain during recording. During playback, Cave 2 calls Win32+1830 directly — but the PostMessage path during recording also resulted in Cave 1B capturing the Win32_Driver `this` pointer and context, which is reused for the direct call.

On real hardware, keyboard input arrives via DirectInput (DI buffer polling) in addition to the WM path. The DI buffer suppression zeros these, and Cave 2 injects via fullwm. But the fullwm direct call may not update the same internal state as the natural keyboard processing chain.

## How to verify

All 3 goals must pass synthetically before hardware testing.

### Synthetic gate
```lua
_G.__tasHwRecSource = 1
_G.__tasHwInjectMode = 2
dofile('tasks/hw-left-probe.lua')
-- Wait ~60s, check _G.__tasHwProbe.msg
```

### Hardware diagnostic capture
```lua
dofile('tasks/hw-diag-capture.lua')
-- REC in TAS UI, steer for ~10s, STOP
dofile('tasks/hw-diag-dump.lua')
```

### Full hardware test
1. Load TAS UI: `dofile('tasks/TAS-ui.lua')`
2. Click REC, steer for ~10s, click STOP
3. Click PLAY, wait for FINISHED
4. Check Max Drift in UI

### Fullwm/msgcap hardware probe (new)
```lua
dofile('tasks/hw-fullwm-msgcap-probe.lua')
-- Then run REC -> STOP -> PLAY in TAS UI.
-- Read _G.__hwFullwmProbe.msg
```
This confirms the run actually used `inject_mode=2`, reports playback `fullwmEntries/nullFallbacks`,
and flags possible stale `tasMsgCap` across the F5 boundary.

## Hardware Test with Pico 2 (inject_mode=7)

Uses a Raspberry Pi Pico 2 as a real USB HID keyboard. CE Lua sends the
recorded input log over serial to the Pico, which types real keystrokes.
The game receives genuine WM_KEYDOWN/WM_KEYUP through the normal Windows
input pipeline — true hardware-level verification.

### Setup (one-time)
- Pico 2 is flashed with CircuitPython 10.1.3 + adafruit_hid
- Firmware: `tasks/pico/code.py` (copied to CIRCUITPY drive)
- Boot config: `tasks/pico/boot.py` (enables binary-safe data serial port)
- Two COM ports appear: COM5 (REPL), **COM6** (data — use this one)

### Quick sanity test
```
uv run tasks/pico/test.py COM6
```
Click into Notepad during the 3-second countdown. You should see arrow
key cursor movement.

### TAS hardware playback
1. In `TAS-ui.lua`, set:
   ```lua
   local TAS_HW_HID_PLAYBACK = true
   local PICO_COM_PORT = 6
   ```
2. Load caves + UI: `dofile('tasks/TAS-ui.lua')`
3. Click **REC**, steer with your real keyboard, click **STOP**
4. Focus the game window
5. Click **PLAY** — the Pico types the recorded keys as real HID input
6. Check **Max Drift** in the UI

### How it works
- Cave 2 still advances the frame counter and captures coordinates
- Cave 2 does NOT inject anything (mode 7 skips injection)
- Cave 1C lets the Pico's real WM messages through (mode 7 passthrough)
- A 100Hz CE Lua timer watches `tasState+0x0C` (playback position)
- On each frame advance, it sends the input bitmask byte to the Pico over COM6
- The Pico translates the bitmask to HID key press/release within ~1ms

### Protocol
Single byte over serial = bitmask of keys to hold:
| Bit | Key | HID Keycode |
|-----|-----|-------------|
| 0 | LEFT | LEFT_ARROW |
| 1 | RIGHT | RIGHT_ARROW |
| 2 | UP | UP_ARROW |
| 3 | DOWN | DOWN_ARROW |
| 4 | CTRL (jump) | LEFT_CONTROL |
| 5 | SHIFT | LEFT_SHIFT |

`0xFF` = release all keys (safety command). 500ms timeout auto-releases.

### Files
- `tasks/pico/boot.py` — CDC data port config
- `tasks/pico/code.py` — Pico firmware (serial → HID translator)
- `tasks/pico/serial.lua` — CE Lua serial driver
- `tasks/pico/test.py` — standalone verification script

### Cave changes for mode 7
- `TAS-caves.asm` line ~783: `cmp [tasState+30], 7` / `je tr_done` — skip injection
- `TAS-caves.asm` Cave 1C (`tddBlock`/`tduBlock`): `cmp [tasState+30], 7` / `je pass` — let real HID keys through

## Build History (recent)

| Version | Changes | Status |
|---------|---------|--------|
| 0x26022602 | inject_mode=5 helper-call experiment (`+3CB0/+3D10/+3CE0`), diagnostics | Synthetic FAIL / unstable |
| 0x26022601 | inject_mode=5 action-state direct write experiment (source 8), action-state sampling | Synthetic FAIL |
| 0x26022515 | Anchor Z diagnostic, fullwm/direct entry counters | Current |
| 0x26022514 | Added play fullwm entries counter (+0xAC), msgcap null fallback counter (+0xB0) | Diagnostic |
| 0x26022513 | Added persistent fullwm inject counter (+0xA8), fixed coord off-by-one in diagnostic | Diagnostic |
| 0x26022512 | Cave 1B feedback loop fix (skip WM mask update when cave2_injecting=1) | Synthetic PASS |
| 0x26022511 | Source=1 always suppress DI + always inject via fullwm | Synthetic PASS |
| 0x26022510 | Cave 1C blocks +3940/+3980 during REC for source>=1 | Irrelevant (directDiag=0 on HW) |
| 0x26022507 | Crash safety: stale replay pointer fixes | Stable |

## Candidate Solutions — What Worked and What Didn't

### WORKS: 22P Synthetic (Cave 2 fullwm both sides)
- **inject_mode=2, source=0 (Lua writes +0x60 mask)**
- REC: Lua writes desired mask → Cave 2 injects via Win32+1830
- PLAY: Cave 2 reads input log → injects via Win32+1830
- **Result: maxDrift=0.000000000**
- Why it works: Perfectly symmetric — same code path, same timing (Cave 2 entry), same +1830 call context for both REC and PLAY.
- Limitation: Only proves cave symmetry, not real hardware input routing.

### WORKS (almost): Buffer sample REC + fullwm PLAY (inject_mode=2, source=1)
- REC: DI buffer sampling (natural keyboard) → Cave 2 records mask
- PLAY: Cave 2 reads input log → injects via Win32+1830
- **Result: maxDrift=~0.000038** (starts 2 frames after key release)
- Why it's close: Win32+1830 injection from Cave 2 correctly updates physics. Tiny drift from timing asymmetry — during REC, input arrives through the pump (PeekMessage→DispatchMessage→+1830), during PLAY it's called directly from Cave 2 (Supreme::Cycle entry).
- Status: **This was the last working baseline** (v0x26022403, git `da24006`).

### FAILED: Direct buffer byte writes (inject_mode=0, v0x26022404)
- PLAY: Write key states directly to DI buffer bytes
- **Result: Player doesn't move at all**
- Why it fails: Physics needs Win32+1830's full processing chain (updates internal direction/velocity state in the keyboard handler object), not just raw key buffer byte values. `playBufMismatch=0` confirmed writes stick, but physics ignores them.
- Lesson: **Buffer writes alone are never enough for playback.**

### FAILED: Pre-pump PostMessage (inject_mode=1, source=5, v0x26022405)
- PLAY: Cave 3 posts WM_KEYDOWN/UP via PostMessageA before pump runs → pump processes them through PeekMessage→DispatchMessage→WndProc→+1830
- **Result: maxDrift=11.935, diverges hard at frame 363**
- Why it fails: Direct PostMessageA test showed posted messages don't reach the same Win32+1830 path as natural keyboard events (`mask_after_down=0x0`). The game's hwnd or message routing differs from what we expected.
- Lesson: **PostMessage doesn't replicate real keyboard WM dispatch.**

### FAILED: Post-pump Cave 3 injection (v0x26022504)
- PLAY: Cave 3 injects AFTER pump runs (post-pump timing)
- **Result: maxDrift=0.585**
- Why it fails: Timing is better than some approaches but still asymmetric with recording path.

### FAILED: Source=6 buffer+inject parity (v0x2602240F-0x26022421)
- REC: Sample DI buffer → suppress → inject via +1830 (symmetric with PLAY)
- PLAY: Read input log → inject via +1830
- **Result on real hardware: Transitions=0, player can't steer during REC**
- Why it fails: Source 6 suppresses DI buffer and relies on Cave 2 parity injection, but in race context, no transitions are sampled. Real keyboard input is primarily DI-driven in race, and suppressing it kills steering.
- Lesson: **Cannot suppress DI buffer during real hardware recording — it's the primary input path.**

### FAILED: DI bufwrite + direct handlers (inject_mode=3, v0x26022509 plan)
- PLAY: Write key states to DI buffer + call +3940/+3980 direct handlers for transitions
- **Result: Player doesn't move during playback** (tested on real hardware, 7.12 drift)
- Why it fails: Same issue as pure buffer writes — the direct handlers (+3940/+3980) update the DI buffer but don't go through the full +1830 processing chain needed to update physics/action state.
- **IMPORTANT NOTE**: This was accidentally the mode used for ALL hardware tests in the v0x26022515 session due to `TAS_BUFWRITE_PLAYBACK=true` being left on in TAS-ui.lua. The "fullwm doesn't work on hardware" conclusion from that session was actually testing inject_mode=3, NOT inject_mode=2.

### FAILED: WM-source REC + WM-source PLAY (inject_mode=2, source=1 with wmKeyHits)
- REC: Uses WM live mask when wmKeyHits>0, injects via +1830
- PLAY: Same fullwm path
- Testing note: On real hardware, `wmKeyHits=10` during REC (WM messages DO arrive from real keyboard). But playback diagnostics (fullwmEntries=52, nullFallbacks=0) showed +1830 IS called during PLAY yet player doesn't steer.
- Historical note: this specific conclusion came from sessions that were accidentally running `inject_mode=3` due to the flag bug.

### TESTED: inject_mode=2 on real hardware (corrected flag)
- Hardware test with corrected flag confirmed true fullwm playback path (`fullwmEntries>0`, `nullFallbacks=0`, `directEntries=0`).
- Result remains non-zero drift on hardware (`maxDrift=0.589401304` on latest valid run).
- This path alone is insufficient for goal #3.

## What We Can Rule Out

1. **Pure buffer writes don't work** — physics needs +1830 processing, not just byte values
2. **PostMessage doesn't replicate real keyboard** — messages don't reach the same WM path
3. **Source=6 (suppress DI + parity inject) kills real keyboard recording** — DI is the primary input path in race context
4. **Cave 2 inject timing IS close enough** — 0.000038 drift with buffer sample REC proves the timing offset is tiny
5. **DI buffer suppression works** — confirmed bufMask=0x00 every frame during source=1 recording
6. **Cave injection counts ARE correct** — persistent counter at +0xA8 confirmed 10 injections for 10 transitions during real hardware recording

## Breakthrough Findings (2026-02-27)

### 1. NO DI KEYBOARD EXISTS
The `DI_Driver` device list is **empty** (start=0, end=0). `DI_Keyboard::Refresh_State` and `DI_Keyboard::Process_Buffered_Data` are **never called**. All keyboard input comes exclusively through WM_KEYDOWN/WM_KEYUP → Win32_Driver::Translate (+1830) → +3940/+3980.

### 2. tas-ui-deep.md "Buffer Offset Mismatch" Was WRONG
The jump table at +38D0 (Win32_Keyboard::State) handles **modifier key aliasing** (LShift→generic Shift, LCtrl→generic Ctrl), NOT arrow keys. Arrow keys (game codes 0x38-0x3B) always take the default path: `buffer[game_key_code]`. This is the **SAME offset** that +3940/+3980 write. There is NO mismatch.

### 3. Direct Buffer Writes DO Steer the Player
Live-tested on 2026-02-27 with player in race:
| Test (1s hold) | dX | Net vs Control |
|---|---|---|
| Control (no input) | +1.317 | 0 |
| buffer[0x3A]=1 (LEFT) | -0.019 | **-1.336** (turned left) |
| Control | +0.571 | 0 |
| buffer[0x3B]=1 (RIGHT) | +1.519 | **+0.948** (turned right) |

The previous "buffer writes don't work" conclusion was caused by using **wrong offsets** (DI scan codes 0xCB/0xCD instead of game key codes 0x3A/0x3B).

### 4. Dual-Threaded Architecture
- **Main thread**: message pump (PeekMessage → DispatchMessage → WndProc → +1830 → +3940 → buffer write + +3B10 notification)
- **Game thread**: `Supreme.exe+0x26570` calls DI_Poll (no-op) → Win32_Poll (joystick only, no-op) → Supreme::Cycle

### 5. Frame Sequence on Game Thread (verified at 0x00426570)
```asm
call [driver[0]->vtable+08]  ; DI_Driver::Poll_Controllers (empty, no-op)
call [driver[1]->vtable+08]  ; Win32_Driver::Poll_Controllers (joystick only, skips kbd/mouse)
call [0x46D530]              ; Supreme::Cycle (SG+0x13FE40)
```
Cave 2 hooks Supreme::Cycle entry. Nothing between Poll and Cycle touches the keyboard buffer.

### 6. +3B10 Notification Chain (Buffered_Listener)
+3940/+3980 call +3B10 after writing the buffer. +3B10 dispatches to 3 listeners:
- **Buffered_Listener** (queues Key_Events into ring buffer for game loop)
- **Key_Listener** (only handles ESC/0x48 and Backspace/0x33, ignores arrows)
- **Cheat_Listener** (cheat code detection, irrelevant)

A hardware data breakpoint on `buffer[0x3A]` showed **0 game-loop reads in 500ms** — the physics system reads the buffer directly via `State()`, NOT via the event queue. The Buffered_Listener may matter for edge-triggered actions (jump, menu) but not for continuous steering.

### 7. Previous Failures Explained
| Failed approach | Actual cause |
|---|---|
| "Buffer writes don't work" (inject_mode=0) | Wrong buffer offsets (DI scan codes, not game key codes) |
| "Layer 2 action state needed" | Nonexistent — there's only one buffer, one indexing scheme for arrows |
| "+4DC0 updates action state for keys" | Wrong — +4DC0 handles WM_ACTIVATE/WM_SETFOCUS focus events, not keyboard |
| "DI buffer suppression needed" | No DI keyboard exists, nothing to suppress |
| 0.589 drift with inject_mode=2 | Likely timing: main thread writes buffer via +3940 (during message pump), Cave 2 writes at Cycle entry |

## New Solution: Direct Buffer Write Playback (inject_mode=6)

### Why this should work
1. **Recording**: Cave 2 at Cycle entry reads `buffer[game_key]` bytes → records to input log
2. **Playback**: Cave 2 at Cycle entry writes `buffer[game_key]` bytes from input log
3. **Perfect symmetry**: Same code location, same timing, read vs write
4. No +1830, +3940, +3B10, PostMessage, or tasMsgCap needed
5. No DI buffer suppression needed (no DI keyboard exists)
6. Buffer writes persist (verified: no overwrite when key is not physically pressed)

### Implementation plan
1. Add `inject_mode=6` to TAS-caves.asm:
   - In `tr_play_apply`: for each tracked game key (0x38-0x3B for arrows, plus Ctrl/Shift/etc), write byte from input log to `buffer[game_key]`
   - Use the same key-to-game-code mapping that recording uses
2. During recording: sample `buffer[game_key]` bytes (same as current source=1 DI buffer sampling, but at correct offsets)
3. No Cave 1B/1C/3 changes needed — can disable all the WM/DI suppression/injection machinery
4. Synthetic test first, then hardware

### What about +3B10 (Buffered_Listener)?
For continuous steering (arrow keys), the buffer read alone works. For edge-triggered keys (jump=Ctrl, menu=ESC), the Buffered_Listener event queue MAY be needed. Test this by recording a run with jumps and checking if playback reproduces them with buffer writes alone. If not, add +3940/+3980 calls for transitions only.

### Risk assessment
- **Low risk**: Buffer writes are verified to steer on live hardware
- **Medium risk**: Edge-triggered keys (jump/sharp turn) may need +3B10 notification in addition to buffer write
- **Low risk**: Timing — Cave 2 is the only writer during playback, no race condition with main thread (no key is physically pressed)

## Next Steps

1. **Implement inject_mode=6** (direct buffer write at correct game-key offsets)
2. **Synthetic gate**: run hw-left-probe.lua with mode 6 — expect zero drift (symmetric read/write)
3. **Hardware test**: If synthetic passes, test with real keyboard
4. **Edge-trigger test**: Record a run with jumps (Ctrl), verify playback reproduces them
5. **If jumps fail**: Add +3940/+3980 calls for transition frames only (buffer write + notification)
6. **Multi-layer recording**: Record buffer state AND transition events, giving playback flexibility
