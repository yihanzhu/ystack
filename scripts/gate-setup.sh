#!/bin/bash
# Turns the merge gate on for one new repository, or checks that it is on.
#
#   scripts/gate-setup.sh OWNER/NAME          the owner runs it once, on their own computer
#   scripts/gate-setup.sh --token OWNER/NAME  the owner gives a new reviewer token, once a year
#   scripts/gate-setup.sh --check OWNER/NAME  only reads; exit 0 when the gate is on. Nobody can
#                                             read a secret, so it cannot see a token that expired
#
# It needs admin rights on the repository, also with --check. Agents can use each login that
# stays on this computer, so no login with these rights stays. The script then asks for a
# token that lives for one day, and keeps it in memory only.
#
# Main must already hold the files of template/.github, and also .github/ci.sh and SPEC.md,
# because after this only the gate can write main. Run `claude setup-token` first: the
# script asks for that token, and tries it before it changes anything.
#
# The key that can write main exists only as a secret in GitHub. Each run removes every key
# that can write, makes a new one, and deletes the old workflow runs. After a stop in the
# middle, run it again.
set -euo pipefail

usage() { echo "usage: gate-setup.sh [--check | --token] OWNER/NAME" >&2; exit 2; }
mode=all
case "${1:-}" in --check | --token) mode=$1; shift ;; esac
[ $# -eq 1 ] || usage
repo=$1
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
template=$(cd "$(dirname "$0")/.." && pwd)/template

# On a failure gh prints the error body as if it were the answer, so api drops it.
api() {
  local out
  out=$(gh api -H "X-GitHub-Api-Version: 2022-11-28" "$@") || return 1
  [ -z "$out" ] || printf '%s\n' "$out"
}
bad=0
expect() { # NAME WANT GOT
  if [ -n "$2" ] && [ "$2" = "$3" ]; then echo "ok   $1"; else echo "BAD  $1: want '$2', got '$3'"; bad=1; fi
}
stop() { echo "gate-setup.sh: $1" >&2; exit 1; }
for tool in gh git ssh-keygen claude; do
  [ "$mode" != --check ] || [ "$tool" = gh ] || [ "$tool" = git ] || continue
  command -v "$tool" > /dev/null || stop "this computer has no command $tool. Nothing changed."
done
# A terminal can break a long token into lines, so an empty line ends it. A token never
# becomes an argument, because other users see those.
read_token() { # WHAT START
  local line
  echo "Paste $1. Then press Return twice. It stays hidden."
  token=
  while IFS= read -rs line && [ -n "$line" ]; do token+=$line; done
  token=$(printf %s "$token" | tr -d '[:space:]')
  [ -n "$token" ] || stop "no token. Nothing changed."
  [[ $token == "$2"* ]] || stop "this is another token, because it does not start with $2. Nothing changed."
}
export GH_HOST=github.com
if ! api "repos/$repo/actions/permissions" --silent 2> /dev/null; then
  echo "This computer's login cannot read the settings of $repo. Open this page, choose only this repository, and make the token:"
  echo "https://github.com/settings/personal-access-tokens/new?name=gate-setup&target_name=${repo%%/*}&expires_in=1&administration=write&environments=write&actions=write&secrets=read&contents=read"
  read_token "that token" github_pat_
  export GH_TOKEN=$token
  api "repos/$repo/actions/permissions" --silent || stop "this token cannot read the settings of $repo. Nothing changed."
fi
repo=$(api "repos/$repo" --jq .full_name) || stop "cannot read $1."

workflows="ci.yml gate.yml owner.yml"
refs='["refs/heads/gate-log","refs/heads/main"]'
locked="active branch [\"DeployKey always\"] $refs [] [\"creation\",\"update\"]"
always="active branch [] $refs [] [\"deletion\",\"non_fast_forward\"]"

# These reads give an empty value when they fail, and an empty value is BAD.
# GitHub can start an old run again for 30 days, with the files of its own commit and with
# today's secrets. So no run from before the lock may stay.
old_runs() {
  local id since
  id=$(ruleset_ids gate-locked) || return 0
  [[ $id =~ ^[0-9]+$ ]] || return 0
  # GitHub gives a local time, such as 2026-01-02T03:04:05.678-04:00. The filter needs UTC.
  since=$(api "repos/$repo/rulesets/$id" --jq '.created_at | sub("\\.[0-9]+"; "") | sub("Z$"; "+0000")
    | sub("(?<h>[+-][0-9]{2}):(?<m>[0-9]{2})$"; "\(.h)\(.m)") | strptime("%Y-%m-%dT%H:%M:%S%z") | mktime | todate') || return 0
  [[ $since =~ ^[0-9T:-]+Z$ ]] || return 0
  api "repos/$repo/actions/runs?per_page=1&created=%3C%3D$since" --jq .total_count || true
}
write_keys() { api --paginate "repos/$repo/keys?per_page=100" --jq ".[] | select(.read_only == false) | .$1"; } # FIELD
ruleset_ids() { api --paginate "repos/$repo/rulesets?per_page=100" --jq ".[] | select(.name == \"$1\") | .id"; }
ruleset() {
  local id
  id=$(ruleset_ids "$1") || return 0
  [[ $id =~ ^[0-9]+$ ]] || { echo "${id:-none}"; return 0; }
  api "repos/$repo/rulesets/$id" --jq '"\(.enforcement) \(.target) " +
    ([.bypass_actors[] | "\(.actor_type) \(.bypass_mode)"] | tojson) + " " +
    (.conditions.ref_name.include | sort | tojson) + " " + (.conditions.ref_name.exclude | tojson) + " " +
    ([.rules[].type] | sort | tojson)' || true
}
branches() {
  api "repos/$repo/environments/$1" --jq '.deployment_branch_policy | "custom \(.custom_branch_policies)"' || true
  api "repos/$repo/environments/$1/deployment-branch-policies" \
    --jq '[.branch_policies[] | "\(.type) \(.name)"] | tojson' || true
}
only_main=$'custom true\n["branch main"]'

check_repo() {
  expect "the repository is public" public "$(api "repos/$repo" --jq .visibility || true)"
  expect "the default branch is main" main "$(api "repos/$repo" --jq .default_branch || true)"
}
# Main must hold exactly these gate files and no other workflow.
# These can stop the gate, or make it unsafe, after the setup did all its own parts.
other_rules() { # BRANCH
  local ours
  ours=$(api --paginate "repos/$repo/rulesets?per_page=100" \
    --jq '.[] | select(.name == "gate-locked" or .name == "gate-always") | .id' | tr '\n' ',') || return 0
  api "repos/$repo/rules/branches/$1?per_page=100" \
    --jq "[.[] | select(.ruleset_id as \$id | [${ours%,}] | index(\$id) | not) | .type] | tojson" || true
}
check_surroundings() {
  local name actions
  actions=$(api "repos/$repo/actions/permissions" --jq '"\(.enabled) \(.allowed_actions)"' || true)
  [ "$actions" != "true selected" ] || actions="true $(api "repos/$repo/actions/permissions/selected-actions" \
    --jq 'if .github_owned_allowed then "all" else "without actions/checkout" end' || true)"
  expect "GitHub Actions is on, with GitHub's own actions" "true all" "$actions"
  expect "no secret is open to all workflows" 0 "$(api "repos/$repo/actions/secrets" --jq .total_count || true)"
  for name in main gate-log; do
    expect "$name has no other rule" '[]' "$(other_rules "$name")"
  done
  # shellcheck disable=SC2016 # GitHub fills in $o and $n.
  expect "no branch has the older kind of protection" 0 "$(api graphql -f o="${repo%%/*}" -f n="${repo##*/}" \
    -f query='query($o:String!,$n:String!){repository(owner:$o,name:$n){branchProtectionRules{totalCount}}}' \
    --jq .data.repository.branchProtectionRules.totalCount || true)"
}
check_workflows() {
  local file
  for file in $workflows; do
    expect "the workflow $file is on" active "$(api "repos/$repo/actions/workflows/$file" --jq .state || true)"
  done
}
check_files() {
  local file dir
  # shellcheck disable=SC2086 # The names hold no space.
  for file in gate/gate.py gate/review.md gate/review.schema.json $(printf 'workflows/%s ' $workflows); do
    expect "main has this template's $file" "$(git hash-object "$template/.github/$file")" \
      "$(api "repos/$repo/contents/.github/$file?ref=refs/heads/main" --jq .sha || true)"
  done
  expect "main has no other workflow" '["ci.yml","gate.yml","owner.yml"]' \
    "$(api "repos/$repo/contents/.github/workflows?ref=refs/heads/main" --jq '[.[].name] | sort | tojson' || true)"
  for file in .github/ci.sh SPEC.md; do
    dir=$(api "repos/$repo/contents/$file?ref=refs/heads/main" --jq .type || true)
    expect "main has $file" file "$dir"
  done
  # The gate reads this line in the same way.
  file=$(api "repos/$repo/contents/SPEC.md?ref=refs/heads/main" --jq '.content | gsub("\n"; "") | @base64d' |
    grep '^Budget:' || true)
  [[ ! $file =~ ^Budget:\ [1-9][0-9]{0,2}\ PRs\ and\ [1-9][0-9]?\ days\.?$ ]] || file=one
  expect "SPEC.md has one line such as 'Budget: 30 PRs and 7 days.'" one "$file"
}
check_locks() {
  expect "only a deploy key writes main and gate-log" "$locked" "$(ruleset gate-locked)"
  expect "nobody deletes them or changes their history" "$always" "$(ruleset gate-always)"
}
check_environments() {
  local name want
  for name in gate-review gate-land gate-owner; do
    expect "$name runs only from the branch main" "$only_main" "$(branches "$name")"
    want='["branch_policy"]'
    [ "$name" != gate-owner ] || want='["branch_policy","required_reviewers"]'
    expect "$name has no other rule that makes it wait" "$want" \
      "$(api "repos/$repo/environments/$name" --jq '[.protection_rules[].type] | sort | tojson' || true)"
  done
  expect "gate-owner waits for the owner" "[\"${repo%%/*}\"]" "$(api "repos/$repo/environments/gate-owner" \
    --jq '[.protection_rules[] | select(.type == "required_reviewers") | .reviewers[].reviewer.login] | tojson' || true)"
  expect "workflows get a read-only token" "read false" "$(api "repos/$repo/actions/permissions/workflow" \
    --jq '"\(.default_workflow_permissions) \(.can_approve_pull_request_reviews)"' || true)"
}
check_secrets() {
  local name want made
  expect "one deploy key can write" 1 "$(write_keys id | grep -c . || true)"
  # An interrupted setup can leave the secret of a key that is gone. All these times are UTC.
  made=$(write_keys created_at || true)
  for name in gate-land gate-owner; do
    want=$(api "repos/$repo/environments/$name/secrets/GATE_KEY" --jq .updated_at || true)
    [ -z "$made" ] || [ -z "$want" ] || [[ $want < $made ]] || want=newer
    expect "$name holds the key that can write" newer "$want"
  done
  for name in gate-review gate-land gate-owner; do
    want='["GATE_KEY"]'
    [ "$name" != gate-review ] || want='["CLAUDE_CODE_OAUTH_TOKEN"]'
    expect "$name holds one secret" "$want" \
      "$(api "repos/$repo/environments/$name/secrets" --jq '[.secrets[].name] | tojson' || true)"
  done
}

if [ "$mode" = --check ]; then
  check_repo; check_files; check_surroundings; check_workflows; check_locks; check_environments; check_secrets
  expect "no workflow run is older than the lock" 0 "$(old_runs)"
  exit "$bad"
fi

check_repo
if [ "$mode" = all ]; then
  check_files; check_surroundings
  names=$(api "repos/$repo/environments?per_page=100" --jq '.environments[].name | select(startswith("gate-"))')
  for name in $names; do
    expect "$name holds no other secret" '[]' "$(api "repos/$repo/environments/$name/secrets" \
      --jq '[.secrets[].name | select(. != "GATE_KEY" and . != "CLAUDE_CODE_OAUTH_TOKEN")] | tojson' || true)"
  done
fi
[ "$mode" != --token ] || { check_locks; check_environments; }
[ "$bad" = 0 ] || stop "nothing changed. Correct the lines marked BAD, then run this again."

folder=$(mktemp -d)
trap 'rm -rf "${folder:?}"' EXIT

# The trial uses the model of the gate.
read_token "the token that 'claude setup-token' printed" sk-ant-
echo "Trying the token..."
model=$(sed -n 's/^MODEL = "\(.*\)"$/\1/p' "$template/.github/gate/gate.py")
# shellcheck disable=SC2016 # The inner bash reads the token.
answer=$(printf '%s\nAnswer with the word ok.\n' "$token" | env -i PATH="$PATH" HOME="$folder" bash -c '
  IFS= read -r CLAUDE_CODE_OAUTH_TOKEN; export CLAUDE_CODE_OAUTH_TOKEN; cd "$HOME" || exit 1
  exec claude -p --safe-mode --tools "" --no-session-persistence --model "$0"' "$model" 2> "$folder/problem") \
  || stop "the trial of the token failed, so nothing changed. Claude says: ${answer:-$(tail -3 "$folder/problem")}"
set_token() { printf %s "$token" | gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --env gate-review; }
if [ "$mode" = --token ]; then
  set_token
  echo "The reviewer of $repo has a new token."
  exit 0
fi

# 1. Lock main, and take away each key that can write it.
for name in gate-always gate-locked; do
  rules='[{"type":"deletion"},{"type":"non_fast_forward"}]' bypass='[]'
  if [ "$name" = gate-locked ]; then
    rules='[{"type":"creation"},{"type":"update"}]'
    bypass='[{"actor_id":null,"actor_type":"DeployKey","bypass_mode":"always"}]'
  fi
  id=$(ruleset_ids "$name")
  method=POST path=repos/$repo/rulesets
  [ -z "$id" ] || { method=PUT path=repos/$repo/rulesets/$id; }
  api --method "$method" "$path" --silent --input - << JSON
{"name": "$name", "target": "branch", "enforcement": "active", "bypass_actors": $bypass,
 "conditions": {"ref_name": {"include": $refs, "exclude": []}}, "rules": $rules}
JSON
done
keys=$(write_keys id)
for id in $keys; do api --method DELETE "repos/$repo/keys/$id" --silent; done

# 2. Set the environments: each secret works only in a run of the branch main.
owner_id=$(api "users/${repo%%/*}" --jq .id)
api --method PUT "repos/$repo/actions/permissions/workflow" --silent \
  -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
for name in gate-review gate-land gate-owner; do
  reviewers=null
  [ "$name" != gate-owner ] || reviewers="[{\"type\":\"User\",\"id\":$owner_id}]"
  api --method PUT "repos/$repo/environments/$name" --silent --input - << JSON
{"reviewers": $reviewers, "prevent_self_review": false,
 "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
  if [ "$(branches "$name")" != "$only_main" ]; then
    policies=$(api "repos/$repo/environments/$name/deployment-branch-policies" --jq '.branch_policies[].id')
    for id in $policies; do
      api --method DELETE "repos/$repo/environments/$name/deployment-branch-policies/$id" --silent
    done
    api --method POST "repos/$repo/environments/$name/deployment-branch-policies" --silent -f name=main -f type=branch
  fi
done

# Somebody can have turned a workflow off.
for file in $workflows; do
  state=$(api "repos/$repo/actions/workflows/$file" --jq .state)
  [ "$state" = active ] || api --method PUT "repos/$repo/actions/workflows/$file/enable" --silent
done

# 3. Only the gate makes the log. A log from before the first key is not from the gate.
log=$(api "repos/$repo/git/matching-refs/heads/gate-log" --jq '.[] | select(.ref == "refs/heads/gate-log") | .ref')
have=$(api "repos/$repo/environments/gate-land/secrets" --jq '.secrets[].name')
if [ -n "$log" ] && [ -z "$have" ]; then
  stop "somebody else made the branch gate-log. Delete the rule set gate-always and that branch, then run this again."
fi

# 4. Read all of it back. No secret goes in before each part is right.
check_files; check_surroundings; check_workflows; check_locks; check_environments
expect "no key can write main yet" none "$(keys=$(write_keys id) && echo "${keys:-none}")"
[ "$bad" = 0 ] || stop "main is locked, and no key was set. To change a file on main, first delete the rule set gate-locked. Then run this again."

# 5. Delete the runs that exist now. A run that still works is cancelled first.
last=$(api "repos/$repo/actions/runs?per_page=1" --jq '.workflow_runs[0].id // 0')
echo "Deleting the old workflow runs..."
for ((try = 0; ; try++)); do
  runs=$(api --paginate "repos/$repo/actions/runs?per_page=100" --jq ".workflow_runs[] | select(.id <= $last) | \"\(.id) \(.status)\"")
  [ -n "$runs" ] || break
  [ "$try" -lt 30 ] || stop "some old workflow runs do not go away. No key was set. Run this again."
  [ "$try" = 0 ] || sleep "${GATE_SETUP_WAIT:-5}"
  while read -r id status; do
    if [ "$status" = completed ]; then
      api --method DELETE "repos/$repo/actions/runs/$id" --silent || true
    else
      api --method POST "repos/$repo/actions/runs/$id/cancel" --silent || true
    fi
  done <<< "$runs"
done

# 6. Make the key and set the secrets. The owner adds the key on the website: GitHub can delete
# a key that a token added, when that token goes away.
ssh-keygen -q -t ed25519 -N '' -C merge-gate -f "$folder/key"
key=$(cut -d ' ' -f 1,2 "$folder/key.pub")
echo "Open https://github.com/$repo/settings/keys/new and give the key a title, such as merge gate."
echo "Paste this line as the key, turn on 'Allow write access', and add the key:"
echo "$key"
for try in 1 2 3; do
  echo "Then press Return here."
  IFS= read -r || true
  have=$(write_keys key)
  [ "$have" != "$key" ] || break
  echo "GitHub does not show this key as the only one with write access. To correct a key, delete it there and add it again."
  [ "$try" -lt 3 ] || stop "the gate has no key. Each key with write access that is there can write main: delete it, or run this again."
done
for name in gate-land gate-owner; do
  gh secret set GATE_KEY --repo "$repo" --env "$name" < "$folder/key"
done
rm -f "$folder/key"

set_token

check_secrets
expect "the key is still the one that this run made" "$key" "$(write_keys key || true)"
[ "$bad" = 0 ] || stop "the gate is not ready. Correct the lines marked BAD, then run this again."
echo "The merge gate is on for $repo."
echo "Each PR that is open now needs a new commit, because its old CI run is gone."
