#!/bin/bash
# Checks scripts/check-public.sh against a scratch repository with fake terms.
# Needs the pinned gitleaks: run scripts/get-gitleaks.sh first.
set -u
export LC_ALL=C

check="$(git rev-parse --show-toplevel)/scripts/check-public.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
repo=$scratch/repo
failures=0

fake_terms=$'# fake terms for this test\nZebraquill\nmoonfjord'
# A fixed read first: with SIGPIPE ignored, as on CI runners, BSD tr never stops
# reading an endless input after head exits.
fake_token="ghp_$(head -c 1024 /dev/urandom | tr -dc 'A-Za-z0-9' | head -c 36)"
fake_password=$(head -c 1024 /dev/urandom | tr -dc 'A-Za-z0-9' | head -c 20)
printf '%s\n' zebraquill moonfjord "$fake_token" "$fake_password" config.txt notes.txt \
  > "$scratch/must-not-show"

# Runs check-public.sh in the scratch repo as CI would. $1 name, $2 wanted exit,
# $3 text the output must hold ("" for none), then the check's arguments.
expect() {
  local name=$1 want=$2 needle=$3 out got
  shift 3
  out=$(cd "$repo" && GITHUB_ACTIONS=true "$check" "$@" 2>&1)
  got=$?
  if [ "$got" -ne "$want" ]; then
    echo "not ok - $name: exit $got, want $want"
    printf '%s\n' "$out" | grep -v -i -F -f "$scratch/must-not-show" | sed 's/^/#   /'
    failures=$((failures + 1))
  elif printf '%s\n' "$out" | grep -q -i -F -f "$scratch/must-not-show"; then
    echo "not ok - $name: the output shows a term or the token"
    failures=$((failures + 1))
  elif [ -n "$needle" ] && ! printf '%s\n' "$out" | grep -q -F -- "$needle"; then
    echo "not ok - $name: the output lacks '$needle'"
    printf '%s\n' "$out" | sed 's/^/#   /'
    failures=$((failures + 1))
  else
    echo "ok - $name"
  fi
}

commit_all() {
  git -C "$repo" add -A
  git -C "$repo" -c core.hooksPath=/dev/null commit -q --allow-empty -m "$1"
}

tip() {
  git -C "$repo" rev-parse HEAD
}

git init -q "$repo"
git -C "$repo" config user.name test
git -C "$repo" config user.email test@example.invalid
printf 'plain text\n' > "$repo/readme.txt"
commit_all 'first commit'
base=$(tip)

export YSTACK_BLOCKED_TERMS_FILE="$scratch/no-such-file"
unset YSTACK_BLOCKED_TERMS
expect 'missing term list' 2 'no term list' tree
YSTACK_BLOCKED_TERMS='' expect 'empty term list' 2 'is empty' tree
YSTACK_BLOCKED_TERMS=$'ab\nmoonfjord' expect 'too-short term' 2 'term 1 is shorter' tree
printf '%s\n' "$fake_terms" > "$scratch/terms.txt"
YSTACK_BLOCKED_TERMS_FILE="$scratch/terms.txt" expect 'term list from a file' 0 'tree clean' tree

export YSTACK_BLOCKED_TERMS="$fake_terms"
expect 'clean tree' 0 'tree clean' tree
expect 'clean index' 0 'staged clean' staged
expect 'clean range' 0 'range clean' range "$base" HEAD

printf 'one\nNotes about ZEBRAQUILL here\n' > "$repo/notes.txt"
commit_all 'add notes'
expect 'term in a file, other case' 1 "of 'git ls-tree -r HEAD', line 2" tree
expect 'term added in a commit' 1 ', line 2' range "$base" HEAD
git -C "$repo" rm -q notes.txt
commit_all 'remove notes'
expect 'term removed again: tree' 0 'tree clean' tree
expect 'term in history' 1 'adds or removes a blocked term' history
notes_commit=$(git -C "$repo" rev-parse HEAD~1)
main_tip=$(tip)
git -C "$repo" checkout -q -b side "$notes_commit"
commit_all 'side work that still holds the old notes'
expect 'old content put back into the tree' 1 "of 'git ls-tree -r" range "$main_tip" HEAD
git -C "$repo" rm -q notes.txt
commit_all 'side work removes the old notes'
expect 'old content only in an earlier commit' 0 'range clean' range "$main_tip" HEAD
git -C "$repo" checkout -q -
expect 'term in an earlier commit of the range' 1 "of 'git diff-tree -r -m --root" range "$base" HEAD
base=$(tip)

