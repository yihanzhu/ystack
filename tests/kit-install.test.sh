#!/bin/bash
# Checks kit/install.sh against a scratch HOME and a copy of the kit in a scratch repo.
set -u

root=$(git rev-parse --show-toplevel) || exit 1
scratch=$(mktemp -d) || exit 1
[ -n "$scratch" ] && [ -d "$scratch" ] || exit 1
# The installer names the kit by its real path. On macOS the temporary folder is
# reached through a link, so the expected paths here use the real one too.
scratch=$(cd "$scratch" && pwd -P) || exit 1
trap 'rm -rf "$scratch"' EXIT
failures=0

pass() { echo "ok - $1"; }
fail() {
  echo "not ok - $1"
  sed 's/^/#   /' "$scratch/out" 2> /dev/null
  failures=$((failures + 1))
}

# Copies the kit into a new Git repository at $1.
kit_repo() {
  mkdir -p "$1"
  cp -R "$root/kit" "$1/kit"
  git -C "$1" init -q
  git -C "$1" add -A
  git -C "$1" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null \
    commit -q -m kit
}

export HOME=$scratch/home
kit_repo "$HOME/git/ystack"
kit=$HOME/git/ystack/kit
claude=$HOME/.claude/CLAUDE.md
codex=$HOME/.codex/AGENTS.md
settings=$HOME/.claude/settings.json
header=$'---\ndescription: Summon yshifu, the dev-team manager, for the current repo\n---'

# Runs an installer; $1 is the exit code it must return, $2 the installer.
run_at() {
  local want=$1 installer=$2 got
  shift 2
  "$installer" "$@" > "$scratch/out" 2>&1
  got=$?
  [ "$got" -eq "$want" ]
}
run() {
  local want=$1
  shift
  run_at "$want" "$kit/install.sh" "$@"
}
holds() {
  grep -q -F -- "$2" "$1"
}

