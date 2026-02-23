# TAS Record/Playback Accuracy Notes (Self-Contained)

## Goal
Make TAS record/playback input and drift measurement deterministic enough that:
- No-input replay shows zero drift.
- Input replay shows zero drift (input applied at correct frame).
- UI drift is trustworthy for debugging.

## Current Code State
- Primary files:
  - `tasks/TAS-caves.asm`
  - `tasks/TAS-ui.lua`
  - `tasks/TAS-playback-plan.md`
- Current cave version: `0x26022324`.
- Key cave features:
  - `tasPlayCoords` buffer for playback-time coords (captured in cave, per frame).
  - Publish handshake: `tasState+0x3C` = play_coords_index.
  - Dedup guards on both record (+0x40) and playback (+0x44) paths.
  - Movement-detection alignment for playback (self-capture mode via +0x48/+0x4C).
  - 1-frame input delay: reads `input[index-1]` to match recording timing.

## Root Causes (ALL RESOLVED)

### 1. Countdown Jitter (v0x26022322)
The game's pre-start countdown varies by 1-3 frames between restarts. This caused
recording and playback to start at different simulation frames, producing false drift
even with no input. Fixed by movement-detection alignment (self-capture mode).

### 2. Input Timing Off-By-One (v0x26022324)
During recording, the message pump runs BEFORE Supreme::Cycle. Key state changes
from WM_KEYDOWN/WM_KEYUP are processed by the pump, then Cave 2 reads the key byte
on the NEXT Supreme::Cycle call. During playback, Cave 2 runs at the START of
Supreme::Cycle and was applying input for the current frame, but the physics sees it
on the same tick — one frame too early vs recording.

**Diagnosis**: Offset probe tested shifts of -2, -1, 0, +1, +2 on the input log.
Only offset +1 gave zero drift:
```
off=-2: mDrift=0.186  (drift)
off=-1: mDrift=0.129  (drift)
off=+0: mDrift=0.171  (drift)
off=+1: mDrift=0.000  *** ZERO ***
off=+2: mDrift=0.174  (drift)
```

**Fix**: Cave reads `tasState+0xFF+eax` instead of `tasState+0x100+eax` (i.e., `input[index-1]`),
with frame 0 getting mask 0 (no input).

The game simulation itself is **perfectly deterministic** once aligned and input-timed correctly.

## Verified Results (Cave v0x26022324)

### No-Input Test (zero drift, from v0x26022322)
- `c=1002, fm=288, firstDrift=-1, maxDrift=0.000000000`
- **ZERO DRIFT** across 714 frames of actual snowboarding.

### Idle-Then-Left Test (1000 frames, LEFT at frame 700-760)
- `c=2330, fm=286, fi=701, downAt=701, upAt=760`
- `fDrift=-1, mDrift=0.000000000, preMax=0.000000000`
- **ZERO DRIFT** — no drift at any frame, including during and after input.
- Meets: `firstDrift == -1, maxDrift == 0`

## Acceptance Criteria (ALL MET)
- [x] No-input 1000-frame record/playback: `firstDrift == -1, maxDrift == 0`
- [x] Idle-then-left test: `firstDrift == -1, maxDrift == 0`
- [x] UI: drift display uses same-index comparison (no offset hack)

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
+0x58 DWORD pump_this_ptr     (saved by Cave 3 for future use)
+0x100 input log (1 byte/frame)
```

## Bugs Found and Fixed
- **CE autoAssembler `@f` resolution bug**: Anonymous `@@:` forward references (`@f`)
  can resolve to wrong targets when named labels intervene. Fixed by using explicit
  named labels (`tr_play_latch_done`) instead of `@f`/`@@:`.
- **Cross-run float comparison failure**: Anchor Z from recording doesn't match
  playback's initial Z due to subtle float differences between restarts. Fixed by
  self-capture mode (capture Z from same run).
- **Probe setup error**: Sending F5 restart before timer started caused recording
  and playback to start at completely different course positions. Fixed by sending
  F5 from within the timer's init state.
- **Input off-by-one**: Playback applied input 1 frame too early. During recording,
  the pump processes key messages before Supreme::Cycle, so the key state change
  affects the NEXT cycle. During playback from Cave 2 (at cycle entry), applying
  input for the current index made it take effect on the current tick — 1 frame early.
  Fixed by reading `input[index-1]` instead of `input[index]`.
