#!/bin/bash
# HTTP security headers and cookie flags of a running TEST deployment, ENFORCED locally, with plain curl (no Docker).
# Opt-in: install with --with=web, or copy this file to .claude/ci-checks.d/36-security-headers.slow.sh. Runs in the
# full local CI and before a push. It FAILS, never skips, when the URL is missing or the site does not answer.
#   .claude/headers-url       the URL to check, one line. If absent, .claude/dast-url is used, with host.docker.internal
#                             rewritten to localhost (that name only resolves inside Docker). Run it against a TEST site.
#   .claude/required-headers  one header name per line (# comments) replacing the default list:
#                             content-security-policy, x-content-type-options (must be nosniff), referrer-policy,
#                             strict-transport-security (https only). Plus frame protection: x-frame-options or a CSP
#                             frame-ancestors directive (always required).
# Every Set-Cookie must carry HttpOnly and SameSite, and Secure when the URL is https.
# This inspects what the server SENDS for the one URL; it cannot tell whether a policy is a good one (a CSP of
# `default-src *` is present, and weak). The ZAP baseline looks deeper.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "headers: not inside a git repository" >&2; exit 1; }
fail() { echo "headers: $*" >&2; exit 1; }
URL=""
for f in .claude/headers-url .claude/dast-url; do
  [ -r "$f" ] && { URL=$(sed 's/#.*//' "$f" | tr -d '[:space:]' | sed -n '1p'); [ -n "$URL" ] && break; }
done
[ -n "$URL" ] || fail "no URL: put the address of a TEST deployment in .claude/headers-url (or .claude/dast-url)"
URL=$(printf '%s' "$URL" | sed 's#//host.docker.internal#//localhost#')
case $URL in http://*|https://*) ;; *) fail "the URL must start with http:// or https:// (found '$URL')" ;; esac
command -v curl >/dev/null 2>&1 || fail "curl is not installed"
HEAD=$(curl -sS -D - -o /dev/null --max-time 20 "$URL" 2>&1) || fail "could not fetch $URL: $(printf '%s' "$HEAD" | tail -1) (is the test deployment running?)"
HEAD=$(printf '%s' "$HEAD" | tr -d '\r')
hdr() { printf '%s\n' "$HEAD" | grep -i "^$1:" | head -1; }
BAD=""
need() { BAD="$BAD
  $1"; }
REQ=""
if [ -r .claude/required-headers ]; then REQ=$(sed 's/#.*//; s/[[:space:]]//g' .claude/required-headers | grep -v '^$' | tr 'A-Z' 'a-z' || true)
else REQ="content-security-policy
x-content-type-options
referrer-policy"; case $URL in https://*) REQ="$REQ
strict-transport-security" ;; esac; fi
for h in $REQ; do [ -n "$(hdr "$h")" ] || need "missing header: $h"; done
X=$(hdr x-content-type-options); [ -z "$X" ] || printf '%s' "$X" | grep -iq nosniff || need "x-content-type-options is not nosniff"
if [ -z "$(hdr x-frame-options)" ] && ! hdr content-security-policy | grep -iq 'frame-ancestors'; then need "no frame protection: send x-frame-options or a CSP frame-ancestors directive"; fi
while IFS= read -r c; do
  [ -n "$c" ] || continue
  printf '%s' "$c" | grep -iq 'httponly' || need "cookie without HttpOnly: $(printf '%s' "$c" | cut -d= -f1 | cut -d: -f2-)"
  printf '%s' "$c" | grep -iq 'samesite' || need "cookie without SameSite: $(printf '%s' "$c" | cut -d= -f1 | cut -d: -f2-)"
  case $URL in https://*) printf '%s' "$c" | grep -iq 'secure' || need "cookie without Secure: $(printf '%s' "$c" | cut -d= -f1 | cut -d: -f2-)" ;; esac
done <<EOC
$(printf '%s\n' "$HEAD" | grep -i '^set-cookie:' || true)
EOC
if [ -n "$BAD" ]; then echo "headers: FAILED for $URL:$BAD" >&2; exit 1; fi
echo "headers: ok for $URL"
exit 0
