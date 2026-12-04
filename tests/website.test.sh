#!/bin/bash
# Holds the website rules from website/README.md: a static page with no build
# step and no dependencies, and a 1200x630 raster social card.
#
# The page is parsed by one awk tokenizer. It drops comments and the bodies of
# script and style tags. It reads quoted and unquoted attribute values, so
# attribute order, quote style and a ">" inside a value do not matter.
#
# The test uses pipes and command substitution only. Bash 3.2 makes temp files
# for here-documents and here-strings, and that fails in a read-only sandbox.
#
# WEBSITE_DIR points the checks at another folder. The self-test below uses it.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
site="${WEBSITE_DIR:-$root/website}"
html="$site/index.html"
png="$site/og.png"
failures=0

pass() { echo "ok - $1"; }
fail() {
  echo "not ok - $1"
  failures=$((failures + 1))
}

# Print one line for each tag: the lowercase tag name, then key=value fields
# split by tabs. A key with no value gives key=.
tagdump() {
  awk '
    { gsub(/[\r\t]/, " "); s = s $0 " " }
    END {
      lower = tolower(s); n = length(s); i = 1
      while (i <= n) {
        j = index(substr(s, i), "<")
        if (j == 0) break
        i += j - 1
        if (substr(s, i, 4) == "<!--") {
          k = index(substr(s, i + 4), "-->")
          if (k == 0) break
          i += k + 6
          continue
        }
        if (substr(s, i + 1, 1) !~ /[A-Za-z]/) { i++; continue }
        i++
        name = ""
        while (i <= n && substr(s, i, 1) !~ /[ \/>]/) { name = name substr(s, i, 1); i++ }
        name = tolower(name)
        out = name
        while (i <= n) {
          c = substr(s, i, 1)
          if (c == ">") { i++; break }
          if (c == " " || c == "/") { i++; continue }
          key = ""
          while (i <= n && substr(s, i, 1) !~ /[ \/>=]/) { key = key substr(s, i, 1); i++ }
          if (key == "") { i++; continue }
          while (i <= n && substr(s, i, 1) == " ") i++
          val = ""
          if (substr(s, i, 1) == "=") {
            i++
            while (i <= n && substr(s, i, 1) == " ") i++
            q = substr(s, i, 1)
            if (q == "\"" || q == "'\''") {
              i++
              while (i <= n && substr(s, i, 1) != q) { val = val substr(s, i, 1); i++ }
              i++
            } else {
              while (i <= n && substr(s, i, 1) !~ /[ >]/) { val = val substr(s, i, 1); i++ }
            }
          }
          out = out "\t" tolower(key) "=" val
        }
        print out
        if (name == "script" || name == "style") {
          k = index(substr(lower, i), "</" name)
          if (k == 0) break
          i += k - 1
        }
      }
    }
  ' "$html"
}

dump="$(tagdump)"

# Print the content of every meta tag whose property or name is $1.
meta() {
  printf '%s\n' "$dump" | awk -F'\t' -v want="$1" '
    $1 == "meta" {
      hit = 0; content = ""; seen = 0
      for (i = 2; i <= NF; i++) {
        eq = index($i, "=")
        k = substr($i, 1, eq - 1); v = substr($i, eq + 1)
        if ((k == "property" || k == "name") && tolower(v) == want) hit = 1
        if (k == "content" && !seen) { content = v; seen = 1 }
      }
      if (hit) print content
    }'
}

# True when every line of $2 equals $1. An empty $2 counts as one empty line,
# so a missing tag fails.
all_equal() {
  printf '%s\n' "$2" | awk -v want="$1" '
    $0 != want { bad = 1 }
    END { exit bad ? 1 : 0 }'
}

# True when every line of $1 ends in /og.png. An empty $1 fails.
all_og_png() {
  printf '%s\n' "$1" | awk '
    $0 !~ /\/og\.png$/ { bad = 1 }
    END { exit bad ? 1 : 0 }'
}

# Print each listed file that is not on the allowed list. Compare whole names.
extra_files() {
  printf '%s\n' "$1" | while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      README.md | index.html | styles.css | favicon.svg | og.png) ;;
      *) printf '%s\n' "$f" ;;
    esac
  done
}

# Files on disk (symlinks too) and tracked files must match the allowed list.
inventory="$(cd "$site" && find . -mindepth 1 ! -type d)" || fail 'cannot list the website files'
inventory="$(printf '%s\n' "$inventory" | sed 's|^\./||')"
if [ -z "${WEBSITE_DIR:-}" ]; then
  if tracked="$(git -C "$root" -c core.quotepath=off ls-files website/)"; then
    inventory="$inventory
