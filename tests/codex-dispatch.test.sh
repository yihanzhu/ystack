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
  [ "$rc" -eq 0 ] && jq -e --arg w "$1" '.hookSpecificOutput.hookEventName == "PreToolUse"
    and .hookSpecificOutput.permissionDecision == "ask"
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

# A second reading of the table, with awk. For each row under the header it
# prints each MODEL/EFFORT pair from the words in backticks in the Model and
# Reasoning effort columns.
table_pairs() {
  awk -F'|' '
    function words(cell, out,   n) {
      n = 0
      while (match(cell, /`[A-Za-z0-9._-]+`/)) {
        out[++n] = substr(cell, RSTART + 1, RLENGTH - 2)
        cell = substr(cell, RSTART + RLENGTH)
      }
      return n
    }
    /^\| *Work *\| *Model *\| *Reasoning effort *\|?$/ { t = 1; next }
    t && !/^\|/ { exit }
    t && /^[ |:-]+$/ { next }
    t {
      nm = words($3, m); ne = words($4, e)
      for (i = 1; i <= nm; i++) for (j = 1; j <= ne; j++) print m[i] "/" e[j]
    }' "$root/kit/rules/codex.md" | awk '!seen[$0]++'
}
want_pairs=$(table_pairs | tr '\n' ' ')
"$hook" --table > "$scratch/out" 2> "$scratch/err"
name='the hook reads the same rows from the table as awk'
if [ -n "$want_pairs" ] && [ "$(sed -n 3p "$scratch/out")" = "pairs: $want_pairs" ]; then
  pass "$name"
else
  fail "$name"
fi
read -r -a pairs <<< "$want_pairs"
first_model=${pairs[0]%/*}
first_effort=${pairs[0]#*/}

input general-purpose "Review this change."
run
name='another agent passes with no output'
if silent; then pass "$name"; else fail "$name"; fi

input "codex:codex-rescue
" "Review this change."
run
name='an agent type that only starts with the Codex name passes with no output'
if silent; then pass "$name"; else fail "$name"; fi

printf '%s' '{"tool_name": "Agent", "tool_input": {"prompt": "x"}}' > "$scratch/in"
run
name='an Agent call with no agent type passes with no output'
if silent; then pass "$name"; else fail "$name"; fi

codex "--model $first_model --effort $first_effort Read-only review of the last commit."
name='a request with both flags first is sent, and the owner sees one line'
if sent "Sent to Codex: $first_model, $first_effort effort."; then pass "$name"; else fail "$name"; fi

all=true
for pair in "${pairs[@]}"; do
  codex "--model ${pair%/*} --effort ${pair#*/} Do the work."
  sent "Sent to Codex: ${pair%/*}, ${pair#*/} effort." || { all=false; echo "# failed: $pair"; }
done
name='every row of the table is sent'
if $all; then pass "$name"; else fail "$name"; fi

codex "--wait --effort=$first_effort --write
--model=$first_model	Fix the test."
name='the flags may come in any order, with = and other flags, across lines'
if sent "Sent to Codex: $first_model, $first_effort effort."; then pass "$name"; else fail "$name"; fi

codex "Review the last commit."
name='a request without the flags is blocked'
if blocked "needs --model and --effort before its text" && grep -q -F "$first_model" "$scratch/err"; then
  pass "$name"
else
  fail "$name"
fi

codex "Review the last commit. --model $first_model --effort $first_effort"
name='flags after the text are blocked'
if blocked "needs --model and --effort before its text"; then pass "$name"; else fail "$name"; fi

codex "--model $first_model Review the last commit."
name='a request with only --model is blocked'
if blocked "needs --model and --effort before its text"; then pass "$name"; else fail "$name"; fi

codex "--effort $first_effort Review the last commit."
name='a request with only --effort is blocked'
if blocked "needs --model and --effort before its text"; then pass "$name"; else fail "$name"; fi

codex "--model --effort $first_effort Review."
name='a --model with no value is blocked'
if blocked "each need a value"; then pass "$name"; else fail "$name"; fi

codex "--model= --effort $first_effort Review."
name='an empty --model= is blocked'
if blocked "each need a value"; then pass "$name"; else fail "$name"; fi

