#!/bin/bash
# Checks that the merge check passes a PR only when it is open, aimed at the
# default branch of the repository, on the reviewed commit, green, not behind
# main, and (with --approval) approved by another account. It must never
# merge. A fake gh on PATH returns saved JSON.
set -u

root=$(git rev-parse --show-toplevel)
script="$root/kit/skills/ystack-layer-pass/merge-check.sh"
scratch=$(mktemp -d) || exit 1
# A failed setup must stop the test: an empty path would aim cleanup at "/".
[ -n "$scratch" ] && [ -d "$scratch" ] || { echo "not ok - no scratch directory"; exit 1; }
trap 'rm -rf "${scratch:?}"' EXIT
failures=0

pass() { echo "ok - $1"; }
fail() { echo "not ok - $1"; failures=$((failures + 1)); }

# The fake gh answers "gh api [flags] ENDPOINT [--jq EXPR]" from a file named
# after the endpoint (slashes become underscores, the query string is
# dropped): NAME.json is the body, NAME.err makes the call fail. A file can
# hold several JSON documents, like the pages of --paginate.
mkdir -p "$scratch/bin"
cat > "$scratch/bin/gh" <<'STUB'
#!/bin/bash
echo "$*" >> "$FIX/calls"
[ "$1" = api ] || exit 9
shift
ep='' method=GET filter='' pages=''
while [ $# -gt 0 ]; do
  case $1 in
    --method) method=$2; shift 2 ;;
    --paginate) pages=1; shift ;;
    --jq) filter=$2; shift 2 ;;
    -*) echo "unexpected flag $1" >&2; exit 9 ;;
    *) ep=$1; shift ;;
  esac
done
[ "$method" = GET ] || exit 9
key=$(printf '%s' "${ep%%\?*}" | tr '/' '_')
# NAME.raw is sent as it is, even when it is not valid JSON.
[ -f "$FIX/$key.raw" ] && { cat "$FIX/$key.raw"; exit 0; }
if [ -f "$FIX/$key.err" ] || [ ! -f "$FIX/$key.json" ]; then
  if [ -f "$FIX/$key.json" ]; then
    if [ -n "$filter" ]; then jq -r "$filter" "$FIX/$key.json"; else cat "$FIX/$key.json"; fi
  fi
  echo "gh: failed (HTTP 500)" >&2
  exit 1
fi
# Without --paginate only the first page comes back.
if [ -n "$filter" ]; then jq -r "$filter" "$FIX/$key.json"
elif [ -n "$pages" ]; then cat "$FIX/$key.json"
else jq -c -n 'input' "$FIX/$key.json"; fi
STUB
chmod +x "$scratch/bin/gh"

R=repos_o_r
SHA=abcdef0123456789abcdef0123456789abcdef01
OLD=1111111111111111111111111111111111111111

# $1 state, $2 base repo, $3 base ref, $4 head sha.
pr_json() {
  jq -n --arg state "$1" --arg repo "$2" --arg ref "$3" --arg sha "$4" \
    '{state: $state, base: {ref: $ref, repo: {full_name: $repo}}, head: {sha: $sha}}'
}

# $1 name, $2 status, $3 conclusion (or null).
run_json() {
  jq -n --arg n "$1" --arg s "$2" --argjson c "$3" '{name: $n, status: $s, conclusion: $c}'
}

# Like run_json, with an id and an app id: $4 id, $5 app id.
run_json_id() {
  jq -n --arg n "$1" --arg s "$2" --argjson c "$3" --argjson i "$4" --argjson a "$5" \
    '{id: $i, name: $n, status: $s, conclusion: $c, app: {id: $a}}'
}

# $1 login, $2 state, $3 commit id.
review_json() {
  jq -n --arg l "$1" --arg s "$2" --arg c "$3" '{user: {login: $l}, state: $s, commit_id: $c}'
}

