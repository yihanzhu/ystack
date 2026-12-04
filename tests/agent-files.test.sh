#!/bin/bash
# Checks the files that agents load or follow: CLAUDE.md only imports AGENTS.md,
# each kit skill is named for its folder, and the docs name only paths that exist.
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

# kit/install.sh links each folder by its name into ~/.claude/skills and
# ~/.agents/skills, next to skills from other sources.
skills=0
for dir in kit/skills/*/; do
  dir=${dir%/}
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
  name=$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit }
    NR > 1 && /^name:/ { sub(/^name:[[:space:]]*/, ""); gsub(/["'\'']/, ""); print; exit }' "$dir/SKILL.md")
  if [ "$name" = "$folder" ]; then
    pass "$folder/SKILL.md is named $folder"
  else
    fail "$folder/SKILL.md is named $folder" "front matter says '${name:-nothing}'"
  fi
done
[ "$skills" -gt 0 ] || fail 'kit/skills holds at least one skill'

# A session ID has the shape of a UUID. Skills are public and travel to every
# machine, so they hold none.
if git ls-files -z -- kit/skills | xargs -0 grep -lE \
  '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}' 2> /dev/null; then
  fail 'kit/skills holds no session IDs'
else
  pass 'kit/skills holds no session IDs'
fi

# Each repo path that the agent docs name in backquotes or in a link exists.
# In backquotes, a path counts when it has a folder part and either a file
# extension or a tracked top-level folder first, so `~/...`, `$HOME`, tags,
# commands and bare file names are skipped. A link target always counts.
tops=$(git ls-files | awk -F/ 'NF > 1 { print $1 }' | sort -u)
# shellcheck disable=SC2016 # The backquotes are Markdown, not a command.
refs='`[^`]+`|\]\([^)]+\)'
missing=()
for doc in AGENTS.md README.md kit/skills/README.md; do
  [ -f "$doc" ] || continue
  dir=$(dirname "$doc")
  while IFS= read -r ref; do
    link=false
    case $ref in ']('*) link=true ;; esac
    ref=${ref#\](}
    ref=${ref#\`}
    ref=${ref%%[[:space:]\`)]*}
    ref=${ref%%#*}
    case $ref in '' | '~'* | '$'* | /* | http*) continue ;; esac
    if ! $link; then
      case $ref in */*) ;; *) continue ;; esac
      case $ref in
        *.md | *.sh | *.yml | *.json | *.html | *.css | *.svg | *.png) ;;
        *) printf '%s\n' "$tops" | grep -qx -- "${ref%%/*}" || continue ;;
      esac
    fi
    path=$ref
    [ "$dir" = . ] || [ -e "$ref" ] || path=$dir/$ref
    [ -e "$path" ] || missing+=("$doc: $ref")
  done < <(grep -oE "$refs" "$doc")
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
