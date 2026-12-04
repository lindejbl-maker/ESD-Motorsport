#!/bin/bash
# UI / end-to-end tests with Playwright, ENFORCED. Opt-in: install with --with=e2e, or
# copy this file to .claude/ci-checks.d/30-e2e.slow.sh. A *.slow.sh check runs in the full
# local CI (scripts/ci-local.sh, the pre-push hook, hosted CI), not on every commit.
# Enabling it means UI tests must exist, so it FAILS - never silently skips - when there
# is no Playwright config or when Playwright discovers zero tests.
# What runs:
#   .claude/e2e-command   one line; run as-is (no discovery) if present
#   otherwise: a playwright.config.{js,ts,mjs,cjs} at the repo root or in e2e/ (or tests/e2e/),
#   at least one test listed by `npx playwright test --list`, then `npx playwright test`
#   from that directory.
# One-time setup it does NOT do: `npx playwright install --with-deps chromium`.
# Playwright can also check layout and accessibility (toHaveScreenshot(), axe-core); those
# are tests you write, and this check runs whatever your suite contains.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "e2e: not inside a git repository" >&2; exit 1; }
fail() { echo "e2e: $*" >&2; exit 1; }
if [ -f .claude/e2e-command ]; then
  CMD=$(cat .claude/e2e-command); echo "e2e: $CMD"; sh -c "$CMD"; exit $?
fi
DIR=""
for d in . e2e tests/e2e; do
  for c in playwright.config.js playwright.config.ts playwright.config.mjs playwright.config.cjs; do
    [ -f "$d/$c" ] && { DIR=$d; break 2; }
  done
done
[ -n "$DIR" ] || fail "no playwright.config.* at the repo root, e2e/ or tests/e2e/ - UI tests are enabled but there is nothing to run (add Playwright, or set .claude/e2e-command)"
cd "$DIR" || exit 1
LIST=$(npx playwright test --list 2>&1) || { printf '%s\n' "$LIST" >&2; fail "'playwright test --list' failed (is Playwright installed? one-time: npx playwright install --with-deps chromium)"; }
N=$(printf '%s\n' "$LIST" | sed -n 's/^Total: \([0-9][0-9]*\) test.*/\1/p' | head -1)
[ -n "$N" ] || N=$(printf '%s\n' "$LIST" | grep -c ' › ')
[ "${N:-0}" -gt 0 ] || fail "Playwright discovered 0 tests - UI tests are enabled but none exist"
echo "e2e: $N Playwright test(s) in ${DIR}"
npx playwright test
