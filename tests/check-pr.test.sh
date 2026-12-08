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
mkdir -p "$repo/scripts" "$repo/tests" "$repo/docs" "$repo/kit/skills/ystack-x" "$repo/.github/workflows"
for f in README.md docs/b.md scripts/a.sh tests/a.test.sh kit/install.sh kit/skills/ystack-x/SKILL.md \
  kit/skills/ystack-x/run.sh .github/workflows/ci.yml; do
  echo one > "$repo/$f"
done
git -C "$repo" add -A
git -C "$repo" commit -q -m base
git -C "$repo" branch base

branch text sh -c 'echo two >> README.md'
branch code sh -c 'echo two >> scripts/a.sh'
(cd "$repo" && echo three >> README.md && git commit -q -am 'code, second commit')
branch kit-md sh -c 'echo two >> kit/skills/ystack-x/SKILL.md'
branch kit-script sh -c 'echo two >> kit/skills/ystack-x/run.sh'
branch kit-data sh -c 'echo {} > kit/skills/ystack-x/data.json'
branch kit-install sh -c 'echo two >> kit/install.sh'
branch deleted git rm -q tests/a.test.sh
branch renamed-out git mv scripts/a.sh docs/a.sh
branch renamed-in git mv docs/b.md scripts/b.md
branch workflow sh -c 'echo two >> .github/workflows/ci.yml'
branch claude sh -c 'mkdir .claude && echo one > .claude/settings.json'
branch githooks sh -c 'mkdir .githooks && echo one > .githooks/pre-commit'

head_id=$(git -C "$repo" rev-parse --short=12 code)
first_id=$(git -C "$repo" rev-parse --short=12 code~1)
full_id=$(git -C "$repo" rev-parse code)
base_id=$(git -C "$repo" rev-parse --short=12 base)
upper_id=$(printf '%s' "$head_id" | tr a-f A-F)
text_id=$(git -C "$repo" rev-parse --short=12 text)
md_id=$(git -C "$repo" rev-parse --short=12 kit-md)

heading='## Review'
reviewer='Codex reviewed it. The runtime reported gpt-6.2-astra.'
findings='No open findings.'
# A complete PR text for a code change that names commit $1.
reviewed() {
  printf 'Title\n\nRoadmap step 11. check.sh passed on %s.\n\n%s\n\n%s\n' "$head_id" "$heading" "$reviewer"
  printf 'Reviewed commit: %s.\n\n%s\n' "$1" "$findings"
}
# PR text $1 with a line that names the checks and commit $2 of the branch.
ran() { printf '%s\n\nscripts/check.sh passed on %s.\n' "$1" "$2"; }
# Replaces each line equal to $1 with $2, where \n starts a new line.
swap() { awk -v old="$1" -v new="$2" '$0 == old { print new; next } { print }'; }

# The roadmap step.
expect 'a text change with a roadmap step passes' 0 'PR text complete' text \
  < <(ran $'Title\n\nRoadmap step 11: one line.' "$text_id")
expect 'a step in the title counts' 0 '' text < <(ran $'Fix a line (step 11, K3)\n\nBody.' "$text_id")
expect 'a step in parentheses in the body does not count' 1 'names no roadmap step' text \
  <<< $'Fix wording\n\nAn example (step 11).'
expect '"Roadmap step: N" counts' 0 '' text < <(ran $'Title\n\nRoadmap step: 10, the checks.' "$text_id")
expect '"Roadmap: step N" counts' 0 '' text < <(ran $'Title\n\nRoadmap: step 10, the checks.' "$text_id")
expect '"Roadmap" and a number is not a step' 1 'names no roadmap step' text \
  <<< $'Title\n\nRoadmap 2026 is long.'
expect 'a ROADMAP.md line is not a roadmap step' 1 'names no roadmap step' text \
  <<< $'Title\n\n`ROADMAP.md` step 11 lists kit changes.'
expect '"No roadmap step fits" counts' 0 '' text \
  < <(ran $'Title\n\nNo roadmap step fits. This follows step 10.' "$text_id")
expect 'a bare step number is not a roadmap step' 1 'names no roadmap step' text \
  <<< $'Title\n\nThis follows step 10.'
expect 'a step in an HTML comment does not count' 1 'names no roadmap step' text \
  <<< $'Title\n\n<!-- Roadmap step 11. -->'

# The checks and the commit they ran on.
expect 'a text without the checks fails' 1 'which checks ran' text <<< $'Title\n\nRoadmap step 11.'
expect 'checks without a commit fail' 1 'which checks ran' text \
  <<< $'Title\n\nRoadmap step 11. scripts/check.sh passed.'
expect 'a commit without the check name fails' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11. The checks passed on %s.\n' "$text_id")
expect 'a commit of another branch does not count' 1 'which checks ran' text \
  < <(ran $'Title\n\nRoadmap step 11.' "$head_id")
expect 'a base commit does not count' 1 'which checks ran' text < <(ran $'Title\n\nRoadmap step 11.' "$base_id")
expect 'the checks in an HTML comment do not count' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n<!-- check.sh passed on %s. -->\n' "$text_id")
expect 'a statement in the title counts' 0 '' text \
  < <(printf 'check.sh on %s\n\nRoadmap step 11.\n' "$text_id")
