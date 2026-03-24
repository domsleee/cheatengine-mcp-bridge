# Zero-Drift TAS Solution

## What This Document Covers

A precise description of how the final zero-drift TAS pipeline works: how inputs are captured during recording, how they are replayed, how synchronization is achieved, and why drift is eliminated.

## The Problem

Supreme Snowboarding processes input through multiple subsystems: a DirectInput buffer, an observer notification chain (BB3B10), and action state flags. During recording, all three are naturally populated by real keyboard input flowing through the OS and DirectInput. During playback, if any of these subsystems is not driven identically, the game's physics diverge — producing "drift" between the recorded and replayed rider positions.

Previous approaches that only wrote the DirectInput buffer during playback achieved steering but accumulated ~41 units of positional drift during turns. The drift came from the missing BB3B10 observer notifications.

## Architecture

### Build Configuration (Proven Zero-Drift)

| Parameter | Value | Purpose |
|-----------|-------|---------|
| `inject_mode` | 6 | Cave 2 mode: sample DI buffer (REC) / write buffer + call BB3B10 (PLAY) |
| `force_fixed_tick` | 0 | No forced tick count — game runs at natural framerate |
| `force_direct` | 2 | PLAY calls BB3B10 directly on input transitions |
| `input_source` | 0 | Cave 2 samples DI buffer directly (not self-captured events) |
| `self_capture` | false | Disables internal event capture; enables arm-wait gate |
| `use_rec_msg_args` | 1 | Set by harness defaults but **no-op for mode 6** (only affects WM/event replay branches) |

### Input Device

Recording uses a Raspberry Pi Pico 2 (RP2350) configured as a USB HID keyboard. The Pico receives input bitmasks over a serial port (COM7) and emits real USB keystrokes.

This is essential: Cheat Engine's `keyDown`/`keyUp` injects synthetic messages that set `GetAsyncKeyState` but do NOT populate the DirectInput buffer. This creates an asymmetry — REC sees keys through a different path than PLAY — causing ~5 units of drift even with identical caves. The Pico HID goes through the real USB → DirectInput pipeline, making REC input symmetric with PLAY injection.

### Cave System

Five assembly caves are injected into the running game via Cheat Engine auto-assembler:

**Cave 1C** — Hooks `HMG_Cetsup_Win32.dll+3940/+3980` (the key handler dispatch sites).
- During PLAY (mode=2): blocks external handler calls. Only Cave 2's direct BB3B10 calls are allowed.
- This prevents double-firing: without blocking, both the real message pump and Cave 2 would call BB3B10.

**Cave 2** — Hooks `Supreme::Cycle` (the per-frame game update at `SG+0x13FE40`).
- During REC: reads the DirectInput buffer at `[SG+1D5450]+530+30` (256 bytes indexed by game key codes). Records a 6-bit mask per frame: bit0=LEFT, bit1=RIGHT, bit2=UP, bit3=DOWN, bit4=JUMP, bit5=SHIFT. Also records player coordinates.
- During PLAY (`force_direct=2`): reads the recorded mask for the current frame. Writes the DirectInput buffer bytes. Sets byte flags on the keyboard/input object (`+455/+456/+457/+458` for arrows, `+440/+441` for Shift/Jump). On mask transitions (key press or release), calls BB3B10 directly: `BB3B10(keyboard+0x18, keyIndex, pressed, 0, 0x588)`.

**Cave 3** — Hooks `Handle_OS_Messages`. Pre-pump/post-pump diagnostics.

**Cave 5** — Fixed tick count override (optional, not required for zero drift).

**Cave 1D** — BB3B10 observer gate at `+3B10`.
- During REC (mode 6): **blocks** the natural `+1830 → +3940 → BB3B10` chain. Cave 2 re-issues BB3B10 on input transitions with `cave2_injecting=1`, which Cave 1D passes through. This ensures BB3B10 fires from Cave 2 in both REC and PLAY, achieving timing symmetry.
- During PLAY: Cave 1C already blocks the dispatch sites; Cave 1D provides a second gate at BB3B10 itself.

### Key Addresses

| Address | Description |
|---------|-------------|
| `[SG+1D5450]+530` | Keyboard object base |
| `[SG+1D5450]+530+30` | DirectInput buffer (256 bytes, indexed by game key code) |
| `keyboard+455/456/457/458` | Byte input flags: LEFT/RIGHT/UP/DOWN (mode 6) |
| `keyboard+440/441` | Byte input flags: Shift/Jump (mode 6) |
| `BB3B10` | Observer notification function |
| `[SG+0x9AD8]` | VK → keyIndex lookup table (4 bytes/entry) |

### Key Index Mapping

