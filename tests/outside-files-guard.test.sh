#!/bin/bash
# Checks that the outside-files hook shields the term list and the installed kit
# copies, and that it passes everything else. Each case runs with a temporary
# HOME and XDG_CONFIG_HOME, so no real file is read.
# shellcheck disable=SC2016,SC2088 # The inputs hold literal ~ and $HOME: the hook expands them, not bash.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
hook="$root/.claude/hooks/outside-files-guard.sh"
failures=0

tmp=$(mktemp -d) || exit 2
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)

export HOME="$tmp/home"
export XDG_CONFIG_HOME="$tmp/xdg"
unset YSTACK_BLOCKED_TERMS YSTACK_BLOCKED_TERMS_FILE

expect() {
  local name=$1 want=$2 input=$3 got
  printf '%s' "$input" | "$hook" > /dev/null 2> "$tmp/err"
  got=$?
  if [ "$got" -ne "$want" ]; then
    echo "not ok - $name: exit $got, want $want"
    failures=$((failures + 1))
  elif [ "$want" -eq 2 ] && ! grep -q 'Blocked by ystack guard' "$tmp/err"; then
    echo "not ok - $name: no reason on stderr"
    failures=$((failures + 1))
  else
    echo "ok - $name"
  fi
}

# Tool input for a tool that takes a path in the field $2.
path_input() {
  jq -cn --arg tool "$1" --arg key "$2" --arg path "$3" \
    '{tool_name: $tool, tool_input: {($key): $path}}'
}
# A Bash command runs in the repo root unless the case sets another folder.
command_input() {
  jq -cn --arg command "$1" --arg cwd "${2:-$root}" '{tool_name: "Bash", cwd: $cwd, tool_input: {command: $command}}'
}
edit_input() {
  jq -cn --arg path "$1" --arg old "$2" --arg new "$3" \
    '{tool_name: "Edit", tool_input: {file_path: $path, old_string: $old, new_string: $new}}'
}
edit_all_input() {
  jq -cn --arg path "$1" --arg old "$2" --arg new "$3" \
    '{tool_name: "Edit", tool_input: {file_path: $path, old_string: $old, new_string: $new, replace_all: true}}'
}
multi_input() {
  jq -cn --arg path "$1" --arg o1 "$2" --arg n1 "$3" --arg o2 "$4" --arg n2 "$5" \
    '{tool_name: "MultiEdit", tool_input: {file_path: $path, edits: [{old_string: $o1, new_string: $n1}, {old_string: $o2, new_string: $n2}]}}'
}
write_input() {
  jq -cn --arg path "$1" --arg content "$2" \
    '{tool_name: "Write", tool_input: {file_path: $path, content: $content}}'
}

# --- Fixtures.
list="$XDG_CONFIG_HOME/ystack/blocked-terms.txt"
mkdir -p "$XDG_CONFIG_HOME/ystack" "$HOME/.claude/skills/real" "$HOME/.claude/commands" \
  "$HOME/.agents/skills" "$HOME/.codex" "$HOME/lists" "$tmp/repo/kit/skills/foo" \
  "$tmp/other/baz" "$tmp/work"
echo 'secret-term' > "$list"
echo 'other' > "$XDG_CONFIG_HOME/ystack/notes.txt"
echo 'x' > "$tmp/repo/kit/skills/foo/SKILL.md"
ln -s "$tmp/repo/kit/skills/foo" "$HOME/.claude/skills/foo"
ln -s "$tmp/repo/kit/skills/foo" "$HOME/.agents/skills/foo"
ln -s "$tmp/other/baz" "$HOME/.claude/skills/baz"
ln -s "$tmp/repo/kit/skills/foo" "$tmp/work/foo"
ln -s "$tmp/repo/kit/skills/foo" "$HOME/.claude/skills/mismatch"
mkdir -p "$tmp/repo/kit/skills/slash"
ln -s "$tmp/repo/kit/skills/slash/" "$HOME/.claude/skills/slash"
echo 'secret-term' > "$tmp/other/real.txt"
ln -s "$tmp/other/real.txt" "$HOME/lists/link.txt"
ln -s "$HOME/.claude/skills" "$tmp/skills-alias"
ln -s "$list" "$tmp/list-link"
ln -s "$root" "$tmp/repo-link"
ln -s "$XDG_CONFIG_HOME/ystack" "$tmp/dir-link"
printf -- '---\ndescription: x\n---\n' > "$HOME/.claude/commands/yshifu.md"
echo 'y' > "$HOME/.claude/commands/other.md"

begin='<!-- ystack kit: begin (kit/install.sh writes this block; change the kit, not this) -->'
end='<!-- ystack kit: end -->'
block_text=$(printf '%s\n@/r/rules/working-preferences.md\n@/r/rules/claude.md\n%s' "$begin" "$end")
file_text=$(printf 'before line, see rules\n\n%s\n\nafter line\n' "$block_text")
printf '%s\n' "$file_text" > "$HOME/.claude/CLAUDE.md"
printf '%s\n' "$file_text" > "$HOME/.codex/AGENTS.md"
claude="$HOME/.claude/CLAUDE.md"
codex="$HOME/.codex/AGENTS.md"

# --- The term list: file tools.
for tool in Read Grep Glob Edit MultiEdit Write NotebookEdit; do
  key=file_path
  [ "$tool" = NotebookEdit ] && key=notebook_path
  [ "$tool" = Grep ] || [ "$tool" = Glob ] && key=path
  expect "$tool on the term list" 2 "$(path_input "$tool" "$key" "$list")"
