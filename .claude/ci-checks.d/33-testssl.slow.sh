#!/bin/bash
# testssl.sh, ENFORCED locally: checks the TLS configuration of a running TEST deployment for weak protocols and
# ciphers, bad certificates and known TLS vulnerabilities (Heartbleed, ROBOT, ...). Opt-in: install with --with=dast-plus
# (not part of `all` or `security-max`), or copy this file to .claude/ci-checks.d/33-testssl.slow.sh. Runs in the full
# local CI and before a push, in Docker (drwetter/testssl.sh). It only applies to an https:// URL: for http:// there is
# no TLS to test, so it passes with a note. It FAILS, never skips, when the URL or Docker is missing. Only HIGH and worse
# findings fail it. Point it ONLY at a deployment you own.
#   .claude/dast-url   the URL of the test deployment (shared with the other scans)
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "testssl: not inside a git repository" >&2; exit 1; }
fail() { echo "testssl: $*" >&2; exit 1; }
[ -r .claude/dast-url ] || fail "no .claude/dast-url: put the URL of a TEST deployment (one line) in it, or turn this check off by deleting its file in .claude/ci-checks.d/"
URL=$(sed 's/#.*//' .claude/dast-url | tr -d '[:space:]' | sed -n '1p')
case $URL in http://*|https://*) ;; *) fail ".claude/dast-url must start with http:// or https:// (found '$URL')" ;; esac
command -v docker >/dev/null 2>&1 || fail "docker is not installed (the scanner runs in a container)"
case $URL in https://*) ;; *) echo "testssl: $URL is not https, so there is no TLS to test (note, not a failure)"; exit 0 ;; esac
echo "testssl: checking TLS of $URL"
docker run --rm drwetter/testssl.sh --quiet --color 0 --severity HIGH "$URL"
RC=$?
[ "$RC" -eq 0 ] || fail "FAILED: testssl.sh reported HIGH or worse findings (exit $RC)"
echo "testssl: ok"
exit 0
