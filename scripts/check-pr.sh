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
title=$(sed -n 1p <<< "$text")
# GitHub does not show HTML comments, so their text does not count. In fenced
# code a comment marker is plain text. Both awk programs read fences the same
# way: a fence closes only on a run of the same character, at least as long,
# and a backtick run with another backtick after it is inline code. GitHub
# reads a line's structure with its comments in place, so on a line that a
# comment touched, text gets a backslash in front unless the line was a
# heading. Then removing the comment cannot make a heading or a fence.
body=$(sed 1,2d <<< "$text" | awk '
  !hidden && /^ ? ? ?(```|~~~)/ {
    line = $0; sub(/^ */, "", line); c = substr(line, 1, 1); n = 0
    while (substr(line, n + 1, 1) == c) n++
    rest = substr(line, n + 1)
    if (fc == "" && !(c == "`" && index(rest, "`"))) { fc = c; fn = n; print; next }
    if (fc != "" && c == fc && n >= fn && rest ~ /^[[:space:]]*$/) { fc = ""; print; next }
  }
  fc != "" { print; next }
  {
    line = $0; out = ""; cut = hidden; head = !hidden && line ~ /^ ? ? ?##?#?#?#?#?([[:space:]]|$)/
    while (1) {
      if (hidden) {
        i = index(line, "-->"); if (!i) { line = ""; break }
        line = substr(line, i + 3); hidden = 0
      }
      i = index(line, "<!--"); if (!i) { out = out line; break }
      # A comment in a heading ends on its line, or it is heading text.
      if (head && !index(substr(line, i + 4), "-->")) { out = out line; break }
      out = out substr(line, 1, i - 1); line = substr(line, i + 4); hidden = cut = 1
    }
    if (cut && !head && out ~ /[^[:space:]]/) out = "\\" out
    print out
  }')
list=$(mktemp) || exit 2
trap 'rm -f "$list"' EXIT
if ! git diff -z --no-renames --name-only "$base...$head" > "$list"; then
  echo "check-pr: cannot list the files of $1...$2." >&2
  exit 2
fi
failed=0

step='roadmap step:? +[0-9]|roadmap: *step +[0-9]|no roadmap step fits'
if ! grep -qiE "$step" <<< "$title"$'\n'"$body" && ! grep -qiE '\(step [0-9]' <<< "$title"; then
  echo 'check-pr: the PR text names no roadmap step. Write "Roadmap step N" in the'
  echo '  body, or write "No roadmap step fits." and say why.'
  failed=1
fi

# What counts as code for independent review. Renames count at both paths.
# File names stay out of the output: this job runs beside the guard, which
# keeps blocked terms in paths out of the public log.
code=false
while IFS= read -r -d '' path; do
  case $path in
    .github/* | .claude/* | .githooks/* | scripts/* | tests/*) ;;
    kit/*.md) continue ;;
    kit/*) ;;
    *) continue ;;
  esac
  code=true
  break
done < "$list"

# Exits 2 on a Git error, so that an unreadable history fails the check.
is_ancestor() {
  git merge-base --is-ancestor "$1" "$2"
  case $? in
    0) return 0 ;;
    1) return 1 ;;
    *) echo "check-pr: cannot compare $1 with $2." >&2; exit 2 ;;
  esac
}

# Sets $found to the first commit named in stdin that HEAD holds and BASE does
# not, or to nothing. It runs in this shell, so a Git error still exits 2.
branch_commit() {
  local word commit
  found=
  while IFS= read -r word; do
    [[ $word =~ ^[0-9a-fA-F]{7,40}$ ]] || continue
    commit=$(git rev-parse -q --verify "$word^{commit}" 2> /dev/null)
    case $? in
      0) ;;
      1) continue ;;
      *) echo "check-pr: cannot read the commit $word." >&2; exit 2 ;;
    esac
    if is_ancestor "$commit" "$head" && ! is_ancestor "$commit" "$base"; then
      found=$commit
      return
    fi
  done < <(grep -oE '[[:alnum:]]+')
}

# Every PR says which checks ran on which commit, so a reader can tell what
# was tested. Both must be in one statement: the title, a paragraph, a list
# item, a heading, a table row or a line of code. Each statement goes on one
# line. An unchecked task item ("- [ ]") states no run, so it is left out.
# A heading's commit does not carry to the lines under it: in "## Review of
# COMMIT" that commit is the reviewed one, not the tested one.
ran=false
while IFS= read -r statement; do
  grep -qE '(^|[^[:alnum:]_.-])check\.sh([^[:alnum:]_.-]|\.([^[:alnum:]_-]|$)|$)' <<< "$statement" || continue
  branch_commit <<< "$statement"
  if [ -n "$found" ]; then
    ran=true
    break
  fi
done < <(printf '%s\n' "$title"; awk '
  function flush() { if (b != "" && !skip) print b; b = "" }
  /^ ? ? ?(```|~~~)/ {
    line = $0; sub(/^ */, "", line); c = substr(line, 1, 1); n = 0
    while (substr(line, n + 1, 1) == c) n++
    rest = substr(line, n + 1)
    # Code indented under an unchecked task item belongs to that item.
    if (fc == "" && !(c == "`" && index(rest, "`"))) {
      flush(); if ($0 ~ /^[^[:space:]]/) skip = 0; fc = c; fn = n; next
    }
    if (fc != "" && c == fc && n >= fn && rest ~ /^[[:space:]]*$/) { fc = ""; next }
  }
  fc != "" { if (!skip) print; next }
  /^[[:space:]]*$/ { flush(); next }
  /^ ? ? ?##?#?#?#?#?([[:space:]]|$)/ { flush(); skip = 0; print; next }
  # Any line with a pipe may be a table row, with or without outer pipes.
  /\|/ { flush(); if ($0 ~ /^[^[:space:]]/) skip = 0; if (!skip) print; next }
  /^ ? ? ?[-*_=][[:space:]]*[-*_=][[:space:]]*[-*_=][-*_=[:space:]]*$/ { flush(); skip = 0; next }
  /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ {
    flush(); skip = $0 ~ /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]+\[ \]/
  }
  b == "" && /^[^[:space:]]/ && !/^([-*+]|[0-9]+[.)])[[:space:]]/ { skip = 0 }
  { b = (b == "" ? $0 : b " " $0) }
  END { flush() }' <<< "$body")
