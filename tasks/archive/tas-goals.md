# TAS Goals

## Goals

1. Gameplay is not impacted by recording
   - Recording with real keyboard input — player steers normally
   - **Game tick rate must remain unchanged** — forcing fixed tick count violates this goal
   - We want good frame rates too.
2. Playback reproduces the recorded moves — player steers during playback
3. Zero drift between recording and playback coordinates

## Current Status (2026-02-28, v0x26022803)

### Goal 3: NOT PROVEN — Zero drift only on unsteered straight line
- maxDrift=0.000000000 across 3 playback trials — but this is meaningless
- **Baseline comparison shows steering has NO effect**: steered and unsteered
  trajectories are identical (travel=25.802 for both, maxZdiff=0.000000)
- So "zero drift" is just two identical straight lines matching perfectly
- **True Goal 3 requires zero drift on a steered run** — can't test until Goal 2 works

### Goal 2: NOT ACHIEVED — Steering doesn't work during recording OR playback
- Mode 6 input injection writes to the DI buffer but **does not steer the player**
- Pico HID keys ARE captured by GAKS (input log has nz=126, trans=8) but the
  player's trajectory is unchanged — the input is logged but never affects physics
- Buffer writes alone are insufficient — the +3940/+3980 handler calls are needed
- Handler calls trigger +3B10 (observer notification) which updates physics state
- Cave 1C blocks external handler calls during REC/PLAY (prevents double-firing)
- Cave 2 calls +3940/+3980 on transitions, but this still doesn't steer
- **Root cause unknown**: handler calls from Cave 2 context may not replicate the
  full native input chain (WndProc → +1830 → dispatch → +3940/+3980)

### Goal 1: VIOLATED — Fixed tick rate required
- Cave 5 forces 2 ticks per render frame, changing the game's natural variable tick behavior
- Without fixed ticks, tick count varies per frame → non-deterministic playback
- This must be solved for a true TAS

### What needs fixing (priority order)
1. **Steering during playback** — mode 6 buffer writes don't steer. Need to find the
   right combination of buffer writes + handler calls + action state updates that
   reproduces real keyboard steering
2. **Remove fixed tick rate dependency** — find a way to handle variable tick counts
3. **UI robustness** — REC/PLAY buttons now use Pico F5 with verification, but focus
   management between CE and the game remains fragile

## Architecture

### Game input chain (no DI keyboard exists)
All keyboard input flows through WM messages only:
```
OS → message queue → PeekMessage → DispatchMessage → WndProc
  → Win32_Driver::Translate (+1830)
  → +3940 (key down) / +3980 (key up)
  → buffer[game_key_code] write
  → +3B10 (observer notification → Buffered_Listener, Key_Listener, Cheat_Listener)
```

The DI_Driver device list is empty. DI_Keyboard::Refresh_State is never called.
All keyboard state comes from the Win32_Driver path above.

### Dual-threaded architecture
- **Main thread**: message pump (PeekMessage → DispatchMessage → WndProc → +1830 → +3940)
- **Game thread**: DI_Poll (no-op) → Win32_Poll (joystick only) → Supreme::Cycle (Cave 2)

### Key memory layout
- **Buffer**: `[SG+1D5450]+530+30` — 256 bytes, indexed by game key codes
- **Arrow keys**: UP=0x38, DOWN=0x39, LEFT=0x3A, RIGHT=0x3B
- **Action state dwords**: `[SG+1D5450]` + 0xC4(LEFT), 0xCC(RIGHT), 0xC8(UP), 0xD0(DOWN)
- **Action state bytes**: `[SG+1D5450]` + 0x455(LEFT), 0x457(RIGHT), 0x456(UP), 0x458(DOWN)
- **Player position**: `[player+0xF8]`=X, `+0xFC`=Y, `+0x100`=Z
- **Physics sub-object**: `[player+0x110]`, position at +0x3B4/3B8/3BC

### Cave layout
| Cave | Hook point | Purpose |
|------|-----------|---------|
| Cave 1 | SG+0x9E8F0 | Replay capture — stores replay object pointer |
| Cave 1C | Win32+0x3940/+0x3980 | Blocks external handler calls during REC/PLAY |
| Cave 2 | SG+0x13FE40 | TAS record/playback — Supreme::Cycle entry |
| Cave 3 | Kernel+0x497B | Pump hook — Handle_OS_Messages diagnostics |
| Cave 4 | SG+0x84B7B | Post-physics position lock (after physics writes player pos) |
| Cave 5 | SG+0x26584 | Fixed tick count override (forces 2 ticks/frame) |

