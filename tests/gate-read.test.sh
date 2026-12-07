#!/bin/bash
# Checks that the gate reader merges rule sets and classic protection, and
# that it reads with GET calls only. A fake gh on PATH returns saved JSON.
set -u

root=$(git rev-parse --show-toplevel)
script="$root/kit/skills/ystack-layer-pass/gate-read.sh"
scratch=$(mktemp -d) || exit 1
# A failed setup must stop the test: an empty path would aim cleanup at "/".
[ -n "$scratch" ] && [ -d "$scratch" ] || { echo "not ok - no scratch directory"; exit 1; }
trap 'rm -rf "${scratch:?}"' EXIT
failures=0

pass() { echo "ok - $1"; }
fail() { echo "not ok - $1"; failures=$((failures + 1)); }

# The fake gh answers "gh api [flags] ENDPOINT" from a file named after the
# endpoint (slashes become underscores, the query string is dropped):
# NAME.json is the body, NAME.err makes the call fail with that message.
mkdir -p "$scratch/bin"
cat > "$scratch/bin/gh" <<'STUB'
#!/bin/bash
echo "$*" >> "$FIX/calls"
[ "$1" = api ] || exit 9
shift
ep='' method=GET pages=''
while [ $# -gt 0 ]; do
  case $1 in
    --method) method=$2; shift 2 ;;
    --paginate) pages=1; shift ;;
    -*) echo "unexpected flag $1" >&2; exit 9 ;;
    *) ep=$1; shift ;;
  esac
done
[ "$method" = GET ] || exit 9
key=$(printf '%s' "${ep%%\?*}" | tr '/' '_')
if [ -f "$FIX/$key.err" ]; then
  [ -f "$FIX/$key.json" ] && cat "$FIX/$key.json"
  cat "$FIX/$key.err" >&2
  exit 1
fi
[ -f "$FIX/$key.json" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
# Without --paginate only the first page comes back.
if [ -n "$pages" ]; then cat "$FIX/$key.json"; else jq -c -n 'input' "$FIX/$key.json"; fi
STUB
chmod +x "$scratch/bin/gh"

R=repos_o_r
# Starts a case: no rule sets, no classic protection, auto-merge off.
setup() {
  FIX="$scratch/fix-$1"
  rm -rf "${FIX:?}"
  mkdir -p "$FIX"
  export FIX
  echo '[]' > "$FIX/${R}_rules_branches_main.json"
  echo '{"message":"Branch not protected"}' > "$FIX/${R}_branches_main_protection.json"
  echo "gh: Branch not protected (HTTP 404)" > "$FIX/${R}_branches_main_protection.err"
  echo '{"allow_auto_merge":false}' > "$FIX/$R.json"
}

# Removes one fixture file of the current case.
drop() { rm -f "${FIX:?}/$1"; }

# $1 rule set id, $2 strict, $3 app id (or null), $4 context.
ruleset_rules() {
  jq -n --argjson id "$1" --argjson strict "$2" --argjson app "$3" --arg ctx "$4" '[
    {type: "pull_request", ruleset_id: $id, parameters: {}},
    {type: "required_status_checks", ruleset_id: $id, parameters: {
      strict_required_status_checks_policy: $strict,
      required_status_checks: [{context: $ctx, integration_id: $app}]}}]'
}

# $1 enforce_admins, $2 strict, $3 app id (or null), $4 context.
classic_json() {
  jq -n --argjson admins "$1" --argjson strict "$2" --argjson app "$3" --arg ctx "$4" '
    {required_pull_request_reviews: {}, enforce_admins: {enabled: $admins},
     required_status_checks: {strict: $strict, contexts: [$ctx],
       checks: [{context: $ctx, app_id: $app}]}}'
}

# The script must write no file: mktemp fails and TMPDIR is unusable.
printf '#!/bin/bash\nexit 1\n' > "$scratch/bin/mktemp"
chmod +x "$scratch/bin/mktemp"
run() { PATH="$scratch/bin:$PATH" TMPDIR="$scratch/no-such-dir" "$script" "$@" 2>&1; }

