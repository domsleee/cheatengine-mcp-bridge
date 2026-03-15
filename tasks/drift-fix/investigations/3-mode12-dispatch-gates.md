# Question

Why do mode12 wrapper-owned events often reach the wrapper site but still skip actual dispatch (`disp=0`)?

# Why It Matters

This is one of the clearest concrete symptoms in the current branch.

If wrapper-site replay is alive but not dispatching, then loop parity alone will never deliver zero drift.

# Links

- predecessor: 1-wrapper-path-vs-mode12.md
- related: 5-branch-alignment.md

# Todo

- [ ] Trace the gate conditions that lead to `disp=1` versus `disp=0`.
- [ ] Identify which recorded fields or live conditions those gates depend on.
- [ ] Correlate gate outcomes with harness PLAY diagnostics on a known cache or live probe.
- [ ] Write the narrowest plausible hypotheses for why dispatch is skipped.

# Evidence Targets

- `PLAY_EVENT_*` logs
- `tasPlayEventDispLog`
- `tasPlayEventGate*`
- `tasks/TAS-caves.asm` mode12 dispatch labels
- `tasks/drift-fix/docs/goal_and_branch.md`
- `tasks/drift-fix/docs/system_map.md`

# Results

Pending.

# Conclusion

Pending.

# Next Questions

- Which single gate should be attacked first to convert more wrapper-owned events into real dispatches?