# Starts a case that passes: open PR, one green run, one green status, not
# behind, an approval by another account on the head commit.
setup() {
  FIX="$scratch/fix-$1"
  rm -rf "${FIX:?}"
  mkdir -p "$FIX"
  export FIX
  pr_json open o/r main "$SHA" > "$FIX/${R}_pulls_7.json"
  echo '{"default_branch":"main"}' > "$FIX/$R.json"
  jq -n --argjson r "$(run_json build completed '"success"')" '{total_count: 1, check_runs: [$r]}' \
    > "$FIX/${R}_commits_${SHA}_check-runs.json"
  echo '[{"context":"ci/x","state":"success"}]' > "$FIX/${R}_commits_${SHA}_statuses.json"
  echo '{"behind_by":0,"ahead_by":3}' > "$FIX/${R}_compare_main...${SHA}.json"
  echo '{"login":"agent"}' > "$FIX/user.json"
  jq -n --argjson a "$(review_json owner APPROVED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
}

# Removes one fixture file of the current case.
drop() { rm -f "${FIX:?}/$1"; }

# Sets the check runs of the case. Arguments are run JSON objects.
set_runs() {
  jq -n '{check_runs: $ARGS.positional}' --jsonargs "$@" > "$FIX/${R}_commits_${SHA}_check-runs.json"
}

# The script must write no file: mktemp fails and TMPDIR is unusable.
printf '#!/bin/bash\nexit 1\n' > "$scratch/bin/mktemp"
chmod +x "$scratch/bin/mktemp"

go() {
  out=$(PATH="$scratch/bin:$PATH" TMPDIR="$scratch/no-such-dir" "$script" "$@" 2> "$scratch/stderr")
  rc=$?
  errtext=$(cat "$scratch/stderr")
}

# $1 name, $2 expected exit, $3 text that stderr must hold (empty: none).
expect() {
  if [ "$rc" -ne "$2" ]; then
    fail "$1: exit $rc, wanted $2"
    printf '%s\n%s\n' "$out" "$errtext" | sed 's/^/    /'
  elif [ "$2" -ne 0 ] && [ -n "$out" ]; then
    fail "$1: stdout is not empty on failure: $out"
  elif [ -n "$3" ] && ! printf '%s' "$errtext" | grep -q -F -- "$3"; then
    fail "$1: stderr lacks: $3"
    printf '%s\n' "$errtext" | sed 's/^/    /'
  else
    pass "$1"
  fi
}

good() { go --repo o/r --pr 7 --reviewed "$SHA" "$@"; }

# Success prints exactly one line.
setup ok
good
if [ "$rc" -eq 0 ] && [ "$out" = "gh pr merge 7 --repo o/r --squash --match-head-commit $SHA" ] && [ -z "$errtext" ]; then
  pass 'success prints the one merge command'
else
  fail "success prints the one merge command: rc=$rc out=$out err=$errtext"
fi

for method in merge rebase; do
  good --method "$method"
  if [ "$out" = "gh pr merge 7 --repo o/r --$method --match-head-commit $SHA" ]; then
    pass "--method $method"
  else
    fail "--method $method: $out"
  fi
done

# A prefix of 7 or more characters names the head commit. The command holds the full SHA.
go --repo o/r --pr 7 --reviewed "${SHA:0:7}"
expect_line() { if [ "$out" = "$2" ]; then pass "$1"; else fail "$1: $out $errtext"; fi; }
expect_line 'a 7 character prefix' "gh pr merge 7 --repo o/r --squash --match-head-commit $SHA"
go --repo o/r --pr 7 --reviewed "$(printf '%s' "${SHA:0:12}" | tr '[:lower:]' '[:upper:]')"
expect 'an upper-case prefix' 0 ''
go --repo o/r --pr 7 --reviewed "abcdef1"
expect 'a prefix that differs' 1 'head moved since the review'
go --repo o/r --pr 7 --reviewed "abcdef0123456789abcdef0123456789abcdef0"
expect 'a longer prefix that differs from the head by its last digit' 0 ''

# Head moved: only the SHA differs. The checks are not read.
good_moved() { go --repo o/r --pr 7 --reviewed "$OLD"; }
# The checks are not read when the head moved, so a missing check fixture is fine.
drop "${R}_commits_${SHA}_check-runs.json"
good_moved
expect 'head moved' 1 'merge-check: head moved since the review'
if [ "$(printf '%s\n' "$errtext" | wc -l | tr -d ' ')" -eq 1 ]; then pass 'head moved is the only reason'; else fail 'head moved is the only reason'; fi