if ! $ran; then
  echo 'check-pr: the PR text does not say which checks ran on which commit. Write,'
  echo '  for example, "check.sh passed on COMMIT", with a commit of this branch, in'
  echo '  one sentence or list item.'
  failed=1
fi

if $code; then
  # The section runs from a "## Review" or "## Independent review" heading to
  # the next heading of level 1 or 2, outside fenced code.
  section=$(awk '
    /^ ? ? ?(```|~~~)/ {
      line = $0; sub(/^ */, "", line); c = substr(line, 1, 1); n = 0
      while (substr(line, n + 1, 1) == c) n++
      rest = substr(line, n + 1)
      if (fc == "" && !(c == "`" && index(rest, "`"))) { fc = c; fn = n; if (in_s) print; next }
      if (fc != "" && c == fc && n >= fn && rest ~ /^[[:space:]]*$/) { fc = ""; if (in_s) print; next }
    }
    fc == "" && /^ ? ? ?##?#?#?#?#?([[:space:]]|$)/ {
      h = tolower($0); sub(/^ */, "", h); sub(/[[:space:]]+$/, "", h)
      if (h ~ /^##[[:space:]]+(independent[[:space:]]+)?review$/) { in_s = 1; next }
      if (in_s && h ~ /^###/) { print; next }
      in_s = 0
      next
    }
    in_s' <<< "$body")

  missing=()
  [ -n "$section" ] || missing+=('a section headed "## Review"')
  grep -qiE 'runtime report(ed|s)[^[:alnum:]]+[[:alnum:]]' <<< "$section" ||
    missing+=('the reviewer model, as "The runtime reported MODEL."')

  branch_commit <<< "$section"
  [ -n "$found" ] || missing+=("the reviewed commit, one on this PR's branch")

  # "No open findings", text after "open findings" that does not end in a
  # colon, or a later line that holds the list.
  awk '
    found && NF { ok = 1; exit }
    !found && tolower($0) ~ /open findings/ {
      line = tolower($0)
      if (line ~ /no open findings/) { ok = 1; exit }
      sub(/.*open findings/, "", line); sub(/[[:space:]]+$/, "", line)
      if (line ~ /[[:alnum:]]/ && line !~ /:$/) { ok = 1; exit }
      found = 1
    }
    END { exit !ok }' <<< "$section" ||
    missing+=('the open findings, or "No open findings."')

  if [ "${#missing[@]}" -gt 0 ]; then
    echo "check-pr: this PR changes code, so it needs an independent review by a"
    echo "  model other than the author's. The PR body lacks:"
    printf '  - %s\n' "${missing[@]}"
    failed=1
  fi
fi

[ "$failed" -eq 0 ] && echo "check-pr: PR text complete."
exit "$failed"
