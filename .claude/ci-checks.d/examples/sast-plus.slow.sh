#!/bin/bash
# Deeper static analysis, ENFORCED locally, on top of the OWASP rule pack in security-scan.slow.sh. Opt-in:
# install with --with=sast-plus, or copy this file to .claude/ci-checks.d/27-sast-plus.slow.sh. Runs in the full
# local CI, before a push and in hosted CI. It FAILS, never skips, when a scanner its language needs is missing.
#   .claude/sast-command    one line; wins if present (it must exit non-zero on a finding)
#   Semgrep (must be installed; the packs are fetched from the semgrep registry, so this needs the network):
#     p/security-audit and p/secrets always; plus a language pack for each language in the repository
#     (p/javascript, p/typescript, p/python, p/golang, p/java, p/ruby, p/php, p/docker); .claude/semgrep-packs
#     (one pack per line) replaces that default list; and YOUR rules: every *.yml / *.yaml in .semgrep/.
#   Language scanners, each REQUIRED when its language is present: bandit (Python), gosec (Go), brakeman (a Rails
#     app: Gemfile with rails). Their findings are in addition to semgrep's.
# Project rules are the best mechanical help with access control: a .semgrep/ rule such as "every route handler
# calls authorize()" catches a missing check that no generic pack knows about (.semgrep/README.md shows how).
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "sast-plus: not inside a git repository" >&2; exit 1; }
fail() { echo "sast-plus: $*" >&2; exit 1; }
FAILED=0
run() { echo "sast-plus: $2"; sh -c "$2" || { echo "sast-plus: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
if [ -f .claude/sast-command ]; then
  run "sast-command" "$(cat .claude/sast-command)"
else
  has() { [ -n "$(git ls-files "$@" | head -1)" ]; }
  command -v semgrep >/dev/null 2>&1 || fail "semgrep is not installed (pip install semgrep), or set .claude/sast-command"
  CFG=""
  if [ -r .claude/semgrep-packs ]; then
    for p in $(sed 's/#.*//' .claude/semgrep-packs | tr -s '[:space:]' ' '); do CFG="$CFG --config $p"; done
  else
    CFG="--config p/security-audit --config p/secrets"
    has '*.js' '*.jsx' '*.mjs' '*.cjs' && CFG="$CFG --config p/javascript"
    has '*.ts' '*.tsx' && CFG="$CFG --config p/typescript"
    has '*.py' && CFG="$CFG --config p/python"
    has '*.go' && CFG="$CFG --config p/golang"
    has '*.java' && CFG="$CFG --config p/java"
    has '*.rb' && CFG="$CFG --config p/ruby"
    has '*.php' && CFG="$CFG --config p/php"
    { has 'Dockerfile' '*/Dockerfile' 'Dockerfile.*'; } && CFG="$CFG --config p/docker"
  fi
  if [ -n "$(ls .semgrep/*.yml .semgrep/*.yaml 2>/dev/null | head -1)" ]; then CFG="$CFG --config .semgrep"; echo "sast-plus: including the project rules in .semgrep/"; fi
  run "semgrep" "semgrep $CFG --error --quiet ."
  if has '*.py'; then command -v bandit >/dev/null 2>&1 || fail "Python code found but bandit is not installed (pip install bandit), or set .claude/sast-command"; run "bandit" "bandit -r . -ll -q"; fi
  if [ -f go.mod ]; then command -v gosec >/dev/null 2>&1 || fail "go.mod found but gosec is not installed (go install github.com/securego/gosec/v2/cmd/gosec@latest), or set .claude/sast-command"; run "gosec" "gosec -quiet ./..."; fi
  if [ -f Gemfile ] && grep -q 'rails' Gemfile; then command -v brakeman >/dev/null 2>&1 || fail "a Rails app was found but brakeman is not installed (gem install brakeman), or set .claude/sast-command"; run "brakeman" "brakeman -q --no-pager"; fi
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "sast-plus: ok"
exit 0