# A closed PR, a merged PR (the API says closed), another base repository, another base branch.
setup closed
pr_json closed o/r main "$SHA" > "$FIX/${R}_pulls_7.json"
good
expect 'closed PR' 1 'not open'
setup other-repo
pr_json open fork/r main "$SHA" > "$FIX/${R}_pulls_7.json"
good
expect 'PR into another repository' 1 'base repository is fork/r'
pr_json open O/R main "$SHA" > "$FIX/${R}_pulls_7.json"
good
expect 'repository name in another case' 0 ''
setup other-base
pr_json open o/r release "$SHA" > "$FIX/${R}_pulls_7.json"
good
expect 'PR to another base' 1 'targets release, not main'
# The default branch is read from the repository, not assumed to be main.
echo '{"default_branch":"trunk"}' > "$FIX/$R.json"
pr_json open o/r trunk "$SHA" > "$FIX/${R}_pulls_7.json"
echo '{"behind_by":0}' > "$FIX/${R}_compare_trunk...${SHA}.json"
good
expect 'the default branch is trunk' 0 ''
pr_json open o/r main "$SHA" > "$FIX/${R}_pulls_7.json"
good
expect 'a PR to main when the default branch is trunk' 1 'targets main, not trunk'
# Two problems are both named.
setup two
pr_json closed o/r release "$OLD" > "$FIX/${R}_pulls_7.json"
good
expect 'closed and other base' 1 'not open'
if printf '%s' "$errtext" | grep -q 'targets release'; then pass 'every reason is named'; else fail 'every reason is named'; fi

# Checks.
setup failing
set_runs "$(run_json build completed '"success"')" "$(run_json lint completed '"failure"')"
good
expect 'a failing check' 1 'lint (failure)'
if printf '%s' "$errtext" | grep -q 'build'; then fail 'a passing check is not named'; else pass 'a passing check is not named'; fi
set_runs "$(run_json build completed '"success"')" "$(run_json deploy in_progress null)"
good
expect 'a pending check' 1 'deploy (in_progress)'
set_runs "$(run_json build queued null)"
good
expect 'a queued check' 1 'build (queued)'
set_runs "$(run_json a completed '"cancelled"')"
good
expect 'a cancelled check' 1 'a (cancelled)'
set_runs "$(run_json a completed '"timed_out"')"
good
expect 'a timed out check' 1 'a (timed_out)'
set_runs "$(run_json a completed '"action_required"')"
good
expect 'a check that needs action' 1 'a (action_required)'
set_runs "$(run_json a in_progress '"success"')"
good
expect 'a run that is not complete fails' 1 'a (in_progress)'
# A stale run is ignored only for a later completed run of the same name and app.
set_runs "$(run_json_id Pages in_progress null 1 85)" "$(run_json_id Pages completed '"success"' 2 85)"
good
expect 'a stale run behind a later success passes' 0 ''
set_runs "$(run_json_id Pages in_progress null 1 85)" "$(run_json_id Pages completed '"success"' 2 99)"
good
expect 'a later success of another app does not clear a run' 1 'Pages (in_progress)'
set_runs "$(run_json_id Pages completed '"success"' 1 85)" "$(run_json_id Pages in_progress null 2 85)"
good
expect 'a rerun in progress blocks' 1 'Pages (in_progress)'
set_runs "$(run_json_id Pages in_progress null 1 85)" "$(run_json_id Pages queued null 2 85)"
good
expect 'a later run that is not complete does not clear a run' 1 'Pages (in_progress)'
set_runs "$(run_json_id Pages completed '"failure"' 1 85)" "$(run_json_id Pages completed '"success"' 2 85)"
good
expect 'a failed run blocks despite a later success' 1 'Pages (failure)'
set_runs "$(run_json a completed '"neutral"')" "$(run_json b completed '"skipped"')" "$(run_json c completed '"success"')"
good
expect 'neutral, skipped and success pass' 0 ''
# A failure on the second page of check runs.
{
  jq -n --argjson r "$(run_json a completed '"success"')" '{check_runs: [$r]}'
  jq -n --argjson r "$(run_json b completed '"failure"')" '{check_runs: [$r]}'
} > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'a failure on the second page' 1 'b (failure)'

