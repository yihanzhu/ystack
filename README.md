# ystack

The owner's kit, and a layer-by-layer pass over each codebase.

- **The kit** is what the owner carries to every codebase: working preferences,
  how work is split between models, and development skills. Claude Code and
  Codex load it from this repo.
- **The layer pass** goes over a codebase one layer at a time: design, checks,
  verification, written rules, and last a person. Only what no layer can answer
  reaches the owner.

Read [`NORTH_STAR.md`](NORTH_STAR.md) for the purpose and rules, and
[`ROADMAP.md`](ROADMAP.md) for the order of work. Agents read
[`AGENTS.md`](AGENTS.md).

## What is here

| Path | What it does |
| --- | --- |
| `NORTH_STAR.md` | The purpose, its rules and the done signal. |
| `kit/rules/` | The owner's working preferences and model routing, loaded by Claude Code and Codex. |
| `kit/skills/` | Development skills, linked for both agents. |
| `kit/hooks/codex-dispatch.sh` | A Claude Code hook in the user settings. It blocks a Codex request without `--model` and `--effort` at its start, asks the owner about a model and effort that no row of the routing table holds, and names the model and effort to the owner. |
| `kit/install.sh` | Installs the kit on this machine. Safe to run again. |
| `ROADMAP.md` | The order of work. |
| `AGENTS.md` | Rules and checks for agents in this repo. `CLAUDE.md` imports it. |
| `.claude/hooks/no-merge-guard.sh` | Blocks Claude Code from merging PRs, pushing to `main`, and changing rulesets, branch protection, the default branch, Actions secrets and variables, or repository settings. |
| `.claude/hooks/owner-only-guard.sh` | Blocks Claude Code from reading issue and PR text directly. |
| `.claude/hooks/outside-files-guard.sh` | Blocks Claude Code from printing or editing the term list, and from editing the installed kit copies. |
| `scripts/gh-read.sh` | Runs `kit/skills/ystack-layer-pass/gh-read.sh`, which reads an issue or PR and hides text from accounts other than the owner's. |
| `scripts/check-public.sh` | Blocks the owner's blocked terms, secrets, chat share links and machine-specific values. The term list is never committed. |
| `scripts/check.sh` | Runs every check in this repo: shellcheck, the tests and the public-repo tree scan. |
| `scripts/check-pr.sh` | Checks that a PR names its roadmap step, and that a PR that changes code states its independent review. CI runs it on each PR's text. |
| `scripts/get-gitleaks.sh` | Gets the pinned secret scanner and checks its digest. |
| `.githooks/` | Runs the public-repo check before each commit. Before each push, scans the new commits and runs every check. Refreshes the kit after each pull. |
| `tests/` | Tests for the checks. |
| `.github/workflows/ci.yml` | The `ci` check that the `ystack-main-gate` ruleset requires for `main`. A PR can change this file, so the owner reads workflow changes closely. |
| `website/` | The landing page at ystack.yihanzhu.com. |

Claude Code runs the `.claude/hooks/` scripts only in sessions opened in a ystack
checkout, and runs them from the owner's main checkout. A merged change to a hook
is live only after that checkout is updated. The kit hook runs in each Claude Code
session on the machine unless hooks are off, from the checkout that installed it.

## Install the kit

On each machine, clone this repo to `~/git/ystack` (another place works too), then run:

```bash
cd ~/git/ystack && kit/install.sh && git config core.hooksPath .githooks && scripts/get-gitleaks.sh
```

`kit/install.sh` adds a marked block to `~/.claude/CLAUDE.md` and to `~/.codex/AGENTS.md`,
links the kit skills, and adds the kit hook to `~/.claude/settings.json`. When that entry must
change, it writes `settings.json` again in jq's layout and keeps every other setting. It
needs `jq`, and a problem with `settings.json` stops the whole install. It also removes kit skill links whose folder is gone, and the
parked yshifu command in `~/.claude/commands`. It changes nothing else. The first install is always this manual
run. After that, a `git pull` that merges or fast-forwards in this checkout refreshes it. `kit/install.sh --check` says whether it is current.
A work computer installs only this repo.

## Earlier work

Earlier work is parked at the tag `archive/run-anywhere`. See [`NORTH_STAR.md`](NORTH_STAR.md).
