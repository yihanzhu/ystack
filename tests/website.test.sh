#!/bin/bash
# Holds the website rules from website/README.md: a static page with no build
# step and no dependencies, and a 1200x630 raster social card.
#
# One awk tokenizer parses the page the way a browser does, in the cases that
# matter here. It drops comments, the bodies of script and style tags, and the
# content of a template, which is inert. A template with shadowrootmode is
# live. It reads quoted and unquoted attribute values, keeps the first copy of
# a repeated attribute, and decodes numeric character references. Attribute
# order, quote style, a ">" in a value and form feeds do not matter.
#
# The test uses pipes and command substitution only. Bash 3.2 makes temp files
# for here-documents and here-strings, and that fails in a read-only sandbox.
# Command substitution drops trailing newlines, so lists of values go through
# pipes and never through a variable.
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

# Print one line for each live tag: the lowercase tag name, then key=value
# fields split by tabs. A key with no value gives key=.
tagdump() {
  awk '
    # Decode numeric references. A named reference cannot spell a letter, so
    # it stays as it is. White space becomes a space, and anything outside
    # printable ASCII becomes a "?".
    function dec(v,   out, p, m, d, num, x, ch) {
      out = ""
      while ((p = index(v, "&")) > 0) {
        out = out substr(v, 1, p - 1); v = substr(v, p)
        if (match(v, /^&#[0-9]+;?/)) {
          m = RLENGTH; d = substr(v, 3, m - 2); sub(/;$/, "", d); num = d + 0
        } else if (match(v, /^&#[xX][0-9A-Fa-f]+;?/)) {
          m = RLENGTH; d = substr(v, 4, m - 3); sub(/;$/, "", d); num = 0
          for (x = 1; x <= length(d); x++) num = num * 16 + index("0123456789abcdef", tolower(substr(d, x, 1))) - 1
        } else { out = out "&"; v = substr(v, 2); continue }
        ch = (num >= 33 && num <= 126) ? sprintf("%c", num) : ((num == 9 || num == 10 || num == 12 || num == 13 || num == 32) ? " " : "?")
        out = out ch; v = substr(v, m + 1)
      }
      return out v
    }
    { gsub(/[\r\t\f]/, " "); s = s $0 " " }
    END {
      lower = tolower(s); n = length(s); i = 1; st = ""
      while (i <= n) {
        j = index(substr(s, i), "<")
        if (j == 0) break
        i += j - 1
        if (substr(s, i, 4) == "<!--") {
          r = substr(s, i + 4)
          if (substr(r, 1, 1) == ">") { i += 5; continue }
          if (substr(r, 1, 2) == "->") { i += 6; continue }
          k = index(r, "-->"); e = index(r, "--!>"); len = 3
          if (k == 0 || (e > 0 && e < k)) { k = e; len = 4 }
          if (k == 0) break
          i += 4 + k - 1 + len
          continue
        }
        isend = (substr(s, i + 1, 1) == "/")
        if (substr(s, i + (isend ? 2 : 1), 1) !~ /[A-Za-z]/) { i++; continue }
        i += (isend ? 2 : 1)
        name = ""
        while (i <= n && substr(s, i, 1) !~ /[ \/>]/) { name = name substr(s, i, 1); i++ }
        name = tolower(name)
        out = name; seen = ""
        while (i <= n) {
          c = substr(s, i, 1)
          if (c == ">") { i++; break }
          if (c == " " || c == "/") { i++; continue }
          key = ""
          while (i <= n && substr(s, i, 1) !~ /[ \/>=]/) { key = key substr(s, i, 1); i++ }
          if (key == "") { i++; continue }
          key = tolower(key)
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
          if (index(seen, "\001" key "\001") == 0) {
            seen = seen "\001" key "\001"
            out = out "\t" key "=" dec(val)
          }
        }
        if (isend) {
          if (name == "template" && st != "") st = substr(st, 1, length(st) - 1)
          continue
        }
        if (name == "template") st = st ((index(out, "\tshadowrootmode=") > 0) ? "s" : "i")
        if (st !~ /i/) print out
        if (name == "script" || name == "style") {
          p = i; done = 0
          while (!done) {
            k = index(substr(lower, p), "</" name)
            if (k == 0) break
            q = p + k - 1 + 2 + length(name)
            if (q > n || substr(s, q, 1) ~ /[ \/>]/) { i = p + k - 1; done = 1 } else p = q
          }
          if (!done) break
        }
      }
    }
  ' "$html"
}

dump="$(tagdump)"

# Print the content of every live meta tag whose property or name is $1.
meta() {
  printf '%s\n' "$dump" | awk -F'\t' -v want="$1" '
    $1 == "meta" {
      hit = 0; content = ""
      for (i = 2; i <= NF; i++) {
        eq = index($i, "=")
        k = substr($i, 1, eq - 1); v = substr($i, eq + 1)
        if ((k == "property" || k == "name") && tolower(v) == want) hit = 1
        if (k == "content") content = v
      }
      if (hit) print content
    }'
}

# True when meta $1 exists and every value equals $2 as text. The "x" keeps
# awk from comparing numbers, so 12e2 does not equal 1200.
meta_is() {
  meta "$1" | awk -v want="$2" '
    { n++ }
    ("x" $0) != ("x" want) { bad = 1 }
    END { exit ((bad || !n) ? 1 : 0) }'
}

# True when meta $1 exists and every value ends in /og.png.
meta_ends_og_png() {
  meta "$1" | awk '
    { n++ }
    $0 !~ /\/og\.png$/ { bad = 1 }
    END { exit ((bad || !n) ? 1 : 0) }'
}

# Print the values of meta $1 in brackets, for a failure message.
meta_show() { meta "$1" | awk '{ printf "[%s] ", $0 }'; }

# Read file names on stdin. Print each one that is not on the allowed list.
extra_files() {
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      README.md | index.html | styles.css | favicon.svg | og.png) ;;
      *) printf '%s\n' "$f" ;;
    esac
  done
}

