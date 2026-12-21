#!/bin/bash
# Turns the merge gate on for one repository, or checks that it is on.
#
#   setup.sh OWNER/NAME          the owner runs it once, on their own computer
#   setup.sh --check OWNER/NAME  only reads; exit 0 when the gate is on
#
# It needs a gh login with admin rights on the repository. Agents never run it. Main must
# already hold the gate, .github/ci.sh and SPEC.md, because after this only the gate can
# write main. Run `claude setup-token` first: the script asks for that token.
#
# The key that can write main exists only as a secret in GitHub. The script makes a new
# key on each run, and it removes each older key that can write.
set -euo pipefail

usage() { echo "usage: setup.sh [--check] OWNER/NAME" >&2; exit 2; }
check_only=false
[ "${1:-}" != --check ] || { check_only=true; shift; }
[ $# -eq 1 ] || usage
repo=$1
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage

api() { gh api -H "X-GitHub-Api-Version: 2022-11-28" "$@"; }
bad=0
expect() { # NAME WANT GOT
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "BAD  $1: want '$2', got '$3'"; bad=1; fi
}

rules_locked='[{"type":"creation"},{"type":"update"}]'
rules_always='[{"type":"deletion"},{"type":"non_fast_forward"}]'

# Reads the state back from GitHub. A failed read gives an empty value, which is BAD.
check() {
  expect "the repository is public" public "$(api "repos/$repo" --jq .visibility || true)"
  expect "the default branch is main" main "$(api "repos/$repo" --jq .default_branch || true)"
  expect "one deploy key can write" 1 \
    "$(api "repos/$repo/keys?per_page=100" --jq '[.[] | select(.read_only == false)] | length' || true)"
  local name want ids
  for name in gate-locked gate-always; do
    ids=$(api "repos/$repo/rulesets?per_page=100" --jq ".[] | select(.name == \"$name\") | .id" || true)
    if [[ ! $ids =~ ^[0-9]+$ ]]; then expect "one rule set $name" 1 "${ids:-none}"; continue; fi
    if [ "$name" = gate-locked ]; then
      want='active ["DeployKey always"] ["refs/heads/gate-log","~DEFAULT_BRANCH"] [] ["creation","update"]'
    else
      want='active [] ["refs/heads/gate-log","~DEFAULT_BRANCH"] [] ["deletion","non_fast_forward"]'
    fi
    expect "rule set $name" "$want" "$(api "repos/$repo/rulesets/$ids" --jq '"\(.enforcement) " +
      ([.bypass_actors[] | "\(.actor_type) \(.bypass_mode)"] | tojson) + " " +
      (.conditions.ref_name.include | sort | tojson) + " " + (.conditions.ref_name.exclude | tojson) + " " +
      ([.rules[].type] | sort | tojson)' || true)"
  done
  for name in gate-review gate-land gate-owner; do
    expect "$name runs only from the branch main" '["branch main"]' \
      "$(api "repos/$repo/environments/$name/deployment-branch-policies" \
        --jq '[.branch_policies[] | "\(.type) \(.name)"] | tojson' || true)"
    want='["GATE_KEY"]'
    [ "$name" != gate-review ] || want='["CLAUDE_CODE_OAUTH_TOKEN"]'
    expect "$name holds one secret" "$want" \
      "$(api "repos/$repo/environments/$name/secrets" --jq '[.secrets[].name] | tojson' || true)"
  done
  expect "gate-owner waits for the owner" "[\"${repo%%/*}\"]" "$(api "repos/$repo/environments/gate-owner" \
    --jq '[.protection_rules[] | select(.type == "required_reviewers") | .reviewers[].reviewer.login] | tojson' || true)"
  expect "no secret is open to all workflows" 0 "$(api "repos/$repo/actions/secrets" --jq .total_count || true)"
  expect "workflows get a read-only token" "read false" "$(api "repos/$repo/actions/permissions/workflow" \
    --jq '"\(.default_workflow_permissions) \(.can_approve_pull_request_reviews)"' || true)"
}

if $check_only; then
  check
  exit "$bad"
fi

for file in .github/gate/gate.py .github/workflows/gate.yml .github/workflows/owner.yml \
  .github/workflows/ci.yml .github/ci.sh SPEC.md; do
  api "repos/$repo/contents/$file?ref=refs/heads/main" --silent \
    || { echo "main has no $file. Push it first."; exit 1; }
done
[ "$(api "repos/$repo" --jq .visibility)" = public ] \
  || { echo "The repository must be public: GitHub Free has no rules for private ones."; exit 1; }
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
  have=$(api "repos/$repo/environments/$name/deployment-branch-policies" --jq '[.branch_policies[].name] | tojson')
  [ "$have" = '["main"]' ] || api --method POST "repos/$repo/environments/$name/deployment-branch-policies" \
    --silent -f name=main -f type=branch
done

for name in gate-locked gate-always; do
  rules=$rules_always bypass='[]'
  if [ "$name" = gate-locked ]; then
    rules=$rules_locked bypass='[{"actor_id":null,"actor_type":"DeployKey","bypass_mode":"always"}]'
  fi
  id=$(api "repos/$repo/rulesets?per_page=100" --jq ".[] | select(.name == \"$name\") | .id")
  method=POST path=repos/$repo/rulesets
  [ -z "$id" ] || { method=PUT path=repos/$repo/rulesets/$id; }
  api --method "$method" "$path" --silent --input - << JSON
{"name": "$name", "target": "branch", "enforcement": "active", "bypass_actors": $bypass,
 "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH", "refs/heads/gate-log"], "exclude": []}},
 "rules": $rules}
JSON
done

folder=$(mktemp -d)
trap 'rm -rf "${folder:?}"' EXIT
ssh-keygen -q -t ed25519 -N '' -C merge-gate -f "$folder/key"
old=$(api "repos/$repo/keys?per_page=100" --jq '.[] | select(.read_only == false) | .id')
api --method POST "repos/$repo/keys" --silent -f title="merge gate" -f key="$(cat "$folder/key.pub")" -F read_only=false
for name in gate-land gate-owner; do
  gh secret set GATE_KEY --repo "$repo" --env "$name" < "$folder/key"
done
for id in $old; do api --method DELETE "repos/$repo/keys/$id" --silent; done

echo "Paste the token that 'claude setup-token' printed."
gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --env gate-review

check
exit "$bad"
