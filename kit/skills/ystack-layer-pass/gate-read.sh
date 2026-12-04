#!/bin/bash
# Reads the rules in force on a branch, with GET calls only.
#
#   gate-read.sh --repo OWNER/NAME [--branch NAME]    (default branch: main)
#
# It merges rule sets and classic branch protection into one line for each
# fact. It never changes anything.
#
# Exit 0: the gate is enforced. Exit 1: it is not enforced.
# Exit 2: the gate is unknown, or the arguments are wrong. Treat unknown as
# "not enforced": every PR then needs the owner's OK.

set -uo pipefail

repo='' branch=main

usage() {
  echo "usage: gate-read.sh --repo OWNER/NAME [--branch NAME]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case $1 in
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --branch) [ $# -ge 2 ] || usage; branch=$2; shift 2 ;;
    *) usage ;;
  esac
done

[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
# A branch name may hold letters, digits and . _ / + @ = , and -. It may not
# start with "-", and it may not hold "..".
[[ $branch =~ ^[A-Za-z0-9._+@=,][A-Za-z0-9._/+@=,-]*$ ]] && [[ $branch != *..* ]] || usage

unknown() {
  echo "gate: unknown"
  echo "reason: $1"
  exit 2
}

# Runs one GET call. It sets $out, and $err on failure, and returns the
# status of gh. A second argument, --paginate, reads every page of a list.
# The script writes no file: a read-only sandbox must still work. On failure
# the call runs once more, to catch the message of gh.
call() {
  out=$(gh api --method GET ${2:+"$2"} "$1" 2> /dev/null)
  local rc=$?
  err=''
  [ $rc -eq 0 ] || err=$(gh api --method GET ${2:+"$2"} "$1" 2>&1 > /dev/null)
  return $rc
}

# Gives a reason that names the failed call.
why() {
  local msg
  msg=$(printf '%s' "$out" | jq -r '.message? // empty' 2> /dev/null)
  echo "$1 failed: ${msg:-${err:-no reason given}}"
}

call "repos/$repo/rules/branches/$branch" --paginate || unknown "$(why "rules/branches/$branch")"
# The pages are separate lists. One list per page becomes one list.
rules=$(printf '%s' "$out" | jq -s 'add' 2> /dev/null) || rules=null
printf '%s' "$rules" | jq -e 'type == "array"' > /dev/null 2>&1 \
  || unknown "rules/branches/$branch did not return a list"

# Classic protection is absent only when the call answers 404 with the
# message "Branch not protected". Any other failure is unknown.
classic=null
if call "repos/$repo/branches/$branch/protection"; then
  classic=$out
  printf '%s' "$classic" | jq -e 'type == "object"' > /dev/null 2>&1 \
    || unknown "branches/$branch/protection did not return an object"
else
  code=$(printf '%s' "$out" | jq -r '.status? // empty' 2> /dev/null)
  [ -n "$code" ] || code=$(printf '%s' "$err" | sed -n 's/.*(HTTP \([0-9]*\)).*/\1/p')
  text=$(printf '%s' "$out" | jq -r '.message? // empty' 2> /dev/null)
  [ -n "$text" ] || text=$err
  if [ "$code" = 404 ] && [[ $text == *"Branch not protected"* ]]; then
    classic=null
  else
    unknown "$(why "branches/$branch/protection")"
  fi
fi

call "repos/$repo" || unknown "$(why "repos/$repo")"
printf '%s' "$out" | jq -e '.allow_auto_merge | type == "boolean"' > /dev/null 2>&1 \
  || unknown "repos/$repo did not show allow_auto_merge"
auto_merge=$(printf '%s' "$out" | jq -r 'if .allow_auto_merge then "on" else "off" end')

# Bypass: "yes" when a bypass is shown, "unknown" when it cannot be read.
# A rule without a rule set id has a bypass list that nothing can read.
bypass=none
if printf '%s' "$rules" | jq -e 'any(.[]; (.type == "pull_request" or .type == "required_status_checks")
    and .ruleset_id == null)' > /dev/null 2>&1; then
  bypass=unknown
