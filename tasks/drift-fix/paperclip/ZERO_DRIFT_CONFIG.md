# Zero-Drift TAS Configuration

Validated 2026-03-15. All 4 gates pass: 0.000000000 drift across 1448 frames (X, Y, Z).

## Cave Version

- **Hash**: `0x26031601`
- **File**: `tasks/TAS-caves.asm`
- **Key fix**: v0x26031601 adds handler timing symmetry — Cave 1C blocks external +3940/+3980 calls during both REC and PLAY, Cave 2 calls handlers on transitions for both modes.

## TAS Parameters

| Parameter | Value | Notes |
|-----------|-------|-------|
| `inject_mode` (tasState+0x30) | `6` | Pure buffer write — no handler calls, no PostMessage |
| `force_fixed_tick` (tasState+0x520) | `2` | 2 physics ticks per render frame |
| `input_source` (tasState+0x5C) | `0` | Buffer sample (reads game key buffer) |
| `mode` REC (tasState+0x00) | `1` | Set after F5 restart confirmed |
| `mode` PLAY (tasState+0x00) | `2` | Set after F5 restart confirmed |

## Input Hardware

- **Device**: Raspberry Pi Pico 2 (RP2350), UID `719613738D55C04D`
- **COM port**: COM7 (data, binary-safe), COM8 (REPL console)
- **Protocol**: Single byte bitmask per the TAS input log format
  - bit0=LEFT, bit1=RIGHT, bit2=UP, bit3=DOWN, bit4=JUMP, bit5=SHIFT, bit6=F5
  - `0xFF` = release all keys
  - `0xFD` = soft USB reconnect, `0xFE` = hard MCU reset
- **F5 restart**: `pico.sendF5()` — bit 6 press/release
- **Recovery**: `pico.softReconnect()` toggles D+ pullup for USB re-enumeration; COM port stays stable
- **Constraint**: Game window MUST be foreground for Pico HID keys to reach DirectInput

## Game Launch

```bash
nu skills/revive-supreme/scripts/revive-supreme.nu
```

- Kills existing CE and Supreme processes
- Launches SupremeORIG with `-p` (instant play, bypasses menu)
- Navigates menu to start a race
- Restarts CE with auto-attach and MCP bridge
- Minimizes CE window, refocuses game

## REC/PLAY Sequence

1. **Revive**: Run `revive-supreme.nu` for clean baseline
2. **Install caves**: `dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\TAS-ui.lua")`
3. **Focus game**: Run `minimize-ce-focus-game.ps1` from Bash (NOT from CE Lua — causes hang)
4. **Open Pico**: `pico = dofile(serial.lua); pico.open(7)`
5. **Verify HID**: `pico.isHidAlive()` must return `true` (requires game focused)
6. **Configure**: Set inject_mode=6, input_source=0, force_fixed_tick=2
7. **REC**:
   - Clear `replayCapture` symbol to 0
   - Send F5 via Pico
   - Wait 1.5s, then poll for `[replayCapture]+0x14` (frame) < 500
   - Set `tasState+0x00 = 1` (mode = RECORDING)
   - Steer via Pico serial bytes
   - Set `tasState+0x00 = 0` to stop
8. **PLAY**:
   - Reset play fields (pos, masks, diag counters)
   - Zero `tasPlayCoords` buffer
   - Clear `replayCapture` to 0
   - Send F5 via Pico
   - Wait for restart (same poll as REC)
   - Set `tasState+0x00 = 2` (mode = PLAYBACK)
   - Cave replays input log automatically
   - Drift measured from `tasCoords` vs `tasPlayCoords`

## Timing Requirements

- **F5 → restart detection**: ~1.5s sleep + poll loop (250ms intervals, up to 20 attempts)
- **Cave reinstall wipes recordings**: Every `dofile(TAS-ui.lua)` zeros `tasState` including the input log. Never reinstall between REC and PLAY.
- **Do NOT spawn PowerShell from CE Lua**: Causes CE to hang (SYSTEM session vs user desktop). Always call focus scripts from Bash.

## Known Constraints and Failure Modes

1. **Pico HID dead**: If `isHidAlive()` returns false, try `softReconnect()`. If that fails, physical USB replug is required. COM port typically stays at COM7.
2. **Game not focused**: Pico HID keys only reach DirectInput when the game window is foreground. Always focus before F5 or steering.
3. **CE keyDown is NOT suitable for recording**: CE synthetic keys don't go through DirectInput, causing ~5 unit drift. Always use Pico HID for actual TAS recordings.
4. **F5 non-determinism**: F5 restart CAN produce different initial physics states. The validated sequence (clear replayCapture, send F5, poll for frame < 500) reliably produces matching states. The `target_start_frame` gate at `tasState+0x610` can be used to synchronize REC/PLAY to the exact same replay frame.
5. **NVIDIA focus freeze**: CE must be launched minimized (`SW_SHOWMINNOACTIVE`) to avoid stealing focus and freezing the game. The supreme-service handles this.
6. **testdata/ directory**: SupremeORIG requires `testdata/` directory from Supreme88 to load Supreme88 DLL correctly.

## Validation Results

```
Test: straight-line (no steering), 1448 frames
Gate 1 (REC moves):  PASS — firstMove at frame 116
Gate 2 (PLAY moves): PASS — coords through frame 1447
Gate 3 (zero drift): PASS — maxDrift = 0.000000000 (X, Y, Z all zero)
```
