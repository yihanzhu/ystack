# Roadmap

This is the order of work toward [NORTH_STAR.md](NORTH_STAR.md). Each step is one
or a few small PRs. Each PR has one concern.

## Done

1. New purpose: `NORTH_STAR.md` and this file (#840).
2. Park the run-anywhere work at the tag `archive/run-anywhere` (#841).
3. Guard: blocked terms and secrets (#842, #843).
4. Guard: only the owner's text is an instruction (#844).
5. Guard: no machine-specific configuration (#845).
6. Move the kit from ymemory: rules and skills (#846, #847).
7. Rewire installation: `kit/install.sh` for Claude Code and Codex (#846).
8. Write down the layer pass: `kit/skills/ystack-layer-pass` (#849).
9. Site merge gate: closed without a gate. The owner does not buy GitHub Pro, so
   the site's private repository cannot enforce a rule set. The owner merges every
   site PR, and the site's PR 290 closes unmerged.
10. ystack's own layer pass: checks and written rules for this repo (#851 to #865).
11. A second codebase: the kit needed six changes for the first two codebases
    (#867, #868, #871 to #874) and none for the third.
12. New north star: the software factory.
14. Spec, stop rules and report: `kit/skills/ystack-factory`, and the merge gate counts
    the budget of a version.

## Next

ystack comes first: steps 13 to 15 finish its parts. Step 16 uses them. Steps 13 to 16
fit in the limit of 10 PRs in `NORTH_STAR.md`.

13. Merge gate: code that is already merged reads the checks and the reviewer's
    result, and the forge merges. A test shows that the agents' access cannot change
    or bypass the gate, or forge a review result. The merge section of
    `kit/skills/ystack-layer-pass` says which rules hold in a factory codebase.
15. New-project template: the checks and the merge gate are there from the first
    commit. Before this step, the owner says what the first product is, because its
    stack decides the template.
16. Build the first version of that product with existing tools. This is the test of
    the factory. The agents work in a session on the owner's computer. Try Codex for the
    review of the finished version.
17. Website copy for the new purpose, after the first version works. Until then the
    site describes north star E.

## ystack merges

- ystack has no merge kinds. Every file here is a kind the owner always sees: gate
  files, written rules or site copy. So every ystack PR needs the owner's OK.
- Revisit this only if a frequent kind of change appears that a check could judge.

## Owner to-do

- Confirm that every machine with the kit ran `kit/install.sh` after #846. Then
  the removal of the parked yshifu command can leave `kit/install.sh` and its tests.
- Before step 15, set the monthly spending limit, the accounts that the factory may use,
  and whether product code is public. The merge gate works only for public code: below
  the Enterprise plan, GitHub has no owner approval for a run in a private repository.
- To finish step 13, take the admin login off each computer where agents work, and give
  agents a fine-grained GitHub token. It writes code, pull requests, issues, workflow
  files and workflow runs. It has no access to administration, deployments, environments
  or secrets. Then the test in step 13 runs with this token.

## Not planned

- Adapters for other agent harnesses, Git forges or CI systems.
- Portability, sandbox and execution-environment proofs.
- Automating the layer pass.
- A separate agent identity on GitHub (P2), unless the test in step 13 shows a need
  for it. Text that agents write on GitHub shows as the owner's account.