expect 'merge-check.sh is not check.sh' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11. merge-check.sh passed on %s.\n' "$text_id")
expect 'a statement over two lines of a paragraph counts' 0 '' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\nscripts/check.sh passed\non %s.\n' "$text_id")
# shellcheck disable=SC2016 # The backquotes are Markdown, not a command.
expect 'a list item counts' 0 '' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- `scripts/check.sh` passed on %s.\n' "$text_id")
expect 'the checks and the commit in two list items fail' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- scripts/check.sh passed.\n- Commit %s.\n' "$text_id")
expect 'check.sh.log is not check.sh' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11. Attached scripts/check.sh.log for %s.\n' "$text_id")
expect 'a statement does not run into a heading' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\nscripts/check.sh passed.\n## Notes\nCommit %s.\n' "$text_id")
expect 'a statement does not run into a rule line' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\nscripts/check.sh passed.\n***\nCommit %s.\n' "$text_id")
expect 'table rows are apart' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n| scripts/check.sh | passed |\n| Commit | %s |\n' "$text_id")
expect 'a table row counts' 0 '' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n| Check | Result |\n| --- | --- |\n| scripts/check.sh | passed on %s |\n' "$text_id")
# shellcheck disable=SC2016 # The backquotes are Markdown, not a command.
expect 'a statement does not run into code' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\nscripts/check.sh passed.\n```\n%s\n```\n' "$text_id")
expect 'an unchecked task item does not count' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- [ ] Run scripts/check.sh on %s.\n' "$text_id")
expect 'a later paragraph of an unchecked task item does not count' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- [ ] Before the merge:\n\n  scripts/check.sh passes on %s.\n' "$text_id")
expect 'a checked task item counts' 0 '' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- [ ] Ask for a review.\n- [x] Ran scripts/check.sh on %s.\n' "$text_id")
expect 'a paragraph after an unchecked task item counts' 0 '' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- [ ] Ask for a review.\n\nscripts/check.sh passed on %s.\n' "$text_id")
expect 'a table without outer pipes keeps rows apart' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\nCheck | Result\n--- | ---\nscripts/check.sh | passed locally\nlint | passed on %s\n' "$text_id")
# shellcheck disable=SC2016 # The backquotes are Markdown, not a command.
expect 'code under an unchecked task item does not count' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n- [ ] Run before the merge:\n\n  ```sh\n  scripts/check.sh # on %s\n  ```\n' "$text_id")
expect 'a commit in a heading does not carry to its list' 1 'which checks ran' text \
  < <(printf 'Title\n\nRoadmap step 11.\n\n## Checks run on %s\n\n- scripts/check.sh passed.\n' "$text_id")
expect 'a commit only in the review does not count' 1 'which checks ran' code \
  < <(reviewed "$head_id" | swap "Roadmap step 11. check.sh passed on $head_id." \
    'Roadmap step 11.\n\n## Testing\n\nscripts/check.sh passed.')

# The review section.
expect 'a code change with a full review passes' 0 'PR text complete' code < <(reviewed "$head_id")
expect 'an earlier commit on the branch counts' 0 '' code < <(reviewed "$first_id")
expect 'a full commit ID counts' 0 '' code < <(reviewed "$full_id")
expect 'an upper-case commit ID counts' 0 '' code < <(reviewed "$upper_id")
expect 'a code change without a review fails' 1 'a section headed' code \
  <<< $'Title\n\nRoadmap step 11.'
