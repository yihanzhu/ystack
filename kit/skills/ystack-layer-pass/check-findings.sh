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

A part may continue on the lines below it, up to the next blank line, block
quote or list item at the left margin. HTML comments are not content: a part
that holds only a comment is empty. Text inside a fenced code block (``` or
~~~) is not Markdown structure: the check skips it, so a finding inside a
fence does not count. A fence that never closes hides the rest of the file,
so the check fails. A "<" after a backslash opens no comment.

It fails when:
  - an ID does not match the form, or an ID repeats;
  - a part is missing, empty or given twice;
  - Cost does not start with the lowercase word small, medium or large, as a
    whole word (small2 and small-ish fail);
  - Recommendation is not exactly do, do later or do not. A reason may follow
    after a period, after an em or en dash, or after a hyphen with a space
    before it, as in "do not. It adds no check." or "do - it is cheap";
  - a heading has no colon or no title;
  - a heading of another level starts with an ID and a colon, as in
    "#### V1: title";
  - Owner decision is present and empty;
  - the file has no findings.

With --target DIR --base SHA it also checks that the review changed no code.
DIR must be a git work tree. Its HEAD must be SHA (full, or a prefix of 7 or
more hex characters, up to 64). DIR and SHA must not be empty. "git status --porcelain --untracked-files=no" must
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
    -h | --help) usage || die "cannot print help"; exit 0 ;;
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
if [ "$have_target" = true ] && { [ -z "$target" ] || [ -z "$base" ]; }; then
  die "--target and --base need a value that is not empty"
fi
{ [ -f "$file" ] && [ -r "$file" ]; } || die "cannot read $file"

problems=0
problem() { echo "check-findings: $1" >&2; problems=$((problems + 1)); }

# The awk program prints each problem on stderr and exits 1 if it found any.
# It needs no temp file: a here-string or here-document would need one, and a
# sandbox can deny it. LC_ALL=C makes the dash alternatives match bytes.
LC_ALL=C awk '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function fail(msg) { print "check-findings: " msg > "/dev/stderr"; nprob++ }
# Position of the first backtick run of exactly n backticks in s, or 0.
function findrun(s, n,   pos, k, st, len) {
  pos = 1
  while ((k = index(substr(s, pos), "`")) > 0) {
    st = pos + k - 1
    len = 1
    while (substr(s, st + len, 1) == "`") len++
    if (len == n) return st
    pos = st + len
  }
  return 0
}
# Position of the first "<!--" in s that no backslash precedes, or 0. Markdown
# reads "\<!--" as plain text: the backslash escapes the "<".
function findopen(s,   pos, k, st) {
  pos = 1
  while ((k = index(substr(s, pos), "<!--")) > 0) {
    st = pos + k - 1
    if (st == 1 || substr(s, st - 1, 1) != "\\") return st
    pos = st + 4
  }
  return 0
}
# Cleans one line, left to right. A closed HTML comment becomes a space. A
# one-line code span becomes the word "code": a marker inside it is no marker,
# and a part that holds only a code span still has content. A backtick run
# pairs only with a run of the same length. A marker that is left open sets
# incomment; the rest of the line is dropped, and later lines are skipped
# until the closing marker.
function opencut(s,   out, a, b, n, e, rest) {
  out = ""
  while (1) {
    a = index(s, "`")
    b = findopen(s)
    if (a == 0 && b == 0) break
    if (b > 0 && (a == 0 || b < a)) {
      e = index(substr(s, b + 4), "-->")
      if (e == 0) { incomment = 1; openline = NR; return out substr(s, 1, b - 1) }
      out = out substr(s, 1, b - 1) " "
      s = substr(s, b + 4 + e + 2)
      continue
    }
    n = 1
    while (substr(s, a + n, 1) == "`") n++
    rest = substr(s, a + n)
    e = findrun(rest, n)
    if (e == 0) { out = out substr(s, 1, a + n - 1); s = rest; continue }
    out = out substr(s, 1, a - 1) "code"
    s = substr(rest, e + n)
  }
  return out s
}
function flush(   i, n, v) {
  if (!active) return
  for (i = 1; i <= 6; i++) {
    n = req[i]
    if (!(n in seen)) fail(label ": missing part " n)
    else if (trim(val[n]) == "") fail(label ": empty part " n)
  }
  if (("Owner decision" in seen) && trim(val["Owner decision"]) == "")
    fail(label ": empty part Owner decision")
  v = trim(val["Cost"])
  if (v != "" && v !~ /^(small|medium|large)([ \t]|[.,;:]|\xe2\x80\x94|\xe2\x80\x93|$)/)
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
  if (incomment) {
    # A finding heading inside a comment would go unchecked. Fail closed.
    if (line ~ /^ ? ? ?###([ \t]|$)/)
      fail("line " NR ": a finding heading inside an HTML comment that opened at line " openline "; close the comment or remove the opener")
    if (index(line, "-->") > 0) incomment = 0
    next
  }
  if (fchar == "" && line ~ /^ ? ? ?<!--/) {
    # An HTML block ends at the first line that holds -->.
    if (index(line, "-->") == 0) { incomment = 1; openline = NR }
    curpart = ""
    next
  }
  if (fchar != "") {
    if (match(line, /^ ? ? ?(```+|~~~+)[ \t]*$/)) {
      f = line
      sub(/^ +/, "", f)
      sub(/[ \t]+$/, "", f)
      if (substr(f, 1, 1) == fchar && length(f) >= flen) fchar = ""
    }
    next
  }
  if (match(line, /^ ? ? ?(```+|~~~+)/) && !(substr(line, RSTART + RLENGTH - 1, 1) == "`" && index(substr(line, RSTART + RLENGTH), "`") > 0)) {
    # The info string of a backtick fence holds no backtick; else it is a code span.
    f = substr(line, RSTART, RLENGTH)
    sub(/^ +/, "", f)
    fchar = substr(f, 1, 1)
    flen = length(f)
    fline = NR
    curpart = ""
    next
  }
  if (line ~ /^ ? ? ?#+([ \t]|$)/) {
    flush()
    curpart = ""
    if (line ~ /^ ? ? ?###([ \t]|$)/) {
      rest = line
      sub(/^ +/, "", rest)
      sub(/^###[ \t]*/, "", rest)
      # Closing hashes are no part of the title.
      sub(/[ \t]+#+[ \t]*$/, "", rest)
      p = index(rest, ":")
      idtext = trim(p == 0 ? rest : substr(rest, 1, p - 1))
      title = (p == 0) ? "" : trim(substr(rest, p + 1))
      active = 1
      split("", seen)
      split("", val)
      idok = (idtext ~ /^[DCVRP][1-9][0-9]*$/)
      id = idtext
      label = idok ? id : "heading at line " NR
      if (!idok) fail("heading at line " NR ": bad ID \"" idtext "\"; use a layer letter D, C, V, R or P and a number from 1")
      else if (id in ids) fail(id ": ID repeats; first used at line " ids[id])
      else ids[id] = NR
      if (idok && title == "") fail(id ": the heading needs a colon and a title, as in \"### " id ": title\"")
      count++
    } else {
      # A finding heading at another level would end the finding unseen, and
      # its parts would go unchecked. Fail closed.
      rest = line
      sub(/^ +/, "", rest)
      sub(/^#+[ \t]*/, "", rest)
      if (rest ~ /^[DCVRP][1-9][0-9]*:/)
        fail("line " NR ": a finding heading needs ### (level 3)")
    }
    next
  }
  # Prose is not scanned. In Markdown, "<!--" with no "-->" outside an HTML
  # block is plain text. Only part values and the left-margin block rule can
  # open a comment.
  if (!active) next
  if (trim(line) == "") { curpart = ""; next }
  if (line ~ /^- \*\*[^*]+\*\*:/) {
    s = line
    sub(/^- \*\*/, "", s)
    p = index(s, "**")
    name = substr(s, 1, p - 1)
    curpart = ""
    if (name in known) {
      if (name in seen) fail(label ": part " name " given twice")
      else { seen[name] = 1; val[name] = opencut(substr(s, p + 3)); curpart = name }
    }
    next
  }
  if (curpart == "") next
  # A thematic break, a block quote or another list item ends the part. It is
  # not a continuation.
  if (line ~ /^ ? ? ?>/ || line ~ /^ ? ? ?([-*_][ \t]*)([-*_][ \t]*)([-*_][ \t]*)+$/ || line ~ /^([-*+]|[0-9]+[.)])([ \t]|$)/) { curpart = ""; next }
  val[curpart] = val[curpart] " " opencut(line)
}
END {
  flush()
  if (incomment) fail("an HTML comment opened at line " openline " never closes; the lines after it are not checked")
  if (fchar != "") fail("a code fence opened at line " fline " never closes; the lines after it are not checked")
  if (count == 0) fail("no findings; a finding starts with a line \"### ID: title\"")
  exit (nprob > 0 ? 1 : 0)
}
' < "$file"
awk_status=$?
# Status 1 means problems, and awk named them. Any other status is a failure.
if [ "$awk_status" -eq 1 ]; then
  problems=$((problems + 1))
elif [ "$awk_status" -ne 0 ]; then
  problem "the parser failed (exit $awk_status); the file is not checked"
fi

if [ "$have_target" = true ]; then
  # Check the raw value. Command substitution would strip a trailing newline.
  base_ok=true
  case $base in *[!0-9a-fA-F]*) base_ok=false ;; esac
  [ "${#base}" -ge 7 ] && [ "${#base}" -le 64 ] || base_ok=false
  base_lc=$(printf '%s' "$base" | tr 'A-F' 'a-f')
  head=""
  if [ "$(git -C "$target" rev-parse --is-inside-work-tree 2> /dev/null)" != true ]; then
    problem "target is not a git work tree: $target"
  elif ! head=$(git -C "$target" rev-parse --verify HEAD 2> /dev/null); then
    problem "target has no HEAD commit: $target"
  elif [ "$base_ok" != true ]; then
    problem "base must be 7 to 64 hex characters: $(printf '%s' "$base" | tr '\n' ' ')"
  else
    case $head in
      "$base_lc"*) ;;
      *) problem "target HEAD is $head, not base $base" ;;
    esac
    if ! changed=$(git --no-optional-locks -C "$target" status --porcelain --untracked-files=no 2> /dev/null); then
      problem "git status failed in $target"
    elif [ -n "$changed" ]; then
      problem "target has changes to tracked files; the review must change no code: $(printf '%s' "$changed" | head -n 3 | tr '\n' ';')"
    fi
  fi
fi

[ "$problems" -eq 0 ] || exit 1
echo "check-findings: ok"
