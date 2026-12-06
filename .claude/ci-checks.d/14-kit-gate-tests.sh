#!/bin/bash
# Runs the tests for the vendored Kit gate scripts (recorder lanes, proof check, guard, parallel runner, pin check, advisory checks).
# They build throwaway repositories under a private temp folder and touch nothing of this repository's own gate state.
# The harness lives outside the guard's gate-file list, so its sha256 is pinned HERE (this file is gated: editing it asks the user). Changing the
# harness therefore needs a deliberate edit of the pin below: `shasum -a 256 tests/kit/run-kit-gate-tests.sh`.
PIN=6f405af99d958b899945709563c4f47d5ea9a1885d24320221f0b606bdb2126b
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "kit-gate-tests: not inside a git repository" >&2; exit 1; }
unset KIT_GATE_TEST_REPO   # a per-commit run always tests this repository's own scripts, never another copy named in the environment
H=tests/kit/run-kit-gate-tests.sh
[ -f "$H" ] && [ ! -L "$H" ] || { echo "kit-gate-tests: $H is missing or a symlink" >&2; exit 1; }
[ "$(shasum -a 256 "$H" | cut -d' ' -f1)" = "$PIN" ] || { echo "kit-gate-tests: $H does not match the sha256 pinned in $0; if the change is intended, update PIN (shasum -a 256 $H)" >&2; exit 1; }
exec bash "$H"
