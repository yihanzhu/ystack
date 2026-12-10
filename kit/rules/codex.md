## Codex model routing

Codex uses these defaults when it delegates work, and Claude Code uses them for the
model and effort it sends to Codex. Explicit user choices and project requirements
override this table. Codex does not call another provider to follow Claude routing.

| Work | Model | Reasoning effort |
| --- | --- | --- |
| Coordination, architecture, diagnosis, independent review | `gpt-6.2-astra` | `high`; `xhigh` for critical safety or architecture decisions |
| Implementation under a clear plan | `gpt-6.2-sol` | `medium` |
| Small, isolated edits with clear acceptance checks | `gpt-6.2-sol` | `low` |
| Extraction, classification, structured log summaries | `gpt-6-luna` | `low` |

- Before dispatch, choose role, model and effort, and specify them explicitly. A role
  name does not select a model. Record the requested model and the model the runtime
  reports. If it reports none, say so instead of guessing.
- Keep the chosen coder model for revisions. On a failure, diagnose, clarify the plan
  or split the task; do not escalate automatically.
- Keep authors and independent reviewers separate. Astra does judgment. A reviewer does
  not write the fix.
  Summaries do not replace raw evidence, tests or acceptance gates.
- Use direct tools for hashes, counts, comparisons and status queries. Delegate only
  useful, bounded work. Do not create agents just to fill these tiers.
- If a model is unavailable, report it. Do not silently use another default.