$(printf '%s\n' "$tracked" | sed 's|^website/||')"
  else
    fail 'git ls-files failed'
  fi
fi
extra="$(extra_files "$inventory" | tr '\n' ' ')"
if [ -z "$extra" ]; then
  pass 'website holds only the allowed files'
else
  fail "website holds files outside the allowed list: $extra"
fi

# No script from a URL. Inline scripts are fine.
bad="$(printf '%s\n' "$dump" | awk -F'\t' '
  $1 == "script" { for (i = 2; i <= NF; i++) if ($i ~ /^src=/) print $i }')"
if [ -z "$bad" ]; then
  pass 'no script tag has src'
else
  fail "script tag loads a file: $bad"
fi

# Stylesheets: the local file or Google Fonts only.
bad="$(printf '%s\n' "$dump" | awk -F'\t' '
  $1 == "link" {
    rel = ""; href = ""; seenrel = 0; seenhref = 0
    for (i = 2; i <= NF; i++) {
      eq = index($i, "=")
      k = substr($i, 1, eq - 1); v = substr($i, eq + 1)
      if (k == "rel" && !seenrel) { rel = tolower(v); seenrel = 1 }
      if (k == "href" && !seenhref) { href = v; seenhref = 1 }
    }
    m = split(rel, t, " "); sheet = 0
    for (j = 1; j <= m; j++) if (t[j] == "stylesheet") sheet = 1
    if (!sheet) next
    h = href; sub(/^\.\//, "", h)
    if (h == "styles.css" || h ~ /^https:\/\/fonts\.googleapis\.com\//) next
    printf "[%s] ", href
  }')"
if [ -z "$bad" ]; then
  pass 'stylesheets are local or Google Fonts'
else
  fail "stylesheet from another source: $bad"
fi

# The social card is a PNG: signature, IHDR chunk, then width and height.
w=0
h=0
sig=''
ihdr=''
# shellcheck disable=SC2046
set -- $(od -An -tu1 -N24 "$png" 2>/dev/null)
if [ "$#" -eq 24 ]; then
  sig="$1 $2 $3 $4 $5 $6 $7 $8"
  ihdr="${13} ${14} ${15} ${16}"
  w=$((${17} * 16777216 + ${18} * 65536 + ${19} * 256 + ${20}))
  h=$((${21} * 16777216 + ${22} * 65536 + ${23} * 256 + ${24}))
fi
if [ "$sig" = '137 80 78 71 13 10 26 10' ]; then
  pass 'og.png has the PNG signature'
else
  fail "og.png signature is '$sig'"
fi
if [ "$ihdr" = '73 72 68 82' ]; then
  pass 'og.png starts with an IHDR chunk'
else
  fail "og.png first chunk type is '$ihdr', want IHDR"
fi
if [ "$w" -eq 1200 ] && [ "$h" -eq 630 ]; then
  pass 'og.png is 1200x630'
else
  fail "og.png is ${w}x${h}, want 1200x630"
fi

# The meta tags say the same size.
mw="$(meta og:image:width)"
mh="$(meta og:image:height)"
if all_equal "$w" "$mw" && all_equal "$h" "$mh"; then
  pass 'og:image size matches og.png'
else
  fail "og:image size is $(printf '%s' "$mw" | tr '\n' ',')x$(printf '%s' "$mh" | tr '\n' ','), og.png is ${w}x${h}"
fi

# Every image meta tag must point at og.png, and one must exist.
for name in og:image twitter:image; do
  urls="$(meta "$name")"
  if all_og_png "$urls"; then
    pass "$name ends in /og.png"
  else
    fail "$name is '$(printf '%s' "$urls" | tr '\n' ' ')', want URLs ending in /og.png"
  fi
done

# Self-test: each broken copy of the site must fail, each allowed variant must
# pass. A child run sets WEBSITE_NO_SELFTEST and skips it.
if [ -z "${WEBSITE_NO_SELFTEST:-}" ] && [ -z "${WEBSITE_DIR:-}" ]; then
  self="$root/tests/$(basename "$0")"
  tmp="$(mktemp -d)" || exit 1
  trap 'rm -rf "$tmp"' EXIT
  v="$tmp/v"

  fresh() {
    rm -rf "$v" "$tmp/fakebin"
    mkdir "$v"
    cp "$site"/* "$v/"
  }
  # Insert line $1 after <head> in the copy.
  add_head() {
    printf '%s\n' "$1" >"$tmp/ins"
    awk '{ print } /<head>/ && !d { while ((getline l < ins) > 0) print l; d = 1 }' \
      ins="$tmp/ins" "$v/index.html" >"$tmp/out" && mv "$tmp/out" "$v/index.html"
  }
  # Edit the page with sed expression $1.
  sed_html() { sed "$1" "$v/index.html" >"$tmp/out" && mv "$tmp/out" "$v/index.html"; }
  # Replace the first 24 bytes of og.png with the bytes of printf format $1.
  head_png() {
    {
      printf '%b' "$1"
      tail -c +25 "$site/og.png"
    } >"$v/og.png"
  }
  child() { WEBSITE_NO_SELFTEST=1 WEBSITE_DIR="$v" bash "$self" >/dev/null 2>&1; }
  must_fail() {
    if child; then fail "self-test: $1 was not caught"; else pass "self-test: $1 fails"; fi
  }
  must_pass() {
    if child; then pass "self-test: $1 passes"; else fail "self-test: $1 was blocked"; fi
  }

  fresh
  must_pass 'unchanged site'

  fresh; : >"$v/package.json"
  must_fail 'extra file package.json'
  fresh; : >"$v/README.md styles.css"
  must_fail 'file name with a space'
  fresh; : >"$v/ README.md"
  must_fail 'file name with a leading space'
  fresh; : >"$v/README.md "
  must_fail 'file name with a trailing space'
  fresh; ln -s README.md "$v/package.json"
  must_fail 'symlink package.json'
  fresh; mkdir "$v/node_modules"; : >"$v/node_modules/x.js"
  must_fail 'file in a subfolder'
  fresh; rm "$v/og.png"
  must_fail 'missing og.png'

  # A git that fails must fail the inventory check.
  fresh; mkdir "$tmp/fakebin"; printf '#!/bin/sh\nexit 128\n' >"$tmp/fakebin/git"; chmod +x "$tmp/fakebin/git"
  if WEBSITE_NO_SELFTEST=1 PATH="$tmp/fakebin:$PATH" bash "$self" >/dev/null 2>&1; then
    fail 'self-test: failing git was not caught'
  else
    pass 'self-test: failing git fails'
  fi

  # A tracked file that is gone from disk must still fail.
  fresh
  mkdir -p "$tmp/repo/tests" "$tmp/repo/website"
  cp "$self" "$tmp/repo/tests/"
  cp "$v"/* "$tmp/repo/website/"
  : >"$tmp/repo/website/package.json"
  git -C "$tmp/repo" init -q && git -C "$tmp/repo" add -f website >/dev/null 2>&1
  rm "$tmp/repo/website/package.json"
  if WEBSITE_NO_SELFTEST=1 bash "$tmp/repo/tests/$(basename "$self")" >/dev/null 2>&1; then
    fail 'self-test: tracked package.json was not caught'
  else
    pass 'self-test: tracked package.json fails'
  fi
  rm -rf "$tmp/repo"

  fresh; add_head '<script src="https://cdn.example.com/a.js"></script>'
  must_fail 'script with src'
  fresh; add_head '<script title="a > b" src="/app.js"></script>'
  must_fail 'script with ">" in an earlier attribute'
  fresh; add_head "<SCRIPT TYPE=module SRC='/app.js'></SCRIPT>"
  must_fail 'script with uppercase names and single quotes'
  fresh; add_head '<script async src=/app.js></script>'
  must_fail 'script with unquoted src'
  fresh; add_head "$(printf '<script\n  defer\n  src="/app.js"></script>')"
  must_fail 'script tag across lines'
  fresh; add_head '<!-- <script src="/old.js"></script> --><script>var a = 1;</script>'
  must_pass 'commented script and inline script'
  fresh; add_head '<script>var a = "<script src=x></" + "script><link rel=stylesheet href=/x.css>";</script>'
  must_pass 'markup text inside an inline script'

  fresh; add_head '<link rel="stylesheet" href="https://cdn.example.com/a.css" />'
  must_fail 'stylesheet from a CDN'
  fresh; add_head '<link href="/other.css" rel="stylesheet" />'
  must_fail 'stylesheet with href before rel'
  fresh; add_head '<link href="/other.css" rel=stylesheet>'
  must_fail 'stylesheet with unquoted rel'
  fresh; add_head "<link rel='preload stylesheet' href='/other.css'>"
  must_fail 'stylesheet in a rel token list'
  fresh; add_head "<link rel=\"stylesheet\" href=\"/other.css\" title='use href=\"styles.css\"'>"
  must_fail 'stylesheet with href text in title'
  fresh; add_head "$(printf '<link\n rel="stylesheet"\n href="/other.css">')"
  must_fail 'stylesheet tag across lines'
  fresh; add_head '<link rel="stylesheet" href="/other.css" href="styles.css">'
  must_fail 'stylesheet with two href attributes'
  fresh; add_head '<link rel="icon" rel="stylesheet" href="/other.css">'
  must_pass 'first rel attribute wins'
  fresh; add_head '<link rel="stylesheet">'
  must_fail 'stylesheet without href'
  fresh; sed_html 's|href="styles.css"|href="./styles.css"|'
  must_pass 'local stylesheet as ./styles.css'
  fresh; sed_html 's|href="styles.css"|HREF="styles.css"|'
  must_pass 'local stylesheet with uppercase HREF'
  fresh; add_head '<link href="https://fonts.googleapis.com/css2?family=X" rel="stylesheet">'
  must_pass 'Google Fonts stylesheet'
  fresh; add_head '<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>'
  must_pass 'preconnect link'

  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\000\000\002\166'
  must_pass 'rebuilt PNG header'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015JUNK\000\000\004\260\000\000\002\166'
  must_fail 'PNG without IHDR'
  fresh; head_png 'XPNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\000\000\002\166'
  must_fail 'bad PNG signature'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\261\000\000\002\166'
  must_fail 'PNG width 1201'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\000\000\002\167'
  must_fail 'PNG height 631'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\001\004\260\000\000\002\166'
  must_fail 'PNG width with a high byte set'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\001\000\004\260\000\000\002\166'
  must_fail 'PNG width with the top byte set'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\001\000\002\166'
  must_fail 'PNG height with the top byte set'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\000\001\002\166'
  must_fail 'PNG height with the second byte set'
  fresh; printf 'short' >"$v/og.png"
  must_fail 'short og.png'

  fresh; sed_html 's|property="og:image:width" content="1200"|property="og:image:width" content="1201"|'
  must_fail 'og:image:width mismatch'
  fresh; sed_html 's|property="og:image:height" content="630"|property="og:image:height" content="631"|'
  must_fail 'og:image:height mismatch'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\261\000\000\002\166'
  sed_html 's|property="og:image:width" content="1200"|property="og:image:width" content="1201"|'
  must_fail 'PNG and meta width both 1201'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\000\000\002\167'
  sed_html 's|property="og:image:height" content="630"|property="og:image:height" content="631"|'
  must_fail 'PNG and meta height both 631'
  fresh; sed_html 's|<meta property="og:image:width"[^>]*>||'
  must_fail 'missing og:image:width'
  fresh; add_head '<meta content="1200" name="og:image:width">'
  must_pass 'size meta with content before name'

  fresh; sed_html 's|property="og:image" |data-property="og:image" |'
  must_fail 'og:image renamed to data-property'
  fresh; sed_html 's|\(<meta property="og:image" [^>]*>\)|<!-- \1 -->|'
  must_fail 'og:image inside a comment'
  fresh; sed_html 's|property="og:image" |PROPERTY="OG:IMAGE" |'
  must_pass 'og:image with uppercase property'
  fresh; sed_html 's|property="og:image" |PROPERTY="OG:IMAGE" |; s|content="https://ystack.yihanzhu.com/og.png"|content="/wrong.jpg"|'
  must_fail 'wrong og:image with uppercase property'
  fresh; add_head '<meta property="og:image" content="/wrong.jpg" content="/og.png">'
  sed_html 's|<meta property="og:image" content="https[^>]*>||'
  must_fail 'og:image with two content attributes'
  fresh; sed_html 's|<meta property="og:image" content|<meta property="og:image" content="/wrong.jpg" /><meta property="og:image" content|'
  must_fail 'wrong og:image before the right one'
  fresh; sed_html 's|\(<meta name="twitter:image" content="[^"]*\)og.png|\1og.jpg|'
  must_fail 'twitter:image ends in og.jpg'
  fresh; sed_html 's|<meta name="twitter:image"[^>]*>||'
  must_fail 'missing twitter:image'
  fresh; sed_html 's|<meta name="twitter:image" content=|<meta content="/x.png" name="twitter:image"><meta name="twitter:image" content=|'
  must_fail 'wrong twitter:image before the right one'
fi

[ "$failures" -eq 0 ]
