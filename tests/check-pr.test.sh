#!/bin/bash
# Checks scripts/check-pr.sh against a scratch repository with one branch per
# kind of change.
set -u
export LC_ALL=C

check="$(git rev-parse --show-toplevel)/scripts/check-pr.sh"
scratch=$(mktemp -d) || exit 2
trap 'rm -rf "$scratch"' EXIT
repo=$scratch/repo
failures=0

# Runs the check on base...$4 with the PR text from stdin. $1 name, $2 wanted
# exit, $3 text the output must hold ("" for none).
expect() {
  local name=$1 want=$2 needle=$3 head=$4 out got
  cat > "$scratch/pr.txt"
  out=$(cd "$repo" && "$check" base "$head" "$scratch/pr.txt" 2>&1)
  got=$?
  if [ "$got" -ne "$want" ]; then
    echo "not ok - $name: exit $got, want $want"
    printf '%s\n' "$out" | sed 's/^/#   /'
    failures=$((failures + 1))
  elif [ -n "$needle" ] && ! printf '%s\n' "$out" | grep -q -F -- "$needle"; then
    echo "not ok - $name: the output lacks '$needle'"
    printf '%s\n' "$out" | sed 's/^/#   /'
    failures=$((failures + 1))
  else
    echo "ok - $name"
  fi
}

# Makes branch $1 from base with one commit that runs the rest as a command.
branch() {
  local name=$1
  shift
  if ! { git -C "$repo" checkout -q -b "$name" base && (cd "$repo" && "$@") &&
    git -C "$repo" add -A && git -C "$repo" commit -q -m "$name"; }; then
    echo "not ok - setup of $name"
    exit 1
  fi
}

git init -q "$repo"
git -C "$repo" config user.name test
git -C "$repo" config user.email test@example.invalid
mkdir -p "$repo/scripts" "$repo/tests" "$repo/kit/skills/ystack-x" "$repo/.github/workflows"
for f in README.md scripts/a.sh tests/a.test.sh kit/install.sh kit/skills/ystack-x/SKILL.md \
  kit/skills/ystack-x/run.sh .github/workflows/ci.yml; do
  echo one > "$repo/$f"
done
git -C "$repo" add -A
git -C "$repo" commit -q -m base
git -C "$repo" branch base

branch text sh -c 'echo two >> README.md'
branch code sh -c 'echo two >> scripts/a.sh && echo two >> tests/a.test.sh'
(cd "$repo" && echo three >> README.md && git commit -q -am 'code, second commit')
branch kit-md sh -c 'echo two >> kit/skills/ystack-x/SKILL.md'
branch kit-script sh -c 'echo two >> kit/skills/ystack-x/run.sh'
branch kit-install sh -c 'echo two >> kit/install.sh'
branch deleted git rm -q tests/a.test.sh
branch renamed sh -c 'mkdir docs && git mv scripts/a.sh docs/a.sh'
branch workflow sh -c 'echo two >> .github/workflows/ci.yml'
branch claude sh -c 'mkdir .claude && echo one > .claude/settings.json'
branch githooks sh -c 'mkdir .githooks && echo one > .githooks/pre-commit'

head_id=$(git -C "$repo" rev-parse --short=12 code)
first_id=$(git -C "$repo" rev-parse --short=12 code~1)
full_id=$(git -C "$repo" rev-parse code)
base_id=$(git -C "$repo" rev-parse --short=12 base)

heading='## Review'
reviewer='Codex reviewed it. The runtime reported gpt-6.2-astra.'
findings='No open findings.'
# A complete PR text for a code change that names commit $1.
reviewed() {
  printf 'Title\n\nRoadmap step 11.\n\n%s\n\n%s\n' "$heading" "$reviewer"
  printf 'Reviewed commit: %s.\n\n%s\n' "$1" "$findings"
}
# Replaces each line equal to $1 with $2, where \n starts a new line.
swap() { awk -v old="$1" -v new="$2" '$0 == old { print new; next } { print }'; }

expect 'a text change with a roadmap step passes' 0 'PR text complete' text \
  <<< $'Title\n\nRoadmap step 11: one line.'
expect 'a step in the title counts' 0 '' text <<< $'Fix a line (step 11, K3)\n\nBody.'
expect '"Roadmap step: N" counts' 0 '' text <<< $'Title\n\nRoadmap step: 10, the checks.'
expect '"Roadmap: step N" counts' 0 '' text <<< $'Title\n\nRoadmap: step 10, the checks.'
expect 'a ROADMAP.md line is not a roadmap step' 1 'names no roadmap step' text \
  <<< $'Title\n\n`ROADMAP.md` step 11 lists kit changes.'