done
expect 'Read of the term list folder' 2 "$(path_input Read file_path "$XDG_CONFIG_HOME/ystack")"
expect 'Glob of the term list folder' 2 "$(path_input Glob path "$XDG_CONFIG_HOME/ystack")"
expect 'Grep of the term list folder' 2 "$(path_input Grep path "$XDG_CONFIG_HOME/ystack")"
expect 'Write to the term list folder path' 2 "$(path_input Write file_path "$XDG_CONFIG_HOME/ystack/")"
expect 'Grep of a parent folder' 2 "$(path_input Grep path "$XDG_CONFIG_HOME")"
expect 'Grep of the file system root' 2 "$(path_input Grep path /)"
expect 'Glob of a parent folder lists names only' 0 "$(path_input Glob path "$XDG_CONFIG_HOME")"
expect 'Read through a link to the list' 2 "$(path_input Read file_path "$tmp/list-link")"
expect 'Grep through a link to the folder' 2 "$(path_input Grep path "$tmp/dir-link")"
expect 'Read with dots in the path' 2 "$(path_input Read file_path "$XDG_CONFIG_HOME/ystack/../ystack/./blocked-terms.txt")"
expect 'Read with other letter case' 2 "$(path_input Read file_path "$XDG_CONFIG_HOME/ystack/Blocked-Terms.TXT")"
expect 'Read with a relative path' 2 "$(jq -cn --arg cwd "$XDG_CONFIG_HOME" '{tool_name: "Read", cwd: $cwd, tool_input: {file_path: "ystack/blocked-terms.txt"}}')"
expect 'Grep with no path in the list folder' 2 "$(jq -cn --arg cwd "$XDG_CONFIG_HOME/ystack" '{tool_name: "Grep", cwd: $cwd, tool_input: {pattern: "a"}}')"
expect 'Grep with no path elsewhere' 0 "$(jq -cn --arg cwd "$tmp/work" '{tool_name: "Grep", cwd: $cwd, tool_input: {pattern: "a"}}')"
expect 'Glob pattern in the term list folder' 2 "$(jq -cn --arg p "$XDG_CONFIG_HOME/ystack/*" '{tool_name: "Glob", tool_input: {pattern: $p}}')"
expect 'Glob pattern with ** below the folder' 2 "$(jq -cn --arg p "$XDG_CONFIG_HOME/ystack/**/*.txt" '{tool_name: "Glob", tool_input: {pattern: $p}}')"
expect 'Glob pattern that names a list file' 2 "$(jq -cn --arg p "$XDG_CONFIG_HOME/ystack/blocked-te*" '{tool_name: "Glob", tool_input: {pattern: $p}}')"
expect 'Glob pattern with blocked-terms' 2 "$(jq -cn '{tool_name: "Glob", tool_input: {pattern: "**/blocked-terms*"}}')"
expect 'Glob pattern elsewhere' 0 "$(jq -cn '{tool_name: "Glob", tool_input: {pattern: "**/*.sh"}}')"
expect 'Read of another file in the folder' 0 "$(path_input Read file_path "$XDG_CONFIG_HOME/ystack/notes.txt")"
expect 'Write to another file in the folder' 0 "$(path_input Write file_path "$XDG_CONFIG_HOME/ystack/new.txt")"
expect 'Read of a repo file' 0 "$(path_input Read file_path "$root/README.md")"
expect 'Grep of the repo' 0 "$(path_input Grep path "$root")"
expect 'Read with no path in the list folder' 0 "$(jq -cn --arg cwd "$XDG_CONFIG_HOME/ystack" '{tool_name: "Read", cwd: $cwd, tool_input: {}}')"
expect 'Edit with an empty path' 0 "$(path_input Edit file_path '')"

# The list file from YSTACK_BLOCKED_TERMS_FILE.
echo 'secret-term' > "$HOME/lists/mine.txt"
expect_custom() {
  local name=$1 want=$2 var=$3 input=$4 got
  YSTACK_BLOCKED_TERMS_FILE=$var "$hook" > /dev/null 2>&1 <<< "$input"
  got=$?
  if [ "$got" -eq "$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: exit $got, want $want"
    failures=$((failures + 1))
  fi
}
expect_custom 'Read of the custom list' 2 "$HOME/lists/mine.txt" "$(path_input Read file_path "$HOME/lists/mine.txt")"
expect_custom 'Read of the custom list as ~/ path' 2 "$HOME/lists/mine.txt" "$(path_input Read file_path '~/lists/mine.txt')"
expect_custom 'Read of the custom list as $HOME path' 2 "$HOME/lists/mine.txt" "$(path_input Read file_path '$HOME/lists/mine.txt')"
expect_custom 'Read of the custom list as ${HOME} path' 2 "$HOME/lists/mine.txt" "$(path_input Read file_path '${HOME}/lists/mine.txt')"
expect_custom 'Glob of the custom list folder' 2 "$HOME/lists/mine.txt" "$(path_input Glob path "$HOME/lists")"
expect_custom 'Read of the custom list from a ~ setting' 2 '~/lists/mine.txt' "$(path_input Read file_path "$HOME/lists/mine.txt")"
expect_custom 'Read of the literal ~ folder from a ~ setting' 2 '~/review/list.txt' "$(jq -cn --arg cwd "$tmp/work" '{tool_name: "Read", cwd: $cwd, tool_input: {file_path: "./~/review/list.txt"}}')"
expect_custom 'Read of the expanded path from a ~ setting' 2 '~/review/list.txt' "$(path_input Read file_path "$HOME/review/list.txt")"
expect_custom 'Read of the default list stays blocked' 2 "$HOME/lists/mine.txt" "$(path_input Read file_path "$list")"
expect_custom 'Grep of ~ above the custom list' 2 "$HOME/lists/mine.txt" "$(path_input Grep path '~')"
expect_custom 'Read of the root folder above a list in it' 2 /blocked-terms.txt "$(path_input Read file_path /)"
expect_custom 'Read of a file near the custom list' 0 "$HOME/lists/mine.txt" "$(path_input Read file_path "$HOME/lists/other.txt")"
expect_custom 'Bash that names the custom folder' 2 "$HOME/lists/mine.txt" "$(command_input "cat $HOME/lists/mine.txt")"
expect_custom 'Bash that names only the custom folder' 2 "$HOME/lists/mine.txt" "$(command_input "ls $HOME/lists")"

expect_custom 'Read of the file behind a linked list' 2 "$HOME/lists/link.txt" "$(path_input Read file_path "$tmp/other/real.txt")"
expect_custom 'Glob of the folder of a linked list' 2 "$HOME/lists/link.txt" "$(path_input Glob path "$HOME/lists")"
expect_custom 'Glob of the folder behind a linked list' 2 "$HOME/lists/link.txt" "$(path_input Glob path "$tmp/other")"

# --- The term list: Bash.
expect 'Bash cat of the list' 2 "$(command_input "cat $list")"
expect 'Bash that names blocked-terms' 2 "$(command_input 'cat ~/x/blocked-terms.txt')"
expect 'Bash that names blocked-terms in capitals' 2 "$(command_input 'cat BLOCKED-TERMS.txt')"
expect 'Bash that echoes the variable' 2 "$(command_input 'echo "$YSTACK_BLOCKED_TERMS"')"
expect 'Bash that names the file variable' 2 "$(command_input 'echo $YSTACK_BLOCKED_TERMS_FILE')"
expect 'Bash glob in the config folder' 2 "$(command_input 'cat ~/.config/ystack/*')"
expect 'Bash glob in the XDG folder' 2 "$(command_input 'cat $XDG_CONFIG_HOME/ystack/b*')"
expect 'Bash that names a folder that only starts like the list folder' 0 "$(command_input "ls $XDG_CONFIG_HOME/ystack-tools")"
expect 'Bash that names a name that only ends like the list folder' 0 "$(command_input "ls $XDG_CONFIG_HOME/my-ystack")"
expect 'Bash that names the list folder, then a sibling' 2 "$(command_input "ls $XDG_CONFIG_HOME/ystack-tools $XDG_CONFIG_HOME/ystack")"
expect 'Bash that names the list folder in quotes' 2 "$(command_input "ls '$XDG_CONFIG_HOME/ystack'")"
expect 'Bash that names the real list folder' 2 "$(command_input "ls $XDG_CONFIG_HOME/ystack")"
expect 'Bash that sets the variable for cat' 2 "$(command_input 'YSTACK_BLOCKED_TERMS_FILE=/tmp/f cat /tmp/f')"
expect 'Bash with a line break' 2 "$(command_input $'scripts/check.sh\ncat ~/.config/ystack/x')"
expect 'Bash with a backslash line break' 2 "$(command_input $'cat blocked-\\\nterms.txt')"
expect 'Bash check.sh then cat' 2 "$(command_input 'scripts/check.sh; cat ~/.config/ystack/blocked-terms.txt')"
expect 'Bash check.sh and cat' 2 "$(command_input 'scripts/check.sh && cat blocked-terms.txt')"
expect 'Bash check.sh piped to cat of list' 2 "$(command_input 'scripts/check.sh | tee blocked-terms.txt')"
expect 'Bash check.sh with substitution' 2 "$(command_input 'scripts/check.sh $(cat blocked-terms.txt)')"
expect 'Bash check.sh with a quoted argument' 2 "$(command_input 'scripts/check.sh "blocked-terms"')"
expect 'Bash check.sh with an argument that names the list' 2 "$(command_input 'scripts/check-public.sh blocked-terms.txt')"
expect 'Bash check.sh from the real list folder' 2 "$(command_input "cd $XDG_CONFIG_HOME/ystack && scripts/check.sh")"
expect 'Bash check.sh with the real list as a variable value and a named argument' 2 "$(command_input 'YSTACK_BLOCKED_TERMS_FILE=x scripts/check.sh blocked-terms.txt')"
expect 'Bash other script that names the variable' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a bin/other.sh')"
expect 'Bash other variable before check.sh that names the list' 2 "$(command_input 'FOO=blocked-terms scripts/check.sh')"
expect 'Bash test file with a path out of scripts' 2 "$(command_input 'cat tests/x.test.sh blocked-terms')"
expect 'Bash that runs check.sh through env' 2 "$(command_input 'env YSTACK_BLOCKED_TERMS_FILE=/tmp/f scripts/check.sh ; cat /tmp/f')"
expect 'Bash that appends to a head pipe' 2 "$(command_input 'scripts/check.sh | head -5 ; cat blocked-terms.txt')"
expect 'Bash that only names check-public in a comment' 2 "$(command_input 'cat blocked-terms.txt # scripts/check-public.sh')"

expect 'Bash plain command' 0 "$(command_input 'git status')"
expect 'Bash ls' 0 "$(command_input 'ls -la')"
expect 'Bash with no command' 0 "$(jq -cn '{tool_name: "Bash", tool_input: {}}')"
expect 'Bash check-public.sh' 0 "$(command_input 'scripts/check-public.sh')"
expect 'Bash check.sh' 0 "$(command_input 'scripts/check.sh')"
expect 'Bash check.sh with a flag' 0 "$(command_input 'scripts/check.sh --skip-tree')"
expect 'Bash check.sh with bash' 0 "$(command_input 'bash scripts/check.sh')"
expect 'Bash check.sh with ./' 0 "$(command_input './scripts/check.sh')"
expect 'Bash check.sh by full path' 0 "$(command_input "$root/scripts/check.sh")"
expect 'Bash test file' 0 "$(command_input 'tests/gh-read.test.sh')"
expect 'Bash test file with bash' 0 "$(command_input 'bash tests/outside-files-guard.test.sh')"
expect 'Bash check.sh with cd' 0 "$(command_input "cd $root && scripts/check.sh")"
expect 'Bash check.sh with 2>&1 and tail' 0 "$(command_input 'scripts/check.sh 2>&1 | tail -20')"
expect 'Bash check.sh with head -n' 0 "$(command_input 'scripts/check.sh 2>&1 | head -n 5')"
expect 'Bash test with the file variable' 0 "$(command_input 'YSTACK_BLOCKED_TERMS_FILE=/tmp/x/blocked-terms.txt tests/check-public.test.sh')"
expect 'Bash check-public with the term variable' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a,b scripts/check-public.sh')"
expect 'Bash check-public with both variables' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a YSTACK_BLOCKED_TERMS_FILE=/tmp/f scripts/check-public.sh')"

# The allow rule matters only for a command that names the list, so these set
# a term variable. A fixture list is fine. Anything else on the line is not.
expect 'Bash fixture list with cd to the repo' 0 "$(command_input "cd $root && YSTACK_BLOCKED_TERMS=a scripts/check.sh" "$tmp/work")"
expect 'Bash fixture list with cd to the repo by a dotted path' 0 "$(command_input "cd $root/tests/.. && YSTACK_BLOCKED_TERMS=a scripts/check.sh" "$tmp/work")"
expect 'Bash fixture list with cd to another folder' 2 "$(command_input 'cd /tmp/x && YSTACK_BLOCKED_TERMS=a scripts/check.sh')"
expect 'Bash fixture list with a script of another checkout' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=fixture /example/scripts/check.sh')"
expect 'Bash fixture list with check-public of another checkout' 2 "$(command_input "YSTACK_BLOCKED_TERMS=a $tmp/other/scripts/check-public.sh")"
expect 'Bash fixture list with a test of another checkout' 2 "$(command_input "YSTACK_BLOCKED_TERMS=a $tmp/other/tests/x.test.sh")"
expect 'Bash fixture list with a relative script in another folder' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh' "$tmp/work")"
expect 'Bash fixture list with a relative script from a repo subfolder' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a ../scripts/check.sh' "$root/tests")"
expect 'Bash fixture list with a relative script that stays in a subfolder' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh' "$root/tests")"
expect 'Bash fixture list with a script path that leaves the repo' 2 "$(command_input "YSTACK_BLOCKED_TERMS=a $root/../other/scripts/check.sh")"
expect 'Bash fixture list with a test in a repo subfolder by dots' 2 "$(command_input "YSTACK_BLOCKED_TERMS=a $root/tests/../tests/sub/../../../x/tests/y.test.sh")"
expect 'Bash fixture list with a test in a folder below tests' 2 "$(command_input "YSTACK_BLOCKED_TERMS=a $root/tests/sub/tests/x.test.sh")"
expect 'Bash fixture list with a script in another letter case' 2 "$(command_input "YSTACK_BLOCKED_TERMS=a $root/Scripts/Check.sh")"
expect 'Bash fixture list with a script of this checkout reached by a link' 0 "$(command_input "YSTACK_BLOCKED_TERMS=a $tmp/repo-link/scripts/check.sh")"
expect 'Bash fixture list with bash' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a bash scripts/check.sh')"
expect 'Bash fixture list with arguments' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh --skip-tree --skip-shellcheck')"
expect 'Bash fixture list with 2>&1' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh 2>&1')"
expect 'Bash fixture list with tail' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh 2>&1 | tail -n 5')"
expect 'Bash fixture list with head' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh | head -3')"
expect 'Bash fixture list with a test file' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=a tests/check-public.test.sh')"
expect 'Bash fixture list with a full test path' 0 "$(command_input "YSTACK_BLOCKED_TERMS=a $root/tests/check-public.test.sh")"
expect 'Bash fixture list after other text' 2 "$(command_input 'echo hi; YSTACK_BLOCKED_TERMS=a scripts/check.sh')"
expect 'Bash fixture list then more commands' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh && ls')"
expect 'Bash fixture list then a semicolon' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh;ls')"
expect 'Bash fixture list with a variable in an argument' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh $HOME')"
expect 'Bash fixture list with a semicolon in the value' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a;ls scripts/check.sh')"
expect 'Bash fixture list with a substitution in the value' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=$(ls) scripts/check.sh')"
expect 'Bash fixture list with a pipe to tee' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh | tee out')"
expect 'Bash fixture list with a pipe to cat' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a scripts/check.sh | cat')"
expect 'Bash fixture list with a test file in a subfolder' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a tests/sub/x.test.sh')"
expect 'Bash fixture list with another variable' 2 "$(command_input 'FOO=1 YSTACK_BLOCKED_TERMS=a scripts/check.sh')"
expect 'Bash fixture list with another script' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=a bin/other.sh')"

# --- Input the hook cannot read.
expect 'empty input' 2 ''
expect 'input that is not JSON' 2 'not json'
expect 'JSON with no tool name' 2 '{"tool_input":{"command":"ls"}}'
expect 'JSON with a number for the path' 2 '{"tool_name":"Read","tool_input":{"file_path":{"a":1}}}'
printf '{"tool_name":"Bash"}\0' | "$hook" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo 'ok - input with a NUL byte'
else
  echo 'not ok - input with a NUL byte'
  failures=$((failures + 1))
fi
printf '%s' "$(command_input 'ls')" | env -u HOME "$hook" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo 'ok - HOME is not set'
else
  echo 'not ok - HOME is not set'
  failures=$((failures + 1))
fi
expect 'path with the field separator' 2 "$(jq -cn '{tool_name: "Read", tool_input: {file_path: "a\u0001b"}}')"
expect 'pattern with the field separator' 2 "$(jq -cn '{tool_name: "Glob", tool_input: {pattern: "a\u0001b"}}')"
expect 'cwd with the field separator' 2 "$(jq -cn '{tool_name: "Read", cwd: "a\u0001b", tool_input: {file_path: "x"}}')"
expect 'command with the field separator' 0 "$(jq -cn '{tool_name: "Bash", tool_input: {command: "echo a\u0001b"}}')"
expect 'other tool' 0 "$(jq -cn '{tool_name: "WebFetch", tool_input: {url: "https://example.com"}}')"

# --- Kit skill links.
for tool in Edit MultiEdit Write NotebookEdit; do
  key=file_path
  [ "$tool" = NotebookEdit ] && key=notebook_path
  expect "$tool in a kit skill link" 2 "$(path_input "$tool" "$key" "$HOME/.claude/skills/foo/SKILL.md")"
done
expect 'Write in a kit skill link in .agents' 2 "$(path_input Write file_path "$HOME/.agents/skills/foo/SKILL.md")"
expect 'Write to the kit skill link itself' 2 "$(path_input Write file_path "$HOME/.claude/skills/foo")"
expect 'Write to a new file in a kit skill link' 2 "$(path_input Write file_path "$HOME/.claude/skills/foo/new.md")"
expect 'Write in a kit skill link by ~ path' 2 "$(path_input Write file_path '~/.claude/skills/foo/SKILL.md')"
expect 'Write in a kit skill link by $HOME path' 2 "$(path_input Write file_path '$HOME/.agents/skills/foo/SKILL.md')"
expect 'Write in a kit skill link with dots' 2 "$(path_input Write file_path "$HOME/.claude/skills/real/../foo/SKILL.md")"
expect 'Write in a kit skill link by a relative path' 2 "$(jq -cn --arg cwd "$HOME/.claude" '{tool_name: "Write", cwd: $cwd, tool_input: {file_path: "skills/foo/SKILL.md", content: "x"}}')"
expect 'Write in a kit skill link through a link to the folder' 2 "$(path_input Write file_path "$tmp/skills-alias/foo/SKILL.md")"
# Other letter case names the same link only on a case-blind file system.
if [ -e "$HOME/.CLAUDE" ]; then want=2; else want=0; fi
expect 'Write in a kit skill link in other letter case' "$want" "$(path_input Write file_path "$HOME/.Claude/Skills/FOO/skill.md")"
expect 'Write in a kit skill link whose target ends in a slash' 2 "$(path_input Write file_path "$HOME/.claude/skills/slash/SKILL.md")"
expect 'Write through a kit-style link outside the skills folders' 0 "$(path_input Write file_path "$tmp/work/foo/SKILL.md")"
expect 'Write in a link whose name differs from its kit skill' 0 "$(path_input Write file_path "$HOME/.claude/skills/mismatch/SKILL.md")"
expect 'Read in a kit skill link' 0 "$(path_input Read file_path "$HOME/.claude/skills/foo/SKILL.md")"
expect 'Write in the repo kit skill' 0 "$(path_input Write file_path "$tmp/repo/kit/skills/foo/SKILL.md")"
expect 'Write in a real skill folder' 0 "$(path_input Write file_path "$HOME/.claude/skills/real/SKILL.md")"
expect 'Write in a link to another target' 0 "$(path_input Write file_path "$HOME/.claude/skills/baz/SKILL.md")"
expect 'Write in a folder named like a skill' 0 "$(path_input Write file_path "$HOME/.claude/skills-extra/foo/SKILL.md")"

# --- The parked command.
for tool in Edit MultiEdit Write NotebookEdit; do
  key=file_path
  [ "$tool" = NotebookEdit ] && key=notebook_path
  expect "$tool on the parked command" 2 "$(path_input "$tool" "$key" "$HOME/.claude/commands/yshifu.md")"
done
expect 'Write on the parked command backup' 2 "$(path_input Write file_path "$HOME/.claude/commands/yshifu.md.bak")"
expect 'Write on the parked command by ~ path' 2 "$(path_input Write file_path '~/.claude/commands/yshifu.md')"
expect 'Read of the parked command' 0 "$(path_input Read file_path "$HOME/.claude/commands/yshifu.md")"
expect 'Write on another command' 0 "$(path_input Write file_path "$HOME/.claude/commands/other.md")"

# --- The kit block in ~/.claude/CLAUDE.md and ~/.codex/AGENTS.md.
expect 'Edit that changes text outside the block' 0 "$(edit_input "$claude" 'before line' 'new line')"
expect 'Edit after the block' 0 "$(edit_input "$claude" 'after line' 'new line')"
expect 'Edit with an old string not in the file' 0 "$(edit_input "$claude" 'missing text' 'new')"
expect 'Edit on AGENTS.md outside the block' 0 "$(edit_input "$codex" 'after line' 'new line')"
expect 'Edit with an old string inside the block' 2 "$(edit_input "$claude" 'claude.md' 'x')"
expect 'Edit with an old string inside the block of AGENTS.md' 2 "$(edit_input "$codex" 'working-preferences' 'x')"
expect 'Edit with an old string that is the block' 2 "$(edit_input "$claude" "$block_text" 'x')"
expect 'Edit with a marker in the old string' 2 "$(edit_input "$claude" "$end" 'x')"
expect 'Edit with a marker in the new string' 2 "$(edit_input "$claude" 'after line' "$end")"
expect 'Edit with a marker-like line in the new string' 2 "$(edit_input "$claude" 'after line' '<!-- ystack kit: end -->x')"
expect 'Edit that cuts into the first marker' 2 "$(edit_input "$claude" $'see rules\n\n<!-- ystack' 'see rules')"
expect 'Edit that cuts into the last marker' 2 "$(edit_input "$claude" $'end -->\n\nafter' 'after')"
expect 'Edit that removes the line break before the block' 2 "$(edit_input "$claude" $'\n<!-- ystack kit: begin' 'x')"
expect 'Edit that adds a line after the block' 0 "$(edit_input "$claude" $'-->\n\nafter' $'-->\nnew\n\nafter')"
expect 'Edit with replace_all over text inside and outside the block' 2 "$(edit_all_input "$claude" 'e' 'E')"
expect 'Edit with replace_all over a word outside the block' 0 "$(edit_all_input "$claude" 'line' 'row')"
expect 'Edit with a marker in the old string, found nowhere' 2 "$(edit_input "$claude" '<!-- ystack kit: other -->' 'x')"
expect 'Edit with a marker in the new string, old found nowhere' 2 "$(edit_input "$claude" 'missing text' "$end")"
expect 'Edit with another letter case in the old string' 0 "$(edit_input "$claude" 'Working-Preferences' 'x')"
expect 'Edit with replace_all outside the block only' 0 "$(edit_all_input "$claude" 'before' 'row')"
expect 'Edit with an old string in the block and in the file text' 2 "$(edit_input "$claude" 'rules' 'x')"
expect 'Edit by a ~ path' 2 "$(edit_input '~/.claude/CLAUDE.md' 'claude.md' 'x')"
expect 'Edit by a $HOME path outside the block' 0 "$(edit_input '$HOME/.codex/AGENTS.md' 'after line' 'x')"
expect 'Edit by a relative path' 2 "$(jq -cn --arg cwd "$HOME" '{tool_name: "Edit", cwd: $cwd, tool_input: {file_path: ".claude/CLAUDE.md", old_string: "claude.md", new_string: "x"}}')"
expect 'MultiEdit outside the block' 0 "$(multi_input "$claude" 'before line' 'a' 'after line' 'b')"
expect 'MultiEdit with the first edit inside the block' 2 "$(multi_input "$claude" 'claude.md' 'a' 'after line' 'b')"
expect 'MultiEdit with the second edit inside the block' 2 "$(multi_input "$claude" 'before line' 'a' 'working-preferences' 'b')"
expect 'MultiEdit with a marker in a new string' 2 "$(multi_input "$claude" 'before line' 'a' 'after line' "$begin")"
expect 'MultiEdit that builds a marker from earlier edits' 2 "$(multi_input "$claude" 'after line' 'ystack ' 'ystack ' 'ystack kit: end -->x')"
expect 'MultiEdit on AGENTS.md outside the block' 0 "$(multi_input "$codex" 'before line' 'a' 'after line' 'b')"
expect 'MultiEdit with an empty edit list' 0 "$(jq -cn --arg p "$claude" '{tool_name: "MultiEdit", tool_input: {file_path: $p, edits: []}}')"

expect 'Write of the same content' 0 "$(write_input "$claude" "$file_text")"
expect 'Write of the same content to AGENTS.md' 0 "$(write_input "$codex" "$file_text")"
expect 'Write that changes text outside the block' 0 "$(write_input "$claude" "$(printf 'top\n\n%s\n\nbottom\n' "$block_text")")"
expect 'Write that changes the block' 2 "$(write_input "$claude" "$(printf 'before line\n\n%s\n@/r/rules/new.md\n%s\n\nafter line\n' "$begin" "$end")")"
expect 'Write that changes the block of AGENTS.md' 2 "$(write_input "$codex" "$(printf 'before line\n\n%s\n@/r/rules/new.md\n%s\n\nafter line\n' "$begin" "$end")")"
expect 'Write that drops the block' 2 "$(write_input "$claude" 'just text')"
expect 'Write that drops the begin marker' 2 "$(write_input "$claude" "$(printf 'text\n@/r/x\n%s\n' "$end")")"
expect 'Write that drops the end marker' 2 "$(write_input "$claude" "$(printf 'text\n%s\n@/r/x\n' "$begin")")"
expect 'Write that doubles the block' 2 "$(write_input "$claude" "$(printf '%s\n%s\n' "$block_text" "$block_text")")"
expect 'Write that swaps the markers' 2 "$(write_input "$claude" "$(printf '%s\n%s\n' "$end" "$begin")")"
expect 'Write with a changed begin marker' 2 "$(write_input "$claude" "$(printf '<!-- ystack kit: begin -->\n%s\n' "$end")")"
expect 'Write with a block that has a CR line end' 2 "$(write_input "$claude" "$(printf '%s\r\n@/r/x\n%s\n' "$begin" "$end")")"
expect 'Write with an extra marker-like line' 2 "$(write_input "$claude" "$(printf '%s\n<!-- ystack kit: odd -->\n' "$block_text")")"
expect 'NotebookEdit on CLAUDE.md' 2 "$(path_input NotebookEdit notebook_path "$claude")"
expect 'Read of CLAUDE.md' 0 "$(path_input Read file_path "$claude")"
expect 'Write to a CLAUDE.md in a project' 0 "$(path_input Write file_path "$tmp/work/CLAUDE.md")"

# A file with no block, a new file, and a broken block.
printf 'a\nb\n' > "$HOME/.codex/AGENTS.md"
expect 'Write to a file without a block, no block in it' 2 "$(write_input "$codex" 'changed')"
expect 'Write that adds a block to a file without one' 2 "$(write_input "$codex" "$block_text")"
expect 'Edit on a file without a block' 0 "$(edit_input "$codex" 'a' 'c')"
expect 'Edit that adds a block to a file without one' 2 "$(edit_input "$codex" 'a' "$begin")"
printf 'a ystack \nkit: b\n' > "$HOME/.codex/AGENTS.md"
expect 'Edit that builds a marker from the text around it' 2 "$(edit_input "$codex" $'\n' '')"
printf 'ystack QQkit: x\n' > "$HOME/.codex/AGENTS.md"
expect 'Edit with replace_all that builds a marker' 2 "$(edit_all_input "$codex" 'Q' '')"
printf '%s\r\n@/r/x\r\n%s\r\nmore\r\n' "$begin" "$end" > "$HOME/.codex/AGENTS.md"
expect 'Edit outside a block with CR line ends' 0 "$(edit_input "$codex" 'more' 'less')"
expect 'Edit inside a block with CR line ends' 2 "$(edit_input "$codex" '@/r/x' 'y')"
printf '%s\n@/r/x\n%s\n' "$begin" "$end" > "$HOME/.codex/AGENTS.md"
expect 'Edit that only drops the final line break' 0 "$(edit_input "$codex" $'kit: end -->\n' 'kit: end -->')"
expect 'Edit that changes the end marker at the end of the file' 2 "$(edit_input "$codex" $'kit: end -->\n' 'kit: end --> x')"
rm "$HOME/.codex/AGENTS.md"
mkdir "$HOME/.codex/AGENTS.md"
expect 'Write to a path that is a folder' 2 "$(write_input "$codex" 'new')"
rmdir "$HOME/.codex/AGENTS.md"
expect 'Write that creates AGENTS.md without a block' 2 "$(write_input "$codex" 'new')"
expect 'Write that creates AGENTS.md without a block, in a new HOME' 2 "$(HOME=/example/home write_input '~/.codex/AGENTS.md' 'example')"
expect 'Write that creates AGENTS.md with a block' 2 "$(write_input "$codex" "$block_text")"
printf 'a\n%s\nb\n' "$begin" > "$HOME/.codex/AGENTS.md"
expect 'Edit on a file with a broken block' 2 "$(edit_input "$codex" 'a' 'c')"
expect 'Write to a file with a broken block' 2 "$(write_input "$codex" 'new')"

# CLAUDE.md as a link to another file: the real file counts.
mkdir -p "$tmp/memory"
printf '%s\n' "$file_text" > "$tmp/memory/global.md"
rm "$claude"
ln -s "$tmp/memory/global.md" "$claude"
expect 'Edit inside the block of a linked CLAUDE.md' 2 "$(edit_input "$claude" 'claude.md' 'x')"
expect 'Edit outside the block of a linked CLAUDE.md' 0 "$(edit_input "$claude" 'after line' 'x')"
expect 'Edit inside the block of the real file behind the link' 2 "$(edit_input "$tmp/memory/global.md" 'claude.md' 'x')"
expect 'Write that changes the block of a linked CLAUDE.md' 2 "$(write_input "$claude" 'text')"

# A relative term list setting counts from the repo root, as check-public.sh does.
# The names below never exist in the checkout: the hook compares paths only.
rel_input() {
  jq -cn --arg cwd "$root/tests" --arg tool "$1" --arg key "$2" --arg path "$3" \
    '{tool_name: $tool, cwd: $cwd, tool_input: {($key): $path}}'
}
expect_custom 'Read of a relative custom list from a repo subfolder' 2 outside-files-guard-fixture "$(rel_input Read file_path ../outside-files-guard-fixture)"
expect_custom 'Read of a relative custom list by the repo path' 2 outside-files-guard-fixture "$(path_input Read file_path "$root/outside-files-guard-fixture")"
expect_custom 'Read of a file near a relative custom list' 0 outside-files-guard-fixture "$(rel_input Read file_path ../README.md)"
expect_custom 'Bash that names a relative custom list' 2 outside-files-guard-fixture "$(command_input 'cat outside-files-guard-fixture')"

# The Git root of the tool folder may be another checkout than the hook's.
mkdir -p "$tmp/other-checkout/.git" "$tmp/other-checkout/tests"
echo 'other-doc' > "$tmp/other-checkout/README.md"
other_input() {
  jq -cn --arg cwd "$tmp/other-checkout/tests" --arg tool "$1" --arg key "$2" --arg path "$3" \
    '{tool_name: $tool, cwd: $cwd, tool_input: {($key): $path}}'
}
expect_custom 'Read of a relative custom list in the Git root of another checkout' 2 README.md "$(other_input Read file_path ../README.md)"
expect_custom 'Read of another file in the Git root of another checkout' 0 README.md "$(other_input Read file_path ../notes.txt)"

# A relative XDG_CONFIG_HOME counts the same way.
expect_xdg() {
  local name=$1 want=$2 input=$3 got
  XDG_CONFIG_HOME=outside-files-guard-dir "$hook" > /dev/null 2>&1 <<< "$input"
  got=$?
  if [ "$got" -eq "$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: exit $got, want $want"
    failures=$((failures + 1))
  fi
}
expect_xdg 'Read of the default list under a relative XDG folder' 2 "$(rel_input Read file_path ../outside-files-guard-dir/ystack/blocked-terms.txt)"

# A relative Glob pattern gets the same decision as the absolute one.
glob_input() {
  jq -cn --arg cwd "$1" --arg pattern "$2" '{tool_name: "Glob", cwd: $cwd, tool_input: {pattern: $pattern}}'
}
expect 'Glob with a relative pattern in the list folder' 2 "$(glob_input "$XDG_CONFIG_HOME" 'ystack/*.txt')"
expect 'Glob with an absolute pattern in the list folder' 2 "$(glob_input "$XDG_CONFIG_HOME" "$XDG_CONFIG_HOME/ystack/*.txt")"
expect 'Glob with a relative pattern that names the folder' 2 "$(glob_input "$XDG_CONFIG_HOME" 'ystack')"
expect 'Glob with a relative pattern with dots' 2 "$(glob_input "$tmp/work" '../xdg/ystack/*.txt')"
expect 'Glob with a relative pattern in a folder like the list folder' 0 "$(glob_input "$XDG_CONFIG_HOME" 'ystack-tools/*.txt')"
expect 'Glob with a relative pattern in another folder' 0 "$(glob_input "$XDG_CONFIG_HOME" 'other/*.txt')"
expect 'Glob with a relative pattern and a path' 2 "$(jq -cn --arg p "$XDG_CONFIG_HOME" '{tool_name: "Glob", tool_input: {path: $p, pattern: "ystack/*.txt"}}')"
expect 'Glob with a relative pattern that names a list file, path set, other cwd' 2 "$(jq -cn --arg p "$XDG_CONFIG_HOME" --arg cwd "$tmp/work" '{tool_name: "Glob", cwd: $cwd, tool_input: {path: $p, pattern: "ystack/blocked-te*"}}')"
expect 'Glob with a pattern that starts with a star' 0 "$(glob_input "$XDG_CONFIG_HOME" '*.txt')"
printf '%s' "$(glob_input "$tmp/work" '~/../xdg/ystack/*')" | "$hook" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo 'ok - Glob with a home pattern in the list folder'
else
  echo 'not ok - Glob with a home pattern in the list folder'
  failures=$((failures + 1))
fi

# A relative setting also counts from the tool folder.
expect_custom 'Read of a relative custom list from a folder outside the repo' 2 rel-fixture.txt "$(jq -cn --arg cwd "$tmp/work" '{tool_name: "Read", cwd: $cwd, tool_input: {file_path: "rel-fixture.txt"}}')"

# The real folder counts when the setting goes through a link.
ln -s "$tmp/xdg" "$tmp/xdglink"
expect_xdglink() {
  local name=$1 want=$2 input=$3 got
  XDG_CONFIG_HOME=$tmp/xdglink "$hook" > /dev/null 2>&1 <<< "$input"
  got=$?
  if [ "$got" -eq "$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: exit $got, want $want"
    failures=$((failures + 1))
  fi
}
expect_xdglink 'Bash that names the real folder of a linked setting' 2 "$(command_input "ls $tmp/xdg/ystack")"
expect_xdglink 'Bash that names the real folder of a linked setting, sibling' 0 "$(command_input "ls $tmp/xdg/ystack-tools")"

# Run the hook with a time limit. A hook that loops fails the case.
expect_timed() {
  local name=$1 want=$2 input=$3 pid i=0 got
  shift 3
  printf '%s' "$input" > "$tmp/timed-in"
  env "$@" "$hook" < "$tmp/timed-in" > /dev/null 2>&1 &
  pid=$!
  while kill -0 "$pid" 2> /dev/null && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$pid" 2> /dev/null; then
    kill -9 "$pid" 2> /dev/null
    wait "$pid" 2> /dev/null
    echo "not ok - $name: the hook did not stop"
    failures=$((failures + 1))
    return
  fi
  wait "$pid"
  got=$?
  if [ "$got" -eq "$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: exit $got, want $want"
    failures=$((failures + 1))
  fi
}
expect_timed 'Bash with a list file in the root folder' 0 "$(command_input 'git status')" YSTACK_BLOCKED_TERMS_FILE=/fixture.txt
expect_timed 'Bash that names a list file in the root folder' 2 "$(command_input 'cat /fixture.txt')" YSTACK_BLOCKED_TERMS_FILE=/fixture.txt
expect_timed 'Bash with other letter case and a sibling of a custom folder' 0 "$(command_input 'ls /EXAMPLE/XDG/YSTACK-tools')" XDG_CONFIG_HOME=/example/xdg
expect_timed 'Bash with other letter case that names the custom folder' 2 "$(command_input 'ls /EXAMPLE/XDG/YSTACK/')" XDG_CONFIG_HOME=/example/xdg
expect_timed 'Bash with other letter case and a later whole match' 2 "$(command_input 'ls /EXAMPLE/XDG/YSTACK-tools /Example/Xdg/Ystack')" XDG_CONFIG_HOME=/example/xdg

# The default folder in common spellings: a sibling passes, the folder itself does not.
expect 'Bash with a home sibling of the list folder' 0 "$(command_input 'ls ~/.config/ystack-tools')"
expect 'Bash with a variable sibling of the list folder' 0 "$(command_input 'ls ${XDG_CONFIG_HOME}/ystack-tools')"
expect 'Bash with a home list folder' 2 "$(command_input 'ls ~/.config/ystack')"
expect 'Bash with a home list folder and a slash' 2 "$(command_input 'ls ~/.config/ystack/')"
expect 'Bash with a variable list folder' 2 "$(command_input 'ls ${XDG_CONFIG_HOME}/ystack')"

# The run rule matches with case and allows settings only before the script.
expect 'Bash run with a variable setting and an upper case tail' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=fixture scripts/check.sh | HEAD')"
expect 'Bash run with a variable setting and a lower case tail' 0 "$(command_input 'YSTACK_BLOCKED_TERMS=fixture scripts/check.sh | head')"
expect 'Bash run with a setting-shaped argument' 2 "$(command_input 'scripts/check-public.sh message YSTACK_BLOCKED_TERMS=fixture')"
expect 'Bash run with a setting after another setting and an argument' 2 "$(command_input 'YSTACK_BLOCKED_TERMS_FILE=x scripts/check.sh YSTACK_BLOCKED_TERMS=y')"
expect 'Bash run with a script name in upper case' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=fixture SCRIPTS/CHECK.SH')"
expect 'Bash run with a command prefix in upper case' 2 "$(command_input 'YSTACK_BLOCKED_TERMS=fixture BASH scripts/check.sh')"

# A NUL byte in a Write changes the block without showing in the comparison.
nul_block=$(printf '%s\nalphabeta\n%s' "$begin" "$end")
printf '%s\n' "$nul_block" > "$codex"
nul_content=$(jq -cn --arg path "$codex" --arg content "$(printf '%s\nalphaNULbeta\n%s\n' "$begin" "$end")" \
  '{tool_name: "Write", tool_input: {file_path: $path, content: $content}}' | sed 's/NUL/\\u0000/')
expect 'Write that inserts a NUL byte into the block' 2 "$nul_content"
expect 'Write that keeps the block' 0 "$(write_input "$codex" "$(printf '%s\n' "$nul_block"; echo tail)")"
nul_edit=$(jq -cn --arg path "$codex" '{tool_name: "Edit", tool_input: {file_path: $path, old_string: "zzz", new_string: "aNULb"}}' | sed 's/NUL/\\u0000/')
expect 'Edit that inserts a NUL byte' 2 "$nul_edit"
# A file that holds a NUL byte inside the block cannot compare.
printf '%s\nalpha\000beta\n%s\n' "$begin" "$end" > "$codex"
expect 'Write to a file whose block holds a NUL byte' 2 "$(write_input "$codex" "$(printf '%s\nalphabeta\n%s\n' "$begin" "$end")")"
printf '%s\n' "$file_text" > "$codex"

# Input that jq reads only in part.
expect 'input with a trailing brace' 2 '{"tool_name":"Read","tool_input":{"file_path":"README.md"}} {'
expect 'input with trailing text' 2 '{"tool_name":"Read","tool_input":{"file_path":"README.md"}} x'
expect 'input with two values' 2 '{"tool_name":"Read","tool_input":{"file_path":"README.md"}} {"tool_name":"Read","tool_input":{"file_path":"README.md"}}'
expect 'input that is a string' 2 '"Read"'
expect 'input that is an empty list' 2 '[]'

# A jq that fails after it printed output blocks.
mkdir "$tmp/jqbin"
printf '#!/bin/sh\nprintf "Read\\001README.md\\001\\001\\001x"\nexit 1\n' > "$tmp/jqbin/jq"
chmod +x "$tmp/jqbin/jq"
printf '%s' "$(path_input Read file_path README.md)" | PATH="$tmp/jqbin:$PATH" "$hook" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo 'ok - jq fails after output'
else
  echo 'not ok - jq fails after output'
  failures=$((failures + 1))
fi

# A failed read of the current file blocks a Write.
mkdir "$tmp/fakebin"
printf '#!/bin/sh\nexit 1\n' > "$tmp/fakebin/cat"
chmod +x "$tmp/fakebin/cat"
printf '%s\n' "$file_text" > "$codex"
printf '%s' "$(write_input "$codex" 'example')" | PATH="$tmp/fakebin:$PATH" "$hook" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo 'ok - Write when the current file cannot be read'
else
  echo 'not ok - Write when the current file cannot be read'
  failures=$((failures + 1))
fi
printf '%s' "$(edit_input "$codex" 'after line' 'x')" | PATH="$tmp/fakebin:$PATH" "$hook" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo 'ok - Edit when the current file cannot be read'
else
  echo 'not ok - Edit when the current file cannot be read'
  failures=$((failures + 1))
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
