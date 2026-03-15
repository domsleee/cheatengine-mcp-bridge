# Question

Which branch should be treated as the authoritative mainline, and what repo surfaces must be aligned together?

# Why It Matters

The repo still contains multiple implied "main branches."

Until those are aligned, it is too easy to compare results from different semantics and draw the wrong conclusion.

# Links

- related: 1-wrapper-path-vs-mode12.md
- related: 4-restart-and-replaycapture-trust.md

# Todo

- [ ] Compare the effective defaults and claims in `_full_drift_test.lua`, `_drift_regression_suite.lua`, `goal_and_branch.md`, and the experimental handoff.
- [ ] Define one mainline branch and one comparison branch explicitly.
- [ ] List the files and settings that must be changed together when mainline alignment happens.
- [ ] Write a minimal alignment plan that preserves evidence from older branches without mixing them into mainline evaluation.

# Evidence Targets

- `tasks/drift-fix/_full_drift_test.lua`
- `tasks/drift-fix/_drift_regression_suite.lua`
- `tasks/drift-fix/docs/goal_and_branch.md`
- `tasks/drift-fix/experiments/agent-loop/agent_loop_memory.md`
- `tasks/drift-fix/docs/acceptance_criteria.md`

# Results

Pending.

# Conclusion

Pending.

# Next Questions

- Once the mainline branch is chosen, which harness defaults and docs should be updated first?
