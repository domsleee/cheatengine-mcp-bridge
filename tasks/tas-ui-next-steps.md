# TAS-UI Next Steps: Zero Drift with Real Keyboard

## Active Build (2026-02-25, `0x26022507`)

Current loaded state in CE:
- `tasCaveVersion=0x26022507`
- `rec_input_source=1` (`tasState+0x5C`, default in UI)

What changed in `0x26022507` (crash safety):
1. **Cave 1: Removed `[eax+84]` validation during mode!=0.** Previously Cave 1
   dereferenced `[replayCapture]+0x84` to check if the player pointer was still valid
   before deciding to keep or overwrite the replay pointer. This caused crashes when
   `replayCapture` pointed to freed memory (e.g., after F5 restart while mode was
   transitioning). Now Cave 1 just checks `replayCapture != NULL` to keep it during
   mode 1/2 — Cave 2 validates the full chain.
2. **Clear `replayCapture` on mode transition to 0.** Both Cave 2 `tr_play_done_finalize`
   and Cave 3 `tp_pre_end_finalize` now set `[replayCapture]=0` when playback completes.
   This ensures Cave 1 picks up a fresh pointer on the next hit rather than keeping a
   stale reference to freed memory.
3. **Lua: Clear `replayCapture` in STOP/REC/PLAY handlers.** All mode transitions that
   precede an F5 restart now explicitly clear the replay pointer, ensuring no stale
   dereference can occur during the restart window.
4. Version bumped to `0x26022507`.

What changed in `0x26022506` (direct handler blocking):
1. **Cave 1C: Block +3940/+3980 during playback (mode=2)**. The `Translate` function
   calls these handlers between Handle_OS_Messages and Supreme::Cycle, overwriting
   the key buffer. During playback with no real keyboard input, this zeros out our
   injected input. Now Cave 1C returns immediately (`ret 000C`) in mode=2.
2. **Cave 2: Re-enabled as sole playback injector.** Removed the Cave 3 post-pump
   skip (`postpump_injected` check). Cave 2 now handles all playback injection at
   Supreme::Cycle entry.
3. **Cave 3: Disabled post-pump playback injection.** Mode 2 now jumps to cleanup
   immediately; Cave 3 no longer injects during playback.
4. Version bumped to `0x26022506`.

Key insight driving this change:
- Diagnostics from 0x26022505 showed `bufChangedInPump=0, bufChangedPumpToCave2=191`.
- Real keyboard input arrives between pump exit and Cycle entry, NOT during the pump.
- Return address 0x7419A6 = `Win32_Driver::Translate+176` — the Cetsup input
  translation layer calls +3940/+3980 (direct handlers) from dynamically-generated
  dispatch stubs in the 0x98xxxx-0x9Bxxxx range.
- By blocking these handlers during playback, Cave 2's fullwm injection at Cycle
  entry is preserved — nothing overwrites the buffer between injection and physics read.

Previous builds (0x26022501-0x26022506):
- 0x26022501: Safety fixes (revert source=6, add REC diagnostics, playback validity gate)
- 0x26022502: Fixed playback not moving (removed direct-handler fallback for non-source-6)
- 0x26022503: Fixed REC/PLAY asymmetry (both use fullwm) → synthetic zero drift
- 0x26022504: Moved injection to Cave 3 post-pump → hardware drift 0.585
- 0x26022505: Added timing diagnostics → hardware drift 0.126, revealed input arrives after pump
- 0x26022506: Direct handler blocking in Cave 1C, Cave 2 sole injector, Cave 3 disabled for playback

What changed in `0x26022421` (previous build):
1. `tasks/TAS-caves.asm`
   - Source `6` now uses deterministic **direct-handler parity** end-to-end:
     - REC injects changed bits via `HMG_Cetsup_Win32.dll+3940/+3980`.
     - PLAY also forces direct-handler path for source `6`.
     - End-of-playback release mirrors direct path for source `6`.
   - Source `1` no longer suppresses DI buffer bytes (prevents dead controls in race context).
   - Source `1` injection now only runs when WM path is active (`wmKeyHits>0`) or a source-1 synthetic latch (`tasState+0xD4`) is engaged.
   - Added source-1 synthetic latch (`+0xD4`) to keep 22P-style scripted `tasState+0x60` runs deterministic across down/up cycles.