codex "--model $first_model --effort $first_effort --model $first_model Review."
name='a flag given twice is blocked'
if blocked "once each"; then pass "$name"; else fail "$name"; fi

codex ""
name='an empty prompt is blocked'
if blocked "needs --model and --effort"; then pass "$name"; else fail "$name"; fi

printf '%s' '{"tool_name": "Agent", "tool_input": {"subagent_type": "codex:codex-rescue", "prompt": 7}}' > "$scratch/in"
run
name='a prompt that is not text is blocked'
if blocked "needs --model and --effort"; then pass "$name"; else fail "$name"; fi

codex "--model gpt-0-test --effort $first_effort Review."
name='a model outside the table asks the owner'
if asked "the model gpt-0-test" && jq -e '.systemMessage | contains("outside the routing table")' "$scratch/out" > /dev/null; then
  pass "$name"
else
  fail "$name"
fi

codex "--model $first_model --effort minimal Review."
name='an effort outside the table asks the owner'
if asked "the effort minimal" && ! grep -q 'the model' "$scratch/out"; then pass "$name"; else fail "$name"; fi

codex "--model gpt-0-test --effort minimal Review."
name='a model and an effort outside the table are both named'
if asked "the model gpt-0-test and the effort minimal"; then pass "$name"; else fail "$name"; fi

# A model and an effort that the table holds, but in no one row.
cross=''
for m in $(printf '%s\n' "${pairs[@]%/*}" | sort -u); do
  for e in $(printf '%s\n' "${pairs[@]#*/}" | sort -u); do
    [[ " ${pairs[*]} " == *" $m/$e "* ]] || { cross="$m/$e"; break 2; }
  done
done
name='a model and an effort from different rows ask the owner'
if [ -z "$cross" ]; then
  pass "$name (skipped: every model has every effort)"
else
  codex "--model ${cross%/*} --effort ${cross#*/} Review."
  if asked "which no row holds"; then pass "$name"; else fail "$name"; fi
fi

codex "--model $first_model --effort $first_effort. Review."
name='a value with punctuation is blocked'
if blocked "plain lower-case name"; then pass "$name"; else fail "$name"; fi

codex "--model $first_model --effort High Review."
name='an upper-case value is blocked'
if blocked "plain lower-case name"; then pass "$name"; else fail "$name"; fi

codex "--model $first_model --effort $first_effort $(printf -- '--wait %.0s' $(seq 200)) --model gpt-0-test Review."
name='a prompt that starts with 200 flags is blocked'
if blocked "the first 200 words or 8000 characters of the prompt hold only flags"; then pass "$name"; else fail "$name"; fi

# jq builds the long prompt: one argument of 150 KB is too long for Linux.
jq -n --arg head "--model $first_model --effort $first_effort Review this diff: " \
  '{tool_name: "Agent", tool_input: {subagent_type: "codex:codex-rescue", prompt: ($head + ("word " * 30000))}}' \
  > "$scratch/in"
start=$SECONDS
run
name='a long prompt is checked fast'
if sent "Sent to Codex: $first_model, $first_effort effort." && [ $((SECONDS - start)) -le 2 ]; then
  pass "$name"
else
  fail "$name"
fi

