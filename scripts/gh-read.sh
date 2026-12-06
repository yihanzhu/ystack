#!/bin/bash
# The owner-only reader lives in the layer-pass skill, so it travels with the kit.
# This path stays for the hook message and AGENTS.md. It sets ystack's owner.
# An --owner from the caller comes later on the line and wins.
exec "$(dirname "$0")/../kit/skills/ystack-layer-pass/gh-read.sh" --owner yihanzhu "$@"
