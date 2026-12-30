#!/bin/bash
# Makes the folder of a new product: its checks, its merge gate and the rules for agents.
#
#   scripts/new-product.sh FOLDER NAME
#
# NAME is the name of the product, such as "Snow Watch". FOLDER must not exist yet. The
# files come from the checked-out commit of ystack. The new repository has no commit yet,
# because SPEC.md is still missing. The script changes nothing outside FOLDER, and nothing
# on GitHub. kit/skills/ystack-factory/SKILL.md says what comes next.
set -euo pipefail

stop() { echo "new-product.sh: $1" >&2; exit 2; }
[ $# -eq 2 ] || stop "usage: new-product.sh FOLDER NAME"
folder=$1 name=$2
[[ $name =~ ^[A-Za-z0-9]([A-Za-z0-9\ ._-]*[A-Za-z0-9])?$ ]] || stop "use letters, digits, spaces, dots and - in the name."
ystack=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

mkdir -- "$folder" || stop "cannot make a new folder there."
folder=$(cd -- "$folder" && pwd)
git -C "$ystack" archive HEAD:template | tar -x -C "$folder"
# The same scanner as in ystack. The template holds no second copy that could get old.
git -C "$ystack" archive HEAD:scripts check-public.sh get-gitleaks.sh | tar -x -C "$folder/.github"
for file in AGENTS.md README.md; do
  text=$(cat "$folder/$file")
  printf '%s\n' "${text//PRODUCT/$name}" > "$folder/$file"
done
# This file is not in the template, because Claude Code would load it in ystack too.
echo '@AGENTS.md' > "$folder/CLAUDE.md"
git init --quiet --initial-branch=main "$folder"
echo "Made $folder. SPEC.md is next."
