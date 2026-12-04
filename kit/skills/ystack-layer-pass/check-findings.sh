#!/bin/bash
# Checks the findings file of a layer pass.
#
#   check-findings.sh FILE [--target DIR --base SHA]
#   check-findings.sh --help
#
# Exit 0: the file passes. Exit 1: it has problems; each one is named on
# stderr. Exit 2: bad usage, or FILE cannot be read.

set -uo pipefail
# A caller may run this from inside a git hook. Its git variables must not
# point git at the wrong repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

usage() {
  cat << 'USAGE'
check-findings.sh FILE [--target DIR --base SHA]

FILE is Markdown. Each finding starts with a level-3 heading line:

  ### ID: title

ID is a layer letter (D, C, V, R or P) and a number from 1, as in D1 or C12.
Use a level-3 heading only for a finding. Other headings and text may sit
between findings. Under the heading, give these parts as list items that
start at the left margin:

  - **Now**: what holds today, with the evidence.
  - **Gap**: what can go wrong, and how it gets through today.
  - **Fix**: the change.
  - **Layer**: the layer that the fix goes into.
  - **Cost**: small, medium or large, then any note.
  - **Recommendation**: do, do later or do not, then an optional reason.
  - **Owner decision**: optional; needed when no check can decide.

A part may continue on the lines below it, up to the next blank line.

It fails when:
  - an ID does not match the form, or an ID repeats;
  - a part is missing, empty or given twice;
  - Cost does not start with the lowercase word small, medium or large;
  - Recommendation is not exactly do, do later or do not. A reason may follow
    after a period or a dash, as in "do not. It adds no check.";
  - Owner decision is present and empty;
  - the file has no findings.

With --target DIR --base SHA it also checks that the review changed no code.
DIR must be a git work tree. Its HEAD must be SHA (full, or a prefix of 7 or
more hex characters). "git status --porcelain --untracked-files=no" must
print nothing.

Exit 0: the file passes. Exit 1: it has problems. Exit 2: bad usage, or FILE
cannot be read.
USAGE
}

die() { echo "check-findings: $1" >&2; exit 2; }

file=""
target=""
base=""
have_target=false
have_base=false
while [ $# -gt 0 ]; do
  case $1 in
    -h | --help) usage; exit 0 ;;
    --target) [ $# -ge 2 ] || die "--target needs a value"; target=$2; have_target=true; shift 2 ;;
    --base) [ $# -ge 2 ] || die "--base needs a value"; base=$2; have_base=true; shift 2 ;;
    -*) die "unknown option: $1" ;;
    *) [ -z "$file" ] || die "more than one FILE"; file=$1; shift ;;
  esac
done
[ -n "$file" ] || die "usage: check-findings.sh FILE [--target DIR --base SHA]"
if [ "$have_target" != "$have_base" ]; then
  die "--target and --base go together"
fi
{ [ -f "$file" ] && [ -r "$file" ]; } || die "cannot read $file"

problems=0
problem() { echo "check-findings: $1" >&2; problems=$((problems + 1)); }

# The awk program prints one problem on each line of stdout.
# LC_ALL=C makes the dash alternatives match bytes.
found=$(LC_ALL=C awk '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function fail(msg) { print msg }
function flush(   i, n, v, label) {
  if (!active) return
  label = idok ? id : "heading at line " hline
  for (i = 1; i <= 6; i++) {
    n = req[i]
    if (!(n in seen)) fail(label ": missing part " n)
    else if (trim(val[n]) == "") fail(label ": empty part " n)
  }
  if (("Owner decision" in seen) && trim(val["Owner decision"]) == "")
    fail(label ": empty part Owner decision")
  v = trim(val["Cost"])
  if (v != "" && v !~ /^(small|medium|large)([^A-Za-z]|$)/)
    fail(label ": Cost must start with small, medium or large")
  v = trim(val["Recommendation"])
  if (v != "" && v !~ /^(do later|do not|do)([ \t]*$|\..*|[ \t]+-.*|[ \t]*(\xe2\x80\x94|\xe2\x80\x93).*)/)
    fail(label ": Recommendation must be do, do later or do not, then an optional reason after a period or a dash")
  active = 0
}
BEGIN {
  split("Now Gap Fix Layer Cost Recommendation", req, " ")
  for (i = 1; i <= 6; i++) known[req[i]] = 1
  known["Owner decision"] = 1
}
{
  line = $0
  sub(/\r$/, "", line)
  if (line ~ /^#+([ \t]|$)/) {
    flush()
    curpart = ""
    if (line ~ /^###([ \t]|$)/) {
      rest = line
      sub(/^###[ \t]*/, "", rest)
      p = index(rest, ":")
      idtext = trim(p == 0 ? rest : substr(rest, 1, p - 1))
      active = 1
      hline = NR
      split("", seen)
      split("", val)
      idok = (idtext ~ /^[DCVRP][1-9][0-9]*$/)
      id = idtext
      if (!idok) fail("heading at line " NR ": bad ID \"" idtext "\"; use a layer letter D, C, V, R or P and a number from 1")
      else if (id in ids) fail(id ": ID repeats; first used at line " ids[id])
      else ids[id] = NR
      count++
    }
    next
  }
  if (!active) next
  if (trim(line) == "") { curpart = ""; next }
  if (line ~ /^- \*\*[^*]+\*\*:/) {
    s = line
    sub(/^- \*\*/, "", s)
    p = index(s, "**")
    name = substr(s, 1, p - 1)
    curpart = ""
    if (name in known) {
      if (name in seen) fail((idok ? id : "heading at line " hline) ": part " name " given twice")
      else { seen[name] = 1; val[name] = substr(s, p + 3); curpart = name }
    }
    next
  }
  if (curpart != "") val[curpart] = val[curpart] " " line
}
END {
  flush()
  if (count == 0) fail("no findings; a finding starts with a line \"### ID: title\"")
}
' "$file")
if [ -n "$found" ]; then
  while IFS= read -r line; do problem "$line"; done <<< "$found"
fi

if [ "$have_target" = true ]; then
  base_lc=$(printf '%s' "$base" | tr 'A-F' 'a-f')
  head=""
  if [ "$(git -C "$target" rev-parse --is-inside-work-tree 2> /dev/null)" != true ]; then
    problem "target is not a git work tree: $target"
  elif ! head=$(git -C "$target" rev-parse --verify HEAD 2> /dev/null); then
    problem "target has no HEAD commit: $target"
  elif ! printf '%s' "$base_lc" | grep -Eq '^[0-9a-f]{7,40}$'; then
    problem "base must be 7 to 40 hex characters: $base"
  else
    case $head in
      "$base_lc"*) ;;
      *) problem "target HEAD is $head, not base $base" ;;
    esac
    if ! changed=$(git -C "$target" status --porcelain --untracked-files=no 2>&1); then
      problem "git status failed in $target"
    elif [ -n "$changed" ]; then
      problem "target has changes to tracked files; the review must change no code: $(printf '%s' "$changed" | head -n 3 | tr '\n' ';')"
    fi
  fi
fi

[ "$problems" -eq 0 ] || exit 1
echo "check-findings: ok"