| Key | VK Code | Game KeyIndex | Bitmask Bit |
|-----|---------|---------------|-------------|
| LEFT | — | 0x3A | bit 0 |
| RIGHT | — | 0x3B | bit 1 |
| UP | — | 0x38 | bit 2 |
| DOWN | — | 0x39 | bit 3 |
| JUMP (CTRL) | 0x11 | 0x27 | bit 4 |
| SHIFT | 0x10 | 0x24 | bit 5 |

## How Synchronization Works

### Frame Sequence

Each game frame executes in this order:

1. `Handle_OS_Messages` — processes Windows message queue (Cave 3 hooks here)
2. `Poll_Controllers` — reads DirectInput state
3. `Supreme::Cycle` — game update (Cave 2 hooks here)

### Recording Flow

1. Game is focused. Pico HID sends a real USB keystroke.
2. Windows delivers it through the normal input pipeline → DirectInput updates the buffer.
3. The message would normally flow through `+1830 → +3940 → BB3B10`, but Cave 1D blocks this natural chain during REC mode 6.
4. Cave 2 fires during `Supreme::Cycle`. It reads the DI buffer and records the 6-bit mask + player XYZ coordinates for this frame. On input transitions, Cave 2 calls BB3B10 directly (with `cave2_injecting=1`), mirroring the PLAY path for timing symmetry.

### Playback Flow

1. Cave 2 fires during `Supreme::Cycle`. It reads the recorded mask for frame N.
2. Cave 2 writes the DI buffer bytes to match the recorded state.
3. Cave 2 sets the byte input flags on the keyboard object.
4. Cave 2 compares the current mask with the previous frame's mask. For each bit that changed:
   - If a key was pressed: calls `BB3B10(keyboard+0x18, keyIndex, 1, 0, 0x588)`
   - If a key was released: calls `BB3B10(keyboard+0x18, keyIndex, 0, 0, 0x588)`
5. Cave 1C blocks any external handler calls during PLAY, so BB3B10 only fires from Cave 2.

### Arm-Wait Gate

When `self_capture=false`, an arm-wait synchronization gate ensures that PLAY starts on exactly the same frame relative to the F5 restart as REC did. The harness waits for a specific frame counter value before arming playback, achieving frame-perfect alignment between the recorded and replayed sequences.

## Why This Achieves Zero Drift

Three conditions must hold for zero drift:

1. **Input path parity**: REC and PLAY must drive the same game subsystems. In both modes, Cave 2 writes the DI buffer, sets byte input flags on the keyboard object, and calls BB3B10 on transitions — driving the same three subsystems at the same point in the frame.

2. **Timing parity**: Both REC and PLAY issue BB3B10 calls from the same point in the frame sequence — inside `Supreme::Cycle`, via Cave 2. During REC, Cave 1D blocks the natural `+3940 → BB3B10` chain so that BB3B10 only fires from Cave 2's explicit calls on input transitions. During PLAY, Cave 1C blocks external dispatch and Cave 2 calls BB3B10 directly. The result: BB3B10 fires from Cave 2 in both modes, at the same timing, with the same number of calls per transition.

3. **Frame alignment**: The arm-wait gate ensures PLAY starts at the exact same frame offset as REC. Since the game's tick computation is deterministic at a given framerate, and `force_fixed_tick=0` works because the game naturally produces consistent tick counts, the physics timeline aligns perfectly.

## Validation Results

### Final Acceptance Test (SSB-26)

- 2,776 frames recorded and replayed
- 15 steering transitions (left/right with direction changes)
- **maxDriftX = 0.000000**, **maxDriftZ = 0.000000000**
- Verdict: `steering=PASS`, `replay_steered=PASS`, `zero_drift=PASS`

### Earlier Milestones

| Build | Config | Result |
|-------|--------|--------|
| v0x26031601 | mode6/fft=2/no-steer | Zero drift (straight line only) |
| v0x26031610 | mode6/fft=2/steer | maxDrift=2.227 (BB3B10 timing offset) |
| v0x26031621 | mode6/fft=0/steer/arm-wait | Zero drift with steering (Cave 1D gate) |
| TAS-UI verified | mode6/fft=0/force_direct=2 | Zero drift via UI buttons (SSB-26) |

## Files

| File | Role |
|------|------|
| `tasks/TAS-caves.asm` | Assembly caves (inject, capture, replay, BB3B10 calls) |
| `tasks/TAS-ui.lua` | CE Lua UI — installs caves, provides REC/PLAY buttons |
| `tasks/pico/code.py` | Pico 2 firmware — USB HID keyboard emulation |
| `tasks/pico/serial.lua` | CE Lua serial interface to Pico |
| `tasks/drift-fix/_full_drift_test.lua` | Automated 3-phase test harness |
| `tasks/drift-fix/_drift_regression_suite.lua` | Regression test runner |
| `tasks/drift-fix/docs/acceptance_criteria.md` | Success contract |
| `tasks/drift-fix/docs/tas_state_map.md` | tasState memory map |
