# Question

What exact semantic boundary does natural input cross that `source2 + mode12 + useRecArgs=1` still fails to reproduce perfectly?

# Why It Matters

This is the highest-value question in the repo.

If we cannot name the first real divergence between natural REC semantics and mode12 PLAY semantics, drift work stays speculative.

# Links

- follow-on: 3-mode12-dispatch-gates.md
- related: 5-branch-alignment.md

# Todo

- [ ] Trace one natural input transition from the Supreme loop through the Win32 wrapper and into gameplay-visible key state.
- [ ] Trace the corresponding mode12 PLAY transition for the same kind of event.
- [ ] Identify the first point where REC and PLAY differ in args, ordering, gating, or side effects.
- [ ] Write down the specific addresses, cave labels, and logs that prove the divergence.

# Evidence Targets

- `Supreme.exe+0x55920`
- `Supreme.exe+0x55980`
- `HMG_Cetsup_Win32.dll+0x1B40`
- `HMG_Cetsup_Win32.dll+0x1830`
- `HMG_Cetsup_Win32.dll+0x3940`
- `HMG_Cetsup_Win32.dll+0x3980`
- mode12-related labels in `tasks/TAS-caves.asm`
- PLAY event diagnostics in `tasks/drift-fix/_full_drift_test.lua`

# Results

Pending.

# Conclusion

Pending.

# Next Questions

- If the wrapper path is not the first divergence, what earlier state or gate actually is?
