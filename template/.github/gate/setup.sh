#!/bin/bash
# Turns the merge gate on for one new repository, or checks that it is on.
#
#   setup.sh OWNER/NAME          the owner runs it once, on their own computer
#   setup.sh --check OWNER/NAME  only reads; exit 0 when the gate is on
#
# It needs a gh login with admin rights on the repository. Agents never run it. Main must
# already hold the gate files of this template, .github/ci.sh and SPEC.md, because after
# this only the gate can write main. Run `claude setup-token` first: the script asks for
# that token.
#
# The key that can write main exists only as a secret in GitHub. Each run makes a new key
# and then removes each older key that can write. After a stop in the middle, run it again.
set -euo pipefail

usage() { echo "usage: setup.sh [--check] OWNER/NAME" >&2; exit 2; }
check_only=false
[ "${1:-}" != --check ] || { check_only=true; shift; }
[ $# -eq 1 ] || usage
repo=$1
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
template=$(cd "$(dirname "$0")/../.." && pwd)

# On a failure gh prints the error body as if it were the answer, so api drops it.
api() {
  local out
  out=$(gh api -H "X-GitHub-Api-Version: 2022-11-28" "$@") || return 1
  [ -z "$out" ] || printf '%s\n' "$out"
}
bad=0
expect() { # NAME WANT GOT
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "BAD  $1: want '$2', got '$3'"; bad=1; fi
}
stop() { echo "setup.sh: $1" >&2; exit 1; }

refs='["refs/heads/gate-log","refs/heads/main"]'
locked="active branch [\"DeployKey always\"] $refs [] [\"creation\",\"update\"]"
always="active branch [] $refs [] [\"deletion\",\"non_fast_forward\"]"

# These reads give an empty value when they fail, and an empty value is BAD.
write_keys() { api --paginate "repos/$repo/keys?per_page=100" --jq '.[] | select(.read_only == false) | .id'; }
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
check_files() {
  local file dir
  for file in gate/gate.py gate/review.md gate/review.schema.json workflows/ci.yml workflows/gate.yml workflows/owner.yml; do
    expect "main has this template's $file" "$(git hash-object "$template/.github/$file")" \
      "$(api "repos/$repo/contents/.github/$file?ref=refs/heads/main" --jq .sha || true)"
  done
  expect "main has no other workflow" '["ci.yml","gate.yml","owner.yml"]' \
    "$(api "repos/$repo/contents/.github/workflows?ref=refs/heads/main" --jq '[.[].name] | sort | tojson' || true)"
  for file in .github/ci.sh SPEC.md; do
    dir=$(api "repos/$repo/contents/$file?ref=refs/heads/main" --jq .type || true)
    expect "main has $file" file "$dir"
  done
}
check_locks() {
  expect "only a deploy key writes main and gate-log" "$locked" "$(ruleset gate-locked)"
  expect "nobody deletes them or changes their history" "$always" "$(ruleset gate-always)"
}
check_environments() {
  local name
  for name in gate-review gate-land gate-owner; do
    expect "$name runs only from the branch main" "$only_main" "$(branches "$name")"
  done
  expect "gate-owner waits for the owner" "[\"${repo%%/*}\"]" "$(api "repos/$repo/environments/gate-owner" \
    --jq '[.protection_rules[] | select(.type == "required_reviewers") | .reviewers[].reviewer.login] | tojson' || true)"
  expect "workflows get a read-only token" "read false" "$(api "repos/$repo/actions/permissions/workflow" \
    --jq '"\(.default_workflow_permissions) \(.can_approve_pull_request_reviews)"' || true)"
}
check_secrets() {
  local name want
  expect "one deploy key can write" 1 "$(write_keys | grep -c . || true)"
  for name in gate-review gate-land gate-owner; do
    want='["GATE_KEY"]'
    [ "$name" != gate-review ] || want='["CLAUDE_CODE_OAUTH_TOKEN"]'
    expect "$name holds one secret" "$want" \
      "$(api "repos/$repo/environments/$name/secrets" --jq '[.secrets[].name] | tojson' || true)"
  done
  expect "no secret is open to all workflows" 0 "$(api "repos/$repo/actions/secrets" --jq .total_count || true)"
}

if $check_only; then
  check_repo; check_files; check_locks; check_environments; check_secrets
  exit "$bad"
fi

check_repo
[ "$bad" = 0 ] || stop "nothing changed."

# 1. Lock main, so that nobody changes it while the script runs. Only the gate may have
#    made the log, so a log from before the first lock stops the script.
first=$(ruleset_ids gate-locked)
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
if [ -z "$first" ] && [ -n "$(api "repos/$repo/git/matching-refs/heads/gate-log" --jq '.[] | select(.ref == "refs/heads/gate-log") | .ref')" ]; then
  stop "somebody else made the branch gate-log. Delete the rule sets and that branch, then run this again."
fi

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
    for id in $(api "repos/$repo/environments/$name/deployment-branch-policies" --jq '.branch_policies[].id'); do
      api --method DELETE "repos/$repo/environments/$name/deployment-branch-policies/$id" --silent
    done
    api --method POST "repos/$repo/environments/$name/deployment-branch-policies" --silent -f name=main -f type=branch
  fi
done

# 3. Read all of it back. No secret goes in before each part is right.
check_locks; check_files; check_environments
[ "$bad" = 0 ] || stop "no key or token was set. Correct the lines marked BAD, then run this again."

# 4. Make the key and set the secrets.
folder=$(mktemp -d)
trap 'rm -rf "${folder:?}"' EXIT
old=$(write_keys)
ssh-keygen -q -t ed25519 -N '' -C merge-gate -f "$folder/key"
api --method POST "repos/$repo/keys" --silent -f title="merge gate" -f key="$(cat "$folder/key.pub")" -F read_only=false
for name in gate-land gate-owner; do
  gh secret set GATE_KEY --repo "$repo" --env "$name" < "$folder/key"
done
rm -f "$folder/key"
for id in $old; do api --method DELETE "repos/$repo/keys/$id" --silent; done

echo "Paste the token that 'claude setup-token' printed."
gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --env gate-review

check_secrets
exit "$bad"