2. `tasks/TAS-ui.lua`
   - Default source switched to `TAS_22P_INPUT_SOURCE=6` (buffer+direct parity).
   - Cave/UI version bumped to `0x26022421`.
   - REC path now resets source-1 synthetic latch (`tasState+0xD4`).
   - REC/STOP now reset WM record diagnostics (`+0xB8/+0xBC/+0xD0`) so each run reports clean counters.
   - Dump now prints `injectBypassHits` and `leakHits` in `recWmDiag`.
   - Dump drift scan now caps compare range to `last_play_index` (`tasState+0x44`) so invalid tail frames do not inflate `maxDrift`.
3. `tasks/input-tester.lua` / `tasks/hw-left-probe.lua`
   - REC setup now resets source-1 synthetic latch (`tasState+0xD4`) before each run.

Status:
- Primary goal is now achieving zero drift with real keyboard input.
- **v0x26022507 crash fix verified (2026-02-25)**: Multiple programmatic F5 restart cycles
  completed without crash. Previous builds crashed on stale replay pointer dereference
  during mode transitions.
- **v0x26022507 playStart latch verified**: Self-capture movement detection correctly
  latches `play_start` during playback. `lastPlayIdx=1318` for a 1319-frame recording.
- **Zero-input drift test**: NOT meaningful for verifying TAS accuracy. The game's initial
  spawn position varies across F5 restarts (different X,Z starting coordinates), so
  zero-input runs (gravity-only) naturally diverge. Movement-detection alignment only
  works when the player makes deliberate movements (matching the recording's first move).
- **Next step**: Hardware acceptance test with real keyboard input. The direct-handler
  blocking (Cave 1C) + sole Cave 2 injection should produce zero drift when the input
  replay path matches the recording path.
- Real hardware REC status (2026-02-25): **BROKEN when default source is `6`**.
  - User dump signature:
  - `recInputSrc=6`, `Transitions=0`, `firstInput=-1`
  - `directDiag: downHits=0 upHits=0`
  - Player cannot steer during recording.
  - Conclusion: source `6` is not safe as UI default in race context for manual keyboard REC.
  - **Source `1` is the safe default** (used since 0x26022501).

## Regression Note (2026-02-25) — Mistake To Avoid

Mistake made:
- Switched UI default to `rec_input_source=6` using synthetic-only validation.
- Did not require a real hardware keyboard REC gate before calling the build ready.

Why this caused the break:
- Source `6` suppresses DI buffer bytes and relies on Cave-2 parity injection.
- In user race context, this path can produce no sampled transitions (`Transitions=0`), so no injected edges happen and steering dies during REC.

Rules to prevent repeat:
1. **ALWAYS run synthetic verification BEFORE asking the user to do hardware testing.** No exceptions.
2. Three gates must ALL pass synthetically before any hardware test request:
   - Gate 1: Player moves during REC (Transitions > 0, firstInput != -1)
   - Gate 2: Player moves during PLAY (steering visibly works, play coords respond to input)
   - Gate 3: Drift is zero (maxDrift == 0.000000000)
3. If synthetic fails, fix the code and re-test synthetically. Do NOT push broken code to user.
4. Never change UI default input source based on synthetic runs alone.
5. Required manual REC gate before merge/default switch:
   - `Transitions > 0`
   - `firstInput != -1`
   - Steering visibly works during REC
6. Treat `lastPlayIndex = 0xFFFFFFFF` as invalid playback-run state (do not interpret drift as real result).

Current action item:
- ~~Revert default UI source back to `1`~~ — DONE in `0x26022501`.
- **Next**: Load the new build in CE and run the hardware acceptance sequence (step 4 above).

## Crash Recovery (How To Revive)

If Supreme/CE crashes or state is corrupted, do this from repo root:
1. Run: `nu skills/revive-supreme.nu`
2. Wait for it to finish (it kills game, relaunches game, restarts CE, and auto-attaches).
3. Re-load TAS caves/UI from scratch in CE:
   - `dofile('C:/Users/user/git/cheatengine-mcp-bridge/tasks/TAS-ui.lua')`
4. Verify recovery before testing:
   - `tasCaveVersion == 0x26022507`
   - `tasState+0x00 == 0` (idle)
   - `tasState+0x5C` matches intended source (`1` for manual baseline, `6` only for opt-in parity tests)

Notes:
- Revive destroys all previous runtime state (symbols, allocations, Lua globals, cave installs).
- Always re-run `tasks/TAS-ui.lua` after revive.

## Next Things To Do

1. ~~Restore manual baseline defaults~~ — DONE in `0x26022501`.
2. ~~Add REC safety diagnostics~~ — DONE in `0x26022501` (timer warns at 200+ frames with 0 transitions).
3. ~~Add playback-run validity gate in dump~~ — DONE in `0x26022501` (prints `PLAYBACK_NOT_STARTED`).
4. **Re-run acceptance sequence with one hardware session**:
   - Load new build: `dofile('C:/Users/user/git/cheatengine-mcp-bridge/tasks/TAS-ui.lua')`
   - REC steering must work (use real keyboard).
   - Dump must show `Transitions > 0` and `firstInput != -1`.
   - Then run PLAY and evaluate drift window from `firstMove..lastPlayIndex`.
5. Only after step 4 passes:
   - Attempt zero-drift tightening for manual hardware path.

## Synthetic Test Gap (Important)

Did synthetic pass even with this mistake?
- Yes.
- Reason: the synthetic runs validated deterministic parity paths, but did not validate real manual keyboard REC viability in race context.
- In other words, synthetic proved cave symmetry, not real hardware input routing.

What to fix in synthetic/automation:
1. Add a hard gate that mirrors manual viability:
   - Fail run if `Transitions == 0` during intended input window.
   - Fail run if neither `wmKeyHits` nor `directDiag` changes when input is expected.
   - Fail run if steering windows do not show measurable turn response (`recDx/playDx` per L/R window).
2. Add a “manual-path required” precondition before calling build ready:
   - At least one real REC/PLAY dump with steering working during REC.
3. Mark synthetic pass as `parity-pass` only, not `hardware-pass`.

Implemented now:
- `tasks/hw-left-probe.lua` synthetic analyze stage now fails unless:
  - input transitions are non-zero, and
  - L/R steering windows show real directional X-response in both REC and PLAY.

## Latest Attempt (build `0x2602240F`)

Latest dump proved hardware keys are not traversing the WM hook path in race context:

- `recWmDiag: wmKeyHits=0  eatHits=0`
- yet recorded transitions were present and drift remained (`maxDrift=0.338...`)

So default strategy was changed from WM-source recording to a buffer-parity fallback:

1. `tasks/TAS-caves.asm`
   - Added source mode `6` (`rec_input_source=6`): **buffer+inject parity**.
   - In record mode, Cave 2:
     - samples live input from key buffer,
     - suppresses raw buffer bytes for this frame,
     - injects the sampled mask through full WinMsg (`+1830`) at the same in-cave timing used by playback.
   - Playback event-mode gate now only triggers for sources `2/3` (so source `6` uses normal mask playback, not event log).
   - Cave version bumped to `0x2602240F`.

2. `tasks/TAS-ui.lua`
   - Default source switched to `TAS_22P_INPUT_SOURCE=6` for both REC and PLAY.
   - UI cave version bumped to `0x2602240F`.

Rationale:
- If real keyboard input is primarily DirectInput/buffer-driven, WM counters can stay zero.
- Source `6` forces rec/play symmetry at Cave 2 timing regardless of WM route.
- This mirrors the known-zero-drift 22P principle, but with buffer-sampled intent.

## Current State (2026-02-24)

### Recovery Update (build `0x2602240B`)

After crash/instability in the direct `HMG_Kernel+0x4BE0` experiment:

1. Rolled back the direct `+4BE0` hook (`tasPumpEntryCave`) from `tasks/TAS-caves.asm`.
2. Restored stable default UI playback path in `tasks/TAS-ui.lua`:
   - `TAS_MODE5_DIAG_PLAYBACK=false`
   - `inject_mode=2`
   - `rec_input_source=1`
3. Bumped cave/UI version to `0x2602240B`.
4. Hardened uninstall cleanup to also restore original bytes at `HMG_Kernel+0x4BE0`.

Automated synthetic verification (no hardware keyboard, in-race, restart+record+play cycles):

- Run 1: `maxDrift=0.000000000`
- Run 2: `maxDrift=0.069607592`
- Run 3: `maxDrift=0.069607592`

All runs completed without crash and with valid playback transitions (`transitions=6`), confirming player-motion playback is restored on the stable path.

### Current Diagnostic Build (`0x26022406`)

Prepared one-run instrumentation for mode-5 pre-pump PostMessage diagnosis:

- `diag_post_frames` (`tasState+0x98`): pre-pump frames that reached mask stage.
- `diag_post_transitions` (`tasState+0x94`): changed-mask transitions processed.
- `diag_mode5_wm_hits` (`tasState+0xA4`): key WM calls seen by Win32+1830 hook during playback.
- `diag_mode5_last_msg` (`tasState+0xA8`) and `diag_mode5_last_vk` (`tasState+0xAC`): last observed WM event in hook.

`tasks/TAS-ui.lua` is currently set for this one-run diagnostic path (`TAS_MODE5_DIAG_PLAYBACK=true`), so `PLAY` uses:

- `inject_mode = 1`
- `rec_input_source = 5`

After your next single record/playback run, the dump contains these counters directly.

### Progress Update (build `0x26022405`)

Implemented the recommended pre-pump PostMessage path:

1. `tasks/TAS-caves.asm`
   - Cave 3 pre-pump now runs for:
     - `tasState.mode == 4` (existing), or
     - `tasState.mode == 2 && rec_input_source == 5` (new playback path)
   - Cave 2 playback now skips local injection when `rec_input_source == 5` (`je tr_done` at `tr_play_skip_coords`), so Cave 3 owns injection timing.
   - Cave version bumped to `0x26022405`.

2. `tasks/TAS-ui.lua`
   - Playback now sets:
     - `tasState+0x30 = 1` (`inject_mode = PostMessage`)
     - `tasState+0x5C = 5` (`rec_input_source = pre-pump PostMessage`)
   - UI cave version bumped to `0x26022405`.

3. Live load/assembly sanity check
   - `dofile("tasks/TAS-ui.lua")` succeeds in CE.
   - `tasCaveVersion` reads back as `0x26022405`.
   - Disassembly confirms both new branches are present:
     - Pre-pump gate includes `mode==2 && rec_input_source==5`
     - Cave 2 skip path includes `cmp [tasState+5C], 5 / je tr_done`

### Validation Checklist

1. Record with real keyboard (`REC`/`STOP`) as usual.
2. Playback (`PLAY`) with new settings (`rec_input_source=5`, `inject_mode=1`).
3. Compare drift:
   - First drift frame
   - Max drift
   - Whether previous `~0.000038` offset is reduced/eliminated.
4. Confirm no double-injection symptoms (stuck/extra transitions).
5. If crash occurs during repeated runs, use `revive-supreme.nu` and re-run `tasks/TAS-ui.lua`.

### Latest Test Result (2026-02-24, mode 5 pre-pump PostMessage)

- Recording: 938 frames
- Input transitions were present in recorded `input[]`
- Playback divergence started at frame 363
- Max drift reached `11.935270247` by frame 783
- Practical behavior: steering input not applied as expected (run diverges hard)

Interpretation: pre-pump PostMessage path is currently not reproducing the working Win32+1830 behavior.  
For now, UI playback default has been restored to the known-good baseline:

- `inject_mode = 2`
- `rec_input_source = 1`

This keeps playback functional while mode 5 remains experimental.

Quick probe performed in CE:
- Direct `PostMessageA(hwnd, WM_KEYDOWN/UP, VK_LEFT, lParam)` test did not change `tasState+0x60` (`mask_after_down=0x0`, `mask_after_up=0x0`) while Cave 1B WM capture was enabled.
- This suggests posted messages are not reaching the same Win32+1830 path/hwnd that natural keyboard events use.

Cave version: `0x26022404` — direct buffer write approach. **BROKEN**: playback doesn't move the player because the physics needs Win32+1830's full processing chain, not just raw key buffer byte writes.

### What We Proved

| Approach | Recording | Playback | Drift | Notes |
|----------|-----------|----------|-------|-------|
| 22P programmatic | Lua writes mask to +0x60, Cave 2 injects via Win32+1830 | Same | **0.000000000** | Perfect — symmetric code path |
| Mode 0 rec + Mode 1 play | Buffer sample (natural keyboard) | input[index] + Win32+1830 from Cave 2 | **~0.000038** starts 2 frames after key release | Very close — tiny timing mismatch |
| Mode 0 rec + buffer write | Buffer sample (natural keyboard) | Direct key buffer byte writes | **massive drift** starts 3 frames after key press | Physics needs more than buffer bytes |
| Mode 1 rec + Mode 1 play | WM live mask + Cave 2 inject | input[index] + Win32+1830 from Cave 2 | Drift | Double injection: pump + Cave 2 both call Win32+1830 |
| Mode 3 rec + Mode 3 play | WM live mask + eat + Cave 2 inject | Event playback | Drift with real keyboard | DI + keyboard repeat pollution |

### Key Findings

1. **`playBufMismatch=0`** — direct buffer writes stick, nothing overwrites them. But physics ignores them for movement. Win32+1830 updates internal state BEYOND the 8 key buffer bytes we write (likely direction/velocity state in the keyboard handler object).

2. **Win32+1830 injection from Cave 2 is very close** (0.000038 drift). The tiny drift comes from **timing asymmetry**: during recording, Win32+1830 is called from INSIDE the message pump (via PeekMessage → DispatchMessage → WndProc). During playback, it's called from Cave 2 at Supreme::Cycle entry — a different point in the frame.

3. **22P achieves zero drift** because recording and playback both use Cave 2 injection at the same timing point. The asymmetry only exists with real keyboard (where recording goes through the natural pump path).

## WARNING: CURRENT BUILD IS BROKEN

**v0x26022404 (direct buffer write) does NOT work for playback — player doesn't move.** You MUST revert to Win32+1830 injection before testing anything. The v0x26022403 code (Win32+1830 injection from Cave 2, tiny 0.000038 drift) is the last working baseline — it's in git history (`da24006`). Either restore those injection paths or implement the pre-pump PostMessage approach below.

## Recommended Next Step: Pre-Pump PostMessage Injection

**Goal**: Make playback's Win32+1830 calls go through the EXACT same code path as recording's natural keyboard processing.

**How**: Instead of Cave 2 calling Win32+1830 directly at Cycle entry, have Cave 3's pre-pump section post WM_KEYDOWN/WM_KEYUP messages via PostMessageA. The pump then processes them through PeekMessage → DispatchMessage → WndProc → Win32+1830 — identical to real keyboard events.

### Recording flow (unchanged):
1. Real keyboard → OS posts WM_KEYDOWN to message queue
2. Cave 3: pump runs → PeekMessage → DispatchMessage → Win32+1830 → full state update
3. Cave 2: Supreme::Cycle entry → buffer sample → records input[N]

### Playback flow (new):
1. Cave 3 pre-pump: read replay frame, compute index, load input[index], PostMessage transitions
2. Cave 3: pump runs → PeekMessage picks up our posted messages → DispatchMessage → Win32+1830 → full state update (SAME PATH as recording)
3. Cave 2: Supreme::Cycle entry → capture coords, compare

### Implementation Plan

1. **Cave 3 pre-pump** — already has mode 4 infrastructure with PostMessage injection (`tp_post_path`). Modify the mode check to also trigger for mode 2 when `rec_input_source == 5`:
   ```asm
   cmp dword ptr [tasState], 4
   je @f
   cmp dword ptr [tasState], 2
   jne tp_pre_done
   cmp dword ptr [tasState+5C], 5
   jne tp_pre_done
   @@:
   ```

2. **Cave 2 playback** — after coord capture, skip injection when `rec_input_source == 5`:
   ```asm
   tr_play_skip_coords:
     cmp dword ptr [tasState+5C], 5
     je tr_done                    // Cave 3 handles injection
     cmp dword ptr [tasState+5C], 2
     jae tr_play_event_mode
     jmp tr_play_apply_buffer      // fallback for other modes
   ```

3. **Cave 2 end-of-playback** — Cave 3's pre-pump already has `tp_pre_end_release` which detects end-of-playback and releases via PostMessage (`tp_release_post`). It fires before Cave 2 and sets mode=0, so Cave 2 sees mode=0 and goes to `tr_done`. No conflict.

4. **TAS-ui.lua** — playback settings:
   ```lua
   writeInteger(tasState + 0x5C, 5)   -- rec_input_source: pre-pump PostMessage
   writeInteger(tasState + 0x30, 1)   -- inject_mode: PostMessage (for Cave 3)
   ```

5. **Index**: Cave 3 mode 4 already uses `input[index]` (not index-1). With `rec_input_source=5 >= 1`, Cave 2's mask loading also takes the `tr_play_frame_cur` path (input[index]). Consistent.

6. **Frame sequencing**: Cave 3 fires before Cave 2. On the first playback frame, `play_start_frame` isn't latched yet (Cave 2 latches it), so Cave 3 skips. Frame 0 has mask=0 anyway. From frame 1 onward, Cave 3 injects and Cave 2 captures coords.

### Confidence: 7/10

Higher because PostMessage goes through the exact same DispatchMessage → WndProc → Win32+1830 code path as real keyboard events. The only remaining risk is DirectInput providing a second input path during recording that PostMessage can't replicate.

### Fallback if PostMessage Still Drifts

If drift persists, it's definitively DirectInput. Next step would be:
- Hook `HMG_Cetsup_DI.dll` to identify if/how DI contributes to game input
- During playback, either feed DI the same state or neutralize DI polling
- Alternatively: during recording, disable DI (if possible) so only Win32 input is used

## Files

- `tasks/TAS-caves.asm` — code caves (currently v0x26022404, direct buffer write — broken)
- `tasks/TAS-ui.lua` — recording/playback UI (currently v0x26022404)
- `tasks/input-tester.lua` — diagnostic test harness (has "too many locals" error, needs cleanup)
- `tasks/22p-wip.md` — 22P test findings from prior session
