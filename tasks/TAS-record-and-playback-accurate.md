# TAS Record/Playback Accuracy Notes

## Goal
Make TAS record/playback deterministic: identical input → identical output, zero drift.

## Current Status: PARTIALLY WORKING
- **Automated probes** (PostMessage-based input) achieve **zero drift** consistently.
- **Real keyboard** input sometimes shows drift — not yet reliably zero.
- The game simulation itself is **perfectly deterministic** once aligned and input-timed correctly.
- Root cause of remaining drift with real keyboard is under investigation.

## Current Code State
- Primary files:
  - `tasks/TAS-caves.asm` — x86 code caves (v0x26022324)
  - `tasks/TAS-ui.lua` — CE Lua UI (REC/STOP/PLAY/Dump)
  - `tasks/idle-left-probe.lua` — automated LEFT key test
  - `tasks/offset-probe.lua` — automated offset sweep test
- Cave version: `0x26022324`
- Key features:
  - `tasPlayCoords` buffer for playback-time coords (captured in cave, per frame)
  - Publish handshake: `tasState+0x3C` = play_coords_index
  - Dedup guards on both record (+0x40) and playback (+0x44) paths
  - Movement-detection alignment (self-capture mode via +0x48/+0x4C)
  - 1-frame input delay: reads `input[index-1]` to match pump→cycle timing
  - Method 22 (full WinMsg) injection via `HMG_Cetsup_Win32.dll+0x1830`

## Root Causes Found and Fixed

### 1. Countdown Jitter (fixed in v0x26022322)
The game's pre-start countdown varies by 1-3 frames between restarts. Recording
and playback start at different simulation frames, producing false drift even
with no input. **Fixed**: movement-detection alignment (self-capture mode) — the
playback cave captures Z from the same run and latches when Z first changes,
aligning record and playback to the same physical start frame.

### 2. Input Timing Off-By-One (fixed in v0x26022324)
During recording, the message pump runs BEFORE Supreme::Cycle. Key state changes
from WM_KEYDOWN/WM_KEYUP are processed by the pump, then Cave 2 reads the key
byte on the NEXT Supreme::Cycle call. During playback, Cave 2 runs at the START
of Supreme::Cycle and was applying input for the current frame — one frame too
early vs recording.

**Diagnosis**: Offset probe tested shifts of -2, -1, 0, +1, +2 on the input log.
Only offset +1 gave zero drift:
```
off=-2: mDrift=0.186  (drift)
off=-1: mDrift=0.129  (drift)
off=+0: mDrift=0.171  (drift)
off=+1: mDrift=0.000  *** ZERO ***
off=+2: mDrift=0.174  (drift)
```

**Fix**: Cave reads `tasState+0xFF+eax` instead of `tasState+0x100+eax`
(i.e., `input[index-1]`), with frame 0 getting mask 0 (no input).

## Verified Results (Automated Probes, Cave v0x26022324)

### No-Input Test
- `c=1002, fm=288, firstDrift=-1, maxDrift=0.000000000`
- **ZERO DRIFT** across 714 frames of actual snowboarding.

### Idle-Then-Left Test (1000 frames, LEFT at frame 700-760)
- `c=2330, fm=286, fi=701, downAt=701, upAt=760`
- `fDrift=-1, mDrift=0.000000000, preMax=0.000000000`
- **ZERO DRIFT** — no drift at any frame, including during and after input.

### Real Keyboard Tests
- Sometimes shows small drift (e.g. 0.000147 growing over time)
- Sometimes shows larger drift with complex multi-key input
- Not yet reliably zero — further investigation needed

## Open Issues / Next Steps

### Real keyboard vs PostMessage timing
PostMessage has a built-in 1-frame queue delay (message processed on next pump
cycle). Real keyboard WM_KEYDOWN is processed in the same pump cycle. The +1
offset perfectly compensates for PostMessage timing but may not be the right
correction for real keyboard. Possible causes:
- **Autorepeat**: Real keyboard holding generates repeated WM_KEYDOWN messages
  during recording. These aren't replayed — only the edge transitions are.
