#!/bin/bash
# Runs the tests of the merge gate in template/.github and of scripts/gate-setup.sh.
# They start many processes, so the parts run at the same time.
set -u
root=$(git rev-parse --show-toplevel) || exit 1
pids=() status=0
for job in gate_test.py:5 gate_setup_test.py:3; do
  parts=${job#*:}
  for ((part = 0; part < parts; part++)); do
    python3 -I "$root/tests/${job%:*}" "$part" "$parts" &
    pids+=($!)
  done
done
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit "$status"