fi
for id in $(printf '%s' "$rules" | jq -r '[.[].ruleset_id | select(. != null)] | unique | .[]'); do
  if call "repos/$repo/rulesets/$id" \
    && printf '%s' "$out" | jq -e '.bypass_actors | type == "array"' > /dev/null 2>&1; then
    if printf '%s' "$out" | jq -e '.bypass_actors | length > 0' > /dev/null; then
      bypass=yes
    fi
  elif [ "$bypass" != yes ]; then
    bypass=unknown
  fi
done
if printf '%s' "$classic" | jq -e '.enforce_admins.enabled == false' > /dev/null 2>&1; then
  bypass=yes
fi
# Classic protection can let named users, teams or apps skip the PR rule.
allowed=$(printf '%s' "$classic" | jq -r '(.required_pull_request_reviews.bypass_pull_request_allowances // {})
  | [.users, .teams, .apps | arrays | length] | any(. > 0)' 2> /dev/null)
case $allowed in
  true) bypass=yes ;;
  false) ;;
  *) [ "$bypass" = yes ] || bypass=unknown ;;
esac

# The data goes in on stdin: a large response must not hit the argument limit.
facts=$(printf '%s\n%s\n' "$rules" "$classic" | jq -n --arg bypass "$bypass" '
  input as $rules | input as $classic
  | def anyapp: if . == null or . < 0 then null else . end;
  ($classic.required_status_checks.checks // []) as $cchecks
  | ([$rules[] | select(.type == "required_status_checks")
      | .parameters.required_status_checks[]?
      | {context, app: (.integration_id | anyapp)}]
     + [$cchecks[] | {context, app: (.app_id | anyapp)}]
     + [($classic.required_status_checks.contexts // [])[]
        | select(. as $c | [$cchecks[].context] | index($c) | not)
        | {context: ., app: null}]
     | unique | sort_by(.context)) as $checks
  | (([$rules[] | select(.type == "pull_request")] | length > 0)
     or ($classic.required_pull_request_reviews != null and $classic != null)) as $pr
  | (([$rules[] | select(.type == "required_status_checks")
       | .parameters.strict_required_status_checks_policy] | any)
     or ($classic.required_status_checks.strict == true)) as $strict
  | {pr_required: (if $pr then "yes" else "no" end),
     checks: (if ($checks | length) == 0 then "none"
              else ($checks | map(.context + " (app " + ((.app // "any") | tostring) + ")") | join(", ")) end),
     has_checks: (($checks | length) > 0),
     up_to_date: (if $strict then "yes" else "no" end),
     pinned: (if ($checks | length) > 0
              and ($checks | all(.app != null and .app != 15368)) then "yes" else "no" end),
     push: (if $bypass == "yes" then "no"
            elif $pr | not then "no"
            elif $bypass == "unknown" then "unknown"
            else "yes" end)}' 2> /dev/null)

f() { printf '%s' "$facts" | jq -r ".$1"; }

pr_required=$(f pr_required)
has_checks=$(f has_checks)
up_to_date=$(f up_to_date)
push=$(f push)
pinned=$(f pinned)
checks=$(f checks)

# Failed jq leaves the facts blank. Exit 0 needs facts that were read. A blank or odd fact is never "enforced".
valid() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }
if ! { valid "$pr_required" "yes no" && valid "$has_checks" "true false" && valid "$up_to_date" "yes no" \
  && valid "$push" "yes no unknown" && valid "$pinned" "yes no"; }; then
  unknown "the facts could not be computed"
fi

echo "pr_required: $pr_required"
echo "required_checks: $checks"
echo "up_to_date: $up_to_date"
echo "direct_push_blocked: $push"
echo "auto_merge: $auto_merge"
echo "auto_merge_pinned: $pinned"
if [ "$auto_merge" = on ] && [ "$pinned" = no ]; then
  echo "warning: auto-merge trusts checks that a PR workflow can post"
fi

if [ "$push" = unknown ]; then
  echo "gate: unknown"
  echo "reason: a rule set bypass could not be read"
  exit 2
elif [ "$pr_required" = yes ] && [ "$has_checks" = true ] && [ "$up_to_date" = yes ] && [ "$push" = yes ]; then
  echo "gate: enforced"
  exit 0
fi
echo "gate: not enforced"
exit 1
