#!/bin/bash
# Checks that one PR may merge, with GET calls only. It never merges.
#
#   merge-check.sh --repo OWNER/NAME --pr NUMBER --reviewed SHA
#                  [--method squash|merge|rebase] [--approval]
#
# --reviewed is the head commit that the agent reviewed: a full SHA, or a
# prefix of 7 or more hex characters. --approval also needs an approving
# review on the head commit from an account other than the one gh uses.
#
# Exit 0: prints the one merge command to run, and nothing else.
# Exit 1: the PR may not merge. The reasons go to stderr.
# Exit 2: a read failed, or the arguments are wrong.

set -uo pipefail

repo='' pr='' reviewed='' method=squash approval=false

usage() {
  echo "usage: merge-check.sh --repo OWNER/NAME --pr NUMBER --reviewed SHA [--method squash|merge|rebase] [--approval]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case $1 in
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --pr) [ $# -ge 2 ] || usage; pr=$2; shift 2 ;;
    --reviewed) [ $# -ge 2 ] || usage; reviewed=$2; shift 2 ;;
    --method) [ $# -ge 2 ] || usage; method=$2; shift 2 ;;
    --approval) approval=true; shift ;;
    *) usage ;;
  esac
done

[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
[[ $pr =~ ^[1-9][0-9]*$ ]] || usage
[[ $reviewed =~ ^[0-9a-fA-F]{7,40}$ ]] || usage
case $method in squash | merge | rebase) ;; *) usage ;; esac

work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT

fail_read() {
  echo "merge-check: cannot read $1" >&2
  exit 2
}

# Reads one object. The body goes to stdout.
get() {
  gh api --method GET "$1" 2> /dev/null || fail_read "$1"
}

# Reads every page of a list. The pages go into one JSON array.
get_pages() {
  local pages
  pages=$(gh api --method GET --paginate "$1" 2> /dev/null) || fail_read "$1"
  printf '%s' "$pages" | jq -s '.' 2> /dev/null || fail_read "$1"
}

reasons=''
reason() { reasons="$reasons$1"$'\n'; }

stop() {
  printf '%s' "$reasons" | while IFS= read -r line; do
    [ -n "$line" ] && echo "merge-check: $line" >&2
  done
  exit 1
}

# A failed read exits inside $( ), so every assignment passes the status on.
pr_json=$(get "repos/$repo/pulls/$pr") || exit 2
repo_json=$(get "repos/$repo") || exit 2
default_branch=$(printf '%s' "$repo_json" | jq -r '.default_branch // empty')
[ -n "$default_branch" ] || fail_read "repos/$repo"
fields=$(printf '%s' "$pr_json" | jq -r '[.state, .base.repo.full_name, .base.ref, .head.sha] | map(. // "") | join("|")') \
  || fail_read "repos/$repo/pulls/$pr"
IFS='|' read -r state base_repo base_ref head <<< "$fields"
[ -n "${head:-}" ] || fail_read "repos/$repo/pulls/$pr"

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
reviewed=$(lower "$reviewed")

[ "$state" = open ] || reason "the PR is $state, not open"
[ "$(lower "$base_repo")" = "$(lower "$repo")" ] || reason "the PR base repository is $base_repo, not $repo"
[ "$base_ref" = "$default_branch" ] || reason "the PR targets $base_ref, not $default_branch"
[ "${head#"$reviewed"}" != "$head" ] || reason "head moved since the review"
[ -z "$reasons" ] || stop

runs=$(get_pages "repos/$repo/commits/$head/check-runs?per_page=100") || exit 2
statuses=$(get_pages "repos/$repo/commits/$head/status?per_page=100") || exit 2

bad=$(jq -n -r --argjson runs "$runs" --argjson st "$statuses" '
  ([$runs[].check_runs[]?] | map({name, ok: (.status == "completed"
      and (.conclusion | IN("success", "neutral", "skipped"))),
      what: (if .status == "completed" then .conclusion else .status end)})) as $r
  | ([$st[].statuses[]?] | map({name: .context, ok: (.state == "success"), what: .state})) as $s
  | ($r + $s) as $all
  | if ($all | length) == 0 then "NONE"
    else ($all | map(select(.ok | not) | "\(.name) (\(.what))") | join(", ")) end') \
  || fail_read "the checks of $head"
if [ "$bad" = NONE ]; then
  reason "no checks on $head"
elif [ -n "$bad" ]; then
  reason "checks not successful: $bad"
fi

compare=$(get "repos/$repo/compare/$default_branch...$head?per_page=1") || exit 2
behind=$(printf '%s' "$compare" | jq -r '.behind_by // empty')
[[ $behind =~ ^[0-9]+$ ]] || fail_read "the compare of $default_branch with $head"
[ "$behind" -eq 0 ] || reason "$default_branch moved since the checks ran (PR is $behind commits behind)"

if $approval; then
  me=$(gh api --method GET user --jq .login 2> /dev/null)
  [ -n "$me" ] || fail_read "user"
  reviews=$(get_pages "repos/$repo/pulls/$pr/reviews?per_page=100") || exit 2
  last=$(printf '%s' "$reviews" | jq -r '
    [.[][] | select(.state == "APPROVED")] | last // empty
    | [.user.login, .commit_id] | map(. // "") | join("|")') || fail_read "the reviews of PR $pr"
  if [ -z "$last" ]; then
    reason "no approving review"
  else
    IFS='|' read -r who commit <<< "$last"
    [ "$(lower "$who")" != "$(lower "$me")" ] || reason "the latest approving review is by $who, the account that gh uses"
    [ "$(lower "$commit")" = "$head" ] || reason "the latest approving review is not on the head commit"
  fi
fi

[ -z "$reasons" ] || stop
echo "gh pr merge $pr --repo $repo --$method --match-head-commit $head"
