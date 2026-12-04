#!/bin/bash
# Checks .githooks/pre-push in a scratch repository whose check scripts are stubs
# that log their arguments.
set -u
vars=$(git rev-parse --local-env-vars) || exit 1
# shellcheck disable=SC2086 # One variable name per word.
unset $vars

hook="$(git rev-parse --show-toplevel)/.githooks/pre-push"
scratch=$(mktemp -d) || exit 1
trap 'rm -rf "$scratch"' EXIT
failures=0
log=$scratch/log
export STUB_LOG=$log

pass() { echo "ok - $1"; }
fail() { echo "not ok - $1"; failures=$((failures + 1)); }

g() { git -C "$scratch/work" -c user.name=t -c user.email=t@example.invalid "$@"; }

git init -q --bare "$scratch/origin.git"
git init -q -b main "$scratch/work"
mkdir -p "$scratch/work/scripts" "$scratch/work/.githooks"
cp "$hook" "$scratch/work/.githooks/pre-push"
cat > "$scratch/work/scripts/check.sh" <<'STUB'
#!/bin/sh
echo "check${GIT_DIR:+ with GIT_DIR}" >> "$STUB_LOG"
echo "stub check output"
echo "stub check error" >&2
exit "${CHECK_EXIT:-0}"
STUB
cat > "$scratch/work/scripts/check-public.sh" <<'STUB'
#!/bin/sh
echo "scan $*" >> "$STUB_LOG"
if [ "${SCAN_EXIT:-0}" -ne 0 ]; then
  echo "stub scan finding" >&2
  exit "$SCAN_EXIT"
fi
echo "check-public: range clean."
exit "${SCAN_EXIT:-0}"
STUB
chmod +x "$scratch/work/scripts/"*.sh "$scratch/work/.githooks/pre-push"
echo one > "$scratch/work/a.txt"
g add -A && g commit -q -m one
g config core.hooksPath .githooks
g remote add origin "$scratch/origin.git"
g push -q --no-verify origin main 2> /dev/null
main_sha=$(g rev-parse main)

# Runs a push. $1 name, $2 wanted result (ok or refused), $3 wanted log, then
# the push arguments.
expect_push() {
  local name=$1 want=$2 want_log=$3 got=ok
  shift 3
  : > "$log"
  g push -q origin "$@" > /dev/null 2>&1 || got=refused
  if [ "$got" = "$want" ] && [ "$(cat "$log")" = "$want_log" ]; then
    pass "$name"
  else
    fail "$name: push $got, log [$(tr '\n' ';' < "$log")], want $want [$want_log]"
  fi
}

g switch -q -c feature
echo two > "$scratch/work/a.txt"
g commit -q -am two
two=$(g rev-parse HEAD)
expect_push 'a new branch scans from main, then runs the checks' ok \
  "scan range $main_sha $two"$'\n'"check" feature

echo three > "$scratch/work/a.txt"
g commit -q -am three
three=$(g rev-parse HEAD)
expect_push 'an update scans from the remote commit' ok \
  "scan range $two $three"$'\n'"check" feature

echo four > "$scratch/work/a.txt"
g commit -q -am four
four=$(g rev-parse HEAD)
CHECK_EXIT=1 expect_push 'a failing check stops the push' refused \
  "scan range $three $four"$'\n'"check" feature
# A passing push prints one line. A failing check prints its output.
out=$(g push -q origin HEAD:refs/heads/quiet 2>&1)
if [ "$out" = 'pre-push: all checks passed.' ]; then
  pass 'a passing push prints one line, not the check output'
else
  fail "a passing push prints one line, not the check output: [$out]"
fi
out=$(CHECK_EXIT=3 g push -q origin HEAD:refs/heads/loud 2>&1)
case $out in
  *'stub check output'*'stub check error'*'pre-push: checks failed; the push stops.'*)
    pass 'a failing check prints its output and stops the push' ;;
  *) fail "a failing check prints its output and stops the push: [$out]" ;;
esac
g push -q origin :quiet 2> /dev/null
out=$(SCAN_EXIT=1 g push -q origin HEAD:refs/heads/scanfail 2>&1)
case $out in
  *'stub scan finding'*) pass 'a failing scan prints its output' ;;
  *) fail "a failing scan prints its output: [$out]" ;;
esac

SCAN_EXIT=1 expect_push 'a failing scan stops the push before the checks' refused \
  "scan range $three $four" feature

echo dirty > "$scratch/work/a.txt"
expect_push 'a changed work tree stops the push before the scan' refused '' feature
g push -q --no-verify origin "$two:refs/heads/old"
expect_push 'a changed work tree does not stop a deletion' ok '' :old
g checkout -q -- a.txt

g tag -a -m t v1
expect_push 'an annotated tag of the checked-out commit is scanned' ok \
  "scan range $main_sha $four"$'\n'"check" v1

# Git does not promise the order of the refs, so the hook gets them directly:
# one the remote has here, then one whose remote commit is not here.
: > "$log"
unknown=1111111111111111111111111111111111111111
if printf '%s\n' "refs/heads/feature $four refs/heads/feature $three" \
  "refs/heads/later $four refs/heads/later $unknown" |
  (cd "$scratch/work" && .githooks/pre-push origin "$scratch/origin.git") > /dev/null 2>&1 &&
  [ "$(cat "$log")" = "scan range $three $four"$'\n'"scan range $main_sha $four"$'\n'"check" ]; then
  pass 'each ref finds its own base'
else
  fail "each ref finds its own base: log [$(tr '\n' ';' < "$log")]"
fi

echo five > "$scratch/work/a.txt"
g commit -q -am five
five=$(g rev-parse HEAD)
: > "$log"
# Git runs a relative hooksPath from the current folder, so push from the checkout.
if (cd "$scratch/work" && GIT_DIR=$scratch/work/.git git push -q origin feature > /dev/null 2>&1) &&
  [ "$(cat "$log")" = "scan range $three $five"$'\n'"check" ]; then
  pass 'the checks run without GIT_DIR'
else
  fail "the checks run without GIT_DIR: log [$(tr '\n' ';' < "$log")]"
fi

g branch -q other "$two"
expect_push 'a ref that is not checked out is refused' refused '' other

expect_push 'deleting a branch runs nothing' ok '' :feature

g update-ref -d refs/remotes/origin/main
expect_push 'a new branch with no known main is refused' refused '' feature

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
