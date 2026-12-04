#!/bin/bash
# Checks that check-findings.sh accepts good findings files and names each problem.
set -u
# A caller may set git variables. They must not point our git calls at the caller's repository.
for v in $(env | grep -o '^GIT_[A-Za-z0-9_]*'); do unset "$v"; done

root=$(cd "$(dirname "$0")/.." && pwd)
tool="$root/kit/skills/ystack-layer-pass/check-findings.sh"
scratch=$(mktemp -d) || { echo "not ok - mktemp -d failed" >&2; exit 1; }
[ -n "$scratch" ] && [ -d "$scratch" ] || { echo "not ok - no scratch directory" >&2; exit 1; }
trap 'rm -rf "$scratch"' EXIT
failures=0

pass() { echo "ok - $1"; }
fail() { echo "not ok - $1"; failures=$((failures + 1)); }

# Writes one finding. $1 ID, then optional overrides: NAME=VALUE. A VALUE of
# "-" drops the part. The default values are all valid.
finding() {
  local id=$1 part value name line
  shift
  echo "### $id: A title"
  for name in Now Gap Fix Layer Cost Recommendation; do
    case $name in
      Cost) value="small. No new dependency." ;;
      Recommendation) value="do" ;;
      *) value="text for $name" ;;
    esac
    for part in "$@"; do
      case $part in "$name="*) value=${part#*=} ;; esac
    done
    if [ "$value" != "-" ]; then
      line="- **$name**: $value"
      echo "$line"
    fi
  done
  for part in "$@"; do
    case $part in "Owner decision="*) echo "- **Owner decision**: ${part#*=}" ;; esac
  done
  echo
}

# expect NAME CODE PATTERN FILE [ARGS...]: runs the tool; checks exit code and
# that stderr matches PATTERN (use "" for no check).
expect() {
  local name=$1 code=$2 pattern=$3 file=$4 out got
  shift 4
  out=$("$tool" "$file" "$@" 2>&1)
  got=$?
  if [ "$got" != "$code" ]; then
    fail "$name (exit $got, want $code): $out"
  elif [ -n "$pattern" ] && ! printf '%s' "$out" | grep -Eq -- "$pattern"; then
    fail "$name (output lacks '$pattern'): $out"
  else
    pass "$name"
  fi
}

f="$scratch/f.md"

# A good file, with other headings, prose and an optional part.
{
  echo "# Review"
  echo "Some text."
  echo "## Layer 1: Design"
  echo "What holds today: nothing odd."
  finding D1 "Owner decision=pick one"
  echo "### C12: Another"
  echo "- **Now**: first line"
  echo "  continued line"
  echo "- **Gap**:"
  echo "  gap on the next line"
  echo "- **Fix**: f"
  echo "- **Layer**: 2"
  echo "- **Cost**: large - needs jq"
  echo "- **Recommendation**: do later. Cost is high."
  echo
  echo "#### Stays as it is"
  echo "- **Fix**: this is not inside a finding"
  finding P3
} > "$f"
expect "good file with extra headings and text" 0 "ok" "$f"

printf '# Only prose\n\nNo findings here.\n' > "$f"
expect "file with no findings" 1 "no findings" "$f"
printf '' > "$f"
expect "empty file" 1 "no findings" "$f"
{ echo "## D1: Wrong level"; echo "- **Now**: x"; } > "$f"
expect "a level-2 heading is not a finding" 1 "no findings" "$f"
{ echo "#### D1: Wrong level"; echo "- **Now**: x"; } > "$f"
expect "a level-4 heading is not a finding" 1 "no findings" "$f"

# IDs.
for id in D1 C2 V3 R4 P5 D12 C100; do
  finding "$id" > "$f"
  expect "ID $id is valid" 0 "" "$f"
done
for id in X1 D0 D01 d1 D DD1 D1x D-1 "D 1" 1D; do
  finding "$id" > "$f"
  expect "ID '$id' is bad" 1 "bad ID \"$id\"" "$f"