- **Multi-message ordering**: Pressing multiple keys simultaneously generates
  multiple WM messages. The order may differ between recording and playback.
- **Timing granularity**: Real keypress timing is not frame-aligned — a press
  can arrive mid-pump and be processed in the same cycle, while the +1 delay
  assumes next-cycle processing.

### Potential approaches
1. **Record the exact pump-frame where each key state change is observed** instead
   of sampling at Cycle entry — would give ground truth for when the game actually
   sees each key change.
2. **Test whether drift is consistent** with real keyboard (always the same pattern
   for the same physical input timing) vs random.
3. **Compare recorded input logs** between PostMessage probe and real keyboard to
   see where they differ.

## tasState Layout (Key Fields)
```
+0x00 DWORD mode              (0=off, 1=record, 2=playback)
+0x04 DWORD record_start_frame
+0x08 DWORD recorded_count
+0x0C DWORD playback_pos
+0x10 DWORD hwnd
+0x14 DWORD PostMessageA ptr
+0x18 DWORD prev_mask
+0x30 DWORD inject_mode       (2=full WinMsg)
+0x34 DWORD last_replay_frame
+0x38 DWORD play_start_frame  (FFFFFFFF=pending)
+0x3C DWORD play_coords_index (published by cave)
+0x40 DWORD last_rec_offset   (dedup guard)
+0x44 DWORD last_play_index   (dedup guard)
+0x48 DWORD anchor_z_bits     (FFFFFFFF=self-capture, 0=disabled)
+0x4C DWORD rec_first_move    (frame where Z first changes)
+0x50 DWORD debug bitmask
+0x58 DWORD pump_this_ptr     (saved by Cave 3)
+0x100 input log (1 byte/frame, bitmask)
```

## Input Bitmask Format
```
bit 0 = LEFT   (VK 0x25)
bit 1 = RIGHT  (VK 0x27)
bit 2 = UP     (VK 0x26)
bit 3 = DOWN   (VK 0x28)
bit 4 = JUMP   (VK 0xA2 LCTRL + VK 0x11 CTRL)
bit 5 = SHIFT  (VK 0x10 SHIFT + VK 0xA0 LSHIFT)
```

## Cave Hook Points
1. **Cave 1** — Replay Capture at `SG+0x9E8F0`: captures replay object pointer
2. **Cave 1B** — WinMsg Context at `Win32+0x1830`: captures full message-call context
3. **Cave 2** — TAS Record/State at `SG+0x13FE40`: recording + playback + coord capture
4. **Cave 3** — Pump Hook at `Kernel+0x4EF4`: captures pump `this` pointer

## Bugs Found and Fixed
- **CE autoAssembler `@f` resolution bug**: Anonymous `@@:` forward references (`@f`)
  can resolve to wrong targets when named labels intervene. Use explicit named labels.
- **Cross-run float comparison failure**: Anchor Z from recording doesn't match
  playback's initial Z. Fixed by self-capture mode (capture Z from same run).
- **Probe setup error**: Sending F5 restart before timer started caused recording
  and playback to start at completely different course positions.
- **Input off-by-one**: Playback applied input 1 frame too early. Fixed by reading
  `input[index-1]` instead of `input[index]`.
- **Lua timeout in probes**: `sleep()` and `executeCodeEx` in timer callbacks block
  the Lua main thread. Fixed by using timer-based state machines with queued sends.
- **UI crash on reload**: `installCavesFromFile()` fails on already-installed caves.
  Fixed by checking `tasCaveVersion` symbol before install.
- **Event queue flush was wrong approach**: `HMG_Kernel.dll+3040` needs a pushed
  argument (`ret 0004`) and is the wrong function anyway. Removed entirely — the
  +1 input delay is the correct fix.
