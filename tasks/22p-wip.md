# 22P WIP Findings (2026-02-24)

## Code State
- Updated `tasks/TAS-caves.asm`, `tasks/TAS-ui.lua`, and `tasks/input-tester.lua` for 22P event-mode recorder/playback.
- Cave version is now `0x26022402` (UI + cave aligned).
- Added event telemetry fields in `run22PRecordPlayMulti` (`eventCount`, `eventOverflowCount`, `playEventMissCount`, `firstEventDelta`, `edgeAttribution`).

## Bugs Found and Fixed

### Bug 1: EDX register clobbered in event playback (TAS-caves.asm)
- **Root cause**: In `tr_play_event_msg_ready`, the cave called `HMG_Cetsup_Win32.dll+1830` which clobbers EDX (caller-saved). EDX held the event struct pointer. After the call, `tr_play_event_update_mask` read `[edx+4]` and `[edx+5]` — garbage values, so bit mask and isDown flag were wrong.
- **Fix**: Save EDX to `tasState+0x7C` before the call, restore after. Applied to all three call paths (fullWM, direct key-down via +3940, direct key-up via +3980).
- **Impact**: maxDrift dropped from ~1500 to ~0.05-0.13. Play coords now populate correctly.

### Bug 2: Stale replay pointer after F5 restart (input-tester.lua)
- **Root cause**: After F5 restart, the game creates TWO replay objects in quick succession (~30ms apart). `waitForRestart` detected the first (intermediate) pointer change and returned immediately. `acquireContext` then grabbed the intermediate pointer, which became stale ~15ms later when the final pointer was allocated. All subsequent `readFrameCounter(ctx)` calls read from the stale pointer, getting stuck frame values.
- **Symptoms**: `recorded_count=0` (recording loop saw no frame changes), apparent "game hang" (game was fine, just reading wrong memory), `restart timeout` errors on consecutive runs.
- **Fix**: Added replay pointer stabilization after `waitForRestart` returns — waits until `replayCapture` is stable (same value for 150ms) before calling `acquireContext`. Applied to both recording and playback restart points.

### Bug 3: Timing asymmetry between recording and playback (TAS-caves.asm + input-tester.lua)
- **Root cause**: During recording, Lua injected input via `PostMessageW` → message queue → `Handle_OS_Messages` (PeekMessage/DispatchMessage loop) → `Win32+1830`. This happened BEFORE `Supreme::Cycle`. During playback, Cave 2 called `Win32+1830` directly at the START of `Supreme::Cycle`. The key state was thus updated at different points in the frame, causing ~0.05 drift.
- **Evidence**: Zero-input runs had 0 drift. Two consecutive playbacks from the same recording had 0 drift. Drift appeared only between recording and playback, starting 3 frames after first key press.
- **Fix**: Added record-time injection in Cave 2 (`tr_rec_inject`). When `rec_input_source >= 1`, Cave 2 reads the desired mask from `tasState+0x60` (written by Lua), computes changed bits vs `tasState+0x18`, and calls `Win32+1830` directly — same code path and timing as playback. On the Lua side, `run22PRecordPlayMulti` writes the desired mask to `tasState+0x60` each frame instead of using `emitMaskTransitionW` (PostMessageW).
- **Impact**: maxDrift dropped from ~0.05-0.13 to exactly **0.000000000**.

## 22P Runtime Results (Post-Fix, ZERO DRIFT)
- 12 consecutive runs at `400..500` (6 mask/mask + 6 event/event), all successful:
  - maxDrift: **0.000000000** on every single run
  - compared frames: 278-279 per run
  - eventCount: 4 (event mode), evMiss: 0, overflow: 0
  - Game remains alive and advancing after all runs
- No restart timeouts, no stale pointer issues, no game hangs.

## Operational Notes
- Updated `skills/revive-supreme.nu` to resolve `supreme.ps1` via script directory (`FILE_PWD` fallback), so it does not depend on caller working directory.
- `supreme.ps1` is not quick by design (process wait loops + explicit sleeps + menu navigation sequence), so expected runtime can be tens of seconds.
- After `revive-supreme.nu`, caves/symbols/Lua globals are all gone. Must re-install from scratch: allocate tasState/tasCoords/tasPlayCoords, autoAssemble TAS-caves.asm, load TAS-ui.lua and input-tester.lua.
