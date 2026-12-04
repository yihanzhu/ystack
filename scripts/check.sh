#!/bin/bash
# Runs every check in this repo. It runs them all, then exits 1 if any failed.
# The pre-push hook runs it on each pushed commit.
#
#   scripts/check.sh                    all checks
#   scripts/check.sh --skip-tree        all but the tree scan, for the CI checks job
#   scripts/check.sh --skip-shellcheck  all but shellcheck, for CI's macOS leg
#
# CI's guard job scans the tree with the base commit's scanner and the term
# secret, so the checks job skips that scan and never sees the term list.
set -uo pipefail

# CI installs this version too; ci.yml holds its digest. Change both together.
shellcheck_version=0.11.0

skip_tree=false
skip_shellcheck=false
for arg; do
  case $arg in
    --skip-tree) skip_tree=true ;;
    --skip-shellcheck) skip_shellcheck=true ;;
    *) echo "usage: scripts/check.sh [--skip-tree] [--skip-shellcheck]" >&2; exit 2 ;;
  esac
done

# The tests make scratch repositories. Git's own variables, such as GIT_DIR
# from a hook, would point them at this one.
vars=$(git rev-parse --local-env-vars) || exit 2
# shellcheck disable=SC2086 # One variable name per word.
unset $vars
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2

failed=()

echo "== shellcheck"
got=$(shellcheck --version 2> /dev/null | awk '/^version:/ { print $2 }')
if $skip_shellcheck; then
  echo "skipped"
elif [ "$got" != "$shellcheck_version" ]; then
  echo "shellcheck ${got:-is missing}; this repo pins $shellcheck_version."
  failed+=("shellcheck version")
elif ! git ls-files -z -- '*.sh' .githooks | xargs -0 -r shellcheck -x -S style; then
  failed+=(shellcheck)
fi

# The commit and push hooks run the public-repo check only when Git uses them.
# CI checks out a fresh copy without them and scans in its guard job instead.
echo "== git hooks"
hooks_ok=true
# The file on disk counts too: with core.fileMode off, the index keeps 100755.
not_run=$(git ls-files -s -- .githooks | while read -r mode _ _ file; do
  [ "$mode" = 100755 ] && [ -x "$file" ] || echo "$file"
done)
if [ -n "$not_run" ]; then
  echo "Git skips a hook that is not executable: ${not_run//$'\n'/ }. Run: git update-index --chmod=+x FILE"
  hooks_ok=false
fi
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "hooks path not checked in CI"
elif [ "$(git config core.hooksPath)" != .githooks ]; then
  echo "Git does not run this repo's hooks. Run: git config core.hooksPath .githooks"
  hooks_ok=false
fi
$hooks_ok || failed+=("git hooks")

# The public-repo test needs the pinned gitleaks. This also installs it in CI.
echo "== gitleaks"
if ! scripts/get-gitleaks.sh; then
  failed+=(gitleaks)
fi

for test in tests/*.test.sh; do
  echo "== $test"
  bash "$test" < /dev/null || failed+=("$test")
done

if ! $skip_tree; then
  echo "== check-public tree"
  scripts/check-public.sh tree || failed+=("check-public tree")
fi

echo
if [ "${#failed[@]}" -gt 0 ]; then
  printf 'failed: %s\n' "${failed[@]}"
  exit 1
fi
echo "check.sh: all checks passed."
