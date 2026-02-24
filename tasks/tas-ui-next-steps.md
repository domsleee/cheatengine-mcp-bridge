# TAS-UI Next Steps: Zero Drift with Real Keyboard

## Current State (2026-02-24)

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