done
printf '### D1 no colon\n' > "$f"
finding D2 >> "$f"
expect "heading with a bad ID and no colon" 1 "bad ID" "$f"
for h in "### D1" "### D1:" "### D1:   "; do
  { echo "$h"; finding D1 | tail -n +2; } > "$f"
  expect "heading '$h' has no title" 1 "D1: the heading needs a colon and a title|bad ID" "$f"
done
{ echo "### D1:t"; finding D1 | tail -n +2; } > "$f"
expect "title without a space after the colon" 0 "" "$f"
{ finding D1; finding C1; finding D1; } > "$f"
expect "repeated ID" 1 "D1: ID repeats" "$f"
{ finding D1; finding D2 "Gap=-"; } > "$f"
expect "problem is named by the second finding" 1 "D2: missing part Gap" "$f"
expect "problem in second finding leaves no mention of the first" 1 "^check-findings: D2" "$f"

# Parts.
for name in Now Gap Fix Layer Cost Recommendation; do
  finding D1 "$name=-" > "$f"
  expect "missing part $name" 1 "D1: missing part $name" "$f"
  finding D1 "$name=" > "$f"
  expect "empty part $name" 1 "D1: empty part $name" "$f"
  finding D1 "$name=   " > "$f"
  expect "blank part $name" 1 "D1: empty part $name" "$f"
done
finding D1 "Owner decision=" > "$f"
expect "empty Owner decision" 1 "D1: empty part Owner decision" "$f"
finding D1 "Owner decision=ok" > "$f"
expect "filled Owner decision" 0 "" "$f"
{ finding D1; echo "- **Now**: again"; } > "$f"
expect "part given twice" 1 "D1: part Now given twice" "$f"
{ finding D1 "Owner decision="; echo "Prose after the finding."; } > "$f"
expect "a blank line ends a part, so later prose does not fill it" 1 "empty part Owner decision" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**:"; echo "  filled below"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "a continued line fills an empty part" 0 "" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Extra**: e"; echo "- **Gap**: g"; echo "- **Fix**: f"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "an unknown part is ignored" 0 "" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**:"; echo "- **Extra**: e"; echo "  tail of the unknown part"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "an unknown part ends the one before it" 1 "D1: empty part Fix" "$f"
finding D1 | sed 's/$/\r/' > "$f"
expect "CRLF line ends" 0 "" "$f"

# Cost.
for v in "small" "medium" "large" "small." "medium, one new dependency: jq" "large - rewrite" "small: none" "small— none" "medium, x"; do
  finding D1 "Cost=$v" > "$f"
  expect "Cost '$v'" 0 "" "$f"
done
for v in "huge" "smaller" "Small" "tiny small" "none" "mediumish" "- small" "small2" "small_x" "large9 - big" "small-ish" "medium0"; do
  finding D1 "Cost=$v" > "$f"
  expect "bad Cost '$v'" 1 "D1: Cost must start with small, medium or large" "$f"
done

# Recommendation.
for v in "do" "do later" "do not" "do." "do not." "do later." "do. A reason." "do not. It adds no check." "do - a reason" "do not - a reason" "do later -x" "do — a reason" "do not — a reason" "do – a reason" "do not— reason" "do not - a reason"; do
  finding D1 "Recommendation=$v" > "$f"
  expect "Recommendation '$v'" 0 "" "$f"
done
for v in "maybe" "do nothing" "doing" "do, because" "do later-ish" "do notable" "do it" "Do" "do or do not" "later" "not" "do:" "do- a reason" "do2" "do_it"; do
  finding D1 "Recommendation=$v" > "$f"
  expect "bad Recommendation '$v'" 1 "D1: Recommendation must be" "$f"
done

# Fenced code blocks hold no findings.
for fence in '```text' '```' '~~~' '````'; do
  { echo "$fence"; finding D1; echo "${fence%%[a-z]*}"; } > "$f"
  expect "finding inside a $fence fence does not count" 1 "no findings" "$f"