# Files on disk (symlinks too) and tracked files must match the allowed list.
# find compares whole paths, so a name with a newline cannot pass as two names.
# git quotes such a name, so the tracked list cannot hide it either.
disk_extra="$(cd "$site" && find . -mindepth 1 ! -type d \
  ! -path ./README.md ! -path ./index.html ! -path ./styles.css \
  ! -path ./favicon.svg ! -path ./og.png)" || fail 'cannot list the website files'
tracked_extra=''
if [ -z "${WEBSITE_DIR:-}" ]; then
  if tracked="$(git -C "$root" -c core.quotepath=off ls-files website/)"; then
    tracked_extra="$(printf '%s\n' "$tracked" | sed 's|^website/||' | extra_files)"
  else
    fail 'git ls-files failed'
  fi
fi
if [ -z "$disk_extra" ] && [ -z "$tracked_extra" ]; then
  pass 'website holds only the allowed files'
else
  fail "website holds files outside the allowed list: $(printf '%s %s' "$disk_extra" "$tracked_extra" | tr '\n' ' ')"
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
    rel = ""; href = ""
    for (i = 2; i <= NF; i++) {
      eq = index($i, "=")
      k = substr($i, 1, eq - 1); v = substr($i, eq + 1)
      if (k == "rel") rel = tolower(v)
      if (k == "href") href = v
    }
    m = split(rel, t, " "); sheet = 0
    for (j = 1; j <= m; j++) if (t[j] == "stylesheet") sheet = 1
    if (!sheet) next
    h = href; sub(/^\.\//, "", h)
    if (h == "styles.css" || h == "/styles.css" || h ~ /^https:\/\/fonts\.googleapis\.com\//) next
    printf "[%s] ", href
  }')"
if [ -z "$bad" ]; then
  pass 'stylesheets are local or Google Fonts'
else
  fail "stylesheet from another source: $bad"
fi

# A base href moves every relative URL, so "styles.css" would not be local.
bad="$(printf '%s\n' "$dump" | awk -F'\t' '
  $1 == "base" { for (i = 2; i <= NF; i++) if ($i ~ /^href=/) print $i }')"
if [ -z "$bad" ]; then
  pass 'no base tag has href'
else
  fail "base tag sets href: $bad"
fi

# The social card is a PNG: signature, IHDR chunk (length 13, type IHDR), then
# width and height.
w=0
h=0
sig=''
ihdrlen=''
ihdr=''
# shellcheck disable=SC2046
set -- $(od -An -tu1 -N24 "$png" 2>/dev/null)
if [ "$#" -eq 24 ]; then
  sig="$1 $2 $3 $4 $5 $6 $7 $8"
  ihdrlen="$9 ${10} ${11} ${12}"
  ihdr="${13} ${14} ${15} ${16}"
  w=$((${17} * 16777216 + ${18} * 65536 + ${19} * 256 + ${20}))
  h=$((${21} * 16777216 + ${22} * 65536 + ${23} * 256 + ${24}))
fi
if [ "$sig" = '137 80 78 71 13 10 26 10' ]; then
  pass 'og.png has the PNG signature'
else
  fail "og.png signature is '$sig'"
fi
if [ "$ihdrlen" = '0 0 0 13' ] && [ "$ihdr" = '73 72 68 82' ]; then
  pass 'og.png starts with an IHDR chunk of length 13'
else
  fail "og.png first chunk is length '$ihdrlen' type '$ihdr', want 0 0 0 13 and IHDR"
fi
if [ "$w" -eq 1200 ] && [ "$h" -eq 630 ]; then
  pass 'og.png is 1200x630'
else
  fail "og.png is ${w}x${h}, want 1200x630"
fi

# The meta tags say the same size.
if meta_is og:image:width "$w" && meta_is og:image:height "$h"; then
  pass 'og:image size matches og.png'
else
  fail "og:image size is $(meta_show og:image:width)x$(meta_show og:image:height), og.png is ${w}x${h}"
fi

# Every image meta tag must point at og.png, and one must exist.
for name in og:image twitter:image; do
  if meta_ends_og_png "$name"; then
    pass "$name ends in /og.png"
  else
    fail "$name is '$(meta_show "$name")', want URLs ending in /og.png"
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
  # Insert line $1 before </head> in the copy.
  add_end() {
    printf '%s\n' "$1" >"$tmp/ins"
    awk '/<\/head>/ && !d { while ((getline l < ins) > 0) print l; d = 1 } { print }' \
      ins="$tmp/ins" "$v/index.html" >"$tmp/out" && mv "$tmp/out" "$v/index.html"
  }
  # Remove every meta tag named $1. This does not depend on attribute order.
  drop_meta() { sed_html "s|<meta[^>]*\"$1\"[^>]*>||g"; }
  # Give meta $1 the content $2.
  set_meta() {
    drop_meta "$1"
    add_head "<meta property=\"$1\" content=\"$2\">"
  }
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

  fresh; set_meta og:image:width 1201
  must_fail 'og:image:width mismatch'
  fresh; set_meta og:image:height 631
  must_fail 'og:image:height mismatch'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\261\000\000\002\166'
  set_meta og:image:width 1201
  must_fail 'PNG and meta width both 1201'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\015IHDR\000\000\004\260\000\000\002\167'
  set_meta og:image:height 631
  must_fail 'PNG and meta height both 631'
  fresh; drop_meta og:image:width
  must_fail 'missing og:image:width'
  fresh; set_meta og:image:width 12e2
  must_fail 'width in scientific notation'
  fresh; set_meta og:image:height 630.0
  must_fail 'height with a decimal point'
  fresh; drop_meta og:image:width; add_head '<meta content="1200" name="og:image:width">'
  must_pass 'size meta with content before name'

  fresh; drop_meta og:image; add_head '<meta data-property="og:image" content="https://ystack.yihanzhu.com/og.png">'
  must_fail 'og:image renamed to data-property'
  fresh; drop_meta og:image; add_head '<!-- <meta property="og:image" content="/og.png"> -->'
  must_fail 'og:image inside a comment'
  fresh; drop_meta og:image; add_head '<meta PROPERTY="OG:IMAGE" content="https://ystack.yihanzhu.com/og.png">'
  must_pass 'og:image with uppercase property'
  fresh; drop_meta og:image; add_head '<meta PROPERTY="OG:IMAGE" content="/wrong.jpg">'
  must_fail 'wrong og:image with uppercase property'
  fresh; drop_meta og:image; add_head '<meta property="og:image" content="/wrong.jpg" content="/og.png">'
  must_fail 'og:image with two content attributes'
  fresh; drop_meta og:image; add_head '<meta property="description" property="og:image" content="/og.png">'
  must_fail 'og:image only as a second property attribute'
  fresh; add_head '<meta property="og:image" content="/wrong.jpg" />'
  must_fail 'wrong og:image before the right one'
  fresh; add_end '<meta property="og:image" content="/wrong.jpg" />'
  must_fail 'wrong og:image after the right one'
  fresh; add_end '<meta property="og:image" content="">'
  must_fail 'empty og:image after the right one'
  fresh; add_end '<meta property="og:image">'
  must_fail 'og:image without content'
  fresh; add_end '<meta name="twitter:image" content="">'
  must_fail 'empty twitter:image after the right one'
  fresh; sed_html 's|\(<meta[^>]*"og:image"[^>]*>\)|<template>\1</template>|'
  must_fail 'og:image inside a template'
  fresh; sed_html 's|\(<meta[^>]*"twitter:image"[^>]*>\)|<template>\1</template>|'
  must_fail 'twitter:image inside a template'
  fresh; sed_html 's|\(<meta[^>]*"og:image"[^>]*>\)|<template shadowrootmode="open">\1</template>|'
  must_pass 'og:image inside a shadow-root template'
  fresh; sed_html 's|\(<meta[^>]*"twitter:image"[^>]*>\)|<template><template></template>\1</template>|'
  must_fail 'twitter:image inside a nested template'
  fresh; drop_meta og:image; add_head '<meta property="og:image" content="https://ystack.yihanzhu.com/blog.png">'
  must_fail 'og:image ends in blog.png'
  fresh; drop_meta twitter:image; add_head '<meta name="twitter:image" content="/og.jpg">'
  must_fail 'twitter:image ends in og.jpg'
  fresh; drop_meta twitter:image
  must_fail 'missing twitter:image'
  fresh; add_head '<meta content="/x.png" name="twitter:image">'
  must_fail 'wrong twitter:image before the right one'

  fresh; : >"$v/README.md
styles.css"
  must_fail 'file name with a newline'
  fresh; add_head "$(printf '<script\fsrc="/fixture.js"></script>')"
  must_fail 'script attributes split by a form feed'
  fresh; add_head "$(printf '<link rel="stylesheet"\fhref="/other.css">')"
  must_fail 'stylesheet attributes split by a form feed'
  fresh; add_end '<!-- old --!><script src="/fixture.js"></script>'
  must_fail 'script after a --!> comment end'
  fresh; add_end '<!--><script src="/fixture.js"></script>'
  must_fail 'script after an empty <!--> comment'
  fresh; add_end '<!---><script src="/fixture.js"></script>'
  must_fail 'script after an empty <!---> comment'
  fresh; add_end '<!-- <script src="/old.js"></script> --!><script>var a = 1;</script>'
  must_pass 'commented script closed by --!>'
  fresh; add_head '<link rel="style&#115;heet" href="/other.css">'
  must_fail 'stylesheet with a decimal reference in rel'
  fresh; add_head '<link rel="STYLE&#x53;HEET" href="/other.css">'
  must_fail 'stylesheet with a hex reference in rel'
  fresh; add_head '<link rel="icon&#32;stylesheet" href="/other.css">'
  must_fail 'stylesheet after a space reference in rel'
  fresh; add_head '<base href="https://example.invalid/">'
  must_fail 'base href'
  fresh; add_end '<BASE HREF=/x/>'
  must_fail 'base href in capitals'
  fresh; add_head '<base target="_blank">'
  must_pass 'base without href'
  fresh; add_head '<template><base href="https://example.invalid/"><script src="/x.js"></script></template>'
  must_pass 'inert template with base and script'
  fresh; add_head '<template shadowrootmode=open><script src="/x.js"></script></template>'
  must_fail 'script in a shadow-root template'
  fresh; add_head '<template><template></template><script src="/x.js"></script></template>'
  must_pass 'script in a nested template'
  fresh; add_head '<template></template><script src="/x.js"></script>'
  must_fail 'script after a closed template'
  fresh; add_head '<template></TEMPLATE ><script src="/x.js"></script>'
  must_fail 'script after an end tag with a space'
  fresh; add_head '<script>const sample = "</scripture><link rel=stylesheet href=/other.css>";</script>'
  must_pass 'markup after </scripture in an inline script'
  fresh; add_head '<style>a::after { content: "</styles><script src=x>" }</style>'
  must_pass 'markup after </styles in a style block'
  fresh; sed_html 's|href="styles.css"|href="/styles.css"|'
  must_pass 'local stylesheet as /styles.css'
  fresh; sed_html 's|href="styles.css"|href="//styles.css"|'
  must_fail 'stylesheet from //styles.css'
  fresh; sed_html 's|href="styles.css"|href="/x/styles.css"|'
  must_fail 'stylesheet from /x/styles.css'
  fresh; head_png '\211PNG\r\n\032\n\000\000\000\000IHDR\000\000\004\260\000\000\002\166'
  must_fail 'PNG with IHDR length 0'
  fresh; head_png '\211PNG\r\n\032\n\001\000\000\015IHDR\000\000\004\260\000\000\002\166'
  must_fail 'PNG with IHDR length 16777229'
fi

[ "$failures" -eq 0 ]
