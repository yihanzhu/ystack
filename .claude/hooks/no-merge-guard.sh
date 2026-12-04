#!/bin/bash
# PreToolUse guard for Bash, live in every Claude Code session opened in a
# ystack checkout. It blocks PR merges, pushes to main, and changes to rulesets,
# branch protection, the default branch, Actions secrets and variables, and
# repository settings. Exit 2 blocks the command. The session that wrote a PR
# never merges it; a reviewing session outside this repo merges approved PRs.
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
settings_cmd="gh${flags}[[:space:]]+(secret${flags}[[:space:]]+(set|delete|remove)|variable${flags}[[:space:]]+(set|delete|remove)|repo${flags}[[:space:]]+(edit|rename|archive|unarchive|delete))([^[:alnum:]_-]|\$)"

# One command: quoted strings, escaped characters, and other characters up to
# |, ; or &.
part_re="^(\"([^\"\\\\]|\\\\.)*\"|'[^']*'|\\\\.|[^|;&\"'\\\\])*"
# The PR number may be a word, a variable or a command substitution.
rest_merge="pulls/([^/[:space:]]+|\\\$\\([^)]*\\)|\`[^\`]*\`)/merge([^[:alnum:]_-]|\$)"
gate_path="/rulesets([^[:alnum:]_-]|\$)|branches/[^/[:space:]]+/(protection|rename([^[:alnum:]_.-]|\$))|default_branch"
# The repository itself (its settings), and the paths right under it that hold
# settings, secrets, variables or access. A path can end at a redirection.
settings_path="(^|[[:space:]/])repos/[^/[:space:]]+/[^/[:space:]?]+(/(actions/(secrets|variables|permissions)|environments|collaborators|hooks|keys|pages|autolinks|vulnerability-alerts|automated-security-fixes|private-vulnerability-reporting)([/?<>[:space:]]|\$)|/?([?<>[:space:]]|\$))"
# Grouped short flags count too, as in -iX or -if. The value ends at a space,
# a closing parenthesis, a backquote or a redirection.
method_re="(^|[[:space:]])(-[A-Za-z]*X|--method|--request)([[:space:]]+|=)?([^[:space:])\`<>]*)"
read_method="^[\"']?([Gg][Ee][Tt]|[Hh][Ee][Aa][Dd])[\"']?\$"
field_re="(^|[[:space:]])(-[A-Za-z]*[fF]|--field|--raw-field|--input)"
gh_api='gh[[:space:]]+api'
# gh reads the word after one of these options as its value, never as a method.
# Grouped short flags count too, as in -iH. A value can look like an option, so
# only a read method is skipped there: any other method still counts as a write.
value_opt="(^|[[:space:]])(-[A-Za-z]*[HqtpfF]|--header|--hostname|--input|--jq|--template|--preview|--cache|--field|--raw-field)\$"
# A redirection at the end of a text. Bash removes it before gh reads the words.
# A file descriptor number counts only as a word of its own: -t2>x keeps -t2.
redirection="(([[:space:]]|^)[0-9]+)?(<<[<-]?|&>>|&>|>>|>[|&]|<[&>]|[<>])[[:space:]]*[^[:space:]<>]*\$"
# A text that ends in a redirection operator, so the next word is a file name.
operator_end='[<>]$'
# The text up to the next quoted string, and that string, read from the left.
next_quote="^([^\"']*)(\"([^\"\\\\]|\\\\.)*\"|'[^']*')"

# Returns 0 when $1 asks for a write: a method that is not literally GET or
# HEAD, so "$M" counts, or gh api fields or an input file with no method, as gh
# then sends a POST.
is_write() {
  local rest=$1 has_method=false match flag value before
  while [[ $rest =~ $method_re ]]; do
    match=${BASH_REMATCH[0]}
    flag=${BASH_REMATCH[2]}
    value=${BASH_REMATCH[4]}
    before=${rest%%"$match"*}
    before=${before%"${before##*[![:space:]]}"}
    rest=${rest#*"$match"}
    [[ $value =~ $read_method ]] || return 0
    # In > -XGET, -XGET is a file name.
    [[ $before =~ $operator_end ]] && continue
    # In -t 2>/dev/null -XGET, -t still takes -XGET as its value.
    while [[ $before =~ $redirection ]]; do
      before=${before:0:${#before}-${#BASH_REMATCH[0]}}
      before=${before%"${before##*[![:space:]]}"}
    done
    [[ $before =~ $value_opt ]] && continue
    # In -tXGET, -t takes XGET as its value.
    [[ $flag == -*[HqtpfF]*X ]] && continue
    has_method=true
  done
  ! $has_method && [[ $1 =~ $gh_api ]] && [[ $1 =~ $field_re ]]
}

# Sets bare to $1 with each quoted string that holds a space replaced by _, and
# each other quoted string by its text, as bash passes it.
bare_words() {
  local rest=$1 q
  bare=''
  while [[ $rest =~ $next_quote ]]; do
    bare+=${BASH_REMATCH[1]}
    q=${BASH_REMATCH[2]}
    rest=${rest:${#BASH_REMATCH[0]}}
    if [[ $q == *[[:space:]]* ]]; then q=_; else q=${q:1:${#q}-2}; fi
    bare+=$q
  done
  bare+=$rest
}

check_part() {
  local part=$1 msg words bare
  [[ $part == *pulls/*/merge* ]] && [[ $part =~ $rest_merge ]] && block "$merge_msg"
  if [[ $part == *--default-branch* ]] && [[ $part =~ $repo_edit ]]; then
    block "$gate_msg"
  fi
  # Bash passes gh 'repo' delete to gh as gh repo delete, and bash -c "..." runs
  # the quoted text, so the settings checks read the part with no quotes. Text
  # that only quotes such a command, as in a PR title, is blocked too.
  words=${part//[\"\']/}
  [[ $words =~ $settings_cmd ]] && block "$settings_msg"
  if [[ $part =~ $gate_path ]]; then
    msg=$gate_msg
  elif [[ $words == *repos/* ]] && [[ $words =~ $settings_path ]]; then
    msg=$settings_msg
  else
    return 0
  fi
  # With the quotes gone, a field value such as 'body=-X GET' looks like a
  # method. With quoted text gone, bash -c "..." hides one. A write in either
  # reading blocks.
  is_write "$words" && block "$msg"
  bare_words "$part"
  is_write "$bare" && block "$msg"
  return 0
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
  # Redirections such as 2>&1 and >| are not command breaks.
  rest=${line//&>/>}
  rest=${rest//>&/>}
  rest=${rest//>|/>}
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
