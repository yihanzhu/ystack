---
name: ystack-factory
description: Build a product for the owner, or its next version, from what the owner says they want. Write a one-page spec, get the owner's one yes, do the work inside the spec and its budget, and end with a report. Use it when the owner asks for new software, or for a change to a product, in a factory codebase. It does not change how other codebases work.
---

# Factory

Input: what the owner says they want, in this session. Output: a version that the owner can try, and a report.

YSTACK is the checkout that `git -C SKILL_FOLDER rev-parse --show-toplevel` prints, where SKILL_FOLDER is this skill's folder. Read "What the owner decides" and "Rules" in `YSTACK/NORTH_STAR.md` first. They hold for each step here.

Between the request and the version, the owner gives one yes and answers no question. This skill gives no permission to merge, to change settings or to use another account.

## 1. Write the spec

Write `SPEC.md` in the form below. It fits on one page, and a person who does not write code can read it.

```text
# Spec: NAME, version N

One sentence: who uses it, and for what.

## Does
1. One thing that the product does. In a later version, start each new item with "New:".

## Leaves out
- A thing that somebody could expect, and that this version does not do.

## Done when
- What to do with the finished product, and the result that shows it works.

## How to open it
What the owner does to try it, from nothing to the running product.

## Choices
- What the request did not say, and the reading that this spec takes.

Budget: 30 PRs and 7 days.
```

- Take the simplest reading of an unclear request, and write it under Choices.
- Describe the whole product as it is after this version. The reviewer of each change sees only this spec, so what it does not name is outside.
- Make each item under Does small enough for one PR.
- Give each item a line under Done when.
- Keep the budget line as it is. Only the owner raises it.
- In a public codebase, do not quote the owner's message, and leave out private details.

## 2. Get the one yes

Show the spec in this session, in the owner's language, together with the one step that is the yes:

- **First version.** Make the new codebase on the owner's computer, as the list below says. The owner then runs the two commands under it.
- **Later version.** Open a PR that changes `SPEC.md`, and the protected files that this version needs, such as `.github/ci.sh` or `AGENTS.md`. Name those changes in the spec. When its CI passes, run `gh workflow run owner.yml --ref main -f pr=NUMBER`. The owner opens that run on GitHub and approves it. Until then the status `gate` on this PR fails, because only the owner's run can land it. Ignore that, also when it says that the budget is used.

To make a new codebase:

1. Run `YSTACK/scripts/new-product.sh FOLDER "NAME"`, and add `SPEC.md`.
2. Fill in `AGENTS.md` and `README.md`. `AGENTS.md` holds what an agent must know and cannot see in the code, such as an agreement with another repository. After the yes, a change to `AGENTS.md`, or to a file in `.github`, waits for the next spec.
3. For a language other than Python, change the code rule in `AGENTS.md` and the test command in `.github/ci.sh`. Try it in a copy of the folder: commit a program without a test there. `ci.sh` must fail because no test ran. Some test tools pass when they find no test, such as `node --test`. Then let the command first check that a test file is there.
4. Put all of it in one commit, and run `bash .github/ci.sh`. It checks only the last commit.

The owner runs these two commands in their own terminal. An agent never does, because they need a login that can administer a repository:

```bash
gh repo create OWNER/REPOSITORY --public --source FOLDER --push
YSTACK/scripts/gate-setup.sh OWNER/REPOSITORY
```

Fill them in, and say what they do. The first one publishes the spec. Over HTTPS it needs a login with the scope `workflow`, and `gh auth status` shows the scopes. The second one turns the merge gate on, and its header says what the owner needs for it. Then the owner adds the repository to the token of the agents' computer. "The agents' computer" in `YSTACK/README.md` says what that is.

Work on the version starts only after the yes: the merge gate is on, or the owner's run put the new spec on `main`. When the owner wants a change to the spec, change it and show it again. Words in the session do not replace the step.

## 3. Do the work

After the first yes, all work in the codebase runs on the agents' computer, also the PR with the spec of a later version. When the login of this session can administer the codebase, start a session there, and only read the codebase here. GitHub can list the workflow `ci.yml` as deleted after the setup. The first push brings it back.

Each item is one PR with one commit on the current `main`. Keep one PR open at a time. Run the codebase's checks before each push. The gate starts when CI ends, reviews the PR and merges it. Read its answer in the status `gate` on the commit:

| The status says | Do this |
| --- | --- |
| The review found problems, or the PR needs a new commit or a rebase | Correct it in the same PR. Amend its one commit on the current `main`, and push with `--force-with-lease`. |
| The PR is stuck, or this is its third commit that failed, for any reason | Close the PR. Leave the item out. Open no other PR for it. |
| A time to start the gate again | Start it after that time, with `gh workflow run gate.yml --ref main`. |
| Nothing, or that the review runs, and no run of `gate.yml` waits or works | CI ended before the PR was open, or the run failed. Start the gate in the same way. |
| The budget is used | Stop all work on the version. Go to step 5. |
| Something else | Do what it says. |

- Do only what the spec says. An idea outside it goes into the report.
- A change to a protected file, such as the rules or CI, waits for the next spec. Leave it out.

## 4. Check the version

When each item is done or left out, a reviewer that wrote none of the version opens it as the spec says, and does each line under Done when. Use a model from another provider when there is one. A line of a left-out item goes into the report. Correct what else fails, in new PRs inside the same budget. Then the reviewer does all lines again on the new `main`, because no other step runs the product. An item that fails for the third time is left out.

The version is not ready when a left-out item is its main function, or protects access or data.

## 5. Report

End each version and each stop with this report in the session, in the owner's language. Put the same text in a new issue of the codebase, where the next session finds it.

```text
Version N of NAME: ready to try / stopped, because REASON.
Open it: the steps from the spec.
Done: each item, in a few words.
Left out: each item, and why.
Choices: what the factory decided that the spec did not say.
Next: the ideas that were outside this spec.
Used: PRs and days, of the budget in the spec.
```

Take Done and Used from the gate's log, not from memory. This prints the merged PRs, the PRs that count, and the days of the current version:

```bash
git fetch -q origin gate-log && git show FETCH_HEAD:log.jsonl | jq -c -s '
  .[([.[].new_spec == true] | rindex(true)) // 0:] | {merged: [.[] | select(.result == "clean").pr],
  reviewed: (reduce .[] as $e ([]; if $e.result == "started" then . + [$e.pr]
    elif $e.result == "down" then .[:-1] else . end) | unique),
  days: ((now - ([.[] | select(.new_spec or .result == "started").time][0] // now)) / 86400 | floor)}'
```

- With no branch `gate-log`, no PR had a review, and no day counts.
- Left out is each item that is not merged, or that the last check of the version refused. Give the reason.
- Say what nobody checked.
- The issue is public when the codebase is. Do not quote the owner's message, and leave out private details.
- Do not ask for more budget. The ideas start nothing: only the owner's next request starts a new spec.
