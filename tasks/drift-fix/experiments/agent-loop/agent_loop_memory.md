# Agent Loop Memory

## Objective
- Achieve deterministic REC->PLAY zero drift without banned workarounds.

## Current State
- Cave version in use: `0x26030816`
- Fresh restart crash on installed TAS path is now understood well enough to work around safely in the harness.
- `_full_drift_test.lua` `sendF5()` now temporarily unhooks `Cave1` and `Cave3B`, sends F5, then rehooks them after the restart window.
- `TAS-ui.lua` `sendF5()` now uses the same targeted restart-hook suspend/resume path.
- Critical restore bug fixed: `Supreme.exe+55980` original bytes are `FF D3 84 C0 75 16` in this build. The earlier long-jcc restore was wrong and could manufacture restart failures.
- `mode12/source2` is no longer a pure no-op branch:
  - Cave 2 now gives mode12 a safe silent-frame fallback into the existing wrapper-call replay path when the real `+55980` loop site never appears for the current replay frame.
  - New experiment result:
    - calling `tlwDispatchCore` from Cave 2 is still unsafe.
    - broad synthetic assist stalled PLAY at `pos=45`.
    - loop-targeted synthetic assist stalled PLAY at `pos=338`, exactly on the first `recLoop=1` event.
  - Current live code keeps the safe Cave 2 fallback but now stamps/logs the recorded `loopSeq` on that path, so loop-tagged silent-frame events no longer collapse to `playLoop=0`.
  - Wrapper-site `disp=0` root cause is fixed:
    - the ctx branch inside `tlwEventPushArgsDone` was assembling incorrectly in CE Auto Assembler and was dropping valid ctx into `tlwEventNoCtx`
    - current cave rewrites ctx selection and uses a raw `jnz +8` at the last edge to avoid the AA miscompile
    - wrapper-owned mode12 events now really call `HMG_Cetsup_Win32.dll+1B40` with `disp=1`
  - Carrier-driven mode12 replay also needs recorded `arg10/arg14`, not the live `WM_NULL` wrapper args.
    - harness default now auto-enables `useRecArgs=1` for `PLAY_INJECT_MODE=12` + `PLAY_INPUT_SOURCE=2`
    - UI playback path now also enables `tasState+0x5D8` automatically for that combination
- `_full_drift_test.lua` cache-only replay is now safer:
  - `FT_CACHE_PLAY_ONLY=true` no longer skips the PLAY restart and silently compares cached REC data against an arbitrary live mid-race state.
  - cache-only mode now does a real PLAY restart before comparison and can mark a Pico restart helper as ready for that path.

## Verified Evidence
- Clean-process bytes confirmed:
  - `Supreme.exe+55980 = FF D3 84 C0 75 16 ...`
  - `HMG_Kernel.dll+497B = E8 60 02 00 00 ...`
  - other main restore bytes in UI/harness tables match the live binary.
- Real Pico F5 after `dofile(TAS-ui.lua)` no longer hard-crashes the harness path when using the new targeted suspend/resume helper.
- Forced-cache harness run with `FT_F5_PICO_ONLY=true` now completes all three phases instead of dying on baseline F5.
- That same run proves the restart gate is back:
  - baseline F5 restart detected (`frameBefore=2336 -> frameAfter=177`)
  - play F5 restart detected (`frameBefore=725 -> frameAfter=180`)
- Cache-only replay now behaves like a real validation path instead of a footgun:
  - before the harness fix, `FT_CACHE_PLAY_ONLY=true` could report nonsense from a mid-race state (`driftX≈116`, `driftZ≈1434` on the current cache).
  - after the fix, cache-only mode restarts PLAY and reproduces the same valid mode12 baseline score on the current 420-tick cache:
    - `driftX=0.036377`
    - `driftZ=0.074142456`

