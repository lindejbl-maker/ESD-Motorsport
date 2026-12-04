#!/bin/bash
# Code-coverage floor, ENFORCED. Opt-in: install with --with=coverage, or copy this file
# to .claude/ci-checks.d/20-coverage.slow.sh. A *.slow.sh check runs in the full local CI
# (scripts/ci-local.sh, the pre-push hook, hosted CI), not on every commit.
# Enabling it means you want a floor, so it FAILS - never silently skips - when it
# cannot enforce one.
# What runs (first match):
#   .claude/coverage-command   one line; must exit non-zero when coverage is below the floor
#   Node     package.json script "test:coverage", else vitest, else jest, with --coverage.
#            The floor is the project's OWN threshold config (vitest coverage.thresholds,
#            jest coverageThreshold, nyc/c8 check-coverage). A coverage run with no threshold
#            passes vacuously, so this FAILS when none is configured.
#   Python   pytest --cov --cov-fail-under=<floor> (needs pytest-cov)
#   Go       go test -coverprofile; the total is compared with <floor>
# <floor> = the percentage in .claude/coverage-floor (one number; # comments allowed).
# It is a RATCHET: set it at measured reality, raise it as coverage grows, never lower it
# without a comment saying why. Coverage measures what ran, not how good the assertions
# are; see MUTATION_TESTING.md for that.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "coverage: not inside a git repository" >&2; exit 1; }
fail() { echo "coverage: $*" >&2; exit 1; }
FLOOR=""
[ -r .claude/coverage-floor ] && FLOOR=$(sed 's/#.*//' .claude/coverage-floor | tr -d '[:space:]')
printf '%s' "$FLOOR" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || FLOOR=""
need_floor() { [ -n "$FLOOR" ] || fail "$1 needs a floor: put a percentage (e.g. 80) in .claude/coverage-floor"; }

if [ -f .claude/coverage-command ]; then
  CMD=$(cat .claude/coverage-command)
elif [ -f package.json ]; then
  PM=npm; [ -f pnpm-lock.yaml ] && PM=pnpm; [ -f yarn.lock ] && PM=yarn
  has_dep() { jq -e --arg d "$1" '(.dependencies[$d] // .devDependencies[$d]) != null' package.json >/dev/null 2>&1; }
  if jq -e '.scripts["test:coverage"]' package.json >/dev/null 2>&1; then CMD="$PM run test:coverage"
  elif has_dep vitest || ls vitest.config.* >/dev/null 2>&1; then CMD="npx vitest run --coverage"
  elif has_dep jest || ls jest.config.* >/dev/null 2>&1; then CMD="npx jest --coverage"
  else fail "package.json has no test:coverage script, vitest or jest - set .claude/coverage-command"
  fi
  # a coverage run with no threshold passes vacuously: insist one is configured
  if ! cat package.json vitest.config.* jest.config.* .nycrc* .c8rc* 2>/dev/null | grep -Eq 'thresholds|coverageThreshold|check-coverage|fail-under'; then
    fail "no coverage threshold is configured (vitest coverage.thresholds / jest coverageThreshold / nyc check-coverage), so a run would pass at any coverage - add one, or set .claude/coverage-command"
  fi
elif [ -f pyproject.toml ] || [ -f pytest.ini ] || [ -f setup.cfg ]; then
  need_floor "pytest"; CMD="pytest --cov --cov-fail-under=$FLOOR -q"
elif [ -f go.mod ]; then
  need_floor "go"
  PROFILE=$(mktemp); trap 'rm -f "$PROFILE"' EXIT
  go test ./... -coverprofile="$PROFILE" >/dev/null || fail "go tests failed"
  TOTAL=$(go tool cover -func="$PROFILE" | awk '/^total:/{gsub("%","",$NF); print $NF}')
  [ -n "$TOTAL" ] || fail "could not read the total coverage from go tool cover"
  awk -v t="$TOTAL" -v f="$FLOOR" 'BEGIN{exit !(t+0 >= f+0)}' || fail "coverage $TOTAL% is below the floor $FLOOR%"
  echo "coverage: $TOTAL% (floor $FLOOR%)"; exit 0
else
  fail "no coverage command detected (no package.json, pytest config or go.mod) - set .claude/coverage-command"
fi
echo "coverage: $CMD"
sh -c "$CMD"