mkdir -p "$repo/moonfjord-docs"
: > "$repo/moonfjord-docs/empty.txt"
git -C "$repo" add -A
expect 'term in a staged path' 1 "of 'git ls-files -s'" staged
commit_all 'add an empty file with a blocked path'
git -C "$repo" rm -q -r moonfjord-docs
commit_all 'remove it'
expect 'term in a path of an earlier commit' 1 'a path of commit' range "$base" HEAD
base=$(tip)

commit_all 'mention moonfjord in a message'
expect 'term in a commit message' 1 'the author, committer or message of commit' range "$base" HEAD
base=$(tip)

printf 'Subject\n\nBody with zebraquill\n' > "$scratch/message.txt"
expect 'term in message text' 1 'the message text, line 3' message "$scratch/message.txt"
printf 'Subject\n\nA clean body\n' > "$scratch/message.txt"
expect 'clean message text' 0 'message clean' message "$scratch/message.txt"

printf 'head\0zebraquill\0tail' > "$repo/data.bin"
commit_all 'add binary data'
expect 'term in a binary file' 1 "of 'git ls-tree -r HEAD'" tree
git -C "$repo" rm -q data.bin
commit_all 'remove binary data'

printf 'moonfjord\n' > "$repo/-"
commit_all 'add a file named -'
expect 'term in a file named -' 1 "of 'git ls-tree -r HEAD'" tree
git -C "$repo" rm -q -- -
commit_all 'remove the file named -'

ln -s zebraquill-target "$repo/link"
git -C "$repo" add link
expect 'term in a staged symlink target' 1 "of 'git ls-files -s', line 1" staged
commit_all 'add a link'
expect 'term in a symlink target' 1 "of 'git ls-tree -r HEAD'" tree
git -C "$repo" rm -q link
commit_all 'remove the link'

{ echo zebraquill; head -c 300000 /dev/zero | tr '\0' 'x'; echo; } > "$repo/big.txt"
commit_all 'add a big file'
git -C "$repo" rm -q big.txt
commit_all 'remove the big file'
expect 'term early in a big file of the range' 1 "of 'git diff-tree -r -m --root" range "$base" HEAD
base=$(tip)

git -C "$repo" update-index --add --cacheinfo "160000,$(tip),sub"
expect 'submodule in the index' 1 'is a submodule' staged
git -C "$repo" rm -q --cached sub

printf 'token = "%s"\n' "$fake_token" > "$repo/config.txt"
git -C "$repo" add config.txt
expect 'secret in a staged file' 1 'a secret (github-pat) is in entry' staged
commit_all 'add config'
expect 'secret in the tree' 1 'a secret (github-pat) is in entry' tree
git -C "$repo" rm -q config.txt
commit_all 'remove config'
expect 'secret in an earlier commit of the range' 1 'a secret (github-pat)' range "$base" HEAD
base=$(tip)

printf 'token = "%s" # gitleaks:allow\n' "$fake_token" > "$repo/allowed.txt"
commit_all 'add a secret marked allowed'
expect 'inline allow comment is ignored' 1 'a secret (github-pat)' tree
git -C "$repo" rm -q allowed.txt
commit_all 'remove it'
base=$(tip)

commit_all "token $fake_token"
expect 'secret in a commit message' 1 'the author, committer or message of commit' range "$base" HEAD
base=$(tip)

mkdir -p "$repo/moonfjord"
printf 'token = "%s"\n' "$fake_token" > "$repo/moonfjord/key.txt"
commit_all 'add a secret under a blocked path'
expect 'secret under a blocked path' 1 "of 'git ls-tree -r" tree

printf 'Subject\n\ntoken %s\n' "$fake_token" > "$scratch/message.txt"
expect 'secret in message text' 1 'the message text' message "$scratch/message.txt"