done
{ echo '```text'; finding D1; echo '```'; finding D2; } > "$f"
expect "a finding after a fence counts" 0 "" "$f"
{ echo '```text'; finding D1; echo '```'; finding D1; } > "$f"
expect "a fenced ID does not make a later one repeat" 0 "" "$f"
{ finding D1 "Fix="; echo '```'; echo "code line"; echo '```'; } > "$f"
expect "a fence does not fill an empty part" 1 "D1: empty part Fix" "$f"
{ printf '````\n'; finding D1; printf '```\n'; finding D2; } > "$f"
expect "a shorter fence does not close a longer one" 1 "no findings" "$f"
{ printf '```\n'; finding D1; printf '~~~\n'; finding D2; } > "$f"
expect "a fence of the other kind does not close a fence" 1 "no findings" "$f"
{ printf '~~~\n'; finding D1; printf '~~~\n'; finding D2; } > "$f"
expect "a tilde fence closes with tildes" 0 "" "$f"
{ printf '```\n'; finding D1; } > "$f"
expect "an unclosed fence hides the rest" 1 "no findings" "$f"

# A list item at the left margin ends a part.
for item in "- Unrelated item" "* Unrelated item" "+ Unrelated item" "1. Unrelated item" "2) Unrelated item"; do
  { echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**:"; echo "$item"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
  expect "empty Fix is not filled by '$item'" 1 "D1: empty part Fix" "$f"
done
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**:"; echo "- Unrelated item"; echo "  tail of the unrelated item"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "an unrelated item and its tail do not fill an empty part" 1 "D1: empty part Fix" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**:"; echo "  - nested item"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "an indented item continues a part" 0 "" "$f"

# Failure of the parser or of temporary files must not certify a file.
printf '# Only prose\n' > "$f"
out=$(PATH=/nonexistent /bin/bash "$tool" "$f" 2>&1); got=$?
if [ "$got" != 0 ] && ! printf '%s' "$out" | grep -q 'check-findings: ok'; then pass "missing awk is not certified"; else fail "missing awk is not certified (exit $got): $out"; fi
finding D1 > "$f"
out=$(PATH=/nonexistent /bin/bash "$tool" "$f" 2>&1); got=$?
if [ "$got" != 0 ] && ! printf '%s' "$out" | grep -q 'check-findings: ok'; then pass "missing awk is not certified for a good file"; else fail "missing awk is not certified for a good file (exit $got): $out"; fi
printf '# Only prose\n' > "$f"
out=$(TMPDIR=/no-such-directory /bin/bash "$tool" "$f" 2>&1); got=$?
if [ "$got" = 1 ] && printf '%s' "$out" | grep -q 'no findings'; then pass "no findings with unusable TMPDIR"; else fail "no findings with unusable TMPDIR (exit $got): $out"; fi
out=$(TMPDIR=/no-such-directory /bin/bash "$tool" --help 2>&1); got=$?
if { [ "$got" = 0 ] && printf '%s' "$out" | grep -q '### ID: title'; } || { [ "$got" != 0 ] && [ -n "$out" ]; }; then
  pass "--help with unusable TMPDIR prints help or fails loudly"
else
  fail "--help with unusable TMPDIR (exit $got): $out"
fi
# Each write to /dev/full fails. Where it is missing, stdout is closed. Linux
# needs /dev/full: bash 5 puts the here-document pipe on a closed fd 1.
help_unwritable() {
  if [ -w /dev/full ]; then "$tool" --help > /dev/full 2> /dev/null; else "$tool" --help >&- 2> /dev/null; fi
}
if ! help_unwritable; then pass "--help fails when it cannot write"; else fail "--help fails when it cannot write"; fi
# The test script itself must stop when mktemp fails.
if [ -z "${CHECK_FINDINGS_TEST_NESTED:-}" ]; then
  mkdir "$scratch/failbin" "$scratch/failcwd"
  printf '#!/bin/sh\nexit 1\n' > "$scratch/failbin/mktemp"
  chmod +x "$scratch/failbin/mktemp"
  out=$(cd "$scratch/failcwd" && CHECK_FINDINGS_TEST_NESTED=1 PATH="$scratch/failbin:$PATH" /bin/bash "$root/tests/check-findings.test.sh" 2>&1); got=$?
  if [ "$got" != 0 ] && [ -z "$(ls -A "$scratch/failcwd")" ]; then pass "test stops when mktemp fails"; else fail "test stops when mktemp fails (exit $got)"; fi
fi

# Usage and unreadable files.
expect "missing file" 2 "cannot read" "$scratch/nope.md"
expect "a directory is not readable" 2 "cannot read" "$scratch"
out=$("$tool" 2>&1); got=$?
if [ "$got" = 2 ]; then pass "no arguments"; else fail "no arguments (exit $got): $out"; fi
finding D1 > "$f"
expect "unknown option" 2 "unknown option" "$f" --nope
expect "--target without --base" 2 "go together" "$f" --target "$scratch"
expect "--base without --target" 2 "go together" "$f" --base abc1234
expect "--target without a value" 2 "needs a value" "$f" --target
out=$("$tool" "$f" "$f" 2>&1); got=$?
if [ "$got" = 2 ]; then pass "two files"; else fail "two files (exit $got): $out"; fi
out=$("$tool" --help 2>&1); got=$?
if [ "$got" = 0 ] && printf '%s' "$out" | grep -q '### ID: title' &&
  printf '%s' "$out" | grep -q 'Recommendation' && printf '%s' "$out" | grep -q 'Owner decision'; then
  pass "--help prints the format"
else
  fail "--help prints the format (exit $got)"
fi

# --target and --base.
repo="$scratch/repo"
mkdir "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email t@example.invalid
git -C "$repo" config user.name t
echo one > "$repo/a.txt"
git -C "$repo" add a.txt
git -C "$repo" commit -q -m one
head=$(git -C "$repo" rev-parse HEAD)
finding D1 > "$f"
expect "clean target, full SHA" 0 "" "$f" --target "$repo" --base "$head"
expect "clean target, 7-character prefix" 0 "" "$f" --target "$repo" --base "${head:0:7}"
expect "clean target, 12-character prefix" 0 "" "$f" --target "$repo" --base "${head:0:12}"
upper=$(printf '%s' "$head" | tr 'a-f' 'A-F')
expect "clean target, uppercase SHA" 0 "" "$f" --target "$repo" --base "$upper"
expect "prefix of 6 characters is too short" 1 "7 to 64 hex" "$f" --target "$repo" --base "${head:0:6}"
expect "base that is not hex" 1 "7 to 64 hex" "$f" --target "$repo" --base "zzzzzzzz"
expect "base longer than 64 characters" 1 "7 to 64 hex" "$f" --target "$repo" --base "${head}${head}0"
expect "empty target" 2 "not be empty|not empty" "$f" --target "" --base "$head"
expect "empty base" 2 "not be empty|not empty" "$f" --target "$repo" --base ""
(cd "$repo" && "$tool" "$f" --target "" --base "$head" > /dev/null 2>&1)
if [ $? = 2 ]; then pass "empty target from inside the checkout"; else fail "empty target from inside the checkout"; fi
other=$(printf '%s' "$head" | tr '0-9a-f' '1-9a-f0')
expect "wrong base" 1 "not base" "$f" --target "$repo" --base "$other"
expect "target that is not a work tree" 1 "not a git work tree" "$f" --target "$scratch/nope" --base "$head"
mkdir "$scratch/plain"
expect "plain directory" 1 "not a git work tree" "$f" --target "$scratch/plain" --base "$head"
mkdir "$scratch/empty"
git -C "$scratch/empty" init -q
expect "work tree without a commit" 1 "no HEAD commit" "$f" --target "$scratch/empty" --base "$head"

echo two > "$repo/b.txt"
expect "an untracked file does not count" 0 "" "$f" --target "$repo" --base "$head"
echo changed > "$repo/a.txt"
expect "edited tracked file" 1 "must change no code" "$f" --target "$repo" --base "$head"
git -C "$repo" add a.txt
expect "staged change" 1 "must change no code" "$f" --target "$repo" --base "$head"
git -C "$repo" checkout -q HEAD -- a.txt
expect "restored tree is clean again" 0 "" "$f" --target "$repo" --base "$head"
git -C "$repo" add b.txt
expect "staged new file" 1 "must change no code" "$f" --target "$repo" --base "$head"
git -C "$repo" commit -q -m two
expect "a later commit no longer matches the old base" 1 "not base" "$f" --target "$repo" --base "$head"
head2=$(git -C "$repo" rev-parse HEAD)
expect "the new commit matches" 0 "" "$f" --target "$repo" --base "$head2"
rm "$repo/a.txt"
expect "deleted tracked file" 1 "must change no code" "$f" --target "$repo" --base "$head2"
git -C "$repo" checkout -q -- a.txt
mkdir "$repo/sub"
expect "a sub-directory of a clean work tree" 0 "" "$f" --target "$repo/sub" --base "$head2"

# The check must not write the index, even when file times changed.
echo refresh > "$repo/a.txt"
git -C "$repo" commit -q -am refresh
head3=$(git -C "$repo" rev-parse HEAD)
touch -t 202001010000 "$repo/a.txt"
before=$(cksum < "$repo/.git/index")
expect "target with a changed file time" 0 "" "$f" --target "$repo" --base "$head3"
after=$(cksum < "$repo/.git/index")
if [ "$before" = "$after" ]; then pass "the check does not write the index"; else fail "the check does not write the index"; fi

# A 64-character SHA-256 HEAD is accepted.
if git init -q --object-format=sha256 "$scratch/repo256" 2> /dev/null; then
  git -C "$scratch/repo256" config user.email t@example.invalid
  git -C "$scratch/repo256" config user.name t
  echo one > "$scratch/repo256/a.txt"
  git -C "$scratch/repo256" add a.txt
  git -C "$scratch/repo256" commit -q -m one
  h256=$(git -C "$scratch/repo256" rev-parse HEAD)
  expect "SHA-256 full base" 0 "" "$f" --target "$scratch/repo256" --base "$h256"
  expect "SHA-256 prefix base" 0 "" "$f" --target "$scratch/repo256" --base "${h256:0:10}"
else
  pass "SHA-256 repositories are not supported by this git (skipped)"
fi

# Both kinds of problem show together.
printf '### D1: t\n' > "$f"
out=$("$tool" "$f" --target "$repo" --base "$other" 2>&1); got=$?
if [ "$got" = 1 ] && printf '%s' "$out" | grep -q 'missing part Now' && printf '%s' "$out" | grep -q 'not base'; then
  pass "file and target problems both show"
else
  fail "file and target problems both show (exit $got): $out"
fi

# Markdown structure that renders differently from the plain line.
bt=$(printf '\140')
ctl() { finding D1; }
{ echo '<!--'; ctl; echo '-->'; } > "$f"
expect "a finding inside an HTML comment does not count" 1 "no findings" "$f"
{ ctl; echo '<!--'; finding D1; echo '-->'; } > "$f"
expect "a finding heading inside an HTML comment fails" 1 "heading inside an HTML comment that opened at line 9" "$f"
{ echo '<!-- one line -->'; ctl; } > "$f"
expect "a one-line HTML comment ends on its own line" 0 "" "$f"
{ echo '<!--'; echo 'x'; echo '-->'; ctl; } > "$f"
expect "a finding after an HTML comment counts" 0 "" "$f"
{ ctl; echo "${bt}${bt}${bt}bash${bt}${bt}${bt}"; echo; echo '### C2: Missing every part'; } > "$f"
expect "three backticks in an inline code span are no fence" 1 "C2: missing part" "$f"
{ ctl; echo "~~~bash${bt}x${bt}"; echo '### C2: hidden'; echo '~~~'; } > "$f"
expect "a tilde fence may hold a backtick in its info line" 0 "" "$f"
{ ctl; echo; echo '  ### D1: duplicate'; } > "$f"
expect "a heading indented by two spaces counts" 1 "D1: ID repeats" "$f"
{ ctl; echo; echo '    ### D1: duplicate'; } > "$f"
expect "a heading indented by four spaces is code" 0 "" "$f"
{ finding D1 | sed 's/^### D1: A title$/### D1: ###/'; } > "$f"
expect "closing hashes leave no title" 1 "needs a colon and a title" "$f"
{ finding D1 | sed 's/^### D1: A title$/### D1: A title ##/'; } > "$f"
expect "closing hashes after a title are fine" 0 "" "$f"
for brk in '-' '---' '- - -' '***' '___' '*'; do
  { finding D1 Fix=- | sed 's/^- \*\*Layer\*\*/- **Fix**:\n'"$(printf '%s' "$brk" | sed 's/[*&\\]/\\&/g')"'\n- **Layer**/'; } > "$f"
  expect "empty Fix followed by '$brk'" 1 "empty part Fix" "$f"
done

# The wc command must not matter: a failing wc must not certify a file.
mkdir "$scratch/wcbin"
printf '#!/bin/sh\nexit 1\n' > "$scratch/wcbin/wc"
chmod +x "$scratch/wcbin/wc"
printf '# Only prose\n' > "$f"
out=$(PATH="$scratch/wcbin:$PATH" "$tool" "$f" 2>&1); got=$?
if [ "$got" = 1 ] && printf '%s' "$out" | grep -q 'no findings' && ! printf '%s' "$out" | grep -q 'check-findings: ok'; then
  pass "a failing wc does not certify a file"
else
  fail "a failing wc does not certify a file (exit $got): $out"
fi

# A base with a trailing newline is not a SHA.
finding D1 > "$f"
expect "base with a trailing newline" 1 "7 to 64 hex" "$f" --target "$repo" --base "$head3"$'\n'

# A file name with an equals sign is a file, not an awk assignment.
mkdir "$scratch/eq"
printf '# No findings\n' > "$scratch/eq/review=December.md"
out=$(cd "$scratch/eq" && "$tool" 'review=December.md' 2>&1 < "$f"); got=$?
if [ "$got" = 1 ] && printf '%s' "$out" | grep -q 'no findings'; then pass "a file name with = is read as a file"; else fail "a file name with = is read as a file (exit $got): $out"; fi

# git warnings on stderr must not count as tracked changes.
mkdir "$scratch/warnbin"
real_git=$(command -v git)
printf '#!/bin/sh\necho "warning: launcher noise" >&2\nexec "%s" "$@"\n' "$real_git" > "$scratch/warnbin/git"
chmod +x "$scratch/warnbin/git"
expect_path() { local out got; out=$(PATH="$scratch/warnbin:$PATH" "$tool" "$f" --target "$repo" --base "$head3" 2>&1); got=$?; if [ "$got" = 0 ]; then pass "git stderr noise does not block a clean target"; else fail "git stderr noise does not block a clean target: $out"; fi; }
expect_path

# A part that holds only an HTML comment is empty. A block quote is not content.
for name in Now Gap Fix Layer Cost Recommendation; do
  finding D1 "$name=<!-- pending -->" > "$f"
  expect "comment-only part $name is empty" 1 "D1: empty part $name" "$f"
  finding D1 "$name=<!-- a --> <!-- b -->" > "$f"
  expect "two comments in part $name are empty" 1 "D1: empty part $name" "$f"
  finding D1 "$name=" | sed "s/^- \*\*$name\*\*:.*/&\n> Separate quotation/" > "$f"
  expect "block quote after empty part $name is no content" 1 "D1: empty part $name" "$f"
done
finding D1 "Owner decision=<!-- pending -->" > "$f"
expect "comment-only Owner decision is empty" 1 "D1: empty part Owner decision" "$f"
finding D1 "Fix=real <!-- note --> text" > "$f"
expect "a comment beside text leaves the part filled" 0 "" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: <!-- start"; echo "  still comment -->"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "a comment over two lines makes the part empty" 1 "D1: empty part Fix" "$f"
# A blank line inside a comment must not end the comment.
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: <!-- TODO"; echo; echo "  Fill this in after review."; echo "  -->"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "a comment with a blank line inside makes the part empty" 1 "D1: empty part Fix" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: real <!-- TODO"; echo; echo "  more"; echo "  -->"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "text before a multiline comment still fills the part" 0 "" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: x"; echo "  more <!-- open"; echo; echo "- **Gap**: duplicate inside the comment"; echo "  -->"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "a continuation line can open a multiline comment" 0 "" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: f"; echo "> quote"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "a block quote after a filled part leaves it filled" 0 "" "$f"

# A comment opener inside a code span is no comment.
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: use \`<!--\` to open"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; echo "### D2: t2"; echo "- **Now**: n"; } > "$f"
expect "a code span with a comment opener hides no later finding" 1 "D2: missing part Gap" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: x <!-- never closed"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "an unclosed comment fails and names its line" 1 "comment opened at line 4 never closes" "$f"
{ echo "### D1: t"; echo "- **Now**: n"; echo "- **Gap**: g"; echo "- **Fix**: \`only code\`"; echo "- **Layer**: l"; echo "- **Cost**: small"; echo "- **Recommendation**: do"; } > "$f"
expect "a part that is only a code span counts as content" 0 "" "$f"

# A stray backtick inside a real comment must not hide the closer.
{ finding D1 "Recommendation=do. <!-- Remove the stray \` --> See \`parser\`."; echo "### D2: t"; echo "- **Now**: Look for \`-->\`."; } > "$f"
expect "a stray backtick in a comment hides no later finding" 1 "D2: missing part Gap" "$f"
# A double-backtick span keeps its opener inside the span.
{ finding D1 "Recommendation=do. Recognize \`\`<!--\`\`."; echo "### D2: t"; echo "- **Now**: Look for \`-->\`."; } > "$f"
expect "a double-backtick span with an opener hides no later finding" 1 "D2: missing part Gap" "$f"
{ finding D1 "Recommendation=do. \`\`a \` <!-- b\`\`."; echo "### D2: t"; echo "- **Now**: n"; } > "$f"
expect "a double-backtick span does not end at a single backtick" 1 "D2: missing part Gap" "$f"
{ finding D1 "Fix=<!-- a \` b -->"; } > "$f"
expect "a comment with a stray backtick is still a comment" 1 "D1: empty part Fix" "$f"
# Prose is not scanned. In Markdown, "<!--" with no "-->" outside an HTML
# block is plain text, so the next heading is still checked.
{ finding D1; echo "Review notes <!-- pending"; echo; echo "### D2: t"; echo "- **Now**: n"; } > "$f"
expect "an opener in standalone prose hides no later finding" 1 "D2: missing part Gap" "$f"
{ echo "Intro <!-- pending"; finding D1; } > "$f"
expect "an opener in prose before the first finding is plain text" 0 "" "$f"
{ finding D1 | sed '$d'; echo "> quote <!-- open"; } > "$f"
expect "an opener on a block quote line is plain text" 0 "" "$f"
{ finding D1 | sed '$d'; echo "- **Note**: x <!-- open"; } > "$f"
expect "an opener on an unknown part line is plain text" 0 "" "$f"
# Three prose forms that once hid D2. Each must now check D2.
d2() { echo "### D2: Check comment endings"; echo "- **Now**: The parser consumes \`-->\`."; }
{ finding D1; echo "    <!-- pending"; echo; d2; } > "$f"
expect "an indented code line with an opener hides no finding" 1 "D2: missing part Gap" "$f"
{ finding D1; echo 'Use \<!-- to start a comment.'; echo; d2; } > "$f"
expect "an escaped opener hides no finding" 1 "D2: missing part Gap" "$f"
{ finding D1; echo 'The example is `<!-- pending'; echo 'review`.'; echo; d2; } > "$f"
expect "a code span across a line break hides no finding" 1 "D2: missing part Gap" "$f"
# A stray opener in a part value fails when a finding heading follows inside it.
{ finding D1 'Fix=use <!-- to open'; echo "### D2: t"; echo "- **Now**: n"; } > "$f"
expect "a stray opener in a part value fails at the next heading" 1 "line 9: a finding heading inside an HTML comment that opened at line 4" "$f"
# An escaped opener in a part value is plain text. A fence after it must still pair.
{ finding D1 'Recommendation=do. Show how to render \<!-- literally.'; echo; echo '```markdown'; echo '\<!-- pending -->'; echo '```'; echo; d2; } > "$f"
expect "an escaped opener in a part value leaves the fence pairing intact" 1 "D2: missing part Gap" "$f"
finding D1 'Recommendation=do. Use \<!-- here.' > "$f"
expect "an escaped opener with no closer is no unclosed comment" 0 "" "$f"
{ finding D1; echo '\<!-- not a block'; echo; d2; } > "$f"
expect "a left-margin escaped opener opens no block" 1 "D2: missing part Gap" "$f"
# A fence that never closes hides the rest of the file.
{ finding D1; echo; echo '```'; echo 'code'; } > "$f"
expect "an unclosed fence after the last finding fails" 1 "a code fence opened at line 10 never closes; the lines after it are not checked" "$f"
# A real block comment around a finding fails on purpose.
{ echo '<!--'; finding D1; echo '-->'; } > "$f"
expect "a block comment around a finding fails on purpose" 1 "a finding heading inside an HTML comment that opened at line 1" "$f"

# A finding heading at another level would hide its parts. It fails.
{ finding D1; echo "#### V1: t"; echo "- **Now**: n"; } > "$f"
expect "a level-4 finding heading fails" 1 "line 9: a finding heading needs ### \\(level 3\\)" "$f"
{ finding D1; echo "## D2: t"; echo "- **Now**: n"; } > "$f"
expect "a level-2 finding heading fails" 1 "line 9: a finding heading needs ### \\(level 3\\)" "$f"
{ finding D1; echo "## Findings"; echo "#### Notes"; echo "text"; } > "$f"
expect "other headings at other levels still pass" 0 "" "$f"
{ finding D1; echo '```markdown'; echo "#### V1: t"; echo '```'; } > "$f"
expect "a wrong-level heading inside a fence is ignored" 0 "" "$f"

# A file with problems names them. It is no parser failure.
finding D1 "Fix=-" > "$f"
out=$("$tool" "$f" 2>&1)
if printf '%s' "$out" | grep -q 'missing part Fix' && ! printf '%s' "$out" | grep -q 'parser failed'; then
  pass "a problem is not reported as a parser failure"
else
  fail "a problem is not reported as a parser failure: $out"
fi

# A temp file may be denied. The check must then fail, never print ok.
printf '# No findings\n' > "$f"
for sh in /bin/bash bash; do
  command -v "$sh" > /dev/null || continue
  out=$(TMPDIR="$scratch/no-such-directory" "$sh" "$tool" "$f" 2>&1); got=$?
  if [ "$got" = 1 ] && printf '%s' "$out" | grep -q 'no findings' && ! printf '%s' "$out" | grep -q 'check-findings: ok'; then
    pass "no temp file: no findings fails under $sh"
  else
    fail "no temp file: no findings fails under $sh (exit $got): $out"
  fi
  finding D1 > "$f"
  out=$(TMPDIR="$scratch/no-such-directory" "$sh" "$tool" "$f" 2>&1); got=$?
  if [ "$got" = 0 ]; then pass "no temp file: a good file still passes under $sh"; else fail "no temp file: a good file still passes under $sh (exit $got): $out"; fi
  printf '# No findings\n' > "$f"
done
if grep -n '<<' "$tool" | grep -v "cat << 'USAGE'" | grep -q .; then
  fail "the check path has a here-string or here-document"
else
  pass "the check path has no here-string or here-document"
fi

# The template in SKILL.md must pass the check when copied as it is.
awk '/^```text$/ {on=1; next} /^```$/ {if (on) exit} on' "$root/kit/skills/ystack-layer-pass/SKILL.md" > "$f"
expect "the SKILL.md template passes the check" 0 "" "$f"

# The skill names the script.
if grep -q 'check-findings.sh' "$root/kit/skills/ystack-layer-pass/SKILL.md"; then
  pass "SKILL.md names check-findings.sh"
else
  fail "SKILL.md names check-findings.sh"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