# $1 name, $2 expected exit, $3.. expected lines. Uses $out and $rc.
expect() {
  local name=$1 want_rc=$2 line
  shift 2
  if [ "$rc" -ne "$want_rc" ]; then
    fail "$name: exit $rc, wanted $want_rc"
    printf '%s\n' "$out" | sed 's/^/    /'
    return
  fi
  for line in "$@"; do
    if ! printf '%s\n' "$out" | grep -q -x -F -- "$line"; then
      fail "$name: missing line: $line"
      printf '%s\n' "$out" | sed 's/^/    /'
      return
    fi
  done
  pass "$name"
}

go() { out=$(run "$@"); rc=$?; }

no_warning() {
  if printf '%s\n' "$out" | grep -q '^warning:'; then fail "$1"; else pass "$1"; fi
}

# Rule sets only, every fact yes, the check is pinned.
setup sets
ruleset_rules 5 true 99 build > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'rule sets only: enforced' 0 'pr_required: yes' 'required_checks: build (app 99)' \
  'up_to_date: yes' 'direct_push_blocked: yes' 'auto_merge: off' 'auto_merge_pinned: yes' 'gate: enforced'
if grep -q . "$FIX/calls" && ! grep -v '^api --method GET ' "$FIX/calls" | grep -q .; then
  pass 'every call is gh api --method GET'
else
  fail 'every call is gh api --method GET'
fi

# Auto-merge on with a pinned check: no warning.
echo '{"allow_auto_merge":true}' > "$FIX/$R.json"
go --repo o/r
expect 'auto-merge on, pinned' 0 'auto_merge: on' 'auto_merge_pinned: yes' 'gate: enforced'
no_warning 'no warning when pinned'

# A check from GitHub Actions is not pinned. Auto-merge on adds the warning.
ruleset_rules 5 true 15368 build > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'GitHub Actions app is not pinned, auto-merge on' 0 'auto_merge_pinned: no' \
  'warning: auto-merge trusts checks that a PR workflow can post' 'gate: enforced'
echo '{"allow_auto_merge":false}' > "$FIX/$R.json"
go --repo o/r
expect 'GitHub Actions app, auto-merge off' 0 'auto_merge_pinned: no' 'auto_merge: off'
no_warning 'no warning when auto-merge is off'

# A check with no app id is not pinned.
ruleset_rules 5 true null build > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'a check with no app is not pinned' 0 'required_checks: build (app any)' 'auto_merge_pinned: no'

# One unpinned check among pinned ones makes the set unpinned.
jq '. + [{type: "required_status_checks", ruleset_id: 5, parameters: {
  strict_required_status_checks_policy: true,
  required_status_checks: [{context: "lint", integration_id: 15368}, {context: "test", integration_id: 7}]}}]' \
  <<< "$(ruleset_rules 5 true 99 build)" > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'one unpinned check' 0 'required_checks: build (app 99), lint (app 15368), test (app 7)' 'auto_merge_pinned: no'

# Rules on two pages are read as one list. Page two holds the PR rule.
{
  jq '[.[] | select(.type == "required_status_checks")]' <<< "$(ruleset_rules 5 true 99 build)"
  jq '[.[] | select(.type == "pull_request")]' <<< "$(ruleset_rules 5 true 99 build)"
} > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'rules on two pages' 0 'pr_required: yes' 'required_checks: build (app 99)' 'gate: enforced'

# An app id of -1 means any app.
jq '(.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[0].integration_id) = -1' \
  <<< "$(ruleset_rules 5 true 99 build)" > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'app id -1 is any app' 0 'required_checks: build (app any)' 'auto_merge_pinned: no'
ruleset_rules 5 true 99 build > "$FIX/${R}_rules_branches_main.json"

# Strict policy off in the rule set.
ruleset_rules 5 false 99 build > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'rule set without up-to-date' 1 'up_to_date: no' 'gate: not enforced'

# A rule set with checks but no pull_request rule.
jq '[.[] | select(.type == "required_status_checks")]' <<< "$(ruleset_rules 5 true 99 build)" \
  > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'checks without a PR rule' 1 'pr_required: no' 'direct_push_blocked: no' 'gate: not enforced'

# A rule set with a PR rule but no checks.
jq '[.[] | select(.type == "pull_request")]' <<< "$(ruleset_rules 5 true 99 build)" \
  > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'PR rule without checks' 1 'pr_required: yes' 'required_checks: none' 'up_to_date: no' \
  'auto_merge_pinned: no' 'gate: not enforced'