# Commit statuses.
setup statuses
echo '[{"context":"ci/x","state":"failure"}]' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'a failing commit status' 1 'ci/x (failure)'
echo '[{"context":"ci/y","state":"pending"}]' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'a pending commit status' 1 'ci/y (pending)'
echo '[{"context":"ci/z","state":"error"}]' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'a commit status with an error' 1 'ci/z (error)'
echo '[]' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'only check runs, all green' 0 ''
set_runs
echo '[{"context":"ci/x","state":"success"}]' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'only commit statuses, all green' 0 ''

# No checks at all.
setup nochecks
set_runs
echo '[]' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'no checks' 1 'no checks'

# Main moved.
setup moved
echo '{"behind_by":2}' > "$FIX/${R}_compare_main...${SHA}.json"
good
expect 'main moved' 1 'main moved since the checks ran'
# Ahead only is fine; the compare is of main with the head.
echo '{"behind_by":0,"ahead_by":9}' > "$FIX/${R}_compare_main...${SHA}.json"
good
expect 'ahead of main' 0 ''

# Approval. Without --approval the reviews are not read.
setup approval
drop "${R}_pulls_7_reviews.json"
good
expect 'no --approval: reviews are not read' 0 ''
good --approval
expect 'reviews cannot be read' 2 ''

jq -n --argjson a "$(review_json owner APPROVED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'approved by another account on the head' 0 ''
jq -n --argjson a "$(review_json agent APPROVED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'approval by the same account' 1 'agent'
jq -n --argjson a "$(review_json Agent APPROVED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'approval by the same account in another case' 1 'account that gh uses'
jq -n --argjson a "$(review_json owner APPROVED "$OLD")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'approval on an older commit' 1 'not on the head commit'
jq -n --argjson a "$(review_json owner COMMENTED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a comment is not an approval' 1 'no approving review'
jq -n --argjson a "$(review_json owner DISMISSED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a dismissed review is not an approval' 1 'no approving review'
echo '[]' > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'no reviews' 1 'no approving review'
# The latest approval counts: an old approval on the head, then a new one on a newer commit by the agent.
jq -n --argjson a "$(review_json owner APPROVED "$OLD")" --argjson b "$(review_json owner APPROVED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'the latest approval is on the head' 0 ''
jq -n --argjson a "$(review_json owner APPROVED "$SHA")" --argjson b "$(review_json owner APPROVED "$OLD")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'the latest approval is on an older commit' 1 'not on the head commit'
# Reviews on a second page.
{
  jq -n --argjson a "$(review_json owner COMMENTED "$SHA")" '[$a]'
  jq -n --argjson a "$(review_json owner APPROVED "$SHA")" '[$a]'
} > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'an approval on the second page' 0 ''
drop user.json
good --approval
expect 'the account of gh cannot be read' 2 ''

# Pages must hold the expected lists.
setup pages
echo '{}' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'check runs page without a list' 2 'cannot read'
echo '[]' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'check runs page that is a list' 2 'cannot read'
echo '{"check_runs":{}}' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'check runs page holds an object, not a list' 2 'cannot read'
set_runs
echo '{"statuses":[{"context":"ci","state":"success"}]}' > "$FIX/${R}_commits_${SHA}_statuses.json"
good
expect 'statuses page that is an object' 2 'cannot read'
setup pages2
{
  jq -n --argjson r "$(run_json a completed '"success"')" '{check_runs: [$r]}'
  echo '{}'
} > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'a second check runs page without a list' 2 'cannot read'
echo '' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'no check runs page at all' 2 'cannot read'

# An earlier failed run on the same commit is not hidden.
setup rerun
set_runs "$(run_json ci completed '"failure"')" "$(run_json ci completed '"success"')"
good
expect 'an earlier failed run, then a green rerun' 1 'ci (failure)'
if grep -q 'filter=all' "$FIX/calls"; then pass 'check runs are read with filter=all'; else fail 'check runs are read with filter=all'; fi
echo '[{"context":"ci/x","state":"success"},{"context":"ci/x","state":"failure"}]' > "$FIX/${R}_commits_${SHA}_statuses.json"
set_runs "$(run_json build completed '"success"')"
good
expect 'an earlier failed status on the commit' 1 'ci/x (failure)'

