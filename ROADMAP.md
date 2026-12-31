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
13. Merge gate: `template/.github` and `scripts/gate-setup.sh` (#896). With the token of the
    agents' computer, a test could not change or bypass the gate, or forge a review result.
14. Spec, stop rules and report: `kit/skills/ystack-factory`, and the merge gate counts
    the budget of a version (#895, #897).
15. New-project template: `template/` and `scripts/new-product.sh`. The first product is in
    Python, so the template is too.
16. First product: [Snow Watch](https://github.com/yihanzhu/snow-watch), version 1. After the
    yes, it took 11 PRs and no decision of the owner. Codex and a second Claude agent
    reviewed the finished version.

## Next

17. Website copy for the new purpose. Until then the site describes north star E.

## ystack merges

- ystack has no merge kinds. Every file here is a kind the owner always sees: gate
  files, written rules or site copy. So every ystack PR needs the owner's OK.
- Revisit this only if a frequent kind of change appears that a check could judge.

## Owner to-do

- Confirm that every machine with the kit ran `kit/install.sh` after #846. Then
  the removal of the parked yshifu command can leave `kit/install.sh` and its tests.
- Set the monthly spending limit and the accounts that the factory may use. `NORTH_STAR.md`
  asks for both before the first product. Snow Watch started without them, because it costs
  nothing. Until they are set, no product may cost money.
- Keep product code public. Below the Enterprise plan, GitHub has no owner approval for a
  run in a private repository, so the merge gate cannot work there.

## Not planned

- Adapters for other agent harnesses, Git forges or CI systems.
- Portability, sandbox and execution-environment proofs.
- Automating the layer pass.
- A separate agent identity on GitHub (P2). Step 13 showed no need for it. Text that
  agents write on GitHub shows as the owner's account.