# PR rule and up-to-date from the rule set, but no required check anywhere.
ruleset_rules 5 true 99 build | jq '.[1].parameters.required_status_checks = []' > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'no required check, all else yes' 1 'required_checks: none' 'up_to_date: yes' 'direct_push_blocked: yes' 'gate: not enforced'

# A bypass actor.
ruleset_rules 5 true 99 build > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[{"actor_id":1,"actor_type":"RepositoryRole","bypass_mode":"always"}]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'a bypass actor' 1 'direct_push_blocked: no' 'gate: not enforced'

# The ruleset call fails: direct push is unknown, and so is the gate.
drop "${R}_rulesets_5.json"
go --repo o/r
expect 'rule set call fails' 2 'pr_required: yes' 'direct_push_blocked: unknown' 'gate: unknown'

# The ruleset call works but shows no bypass_actors (no admin access).
echo '{"id":5}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'bypass_actors not shown' 2 'direct_push_blocked: unknown' 'gate: unknown'
echo '{"id":5,"bypass_actors":null}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'bypass_actors is null' 2 'direct_push_blocked: unknown' 'gate: unknown'

# A bypass in one rule set wins over an unreadable second one, in either order.
jq '. + [{type: "pull_request", ruleset_id: 6, parameters: {}}]' <<< "$(ruleset_rules 5 true 99 build)" \
  > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[{"actor_id":1}]}' > "$FIX/${R}_rulesets_5.json"
drop "${R}_rulesets_6.json"
go --repo o/r
expect 'bypass, then unreadable rule set' 1 'direct_push_blocked: no' 'gate: not enforced'
echo '{"bypass_actors":[{"actor_id":1}]}' > "$FIX/${R}_rulesets_6.json"
drop "${R}_rulesets_5.json"
go --repo o/r
expect 'unreadable rule set, then bypass' 1 'direct_push_blocked: no' 'gate: not enforced'

# A clean rule set after an unreadable one keeps the answer unknown.
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_6.json"
go --repo o/r
expect 'unreadable rule set, then a clean one' 2 'direct_push_blocked: unknown' 'gate: unknown'

# Classic protection only. Not pinned, enforced for admins.
setup classic
classic_json true true 15368 test > "$FIX/${R}_branches_main_protection.json"
drop "${R}_branches_main_protection.err"
go --repo o/r
expect 'classic only: enforced' 0 'pr_required: yes' 'required_checks: test (app 15368)' 'up_to_date: yes' \
  'direct_push_blocked: yes' 'auto_merge_pinned: no' 'gate: enforced'

# Classic with enforce_admins false.
classic_json false true 15368 test > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic, admins not enforced' 1 'direct_push_blocked: no' 'gate: not enforced'

# Classic without strict.
classic_json true false 15368 test > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic without strict' 1 'up_to_date: no' 'gate: not enforced'

# Classic without required pull request reviews.
classic_json true true 15368 test | jq 'del(.required_pull_request_reviews)' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic without PR reviews' 1 'pr_required: no' 'direct_push_blocked: no' 'gate: not enforced'

# Classic with only the old contexts list, and a classic check with no app.
classic_json true true null test | jq 'del(.required_status_checks.checks)' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic contexts only' 0 'required_checks: test (app any)' 'auto_merge_pinned: no' 'gate: enforced'
classic_json true true null test > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic check with no app' 0 'required_checks: test (app any)'

# Classic without required status checks.
classic_json true true 1 test | jq 'del(.required_status_checks)' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic without checks' 1 'required_checks: none' 'gate: not enforced'

# Both: the rule set requires the PR, classic protection holds the check.
setup both
jq '[.[] | select(.type == "pull_request")]' <<< "$(ruleset_rules 5 true 99 build)" > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
classic_json true true 42 lint | jq 'del(.required_pull_request_reviews)' > "$FIX/${R}_branches_main_protection.json"
drop "${R}_branches_main_protection.err"
go --repo o/r
expect 'both: merged' 0 'pr_required: yes' 'required_checks: lint (app 42)' 'up_to_date: yes' \
  'direct_push_blocked: yes' 'auto_merge_pinned: yes' 'gate: enforced'