git -C "$repo" rm -q -r moonfjord
nuget='<configuration><packageSourceCredentials><feed>'
nuget+="<add key=\"ClearTextPassword\" value=\"$fake_password\" />"
nuget+='</feed></packageSourceCredentials></configuration>'
printf '%s\n' "$nuget" > "$repo/settings.xml"
commit_all 'add a password under a neutral name'
expect 'path rule does not fire on another name' 0 'tree clean' tree
git -C "$repo" mv settings.xml NuGet.Config
commit_all 'rename it to the name the rule covers'
expect 'path rule fires on its file name' 1 'a secret (nuget-config-password)' tree
git -C "$repo" mv NuGet.Config settings.xml
commit_all 'back to the neutral name'
base=$(tip)
git -C "$repo" mv settings.xml NuGet.Config
commit_all 'a short-lived rename'
git -C "$repo" mv NuGet.Config settings.xml
commit_all 'and back again'
expect 'path rule fires on a short-lived rename' 1 'a secret (nuget-config-password)' range "$base" HEAD
git -C "$repo" rm -q settings.xml
commit_all 'remove the password'
base=$(tip)

: > "$repo/token-$fake_token"
commit_all 'a short-lived file with a secret in its name'
git -C "$repo" rm -q "token-$fake_token"
commit_all 'remove it'
expect 'secret in a short-lived file name' 1 'a secret (github-pat) is in the path of' range "$base" HEAD
base=$(tip)

printf 'same\n' > "$repo/p"
printf 'same\n' > "$repo/p"$'\n'moonfjord
git -C "$repo" add -A
expect 'file names with a newline' 1 'a blocked term is in the path of' staged
commit_all 'two names, one with a newline'
expect 'file names with a newline in the tree' 1 'a blocked term is in the path of' tree
git -C "$repo" rm -q -- p "p"$'\n'moonfjord
commit_all 'remove them'
base=$(tip)

git -C "$repo" -c user.email=me@moonfjord.example commit -q --allow-empty -m 'work identity'
expect 'term in an author email' 1 'the author, committer or message of commit' range "$base" HEAD
GIT_AUTHOR_EMAIL=me@moonfjord.example expect 'term in the next author email' 1 \
  'the author or committer of the next commit' staged
GIT_AUTHOR_NAME='' GIT_AUTHOR_EMAIL=me@moonfjord.example expect 'identity error stays quiet' 2 \
  'cannot read the Git identity' staged
base=$(tip)

# od folds repeated 16-byte lines unless told not to, so these two paths once
# shared a dedupe key and only one of them was scanned.
block=moonfjord-123456
printf 'same\n' > "$repo/$block$block$block"
printf 'same\n' > "$repo/$block$block$block$block"
git -C "$repo" add -A
out=$(cd "$repo" && "$check" staged 2>&1)
if [ "$(printf '%s\n' "$out" | grep -c 'a blocked term is in the path of')" -eq 2 ]; then
  echo "ok - two paths that differ only in repeated blocks"
else
  echo "not ok - two paths that differ only in repeated blocks"
  failures=$((failures + 1))
fi
git -C "$repo" rm -q -f -- "$block$block$block" "$block$block$block$block"

printf 'zebraquill\n' > "$repo/name:with"$'\t'"tab"
git -C "$repo" add -A
expect 'term in a file with a colon and a tab in its name' 1 "of 'git ls-files -s', line 1" staged
git -C "$repo" rm -q -f -- "name:with"$'\t'"tab"
base=$(tip)

# Machine-specific values. The literals are split so this file holds none of them.
home_path="/Us""ers/someone/notes"
printf '%s\n' someone build-box Jos-Mac >> "$scratch/must-not-show"
git -C "$repo" rm -q -r -- . > /dev/null
# shellcheck disable=SC2016 # the literal $HOME is the point of this case
printf '%s\n' 'Use ~/.config/x, $HOME/x or /Users/<name>/x.' > "$repo/clean.md"
commit_all 'document paths without real values'
expect 'placeholders are not machine values' 0 'tree clean' tree
base=$(tip)

