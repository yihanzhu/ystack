# ystack

The owner's software factory: the owner says what they want, and it keeps building.
Its first product is [Snow Watch](https://github.com/yihanzhu/snow-watch). This repo holds
these parts.

- **The kit** is what the owner carries to every codebase: working preferences,
  how work is split between models, and development skills.
- **The layer pass** goes over a codebase one layer at a time: design, checks,
  verification, written rules, and last a person. Only what no layer can answer
  reaches the owner.
- **The new-project template** starts a new codebase with its checks, its merge gate and
  its rules for agents.
- **The merge gate** lets a change into a new codebase only when the checks pass and
  a reviewer that the gate itself starts finds no problem. No person clicks merge. The
  owner approves only changes to the spec, the rules, the gate or files that are not text.
- **The factory skill** takes the owner's request to a version that the owner can try:
  a one-page spec, one yes, the work, and a report. The spec holds a budget. The gate
  counts it and stops the version when it is used.

Read [`NORTH_STAR.md`](NORTH_STAR.md) for the purpose and rules, and
[`ROADMAP.md`](ROADMAP.md) for the order of work. Agents read
[`AGENTS.md`](AGENTS.md).

## What is here

Each script, hook and test says what it does in its header. These rows give the
limits that a header does not show.

| Path | What it does |
| --- | --- |
| `.claude/hooks/no-merge-guard.sh` | Blocks PR merges, pushes to `main`, and changes to rulesets, branch protection, the default branch, Actions secrets and variables, or repository settings, in Claude Code's Bash tool. |
| `.claude/hooks/owner-only-guard.sh` | Blocks Claude Code's Bash and WebFetch tools from reading issue and PR text directly. Titles pass as data. |
| `.claude/hooks/outside-files-guard.sh` | Blocks Claude Code from printing or editing the term list, and from editing the installed kit copies. |
| `scripts/gh-read.sh` | Reads an issue or PR, and hides text from accounts other than the owner's. Titles show for every item, as data. |
| `.githooks/` | Scans each commit and its message, scans and checks each push, and refreshes an installed kit after a pull that merges or fast-forwards in the main checkout. They run only after `git config core.hooksPath .githooks`. |
| `.github/workflows/ci.yml` | The `ci` check that the `ystack-main-gate` ruleset requires for `main`. A PR can change this file, so the owner reads workflow changes closely. |
| `template/` | The files of a new codebase. `scripts/new-product.sh` puts them into a new folder. |
| `template/.github/gate/` | The merge gate of a new codebase. The owner runs `scripts/gate-setup.sh` once for each codebase, and only from this repo: an agent can change a copy in the codebase. ystack itself does not use this gate. The gate starts after each CI run. An agent starts it with `gh workflow run gate.yml --ref main` when its PR waits and no run of the gate works. The status `gate` on the commit can name a time to wait for. |

Claude Code runs the `.claude/hooks/` scripts only in sessions opened in a ystack
checkout, and runs them from the owner's main checkout. A merged change to a hook
is live only after that checkout is updated. The kit hook runs in each Claude Code
session on the machine unless hooks are off, from the checkout that installed it.

## Install the kit

On each machine, clone this repo to `~/git/ystack` (another place works too), then run:

```bash
cd ~/git/ystack && kit/install.sh && git config core.hooksPath .githooks && scripts/get-gitleaks.sh
```

A work computer installs only this repo.

## The agents' computer

Agents build products on a computer where the only GitHub login is a fine-grained token of
the owner. The token names only the repositories of the factory. It writes contents, pull
requests, issues, workflow files and Actions, and it reads commit statuses. It has no
access to administration, deployments, environments or secrets. In Claude Code's user
settings on that computer, deny rules take away the browser, the connectors, and the tools
that start cloud tasks or reach sessions on other computers. The owner's list of private
terms is not there: its `~/.config/ystack/blocked-terms.txt` holds one made-up word. No
check there or in CI finds these terms, so a session that starts work there must leave
private details out of what it sends. A new computer, or a token with other rights, needs
the test under "Agent access" in `NORTH_STAR.md` first.

## Earlier work

Earlier work is parked at the tag `archive/run-anywhere`. See [`NORTH_STAR.md`](NORTH_STAR.md).