# Classic admins not enforced still counts as a bypass when both exist.
classic_json false true 42 lint | jq 'del(.required_pull_request_reviews)' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'both: classic admins not enforced' 1 'direct_push_blocked: no'
# Rule set check and classic check are both listed. Up to date from either.
classic_json true false 42 lint | jq 'del(.required_pull_request_reviews)' > "$FIX/${R}_branches_main_protection.json"
ruleset_rules 5 true 99 build > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'both: checks from both, strict from the rule set' 0 'required_checks: build (app 99), lint (app 42)' 'up_to_date: yes'

# Nothing at all: no rule sets, "Branch not protected".
setup none
go --repo o/r
expect 'no rules at all' 1 'pr_required: no' 'required_checks: none' 'up_to_date: no' \
  'direct_push_blocked: no' 'auto_merge: off' 'auto_merge_pinned: no' 'gate: not enforced'

# "Branch not protected" with only the stderr message.
drop "${R}_branches_main_protection.json"
go --repo o/r
expect '"Branch not protected" on stderr only' 1 'gate: not enforced'

# Failures that make the gate unknown.
setup denied
echo "gh: Resource not accessible (HTTP 403)" > "$FIX/${R}_branches_main_protection.err"
echo '{"message":"Resource not accessible"}' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'protection call denied' 2 'gate: unknown'
if printf '%s\n' "$out" | grep -q '^reason: .*protection'; then pass 'the reason names the call'; else fail 'the reason names the call'; fi
echo '{"message":"Not Found"}' > "$FIX/${R}_branches_main_protection.json"
echo "gh: Not Found (HTTP 404)" > "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect 'protection call answers another 404' 2 'gate: unknown'

setup nosets
echo "gh: Forbidden (HTTP 403)" > "$FIX/${R}_rules_branches_main.err"
go --repo o/r
expect 'rule sets call fails' 2 'gate: unknown'
setup badsets
echo '{"message":"x"}' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'rule sets call returns an object' 2 'gate: unknown'

setup norepo
drop "$R.json"
go --repo o/r
expect 'repository call fails' 2 'gate: unknown'
if printf '%s\n' "$out" | grep -q '^reason: repos/o/r failed'; then pass 'the reason names the repository call'; else fail 'the reason names the repository call'; fi
setup noauto
echo '{}' > "$FIX/$R.json"
go --repo o/r
expect 'repository call shows no allow_auto_merge' 2 'gate: unknown'

# The branch option changes every endpoint.
setup branch
echo '[]' > "$FIX/${R}_rules_branches_dev.json"
echo '{"message":"Branch not protected"}' > "$FIX/${R}_branches_dev_protection.json"
echo "gh: Branch not protected (HTTP 404)" > "$FIX/${R}_branches_dev_protection.err"
go --repo o/r --branch dev
expect '--branch dev' 1 'gate: not enforced'
if grep -q 'branches/main\|rules/branches/main' "$FIX/calls"; then fail '--branch dev reads no main endpoint'; else pass '--branch dev reads no main endpoint'; fi

# Classic bypass allowances let a named user skip the PR rule.
setup allow
classic_json true true 42 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = {users: [{login: "maintainer"}], teams: [], apps: []}' \
  > "$FIX/${R}_branches_main_protection.json"
drop "${R}_branches_main_protection.err"
go --repo o/r
expect 'classic bypass allowance for a user' 1 'direct_push_blocked: no' 'gate: not enforced'
for who in teams apps; do
  classic_json true true 42 ci | jq --arg w "$who" '.required_pull_request_reviews.bypass_pull_request_allowances = {users: [], teams: [], apps: []}
    | .required_pull_request_reviews.bypass_pull_request_allowances[$w] = [{slug: "x"}]' > "$FIX/${R}_branches_main_protection.json"
  go --repo o/r
  expect "classic bypass allowance for $who" 1 'direct_push_blocked: no'
done
classic_json true true 42 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = {users: [], teams: [], apps: []}' \
  > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic with empty allowances' 0 'direct_push_blocked: yes' 'gate: enforced'
classic_json true true 42 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = "x"' \
  > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic with odd allowances' 2 'direct_push_blocked: unknown' 'gate: unknown'

# A jq failure must not give an enforced gate.
setup jqfail
echo '{"required_status_checks":{"checks":{"broken":1}}}' > "$FIX/${R}_branches_main_protection.json"
drop "${R}_branches_main_protection.err"
go --repo o/r
expect 'facts that cannot be computed' 2 'gate: unknown'
if printf '%s\n' "$out" | grep -q 'gate: enforced'; then fail 'no "enforced" without facts'; else pass 'no "enforced" without facts'; fi