# Succeeds when each import line in the files given names an existing file. An
# import line is "@PATH" with no white space, as the installer requires. A line
# with white space is prose, not an import. A relative PATH counts from the folder
# of the file that holds the line. With the first argument -g, the files are
# generated blocks, and "~/" counts from HOME. In a source file, "~/" is not
# expanded, so a scratch HOME cannot hide a missing target. A line may end in a
# carriage return; the check drops it. The call fails when an argument is not a
# readable regular file. A file with no import passes.
imports_resolve() {
  local generated=0 f dir line path bad=0 msgs=''
  if [ "${1-}" = -g ]; then generated=1; shift; fi
  for f in "$@"; do
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then
      msgs="$msgs"$'unreadable file: '"$f"$'\n'
      bad=1
      continue
    fi
    dir=$(dirname "$f")
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      case $line in
        @*[[:space:]]*) continue ;;
        @?*) ;;
        *) continue ;;
      esac
      path=${line#@}
      case $path in
        \~/*) if [ "$generated" -eq 1 ]; then path=$HOME/${path#\~/}; else path=$dir/$path; fi ;;
        /*) ;;
        *) path=$dir/$path ;;
      esac
      [ -f "$path" ] || { msgs="$msgs"$'missing import: '"$line in $f"$'\n'; bad=1; }
    done < "$f"
  done
  printf '%s' "$msgs" >> "$scratch/out"
  [ "$bad" -eq 0 ]
}

name='fresh install writes both blocks'
if run 0 && holds "$claude" "@~/git/ystack/kit/rules/working-preferences.md" &&
  holds "$claude" "@~/git/ystack/kit/rules/claude.md" &&
  holds "$codex" "## Working preferences" && holds "$codex" "## Codex model routing"; then pass "$name"; else fail "$name"; fi

# Succeeds when settings file $1 holds this kit's hook entry and no other kit
# entry, after the PreToolUse entries in $2 (a JSON list, default none).
has_entry() {
  jq -e --arg c "'$kit/hooks/codex-dispatch.sh'" --argjson before "${2:-[]}" '
    .hooks.PreToolUse == $before + [{matcher: "Agent|Task", hooks: [{type: "command", command: $c}]}]' \
    "$1" > /dev/null 2>&1
}
name='fresh install adds the Codex hook entry to the Claude settings'
if has_entry "$settings"; then pass "$name"; else fail "$name"; fi
name='the installed hook command runs and blocks a Codex request without flags'
hook_cmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$settings")
if printf '%s' '{"tool_input": {"subagent_type": "codex:codex-rescue", "prompt": "Review."}}' |
  sh -c "$hook_cmd" > "$scratch/out" 2>&1; [ $? -eq 2 ] && holds "$scratch/out" "--model and --effort"; then
  pass "$name"
else
  fail "$name"
fi

# Runs right after the install, before any test writes into the scratch HOME.
# A later file under HOME could make a bad import resolve.
: > "$scratch/out"
name='every import in the installed Claude block names an existing file'
if imports_resolve -g "$claude"; then pass "$name"; else fail "$name"; fi

name='check reports a current install'
if run 0 --check && holds "$scratch/out" "is current"; then pass "$name"; else fail "$name"; fi

cp "$claude" "$scratch/claude.before"
cp "$codex" "$scratch/codex.before"
cp "$settings" "$scratch/settings.before"
name='a second run changes nothing'
if run 0 && [ ! -s "$scratch/out" ] && cmp -s "$claude" "$scratch/claude.before" &&
  cmp -s "$codex" "$scratch/codex.before" && cmp -s "$settings" "$scratch/settings.before"; then
  pass "$name"
else
  fail "$name"
fi

{
  printf '%s\n' '# Owner notes' '@~/git/other/rules.md'
  cat "$scratch/claude.before"
  printf '%s' 'Text after the block, with no final newline.'
} > "$claude"
cp "$claude" "$scratch/claude.with-notes"
printf '\n- A new routing line.\n' >> "$kit/rules/codex.md"
name='check reports a changed rule as stale'
if run 1 --check && holds "$scratch/out" "stale: ~/.codex/AGENTS.md" &&
  ! holds "$scratch/out" "CLAUDE.md"; then pass "$name"; else fail "$name"; fi
name='a refresh updates the block and keeps other bytes, even with no final newline'
if run 0 && cmp -s "$claude" "$scratch/claude.with-notes" &&
  holds "$codex" "A new routing line." && run 0 --check; then pass "$name"; else fail "$name"; fi

printf 'keep\r\n' > "$codex"
cat "$scratch/codex.before" | sed 's/$/\r/' >> "$codex"
printf 'after\r\n' >> "$codex"
crlf_keep=$(printf 'keep\r')
crlf_after=$(printf 'after\r')
name='a CRLF file keeps its lines outside the block'
if run 0 && [ "$(head -n 1 "$codex")" = "$crlf_keep" ] &&
  [ "$(tail -n 1 "$codex")" = "$crlf_after" ] && holds "$codex" "A new routing line."; then pass "$name"; else fail "$name"; fi

rm "$codex"
printf '%s' '<!-- Generated by another tool. -->' > "$codex"
name='a file without markers keeps its text and gets the block'
if run 0 && [ "$(head -n 1 "$codex")" = "<!-- Generated by another tool. -->" ] &&
  [ "$(sed -n 2p "$codex")" = "" ] && holds "$codex" "<!-- ystack kit: begin"; then pass "$name"; else fail "$name"; fi

printf '%s\n' 'keep' '<!-- ystack kit: begin (old) -->' 'no end' > "$claude"
cp "$claude" "$scratch/broken"
name='broken markers stop the install and change nothing'
if run 2 && holds "$scratch/out" "broken, extra or out-of-order" && cmp -s "$claude" "$scratch/broken"; then pass "$name"; else fail "$name"; fi
printf '%s\n' '<!-- ystack kit: end -->' '<!-- ystack kit: begin (old) -->' > "$claude"
name='markers out of order stop the install'
if run 2 && holds "$scratch/out" "out-of-order"; then pass "$name"; else fail "$name"; fi
printf '%s\n' '<!-- ystack kit: begin (old) -->' 'x' '<!-- ystack kit: end --> owner note' > "$claude"
name='a marker with trailing text is not taken as a marker'
if run 2 && holds "$claude" "owner note"; then pass "$name"; else fail "$name"; fi

sed 's/@~/@~\/old/' "$scratch/claude.before" > "$claude"
cp "$claude" "$scratch/claude.stale"
printf '%s\n' '<!-- ystack kit: begin (old) -->' > "$codex"
name='a late failure writes nothing at all'
if run 2 && cmp -s "$claude" "$scratch/claude.stale"; then pass "$name"; else fail "$name"; fi
rm "$codex"

rm "$claude"
mkdir -p "$HOME/dotfiles"
printf '%s\n' 'linked notes' > "$HOME/dotfiles/CLAUDE.md"
ln -s "$HOME/dotfiles/CLAUDE.md" "$claude"
name='a linked CLAUDE.md stays a link and its target is updated'
if run 0 && [ -L "$claude" ] && holds "$HOME/dotfiles/CLAUDE.md" "linked notes" &&
  holds "$HOME/dotfiles/CLAUDE.md" "@~/git/ystack/kit/rules/claude.md"; then pass "$name"; else fail "$name"; fi

rm "$claude"
ln -s "$HOME/dotfiles/missing.md" "$claude"
name='a link to a missing file stops the install'
if run 2 && holds "$scratch/out" "link to a missing file" && [ ! -e "$HOME/dotfiles/missing.md" ]; then pass "$name"; else fail "$name"; fi
rm "$claude"
ln -s "$codex" "$claude"
printf '%s\n' 'shared' > "$codex"
name='one file shared by both agents stops the install'
if run 2 && holds "$scratch/out" "are the same file"; then pass "$name"; else fail "$name"; fi
rm "$claude" "$codex"
run 0

mkdir -p "$kit/skills/ystack-demo" "$HOME/.claude/skills/someone-else" "$HOME/.agents/skills"
printf '%s\n' '---' 'name: ystack-demo' '---' > "$kit/skills/ystack-demo/SKILL.md"
ln -s "$kit/skills/../rules/missing.md" "$HOME/.agents/skills/foreign"
name='kit skills are linked for both agents'
if run 0 && [ "$(readlink "$HOME/.claude/skills/ystack-demo")" = "$kit/skills/ystack-demo" ] &&
  [ "$(readlink "$HOME/.agents/skills/ystack-demo")" = "$kit/skills/ystack-demo" ] &&
  [ -d "$HOME/.claude/skills/someone-else" ] && run 0 --check; then pass "$name"; else fail "$name"; fi
rm "$kit/skills/ystack-demo/SKILL.md"
name='a skill without SKILL.md loses its links'
if run 1 --check && run 0 && [ ! -L "$HOME/.claude/skills/ystack-demo" ] &&
  [ ! -L "$HOME/.agents/skills/ystack-demo" ]; then pass "$name"; else fail "$name"; fi
name='a foreign link into the kit stays'
if [ -L "$HOME/.agents/skills/foreign" ]; then pass "$name"; else fail "$name"; fi
printf '%s\n' '---' 'name: ystack-demo' '---' > "$kit/skills/ystack-demo/SKILL.md"
mkdir -p "$HOME/.claude/skills/ystack-demo"
name='a folder with the same name is left alone and stops the install'
if run 2 && holds "$scratch/out" "is not this kit" && [ ! -L "$HOME/.claude/skills/ystack-demo" ] &&
  [ ! -L "$HOME/.agents/skills/ystack-demo" ]; then pass "$name"; else fail "$name"; fi
rm -r "$kit/skills/ystack-demo" "$HOME/.claude/skills/ystack-demo"

commands=$HOME/.claude/commands
mkdir -p "$commands"
printf '%s\n%s\n' "$header" 'You are yshifu.' > "$commands/yshifu.md"
cp "$commands/yshifu.md" "$commands/yshifu.md.bak"
printf '%s\n' 'my own command' > "$commands/other.md"
name='the parked yshifu command is removed and others stay'
if run 0 && [ ! -e "$commands/yshifu.md" ] && [ ! -e "$commands/yshifu.md.bak" ] &&
  [ -f "$commands/other.md" ]; then pass "$name"; else fail "$name"; fi
printf '%s\n' 'My notes. Summon yshifu, the dev-team manager, for the current repo.' > "$commands/yshifu.md"
name='a yshifu file without the old header stays'
if run 0 && [ -f "$commands/yshifu.md" ]; then pass "$name"; else fail "$name"; fi

kit_repo "$scratch/elsewhere"
name='a kit outside HOME is imported by its full path'
# A second kit in the same HOME would clash with the first kit's skill links.
# The check runs with that install's HOME, so a path under the first HOME fails.
: > "$scratch/out"
if HOME=$scratch/home-elsewhere run_at 0 "$scratch/elsewhere/kit/install.sh" &&
  holds "$scratch/home-elsewhere/.claude/CLAUDE.md" "@$scratch/elsewhere/kit/rules/claude.md" &&
  HOME=$scratch/home-elsewhere imports_resolve -g "$scratch/home-elsewhere/.claude/CLAUDE.md"; then
  pass "$name"
else
  fail "$name"
fi

kit_repo "$scratch/dé\$v(1)"
name='a kit path with non-ASCII and shell characters gets a hook command that runs'
: > "$scratch/out"
if HOME=$scratch/home-odd run_at 0 "$scratch/dé\$v(1)/kit/install.sh" &&
  odd_cmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$scratch/home-odd/.claude/settings.json") &&
  [ "$odd_cmd" = "'$scratch/dé\$v(1)/kit/hooks/codex-dispatch.sh'" ] &&
  printf '%s' '{"tool_input": {"subagent_type": "general-purpose", "prompt": "x"}}' | sh -c "$odd_cmd" &&
  HOME=$scratch/home-odd run_at 0 "$scratch/dé\$v(1)/kit/install.sh" --check; then
  pass "$name"
else
  fail "$name"
fi

kit_repo "$scratch/it's"
name='a kit path with a single quote is refused'
if HOME=$scratch/home-quote run_at 2 "$scratch/it's/kit/install.sh" && holds "$scratch/out" "single quote" &&
  [ ! -e "$scratch/home-quote/.claude/settings.json" ]; then
  pass "$name"
else
  fail "$name"
fi

kit_repo "$scratch/with space"
name='a kit path with white space is refused'
if run_at 2 "$scratch/with space/kit/install.sh" && holds "$scratch/out" "white space"; then pass "$name"; else fail "$name"; fi

mkdir -p "$scratch/plain"
cp -R "$root/kit" "$scratch/plain/kit"
name='a kit outside any Git checkout is refused'
if run_at 2 "$scratch/plain/kit/install.sh" && holds "$scratch/out" "inside a Git checkout"; then pass "$name"; else fail "$name"; fi

git -C "$HOME/git/ystack" worktree add -q "$scratch/linked" 2> /dev/null
name='a linked worktree is refused'
if run_at 2 "$scratch/linked/kit/install.sh" --check && holds "$scratch/out" "not from a linked worktree"; then pass "$name"; else fail "$name"; fi

rm -rf "$HOME/.claude" "$HOME/.codex" "$HOME/.agents"
run 0
printf '%s\n' 'notes' '<!-- ystack kit: beginner example -->' >> "$claude"
cp "$claude" "$scratch/beginner"
name='a line that only starts like a marker stops the install'
if run 2 && cmp -s "$claude" "$scratch/beginner"; then pass "$name"; else fail "$name"; fi

rm -rf "$HOME/.claude" "$HOME/.codex"
run 0
sed 's/@~/@~\/old/' "$claude" > "$scratch/stale" && cat "$scratch/stale" > "$claude"
printf '%s\n' 'no block yet' > "$codex"
chmod 555 "$HOME/.codex"
name='a folder that cannot be written stops the install before any file changes'
if run 2 && cmp -s "$claude" "$scratch/stale" &&
  [ -z "$(find "$HOME/.claude" "$HOME/.codex" -name '.ystack-kit.*')" ]; then
  pass "$name"
else
  fail "$name"
fi
chmod 755 "$HOME/.codex"

rm -rf "$HOME/.claude/skills" "$HOME/.agents"
mkdir -p "$HOME/.claude/skills" "$HOME/.agents" "$kit/skills/ystack-demo"
ln -s "$HOME/.claude/skills" "$HOME/.agents/skills"
printf '%s\n' '---' 'name: ystack-demo' '---' > "$kit/skills/ystack-demo/SKILL.md"
name='one skills folder under two names gets one link'
if run 0 && [ "$(readlink "$HOME/.claude/skills/ystack-demo")" = "$kit/skills/ystack-demo" ] &&
  [ ! -e "$kit/skills/ystack-demo/ystack-demo" ] && run 0 --check; then
  pass "$name"
else
  fail "$name"
fi
rm -r "$kit/skills/ystack-demo"
run 0

rm "$claude"
printf '%s\n' 'plain sibling' > "$HOME/dotfiles/notes"
printf '%s\n' 'newline name' > "$HOME/dotfiles/notes"$'\n'
ln -s "$HOME/dotfiles/notes"$'\n' "$claude"
name='a link that cannot be followed exactly stops the install and changes no file'
if run 2 && [ "$(cat "$HOME/dotfiles/notes"$'\n')" = 'newline name' ] &&
  [ "$(cat "$HOME/dotfiles/notes")" = 'plain sibling' ]; then
  pass "$name"
else
  fail "$name"
fi

hook_repo=$scratch/hook-repo
kit_repo "$hook_repo"
cp -R "$root/.githooks" "$hook_repo/.githooks"
hook_home=$scratch/hook-home
name='after a pull, the hook does not install the kit for the first time'
if (cd "$hook_repo" && HOME=$hook_home sh .githooks/post-merge) > "$scratch/out" 2>&1 &&
  [ ! -e "$hook_home/.claude/CLAUDE.md" ] && [ ! -e "$hook_home/.codex/AGENTS.md" ]; then
  pass "$name"
else
  fail "$name"
fi
HOME=$hook_home "$hook_repo/kit/install.sh" > /dev/null 2>&1
printf '\n- Another routing line.\n' >> "$hook_repo/kit/rules/codex.md"
name='after a pull, the hook refreshes an installed kit'
if (cd "$hook_repo" && HOME=$hook_home sh .githooks/post-merge) > "$scratch/out" 2>&1 &&
  holds "$hook_home/.codex/AGENTS.md" 'Another routing line.'; then
  pass "$name"
else
  fail "$name"
fi

# The hook entry in ~/.claude/settings.json.
rm -rf "$HOME/.claude" "$HOME/.codex"
run 0
other='{"matcher": "Bash", "hooks": [{"type": "command", "command": "guard.sh"}]}'
cmd="'$kit/hooks/codex-dispatch.sh'"
printf '{"model":"opus","hooks":{"PreToolUse":[%s,{"matcher":"Agent|Task","hooks":[{"type":"command","command":"%s"}]}]}}' \
  "$other" "$cmd" > "$settings"
cp "$settings" "$scratch/settings.compact"
name='settings that hold the entry stay byte for byte'
if run 0 && cmp -s "$settings" "$scratch/settings.compact" && run 0 --check; then pass "$name"; else fail "$name"; fi

# The last Bash entry only names the hook file; it is not a kit entry.
other='[{"matcher": "Bash", "hooks": [{"type": "command", "command": "guard.sh"}]},
  {"matcher": "Bash", "hooks": [{"type": "command", "command": "bash -n /x/kit/hooks/codex-dispatch.sh"}]}]'
jq -n --argjson other "$other" '{
  model: "opus", permissions: {allow: ["Bash(ls)"]},
  hooks: {
    PreToolUse: [
      {matcher: "Agent", hooks: [{type: "command", command: "'"'"'/old/place/kit/hooks/codex-dispatch.sh'"'"'"}]},
      $other[0],
      {matcher: "Agent|Task", hooks: [{type: "command", command: "'"'"'/older/kit/hooks/codex-dispatch.sh'"'"'"}]},
      $other[1]
    ],
    Stop: [{hooks: [{type: "command", command: "stop.sh"}]}]
  }}' > "$settings"
chmod 644 "$settings"
name='check reports old kit entries as stale'
if run 1 --check && holds "$scratch/out" "stale: ~/.claude/settings.json"; then pass "$name"; else fail "$name"; fi
name='old kit entries become one current entry, and other settings stay'
if run 0 && holds "$scratch/out" "updated: ~/.claude/settings.json" && has_entry "$settings" "$other" &&
  jq -e '.model == "opus" and .permissions.allow == ["Bash(ls)"] and .hooks.Stop[0].hooks[0].command == "stop.sh"' \
    "$settings" > /dev/null && run 0 --check; then
  pass "$name"
else
  fail "$name"
fi
name='the settings file keeps its mode'
if [ -n "$(find "$settings" -perm 644)" ]; then pass "$name"; else fail "$name"; fi

# Each bad settings file stops the install before any file changes.
sed 's/@~/@~\/old/' "$claude" > "$scratch/stale" && cat "$scratch/stale" > "$claude"
bad_settings() {
  printf '%s' "$1" > "$settings"
  cp "$settings" "$scratch/settings.bad"
  run 2 && holds "$scratch/out" "$2" && cmp -s "$settings" "$scratch/settings.bad" &&
    cmp -s "$claude" "$scratch/stale"
}
name='settings that are not JSON stop the install and change nothing'
if bad_settings '{"hooks": ' "is not valid JSON"; then pass "$name"; else fail "$name"; fi
name='an empty settings file stops the install'
if bad_settings '' "usual types"; then pass "$name"; else fail "$name"; fi
name='settings that are a list stop the install'
if bad_settings '[]' "usual types"; then pass "$name"; else fail "$name"; fi
name='a hooks value that is not an object stops the install'
if bad_settings '{"hooks": []}' "usual types"; then pass "$name"; else fail "$name"; fi
name='a PreToolUse value that is not a list stops the install'
if bad_settings '{"hooks": {"PreToolUse": {}}}' "usual types"; then pass "$name"; else fail "$name"; fi
name='a hooks value of false stops the install'
if bad_settings '{"hooks": false}' "usual types"; then pass "$name"; else fail "$name"; fi
name='a hooks value of null stops the install'
if bad_settings '{"hooks": null}' "usual types"; then pass "$name"; else fail "$name"; fi
name='a PreToolUse value of false stops the install'
if bad_settings '{"hooks": {"PreToolUse": false}}' "usual types"; then pass "$name"; else fail "$name"; fi
name='a PreToolUse entry that is not an object stops the install'
if bad_settings '{"hooks": {"PreToolUse": [null]}}' "usual types"; then pass "$name"; else fail "$name"; fi
name='the hook command in one entry with another hook stops the install'
if bad_settings "{\"hooks\": {\"PreToolUse\": [{\"matcher\": \"Agent\", \"hooks\": [{\"type\": \"command\", \"command\": \"$cmd\"}, {\"type\": \"command\", \"command\": \"x.sh\"}]}]}}" \
  "in one entry with other hooks"; then
  pass "$name"
else
  fail "$name"
fi

rm "$settings"
cat "$scratch/stale" > "$claude"
ln -s "$claude" "$settings"
name='a settings.json that is also the Claude rule file stops the install'
if run 2 && holds "$scratch/out" "is also a rule file" && cmp -s "$claude" "$scratch/stale"; then
  pass "$name"
else
  fail "$name"
fi
rm "$settings"
printf '{}' > "$HOME/dotfiles/settings.json"
ln -s "$HOME/dotfiles/settings.json" "$settings"
name='a linked settings.json stays a link and its target gets the entry'
if run 0 && [ -L "$settings" ] && has_entry "$HOME/dotfiles/settings.json"; then pass "$name"; else fail "$name"; fi
rm "$settings"

mkdir -p "$scratch/no-jq"
for tool in git mktemp dirname readlink cp awk cut tr grep head tail cat cmp mkdir mv rm ln basename sed; do
  ln -s "$(command -v "$tool")" "$scratch/no-jq/$tool"
done
cat "$scratch/stale" > "$claude"
name='without jq the install stops before any file changes'
if PATH=$scratch/no-jq run 2 && holds "$scratch/out" "jq is required" && [ ! -e "$settings" ] &&
  cmp -s "$claude" "$scratch/stale"; then
  pass "$name"
else
  fail "$name"
fi
run 0

chmod -x "$kit/hooks/codex-dispatch.sh"
name='a hook that cannot run stops the install'
if run 2 && holds "$scratch/out" "cannot run"; then pass "$name"; else fail "$name"; fi
chmod +x "$kit/hooks/codex-dispatch.sh"

cp "$kit/rules/codex.md" "$scratch/codex-rules"
printf '%s\n' '<!-- ymemory: begin -->' >> "$kit/rules/codex.md"
cp "$codex" "$scratch/codex-installed"
name='rules with a line like another tool'"'"'s marker stop the install'
if run 2 && holds "$scratch/out" 'looks like a block marker' && cmp -s "$codex" "$scratch/codex-installed"; then
  pass "$name"
else
  fail "$name"
fi
cp "$scratch/codex-rules" "$kit/rules/codex.md"

: > "$scratch/out"
name='every @ import in kit/rules names an existing file'
if imports_resolve "$root"/kit/rules/*.md; then pass "$name"; else fail "$name"; fi

mkdir -p "$scratch/bad-rules"
printf '%s\n' 'text' '@missing.md' > "$scratch/bad-rules/a.md"
: > "$scratch/out"
name='an import of a missing file is caught'
if ! imports_resolve "$scratch/bad-rules/a.md" && holds "$scratch/out" 'missing import: @missing.md'; then
  pass "$name"
else
  fail "$name"
fi
printf '%s\n' '@b.md' 'see @missing.md in a sentence' '@alice please review' > "$scratch/bad-rules/a.md"
: > "$scratch/bad-rules/b.md"
: > "$scratch/out"
name='a line with white space is prose, not an import'
if imports_resolve "$scratch/bad-rules/a.md" && ! holds "$scratch/out" 'missing import'; then
  pass "$name"
else
  fail "$name"
fi
printf '%s\n' '@./b.md' > "$scratch/bad-rules/a.md"
name='an import with a ./ prefix resolves'
if imports_resolve "$scratch/bad-rules/a.md"; then pass "$name"; else fail "$name"; fi
rm "$scratch/bad-rules/b.md"
printf '%s\n' '@b.md' > "$scratch/bad-rules/a.md"
name='a relative import counts from the folder of its file'
if ! imports_resolve "$scratch/bad-rules/a.md" && : > "$scratch/bad-rules/b.md" &&
  imports_resolve "$scratch/bad-rules/a.md"; then
  pass "$name"
else
  fail "$name"
fi
printf '%s\n%s' '@b.md' '@gone.md' > "$scratch/bad-rules/a.md"
name='an import on a last line with no newline is checked'
if ! imports_resolve "$scratch/bad-rules/a.md"; then pass "$name"; else fail "$name"; fi
printf '%s\n' '@b.md' > "$scratch/bad-rules/a.md"
: > "$scratch/out"
name='a file that cannot be read fails the check'
if ! imports_resolve "$scratch/bad-rules/a.md" "$scratch/bad-rules/none.md" &&
  holds "$scratch/out" 'unreadable file'; then
  pass "$name"
else
  fail "$name"
fi
mkdir -p "$scratch/bad-rules/dir.md"
: > "$scratch/out"
name='a directory in place of a rule file fails the check'
if ! imports_resolve "$scratch/bad-rules/a.md" "$scratch/bad-rules/dir.md" &&
  holds "$scratch/out" 'unreadable file'; then
  pass "$name"
else
  fail "$name"
fi
rmdir "$scratch/bad-rules/dir.md"
printf '%s\n' '@b.md' > "$scratch/bad-rules/locked.md"
chmod 000 "$scratch/bad-rules/locked.md"
: > "$scratch/out"
name='a file that exists but cannot be read fails the check'
if [ -r "$scratch/bad-rules/locked.md" ]; then
  pass "$name (skipped: this user can read any file)"
elif ! imports_resolve "$scratch/bad-rules/locked.md" && holds "$scratch/out" 'unreadable file'; then
  pass "$name"
else
  fail "$name"
fi
rm -f "$scratch/bad-rules/locked.md"
printf '%s\r\n' '@missing.md' > "$scratch/bad-rules/a.md"
printf '%s\n' '@b.md' > "$scratch/bad-rules/c.md"
: > "$scratch/out"
name='a missing import with a CRLF line ending is caught'
if ! imports_resolve "$scratch/bad-rules/c.md" "$scratch/bad-rules/a.md" &&
  holds "$scratch/out" 'missing import: @missing.md'; then
  pass "$name"
else
  fail "$name"
fi
printf '%s\r\n' '@b.md' > "$scratch/bad-rules/a.md"
name='a valid import with a CRLF line ending resolves'
if imports_resolve "$scratch/bad-rules/a.md"; then pass "$name"; else fail "$name"; fi
rm "$scratch/bad-rules/c.md"
printf '%s\n' 'text only' > "$scratch/bad-rules/a.md"
name='a file with no import passes the check'
if imports_resolve "$scratch/bad-rules/a.md"; then pass "$name"; else fail "$name"; fi
printf '%s\n' "@$scratch/bad-rules/b.md" > "$scratch/bad-rules/a.md"
name='an absolute import resolves as it is'
if imports_resolve "$scratch/bad-rules/a.md"; then pass "$name"; else fail "$name"; fi
mkdir -p "$HOME/dotfiles"
: > "$HOME/dotfiles/scratch-only.md"
printf '%s\n' '@~/dotfiles/scratch-only.md' > "$scratch/bad-rules/a.md"
: > "$scratch/out"
name='a source import with ~/ is not resolved from HOME'
if ! imports_resolve "$scratch/bad-rules/a.md" && imports_resolve -g "$scratch/bad-rules/a.md"; then
  pass "$name"
else
  fail "$name"
fi
rm -f "$HOME/dotfiles/scratch-only.md"

# The installed block must also notice a rule file that is gone.
rm -rf "$HOME/.claude" "$HOME/.codex"
run 0
mv "$kit/rules/claude.md" "$scratch/claude-rules"
: > "$scratch/out"
name='the installed Claude block is caught when a rule file is gone'
if ! imports_resolve -g "$claude" && holds "$scratch/out" 'missing import: @'; then pass "$name"; else fail "$name"; fi
mv "$scratch/claude-rules" "$kit/rules/claude.md"

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