# The first 8000 characters end in "high" of "higher", a value that the cut
# splits: the request is blocked, and not sent with "high".
flags="--model $first_model --effort "
jq -n --arg flags "$flags" --argjson pad $((7996 - ${#flags})) \
  '{tool_input: {subagent_type: "codex:codex-rescue", prompt: ((" " * $pad) + $flags + "higher Review.")}}' > "$scratch/in"
run
name='a flag value that the 8000-character cut splits blocks the request'
if blocked "or 8000 characters of the prompt hold only flags"; then pass "$name"; else fail "$name"; fi

# A long text with no spaces is one word, and the cut splits it.
jq -n --arg flags "--model $first_model --effort $first_effort " \
  '{tool_input: {subagent_type: "codex:codex-rescue", prompt: ($flags + ("请审阅以下内容。" * 1200))}}' > "$scratch/in"
run
name='a long text with no spaces is sent'
if sent "Sent to Codex: $first_model, $first_effort effort."; then pass "$name"; else fail "$name"; fi

# The flags fill the first 8000 characters, and a second --effort follows them.
# The cut leaves "-" or "--effort=lo" of it, which must not count as text.
flags="--model $first_model --effort $first_effort"
for left in '-' '--effort=lo'; do
  jq -n --arg flags "$flags" --argjson pad $((7999 - ${#left} - ${#flags})) \
    '{tool_input: {subagent_type: "codex:codex-rescue", prompt: ((" " * $pad) + $flags + " --effort=low Review.")}}' > "$scratch/in"
  run
  name="a flag that the 8000-character cut splits to \"$left\" blocks the request"
  if blocked "or 8000 characters of the prompt hold only flags"; then pass "$name"; else fail "$name"; fi
done

# A diff line that starts with "-" is text, also when the cut splits it.
jq -n --arg flags "--model $first_model --effort $first_effort " \
  '{tool_input: {subagent_type: "codex:codex-rescue", prompt: ($flags + "-{\"title\":\"" + ("a" * 7951) + "\"}\n+{}\nReview this diff.")}}' > "$scratch/in"
run
name='a long diff line that starts with "-" is sent'
if sent "Sent to Codex: $first_model, $first_effort effort."; then pass "$name"; else fail "$name"; fi

codex "--model gpt-0-test --effort minimal Review."
name='both names stay in the reason'
if asked "the model gpt-0-test and the effort minimal"; then pass "$name"; else fail "$name"; fi

printf '%s' '{"tool_input": {"subagent_type": "codex:codex-rescue", "prompt": ' > "$scratch/in"
run
name='input that is not JSON blocks a Codex request'
if blocked "could not read its input"; then pass "$name"; else fail "$name"; fi
printf '%s' '{"tool_input": {"subagent_type": "general-purpose", "prompt": "Find the codex:codex-rescue rules' > "$scratch/in"
run
name='input that is not JSON lets other calls pass, even when they name the Codex agent'
if silent; then pass "$name"; else fail "$name"; fi

input codex:codex-rescue "--model $first_model --effort $first_effort Review."
PATH=$scratch/no-tools run
name='without jq, a Codex request is blocked'
if blocked "jq is missing"; then pass "$name"; else fail "$name"; fi
input Explore "Locate the codex:codex-rescue rules."
PATH=$scratch/no-tools run
name='without jq, other calls pass, even when they name the Codex agent'
if silent; then pass "$name"; else fail "$name"; fi

mkdir -p "$scratch/bare/kit/hooks" "$scratch/copy/kit/hooks" "$scratch/copy/kit/rules"
cp "$hook" "$scratch/bare/kit/hooks/"
input codex:codex-rescue "--model $first_model --effort $first_effort Review."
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
awk '{ print } /^\| --- \| --- \| --- \|$/ {
  print "| Test work | `gpt-0-test` | `minimal` |"
  print "| Other test work | `gpt-0-other` | `minimal`"
}' \
  "$root/kit/rules/codex.md" > "$scratch/copy/kit/rules/codex.md"
input codex:codex-rescue "--model gpt-0-test --effort minimal Review."
run "$scratch/copy/kit/hooks/codex-dispatch.sh"
name='a row added to the table is sent'
if sent "Sent to Codex: gpt-0-test, minimal effort."; then pass "$name"; else fail "$name"; fi
input codex:codex-rescue "--model gpt-0-other --effort minimal Review."
run "$scratch/copy/kit/hooks/codex-dispatch.sh"
name='a row without its last pipe is read'
if sent "Sent to Codex: gpt-0-other, minimal effort."; then pass "$name"; else fail "$name"; fi

sed '/^|/s/|$//' "$root/kit/rules/codex.md" > "$scratch/copy/kit/rules/codex.md"
"$scratch/copy/kit/hooks/codex-dispatch.sh" --table > "$scratch/out" 2> "$scratch/err"
name='a table with no last pipes, header included, gives the same rows'
if [ "$(sed -n 3p "$scratch/out")" = "pairs: $want_pairs" ]; then pass "$name"; else fail "$name"; fi

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
