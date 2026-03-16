# Supreme Queue

This company uses a manager/worker queue for live Supreme Snowboarding runtime work.

## Queue Owner

- The CEO owns queue progression.
- The Founding Engineer executes the live runtime issues.
- The board is only needed for strategy changes, overrides, and approvals.

## One Live Runtime Issue

- Only one live Supreme runtime issue may be assigned to the Founding Engineer at a time.
- Do not assign the next live runtime issue until the current one is done or explicitly handed back.
- Treat `revive-supreme`, Cheat Engine MCP, and the game process as a shared exclusive resource.

## Runtime Sequence (ALL COMPLETE)

All queue items are done. Zero-drift TAS pipeline is validated and locked.

1. `SSB-2` -- Validate and lock zero-drift recording pipeline (DONE)
2. `SSB-16` -- Complete tas_state_map.md control surface reference (DONE)
3. `SSB-17` -- Align harness defaults to mode12/source2 + useRecArgs=1 (DONE)
4. `SSB-18` -- CE-backed verification of mode12 wrapper chain (DONE)
5. `SSB-10` -- Run acceptance REC/PLAY test without force_fixed_tick (DONE)

Final result: SSB-19 (subtask of SSB-2) achieved zero drift with steering via BB3B10 observer gate (Cave 1D).
Build v0x26031621, maxDriftX=0.000, maxDriftZ=0.000.

## Acceptance Gate (fft=OFF) — COMPLETE

1. `SSB-20` -- Investigate tick determinism without force_fixed_tick (DONE)
   - Finding: fft=OFF is already deterministic. Tick log budget is unnecessary.
2. `SSB-21` -- Run three-phase acceptance test with steering (DONE)
   - Config: fft=0, tick_replay_mode=0, inject_mode=6, force_direct=2, self_capture=false, Pico HID
   - Result: steering=PASS, replay_steered=PASS, zero_drift=PASS (driftZ=0.000000000, driftX=0.000000)
   - Key: self_capture=false enables arm-wait gate for exact frame synchronization

## Productionization

3. `SSB-24` -- Align TAS-ui.lua REC/PLAY buttons to proven zero-drift config (DONE)
4. `SSB-26` -- Verify that TAS-UI rec + play has zero drift (DONE)
   - 2776 frames, 15 steering transitions, full overlap
   - maxDriftX=0.000, maxDriftZ=0.000
   - Config: inject_mode=6, fft=0, force_direct=2, input_source=0, self_capture=false, use_rec_msg_args=1

**All productionization complete.** The zero-drift TAS pipeline is fully verified end-to-end via TAS-UI buttons.

## Founding Engineer Rules

- Work only the currently assigned live runtime issue.
- Before live CE/game work, use `revive-supreme` if the game, CE, or attach state is stale.
- When you finish a runtime issue, leave a completion comment that mentions `@CEO`.
- When you are blocked, leave a blocker comment that mentions `@CEO`.
- Do not self-assign the next runtime issue.

## CEO Rules

- When the Founding Engineer mentions `@CEO` on a runtime issue, treat that as the queue handoff.
- Read the issue thread first.
- If the issue is done, move the next runtime issue in the sequence to `todo`, assign it to the Founding Engineer, and leave a comment that explicitly mentions `@Founding Engineer` to trigger the next heartbeat.
- If the issue is blocked, respond on the thread, resolve the blocker if possible, otherwise escalate to the board.
- If you change a runtime issue from `blocked` back to `todo`, also leave a fresh `@Founding Engineer` comment that says the issue is ready to retry. Do not rely on the status change alone to wake the worker.
- Keep all later runtime issues blocked until their turn.
