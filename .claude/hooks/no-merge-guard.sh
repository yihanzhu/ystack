#!/bin/bash
# PreToolUse guard for Bash, live in every Claude Code session opened in a
# ystack checkout. It blocks PR merges, pushes to main, and changes to rulesets,
# branch protection, the default branch, Actions secrets and variables, and
# repository settings. Exit 2 blocks the command. The
# session that wrote a PR never merges it; a reviewing session outside this repo
# merges approved PRs (AGENTS.md, "The owner's OK").
#
# It runs on every Bash call, so it uses bash tests and no subprocess after jq.

export LC_ALL=C

block() {
  echo "Blocked by ystack guard: $1" >&2
  exit 2
}

# read returns 0 only if the input holds a NUL byte, which valid JSON never does.
if IFS= read -r -d '' input || ! cmd=$(
  set -o pipefail
  printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null | tr -d '\000'
); then
  block "the hook could not read its input."
fi
[ -n "$cmd" ] || block "the hook got no command."

# Backslash line breaks are removed, as bash removes them.
joined=${cmd//$'\\\n'/}

guarded_words='push|[Mm]erge|graphql|rulesets|protection|default[-_]branch|secret|variable|repo'
[[ $joined =~ $guarded_words ]] || exit 0

merge_msg="no PR merges from a ystack session. The session that wrote a PR never merges it; a reviewing session outside this repo merges approved PRs."
gate_msg="no changes to rulesets, branch protection or the default branch from a ystack session."
settings_msg="no changes to Actions secrets or variables, or to repository settings, from a ystack session. The owner makes these changes."

graphql_merge='mergePullRequest|enablePullRequestAutoMerge'
graphql_gate='(create|update|delete)(RepositoryRuleset|BranchProtectionRule)'
graphql_settings='(update|archive|unarchive)Repository[[:space:]]*[(]'
[[ $joined =~ $graphql_merge ]] && block "$merge_msg"
if [[ $joined == *graphql* ]] && [[ $joined =~ $graphql_gate ]]; then
  block "$gate_msg"
fi
if [[ $joined == *graphql* ]] && [[ $joined == *mutation* ]] && [[ $joined =~ $graphql_settings ]]; then
  block "$settings_msg"
fi

# A flag with an optional value, as in `-R o/r`, `--repo=o/r` or `-C "a dir"`.
flags="([[:space:]]+-[^[:space:]]*([[:space:]]+(\"[^\"]*\"|'[^']*'|[^-[:space:]|;&\"'][^[:space:]|;&]*))?)*"
push_main="git${flags}[[:space:]]+push[^|;&]*[[:space:]:+\"'](refs/heads/)?main([^[:alnum:]_./:-]|\$)"
pr_merge="gh${flags}[[:space:]]+pr${flags}[[:space:]]+[\"']?merge([^[:alnum:]_-]|\$)"
repo_edit="gh${flags}[[:space:]]+repo${flags}[[:space:]]+edit([^[:alnum:]_-]|\$)"
# gh subcommands that only change settings. Reads such as gh secret list pass.
# It reads the command after quoted_words below, so a quoted word counts.
settings_cmd="gh${flags}[[:space:]]+(secret${flags}[[:space:]]+(set|delete|remove)|variable${flags}[[:space:]]+(set|delete|remove)|repo${flags}[[:space:]]+(edit|rename|archive|unarchive|delete))([^[:alnum:]_-]|\$)"
help_flag="(^|[[:space:]])(--help|-h)([[:space:]]|\$)"

# One command: quoted strings, escaped characters, and other characters up to
# |, ; or &.
part_re="^(\"([^\"\\\\]|\\\\.)*\"|'[^']*'|\\\\.|[^|;&\"'\\\\])*"
# The PR number may be a word, a variable or a command substitution.
rest_merge="pulls/([^/[:space:]]+|\\\$\\([^)]*\\)|\`[^\`]*\`)/merge([^[:alnum:]_-]|\$)"
gate_path="/rulesets([^[:alnum:]_-]|\$)|branches/[^/[:space:]]+/(protection|rename([^[:alnum:]_.-]|\$))|default_branch"
# The repository itself (its settings), and the paths right under it that hold
# settings, secrets, variables or access.
settings_path="(^|[[:space:]/])repos/[^/[:space:]]+/[^/[:space:]?]+(/(actions/(secrets|variables|permissions)|environments|collaborators|hooks|keys|pages|autolinks|vulnerability-alerts|automated-security-fixes|private-vulnerability-reporting)([/?[:space:]]|\$)|/?([?[:space:]]|\$))"
# A quoted string. Bash passes "repo" or 'repo' to gh as the word repo, so a
# quoted word counts as that word. Text with spaces, such as a PR title, a
# comment body or a jq filter, is never a path or a subcommand.
quoted_re="\"([^\"\\\\]|\\\\.)*\"|'[^']*'"
# Grouped short flags count too, as in -iX or -if. The value ends at a space,
# a closing parenthesis, a backquote or a redirection.
method_re="(^|[[:space:]])(-[A-Za-z]*X|--method|--request)([[:space:]]+|=)?([^[:space:])\`<>]*)"
read_method="^[\"']?([Gg][Ee][Tt]|[Hh][Ee][Aa][Dd])[\"']?\$"
field_re="(^|[[:space:]])(-[A-Za-z]*[fF]|--field|--raw-field|--input)"
gh_api='gh[[:space:]]+api'

# Sets words to part $1 with each quoted string replaced: a quoted word by the
# word, text with spaces by _. A variable, not output, so no subshell runs.
quoted_words() {
  local rest=$1 out='' q inner
  while [[ $rest =~ $quoted_re ]]; do
    q=${BASH_REMATCH[0]}
    inner=${q:1:${#q}-2}
    [[ $inner =~ [[:space:]] ]] && inner=_
    out+=${rest%%"$q"*}$inner
    rest=${rest#*"$q"}
  done
  words=$out$rest
}

check_part() {
  local part=$1 rest has_method=false msg words=
  [[ $part == *pulls/*/merge* ]] && [[ $part =~ $rest_merge ]] && block "$merge_msg"
  if [[ $part == *--default-branch* ]] && [[ $part =~ $repo_edit ]]; then
    block "$gate_msg"
  fi
  if [[ $part =~ $gate_path ]]; then
    msg=$gate_msg
  elif [[ $part == *gh* || $part == *repos/* ]]; then
    quoted_words "$part"
    if [[ $words =~ $settings_cmd ]] && ! [[ $words =~ $help_flag ]]; then
      block "$settings_msg"
    fi
    [[ $words == *repos/* ]] && [[ $words =~ $settings_path ]] || return 0
    msg=$settings_msg
    part=$words
  else
    return 0
  fi
  # A method that is not literally GET or HEAD counts as a write, so "$M" does.
  rest=$part
  while [[ $rest =~ $method_re ]]; do
    has_method=true
    [[ ${BASH_REMATCH[4]} =~ $read_method ]] || block "$msg"
    rest=${rest#*"${BASH_REMATCH[0]}"}
  done
  # gh api sends a POST when it has fields or an input file and no method.
  if ! $has_method && [[ $part =~ $gh_api ]] && [[ $part =~ $field_re ]]; then
    block "$msg"
  fi
}

# Split into lines in memory: a here-string needs a temporary file in bash 3.2,
# and a failed one would skip the loop.
set -f
IFS=$'\n'
# shellcheck disable=SC2206 # Splitting on line breaks is the point; set -f stops globbing.
lines=($joined)
IFS=$' \t\n'
set +f
for line in ${lines[@]+"${lines[@]}"}; do
  [[ $line =~ $guarded_words ]] || continue
  if [[ $line == *push* ]] && [[ $line =~ $push_main ]]; then
    block "no direct pushes to main. Push a branch and open a PR."
  fi
  if [[ $line == *merge* ]] && [[ $line =~ $pr_merge ]]; then
    block "$merge_msg"
  fi
  # Redirections such as 2>&1 are not command breaks.
  rest=${line//&>/>}
  rest=${rest//>&/>}
  rest=${rest//<&/<}
  while [ -n "$rest" ]; do
    [[ $rest =~ $part_re ]]
    part=${BASH_REMATCH[0]}
    check_part "$part"
    # Drop the part and the character that ended it.
    rest=${rest:$((${#part} + 1))}
  done
done
exit 0
