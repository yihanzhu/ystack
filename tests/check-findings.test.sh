#!/bin/bash
# Checks that check-findings.sh accepts good findings files and names each problem.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
tool="$root/kit/skills/ystack-layer-pass/check-findings.sh"
scratch=$(mktemp -d)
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
expect "heading without a colon" 1 "bad ID" "$f"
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
for v in "small" "medium" "large" "small." "medium, one new dependency: jq" "large - rewrite" "small: none"; do
  finding D1 "Cost=$v" > "$f"
  expect "Cost '$v'" 0 "" "$f"
done
for v in "huge" "smaller" "Small" "tiny small" "none" "mediumish" "- small"; do
  finding D1 "Cost=$v" > "$f"
  expect "bad Cost '$v'" 1 "D1: Cost must start with small, medium or large" "$f"
done

# Recommendation.
for v in "do" "do later" "do not" "do." "do not." "do later." "do. A reason." "do not. It adds no check." "do - a reason" "do not - a reason" "do later -x" "do — a reason" "do not — a reason" "do – a reason" "do not— reason"; do
  finding D1 "Recommendation=$v" > "$f"
  expect "Recommendation '$v'" 0 "" "$f"
done
for v in "maybe" "do nothing" "doing" "do, because" "do later-ish" "do notable" "do it" "Do" "do or do not" "later" "not" "do:"; do
  finding D1 "Recommendation=$v" > "$f"
  expect "bad Recommendation '$v'" 1 "D1: Recommendation must be" "$f"
done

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
expect "prefix of 6 characters is too short" 1 "7 to 40 hex" "$f" --target "$repo" --base "${head:0:6}"
expect "base that is not hex" 1 "7 to 40 hex" "$f" --target "$repo" --base "zzzzzzzz"
expect "base longer than 40 characters" 1 "7 to 40 hex" "$f" --target "$repo" --base "${head}0"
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

# Both kinds of problem show together.
printf '### D1: t\n' > "$f"
out=$("$tool" "$f" --target "$repo" --base "$other" 2>&1); got=$?
if [ "$got" = 1 ] && printf '%s' "$out" | grep -q 'missing part Now' && printf '%s' "$out" | grep -q 'not base'; then
  pass "file and target problems both show"
else
  fail "file and target problems both show (exit $got): $out"
fi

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
