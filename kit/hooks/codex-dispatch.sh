#!/bin/bash
# Claude Code PreToolUse hook for the Agent tool. kit/install.sh adds it to the
# user settings, so it runs in each Claude Code session on this machine unless
# hooks are off. It holds the Codex rules for Claude:
#  - A codex:codex-rescue prompt starts with --model and --effort, once each,
#    as plain lower-case names. Other flags, such as --write, may stand among
#    them. The first word that is no flag ends them. Exit 2 blocks the call.
#  - A model and effort that no row of the routing table in kit/rules/codex.md
#    holds need the owner's OK, because an owner's choice wins over the table.
#    The hook asks.
#  - Each request tells the owner its model and effort in one line.
# Every other Agent call passes with no output.
#
#   codex-dispatch.sh          read the hook input on stdin
#   codex-dispatch.sh --table  print the models, efforts and rows of the table
#
# It uses bash builtins and jq only, and writes no temp file.

export LC_ALL=C

case $0 in
  */*) rules=${0%/*}/../rules/codex.md ;;
  *) rules=../rules/codex.md ;;
esac

# Sets found to the words in backticks in $1, each followed by a space.
backticked() {
  local text=$1 word
  found=''
  while [[ $text =~ \`([A-Za-z0-9._-]+)\` ]]; do
    word=${BASH_REMATCH[1]}
    text=${text#*"\`$word\`"}
    found="$found$word "
  done
}

# Reads the routing table: the rows after the "| Work | Model | Reasoning effort |"
# header. A row may leave out its last pipe. Sets models and efforts to the words in backticks in those columns,
# and pairs to each MODEL/EFFORT that one row holds. Each list starts and ends
# with a space. Fails when the table is missing or holds no pair.
read_table() {
  local line in_table=false rest n cell model_cell effort_cell row_models row_efforts m e
  models=' ' efforts=' ' pairs=' '
  [ -f "$rules" ] && [ -r "$rules" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    if ! $in_table; then
      [[ $line =~ ^\|\ *Work\ *\|\ *Model\ *\|\ *Reasoning\ effort\ *\|?$ ]] && in_table=true
      continue
    fi
    [[ $line == \|* ]] || break
    [[ $line =~ ^[\ \|:-]+$ ]] && continue
    # A row may leave out its last pipe.
    [[ $line == *\| ]] || line="$line|"
    rest=${line#|} n=0 model_cell='' effort_cell=''
    while [[ $rest == *\|* ]]; do
      cell=${rest%%|*} rest=${rest#*|} n=$((n + 1))
      case $n in
        2) model_cell=$cell ;;
        3) effort_cell=$cell ;;
      esac
    done
    backticked "$model_cell"
    row_models=$found
    backticked "$effort_cell"
    row_efforts=$found
    # The words hold no white space and no glob character, so they split safely.
    for e in $row_efforts; do
      [[ $efforts == *" $e "* ]] || efforts="$efforts$e "
    done
    for m in $row_models; do
      [[ $models == *" $m "* ]] || models="$models$m "
      for e in $row_efforts; do
        [[ $pairs == *" $m/$e "* ]] || pairs="$pairs$m/$e "
      done
    done
  done < "$rules"
  [ "$pairs" != ' ' ]
}

if [ "${1-}" = --table ]; then
  read_table || { echo "codex-dispatch: cannot read the routing table in $rules" >&2; exit 1; }
  echo "models:$models"
  echo "efforts:$efforts"
  echo "pairs:$pairs"
  exit 0
fi

block() {
  echo "Blocked by the kit's Codex check: $1" >&2
  exit 2
}

IFS= read -r -d '' input

# Without jq, or with input that is not JSON, only the agent type field counts.
codex_field='"subagent_type"[[:space:]]*:[[:space:]]*"codex:codex-rescue"'
if ! command -v jq > /dev/null; then
  [[ $input =~ $codex_field ]] && block "jq is missing, so the hook cannot read this Codex request."
  exit 0
fi
if ! is_codex=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type == "codex:codex-rescue"' 2> /dev/null); then
  [[ $input =~ $codex_field ]] && block "the hook could not read its input."
  exit 0
fi
[ "$is_codex" = true ] || exit 0

# "cut" or "whole", then the first 200 words of the prompt, one per line. A word
# holds no white space. Only the first 8000 characters are split: the flags come
# first, and jq splits a long text slowly. When the cut leaves "-" as the last
# word, it is dropped: it can be the start of a flag. A word that starts with "--"
# counts as a flag anyway, and any other word as text, also when the cut splits it.
max_words=200 max_chars=8000
cut='' words=()
{
  IFS= read -r cut
  while IFS= read -r word; do
    words+=("$word")
  done
} < <(printf '%s' "$input" | jq -r --argjson n "$max_words" --argjson c "$max_chars" '
  .tool_input.prompt // "" | strings | (length > $c) as $cut
  | (if $cut then "cut" else "whole" end),
    ((if $cut then .[:$c] | sub("(?<!\\S)-\\z"; "") else . end) | [splits("\\s+")] | map(select(length > 0)) | .[:$n][])' 2> /dev/null)

read_table || block "it cannot read the routing table in $rules."
usage="Start the prompt with --model MODEL --effort EFFORT, from one row of the routing table in kit/rules/codex.md (MODEL/EFFORT):${pairs% }."

# The flags that lead the prompt.
model_count=0 effort_count=0 model='' effort='' i=0 ended=false
while [ "$i" -lt "${#words[@]}" ]; do
  word=${words[$i]}
  case $word in
    --model=* | --effort=*) flag=${word%%=*} value=${word#*=} ;;
    --model | --effort)
      flag=$word value=${words[$((i + 1))]-}
      if [[ $value == --* ]]; then value=''; else i=$((i + 1)); fi
      ;;
    --*) flag='' ;;
    *)
      ended=true
      break
      ;;
  esac
  case $flag in
    --model) model_count=$((model_count + 1)) model=$value ;;
    --effort) effort_count=$((effort_count + 1)) effort=$value ;;
  esac
  i=$((i + 1))
done

if ! $ended && { [ "${#words[@]}" -ge "$max_words" ] || [ "$cut" = cut ]; }; then
  block "the first $max_words words or $max_chars characters of the prompt hold only flags and their values. $usage"
fi
[ "$model_count" -gt 0 ] && [ "$effort_count" -gt 0 ] ||
  block "a Codex request needs --model and --effort before its text. $usage"
[ "$model_count" -eq 1 ] && [ "$effort_count" -eq 1 ] ||
  block "give --model and --effort once each. $usage"
[ -n "$model" ] && [ -n "$effort" ] || block "--model and --effort each need a value. $usage"
name='^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$'
[[ $model =~ $name ]] && [[ $effort =~ $name ]] ||
  block "--model $model --effort $effort: each value is a plain lower-case name. $usage"

if [[ $pairs != *" $model/$effort "* ]]; then
  off=''
  [[ $models == *" $model "* ]] || off="the model $model"
  if [[ $efforts != *" $effort "* ]]; then
    off="${off:+$off and }the effort $effort"
  fi
  [ -n "$off" ] || off="the model $model with $effort effort, which no row holds"
  jq -n -c --arg why "Not in the routing table in kit/rules/codex.md: $off. Allow this only if the owner chose it." \
    --arg note "Codex request: $model, $effort effort, outside the routing table." '{
    systemMessage: $note,
    hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $why}
  }' || block "the hook could not write its request to the owner."
  exit 0
fi
jq -n -c --arg note "Sent to Codex: $model, $effort effort." '{systemMessage: $note}' ||
  block "the hook could not write its note to the owner."