expect '"No roadmap step fits" counts' 0 '' text \
  <<< $'Title\n\nNo roadmap step fits. This follows step 10.'
expect 'a bare step number is not a roadmap step' 1 'names no roadmap step' text \
  <<< $'Title\n\nThis follows step 10.'

expect 'a code change with a full review passes' 0 'PR text complete' code < <(reviewed "$head_id")
expect 'an earlier commit on the branch counts' 0 '' code < <(reviewed "$first_id")
expect 'a full commit ID counts' 0 '' code < <(reviewed "$full_id")
expect 'a code change without a review fails' 1 'a section headed' code \
  <<< $'Title\n\nRoadmap step 11.'
expect 'the message names the first code path' 1 '(scripts/a.sh)' code <<< $'Title\n\nRoadmap step 11.'
expect 'a review without the reported model fails' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" 'Codex looked.')
expect 'a review without open findings fails' 1 'the open findings' code \
  < <(reviewed "$head_id" | swap "$findings" 'Done.')
expect 'a base commit is not a reviewed commit' 1 'the reviewed commit' code < <(reviewed "$base_id")
expect 'an unknown commit ID fails' 1 'the reviewed commit' code < <(reviewed 0123456789ab)
expect 'a commit of another branch fails' 1 'the reviewed commit' code \
  < <(reviewed "$(git -C "$repo" rev-parse --short=12 text)")
expect 'a lower-case, deeper heading counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" '### independent Review')
expect 'an "Independent review" heading counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" '## Independent review')
expect 'a "Reviewer notes" heading does not count' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" '## Reviewer notes')
expect 'a deeper heading stays in the section' 0 '' code \
  < <(reviewed "$head_id" | swap "$reviewer" "### Round 1\\n\\n$reviewer")
expect 'a heading of the same level ends the section' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" "## Notes\\n\\n$reviewer")
expect 'a heading in fenced code is not a heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\n$heading\\n\`\`\`")
expect 'a comment in fenced code does not end the section' 0 '' code \
  < <(reviewed "$head_id" | swap "$reviewer" "\`\`\`sh\\n# a shell comment\\n\`\`\`\\n$reviewer")
expect 'a fence of the other character does not close it' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\n~~~\\n$heading\\n\`\`\`")
expect 'a shorter fence does not close a longer one' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\`\\n\`\`\`\\n$heading\\n\`\`\`\`")

expect 'a kit Markdown change is text' 0 '' kit-md <<< $'Title\n\nRoadmap step 11.'
for kind in kit-script:kit/skills/ystack-x/run.sh kit-install:kit/install.sh \
  deleted:tests/a.test.sh renamed:scripts/a.sh workflow:.github/workflows/ci.yml \
  claude:.claude/settings.json githooks:.githooks/pre-commit; do
  expect "${kind%%:*} counts as code" 1 "(${kind#*:})" "${kind%%:*}" <<< $'Title\n\nRoadmap step 11.'
done

out=$(cd "$repo" && "$check" base code "$scratch/none.txt" 2>&1)
if [ $? -eq 2 ] && [[ $out == *'cannot read'* ]]; then
  echo 'ok - an unreadable PR text file is an error'
else
  echo "not ok - an unreadable PR text file is an error: $out"
  failures=$((failures + 1))
fi
out=$(cd "$repo" && "$check" no-such-ref code /dev/null 2>&1)
if [ $? -eq 2 ] && [[ $out == *'cannot read the commits'* ]]; then
  echo 'ok - an unknown commit is an error'
else
  echo "not ok - an unknown commit is an error: $out"
  failures=$((failures + 1))
fi
if ! { git -C "$repo" checkout -q --orphan unrelated && git -C "$repo" commit -q -m unrelated; }; then
  echo 'not ok - setup of unrelated'
  exit 1
fi
out=$(cd "$repo" && "$check" base unrelated "$scratch/pr.txt" 2>&1)
if [ $? -eq 2 ] && [[ $out == *'cannot list the files'* ]]; then
  echo 'ok - a branch with no merge base is an error'
else
  echo "not ok - a branch with no merge base is an error: $out"
  failures=$((failures + 1))
fi
out=$(cd "$repo" && "$check" base code 2>&1)
if [ $? -eq 2 ] && [[ $out == usage:* ]]; then
  echo 'ok - two arguments are a usage error'
else
  echo "not ok - two arguments are a usage error: $out"
  failures=$((failures + 1))
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
