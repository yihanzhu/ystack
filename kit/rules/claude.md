## Claude model routing

Use these defaults when Claude Code delegates work (subagents, workflows). Explicit user
choices and project requirements win. Use Codex only as the Codex plugin section says.

| Work | Model (alias) | Effort |
| --- | --- | --- |
| Coordination, architecture, diagnosis, independent review | Opus (`opus`) | `high`; `xhigh` for critical safety or architecture decisions |
| The hardest long-horizon problems, only when Opus is not enough | Fable (`fable`) | `high` |
| Implementation under a clear plan | Sonnet (`sonnet`) | `medium` |
| Small, isolated edits with clear acceptance checks | Sonnet (`sonnet`) | `low` |
| Extraction, classification, structured log summaries | Haiku (`haiku`) | `low` |

- Choose model and effort before dispatch and set them explicitly. Keep the chosen
  coder model for revisions. Diagnose a failure; do not escalate automatically.
- Keep authors and independent reviewers separate.
- Use direct tools for hashes, counts, comparisons and status queries. Do not create
  agents just to fill these tiers.

## Codex plugin

When the Codex plugin (`codex@openai-codex`) is installed, use Codex on your own
initiative. The owner talks only to Claude.

- Use Codex for an independent review of a non-trivial code change before you report it
  done, for a second diagnosis when you are stuck, and for large implementation work
  that can run in parallel.
- Do not use Codex for questions, small edits or quick work.
- Send work through the `codex:codex-rescue` agent. Start each prompt with `--model` and
  `--effort` from one row of the routing table in codex.md; a kit hook checks this.
  Reviews and diagnosis are read-only.
- Do not let Codex review code that Codex wrote.
- Tell the owner the model that the runtime reports.

@codex.md
