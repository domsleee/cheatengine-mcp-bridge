# TAS Input Deep Dive (from decompiled sources)

## Confirmed paths

1. `Thread::Handle_OS_Messages` is the standard message loop.
   - Source: `C:\Users\user\Desktop\OLD DESKTOP2\mysource\HMG_Kernel.dll.c:4978`
   - Behavior: `PeekMessageA -> TranslateMessage -> DispatchMessageA` loop.

2. `Supreme_Keyboard::State` is a wrapper over an underlying keyboard object at `this+0x530`.
   - Source: `C:\Users\user\Desktop\OLD DESKTOP2\mysource\Supreme_Game.c:124584`
   - It calls vtable `+0x14` on `[this+0x530]` and applies remap state from `this+0x30 + key*4`.
   - It can clear one-shot remap slots after match.

3. `FUN_100d0ba0` is edge-trigger logic (`just-pressed`) on top of the same state path.
   - Source: `C:\Users\user\Desktop\OLD DESKTOP2\mysource\Supreme_Game.c:124554`
   - Uses `this+0x430` as previous-state cache.

4. `FUN_100d0be0` writes the remap/override table entry at `this+0x30 + key*4`.
   - Source: `C:\Users\user\Desktop\OLD DESKTOP2\mysource\Supreme_Game.c:124572`

5. `FUN_100f3e50` (key remap routine) is called from `FUN_100f0ac0`.
   - Call site: `C:\Users\user\Desktop\OLD DESKTOP2\mysource\Supreme_Game.c:142639`
   - Function body: `C:\Users\user\Desktop\OLD DESKTOP2\mysource\Supreme_Game.c:144801`
   - It writes many remap entries via `FUN_100d0be0(...)`.
   - This aligns with "editor/control remap path", not necessarily normal gameplay steering path.

## What this means for reliable TAS playback

1. Queue-driven WM replay (`PostMessage`) can still introduce timing variance.
2. Direct WM handler calls may still be context-sensitive and fragile.
3. State-boundary forcing alone is not sufficient in current tests:
   - `state_hook_force`, `raw_state_force`, and `raw_frame_window_left` were baseline-equivalent
   - They did not produce steering movement despite deterministic no-input baselines
4. Steering still requires the event path (`WM -> 0x3940/0x3980 -> 0x3B10 listeners`), so we must stabilize that path instead of bypassing it with buffer/state only.

## Immediate test strategy

Use `tasks/input-tester.lua` (new deep-dive harness) to get hard data:

1. Run baseline (`no input`) and verify expected near-zero movement delta.
2. Run all methods with frame-synced timing.
3. Compare:
   - `bufGame` / `bufVK` observed pressed frames
   - call errors
   - movement delta (`dist`)
4. Methods that produce movement without call errors and stable repeated results are candidates.

## Next implementation candidate

Stabilize the event path timing (not state-path forcing):

1. Inject key transitions in deterministic order inside the game message-pump context.
2. Emit edge-only transitions (`down` once, `up` once), avoid per-frame repeats.
3. Keep `0x3940/0x3980` as the integration point to preserve listener behavior.
4. Use in-hook frame-stamped telemetry to verify `down/up` processing frames are stable across repeated runs.

## Update 2026-02-22 (implemented in tester)

- `tasks/input-tester.lua` now includes `raw_frame_window_left`:
  - Arms a replay-frame window and forces LEFT at the state boundary (not WM queue).
  - Uses restart-safe replay storage resolution (`inputLabReplayCapture` only when its hook is actually active; otherwise falls back to `replayCapture`/decoded storage).
- Added compare helpers for exact frame ranges (`compareWindow`) in two-run tests.
- Added in-hook frame tracing helpers in raw-state path to reduce CE polling mismatch artifacts.
- Current validation blocker in this session:
  - replay/global frame is static (`12`), so deterministic A/B runs cannot be completed until gameplay ticks are advancing again.

## Update 2026-02-23 (WM edge telemetry)

- `tasks/input-tester.lua` now includes WM handler edge tracing at:
  - `HMG_Cetsup_Win32.dll+0x3940` (keydown)
  - `HMG_Cetsup_Win32.dll+0x3980` (keyup)
- Trace records per event: frame, tick, kind (`down/up`), VK, scan, lParam.
- Frame source is replay-frame storage when available (fallback to global tick).

Measured repeated-pair examples (`500..600` hold window):

- `post_once`:
  - WM edges varied run-to-run (`down: 502/501`, `up: 657/654`)
  - Drift onset near press edge (`firstPos ~504-505`)
- `post_repeat`:
  - WM edges varied (`down: 498/502`, `up: 637/641`)
  - Drift could align to press or release depending on pair
- `wm_full_repeat`:
  - Press edge often stable (`down: 501/501`), release edge varied (`up: 628/638`)
  - Drift in some pairs aligned to release side

Key conclusion:

- Drift is already present at WM-handler edge timing in repeated runs.
- The main lever is reducing handler-edge timing variance (event count/order/context), not raw state-buffer forcing.

## Update 2026-02-23 (hook viability check)

- Added hook-entry counters in `tasks/input-tester.lua` to verify whether candidate in-thread injectors actually execute during runs.
- Result:
  - `pump_hook_wm` and `pump_frame_window_wm` reported `pumpEntries=0` in runs where drift metrics were collected.
  - This means `HMG_Kernel.dll+0x4EF4` hook path was not executing in the active race loop context for those runs.
- Action taken:
  - Fixed WM trace keyup kind encoding (`kind=2` for `+0x3980`) so edge attribution is correct.
  - Added a new candidate method: `raw_wm_frame_window_left` (`21`) which injects WM down/up edges from the raw-state hook path (`HMG_Cetsup_Win32.dll+0x38D0`) using replay-frame window gating.
  - Added `rawWmEntryCount` telemetry to prove whether this path executes.
- Current blocker in this session:
  - Replay frame stopped advancing (`frame` and global tick static), so full deterministic A/B validation of method `21` could not be completed before CE became unresponsive.

## Update 2026-02-23 (full WM frame-window candidate)

- Added tester method `22` in `tasks/input-tester.lua`:
  - `raw_wm_full_frame_window_left`
  - Frame-gated LEFT down/up edges still come from the raw-state frame gate,
    but edge injection now prefers the **full WinMsg handler** path:
    `HMG_Cetsup_Win32.dll+0x1830` (with captured context from `tasMsgCap`).
  - Fallback remains direct `0x3940/0x3980` if full-path context is unavailable.
- Added telemetry:
  - `rawWmEntries/path` where path values are:
    - `0` none,
    - `1` direct `3940/3980`,
    - `2` full WM keydown (`+1830`),
    - `3` full WM keyup (`+1830`).

Measured in-session (absolute window `500..600`, compare includes frame `0`):

- `baseline_none` vs `raw_wm_full_frame_window_left`:
  - `0..499`: no input mismatch, no positional drift (`firstPos=-1`, `maxDrift=0`).
  - `500..600`: first input mismatch at `501`, first positional drift at `503`.
  - Character movement diverges from baseline, so this path is actually steering.
- `raw_wm_full_frame_window_left` vs itself (two runs):
  - `0..499`: no positional drift (`maxDrift=0`).
  - `500..600`: no positional drift (`firstPos=-1`, `maxDrift=0` on compared frames).
  - Reported edge timing stayed fixed (`downSeen=501`, `upSeen=602`, `lat=1/1`).

Current best candidate for zero-jitter playback:

- Full WM (`+1830`) edge injection, frame-gated by replay frame, with no queue posting.
