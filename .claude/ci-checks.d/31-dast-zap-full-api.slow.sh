#!/bin/bash
# OWASP ZAP API scan and (optionally) FULL ACTIVE scan of a running TEST deployment, ENFORCED locally. Opt-in:
# install with --with=dast-plus (not part of `all` or `security-max`: it needs a URL, Docker and a running app), or
# copy this file to .claude/ci-checks.d/31-dast-zap-full-api.slow.sh. Runs in the full local CI and before a push.
# It FAILS, never skips, when the URL, Docker, or what to scan is missing.
#   .claude/dast-url      the URL of the test deployment (shared with the baseline scan)
#   .claude/dast-openapi  one line: a path to an OpenAPI/Swagger file in this repository, or a URL to one. When
#                         present, zap-api-scan.py tests every operation in it (injection, broken access, ...).
#   .claude/dast-active   when present, ALSO run zap-full-scan.py: an ACTIVE scan that sends attack traffic and can
#                         create, change or delete data and lock accounts. It runs only when this file holds the exact
#                         line `yes: <the URL in .claude/dast-url>` AND the host is clearly a test target (localhost,
#                         host.docker.internal, *.localhost, *.test, *.local, or a name containing staging, stage, test,
#                         qa, dev, sandbox, preview or uat). Never point it at production or at a system you do not own.
#   .claude/dast-strict   when present, ZAP warnings fail the check too; otherwise only failures do.
# With neither dast-openapi nor dast-active there is nothing for this check to do, so it fails and says so.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "dast-zap-full-api: not inside a git repository" >&2; exit 1; }
fail() { echo "dast-zap-full-api: $*" >&2; exit 1; }
[ -r .claude/dast-url ] || fail "no .claude/dast-url: put the URL of a TEST deployment (one line) in it, or turn this check off by deleting its file in .claude/ci-checks.d/"
URL=$(sed 's/#.*//' .claude/dast-url | tr -d '[:space:]' | sed -n '1p')
case $URL in http://*|https://*) ;; *) fail ".claude/dast-url must start with http:// or https:// (found '$URL')" ;; esac
command -v docker >/dev/null 2>&1 || fail "docker is not installed (the scanner runs in a container)"
# kit-local: reject userinfo and odd characters so the host check below cannot be fooled (a test-looking name placed in the user-info part of the URL)
case $URL in *@*) fail ".claude/dast-url must not contain '@' (found '$URL')" ;; esac
HOST=$(printf '%s' "$URL" | sed -E 's#^[a-zA-Z]+://([^/?\#:]+).*#\1#')
printf '%s' "$HOST" | grep -Eq '^[A-Za-z0-9.-]+$' || fail "cannot read a plain host name from '$URL'"
FAILED=0
zap_rc() { # zap_rc <label> <exit code>
  case $2 in
    0) echo "dast-zap: $1 ok" ;;
    2) if [ -f .claude/dast-strict ]; then echo "dast-zap: $1 reported warnings and .claude/dast-strict is set" >&2; FAILED=$((FAILED+1)); else echo "dast-zap: $1 ok, with warnings"; fi ;;
    *) echo "dast-zap: $1 FAILED (exit $2)" >&2; FAILED=$((FAILED+1)) ;;
  esac
}
[ -r .claude/dast-openapi ] || [ -f .claude/dast-active ] || fail "nothing to scan: add .claude/dast-openapi (an OpenAPI file or URL) for the API scan and/or .claude/dast-active for the full active scan"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
if [ -r .claude/dast-openapi ]; then
  SPEC=$(sed 's/#.*//' .claude/dast-openapi | tr -d '[:space:]' | sed -n '1p')
  case $SPEC in
    http://*|https://*) TARGET=$SPEC ;;
    *) [ -f "$SPEC" ] || fail ".claude/dast-openapi names '$SPEC', which is not a file in this repository"
       cp "$SPEC" "$WORK/openapi-spec"; TARGET=/zap/wrk/openapi-spec ;;
  esac
  echo "dast-zap: ZAP API scan of $URL using $SPEC"
  docker run --rm -v "$WORK:/zap/wrk:rw" -t ghcr.io/zaproxy/zaproxy:stable zap-api-scan.py -t "$TARGET" -f openapi -O "$URL" -m 5
  zap_rc "API scan" $?
fi
if [ -f .claude/dast-active ]; then
  grep -Fxq "yes: $URL" .claude/dast-active || fail ".claude/dast-active must contain the exact line 'yes: $URL' (an active scan attacks the target; this is the confirmation)"
  OK=0
  case $HOST in localhost|127.0.0.1|host.docker.internal|*.localhost|*.test|*.local) OK=1 ;; esac
  printf '%s' "$HOST" | grep -Eiq '(^|[.-])(staging|stage|test|qa|dev|sandbox|preview|uat)([.-]|$)' && OK=1
  [ "$OK" -eq 1 ] || fail "refusing an ACTIVE scan of '$HOST': it does not look like a test deployment (localhost, *.test, *.local, or a name with staging, test, qa, dev, sandbox, preview or uat)"
  # kit-local: only attack the throwaway test container, never whatever else answers on that port.
  # Required: .claude/dast-identity holds 'Header-Name: value' that the target must send (see test-env/nginx.conf).
  [ -r .claude/dast-identity ] || fail "refusing the ACTIVE scan: .claude/dast-identity is missing (it names the header that proves the target is the test container)"
  if true; then
    ID=$(sed 's/#.*//' .claude/dast-identity | sed -n '/./{p;q;}')
    printf '%s' "$ID" | grep -Eq '^[A-Za-z0-9-]+: .+' || fail ".claude/dast-identity holds no 'Header-Name: value' line"
    PROBE=$(printf '%s' "$URL" | sed 's#//host.docker.internal#//localhost#')
    curl -sS -I --max-time 15 "$PROBE" 2>/dev/null | tr -d '\r' | grep -iFxq "$ID" || fail "refusing the ACTIVE scan: $PROBE did not send the identifying header '$ID' (is the test container up, and is it the only thing on that port?)"
  fi
  echo "dast-zap: ZAP FULL ACTIVE scan of $URL (this sends attack traffic)"
  # kit-local: -silent keeps ZAP from auto-updating its add-ons at startup, so the rules are the ones in the image and
  # --pull always refreshes the image. -Xmx3g raises the daemon heap above the 1 GB ZAP picked. Neither stopped an
  # intermittent failure: on 2026-12-06 the scan failed mid-way in two runs (exit 3, connection reset on the ascan status
  # poll). The one failed run kept for inspection showed Docker's OOMKilled=true, about 28 s after its last scan log line
  # (the browser-based DOM XSS rule's reaper thread starting). The memory spike behind it is not understood. Exit 3 is
  # therefore retried once; any other result (0 pass, 2 warnings, 1 findings) is final, and a second exit 3 fails the check.
  ZAP_RC=0
  for ATTEMPT in 1 2; do
    docker run --pull always --rm -v "$WORK:/zap/wrk:rw" -t ghcr.io/zaproxy/zaproxy:stable zap-full-scan.py -t "$URL" -m 5 -z "-silent -Xmx3g"
    ZAP_RC=$?
    [ "$ZAP_RC" -eq 3 ] && [ "$ATTEMPT" -eq 1 ] || break
    echo "dast-zap: full scan ended with exit 3 (the scanner stopped; one such failure was an out-of-memory kill), retrying once" >&2
  done
  zap_rc "full scan" "$ZAP_RC"
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "dast-zap: ok"
exit 0
