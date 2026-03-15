# Drift Investigations

This folder is for bounded deep-dive questions, not general notes.

Conventions:

- use numbered files like `1-topic.md`, `2-topic.md`
- keep one primary question per file
- use `# Links` to point at predecessor, follow-on, or related investigations
- keep the section headings stable so Codex can update them in place
- reserve `99-next-steps.md` for the final synthesis pass

Required sections for numbered investigations:

- `# Question`
- `# Why It Matters`
- `# Links`
- `# Todo`
- `# Evidence Targets`
- `# Results`
- `# Conclusion`
- `# Next Questions`

Linking rule:

- any investigation filename mentioned in a file can act as a chain link
- the runner treats those referenced investigation files as linked context for that investigation
- use simple bullets like `- predecessor: 1-wrapper-path-vs-mode12.md` or `- follow-on: 6-some-new-question.md`

Runner:

- `run_investigations.nu` executes the numbered files sequentially
- it uses `codex exec --dangerously-bypass-approvals-and-sandbox` as the current CLI equivalent of the old `codex --yolo` style
- `--iterations <n>` repeats the numbered investigation pass `n` times before the final synthesis step
- after the numbered files, it updates `99-next-steps.md`

Suggested usage:

```text
nu tasks/drift-fix/investigations/run_investigations.nu
```

Dry run:

```text
nu tasks/drift-fix/investigations/run_investigations.nu --dry-run
```

Repeated passes:

```text
nu tasks/drift-fix/investigations/run_investigations.nu --iterations 3
```
