#!/bin/bash
# Security scanners, ENFORCED locally. Opt-in: install with --with=security, or copy this file to
# .claude/ci-checks.d/28-security-scan.slow.sh. It runs in the full local CI, before a push and in hosted CI
# (not on every commit: scanners are slow). It FAILS, never skips, when it has nothing to scan with.
#   .claude/security-command   one line; must exit non-zero when it finds a problem. Wins if present.
#   Secrets  gitleaks detect --no-banner --redact   (must be installed; the history is scanned, so a
#            secret committed once and deleted still fails. Accept a known one by fingerprint in .gitleaksignore.)
#   Code     semgrep --config p/owasp-top-ten --error --quiet  when semgrep is installed (any language;
#            .claude/semgrep-config, one line, replaces the rule pack; the pack is fetched from the
#            semgrep registry, so this needs the network), else
#            bandit -r . -ll -q (Python), gosec ./... (Go), cargo audit is in the dependency check.
#            A project with source code and none of these installed FAILS.
#   IaC      checkov -d . --quiet (or tfsec .) when Terraform files exist and one of them is installed;
#            not having either is a note, not a failure.
# Dependencies are covered by --with=deps.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "security-scan: not inside a git repository" >&2; exit 1; }
fail() { echo "security-scan: $*" >&2; exit 1; }
FAILED=0
run() { echo "security-scan: $2"; sh -c "$2" || { echo "security-scan: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
if [ -f .claude/security-command ]; then
  run "security-command" "$(cat .claude/security-command)"
else
  command -v gitleaks >/dev/null 2>&1 || fail "gitleaks is not installed (brew install gitleaks / see its README), or set .claude/security-command"
  run "gitleaks" "gitleaks detect --no-banner --redact"
  HAS_PY=0; HAS_GO=0; HAS_CODE=0
  [ -n "$(git ls-files '*.py' | head -1)" ] && { HAS_PY=1; HAS_CODE=1; }
  [ -f go.mod ] && { HAS_GO=1; HAS_CODE=1; }
  [ -n "$(git ls-files '*.js' '*.jsx' '*.ts' '*.tsx' '*.java' '*.rb' '*.php' '*.cs' '*.rs' | head -1)" ] && HAS_CODE=1
  if command -v semgrep >/dev/null 2>&1; then
    SGC=p/owasp-top-ten
    if [ -r .claude/semgrep-config ]; then C=$(sed 's/#.*//' .claude/semgrep-config | tr -d '[:space:]' | sed -n '1p'); [ -n "$C" ] && SGC=$C; fi
    run "semgrep" "semgrep --config $SGC --error --quiet ."
  elif [ "$HAS_CODE" -eq 1 ]; then
    RAN=0
    if [ "$HAS_PY" -eq 1 ] && command -v bandit >/dev/null 2>&1; then run "bandit" "bandit -r . -ll -q"; RAN=1; fi
    if [ "$HAS_GO" -eq 1 ] && command -v gosec >/dev/null 2>&1; then run "gosec" "gosec -quiet ./..."; RAN=1; fi
    [ "$RAN" -eq 1 ] || fail "this project has source code but no code security scanner is installed (pip install semgrep, or bandit for Python, gosec for Go), or set .claude/security-command"
  fi
  if [ -n "$(git ls-files '*.tf' | head -1)" ]; then
    if command -v checkov >/dev/null 2>&1; then run "checkov" "checkov -d . --quiet"
    elif command -v tfsec >/dev/null 2>&1; then run "tfsec" "tfsec ."
    else echo "security-scan: note: Terraform files found but neither checkov nor tfsec is installed, so the infrastructure code is not scanned"
    fi
  fi
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "security-scan: ok"
exit 0
