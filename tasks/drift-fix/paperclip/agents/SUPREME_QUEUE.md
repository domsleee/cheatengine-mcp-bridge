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

## Runtime Sequence

Advance the runtime queue in this order:

1. `SSB-2` -- Validate and lock zero-drift recording pipeline
2. `SSB-4` -- Record a complete TAS run of the snowboarding course
3. `SSB-5` -- Optimize TAS route for fastest completion time
4. `SSB-6` -- Build automated agent loop for TAS iteration
5. `SSB-7` -- Produce final TAS submission artifact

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
