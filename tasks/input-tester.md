# Input Tester Notes

## Purpose
Define reproducible TAS validation cases for multi-key input stability and drift detection.

`22` stays the primary deterministic path (full WinMsg).  
`22P` is a deliberate jitter-stress path (PostMessageW) to expose timing variance.

## Test IDs

`22`:
- Playback path: full WinMsg (`inject_mode=2`)
- Expected: deterministic, no drift when setup is stable

`22P`:
- Tester method id: `post_w_frame_window_left`
- Playback path: PostMessageW queue (queued WM path, jitter probe)
- Expected: possible edge jitter; use as stress/regression signal, not as production path

Related PostMessageW combo probes:
- `post_w_frame_window_shift_left` (`22PShiftL`)
- `post_w_frame_window_jump_left` (`22PJumpL`)

## 22P Procedure (Record -> Play -> Verify)

1. Load `tasks/TAS-ui.lua` in CE and attach to game.
2. Start race, click `REC`, perform target input sequence (include heavy multi-key changes), click `STOP`.
3. Set PostMessageW playback mode before `PLAY`:
   - `writeInteger(tasState + 0x30, 1)`  -- PostMessage mode
   - `writeInteger(tasState + 0x14, getAddress("user32.PostMessageW"))`
4. Click `PLAY` to replay recorded input log from frame 0.
5. Click `Dump` and capture:
   - `Recording: <count> frames`
   - `Drift: firstDrift=<frame> maxDrift=<value> at frame <frame>`
   - transition list and sampled frame rows
6. Pass/fail:
   - Strict pass: `firstDrift=-1` and `maxDrift=0.000000000`
   - Jitter detected: any non-zero drift or unstable first-drift frame across repeated runs

## Repeatability Check

Run the same `22P` recording/playback at least 3 times on identical setup:
- Compare `firstDrift` frame across runs
- Compare `maxDrift`
- Compare drift onset around first input edges

If onset frame moves between runs, classify as queue-timing jitter.

## Why Keep 22P

- It intentionally exercises message-queue timing sensitivity.
- It helps separate:
  - deterministic playback bugs (fail in `22`)
  - queue jitter sensitivity (fail only in `22P`)
