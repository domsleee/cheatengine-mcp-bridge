# Question

Which REC fields are true ground truth, and which fields are rebuilt, derived, or only diagnostic?

# Why It Matters

The playback branch can only be evaluated correctly if we know which recorded values are authoritative.

If we confuse live-captured fields with rebuilt or convenience fields, we can "fix" the wrong surface.

# Links

- related: 1-wrapper-path-vs-mode12.md
- related: 3-mode12-dispatch-gates.md

# Todo

- [ ] Map the key REC event fields to their live writers.
- [ ] Separate live-captured values from cache rebuild output.
- [ ] Identify the minimum REC fields required for a valid acceptance playback.
- [ ] Flag any fields that look like legacy baggage rather than current semantic requirements.

# Evidence Targets

- `tasks/drift-fix/_full_drift_test.lua`
- `tasks/TAS-caves.asm`
- `tasks/drift-fix/docs/tas_state_map.md`
- REC cache format under `tasks/drift-fix/caches/`
- `__ftRebuildEventsFromTransitions`

# Results

Pending.

# Conclusion

Pending.

# Next Questions

- Which REC fields must mode12 consume directly, and which can be ignored without violating semantics?
