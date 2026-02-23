# TAS Record/Playback Accuracy Notes (Self-Contained)

## Goal
Make TAS record/playback input and drift measurement deterministic enough that:
- No-input replay shows zero drift.
- Input replay drift starts when input starts (not before).
- UI drift is trustworthy for debugging.

## Current Code State
- Primary files:
  - `tasks/TAS-caves.asm`
  - `tasks/TAS-ui.lua`
  - `tasks/TAS-playback-plan.md`
- Current cave version in source: `0x2602230E`.
- Added cave buffer:
  - `tasPlayCoords` (playback-time coords captured in cave, per frame).
- Added publish handshake for UI:
  - `tasState+0x3C = play_coords_index` (valid coord index published by cave).
- UI drift now uses:
  - `tasCoords[idx]` vs `tasPlayCoords[idx]`
  - only when `publishedIndex == playPos` (sync gate).
- UI now includes:
  - `Drift`
  - `Max Drift`

## Why This Was Needed
Old drift display mixed asynchronous domains:
- recorded coords from replay-tick hook
- live player coords sampled by CE timer

That can show false non-zero drift even before input.

## What Is Verified
From CE probe runs:
- Pure no-input (short run) can be exactly deterministic at hook-time.
- Example measured result:
  - `c=501`
  - `max=0.000000000`
  - `first=-1`

This confirms drift logic must compare matching hook-time samples, not unsynchronized live samples.

## Repro That Is Still Problematic
Scenario:
- Record with no input for ~7 seconds.
- Then press/hold LEFT.
- Playback and observe drift.

Probe result (automated equivalent):
- `firstInput=701`
- `firstTruth=292`
- `preMaxTruth=0.127552570`
- `maxTruth=20.832142694`
- `firstUi=296`

Interpretation:
- Drift appears before first recorded LEFT input.
- This suggests either:
  - true simulation divergence before input, or
  - remaining alignment/processing mismatch in record vs playback path.

## Most Likely Remaining Root Cause
A likely mismatch is duplicate replay-frame handling:
- Recording path writes coords by `replay_frame - record_start_frame` every tick.
- Playback previously frame-gated by `last_replay_frame`, which can skip duplicate-frame ticks.
- If duplicate replay-frame ticks occur while simulation still advances internal state, playback coord sampling can diverge from recording even with no input.

Change attempted:
- In mode-2 playback, removed replay-frame early-return gate and left only index/mask logic.
- Version bumped to `0x2602230E`.
- Needs re-validation with a stable probe run after reload.

## CE Runtime/Tooling Issues Seen
- `tasForm.destroy()` can hang in current CE session.
- Long inline `evaluate_lua` payloads can hit command timeout.
- `dofile()` for large probe script also timed out intermittently in this session.
- User re-attach/restart events invalidate probe state frequently.

## Next Plan (Concrete)
1. Run a minimal inline probe after `0x2602230E` reload that records:
   - `firstInput`, `firstTruth`, `preMaxTruth`, `maxTruth`.
2. If pre-input drift remains:
   - instrument duplicate replay-frame counts in both modes directly in cave state.
   - log first frame where duplicate occurs and correlate with first drift.
3. If duplicates correlate with first drift:
   - finalize non-gated mode-2 playback behavior.
   - keep key edge emission idempotent via mask-diff logic only.
4. If duplicates do not correlate:
   - instrument record/play start-latch frames and first 400 frame coordinate deltas.
   - check for hidden start-anchor mismatch not visible in current UI labels.
5. Keep drift UI strict:
   - only compare when both samples are available and published for same index.
   - show `syncing` instead of computing ambiguous drift.

## Acceptance Criteria
- No-input 1000-frame record/playback:
  - `firstTruth == -1`
  - `maxTruth == 0` (or < `1e-6` tolerance)
- Idle-then-left test:
  - `firstTruth >= firstInput` (or at worst within 1 frame depending on defined sampling semantics)
- UI:
  - no pre-input drift flicker when playback is synced.

