#!/bin/bash
# Formatting check, ENFORCED at commit. Opt-in: install with --with=format, or copy this file to
# .claude/ci-checks.d/15-format.sh. It CHECKS formatting with the project's own formatter and never
# rewrites a file; it fails, never skips, when it cannot find a formatter (enabling it means you want one).
#   .claude/format-command   one line; must exit non-zero when anything is unformatted. Wins if present.
#   Node    package.json script "format:check" or "format-check", else `npx prettier --check .` when there is
#           a Prettier config or dependency
#   Python  ruff format --check .   (ruff installed), else black --check .  when black is configured
#   Go      gofmt -l .   (fails if it lists any file)
#   Rust    cargo fmt --check
# Large repos: point .claude/format-command at a faster command (changed files only) instead of deleting it.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "format: not inside a git repository" >&2; exit 1; }
fail() { echo "format: $*" >&2; exit 1; }
FAILED=0
run() { echo "format: $2"; sh -c "$2" || { echo "format: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
if [ -f .claude/format-command ]; then
  run "format-command" "$(cat .claude/format-command)"
else
  FOUND=0
  if [ -f package.json ]; then
    FOUND=1
    PM=npm; [ -f pnpm-lock.yaml ] && PM=pnpm; [ -f yarn.lock ] && PM=yarn
    has_script() { jq -e --arg s "$1" '.scripts[$s] != null' package.json >/dev/null 2>&1; }
    HAS_PRETTIER=0
    for f in .prettierrc .prettierrc.json .prettierrc.yml .prettierrc.yaml .prettierrc.js .prettierrc.cjs .prettierrc.mjs prettier.config.js prettier.config.cjs prettier.config.mjs; do [ -f "$f" ] && HAS_PRETTIER=1; done
    jq -e '(.dependencies.prettier // .devDependencies.prettier // .prettier) != null' package.json >/dev/null 2>&1 && HAS_PRETTIER=1
    if has_script format:check; then run "format:check script" "$PM run format:check"
    elif has_script format-check; then run "format-check script" "$PM run format-check"
    elif [ "$HAS_PRETTIER" -eq 1 ]; then run "prettier" "npx prettier --check ."
    else fail "package.json has no format:check script and no Prettier config or dependency - add one, or set .claude/format-command"
    fi
  fi
  if [ -f pyproject.toml ] || [ -f setup.cfg ] || [ -f ruff.toml ] || [ -f .ruff.toml ]; then
    FOUND=1
    if command -v ruff >/dev/null 2>&1; then run "ruff format" "ruff format --check ."
    elif command -v black >/dev/null 2>&1; then run "black" "black --check ."
    else fail "this looks like a Python project but neither ruff nor black is installed, or set .claude/format-command"
    fi
  fi
  if [ -f go.mod ]; then
    FOUND=1
    command -v gofmt >/dev/null 2>&1 || fail "go.mod found but gofmt is not installed"
    run "gofmt" 'test -z "$(gofmt -l .)"'
  fi
  if [ -f Cargo.toml ]; then
    FOUND=1
    run "cargo fmt" "cargo fmt --check"
  fi
  [ "$FOUND" -eq 1 ] || fail "no formatter detected (package.json, pyproject.toml, go.mod or Cargo.toml) - set .claude/format-command"
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "format: ok"
exit 0