machine_case() {
  local name=$1 file=$2 text=$3 label=$4
  mkdir -p "$(dirname "$repo/$file")"
  printf '%s\n' "$text" > "$repo/$file"
  git -C "$repo" add -A
  expect "$name" 1 "a machine-specific value ($label)" staged
  git -C "$repo" rm -q -f -- "$file"
}
machine_case 'home path' a.txt "see $home_path" 'home directory path'
machine_case 'home path with a non-ASCII name' a.txt 'cd /ho''me/Émile/src' 'home directory path'
machine_case 'home path in a file URL' a.txt 'file:///Us''ers/someone/x' 'home directory path'
machine_case 'Windows home path' a.txt 'C:\Us''ers\someone\x' 'Windows home directory path'
machine_case 'Windows home path in lower case' a.txt 'c:/us''ers/someone/x' 'Windows home directory path'
machine_case 'macOS temporary folder' a.txt '/var/fol''ders/ab/T/x' 'macOS temporary folder'
machine_case 'local host name' a.txt 'ssh build-box''.local now' 'local host name'
machine_case 'Mac host name' a.txt 'host Jos-Mac''Book-Pro' 'Mac host name'
for link in claude.ai/sh''are/a1 claude.ai/ch''at/a1 chatgpt.com/sh''are/a1 chatgpt.com/''c/a1 \
  chat.openai.com/sh''are/a1 gemini.google.com/sh''are/a1 g.co/gemini/sh''are/a1; do
  machine_case "chat link $link" a.txt "see $link now" 'chat share link'
  machine_case "chat link with https and www: $link" a.txt "(https://www.$link)" 'chat share link'
  machine_case "chat link with https: $link" a.txt "https://$link" 'chat share link'
done
machine_case 'chat link with a capitalized host' a.txt 'https://ChatGPT.com/''c/a1' 'chat share link'
machine_case 'chat link with an upper-case host' a.txt 'HTTPS://WWW.CLAUDE.AI/sh''are/a1' 'chat share link'
machine_case 'chat link with a capitalized Gemini host' a.txt 'https://Gemini.Google.com/sh''are/a1' 'chat share link'
machine_case 'chat link with a capitalized short Gemini host' a.txt 'https://G.Co/gemini/sh''are/a1' 'chat share link'
machine_case 'chat link with a capitalized OpenAI host' a.txt 'https://Chat.OpenAI.com/sh''are/a1' 'chat share link'
machine_case 'chat link with port 443' a.txt 'https://chatgpt.com:443/''c/a1' 'chat share link'
machine_case 'chat link with port 80' a.txt 'http://gemini.google.com:80/sh''are/a1' 'chat share link'
machine_case 'chat link after an at sign' a.txt 'https://user@claude.ai/sh''are/a1' 'chat share link'
machine_case 'chat link with a zero-padded port' a.txt 'https://chatgpt.com:0443/''c/a1' 'chat share link'
machine_case 'chat link with an empty port' a.txt 'https://chatgpt.com:/''c/a1' 'chat share link'
machine_case 'chat link with a dot segment' a.txt 'https://claude.ai/./sh''are/a1' 'chat share link'
machine_case 'chat link with a double dot segment' a.txt 'https://claude.ai/../sh''are/a1' 'chat share link'
machine_case 'chat link with an encoded dot segment' a.txt 'https://claude.ai/%2e/sh''are/a1' 'chat share link'
machine_case 'chat link with user and password' a.txt 'https://user:pw@claude.ai/sh''are/a1' 'chat share link'
machine_case 'permission object' .claude/settings.json '{"permiss''ions": {}}' 'agent permission list'
machine_case 'permission list over several lines' .claude/settings.json \
  "$(printf '{\n  "al''low":\n  [\n    "Bash(ls)"\n  ]\n}')" 'agent permission list'
machine_case 'permission list in a shared settings file' kit/settings.json \
  '{"de''ny": ["Read(x)"]}' 'agent permission list'
machine_case 'Codex trust setting' c.toml 'trust_''level = "trusted"' 'Codex trust setting'
machine_case 'Codex command rule' r.rules 'prefix_''rule(pattern = ["ls"])' 'Codex command rule'
machine_case 'local settings file name' "x/settings.lo""cal.json" '{}' 'Claude Code local settings file'