## Replay Findings
- `mode12/source2` is structurally less dead than before, but still far from zero.
  - On `99_lrlrl_loopseq.txt`, the old safe hybrid fallback had:
    - `evPos=17`, `dispCalls=16`, `avgDOff=0`
    - `PLAY_EVENT_LOOP_SUMMARY: matched=0 missing=3`
    - `driftX≈17.6`, `driftZ≈328.2`
  - The current `0x26030809` loop-stamped fallback on the same cache/config (`source2`, `mode12`, `self_capture=true`, `shift=+1`) now gives:
    - `PLAY_EVENT_LOOP_SUMMARY: needNonZero=3 matched=3 dispatched=3 missing=0`
    - `playLoop=1` on all three `recLoop=1` events
    - `avgDOff=0`, `dispCalls=16`
    - `driftX≈16.93`, `driftZ≈305.35`
  - Same build on the same cache with `shift=0` also kept `matched=3`, but moved the curve differently:
    - `driftX≈12.93`, `driftZ≈361.44`
  - Interpretation:
    - loop-ordinal parity on the safe direct fallback is real and measurably changes replay behavior.
    - but loop stamping alone is not enough; the remaining gap is still the semantic difference between Cave 2 direct fallback and the real wrapper-site path.
- New mode12 structural progress on `99_lrlrl_loopseq.txt`:
  - Cave 2 now queues one-frame-ahead `WM_NULL` carrier messages for mode12 instead of trying to synthesize wrapper work inline.
  - `tlwDispatchCore` no longer fabricates missing wrapper ordinals inline; it now waits for real wrapper re-entry.
  - Measured cache-only result on `source2 + mode12 + shift=+1`:
    - `mode12CarrierPosts=17`, `mode12CarrierCount=2`
    - `PLAY_EVENT_GATE` is finally live: `gateSeen=7`, `gateSkip=5`
    - wrapper-site logging now owns most events (`playCyc=255` on 14/16 shown events)
    - loop ordinal matching still holds (`matched=3/3`)
  - New blocker exposed by that run:
    - only `2/16` shown events set `disp=1`
    - most carrier-driven wrapper passes consume the event at the wrapper site but skip the recorded `+1B40` dispatch itself (`disp=0`)
    - drift remains huge (`driftX≈8.6`, `driftZ≈362`) because wrapper gating is active but recorded WM execution is still mostly a no-op
  - Additional negative result:
    - the old Cave 3 pre-pump hook remains dead in this build (`pumpHits=0`), so pre-pump carrier scheduling is not a viable handoff surface here.
- New live mode12 result after the wrapper-dispatch and recorded-args fixes:
  - short live probe (`FT_MAX_TICKS=220`, `mode12/source2`, `useRecArgs=1`, `self_capture=true`) now gives:
    - `replay_steered=PASS`
    - `driftX≈0.045`, `driftZ≈0.0147`
    - onset lag `0` on both visible directions
  - on the fixed live cache saved from that short run, full-horizon replay still is not zero, but it is much closer:
    - scalar `shift=+1`: about `driftX≈0.083`, `driftZ≈0.135`
    - scalar `shift=+2`: about `driftX≈0.049`, `driftZ≈0.074`
    - best tested directional split so far: `LEFT=+2`, `RIGHT=+3` with about `driftX≈0.036`, `driftZ≈0.074`
  - interpretation:
    - mode12 is no longer blocked on wrapper liveness
    - remaining error is now later-segment timing/magnitude mismatch
  - new same-cache plateau evidence on that 420-tick live cache:
    - `L2/R3` is still the best tested family.
    - `applyRecState=1`, `applyRecCtlState=1`, and `applyRecState+applyRecCtlState` were exact no-ops on this cache.
    - `seqOff=1` regressed badly (`driftX≈0.215`, `driftZ≈0.072`).
    - `ignoreRedundant=1` is not usable on this branch/cache:
      - shown dispatch dropped from `16` to `13`
      - loop-tagged events stopped dispatching (`dispatched=0`)
      - drift blew out to about `1.56 / 1.62`
    - `split1` is structurally cleaner but not lower-drift:
      - score stayed at `0.036377 / 0.074142456`
      - loop gating simplified from `blocked=2` to `blocked=0`
    - local per-edge shift search around the best family was negative:
      - `LU1`, `RD2`, `RU2`, and their combinations were all worse than `LD=2,LU=2,RD=3,RU=3`
    - dispatch-side left down/up delay search was also negative:
      - with shifts fixed at `L2/R3`, all tested `FT_PLAY_EVENT_DELAY_LDOWN/LUP` combinations for `split=0` and `split=1` were worse than `ld=0, lu=0`
    - same-offset structural toggles beyond `split1` were negative:
      - `dupUpDelay=1`, `halfShift=1`, and their combinations regressed
