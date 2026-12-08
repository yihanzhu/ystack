#!/bin/bash
# Claude Code PreToolUse hook for the Agent tool. kit/install.sh installs it for
# every session on this machine. It holds the Codex rules for Claude:
#  - A codex:codex-rescue prompt starts with --model and --effort, once each.
#    Other flags, such as --write, may stand among them. Exit 2 blocks the call.
#  - A model or effort outside the routing table in kit/rules/codex.md needs
#    the owner's OK, because an owner's choice wins over the table. The hook asks.
#  - Each request tells the owner its model and effort in one line.
# Every other Agent call passes with no output.
#
#   codex-dispatch.sh          read the hook input on stdin
#   codex-dispatch.sh --table  print the models and efforts that the table holds
#
# It uses bash builtins and jq only.

export LC_ALL=C

case $0 in
  */*) rules=${0%/*}/../rules/codex.md ;;
  *) rules=../rules/codex.md ;;
esac

# Sets models and efforts to the words in backticks in the Model and Reasoning
# effort columns of the routing table, each word once. Fails when the table is
# missing or gives no model or no effort.
read_table() {
  local line in_table=false cells cell word
  models=' '
  efforts=' '
  [ -f "$rules" ] && [ -r "$rules" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    if ! $in_table; then
      [[ $line =~ ^\|\ *Work\ *\|\ *Model\ *\|\ *Reasoning\ effort\ *\|$ ]] && in_table=true
      continue
    fi
    [[ $line == \|* ]] || break
    [[ $line =~ ^[\ \|:-]+$ ]] && continue
    IFS='|' read -r -a cells <<< "$line"
    for cell in 2 3; do
      line=${cells[$cell]-}
      while [[ $line =~ \`([A-Za-z0-9._-]+)\` ]]; do
        word=${BASH_REMATCH[1]}
        line=${line#*"\`$word\`"}
        if [ "$cell" = 2 ]; then
          [[ $models == *" $word "* ]] || models="$models$word "
        else
          [[ $efforts == *" $word "* ]] || efforts="$efforts$word "
        fi
      done
    done
  done < "$rules"
  [ "$models" != ' ' ] && [ "$efforts" != ' ' ]
}

if [ "${1-}" = --table ]; then
  read_table || { echo "codex-dispatch: cannot read the routing table in $rules" >&2; exit 1; }
  echo "models:$models"
  echo "efforts:$efforts"
  exit 0
fi

block() {
  echo "Blocked by the kit's Codex check: $1" >&2
  exit 2
}

IFS= read -r -d '' input

if ! command -v jq > /dev/null; then
  [[ $input == *codex:codex-rescue* ]] && block "jq is missing, so the hook cannot read this Codex request."
  exit 0
fi
if ! agent=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // "" | strings' 2> /dev/null); then
  [[ $input == *codex:codex-rescue* ]] && block "the hook could not read its input."
  exit 0
fi
[ "$agent" = codex:codex-rescue ] || exit 0

# The first 40 words of the prompt, one per line. A word holds no white space.
words=()
while IFS= read -r word; do
  words+=("$word")
done < <(printf '%s' "$input" | jq -r '
  .tool_input.prompt // "" | strings | [splits("\\s+")] | map(select(length > 0)) | .[:40][]' 2> /dev/null)

read_table || block "it cannot read the routing table in $rules."
table="Take them from the routing table in kit/rules/codex.md: models${models% }; efforts${efforts% }."
usage="Start the prompt with --model MODEL --effort EFFORT. $table"

# The flags that lead the prompt. The first word that is no flag ends them.
model_count=0 effort_count=0 model='' effort='' i=0
while [ "$i" -lt "${#words[@]}" ]; do
  word=${words[$i]}
  case $word in
    --model=* | --effort=*) flag=${word%%=*} value=${word#*=} ;;
    --model | --effort)
      flag=$word value=${words[$((i + 1))]-}
      if [[ $value == --* ]]; then value=''; else i=$((i + 1)); fi
      ;;
    --*) flag='' ;;
    *) break ;;
  esac
  case $flag in
    --model) model_count=$((model_count + 1)) model=$value ;;
    --effort) effort_count=$((effort_count + 1)) effort=$value ;;
  esac
  i=$((i + 1))
done

[ "$model_count" -gt 0 ] && [ "$effort_count" -gt 0 ] ||
  block "a Codex request needs --model and --effort before its text. $usage"
[ "$model_count" -eq 1 ] && [ "$effort_count" -eq 1 ] ||
  block "give --model and --effort once each. $usage"
[ -n "$model" ] && [ -n "$effort" ] || block "--model and --effort each need a value. $usage"

off=''
[[ $models == *" $model "* ]] || off="the model $model"
if [[ $efforts != *" $effort "* ]]; then
  off="${off:+$off and }the effort $effort"
fi
if [ -n "$off" ]; then
  jq -n --arg why "Not in the routing table in kit/rules/codex.md: $off. Allow this only if the owner chose it." \
    --arg note "Codex request: $model, $effort effort, outside the routing table." -c '{
    systemMessage: $note,
    hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $why}
  }'
  exit 0
fi
jq -n -c --arg note "Sent to Codex: $model, $effort effort." '{systemMessage: $note}'
