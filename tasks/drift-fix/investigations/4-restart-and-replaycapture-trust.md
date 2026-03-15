# Question

When is restart, focus, and `replayCapture` state trustworthy enough that drift metrics are meaningful?

# Why It Matters

Bad restart or stale replay pointers can manufacture nonsense drift numbers.

This question defines the boundary between "real drift evidence" and "environment failure."

# Links

- related: 1-wrapper-path-vs-mode12.md
- related: 5-branch-alignment.md

# Todo

- [ ] Map the restart path and identify the truly restart-sensitive hook sites.
- [ ] Define the signals that prove a fresh post-F5 replay state is valid.
- [ ] Identify the signals that should invalidate a drift run immediately.
- [ ] Summarize the minimum preconditions for trusting REC->PLAY comparisons.

# Evidence Targets

- `sendF5()` and related helpers in `tasks/drift-fix/_full_drift_test.lua`
- restart-sensitive hooks in `tasks/TAS-ui.lua`
- `replayCapture`
- `tasState+0x1C`
- `tasState+0x2C`
- frame-source diagnostics

# Results

Pending.

# Conclusion

Pending.

# Next Questions

- Which restart/focus failures are still worth fixing in code, and which should just hard-fail the run?
