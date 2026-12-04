#!/bin/bash
# gitleaks over the STAGED changes, at every commit, and it FAILS when gitleaks is not installed
# (the older pre-commit snippet only warned, so a missing tool meant no scan). Installed with
# --with=secrets-plus. History is scanned separately by security-scan.slow.sh and trufflehog.slow.sh.
#   .claude/gitleaks-command   one line; run as-is when present (it must exit non-zero on a finding)
# Accept a known false positive by FINGERPRINT in .gitleaksignore, never by path.
# Exit: 0 clean (or nothing staged) - 1 a secret was found, or gitleaks is missing
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "secrets-staged: not inside a git repository" >&2; exit 1; }
git diff --cached --quiet 2>/dev/null && { echo "secrets-staged: nothing staged"; exit 0; }
if [ -f .claude/gitleaks-command ]; then CMD=$(cat .claude/gitleaks-command)
else
  command -v gitleaks >/dev/null 2>&1 || { echo "secrets-staged: gitleaks is not installed, so the staged changes cannot be scanned (brew install gitleaks), or set .claude/gitleaks-command" >&2; exit 1; }
  if gitleaks protect --help >/dev/null 2>&1; then CMD="gitleaks protect --staged --redact --no-banner"
  else CMD="gitleaks git --staged --redact --no-banner"; fi
fi
echo "secrets-staged: $CMD"
sh -c "$CMD" || { echo "secrets-staged: FAILED - a likely secret is staged. Remove it and rotate it (it is in your shell history and editor buffers now)." >&2; exit 1; }
echo "secrets-staged: ok"
exit 0
