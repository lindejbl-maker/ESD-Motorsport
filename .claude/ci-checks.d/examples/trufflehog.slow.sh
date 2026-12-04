#!/bin/bash
# TruffleHog, ENFORCED locally: finds credentials in the git history AND checks whether each one is still LIVE
# by calling the issuing service (so a revoked test key is not a finding and a live one is). Opt-in:
# install with --with=secrets-plus, or copy this file to .claude/ci-checks.d/26-trufflehog.slow.sh.
# Runs in the full local CI, before a push and in hosted CI. It FAILS, never skips, when trufflehog is missing.
# Verification sends the found credential to its provider's API (that is how "live" is known); do not run this
# on a repository whose history holds secrets you would not send to those services.
#   .claude/trufflehog-command   one line; wins if present (it must exit non-zero on a finding)
# With no commits yet it scans the working tree instead.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "trufflehog: not inside a git repository" >&2; exit 1; }
fail() { echo "trufflehog: $*" >&2; exit 1; }
if [ -f .claude/trufflehog-command ]; then CMD=$(cat .claude/trufflehog-command)
else
  command -v trufflehog >/dev/null 2>&1 || fail "trufflehog is not installed (brew install trufflehog), or set .claude/trufflehog-command"
  if git rev-parse -q --verify HEAD >/dev/null 2>&1; then CMD="trufflehog git file://. --only-verified --fail --no-update"
  else CMD="trufflehog filesystem . --only-verified --fail --no-update"; fi
fi
echo "trufflehog: $CMD"
sh -c "$CMD" || fail "FAILED: a live credential was found (rotate it, then remove it from history)"
echo "trufflehog: ok"
exit 0
