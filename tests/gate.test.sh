#!/bin/bash
# Runs the tests of the merge gate that a new codebase gets from template/.github/gate.
# The tests make many Git repositories, so six parts run at the same time.
set -u
root=$(git rev-parse --show-toplevel) || exit 1
parts=6 pids=() status=0
for ((i = 0; i < parts; i++)); do
  python3 -I "$root/tests/gate_test.py" "$i" "$parts" &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit "$status"
