#!/bin/bash
# Prints this project's test command (one line) on stdout, or nothing when none is
# found. The ONE place test detection lives: .husky/pre-commit and scripts/ci-local.sh
# both call it, so the two can never disagree about what "the tests" are.
# Order: .claude/test-command (the project's own override, one line) > package.json
# "test" script (pnpm / yarn / npm by lockfile) > pytest config > go.mod > Cargo.toml.
# Exit: 0 (printing nothing means "none found") - 2 when not inside a git repository.
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "detect-test-command: not inside a git repository" >&2; exit 2; }
has_npm_test() {
  if command -v jq >/dev/null 2>&1; then jq -e '.scripts.test' package.json >/dev/null 2>&1
  else grep -q '"test"[[:space:]]*:' package.json
  fi
}
if [ -f .claude/test-command ]; then cat .claude/test-command
elif [ -f package.json ] && has_npm_test; then
  if [ -f pnpm-lock.yaml ]; then echo "pnpm test"
  elif [ -f yarn.lock ]; then echo "yarn test"
  else echo "npm test"
  fi
elif [ -f pyproject.toml ] || [ -f pytest.ini ] || [ -f setup.cfg ]; then echo "pytest"
elif [ -f go.mod ]; then echo "go test ./..."
elif [ -f Cargo.toml ]; then echo "cargo test"
fi
exit 0
