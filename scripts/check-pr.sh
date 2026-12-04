#!/bin/bash
# Checks a PR's text against its diff. CI's `pr-body` job runs the copy from the
# base commit, so a PR cannot change the check that judges it.
#
#   scripts/check-pr.sh BASE HEAD FILE
#
# FILE holds the PR title, a blank line, then the body. BASE and HEAD are
# commits; the PR's files are those that HEAD changes since its merge base with
# BASE. To check a draft before `gh pr create`, pass origin/main and HEAD.
set -u
export LC_ALL=C

if [ "$#" -ne 3 ]; then
  echo "usage: scripts/check-pr.sh BASE HEAD FILE" >&2
  exit 2
fi
file=$3
if ! base=$(git rev-parse -q --verify "$1^{commit}") ||
  ! head=$(git rev-parse -q --verify "$2^{commit}"); then
  echo "check-pr: cannot read the commits $1 and $2." >&2
  exit 2
fi
if ! text=$(cat -- "$file"); then
  echo "check-pr: cannot read $file." >&2
  exit 2
fi
list=$(mktemp) || exit 2
trap 'rm -f "$list"' EXIT
if ! git diff -z --no-renames --name-only "$base...$head" > "$list"; then
  echo "check-pr: cannot list the files of $1...$2." >&2
  exit 2
fi
failed=0

if ! grep -qiE 'roadmap[: ]+(step[: ]+)?[0-9]|\(step [0-9]|no roadmap step fits' <<< "$text"; then
  echo 'check-pr: the PR text names no roadmap step. Write "Roadmap step N" in the'
  echo '  body, or write "No roadmap step fits." and say why.'
  failed=1
fi

# What counts as code for independent review. Renames count at both paths.
first_code=
while IFS= read -r -d '' path; do
  case $path in
    .github/* | .claude/* | .githooks/* | scripts/* | tests/*) ;;
    kit/*.md) continue ;;
    kit/*) ;;
    *) continue ;;
  esac
  first_code=$path
  break
done < "$list"

if [ -n "$first_code" ]; then
  # The section runs from its heading to the next heading of the same or a
  # higher level, outside fenced code. A fence closes only on a run of the same
  # character, at least as long.
  section=$(awk '
    /^ ? ? ?(```|~~~)/ {
      line = $0; sub(/^ */, "", line); c = substr(line, 1, 1); n = 0
      while (substr(line, n + 1, 1) == c) n++
      if (fc == "") { fc = c; fn = n }
      else if (c == fc && n >= fn && substr(line, n + 1) ~ /^[[:space:]]*$/) fc = ""
      if (in_s) print
      next
    }
    fc == "" && /^ ? ? ?#+[[:space:]]/ {
      h = $0; sub(/^ */, "", h); level = 0
      while (substr(h, level + 1, 1) == "#") level++
      if (in_s && level > section_level) { print; next }
      in_s = tolower(h) ~ /^#+[[:space:]]+(independent[[:space:]]+)?review([^[:alnum:]]|$)/
      if (in_s) section_level = level
      next
    }
    in_s' <<< "$text")

  missing=()
  [ -n "$section" ] || missing+=('a section headed "## Review"')
  grep -qiE 'runtime report(ed|s)' <<< "$section" ||
    missing+=('the reviewer model, as "The runtime reported ..."')

  # A reviewed commit is one that HEAD holds and BASE does not.
  reviewed=
  while IFS= read -r word; do
    [[ $word =~ ^[0-9a-f]{7,40}$ ]] || continue
    commit=$(git rev-parse -q --verify "$word^{commit}" 2> /dev/null) || continue
    if git merge-base --is-ancestor "$commit" "$head" &&
      ! git merge-base --is-ancestor "$commit" "$base"; then
      reviewed=$commit
      break
    fi
  done < <(grep -oE '[[:alnum:]]+' <<< "$section")
  [ -n "$reviewed" ] || missing+=("the reviewed commit, one on this PR's branch")

  grep -qi 'open findings' <<< "$section" ||
    missing+=('the open findings, or "No open findings."')

  if [ "${#missing[@]}" -gt 0 ]; then
    echo "check-pr: this PR changes code ($first_code), so it needs an independent"
    echo "  review by a model other than the author's. The PR body lacks:"
    printf '  - %s\n' "${missing[@]}"
    failed=1
  fi
fi

[ "$failed" -eq 0 ] && echo "check-pr: PR text complete."
exit "$failed"
