# Drift Goal And Branch

## Purpose

This is the first-read file for the drift task.

If this file is unclear, the note stack is failing.

It should answer five questions fast:

1. What is the goal?
2. What is banned?
3. What branch are we currently investigating?
4. What is blocking that branch?
5. What should we do next?

## Goal

Achieve deterministic REC->PLAY zero drift for Supreme Snowboarding without banned workarounds.

Success criteria are the full-harness checks from `full_drift_test_plan.md`:

- `steering=PASS`
- `replay_steered=PASS`
- `zero_drift=PASS`

In practical terms:

- REC with real Pico HID must steer the rider
- PLAY from the recorded log must also steer the rider
- REC coords and PLAY coords must match within the harness epsilon

## Hard Constraints

These are non-negotiable:

- no poslock / teleport correction
- no fixed-tick final solution
- no synthetic REC data pretending to be live recording
- no Pico input during PLAY
- no smoothing, tolerance inflation, or post-hoc coord correction

These come from the stable top of `full_drift_test_plan.md`, not the dated experiment history.

## Current Main Branch

Current working investigation branch:

- REC reference path: real REC, with the game’s natural input semantics treated as ground truth
- PLAY branch: `source2 + mode12 + useRecArgs=1`
- start strategy: self-capture / movement-anchored start

Why this branch is the current main line:

- the latest experimental handoff in `../experiments/agent-loop/agent_loop_memory.md` explicitly says to keep `mode12/source2 + useRecArgs=1` as the main line
- that branch is the only one aimed at the discovered Supreme loop-site / wrapper-call semantics
- the repo’s later notes increasingly point at missing wrapper-site semantics and loop ordinal as the remaining structural problem, not just Cave-2-side queue jitter

## Branch Conflict

The repo is not aligned yet.

Three different files imply three different "active" branches:

1. `_full_drift_test.lua`
   - legacy-friendly defaults
   - PLAY defaults still imply `source1/mode2`

2. `_drift_regression_suite.lua`
   - pragmatic structural rule
   - hardcodes `source2/mode10 + self_capture + shift=+2`

3. `../experiments/agent-loop/agent_loop_memory.md`
   - latest experimental handoff/main-line claim
   - says `source2/mode12 + useRecArgs=1`

Working rule for now:

- treat `mode12/source2 + useRecArgs=1` as the current investigation branch
- treat `mode10/source2` as an important comparison branch and existing regression baseline
- do not treat harness defaults as the current strategy

## Known True

These should be treated as stable enough to plan around:

1. Natural input semantics matter more than raw mask matching.
2. The game’s WM path is not just `+1830`; the Supreme loop/wrapper context matters.
3. Restart and `replayCapture` health are gating conditions. If they are bad, drift numbers are not trustworthy.
4. `system_map.md` is the TAS-side architecture view.
5. `game_runtime_model.md` is the game-side execution/input view.

## Current Blocker

The blocker is not "make the rider turn."

The blocker is:

- reproducing REC semantics at the correct wrapper/message-loop timing boundary during PLAY
- while keeping restart/replayCapture state trustworthy
- and while the repo still has a branch-alignment mismatch between mode10 and mode12

In other words:

- some notes are still about queue jitter and Cave 2 timing
- newer notes are about wrapper-site semantics and loop ordinal
- the docs and automation have not fully converged on one interpretation

## Next Step

Primary next step:

1. Finish `tas_state_map.md`
   - make the control surface explicit
   - show who writes/reads the important offsets and logs

2. Align the note stack on the current branch
   - `goal_and_branch.md` = main line is mode12
   - `system_map.md` = subsystem map
   - `game_runtime_model.md` = runtime/input model
   - keep experimental handoff notes separate from the main note stack

3. Run CE-backed verification on the mode12 path
   - verify the live wrapper chain
   - verify the critical mode12 gate/log fields
   - compare against mode10 only as a control branch

Fallback next step:

- if restart/replayCapture trust is still not solid, stop interpreting drift and work the restart path first

## How To Read The Notes

Use this order:

1. `goal_and_branch.md`
2. `system_map.md`
3. `game_runtime_model.md`
4. `tas_state_map.md` once created
5. `full_drift_test_plan.md` only for stable spec and deep history / hypothesis archaeology

Optional:

- `../experiments/agent-loop/agent_loop_memory.md` for the last autonomous-loop handoff, not as source of truth

## What Does Not Belong Here

This file should not become:

- a chronology log
- a dump of raw run results
- a full architecture guide
- a replacement for the regression data

If content does not change the answer to "what branch are we on and what do we do next?", it belongs somewhere else.
