#!/bin/bash
# Runs the tests of the merge gate in template/.github and of scripts/gate-setup.sh.
# They start many processes, so the parts run at the same time.
set -u
root=$(git rev-parse --show-toplevel) || exit 1
pids=() status=0
for file in gate_test.py gate_setup_test.py; do
  for part in 0 1 2 3 4; do
    python3 -I "$root/tests/$file" "$part" 5 &
    pids+=($!)
  done
done
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit "$status"
