#!/bin/bash
# Companion to reviewer-canary.heavy.sh: fails when no passing canary run is on record or the last one is too old.
# Fast, so it can run in the pre-push hook and the full local CI. Opt-in with --with=canary (copied to
# .claude/ci-checks.d/51-canary-fresh.slow.sh). The record is .claude/.canary-last-run, written ONLY by a passing
# reviewer-canary.heavy.sh; the guard hook blocks agent writes to it. Maximum age: 30 days, or the number of days in
# .claude/canary/max-age-days. A record dated in the future is refused (clock error or tampering).
# The fix is always the same: run `bash .claude/ci-checks.d/50-reviewer-canary.heavy.sh` (about ten minutes, billed) and push again.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "canary-fresh: not inside a git repository" >&2; exit 1; }
fail() { echo "canary-fresh: $* Run: bash .claude/ci-checks.d/50-reviewer-canary.heavy.sh" >&2; exit 1; }
MAX=30
if [ -r .claude/canary/max-age-days ]; then
  V=$(sed 's/#.*//' .claude/canary/max-age-days | tr -d '[:space:]')
  printf '%s' "$V" | grep -Eq '^[0-9]+$' && [ "$V" -gt 0 ] && MAX=$V
fi
[ -r .claude/.canary-last-run ] || fail "no passing reviewer canary run is on record."
EPOCH=$(sed -n 's/^epoch=//p' .claude/.canary-last-run | head -1)
printf '%s' "$EPOCH" | grep -Eq '^[0-9]+$' || fail "the canary record is unreadable."
NOW=$(date +%s)
[ "$EPOCH" -le "$((NOW + 300))" ] || fail "the canary record is dated in the future."
AGE=$(( (NOW - EPOCH) / 86400 ))
[ "$AGE" -le "$MAX" ] || fail "the last passing canary run was $AGE days ago (limit $MAX)."
echo "canary-fresh: last passing run $AGE day(s) ago (limit $MAX)"
