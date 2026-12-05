#!/bin/bash
# OWASP ZAP baseline scan of a RUNNING test deployment, ENFORCED locally. Opt-in: install with
# --with=dast (not part of `all`: it needs a URL and Docker), or copy this file to
# .claude/ci-checks.d/29-dast-zap.slow.sh. It runs in the full local CI and before a push, not on every commit.
# It looks at what a running app actually does: missing security headers, cookie flags, information
# leaks, some authentication and configuration problems (OWASP A05, A07 and parts of A01-A03). It is a
# PASSIVE baseline (it crawls and inspects responses; it does not attack). Point it ONLY at a test or staging
# deployment you own, never at production and never at someone else's site.
#   .claude/dast-url      one line: the URL of the test deployment (http:// or https://). Required.
#   .claude/dast-strict   if this file exists, ZAP warnings fail the check too; otherwise only failures do.
# It FAILS, never skips, when the URL or Docker is missing: enabling it means you want the scan.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "dast: not inside a git repository" >&2; exit 1; }
fail() { echo "dast: $*" >&2; exit 1; }
[ -r .claude/dast-url ] || fail "no .claude/dast-url: put the URL of a TEST deployment (one line) in it, or turn this check off by deleting 29-dast-zap.slow.sh"
URL=$(sed 's/#.*//' .claude/dast-url | tr -d '[:space:]' | sed -n '1p')
case $URL in http://*|https://*) ;; *) fail ".claude/dast-url must start with http:// or https:// (found '$URL')" ;; esac
command -v docker >/dev/null 2>&1 || fail "docker is not installed (the scan runs ZAP in a container)"
echo "dast: ZAP baseline against $URL"
docker run --rm -t ghcr.io/zaproxy/zaproxy:stable zap-baseline.py -t "$URL" -m 2
RC=$?
case $RC in
  0) echo "dast: ok" ;;
  2) if [ -f .claude/dast-strict ]; then fail "ZAP reported warnings and .claude/dast-strict is set"; fi
     echo "dast: ok, with warnings (create .claude/dast-strict to fail on them)" ;;
  *) fail "ZAP baseline failed (exit $RC)" ;;
esac
exit 0
