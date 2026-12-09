#!/bin/bash
# Checks the files that agents load or follow. Each case says what it holds.
set -u

root=$(git rev-parse --show-toplevel)
cd "$root" || exit 2
failures=0

pass() { echo "ok - $1"; }
fail() { echo "not ok - $1${2:+: $2}"; failures=$((failures + 1)); }

# Claude Code loads CLAUDE.md and Codex loads AGENTS.md, so the rules live in
# AGENTS.md and CLAUDE.md only imports it.
if [ "$(grep -v '^[[:space:]]*$' CLAUDE.md)" = '@AGENTS.md' ]; then
  pass 'CLAUDE.md only imports AGENTS.md'
else
  fail 'CLAUDE.md only imports AGENTS.md' 'put rules in AGENTS.md'
fi

# AGENTS.md loads into every session here, so each byte costs context. A new
# rule goes into a check first; the budget makes a prose rule a visible choice.
budget=600
size=$(wc -c < AGENTS.md | tr -d ' ')
if [ "$size" -le "$budget" ]; then
  pass "AGENTS.md is at most $budget bytes"
else
  fail "AGENTS.md is at most $budget bytes" "it has $size; move a rule into a check, or raise the budget in this test"
fi

# kit/install.sh links each folder by its name into ~/.claude/skills and
# ~/.agents/skills, next to skills from other sources.
skills=0
while IFS= read -r dir; do
  folder=${dir##*/}
  skills=$((skills + 1))
  case $folder in
    ystack-*) pass "$folder starts with ystack-" ;;
    *) fail "$folder starts with ystack-" ;;
  esac
  if [ ! -f "$dir/SKILL.md" ]; then
    fail "$folder has a SKILL.md"
    continue
  fi
  # The name counts only inside front matter that opens on line 1 and closes,
  # and only once.
  name=$(awk '
    NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { closed = 1; exit }
    /^name:([[:space:]]|$)/ {
      seen++; v = $0
      sub(/^name:[[:space:]]*/, "", v); sub(/[[:space:]]+#.*$/, "", v); sub(/[[:space:]]+$/, "", v)
      if (v ~ /^".*"$/ || v ~ /^'\''.*'\''$/) v = substr(v, 2, length(v) - 2)
      name = v
    }
    END { if (closed && seen == 1) print name }' "$dir/SKILL.md")
  if [ "$name" = "$folder" ]; then
    pass "$folder/SKILL.md is named $folder"
  else
    fail "$folder/SKILL.md is named $folder" "front matter says '${name:-nothing}'"
  fi
  # A skill points to its scripts instead of repeating their rules, so each
  # script must be named where the agent reads.
  for script in "$dir"/*.sh; do
    [ -f "$script" ] || continue
    # The whole file name counts, so merge-check.sh does not stand for check.sh
    # and gate-read.sh.md does not stand for gate-read.sh.
    base=${script##*/}
    if grep -qE "(^|[^[:alnum:]_.-])${base//./\\.}([^[:alnum:]_.-]|\.([^[:alnum:]_-]|$)|$)" "$dir/SKILL.md"; then
      pass "$folder/SKILL.md names $base"
    else
      fail "$folder/SKILL.md names $base"
    fi
  done
done < <(find -L kit/skills -mindepth 1 -maxdepth 1 -type d | sort)
[ "$skills" -gt 0 ] || fail 'kit/skills holds at least one skill'

# A session ID has the shape of a UUID. Skills are public, and the installer
# links each folder as it is on disk, so no file there holds one. find -L
# follows a linked skill folder; grep -R does not on macOS.
skill_files=()
if listed=$(find -L kit/skills -type f); then
  # Split in memory: a here-string needs a temporary file in bash 3.2, and a
  # failed one would leave nothing to scan.
  set -f
  IFS=$'\n'
  # shellcheck disable=SC2206 # Splitting on line breaks is the point; set -f stops globbing.
  skill_files=($listed)
  IFS=$' \t\n'
  set +f
else
  fail 'kit/skills can be listed'
fi
[ "${#skill_files[@]}" -gt 0 ] || fail 'kit/skills holds files to scan'
hits=$(grep -lE '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}' \
  /dev/null ${skill_files[@]+"${skill_files[@]}"})
case $? in
  0) fail 'kit/skills holds no session IDs' "${hits//$'\n'/ }" ;;
  1) pass 'kit/skills holds no session IDs' ;;
  *) fail 'kit/skills holds no session IDs' 'grep failed' ;;
esac

# Each repo path that the agent docs name, outside fenced code, exists. A link
# target or reference definition is read from the doc's folder, or from the
# repo root when it starts with /, as GitHub reads it. A path in backquotes is
# read from the repo root, and counts when it has a folder part and either a
# tracked top-level folder first or a file extension, so commands, owner/repo
# names and host names are skipped.
tops=$(git ls-files | awk -F/ 'NF > 1 { print $1 }' | sort -u)
# shellcheck disable=SC2016 # The backquotes are Markdown, not a command.
refs='`[^`]+`|\]\([^)]+\)|^ {0,3}\[[^]^][^]]*\]:[[:space:]]*[^[:space:]]+'
missing=()
for doc in AGENTS.md README.md; do
  [ -f "$doc" ] || { missing+=("$doc itself"); continue; }
  dir=$(dirname "$doc")
  # A fence closes only on a run of the same character, at least as long.
  text=$(awk '
    /^ ? ? ?(```|~~~)/ {
      line = $0; sub(/^ */, "", line); c = substr(line, 1, 1); n = 0
      while (substr(line, n + 1, 1) == c) n++
      if (fc == "") { fc = c; fn = n; next }
      if (c == fc && n >= fn && substr(line, n + 1) ~ /^[[:space:]]*$/) { fc = ""; next }
    }
    fc == ""' "$doc") || missing+=("$doc: unreadable")
  while IFS= read -r ref; do
    case $ref in
      '`'*) code=true; ref=${ref#\`}; ref=${ref%\`} ;;
      ']('*) code=false; ref=${ref#\](}; ref=${ref%)} ;;
      *) code=false; ref=${ref#*\]:} ;;
    esac
    ref=${ref#"${ref%%[![:space:]]*}"}
    ref=${ref%%[[:space:]]*}
    ref=${ref#<}
    ref=${ref%>}
    ref=${ref%%#*}
    ref=${ref%%\?*}
    case $ref in '' | '~'* | '$'* | *=*) continue ;; esac
    [[ $ref =~ ^[A-Za-z][A-Za-z0-9+.-]*: ]] && continue
    if $code; then
      case $ref in /*) continue ;; */*) ;; *) continue ;; esac
      if ! printf '%s\n' "$tops" | grep -qxF -- "${ref%%/*}"; then
        case ${ref%%/*} in ?*.*) continue ;; esac
        case ${ref##*/} in ?*.?*) ;; *) continue ;; esac
      fi
      path=$ref
    else
      case $ref in /*) path=.$ref ;; *) path=$dir/$ref ;; esac
    fi
    [ -e "$path" ] || missing+=("$doc: $ref")
  done < <(printf '%s\n' "$text" | grep -oE "$refs")
done
if [ "${#missing[@]}" -eq 0 ]; then
  pass 'the agent docs name only paths that exist'
else
  fail 'the agent docs name only paths that exist' "$(printf '%s; ' "${missing[@]}")"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