out=$(cd "$repo" && "$check" base code "$scratch/pr.txt" 2>&1)
if [[ $out != *scripts/* ]]; then
  echo 'ok - the message names no file'
else
  echo "not ok - the message names no file: $out"
  failures=$((failures + 1))
fi
expect 'a review without the reported model fails' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" 'Codex looked.')
expect 'a reported model with no name fails' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" 'The runtime reported.')
expect '"reportedly" is not "reported"' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" 'The runtime reportedly failed.')
expect 'a review without open findings fails' 1 'the open findings' code \
  < <(reviewed "$head_id" | swap "$findings" 'Done.')
expect '"Open findings:" with no list fails' 1 'the open findings' code \
  < <(reviewed "$head_id" | swap "$findings" 'Open findings:')
expect '"Open findings, not fixed:" with no list fails' 1 'the open findings' code \
  < <(reviewed "$head_id" | swap "$findings" 'Open findings, not fixed:')
expect 'a comment is no list of open findings' 1 'the open findings' code \
  < <(reviewed "$head_id" | swap "$findings" 'Open findings:\n<!-- none yet -->')
expect '"Open findings:" and a list counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$findings" 'Open findings:\n\n- A gap.')
expect '"Open findings: none." counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$findings" 'Open findings: none.')
expect 'a base commit is not a reviewed commit' 1 'the reviewed commit' code < <(reviewed "$base_id")
expect 'an unknown commit ID fails' 1 'the reviewed commit' code < <(reviewed 0123456789ab)
expect 'a commit of another branch fails' 1 'the reviewed commit' code \
  < <(reviewed "$(git -C "$repo" rev-parse --short=12 text)")

# Where the section is.
expect 'a lower-case heading counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" '## independent Review')
expect 'an "Independent review" heading counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" '## Independent review')
expect 'a level-3 heading does not count' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" '### Review')
expect 'a heading with more words does not count' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" '## Review checklist')
expect 'a title is not the heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" '' | swap 'Title' '## Review')
expect 'a section in an HTML comment does not count' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "<!--\\n$heading" | swap "$findings" "$findings\\n-->")
expect 'a comment marker in fenced code hides nothing' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`html\\n<!--\\n\`\`\`\\n\\n$heading")
expect 'a fence marker in a comment opens no fence' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "<!--\\n\`\`\`\\n-->\\n\\n$heading")
expect 'a comment after a closed fence still hides' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\ncode\\n\`\`\`\\n<!--\\n$heading" |
    swap "$findings" "$findings\\n-->")
expect 'a shorter fence leaves a comment marker as text' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\`\\n\`\`\`\\n<!--\\n\`\`\`\`\\n$heading")
expect 'a fence of the other character leaves a comment marker as text' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\n~~~\\n<!--\\n\`\`\`\\n$heading")
expect 'text after a comment on its line counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$reviewer" "<!-- note --> $reviewer")
expect 'a deeper heading stays in the section' 0 '' code \
  < <(reviewed "$head_id" | swap "$reviewer" "### Round 1\\n\\n$reviewer")
expect 'a heading of the same level ends the section' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" "## Notes\\n\\n$reviewer")
expect 'a heading in fenced code is not a heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\n$heading\\n\`\`\`")
expect 'a one-line code span opens no fence' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`example\`\`\`\\n\\n$heading")
expect 'a comment after a one-line code span still hides' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$reviewer" "\`\`\`example\`\`\`\\n\\n<!--\\n$reviewer" |
    swap "$findings" "$findings\\n-->")
expect 'a review after a closed fence counts' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\ncode\\n\`\`\`\\n\\n$heading")
expect 'a comment in fenced code does not end the section' 0 '' code \
  < <(reviewed "$head_id" | swap "$reviewer" "\`\`\`sh\\n# a shell comment\\n\`\`\`\\n$reviewer")
expect 'a fence of the other character does not close it' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\n~~~\\n$heading\\n\`\`\`")
expect 'a shorter fence does not close a longer one' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\`\\n\`\`\`\\n$heading\\n\`\`\`\`")
expect 'a heading after a comment on its line is no heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "<!-- note -->$heading")
expect 'a heading on the line where a comment ends is no heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "<!--\\nnote\\n-->$heading")
expect 'a heading split by a comment is no heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" '#<!-- note --># Review')
expect 'a comment in a heading leaves the heading' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" '## <!-- note -->Review')
expect 'a heading inside a comment is no heading' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "<!--\\n## note --> $heading")
expect 'an empty heading ends the section' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" "$heading\\n\\n##")
expect 'an open comment in a heading is heading text' 1 'a section headed' code \
  < <(reviewed "$head_id" | swap "$heading" '## Review <!-- note\n-->')
expect 'a fence after a comment on its line opens no fence' 1 'The runtime reported' code \
  < <(reviewed "$head_id" | swap "$heading" "$heading\\n<!-- -->\`\`\`\\n## Other")
expect 'a fence line with text after it does not close the fence' 0 '' code \
  < <(reviewed "$head_id" | swap "$heading" "\`\`\`\\n\`\`\` x\\n<!--\\n\`\`\`\\n\\n$heading")
expect 'a fence line with text after it does not end the section' 0 '' code \
  < <(reviewed "$head_id" | swap "$reviewer" "\`\`\`\\n\`\`\` x\\n## Other\\n\`\`\`\\n$reviewer")

# What counts as code.
expect 'a kit Markdown change is text' 0 '' kit-md < <(ran $'Title\n\nRoadmap step 11.' "$md_id")
for kind in kit-script kit-data kit-install deleted renamed-out renamed-in workflow claude githooks; do
  expect "$kind counts as code" 1 'a section headed' "$kind" <<< $'Title\n\nRoadmap step 11.'
done

# Errors.
real_git=$(command -v git)
mkdir -p "$scratch/bin"
printf '#!/bin/sh\ncase "$*" in *feedfacefeed*) exit 128 ;; esac\nexec "%s" "$@"\n' "$real_git" > "$scratch/bin/git"
chmod +x "$scratch/bin/git"
printf 'Title\n\nRoadmap step 11. check.sh passed on feedfacefeed.\n' > "$scratch/pr.txt"
out=$(cd "$repo" && PATH="$scratch/bin:$PATH" "$check" base text "$scratch/pr.txt" 2>&1)
if [ $? -eq 2 ] && [[ $out == *'cannot read the commit'* ]]; then
  echo 'ok - a Git error while reading a commit is an error'
else
  echo "not ok - a Git error while reading a commit is an error: $out"
  failures=$((failures + 1))
fi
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