# A large page does not hit the argument limit.
setup big
jq -n --arg pad "$(head -c 12000 /dev/zero | tr '\0' x)" '{check_runs: [range(100) | {name: "r\(.)", status: "completed",
  conclusion: "success", output: {summary: $pad}}]}' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'a page of 100 runs with large output' 0 ''

# The command holds the full SHA from the forge. A short head is a read failure.
setup shorthead
pr_json open o/r main abcdef0 > "$FIX/${R}_pulls_7.json"
go --repo o/r --pr 7 --reviewed abcdef0
expect 'the PR head is a short SHA' 2 'cannot read'

# Approval: identity and verdicts.
setup who
echo '{"login":"agent"}' > "$FIX/user.json"
jq -n '[{user: null, state: "APPROVED", commit_id: $c}]' --arg c "$SHA" > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'an approval with no author' 1 'no author'
jq -n '[{state: "APPROVED", commit_id: $c}]' --arg c "$SHA" > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'an approval with no user field' 1 'no author'
jq -n --argjson a "$(review_json owner APPROVED "$SHA")" '[$a]' > "$FIX/${R}_pulls_7_reviews.json"
echo '{"message":"Forbidden","status":"403"}' > "$FIX/user.json"
echo x > "$FIX/user.err"
good --approval
expect 'gh api user fails with a body' 2 'cannot read'
echo '{"login":"agent2"}' > "$FIX/user.json"
good --approval
expect 'gh api user fails after printing a login' 2 'cannot read'
echo '{"message":"Forbidden","status":"403"}' > "$FIX/user.json"
drop user.err
good --approval
expect 'gh api user shows no login' 2 'cannot read'
echo '{"login":"two words"}' > "$FIX/user.json"
good --approval
expect 'gh api user shows an odd login' 2 'cannot read'
echo '{"login":"ci-bot[bot]"}' > "$FIX/user.json"
good --approval
expect 'a bot login' 0 ''
echo '{"login":"agent"}' > "$FIX/user.json"
jq -n --argjson a "$(review_json owner APPROVED "$SHA")" --argjson b "$(review_json owner CHANGES_REQUESTED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a later change request replaces the approval' 1 'no approving review'
jq -n --argjson a "$(review_json owner APPROVED "$SHA")" --argjson b "$(review_json owner DISMISSED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a later dismissal replaces the approval' 1 'no approving review'
jq -n --argjson a "$(review_json owner APPROVED "$SHA")" --argjson b "$(review_json Owner COMMENTED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a later comment keeps the approval' 0 ''
jq -n --argjson a "$(review_json owner CHANGES_REQUESTED "$SHA")" --argjson b "$(review_json Owner APPROVED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'an approval after a change request, other case of login' 0 ''
jq -n --argjson a "$(review_json owner APPROVED "$SHA")" --argjson b "$(review_json other CHANGES_REQUESTED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a change request by another reviewer does not replace it' 0 ''
jq -n --argjson a "$(review_json OWNER APPROVED "$SHA")" --argjson b "$(review_json owner CHANGES_REQUESTED "$SHA")" '[$a, $b]' \
  > "$FIX/${R}_pulls_7_reviews.json"
good --approval
expect 'a change request in another case of login replaces it' 1 'no approving review'

# Read failures exit 2.
setup readfail
drop "${R}_pulls_7.json"
good
expect 'PR cannot be read' 2 'cannot read'
setup readfail2
drop "$R.json"
good
expect 'repository cannot be read' 2 'cannot read'
setup readfail2b
echo '{}' > "$FIX/$R.json"
good
expect 'repository shows no default branch' 2 'cannot read'
setup readfail3
drop "${R}_commits_${SHA}_check-runs.json"
good
expect 'check runs cannot be read' 2 'cannot read'
setup readfail4
drop "${R}_commits_${SHA}_statuses.json"
good
expect 'commit statuses cannot be read' 2 'cannot read'
setup readfail5
drop "${R}_compare_main...${SHA}.json"
good
expect 'compare cannot be read' 2 'cannot read'
echo '{}' > "$FIX/${R}_compare_main...${SHA}.json"
good
expect 'compare shows no behind_by' 2 'cannot read'
setup readfail6
echo '{"state":"open"}' > "$FIX/${R}_pulls_7.json"
good
expect 'PR shows no head' 2 'cannot read'