### Recording path (mode 6, source 0)
1. Cave 2 entry: read `buffer[game_key]` for tracked keys via GetAsyncKeyState
2. Compute mask from GAKS state
3. Record mask to input log at `tasState+0x100+frame`
4. Capture player coordinates to `tasCoords+frame*12`

### Playback path (mode 6)
1. Cave 2 entry: read input log for current frame
2. Write `buffer[game_key]` bytes from input log
3. On transitions: write action_state dwords+bytes, call +3940/+3980 via cave2_injecting
4. Capture play coordinates to `tasPlayCoords+frame*12`

## Test Infrastructure

### Automated test: `_full_drift_test.lua`
- Uses Pico for F5 restart (real DirectInput, not keybd_event)
- Records 300 frames with Pico LEFT/RIGHT steering at START_FRAME=2000
- Records 300 frames with NO input (baseline comparison)
- Compares steered vs baseline trajectories (must differ if steering works)
- Plays back steered recording 3 times, checks drift
- Requires: game running, caves installed, Pico on COM6, game focused

### Baseline test: `_baseline_test.lua`
- Simpler steered vs straight comparison
- Same Pico F5 + focus management
- Also tests playback drift

### Pico HID spoofer
- Raspberry Pi Pico 2 on COM6 (data port, binary-safe)
- Protocol: single byte = bitmask. bit0=LEFT, bit1=RIGHT, bit2=UP, bit3=DOWN, bit4=JUMP, bit5=SHIFT, bit6=F5
- 0xFF = release all. 500ms timeout auto-releases.
- Game must be foreground for HID keys to reach DirectInput
- `focusGame()` uses PowerShell with Alt-key trick for SetForegroundWindow

### TAS UI functions
- `isGameAlive(timeout_ms)` — checks frame counter advances (default 3s for slow fps)
- `sendF5()` — Pico F5 with focus + verification (frame must drop below 500)
- `waitForRestart(callback)` — UI wrapper, shows failure reason on timeout
- `force_fixed_tick` managed: ON at REC/PLAY start, OFF at STOP/timeout/stall

## What Works and What Doesn't

### WORKS: Zero drift with mode 6 buffer write
- Symmetric read/write at Cave 2 (Supreme::Cycle entry)
- force_fixed_tick ensures deterministic tick count
- No handler calls needed for drift=0 (but steering doesn't work without them)

### DOESN'T WORK: Steering via mode 6 injection
- Buffer writes alone don't steer — confirmed by baseline test
- Adding +3940/+3980 handler calls via Cave 2 (with cave2_injecting flag) still doesn't steer
- Action state writes (+0xC4/+0xCC etc) added but no effect
- The handler calls from Cave 2 context may not replicate the full native chain

### DOESN'T WORK: keybd_event from CE
- Updates GetAsyncKeyState but NOT DirectInput
- F5 via keybd_event doesn't reach game (game polls DI for F5)
- Steering via keybd_event doesn't work either

### WORKS: Pico HID for F5 restart
- Real USB HID → DirectInput → game processes F5
- Requires game to be foreground window
- `sendF5()` verifies frame counter actually drops

## Historical Approaches (archived)

See `archive/` folder for old probes and investigation docs. Summary of what was tried:

| Approach | Result | Why |
|----------|--------|-----|
| Pure buffer writes (mode 0) | No steering | Originally used wrong offsets; correct offsets steer in live test but not in cave context |
| PostMessage WM_KEYDOWN (mode 1/8) | 11.9 drift | Posted messages don't reach Win32+1830 path |
| Fullwm +1830 call (mode 2) | 0.59 drift (hw) | Timing asymmetry: main thread during REC vs Cave 2 during PLAY |
| DI bufwrite + handlers (mode 3) | No steering | Same as mode 0 + handlers that don't fully replicate native chain |
| Action state direct write (mode 5) | No steering | +4DC0 handles focus events, not keyboard |
| Source 6 (suppress DI + parity) | No steering during REC | Suppressing DI kills steering (DI is primary path) |
| Pico HID playback (mode 7) | Unknown drift | Untested for drift (steering works since it's real HID) |

## Next Steps

1. **Investigate why Cave 2 handler calls don't steer** — the +3940/+3980 calls fire
   (confirmed by diagnostic counters) but the player doesn't respond. Compare the call
   context (registers, stack, this pointer) between a real +3940 call from the main thread
   vs Cave 2's call.
2. **Try mode 7 (Pico HID playback) for drift measurement** — this uses real HID keys
   during playback, so steering definitely works. Measure drift to see if it's zero
   with force_fixed_tick.
3. **Remove force_fixed_tick dependency** — investigate recording the tick count per frame
   and replaying with the same tick schedule.
