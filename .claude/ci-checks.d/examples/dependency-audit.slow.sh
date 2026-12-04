#!/bin/bash
# Dependency audit, ENFORCED locally. Opt-in: install with --with=deps, or copy this file to
# .claude/ci-checks.d/25-dependency-audit.slow.sh. It runs in the full local CI, before a push and in
# hosted CI (not on every commit: audits need the network). It FAILS, never skips, when it cannot audit.
#   .claude/audit-command   one line; must exit non-zero when a known vulnerability is found. Wins if present.
#   Node    npm audit --audit-level=high   (pnpm audit / yarn npm audit by lockfile); needs a lockfile
#   Python  pip-audit  (-r requirements.txt when that file exists); pip-audit must be installed
#   Go      govulncheck ./...   (must be installed)
#   Rust    cargo audit   (must be installed)
# Plus an unpinned-dependency scan, no tool needed: a package.json dependency of "*", "latest" or an empty
# range, or a requirements*.txt line with no version specifier, fails. Ordinary ^ and ~ ranges are fine.
# Accepting a known issue: use the audit tool's own ignore mechanism inside .claude/audit-command, with a
# comment saying why and when to revisit. The Kit does not keep an allowlist for you.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "dependency-audit: not inside a git repository" >&2; exit 1; }
fail() { echo "dependency-audit: $*" >&2; exit 1; }
FAILED=0
run() { echo "dependency-audit: $2"; sh -c "$2" || { echo "dependency-audit: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
# unpinned scan
if [ -f package.json ] && command -v jq >/dev/null 2>&1; then
  U=$(jq -r '[(.dependencies // {}), (.devDependencies // {})] | add | to_entries[] | select(.value == "*" or .value == "latest" or .value == "") | .key' package.json 2>/dev/null)
  [ -z "$U" ] || { echo "dependency-audit: unpinned package.json dependencies (\"*\", \"latest\" or empty):" >&2; printf '  %s\n' $U >&2; FAILED=$((FAILED+1)); }
fi
for r in requirements*.txt; do
  [ -f "$r" ] || continue
  U=$(grep -Ev '^[[:space:]]*(#|-|$|https?://|git\+)' "$r" | grep -Ev '(==|>=|<=|~=|!=|<|>|===|@)' || true)
  [ -z "$U" ] || { echo "dependency-audit: $r has requirements with no version specifier:" >&2; printf '%s\n' "$U" | sed 's/^/  /' >&2; FAILED=$((FAILED+1)); }
done
if [ -f .claude/audit-command ]; then
  run "audit-command" "$(cat .claude/audit-command)"
else
  FOUND=0
  if [ -f package.json ]; then
    FOUND=1
    if [ -f pnpm-lock.yaml ]; then run "pnpm audit" "pnpm audit --audit-level high"
    elif [ -f yarn.lock ]; then run "yarn audit" "yarn npm audit --severity high"
    elif [ -f package-lock.json ] || [ -f npm-shrinkwrap.json ]; then run "npm audit" "npm audit --audit-level=high"
    else fail "package.json has no lockfile, so there is nothing to audit - commit one, or set .claude/audit-command"
    fi
  fi
  if [ -f requirements.txt ] || [ -f pyproject.toml ] || [ -f Pipfile ]; then
    FOUND=1
    command -v pip-audit >/dev/null 2>&1 || fail "this looks like a Python project but pip-audit is not installed (pip install pip-audit), or set .claude/audit-command"
    if [ -f requirements.txt ]; then run "pip-audit" "pip-audit -r requirements.txt"; else run "pip-audit" "pip-audit"; fi
  fi
  if [ -f go.mod ]; then
    FOUND=1
    command -v govulncheck >/dev/null 2>&1 || fail "go.mod found but govulncheck is not installed (go install golang.org/x/vuln/cmd/govulncheck@latest), or set .claude/audit-command"
    run "govulncheck" "govulncheck ./..."
  fi
  if [ -f Cargo.toml ]; then
    FOUND=1
    command -v cargo-audit >/dev/null 2>&1 || fail "Cargo.toml found but cargo-audit is not installed (cargo install cargo-audit), or set .claude/audit-command"
    run "cargo audit" "cargo audit"
  fi
  [ "$FOUND" -eq 1 ] || fail "no dependency manifest detected (package.json, requirements.txt, pyproject.toml, go.mod or Cargo.toml) - set .claude/audit-command"
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "dependency-audit: ok"
exit 0
