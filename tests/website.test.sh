#!/bin/bash
# Holds the website rules from website/README.md: a static page with no build
# step and no dependencies, and a 1200x630 raster social card.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
site="$root/website"
html="$site/index.html"
png="$site/og.png"
failures=0

pass() { echo "ok - $1"; }
fail() {
  echo "not ok - $1"
  failures=$((failures + 1))
}

# Join the page into one line so a tag may span lines.
flat() { tr '\n\r\t' '   ' <"$html"; }

# Print the opening tags named $1, one for each line.
tags() { flat | grep -oiE "<$1([[:space:]][^>]*)?>"; }

# Print the value of attribute $1 in the tag on stdin. Quote style and
# attribute order vary.
attr() {
  sed -nE \
    -e "s/.*[[:space:]]$1[[:space:]]*=[[:space:]]*\"([^\"]*)\".*/\1/p" \
    -e "s/.*[[:space:]]$1[[:space:]]*=[[:space:]]*'([^']*)'.*/\1/p"
}

# Print the content of the meta tag whose property or name is $1.
meta() {
  tags meta | grep -iE "(property|name)[[:space:]]*=[[:space:]]*[\"']$1[\"']" | attr content
}

# Files on disk and tracked files must match the allowed list.
allowed='README.md index.html styles.css favicon.svg og.png'
files="$( (
  git -C "$root" ls-files website/ 2>/dev/null | sed 's|^website/||'
  (cd "$site" && find . -type f | sed 's|^\./||')
) | sort -u)"
extra=''
for f in $files; do
  case " $allowed " in
    *" $f "*) ;;
    *) extra="$extra $f" ;;
  esac
done
if [ -z "$extra" ]; then
  pass 'website holds only the allowed files'
else
  fail "website holds files outside the allowed list:$extra"
fi

# No script from a URL.
bad="$(tags script | grep -iE '[[:space:]]src[[:space:]]*=')"
if [ -z "$bad" ]; then
  pass 'no script tag has src'
else
  fail "script tag loads a file: $bad"
fi

# Stylesheets: the local file or Google Fonts only.
bad=''
while IFS= read -r tag; do
  [ -n "$tag" ] || continue
  printf '%s' "$tag" | grep -qiE "[[:space:]]rel[[:space:]]*=[[:space:]]*[\"'][^\"']*stylesheet" || continue
  href="$(printf '%s' "$tag" | attr href)"
  case "$href" in
    styles.css | https://fonts.googleapis.com/*) ;;
    *) bad="$bad [$href]" ;;
  esac
done <<EOF2
$(tags link)
EOF2
if [ -z "$bad" ]; then
  pass 'stylesheets are local or Google Fonts'
else
  fail "stylesheet from another source:$bad"
fi

# The social card is a PNG of 1200x630 and the meta tags say so.
sig="$(od -An -tu1 -N8 "$png" 2>/dev/null | tr -s ' ' | sed 's/^ //;s/ $//')"
if [ "$sig" = '137 80 78 71 13 10 26 10' ]; then
  pass 'og.png has the PNG signature'
else
  fail "og.png signature is '$sig'"
fi

w=0
h=0
if read -r a b c d e f g i <<<"$(od -An -tu1 -j16 -N8 "$png" 2>/dev/null)" && [ -n "${i:-}" ]; then
  w=$((a * 16777216 + b * 65536 + c * 256 + d))
  h=$((e * 16777216 + f * 65536 + g * 256 + i))
fi
if [ "$w" -eq 1200 ] && [ "$h" -eq 630 ]; then
  pass 'og.png is 1200x630'
else
  fail "og.png is ${w}x${h}, want 1200x630"
fi

mw="$(meta og:image:width)"
mh="$(meta og:image:height)"
if [ "$mw" = "$w" ] && [ "$mh" = "$h" ]; then
  pass 'og:image size matches og.png'
else
  fail "og:image size is ${mw}x${mh}, og.png is ${w}x${h}"
fi

for name in og:image twitter:image; do
  url="$(meta "$name")"
  case "$url" in
    */og.png) pass "$name ends in /og.png" ;;
    *) fail "$name is '$url', want a URL ending in /og.png" ;;
  esac
done

[ "$failures" -eq 0 ]
