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

# The script writes no file: a read-only sandbox must still work.

fail_read() {
  echo "merge-check: cannot read $1" >&2
  exit 2
}

# Reads one object. The body goes to stdout.
get() {
  gh api --method GET "$1" 2> /dev/null || fail_read "$1"
}

# Reads every page of a list. The pages go into one JSON array. Each page must
# be a list, or (with a second argument) an object that holds that list.
get_pages() {
  local pages
  pages=$(gh api --method GET --paginate "$1" 2> /dev/null) || fail_read "$1"
  printf '%s' "$pages" | jq -s --arg key "${2:-}" '
    if length > 0 and all(.[]; (if $key == "" then . else (try .[$key] catch null) end) | type == "array")
    then . else error("bad page") end' 2> /dev/null || fail_read "$1"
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
default_branch=$(printf '%s' "$repo_json" | jq -r '.default_branch // empty') || fail_read "repos/$repo"
[ -n "$default_branch" ] || fail_read "repos/$repo"
pj() { printf '%s' "$pr_json" | jq -r "$1"; }
state=$(pj '.state // ""') || fail_read "repos/$repo/pulls/$pr"
base_repo=$(pj '.base.repo.full_name // ""') || fail_read "repos/$repo/pulls/$pr"
base_ref=$(pj '.base.ref // ""') || fail_read "repos/$repo/pulls/$pr"
head=$(pj '.head.sha // ""') || fail_read "repos/$repo/pulls/$pr"
# The command pins the full SHA from the forge, never the caller's prefix.
[[ $head =~ ^[0-9a-fA-F]{40}$ ]] || fail_read "repos/$repo/pulls/$pr"

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
reviewed=$(lower "$reviewed")
head=$(lower "$head")

[ "$state" = open ] || reason "the PR is $state, not open"
[ "$(lower "$base_repo")" = "$(lower "$repo")" ] || reason "the PR base repository is $base_repo, not $repo"
[ "$base_ref" = "$default_branch" ] || reason "the PR targets $base_ref, not $default_branch"
[ "${head#"$reviewed"}" != "$head" ] || reason "head moved since the review"
[ -z "$reasons" ] || stop

# filter=all keeps a failed run that a later run on the same commit replaced.
# A run that is not completed is stale when a later completed run (higher id)
# has the same name and app. Cloudflare Pages leaves such a run behind.
runs=$(get_pages "repos/$repo/commits/$head/check-runs?filter=all&per_page=100" check_runs) || exit 2
statuses=$(get_pages "repos/$repo/commits/$head/statuses?per_page=100") || exit 2

# The endpoint returns at most 1,000 check runs, even with pagination. A count
# at the cap, or above what came back, may hide a failed run.
printf '%s' "$runs" | jq -e '. as $pages | [.[].check_runs[]] | length as $n
  | ([$pages[].total_count | numbers] | max // 0) as $total
  | $n < 1000 and $total <= $n' > /dev/null 2>&1 \
  || fail_read "all check runs of $head (the endpoint may hide some)"

# The pages go in on stdin: a large page must not hit the argument limit.
bad=$(printf '%s\n%s\n' "$runs" "$statuses" | jq -n -r '
  input as $runs | input as $st
  | ([$runs[].check_runs[]]) as $cr
  | ($cr | map({name, ok: (
      if .status == "completed" then (.conclusion | IN("success", "neutral", "skipped"))
      else . as $x
        | ($x.id | type) == "number" and ($x.app.id | type) == "number"
          and any($cr[]; .name == $x.name and .app.id == $x.app.id
            and .status == "completed" and (.id | type) == "number" and .id > $x.id)
      end),
      what: (if .status == "completed" then .conclusion else .status end)})) as $r
  | ([$st[][]] | map({name: .context, ok: (.state == "success"), what: .state})) as $s
  | ($r + $s) as $all
  | if ($all | length) == 0 then "NONE"
    else ($all | map(select(.ok | not) | "\(.name) (\(.what))") | join(", ")) end') \
  || fail_read "the checks of $head"
if [ "$bad" = NONE ]; then
  reason "no checks on $head"
elif [ -n "$bad" ]; then
  reason "checks not successful: $bad"
fi

# The request layer decodes percent escapes, so the branch name goes in encoded.
# A slash stays: the compare route reads it as part of the name.
ref=$(jq -rn --arg b "$default_branch" '$b | @uri | gsub("%2F"; "/")') || fail_read "repos/$repo"
compare=$(get "repos/$repo/compare/$ref...$head?per_page=1") || exit 2
behind=$(printf '%s' "$compare" | jq -r 'if type == "object" then .behind_by // empty else empty end') \
  || fail_read "the compare of $default_branch with $head"
[[ $behind =~ ^[0-9]+$ ]] || fail_read "the compare of $default_branch with $head"
[ "$behind" -eq 0 ] || reason "$default_branch moved since the checks ran (PR is $behind commits behind)"

if $approval; then
  # The login must look like a login: an error body must not pass as one.
  me=$(gh api --method GET user --jq '.login // empty' 2> /dev/null) || fail_read "user"
  [[ $me =~ ^[A-Za-z0-9][A-Za-z0-9._-]*(\[bot\])?$ ]] || fail_read "user"
  reviews=$(get_pages "repos/$repo/pulls/$pr/reviews?per_page=100") || exit 2
  # Only the latest verdict of each reviewer counts. A comment is no verdict.
  # A later change request or dismissal replaces an approval.
  last=$(printf '%s' "$reviews" | jq -r '
    [.[][]] | to_entries | map(.value + {i: .key})
    | map(select(.state | IN("APPROVED", "CHANGES_REQUESTED", "DISMISSED")))
    | group_by((.user.login // "") | ascii_downcase) | map(max_by(.i))
    | map(select(.state == "APPROVED")) | max_by(.i) // empty
    | [.user.login, .commit_id] | map(. // "") | join("|")') || fail_read "the reviews of PR $pr"
  if [ -z "$last" ]; then
    reason "no approving review"
  else
    who=${last%%|*}
    commit=${last#*|}
    if [ -z "$who" ]; then
      reason "the latest approving review has no author, so it may be the account that gh uses"
    elif [ "$(lower "$who")" = "$(lower "$me")" ]; then
      reason "the latest approving review is by $who, the account that gh uses"
    fi
    [ "$(lower "$commit")" = "$head" ] || reason "the latest approving review is not on the head commit"
  fi
fi

[ -z "$reasons" ] || stop
echo "gh pr merge $pr --repo $repo --$method --match-head-commit $head"
