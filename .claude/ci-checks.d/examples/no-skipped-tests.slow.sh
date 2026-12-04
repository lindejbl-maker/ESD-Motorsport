#!/bin/bash
# No silently skipped tests, ENFORCED locally. Opt-in: install with --with=no-skips, or copy
# this file to .claude/ci-checks.d/35-no-skipped-tests.slow.sh. A *.slow.sh check runs in
# the full local CI, the pre-push hook and any hosted CI, not on every commit. A green run
# that skipped tests proves nothing (TESTING_HANDOFF.md section 5).
# It FAILS when it finds a skipped test AND when it cannot tell (no output, unparseable
# output, tests failing): a counter that treats "no answer" as "zero skipped" is how this
# kind of check silently passes.
# What runs (first match):
#   .claude/skipped-tests-command   one line; must exit non-zero if any test was skipped
#   Node    vitest (--reporter=json) or jest (--json); counts skipped, pending and todo
#   Python  pytest -q -rs; reads the "N skipped" summary and needs a passed/failed summary
#   Go      go test ./... -v; counts "--- SKIP"
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "no-skips: not inside a git repository" >&2; exit 1; }
fail() { echo "no-skips: $*" >&2; exit 1; }
verdict() { # verdict <count>
  case $1 in ''|*[!0-9]*) fail "could not count skipped tests (got '$1')" ;; esac
  [ "$1" -eq 0 ] || fail "$1 test(s) skipped - a green run that skipped tests proves nothing"
  echo "no-skips: 0 skipped"; exit 0
}
if [ -f .claude/skipped-tests-command ]; then
  CMD=$(cat .claude/skipped-tests-command); echo "no-skips: $CMD"; sh -c "$CMD"; exit $?
fi
if [ -f package.json ]; then
  has_dep() { jq -e --arg d "$1" '(.dependencies[$d] // .devDependencies[$d]) != null' package.json >/dev/null 2>&1; }
  if has_dep vitest || ls vitest.config.* >/dev/null 2>&1; then RUNNER="npx vitest run --reporter=json"
  elif has_dep jest || ls jest.config.* >/dev/null 2>&1; then RUNNER="npx jest --json"
  else fail "package.json has neither vitest nor jest - set .claude/skipped-tests-command"
  fi
  OUT=$(sh -c "$RUNNER" 2>/dev/null) || fail "'$RUNNER' failed, so skips cannot be counted (fix the failing tests first)"
  N=$(printf '%s\n' "$OUT" | sed -n '/^{/,$p' | jq '[.testResults[].assertionResults[] | select(.status=="skipped" or .status=="pending" or .status=="todo")] | length' 2>/dev/null)
  verdict "$N"
elif [ -f pyproject.toml ] || [ -f pytest.ini ] || [ -f setup.cfg ]; then
  OUT=$(pytest -q -rs 2>&1) || fail "pytest failed, so skips cannot be counted (fix the failing tests first)"
  printf '%s\n' "$OUT" | grep -Eq '[0-9]+ (passed|failed)' || fail "pytest printed no passed/failed summary, so skips cannot be counted"
  N=$(printf '%s\n' "$OUT" | grep -Eo '[0-9]+ skipped' | head -1 | grep -Eo '[0-9]+'); verdict "${N:-0}"
elif [ -f go.mod ]; then
  OUT=$(go test ./... -v 2>&1) || fail "go test failed, so skips cannot be counted (fix the failing tests first)"
  printf '%s\n' "$OUT" | grep -Eq '^(=== RUN|--- (PASS|FAIL|SKIP)|ok[[:space:]])' || fail "go test printed no test results, so skips cannot be counted"
  verdict "$(printf '%s\n' "$OUT" | grep -c -- '--- SKIP')"
else
  fail "no test runner detected (package.json, pytest config or go.mod) - set .claude/skipped-tests-command"
fi