# A response over the argument limit still gives the right facts.
setup big
jq -n '[{type: "pull_request", ruleset_id: 5, parameters: {pad: ("x" * 2000000)}},
  {type: "required_status_checks", ruleset_id: 5, parameters: {strict_required_status_checks_policy: true,
   required_status_checks: [{context: "build", integration_id: 99}]}}]' > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'a rules response over the argument limit' 0 'required_checks: build (app 99)' 'gate: enforced'

# Only a 404 with the message means no classic protection.
setup p503
ruleset_rules 5 true 99 build > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
echo '{"message":"Branch not protected","status":"503"}' > "$FIX/${R}_branches_main_protection.json"
echo "gh: Branch not protected (HTTP 503)" > "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect '"Branch not protected" with a 503' 2 'gate: unknown'
echo '{"message":"Branch not protected","status":"404"}' > "$FIX/${R}_branches_main_protection.json"
echo "gh: Branch not protected (HTTP 404)" > "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect '"Branch not protected" with a 404' 0 'gate: enforced'
echo '{"message":"Not Found","status":"404"}' > "$FIX/${R}_branches_main_protection.json"
echo "gh: Not Found (HTTP 404)" > "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect 'a 404 with another message' 2 'gate: unknown'

# A rule without a rule set id has a bypass list that nothing can read.
setup noid
ruleset_rules 5 true 42 ci | jq 'map(del(.ruleset_id))' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'rules without a rule set id' 2 'direct_push_blocked: unknown' 'gate: unknown'

# A failed bypass read gives exit 2, even when another fact says "not enforced".
setup lone
jq '[.[] | select(.type == "pull_request")]' <<< "$(ruleset_rules 5 true 99 build)" > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'lone PR rule, bypass read fails' 2 'direct_push_blocked: unknown' 'gate: unknown'

# A branch name that git allows.
setup plus
echo '[]' > "$FIX/${R}_rules_branches_release+1.json"
echo '{"message":"Branch not protected","status":"404"}' > "$FIX/${R}_branches_release+1_protection.json"
echo "gh: Branch not protected (HTTP 404)" > "$FIX/${R}_branches_release+1_protection.err"
go --repo o/r --branch release+1
expect '--branch release+1' 1 'gate: not enforced'

# Only the exact message means no classic protection.
setup exact
ruleset_rules 5 true 99 build > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
echo '{"message":"Cannot confirm: Branch not protected","status":"404"}' > "$FIX/${R}_branches_main_protection.json"
echo "gh: Cannot confirm: Branch not protected (HTTP 404)" > "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect 'a 404 whose message only holds the text' 2 'gate: unknown'
drop "${R}_branches_main_protection.json"
go --repo o/r
expect 'the same on stderr only' 2 'gate: unknown'

# Wrong types are not evidence.
setup types
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
echo '{"allow_auto_merge":true}' > "$FIX/$R.json"
ruleset_rules 5 '"false"' 99 build > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'strict policy as a string' 2 'gate: unknown'
ruleset_rules 5 true 99 build | jq '(.[1].parameters.required_status_checks) = [{}]' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'a check with no context' 2 'gate: unknown'
ruleset_rules 5 true '"15368"' build > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'an app id as a string' 2 'gate: unknown'
ruleset_rules 5 true 99 build | jq '(.[1].parameters.required_status_checks) = {}' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'the check list as an object' 2 'gate: unknown'
ruleset_rules 5 true 99 build | jq '.[1].parameters.strict_required_status_checks_policy = 1' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'strict policy as a number' 2 'gate: unknown'
ruleset_rules 5 true 99 build | jq '.[0].ruleset_id = "5"' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'a rule set id as a string' 2 'gate: unknown'
echo '[1]' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'a rule that is not an object' 2 'gate: unknown'
setup ctypes
echo '{"allow_auto_merge":true}' > "$FIX/$R.json"
classic_json true true 99 ci | jq '.required_status_checks.strict = "true"' > "$FIX/${R}_branches_main_protection.json"
rm -f "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect 'classic strict as a string' 2 'gate: unknown'
classic_json true true '"15368"' ci > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic app id as a string' 2 'gate: unknown'
classic_json true true 99 ci | jq '.required_status_checks.contexts = "ci"' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic contexts as a string' 2 'gate: unknown'
classic_json true true 99 ci | jq '.required_status_checks.checks = [{}]' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic check with no context' 2 'gate: unknown'