- `mode10/source2` is alive.
  - Forced-cache replay with `FT_PLAY_INPUT_SOURCE=2`, `FT_PLAY_INJECT_MODE=10`, `FT_F5_PICO_ONLY=true` dispatches events with exact recorded offsets (`avgDOff=0`, `maxAbsDOff=0`, `dispCalls=16` on the sampled cache).
  - Current sampled cache/config still fails badly (`replay_steered=FAIL`, large drift), so restart is fixed but zero is not.
  - Fresh live short probe (`FT_MAX_TICKS=220`, Pico-only F5, `shift=+2`, `self_capture=true`) now completes cleanly in this environment; the earlier “hang after Pico open” did not reproduce on this run.
  - That live short probe is still far from zero:
    - profile `L=4,R=4,Ldu=0,Rdu=0,seqNZ=0,span=60/55`
    - `driftX≈2.014`, `driftZ≈0.781`
    - `replay_steered=FAIL`
    - only the first 6 recorded events landed inside the 220-tick comparison window, and those dispatched at exact offsets (`avgDOff=0`) while later events were naturally outside the short horizon.
  - Same-cache cache-only replay of that short live recording with `play_event_apply_mask=1` was catastrophically worse (`driftX≈106.99`, `driftZ≈273.80`), so blanket per-tick apply-mask state is not the fix for this branch.

## Known Blockers
- `mode10 + self_capture + shift=+2` on cached `99_lrlrl_loopseq.txt` still produces large drift in this session.
- One live mode10 attempt hung immediately after Pico open before useful log output; that branch needs a shorter/safer live probe before trusting it.
- `mode12` no longer has a wrapper-dispatch liveness blocker, but it still has a later-segment timing blocker.
  - Direct `tlwDispatchCore` from Cave 2 remains unsafe and should stay abandoned.
  - Pre-pump carrier scheduling is still unavailable because Cave 3 does not run (`pumpHits=0`).
  - The remaining full-horizon drift is after wrapper dispatch already works and after recorded args are enabled.
  - On the current best live cache, the remaining gap does not respond to the obvious knob families anymore:
    - no gain from recorded-state toggles
    - no gain from `seqOff`
    - no gain from nearby `LU/RD/RU` shift nudges
    - no gain from left down/up dispatch delays
    - no gain from `dupUpDelay` or `halfShift`
- After cave reinstalls, the most reliable verification flow is:
  - `revive-supreme`
  - `dofile(TAS-ui.lua)`
  - run the harness in the same CE Lua call
  Same-process reruns after reinstall often lose `replayCapture` at startup.

## Next Best Step
1. Keep `mode12/source2 + useRecArgs=1` as the main line; that is now the closest branch to zero in this environment.
2. Use the repaired cache-only fast path for future same-cache searches before paying for full REC->PLAY runs.
3. Stop spending time on the already-exhausted simple knob families for this cache:
   - recorded-state toggles
   - `seqOff`
   - nearby `LU/RD/RU` shift nudges
   - `FT_PLAY_EVENT_DELAY_LDOWN/LUP`
   - `dupUpDelay` / `halfShift`
   - `ignoreRedundant`
4. Focus next on the remaining semantic mismatch itself:
   - the plateau begins after the second left-down family (`off≈286`) and persists through the repeat-heavy `337..357` cluster
   - `split1` proves loop gating can be simplified without changing the score
   - the next likely win is not another simple timing knob; it is repeat/release semantics in the wrapper-driven dispatch path for those dense clusters
5. Do not regress the recorded-args default for mode12/source2:
   - carrier `WM_NULL` replay with live wrapper args is measurably worse and semantically wrong for this branch
