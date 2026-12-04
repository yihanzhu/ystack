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
[[ $branch =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ ]] || usage

work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT

unknown() {
  echo "gate: unknown"
  echo "reason: $1"
  exit 2
}

# Runs one GET call. It sets $out and returns the status of gh.
# A second argument, --paginate, reads every page of a list.
call() {
  out=$(gh api --method GET ${2:+"$2"} "$1" 2> "$work/err")
  local rc=$?
  err=$(cat "$work/err")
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

classic=null
if call "repos/$repo/branches/$branch/protection"; then
  classic=$out
  printf '%s' "$classic" | jq -e 'type == "object"' > /dev/null 2>&1 \
    || unknown "branches/$branch/protection did not return an object"
elif printf '%s\n%s' "$out" "$err" | grep -q 'Branch not protected'; then
  classic=null
else
  unknown "$(why "branches/$branch/protection")"
fi

call "repos/$repo" || unknown "$(why "repos/$repo")"
printf '%s' "$out" | jq -e '.allow_auto_merge | type == "boolean"' > /dev/null 2>&1 \
  || unknown "repos/$repo did not show allow_auto_merge"
auto_merge=$(printf '%s' "$out" | jq -r 'if .allow_auto_merge then "on" else "off" end')

# Bypass: "no" when a bypass is shown, "unknown" when it cannot be read.
bypass=none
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

facts=$(jq -n --argjson rules "$rules" --argjson classic "$classic" --arg bypass "$bypass" '
  def anyapp: if . == null or . < 0 then null else . end;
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
     push: (if $pr | not then "no"
            elif $bypass == "yes" then "no"
            elif $bypass == "unknown" then "unknown"
            else "yes" end)}')

f() { printf '%s' "$facts" | jq -r ".$1"; }

pr_required=$(f pr_required)
has_checks=$(f has_checks)
up_to_date=$(f up_to_date)
push=$(f push)
pinned=$(f pinned)

echo "pr_required: $pr_required"
echo "required_checks: $(f checks)"
echo "up_to_date: $up_to_date"
echo "direct_push_blocked: $push"
echo "auto_merge: $auto_merge"
echo "auto_merge_pinned: $pinned"
if [ "$auto_merge" = on ] && [ "$pinned" = no ]; then
  echo "warning: auto-merge trusts checks that a PR workflow can post"
fi

if [ "$has_checks" = false ] || [ "$up_to_date" = no ] || [ "$push" = no ]; then
  echo "gate: not enforced"
  exit 1
elif [ "$push" = unknown ]; then
  echo "gate: unknown"
  echo "reason: a rule set bypass could not be read"
  exit 2
fi
echo "gate: enforced"
exit 0
