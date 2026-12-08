#!/bin/bash
# Holds the website rules from website/README.md: only five files, a page with
# no src, srcset, srcdoc or poster attribute, no embedding or <image> tag and no
# external CSS url, <link> tags that point
# only at known places, and a 1200x630 PNG social card with matching meta tags.
# The test stops plain mistakes. It reads lines with grep and does not parse
# HTML. Unusual markup fails. If a good change fails, edit this test.
#
# WEBSITE_DIR points the checks at another folder. The self-test uses it.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
failures=0

pass() { echo "ok - $1"; }
fail() {
  echo "not ok - $1"
  failures=$((failures + 1))
}
# check DESCRIPTION STATUS: the status is 0 when the rule holds.
check() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }

# Print each <link> line that is not one whole tag with one allowed href.
bad_links() {
  local line n t h v
  grep -i '<link' "$1" | while IFS= read -r line; do
    n="$(printf '%s\n' "$line" | grep -io '<link' | wc -l | tr -d ' ')"
    t="$(printf '%s\n' "$line" | grep -io '<link[^>]*>' | wc -l | tr -d ' ')"
    h="$(printf '%s\n' "$line" | grep -io 'href' | wc -l | tr -d ' ')"
    v="$(printf '%s\n' "$line" | grep -io '[[:space:]]href="[^"]*"' | sed 's/^[^"]*"//; s/"$//')"
    [ "$n$t$h" = 111 ] || { echo "$line"; continue; }
    case "$v" in
      favicon.svg | styles.css | https://ystack.yihanzhu.com/) ;;
      https://fonts.googleapis.com | https://fonts.gstatic.com) ;;
      https://fonts.googleapis.com/css2\?*) ;;
      *) echo "$line" ;;
    esac
  done
}

# meta_line KEY LINE FILE: exactly one line holds KEY and a quote, and it is LINE.
# The quote may be " or ', so a single-quoted twin tag counts.
meta_line() {
  [ "$(grep -Ec "$1[\"']" "$3")" -eq 1 ] && grep -E "$1[\"']" "$3" | sed 's/^[[:space:]]*//' | grep -Fxq "$2"
}

# Run all rules on the folder $1. Set $failures to the number of broken rules.
run_checks() {
  local site="$1" html="$1/index.html" css="$1/styles.css" png="$1/og.png"
  local r want="README.md favicon.svg index.html og.png styles.css " got bad hdr

  got="$(find "$site" -mindepth 1 -maxdepth 1 -exec basename {} \; | LC_ALL=C sort | tr '\n' ' ')"
  if [ "$got" = "$want" ]; then r=0; else r=1; fi
  # Each name must be a plain file: a directory or link of that name fails.
  for f in $want; do
    if [ -f "$site/$f" ] && [ ! -L "$site/$f" ]; then :; else r=1; fi
  done
  check "website/ holds only the five known files" $r
  if [ "$site" = "$root/website" ]; then
    got="$(git -C "$root" ls-files website/ | tr '\n' ' ')"
    if [ "$got" = "website/README.md website/favicon.svg website/index.html website/og.png website/styles.css " ]; then r=0; else r=1; fi
    check "git tracks only the five known files" $r
  fi

  if ! grep -Eiq '(src|srcset|srcdoc|poster)[[:space:]]*=' "$html"; then r=0; else r=1; fi
  check "index.html has no src, srcset, srcdoc or poster attribute" $r

  if ! grep -Eiq '<(iframe|frame|object|embed|base|template|portal|applet|image)([[:space:]>/]|$)' "$html"; then r=0; else r=1; fi
  check "index.html has no embedding, base or image tag" $r

  bad="$(bad_links "$html")"
  if [ -z "$bad" ]; then r=0; else r=1; fi
  check "every <link> is one whole tag with one allowed href" $r

  # The page keeps one SVG gradient reference. The CSS may hold no url( at all.
  # The rule holds only when both files read and grep finds no match (status 1).
  r=1
  # sed alone would read a directory as empty, so cat reads the page first.
  if page="$(cat "$html")" && sheet="$(cat "$css")"; then
    page="$(printf '%s\n' "$page" | sed 's/url(#brandEmber)//g')"
    printf '%s\n%s\n' "$page" "$sheet" | grep -Eiq '@import|url\('
    [ $? -eq 1 ] && r=0
  fi
  check "no @import and no url( except the page gradient" $r

  m=0
  meta_line 'og:image' '<meta property="og:image" content="https://ystack.yihanzhu.com/og.png" />' "$html" || m=1
  meta_line 'twitter:image' '<meta name="twitter:image" content="https://ystack.yihanzhu.com/og.png" />' "$html" || m=1
  meta_line 'og:image:width' '<meta property="og:image:width" content="1200" />' "$html" || m=1
  meta_line 'og:image:height' '<meta property="og:image:height" content="630" />' "$html" || m=1
  check "social meta tags name og.png at 1200x630" $m

  hdr="$(head -c 24 "$png" | od -An -tu1 | tr -s ' \n' ' ')"
  if [ "$hdr" = " 137 80 78 71 13 10 26 10 0 0 0 13 73 72 68 82 0 0 4 176 0 0 2 118 " ]; then r=0; else r=1; fi
  check "og.png is a PNG of 1200x630" $r
}

run_checks "${WEBSITE_DIR:-$root/website}"

# Self-test: break one rule at a time in a copy. Each copy must fail.
if [ -z "${WEBSITE_DIR:-}" ]; then
  tmp="$(mktemp -d)" || exit 1
  trap 'rm -rf "$tmp"' EXIT

  # mutant NAME COMMAND [RULE]: the copy must fail. With RULE, that rule must fail.
  mutant() {
    rm -rf "$tmp/w"
    cp -R "$root/website" "$tmp/w" || { fail "self-test: copy failed"; return; }
    (cd "$tmp/w" && eval "$2")
    if [ "$(run_checks "$tmp/w" 2>/dev/null | grep -c "^not ok${3:+ - $3}")" -gt 0 ]; then
      pass "self-test: $1 fails"
    else
      fail "self-test: $1 was not caught"
    fi
  }

  mutant "extra file" 'echo {} > package.json'
  mutant "script src" 'echo "<script src=\"/app.js\"></script>" >> index.html'
  mutant "img srcset" 'echo "<img srcset=\"a.png 1x\">" >> index.html'
  mutant "iframe" 'echo "<iframe>" >> index.html'
  mutant "link to another host" 'echo "<link rel=\"stylesheet\" href=\"https://evil.example/x.css\" />" >> index.html'
  mutant "link across two lines" 'printf "<link rel=\"stylesheet\"\n href=\"styles.css\" />\n" >> index.html'
  mutant "css url(" 'echo "a{background:url(x.png)}" >> styles.css'
  mutant "@import" 'echo "@import \"x.css\";" >> styles.css'
  mutant "other og:image URL" 'sed "s#og:image\" content=\"https://ystack.yihanzhu.com/og.png#og:image\" content=\"https://x.example/og.png#" index.html > i && mv i index.html'
  mutant "og:image:width 1201" 'sed "s/\"1200\"/\"1201\"/" index.html > i && mv i index.html'
  mutant "commented og:image" 'sed "s#^ *\(<meta property=\"og:image\" .*\)\$#<!-- \\1 -->#" index.html > i && mv i index.html'
  mutant "conflicting og:image" 'sed "s#^\( *\)\(<meta property=\"og:image\" .*\)\$#\\1<meta property=\"og:image\" content=\"https://x.example/o.png\" />\n\\1\\2#" index.html > i && mv i index.html'
  mutant "single-quoted og:image before the right one" 'sed "s#^\( *\)\(<meta property=\"og:image\" .*\)\$#\\1<meta property='"'"'og:image'"'"' content='"'"'https://x.example/o.png'"'"' />\n\\1\\2#" index.html > i && mv i index.html'
  mutant "video poster" 'echo "<video poster=\"https://cdn.example.com/p.jpg\">" >> index.html'
  mutant "svg image tag" 'echo "<image href=\"https://cdn.example.com/p.jpg\" />" >> index.html'
  mutant "missing index.html" 'rm index.html' "no @import"
  mutant "index.html as directory" 'rm index.html && mkdir index.html' "no @import"
  mutant "unreadable styles.css" 'rm styles.css && mkdir styles.css' "no @import"
  mutant "css url(#id)" 'echo "a{fill:url(#accent)}" >> styles.css'
  mutant "styles.css as directory" 'rm styles.css && mkdir styles.css && echo "a{}" > styles.css/main.css'
  mutant "styles.css as symlink" 'cp styles.css ../s.css && rm styles.css && ln -s ../s.css styles.css'
  mutant "non-PNG og.png" 'echo hello > og.png'
  mutant "other IHDR width" 'printf "\001" | dd of=og.png bs=1 seek=19 conv=notrunc 2>/dev/null'
fi

[ "$failures" -eq 0 ]
