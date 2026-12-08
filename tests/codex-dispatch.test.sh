#!/bin/bash
# Checks kit/hooks/codex-dispatch.sh, the Claude Code hook for Codex requests.
set -u

root=$(git rev-parse --show-toplevel) || exit 1
hook=$root/kit/hooks/codex-dispatch.sh
scratch=$(mktemp -d) || exit 1
[ -n "$scratch" ] && [ -d "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
failures=0

pass() { echo "ok - $1"; }
fail() {
  echo "not ok - $1"
  sed 's/^/#   out: /' "$scratch/out" 2> /dev/null
  sed 's/^/#   err: /' "$scratch/err" 2> /dev/null
  failures=$((failures + 1))
}

# Writes the hook input for one Agent call to $scratch/in: $1 is the agent type,
# $2 the prompt.
input() {
  jq -n --arg t "$1" --arg p "$2" \
    '{hook_event_name: "PreToolUse", tool_name: "Agent", tool_input: {subagent_type: $t, description: "d", prompt: $p}}' \
    > "$scratch/in"
}
# Runs a hook ($hook unless $1 is given) on $scratch/in. Sets rc.
run() {
  "${1:-$hook}" < "$scratch/in" > "$scratch/out" 2> "$scratch/err"
  rc=$?
}
# Succeeds when the call passed with this note and no decision.
sent() {
  [ "$rc" -eq 0 ] && [ ! -s "$scratch/err" ] &&
    jq -e --arg n "$1" '.systemMessage == $n and .hookSpecificOutput == null' "$scratch/out" > /dev/null 2>&1
}
# Succeeds when the hook asked the owner, with $1 in the reason.
asked() {
  [ "$rc" -eq 0 ] && jq -e --arg w "$1" '.hookSpecificOutput.permissionDecision == "ask"
    and (.hookSpecificOutput.permissionDecisionReason | contains($w))' "$scratch/out" > /dev/null 2>&1
}
# Succeeds when the hook blocked the call with $1 in its message.
blocked() {
  [ "$rc" -eq 2 ] && [ ! -s "$scratch/out" ] && grep -q -F -- "$1" "$scratch/err"
}
silent() {
  [ "$rc" -eq 0 ] && [ ! -s "$scratch/out" ] && [ ! -s "$scratch/err" ]
}
codex() {
  input codex:codex-rescue "$1"
  run
}

# A second reading of the table, with awk: the words in backticks in the Model
# and Reasoning effort columns of the rows under the header.
table_words() {
  awk -F'|' -v col="$1" '
    /^\| *Work *\| *Model *\| *Reasoning effort *\|$/ { t = 1; next }
    t && !/^\|/ { exit }
    t && /^[ |:-]+$/ { next }
    t {
      cell = $col
      while (match(cell, /`[A-Za-z0-9._-]+`/)) {
        w = substr(cell, RSTART + 1, RLENGTH - 2)
        if (!(w in seen)) { seen[w] = 1; printf " %s", w }
        cell = substr(cell, RSTART + RLENGTH)
      }
    }' "$root/kit/rules/codex.md"
}
want_models=$(table_words 3)
want_efforts=$(table_words 4)
"$hook" --table > "$scratch/out" 2> "$scratch/err"
name='the hook reads the same models and efforts from the table as awk'
if [ -n "$want_models" ] && [ -n "$want_efforts" ] &&
  [ "$(sed -n 1p "$scratch/out")" = "models:$want_models " ] &&
  [ "$(sed -n 2p "$scratch/out")" = "efforts:$want_efforts " ]; then
  pass "$name"
else
  fail "$name"
fi
read -r -a models <<< "$want_models"
read -r -a efforts <<< "$want_efforts"

input general-purpose "Review this change."
run
name='another agent passes with no output'
if silent; then pass "$name"; else fail "$name"; fi

printf '%s' '{"tool_name": "Agent", "tool_input": {"prompt": "x"}}' > "$scratch/in"
run
name='an Agent call with no agent type passes with no output'
if silent; then pass "$name"; else fail "$name"; fi

codex "--model ${models[0]} --effort ${efforts[0]} Read-only review of the last commit."
name='a request with both flags first is sent, and the owner sees one line'
if sent "Sent to Codex: ${models[0]}, ${efforts[0]} effort."; then pass "$name"; else fail "$name"; fi

all=true
for m in "${models[@]}"; do
  for e in "${efforts[@]}"; do
    codex "--model $m --effort $e Do the work."
    sent "Sent to Codex: $m, $e effort." || { all=false; echo "# failed: $m $e"; }
  done
done
name='every model and effort in the table is sent'
if $all; then pass "$name"; else fail "$name"; fi

codex "--wait --effort=${efforts[0]} --write
--model=${models[0]}	Fix the test."
name='the flags may come in any order, with = and other flags, across lines'
if sent "Sent to Codex: ${models[0]}, ${efforts[0]} effort."; then pass "$name"; else fail "$name"; fi

codex "Review the last commit."
name='a request without the flags is blocked'
if blocked "needs --model and --effort before its text" && grep -q -F "${models[0]}" "$scratch/err"; then
  pass "$name"
else
  fail "$name"
fi

codex "Review the last commit. --model ${models[0]} --effort ${efforts[0]}"
name='flags after the text are blocked'
if blocked "needs --model and --effort before its text"; then pass "$name"; else fail "$name"; fi

codex "--model ${models[0]} Review the last commit."
name='a request with only --model is blocked'
if blocked "needs --model and --effort before its text"; then pass "$name"; else fail "$name"; fi

codex "--effort ${efforts[0]} Review the last commit."
name='a request with only --effort is blocked'
if blocked "needs --model and --effort before its text"; then pass "$name"; else fail "$name"; fi

codex "--model --effort ${efforts[0]} Review."
name='a --model with no value is blocked'
if blocked "each need a value"; then pass "$name"; else fail "$name"; fi

codex "--model= --effort ${efforts[0]} Review."
name='an empty --model= is blocked'
if blocked "each need a value"; then pass "$name"; else fail "$name"; fi

codex "--model ${models[0]} --effort ${efforts[0]} --model ${models[0]} Review."
name='a flag given twice is blocked'
if blocked "once each"; then pass "$name"; else fail "$name"; fi

codex ""
name='an empty prompt is blocked'
if blocked "needs --model and --effort"; then pass "$name"; else fail "$name"; fi

printf '%s' '{"tool_name": "Agent", "tool_input": {"subagent_type": "codex:codex-rescue", "prompt": 7}}' > "$scratch/in"
run
name='a prompt that is not text is blocked'
if blocked "needs --model and --effort"; then pass "$name"; else fail "$name"; fi

codex "--model gpt-0-test --effort ${efforts[0]} Review."
name='a model outside the table asks the owner'
if asked "the model gpt-0-test" && jq -e '.systemMessage | contains("outside the routing table")' "$scratch/out" > /dev/null; then
  pass "$name"
else
  fail "$name"
fi

codex "--model ${models[0]} --effort minimal Review."
name='an effort outside the table asks the owner'
if asked "the effort minimal" && ! grep -q 'the model' "$scratch/out"; then pass "$name"; else fail "$name"; fi

codex "--model gpt-0-test --effort minimal Review."
name='a model and an effort outside the table are both named'
if asked "the model gpt-0-test and the effort minimal"; then pass "$name"; else fail "$name"; fi

printf '%s' '{"tool_input": {"subagent_type": "codex:codex-rescue", "prompt": ' > "$scratch/in"
run
name='input that is not JSON blocks a Codex request'
if blocked "could not read its input"; then pass "$name"; else fail "$name"; fi
printf '%s' '{"tool_input": {"subagent_type": "general-purpose", "prompt": ' > "$scratch/in"
run
name='input that is not JSON lets other calls pass'
if silent; then pass "$name"; else fail "$name"; fi

input codex:codex-rescue "--model ${models[0]} --effort ${efforts[0]} Review."
PATH=$scratch/no-tools run
name='without jq, a Codex request is blocked'
if blocked "jq is missing"; then pass "$name"; else fail "$name"; fi
input general-purpose "Review."
PATH=$scratch/no-tools run
name='without jq, other calls pass'
if silent; then pass "$name"; else fail "$name"; fi

mkdir -p "$scratch/bare/kit/hooks" "$scratch/copy/kit/hooks" "$scratch/copy/kit/rules"
cp "$hook" "$scratch/bare/kit/hooks/"
input codex:codex-rescue "--model ${models[0]} --effort ${efforts[0]} Review."
run "$scratch/bare/kit/hooks/codex-dispatch.sh"
name='without the table, a Codex request is blocked'
if blocked "cannot read the routing table"; then pass "$name"; else fail "$name"; fi
input general-purpose "Review."
run "$scratch/bare/kit/hooks/codex-dispatch.sh"
name='without the table, other calls pass'
if silent; then pass "$name"; else fail "$name"; fi
name='--table fails without the table'
if ! "$scratch/bare/kit/hooks/codex-dispatch.sh" --table > /dev/null 2>&1; then pass "$name"; else fail "$name"; fi

cp "$hook" "$scratch/copy/kit/hooks/"
awk '{ print } /^\| --- \| --- \| --- \|$/ { print "| Test work | `gpt-0-test` | `minimal` |" }' \
  "$root/kit/rules/codex.md" > "$scratch/copy/kit/rules/codex.md"
input codex:codex-rescue "--model gpt-0-test --effort minimal Review."
run "$scratch/copy/kit/hooks/codex-dispatch.sh"
name='a row added to the table is sent'
if sent "Sent to Codex: gpt-0-test, minimal effort."; then pass "$name"; else fail "$name"; fi

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