classic_json true true 99 ci > "$FIX/${R}_branches_main_protection.json"
ruleset_rules 5 true 99 '' > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'a check with an empty context' 2 'gate: unknown'
echo '[]' > "$FIX/${R}_rules_branches_main.json"
classic_json true true 99 ci | jq '.required_status_checks.contexts = [null]' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic contexts with a null' 2 'gate: unknown'
classic_json true true 99 ci | jq '.required_status_checks.contexts = {a: "ci"}' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic contexts as an object' 2 'gate: unknown'
classic_json true true 99 ci | jq '.required_status_checks.checks = {}' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic checks as an object' 2 'gate: unknown'

# Incomplete bypass data is not "no bypass".
setup bp-a
classic_json true true 99 ci | jq 'del(.enforce_admins)' > "$FIX/${R}_branches_main_protection.json"
rm -f "$FIX/${R}_branches_main_protection.err"
go --repo o/r
expect 'classic without enforce_admins' 2 'direct_push_blocked: unknown' 'gate: unknown'
classic_json true true 99 ci | jq '.enforce_admins = {enabled: "true"}' > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic enforce_admins as a string' 2 'direct_push_blocked: unknown'
classic_json true true 99 ci > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'classic with enforce_admins true' 0 'direct_push_blocked: yes' 'gate: enforced'
classic_json true true 99 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = {users: {login: "u"}}' \
  > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'bypass users as an object' 2 'direct_push_blocked: unknown' 'gate: unknown'
classic_json true true 99 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = {teams: "t", users: [], apps: []}' \
  > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'bypass teams as a string' 2 'direct_push_blocked: unknown'
classic_json true true 99 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = "x"' \
  > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'bypass allowances as a string' 2 'direct_push_blocked: unknown'
classic_json true true 99 ci | jq '.required_pull_request_reviews.bypass_pull_request_allowances = {users: [], teams: [], apps: []}' \
  > "$FIX/${R}_branches_main_protection.json"
go --repo o/r
expect 'empty bypass allowances' 0 'direct_push_blocked: yes'
setup bp-c
{ ruleset_rules 5 true 99 build | jq '. + [{type: "deletion"}]'; } > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'an extra rule with no rule set id' 2 'direct_push_blocked: unknown' 'gate: unknown'
ruleset_rules 5 true 99 build | jq '. + [{type: "deletion", ruleset_id: 5}]' > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'an extra rule with a rule set id' 0 'gate: enforced'

# Every page of the rules must be a list.
setup page-null
{ ruleset_rules 5 true 99 build; echo null; } > "$FIX/${R}_rules_branches_main.json"
echo '{"bypass_actors":[]}' > "$FIX/${R}_rulesets_5.json"
go --repo o/r
expect 'a null page of rules' 2 'gate: unknown'
{ ruleset_rules 5 true 99 build; echo '{"a":1}'; } > "$FIX/${R}_rules_branches_main.json"
go --repo o/r
expect 'an object page of rules' 2 'gate: unknown'

# An unreadable rule set is unknown, also when another fact blocks the gate.
setup lone-strict
ruleset_rules 5 true 99 build | jq '[.[] | select(.type == "required_status_checks")]' > "$FIX/${R}_rules_branches_main.json"
echo '{"message":"Forbidden","status":"403"}' > "$FIX/${R}_rulesets_5.json"
echo "gh: Forbidden (HTTP 403)" > "$FIX/${R}_rulesets_5.err"
go --repo o/r
expect 'only a check rule, rule set unreadable' 2 'direct_push_blocked: unknown' 'gate: unknown'

# Bad arguments.
for args in '' '--repo o' '--repo o/r --branch a..b' '--repo o/r --branch a?b' '--repo o/r --branch' '--repo o/r --bogus' '--repo o/r --branch -x' '--repo o/r --repo'; do
  # shellcheck disable=SC2086
  go $args
  expect "bad arguments: ${args:-none}" 2 "usage: gate-read.sh --repo OWNER/NAME [--branch NAME]"
done

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
