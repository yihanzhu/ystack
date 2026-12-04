#!/bin/bash
# PreToolUse guard for Bash, Read, Grep, Glob, Edit, MultiEdit, Write and
# NotebookEdit, live in every Claude Code session opened in a ystack checkout.
# It guards two kinds of files outside the repo. Exit 2 blocks the call.
#
# 1. The term list that scripts/check-public.sh reads. Nothing prints or pastes
#    it, and nothing edits it.
# 2. The installed kit copies that kit/install.sh writes: the kit block in
#    ~/.claude/CLAUDE.md and ~/.codex/AGENTS.md, the kit skill links, and the
#    parked yshifu command. Change the kit in the repo and run kit/install.sh.
#
# It runs on every call of these tools, so it uses bash tests and one jq call.
# The Bash check reads command text. It stops plain mistakes. It cannot stop a
# command that builds a path at run time.

export LC_ALL=C
# Names compare without case, as the default macOS file system does.
shopt -s nocasematch

block() {
  echo "Blocked by ystack guard: $1" >&2
  exit 2
}

terms_msg="the term list is never printed or pasted, and nothing edits it. scripts/check-public.sh reads it."
kit_msg="installed kit copies are never edited here. Change the kit in the repo and run kit/install.sh."

# read returns 0 only if the input holds a NUL byte, which valid JSON never does.
# The fields join with a control character that jq rejects inside the first
# three fields. The command is last, so it may hold anything. jq reads the whole
# input as one value (-s), so trailing text or a second value is an error. A jq
# failure blocks.
IFS= read -r -d '' input && block "the hook could not read its input."
out=$(printf '%s' "$input" | jq -j -s '
  def chk: if test("\u0001") then error("separator") else . end;
  if length == 1 then .[0] else error("one value") end |
  [ (.tool_name // ""),
    ((.tool_input.file_path // .tool_input.notebook_path // .tool_input.path // "") | chk),
    ((.tool_input.pattern // "") | chk),
    ((.cwd // "") | chk),
    ((.tool_input.command // "") + "x") ] | join("\u0001")' 2>/dev/null) ||
  block "the hook could not read its input."
tool=${out%%$'\001'*}
rest=${out#*$'\001'}
path=${rest%%$'\001'*}
rest=${rest#*$'\001'}
pattern=${rest%%$'\001'*}
rest=${rest#*$'\001'}
cwd=${rest%%$'\001'*}
cmd=${rest#*$'\001'}
cmd=${cmd%x}

[ -n "$tool" ] || block "the hook could not read its input."
[ -n "${HOME:-}" ] || block "HOME is not set."
cwd_base=${cwd:-$PWD}

default_list=${XDG_CONFIG_HOME:-$HOME/.config}/ystack/blocked-terms.txt
list_file=${YSTACK_BLOCKED_TERMS_FILE:-}

# Sets canon_out to the real path of $1. It resolves ~, $HOME, relative paths
# (against $2, or against the tool folder), dots and every link, also a link to
# a missing file. It sets kit_link to 1 when the path goes through a kit skill
# link, before that link is followed.
# shellcheck disable=SC2016,SC2088 # A path may hold a literal ~ or $HOME: the agent's text is not expanded.
canon() {
  local rem=$1 res='' comp target cand hops=0
  kit_link=0
  case $rem in
    '~') rem=$HOME ;;
    '~/'*) rem=$HOME/${rem#'~/'} ;;
    '$HOME') rem=$HOME ;;
    '$HOME/'*) rem=$HOME/${rem#'$HOME/'} ;;
    '${HOME}') rem=$HOME ;;
    '${HOME}/'*) rem=$HOME/${rem#'${HOME}/'} ;;
  esac
  case $rem in
    /*) ;;
    *) rem=${2:-$cwd_base}/$rem ;;
  esac
  while [ -n "$rem" ]; do
    comp=${rem%%/*}
    if [ "$comp" = "$rem" ]; then rem=''; else rem=${rem#*/}; fi
    case $comp in
      '' | .) continue ;;
      ..) res=${res%/*}; continue ;;
    esac
    cand=$res/$comp
    if [ -L "$cand" ] && [ "$hops" -lt 40 ]; then
      hops=$((hops + 1))
      target=$(readlink "$cand")
      if [ -n "${skills_a:-}" ] && { [[ $res == "$skills_a" ]] || [[ $res == "$skills_b" ]]; } &&
        { [[ $target == */kit/skills/"$comp" ]] || [[ $target == */kit/skills/"$comp"/ ]]; }; then
        kit_link=1
      fi
      case $target in
        /*) res=''; rem=$target/$rem ;;
        *) rem=$target/$rem ;;
      esac
      continue
    fi
    res=$cand
  done
  canon_out=${res:-/}
}

# root_dir is the real path of this checkout. scripts/check-public.sh changes to
# the repo root before it reads a relative term list setting.
hook_file=${BASH_SOURCE[0]}
case $hook_file in
  /*) ;;
  *) hook_file=$PWD/$hook_file ;;
esac
canon "$hook_file/../../.."
root_dir=$canon_out

# Succeeds when path $1 is under the folder $2, or is that folder.
inside() {
  [[ $1 == "$2" ]] || [[ $2 == / ]] || [[ $1 == "$2"/* ]]
}

# Sets git_root to the nearest folder at or above the tool folder that holds
# .git. It stays empty when there is none. check-public.sh changes to the Git
# root of its working folder before it reads a relative term list setting.
git_root=''
find_git_root() {
  local d
  canon "$cwd_base" /
  d=$canon_out
  [ "$d" = / ] && d=''
  while :; do
    if [ -e "$d/.git" ]; then git_root=${d:-/}; return; fi
    [ -n "$d" ] || return
    d=${d%/*}
  done
}

# Sets term_paths to the real paths the term list needs shielded: each list
# file and its folder, by the given name and by the real name. A relative name
# counts from the Git root of the tool folder, from this checkout and from the
# tool folder. The Git root may be another checkout than this one.
# A list file that starts with ~ has two readings. A shell expands the ~. The
# check script does not expand it, so it reads a folder named ~ below the base.
# Both readings count.
term_paths=()
shield_terms() {
  local f base g
  term_paths=()
  find_git_root
  for f in "$default_list" "$list_file"; do
    [ -n "$f" ] || continue
    for base in "$root_dir" "$cwd_base" "$git_root"; do
      [ -n "$base" ] || continue
      canon "$f" "$base"
      term_paths+=("$canon_out" "${canon_out%/*}")
      canon "${f%/*}" "$base"
      term_paths+=("$canon_out")
      case $f in
        '~'*)
          g=./$f
          canon "$g" "$base"
          term_paths+=("$canon_out" "${canon_out%/*}")
          canon "${g%/*}" "$base"
          term_paths+=("$canon_out")
          ;;
      esac
    done
  done
}

# The term list file and its folder are the shielded targets for every tool.
# Grep also reads every file below its path, so a parent folder counts too.
check_terms_path() {
  local p=$1 t
  shield_terms
  for t in "${term_paths[@]}"; do
    [ -n "$t" ] || t=/
    [[ $p == "$t" ]] && block "$terms_msg"
    if [[ $tool == Grep ]] && inside "$t" "$p"; then
      block "$terms_msg"
    fi
  done
}

# Succeeds when the text $1 holds the name $2 as a whole path part. A longer
# name that only starts with $2 does not count. An empty name never matches.
# Both texts go to lower case first, because the prefix removal below compares
# with case. Each pass removes the name, so the loop always ends.
names_part() {
  local s=$1 n=$2 rest
  [ -n "$n" ] || return 1
  [[ $s == *"$n"* ]] || return 1
  s=$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')
  n=$(printf '%s' "$n" | tr '[:upper:]' '[:lower:]')
  while [[ $s == *"$n"* ]]; do
    rest=${s#*"$n"}
    case $rest in
      '' | [!a-z0-9_.-]*) return 0 ;;
    esac
    s=$rest
  done
  return 1
}

# Succeeds when the text names the term list or its variables or its folder.
names_terms() {
  local s=$1 f
  local re='blocked-terms|YSTACK_BLOCKED_TERMS|(\.config|XDG_CONFIG_HOME[}]?)/ystack($|[^A-Za-z0-9_.-])'
  [[ $s =~ $re ]] && return 0
  shield_terms
  for f in "$default_list" "$list_file"; do
    [ -n "$f" ] || continue
    names_part "$s" "${f%/*}" && return 0
  done
  for f in "${term_paths[@]}"; do
    [ -n "$f" ] && [ "$f" != / ] || continue
    names_part "$s" "$f" && return 0
  done
  return 1
}

# Succeeds when the command only runs scripts/check-public.sh, scripts/check.sh
# or a tests/*.test.sh file of THIS checkout. It may start with cd to a plain
# path, it may set the two term variables, and it may end with 2>&1 and one
# tail or head. No other shell syntax passes: no quotes, $, ;, &, |, backquotes
# or line breaks. The script path, with the cd target and every link resolved,
# must be a script of this checkout: a script of another checkout fails.
# Command names and variable names match with case. It sets only_rest to the
# text that the leading cd and variable settings do not cover.
only_runs() {
  local safe='[A-Za-z0-9_./:=@%+,-]'
  local cd_part="(cd[ ]+(${safe}+)[ ]+&&[ ]+)?"
  local assign="((YSTACK_BLOCKED_TERMS(_FILE)?=${safe}*[ ]+)*)"
  local script="((bash|sh)[ ]+)?((${safe}*/)?(scripts/(check-public|check)\\.sh|tests/[A-Za-z0-9_.-]+\\.test\\.sh))"
  local tail_part="([ ]+${safe}+)*([ ]+2>&1)?([ ]*\\|[ ]*(tail|head)([ ]+-n?[ ]*[0-9]+)?)?"
  local re="^[ ]*${cd_part}${assign}(${script}${tail_part})[ ]*\$"
  local base=$cwd_base scr ok=1
  shopt -u nocasematch
  [[ $1 =~ $re ]] || { shopt -s nocasematch; return 1; }
  only_rest=${BASH_REMATCH[1]}${BASH_REMATCH[6]}
  scr=${BASH_REMATCH[9]}
  if [ -n "${BASH_REMATCH[2]}" ]; then
    canon "${BASH_REMATCH[2]}"
    base=$canon_out
  fi
  canon "$scr" "$base"
  scr=$canon_out
  case $scr in
    "$root_dir"/scripts/check.sh | "$root_dir"/scripts/check-public.sh) ok=0 ;;
    "$root_dir"/tests/*.test.sh) [[ ${scr#"$root_dir"/tests/} == */* ]] || ok=0 ;;
  esac
  shopt -s nocasematch
  return "$ok"
}

check_bash() {
  local text=${cmd//$'\\\n'/}
  names_terms "$text" || return 0
  # The variable settings before the script may name the list. The rest may not.
  if only_runs "$text"; then
    names_terms "$only_rest" || return 0
  fi
  block "$terms_msg"
}

# Finds the kit block in the text $1. It sets blk_status to none (no marker
# line), ok (one begin line then one end line) or bad (anything else). For ok
# it sets blk_text to the block, from the begin line to the end line.
begin_line='<!-- ystack kit: begin (kit/install.sh writes this block; change the kit, not this) -->'
end_line='<!-- ystack kit: end -->'
extract_block() {
  local rest=$1 line off=0 begins=0 ends=0 others=0 order='' start=0 stop=0 plain
  while [ -n "$rest" ]; do
    line=${rest%%$'\n'*}
    if [ "$line" = "$rest" ]; then rest=''; else rest=${rest#*$'\n'}; fi
    plain=${line%$'\r'}
    if [ "$plain" = "$begin_line" ]; then
      begins=$((begins + 1)); order=${order}b; start=$off
    elif [ "$plain" = "$end_line" ]; then
      ends=$((ends + 1)); order=${order}e; stop=$((off + ${#line}))
    elif [[ $line == *'ystack kit:'* ]]; then
      others=$((others + 1))
    fi
    off=$((off + ${#line} + 1))
  done
  blk_text=''
  if [ "$begins$ends$others" = 000 ]; then
    blk_status=none
  elif [ "$order" = be ] && [ "$begins$ends$others" = 110 ]; then
    blk_status=ok
    blk_text=${1:start:stop-start}
  else
    blk_status=bad
  fi
}

# Reads file $1 exactly, with its final line break, into file_text.
read_exact() {
  file_text=''
  [ -e "$1" ] || return 0
  [ -f "$1" ] && [ -r "$1" ] || block "the hook could not read $1."
  file_text=$(cat -- "$1" && printf x) || block "the hook could not read $1."
  file_text=${file_text%x}
  # Command substitution drops NUL bytes. A file that holds one cannot compare.
  [ "$(wc -c < "$1" | tr -d ' ')" = "${#file_text}" ] || block "$1 holds a NUL byte, so the hook cannot compare it."
}

# Blocks a Write that changes the kit block of file $1. The file must have the
# block now, the new content must hold a good block, and the two must match.
# A new file, a file with no block and content with no block all fail.
check_write() {
  local file=$1 content cur_status cur_text
  content=$(printf '%s' "$input" | jq -j '
    (.tool_input.content // "") | if explode | any(. == 0) then error("nul") else . + "x" end') ||
    block "the hook could not read its input, or the content holds a NUL byte."
  content=${content%x}
  read_exact "$file"
  extract_block "$file_text"
  cur_status=$blk_status
  cur_text=$blk_text
  extract_block "$content"
  [ "$cur_status" = ok ] && [ "$blk_status" = ok ] && [ "$cur_text" = "$blk_text" ] && return 0
  block "$kit_msg"
}

# Blocks an Edit or MultiEdit that touches the kit block of file $1. It also
# applies every edit in memory, so an edit that only builds a marker out of
# the text around it fails too.
check_edit() {
  local file=$1 edits one old new all last cur_status cur_text sim res left
  local sep2=$'\002' sep3=$'\003'
  edits=$(printf '%s' "$input" | jq -j '
    def chk: if test("[\u0002\u0003]") or (explode | any(. == 0)) then error("separator") else . end;
    ((if .tool_input.edits then .tool_input.edits else [.tool_input] end)
     | map([ ((.old_string // "") | chk), ((.new_string // "") | chk),
             ((.replace_all // false) | tostring) ] | join("\u0002"))
     | join("\u0003")) + "x"') || block "the hook could not read its input."
  edits=${edits%x}
  read_exact "$file"
  extract_block "$file_text"
  cur_status=$blk_status
  cur_text=$blk_text
  [ "$cur_status" = bad ] && block "$kit_msg"
  sim=$file_text
  # The text below compares exactly, with case.
  shopt -u nocasematch
  last=0
  while [ "$last" = 0 ]; do
    one=${edits%%"$sep3"*}
    if [ "$one" = "$edits" ]; then last=1; else edits=${edits#*"$sep3"}; fi
    old=${one%%"$sep2"*}
    one=${one#*"$sep2"}
    new=${one%%"$sep2"*}
    all=${one#*"$sep2"}
    if [[ $old == *'ystack kit:'* ]] || [[ $new == *'ystack kit:'* ]]; then
      block "$kit_msg"
    fi
    [ -n "$old" ] || continue
    if [ "$cur_status" = ok ] && [[ $cur_text == *"$old"* ]]; then
      block "$kit_msg"
    fi
    if [[ $sim == *"$old"* ]]; then
      if [ "$all" = true ]; then
        res=''
        left=$sim
        while [[ $left == *"$old"* ]]; do
          res=$res${left%%"$old"*}$new
          left=${left#*"$old"}
        done
        sim=$res$left
      else
        res=${sim%%"$old"*}
        sim=$res$new${sim#*"$old"}
      fi
    fi
  done
  extract_block "$sim"
  [ "$blk_status|$blk_text" = "$cur_status|$cur_text" ] && return 0
  block "$kit_msg"
}

# Blocks the edit tools on installed kit copies.
check_kit() {
  local p=$1 name
  canon "$HOME/.claude/skills"
  skills_a=$canon_out
  canon "$HOME/.agents/skills"
  skills_b=$canon_out
  canon "$path"
  p=$canon_out
  [ "$kit_link" = 1 ] && block "$kit_msg"
  canon "$HOME/.claude/commands"
  for name in yshifu.md yshifu.md.bak; do
    [[ $p == "${canon_out%/}/$name" ]] && block "$kit_msg"
  done
  canon "$HOME/.claude/CLAUDE.md"
  claude_file=$canon_out
  canon "$HOME/.codex/AGENTS.md"
  codex_file=$canon_out
  if [[ $p == "$claude_file" ]] || [[ $p == "$codex_file" ]]; then
    case $tool in
      Write) check_write "$p" ;;
      Edit | MultiEdit) check_edit "$p" ;;
      *) block "$kit_msg" ;;
    esac
  fi
}

case $tool in
  Bash)
    check_bash
    exit 0
    ;;
  Read | Grep | Glob | Edit | MultiEdit | Write | NotebookEdit) ;;
  *) exit 0 ;;
esac

# Grep and Glob search the working folder when they get no path.
if [ -z "$path" ]; then
  case $tool in
    Grep | Glob) path=$cwd_base ;;
    *) exit 0 ;;
  esac
fi

canon "$path"
path_real=$canon_out
check_terms_path "$path_real"

if [[ $tool == Glob ]]; then
  # A pattern may name the folder, or a file in it, without a path.
  [[ $pattern == *blocked-terms* ]] && block "$terms_msg"
  lit=${pattern%%[*?[{]*}
  lit=${lit%/}
  # A relative pattern counts from the search folder, as Glob does.
  if [ -n "$lit" ]; then
    canon "$lit" "$path_real"
    check_terms_path "$canon_out"
    if [[ $lit == */* ]]; then
      canon "${lit%/*}" "$path_real"
      check_terms_path "$canon_out"
    fi
  fi
fi

case $tool in
  Edit | MultiEdit | Write | NotebookEdit) check_kit "$path" ;;
esac
exit 0
