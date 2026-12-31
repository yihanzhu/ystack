#!/bin/bash
# Makes a new product with scripts/new-product.sh from a scratch copy of ystack, and runs
# the checks of that product. Each case says what it holds.
set -u

root=$(git rev-parse --show-toplevel) || exit 1
scratch=$(mktemp -d) || exit 1
[ -n "$scratch" ] && [ -d "$scratch" ] || exit 1
scratch=$(cd "$scratch" && pwd -P) || exit 1
trap 'rm -rf "$scratch"' EXIT
in_ci=${GITHUB_ACTIONS:-}
unset GITHUB_ACTIONS
export YSTACK_BLOCKED_TERMS=blockedword
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
failures=0

pass() { echo "ok - $1"; }
fail() {
  echo "not ok - $1"
  sed 's/^/#   /' "$scratch/out" 2> /dev/null
  failures=$((failures + 1))
}
expect() { # NAME CODE TEXT COMMAND...
  local name=$1 want=$2 text=$3 got
  shift 3
  "$@" > "$scratch/out" 2>&1
  got=$?
  if { [ "$want" = fails ] && [ "$got" -ne 0 ]; } || [ "$got" = "$want" ]; then
    if grep -qF -- "$text" "$scratch/out"; then pass "$name"; else fail "$name: no text '$text'"; fi
  else
    fail "$name: exit $got"
  fi
}
commit() { git -C "$new" add -A && git -C "$new" -c core.hooksPath=/dev/null commit -q --allow-empty -m "$1"; }
checks() { bash "$new/.github/ci.sh"; }

mkdir -p "$scratch/ystack/scripts"
cp -R "$root/template" "$scratch/ystack/template"
cp "$root"/scripts/{new-product,check-public,get-gitleaks}.sh "$scratch/ystack/scripts/"
new=$scratch/ystack
git init -q "$new" && commit ystack
echo "not committed" > "$new/template/leftover"
make=$scratch/ystack/scripts/new-product.sh
new="$scratch/new product"

expect 'makes a new product' 0 'SPEC.md is next' "$make" "$new" 'Two Words'
(cd "$new" && find . -type f -not -path './.git/*' | LC_ALL=C sort) > "$scratch/files"
if diff - "$scratch/files" > "$scratch/out" << 'LIST'; then pass 'it holds exactly the files of a product'; else fail 'it holds exactly the files of a product'; fi
./.github/check-public.sh
./.github/ci.sh
./.github/gate/gate.py
./.github/gate/review.md
./.github/gate/review.schema.json
./.github/get-gitleaks.sh
./.github/workflows/ci.yml
./.github/workflows/gate.yml
./.github/workflows/owner.yml
./.gitignore
./AGENTS.md
./CLAUDE.md
./README.md
LIST
same=true
for file in $(git -C "$root" ls-files template/.github); do
  cmp -s "$root/$file" "$new/${file#template/}" || same=false
done
for file in check-public.sh get-gitleaks.sh; do
  cmp -s "$root/scripts/$file" "$new/.github/$file" && [ -x "$new/.github/$file" ] || same=false
done
if $same; then pass 'the gate and the checks are the ones of ystack'; else fail 'the gate and the checks are the ones of ystack'; fi
for file in AGENTS.md README.md; do
  if [ "$(head -n 1 "$new/$file")" = '# Two Words' ] && ! grep -q PRODUCT "$new/$file"; then
    pass "$file has its name"
  else
    fail "$file has its name"
  fi
done
if [ "$(cat "$new/CLAUDE.md")" = '@AGENTS.md' ]; then pass 'Claude Code loads its rules'; else fail 'Claude Code loads its rules'; fi
if [ "$(git -C "$new" symbolic-ref HEAD)" = refs/heads/main ]; then pass 'its branch is main'; else fail 'its branch is main'; fi

expect 'an existing folder stays as it is' 2 'cannot make' "$make" "$new" Other
expect 'a name with a slash is refused' 2 'in the name' "$make" "$scratch/x" 'a/b'
expect 'a call without a name is refused' 2 'usage' "$make" "$scratch/x"
if [ -e "$scratch/x" ]; then fail 'a refused call makes no folder'; else pass 'a refused call makes no folder'; fi

echo '# Spec' > "$new/SPEC.md"
commit 'Start'
expect 'the first commit passes its checks' 0 'no program yet' checks
mkdir "$new/web" && echo 'let x = 1' > "$new/web/app.js"
git -C "$new" config status.showUntrackedFiles no
expect 'a file that is not committed stops the checks' 2 'commit all files' checks
commit 'A program without a test'
expect 'a program in any language and folder needs a test' fails 'tests' checks
git -C "$new" rm -rq web
echo 'x = 1' > "$new/program.py"
mkdir "$new/tests" && touch "$new/tests/__init__.py"
commit 'An empty test folder'
expect 'an empty test folder fails' fails 'NO TESTS RAN' checks
printf 'import unittest\nimport program\n\n\nclass T(unittest.TestCase):\n    def test_x(self):\n        self.assertEqual(program.x, 1)\n' > "$new/tests/test_program.py"
commit 'A test'
expect 'a program with a good test passes' 0 'all checks passed' checks
echo 'x = 2' > "$new/program.py"
commit 'A fault'
expect 'a failed test fails' fails 'FAILED (failures=1)' checks
echo 'x = 1  # blockedword' > "$new/program.py"
commit 'A term in a file'
expect 'a private term in a file fails' 1 'blocked' checks
echo 'x = 1' > "$new/program.py"
commit $'A term below\n\nNames a blockedword'
expect 'a private term in the message fails' 1 'blocked' checks
GIT_AUTHOR_NAME=blockedword commit 'A term in the author'
expect 'a private term in the author fails' 1 'blocked' checks
GIT_COMMITTER_NAME=blockedword commit 'A term in the committer'
expect 'a private term in the committer fails' 1 'blocked' checks
commit 'Correct again'
expect 'the next commit passes' 0 'all checks passed' checks

# Only a runner of GitHub with Linux can take the network away.
if [ "$in_ci" = true ] && [ "$(uname -s)" = Linux ]; then
  expect 'in CI the tests run without the term list' 0 'all checks passed' \
    env -u YSTACK_BLOCKED_TERMS GITHUB_ACTIONS=true bash "$new/.github/ci.sh"
  printf 'import socket\nimport unittest\n\n\nclass T(unittest.TestCase):\n    def test_x(self):\n        socket.create_connection(("1.1.1.1", 53), 5).close()\n' > "$new/tests/test_network.py"
  commit 'A test that needs a network'
  expect 'in CI a test cannot reach the network' fails 'Network is unreachable' \
    env GITHUB_ACTIONS=true bash "$new/.github/ci.sh"
fi

[ "$failures" -eq 0 ]
