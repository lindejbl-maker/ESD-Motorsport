#!/bin/bash
# The Kit's three cheap advisory rules, run as one project check by scripts/ci-local.sh (and so by the pre-commit hook and a hosted job that calls it):
#   scripts/check-audit-freshness.sh   an audit recorded in .claude/audit-cadence is overdue
#   scripts/check-pr-template.sh       a GitHub repository without a pull request template
#   scripts/check-allowlist-expiry.sh  an allowlist entry whose expires: date has passed
# Installed in every install as .claude/ci-checks.d/12-kit-advisory.sh. Every script runs even when an earlier one fails; the exit code is the verdict.
# Each script says "SKIPPED" and passes when the rule does not apply here. Delete this file to turn all three off (the doctor then reports it as missing).
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "kit-advisory: not inside a git repository" >&2; exit 1; }
RC=0
for c in audit-freshness pr-template allowlist-expiry; do
  if [ -f "scripts/check-$c.sh" ]; then bash "scripts/check-$c.sh" || RC=1
  else echo "kit-advisory: scripts/check-$c.sh is missing (re-run the installer)" >&2; RC=1; fi
done
exit "$RC"