# The script never merges and never writes: every call is a GET of the api.
if grep -q . "$FIX/calls" && ! cat "$scratch"/fix-*/calls | grep -v '^api --method GET ' | grep -q . \
  && ! cat "$scratch"/fix-*/calls | grep -q 'merge'; then
  pass 'every call is gh api --method GET and none merges'
else
  fail 'every call is gh api --method GET and none merges'
fi

# The compare names the default branch in encoded form.
setup encoded
echo '{"default_branch":"ma%69n"}' > "$FIX/$R.json"
pr_json open o/r 'ma%69n' "$SHA" > "$FIX/${R}_pulls_7.json"
echo '{"behind_by":1}' > "$FIX/${R}_compare_ma%69n...${SHA}.json"
echo '{"behind_by":0}' > "$FIX/${R}_compare_main...${SHA}.json"
good
expect 'a branch name with percent escapes, read raw' 2 'cannot read'
echo '{"behind_by":1}' > "$FIX/${R}_compare_ma%2569n...${SHA}.json"
good
expect 'a branch name with percent escapes, behind' 1 'moved since the checks ran'
echo '{"behind_by":0}' > "$FIX/${R}_compare_ma%2569n...${SHA}.json"
good
expect 'a branch name with percent escapes, level' 0 ''
setup slash
echo '{"default_branch":"rel/1+x"}' > "$FIX/$R.json"
pr_json open o/r 'rel/1+x' "$SHA" > "$FIX/${R}_pulls_7.json"
echo '{"behind_by":0}' > "$FIX/${R}_compare_rel_1%2Bx...${SHA}.json"
good
expect 'a branch name with a slash and a plus' 0 ''

# A malformed repository body is a read failure.
setup badrepo
printf '{"default_branch":"main"} {\n' > "$FIX/$R.raw"
good
expect 'a repository body that is not one JSON value' 2 'cannot read'

# A malformed compare body is a read failure.
setup badcompare
printf '{"behind_by":0} {\n' > "$FIX/${R}_compare_main...${SHA}.raw"
good
expect 'a compare body that is not one JSON value' 2 'cannot read'
echo '[{"behind_by":0}]' > "$FIX/${R}_compare_main...${SHA}.json"
good
expect 'a compare body that is a list' 2 'cannot read'

# The check runs endpoint stops at 1,000 runs. A longer list may hide a failure.
setup cap
jq -n --argjson r "$(run_json build completed '"success"')" '[range(10) as $p | {total_count: 1001,
  check_runs: [range(100) | $r]}]' | jq -c '.[]' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'more runs than the endpoint returns' 2 'cannot read'
jq -n --argjson r "$(run_json build completed '"success"')" '[range(10) as $p | {total_count: 1000,
  check_runs: [range(100) | $r]}]' | jq -c '.[]' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'exactly 1,000 runs may hide more' 2 'cannot read'
jq -n --argjson r "$(run_json build completed '"success"')" '[range(2) as $p | {total_count: 150,
  check_runs: [range(75) | $r]}]' | jq -c '.[]' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect '150 runs, all returned' 0 ''
jq -n --argjson r "$(run_json build completed '"success"')" '[{total_count: 150, check_runs: [range(75) | $r]}]' \
  | jq -c '.[]' > "$FIX/${R}_commits_${SHA}_check-runs.json"
good
expect 'fewer runs than the count says' 2 'cannot read'

# Bad arguments.
setup args
for args in '' '--repo o/r --pr 7' '--repo o --pr 7 --reviewed abcdef1' '--repo o/r --pr x --reviewed abcdef1' \
  '--repo o/r --pr 0 --reviewed abcdef1' '--repo o/r --pr 7 --reviewed abcde' '--repo o/r --pr 7 --reviewed zzzzzzz' \
  '--repo o/r --pr 7 --reviewed abcdef1 --method fast' "--repo o/r --pr 7 --reviewed ${SHA}0" '--repo o/r --pr 7 --bogus'; do
  # shellcheck disable=SC2086
  go $args
  expect "bad arguments: ${args:-none}" 2 'usage: merge-check.sh'
done

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
