#!/bin/bash
# Nuclei, ENFORCED locally: runs the community templates for known vulnerabilities and misconfigurations
# (exposed panels, default credentials, known CVEs, takeover) against a running TEST deployment. Opt-in: install with
# --with=dast-plus (not part of `all` or `security-max`), or copy this file to .claude/ci-checks.d/32-nuclei.slow.sh.
# Runs in the full local CI and before a push, in Docker (projectdiscovery/nuclei, which downloads its templates from
# the network on first use). It FAILS, never skips, when the URL or Docker is missing. Only HIGH and CRITICAL matches
# fail it (`.claude/nuclei-severity` replaces that list, for example `medium,high,critical`; `.claude/nuclei-image` names a pinned image, by tag or digest). Nuclei exits 0 even with
# findings, so any finding line fails the check. Point it ONLY at a deployment you own.
#   .claude/dast-url   the URL of the test deployment (shared with the other scans)
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "nuclei: not inside a git repository" >&2; exit 1; }
fail() { echo "nuclei: $*" >&2; exit 1; }
[ -r .claude/dast-url ] || fail "no .claude/dast-url: put the URL of a TEST deployment (one line) in it, or turn this check off by deleting its file in .claude/ci-checks.d/"
URL=$(sed 's/#.*//' .claude/dast-url | tr -d '[:space:]' | sed -n '1p')
case $URL in http://*|https://*) ;; *) fail ".claude/dast-url must start with http:// or https:// (found '$URL')" ;; esac
command -v docker >/dev/null 2>&1 || fail "docker is not installed (the scanner runs in a container)"
IMG=projectdiscovery/nuclei:latest   # unpinned by default; .claude/nuclei-image (one line) names a pinned image, by tag or @sha256 digest
[ -r .claude/nuclei-image ] && { I2=$(sed 's/#.*//' .claude/nuclei-image | tr -d '[:space:]' | sed -n '1p'); case $I2 in -*) fail ".claude/nuclei-image must name an image, not an option (found '$I2')" ;; esac; [ -n "$I2" ] && IMG=$I2; }
case $IMG in *@sha256:*) ;; *) echo "nuclei: note: the image $IMG is not pinned to a digest; name a pinned one in .claude/nuclei-image" >&2 ;; esac
SEV=high,critical
[ -r .claude/nuclei-severity ] && { S2=$(sed 's/#.*//' .claude/nuclei-severity | tr -d '[:space:]' | sed -n '1p'); [ -n "$S2" ] && SEV=$S2; }
echo "nuclei: scanning $URL for $SEV findings"
OUT=$(docker run --rm "$IMG" -u "$URL" -severity "$SEV" -silent -no-color 2>&1) || fail "nuclei failed to run: $(printf '%s' "$OUT" | tail -3)"
if [ -n "$OUT" ]; then printf '%s\n' "$OUT" >&2; fail "FAILED: nuclei reported findings (above)"; fi
echo "nuclei: ok, no $SEV findings"
exit 0