clean_case() {
  local name=$1 file=$2 text=$3
  mkdir -p "$(dirname "$repo/$file")"
  printf '%s\n' "$text" > "$repo/$file"
  git -C "$repo" add -A
  expect "$name" 0 'staged clean' staged
  git -C "$repo" rm -q -f -- "$file"
}
clean_case 'ignore entry for the local settings file' .gitignore '.claude/settings.lo''cal.json'
clean_case 'a dotenv file name' notes.md 'cp .env.example .env''.local'
clean_case 'a web URL with a home route' notes.md 'https://example.com/ho''me/page'
clean_case 'an allow list in other JSON' data/colors.json '{"al''low": ["red"]}'
clean_case 'a plain mention of claude.ai' notes.md 'Open https://claude.ai/ or claude.ai/new.'
clean_case 'a plain mention of chatgpt.com' notes.md 'Open https://www.chatgpt.com and chatgpt.com/codex.'
clean_case 'a chat path with no id' notes.md 'Links look like claude.ai/sh''are/ and chatgpt.com/''c/.'
clean_case 'a sub-domain of a chat host' notes.md 'https://docs.claude.ai/sh''are/a1'
clean_case 'a host with a dash before the chat host name' notes.md 'https://my-chatgpt.com/''c/a1'
clean_case 'a chat link inside the path of another site' notes.md 'https://example.org/mirrors/claude.ai/sh''are/a1'
clean_case 'a chat host after an at sign in a path' notes.md 'https://example.org/docs/@claude.ai/sh''are/a1'
clean_case 'a chat host after an at sign in a query' notes.md 'https://example.org/?u=@claude.ai/sh''are/a1'
clean_case 'a chat host after an at sign in a bare query' notes.md 'https://example.org?u=@claude.ai/sh''are/a1'
clean_case 'a chat host after an at sign in a fragment' notes.md 'https://example.org#@claude.ai/sh''are/a1'
clean_case 'a chat link as a path segment' notes.md 'see docs/chatgpt.com/''c/a1'
clean_case 'a chat host with another port' notes.md 'https://chatgpt.com:8443/''c/a1'
clean_case 'a site that only ends like a chat host' notes.md 'https://notclaude.ai/sh''are/a1'
commit_all "notes from $home_path"
expect 'home path in a commit message' 1 'a machine-specific value (home directory path)' range "$base" HEAD
base=$(tip)
for link in claude.ai/sh''are/a1 claude.ai/ch''at/a1 chatgpt.com/sh''are/a1 chatgpt.com/''c/a1 \
  chat.openai.com/sh''are/a1 gemini.google.com/sh''are/a1 g.co/gemini/sh''are/a1; do
  commit_all "chat: https://www.$link"
  expect "chat link in a commit message: $link" 1 'a machine-specific value (chat share link)' range "$base" HEAD
  base=$(tip)
done

for link in https://ChatGPT.com/''c/a1 https://chatgpt.com:443/''c/a1; do
  commit_all "chat: $link"
  expect "chat link in a commit message: $link" 1 'a machine-specific value (chat share link)' range "$base" HEAD
  base=$(tip)
done

# A fake gitleaks shows that an empty report or a scanner error never passes.
fake_cache=$scratch/fake-cache
mkdir -p "$fake_cache/ystack/gitleaks-8.30.1"
fake_gitleaks=$fake_cache/ystack/gitleaks-8.30.1/gitleaks
cat > "$fake_gitleaks" <<'FAKE'
#!/bin/bash
while [ $# -gt 0 ]; do
  [ "$1" = --report-path ] && printf '[]' > "$2"
  shift
done
exit 3
FAKE
chmod +x "$fake_gitleaks"
XDG_CACHE_HOME=$fake_cache expect 'leaks reported with an empty report' 2 'report is empty' message "$scratch/message.txt"
printf '#!/bin/bash\nexit 1\n' > "$fake_gitleaks"
XDG_CACHE_HOME=$fake_cache expect 'scanner error' 2 'gitleaks could not run (exit 1)' message "$scratch/message.txt"

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
