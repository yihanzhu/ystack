#!/bin/bash
# The checks of each commit. Run it on your computer after the commit and before the push.
set -euo pipefail
cd "$(dirname "$0")/.."
open=$(git status --porcelain --untracked-files=all)
[ -z "$open" ] || { echo "ci: commit all files first, because CI sees only the commit." >&2; exit 2; }

# 1. No secret and no private detail in the files, the message or the author. The list of
# private terms is only on the owner's computer. CI gets a term that is in no file instead.
[ "${GITHUB_ACTIONS:-}" != true ] || export YSTACK_BLOCKED_TERMS="no-list-$RANDOM-$RANDOM-$RANDOM"
bash .github/get-gitleaks.sh > /dev/null
bash .github/check-public.sh tree
message=$(mktemp)
trap 'rm -f "$message"' EXIT
git log -1 --format='%an <%ae>%n%cn <%ce>%n%n%B' > "$message"
bash .github/check-public.sh message "$message"

# 2. The tests. In CI they have no network, so a test that needs one fails. A product in
# another language changes the command here, and nothing above.
program=$(git ls-files -- ':!.github' ':!*.md' ':!.gitignore')
[ -n "$program" ] || { echo "ci: no program yet."; exit 0; }
tests=(python3 -W error -m unittest discover -s tests -t . -v)
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  # shellcheck disable=SC2016 # The inner bash fills these in.
  sudo unshare --net bash -c 'ip link set lo up && exec setpriv --reuid "$0" --regid "$1" --clear-groups "${@:2}"' \
    "$(id -u)" "$(id -g)" "${tests[@]}"
else
  "${tests[@]}"
fi
echo "ci: all checks passed."
