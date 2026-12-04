#!/bin/bash
# Whole-project lint and type-check, ENFORCED at commit. Opt-in: install with --with=lint, or copy
# this file to .claude/ci-checks.d/10-lint.sh. Unlike the per-edit hook (one file, only for edits the
# agent makes), this checks the whole project with the project's own tools every time
# scripts/ci-local.sh runs: on every commit, before a push, and in any hosted CI.
# It FAILS, never skips, when it cannot find a linter: enabling it means you want one.
# What runs (every stack it detects must pass; all failures are reported):
#   .claude/lint-command   one line; must exit non-zero on any lint or type error. Wins if present.
#   Node    package.json script "lint", else `npx eslint .` if there is an ESLint config or dependency;
#           plus script "typecheck"/"type-check", else `npx tsc --noEmit -p .` when tsconfig.json exists
#           (the whole project, using tsconfig - tsc ignores tsconfig when given a single file).
#   Python  ruff check .   (ruff must be installed)
#   Go      golangci-lint run ./...  if installed, else go vet ./...
#   Rust    cargo clippy --all-targets -- -D warnings
# Large repos: if this is too slow for every commit, point .claude/lint-command at a faster
# command (for example lint only the changed files) rather than deleting the check.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "lint: not inside a git repository" >&2; exit 1; }
fail() { echo "lint: $*" >&2; exit 1; }
FAILED=0; RAN=0
run() { # run <label> <command>
  echo "lint: $2"; RAN=$((RAN+1))
  sh -c "$2" || { echo "lint: FAILED: $1" >&2; FAILED=$((FAILED+1)); }
}
if [ -f .claude/lint-command ]; then
  run "lint-command" "$(cat .claude/lint-command)"
else
  FOUND=0
  if [ -f package.json ]; then
    FOUND=1
    PM=npm; [ -f pnpm-lock.yaml ] && PM=pnpm; [ -f yarn.lock ] && PM=yarn
    has_script() { jq -e --arg s "$1" '.scripts[$s] != null' package.json >/dev/null 2>&1; }
    has_dep() { jq -e --arg d "$1" '(.dependencies[$d] // .devDependencies[$d]) != null' package.json >/dev/null 2>&1; }
    HAS_ESLINT=0
    for f in .eslintrc .eslintrc.js .eslintrc.cjs .eslintrc.json .eslintrc.yml .eslintrc.yaml eslint.config.js eslint.config.mjs eslint.config.cjs eslint.config.ts; do [ -f "$f" ] && HAS_ESLINT=1; done
    jq -e '.eslintConfig != null' package.json >/dev/null 2>&1 && HAS_ESLINT=1
    has_dep eslint && HAS_ESLINT=1
    if has_script lint; then run "lint script" "$PM run lint"
    elif [ "$HAS_ESLINT" -eq 1 ]; then run "eslint" "npx eslint ."
    else fail "package.json has no \"lint\" script and no ESLint config or dependency - add one, or set .claude/lint-command"
    fi
    if has_script typecheck; then run "typecheck script" "$PM run typecheck"
    elif has_script type-check; then run "type-check script" "$PM run type-check"
    elif [ -f tsconfig.json ]; then run "tsc" "npx tsc --noEmit -p ."
    fi
  fi
  if [ -f pyproject.toml ] || [ -f setup.cfg ] || [ -f pytest.ini ] || [ -f ruff.toml ] || [ -f .ruff.toml ]; then
    FOUND=1
    command -v ruff >/dev/null 2>&1 || fail "this looks like a Python project but ruff is not installed (pip install ruff), or set .claude/lint-command"
    run "ruff" "ruff check ."
  fi
  if [ -f go.mod ]; then
    FOUND=1
    if command -v golangci-lint >/dev/null 2>&1; then run "golangci-lint" "golangci-lint run ./..."; else run "go vet" "go vet ./..."; fi
  fi
  if [ -f Cargo.toml ]; then
    FOUND=1; run "clippy" "cargo clippy --all-targets -- -D warnings"
  fi
  [ "$FOUND" -eq 1 ] || fail "no lintable project detected (no package.json, Python config, go.mod or Cargo.toml) - set .claude/lint-command"
fi
[ "$FAILED" -eq 0 ] || fail "$FAILED lint/type check(s) failed"
echo "lint: ok ($RAN check(s))"
