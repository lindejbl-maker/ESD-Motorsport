#!/bin/bash
# PostToolUse hook: runs after every Edit/Write. EDIT THE COMMANDS for this
# project's actual lint/type-check setup. Keep it FAST — this runs on every
# single file edit. Push slow checks (full suite, E2E) to pre-commit/CI.
# pipefail: without it `cmd | head` reports head's status and lint/type
# failures are silently swallowed.
# Claude Code feeds only STDERR back to the agent, and only treats exit 2 as a blocking
# error. So collect the linter's output and, on failure, print it to stderr and exit 2.
# (Printing it to stdout, or exiting with the linter's own code, shows the user a notice
# and tells the agent nothing - the loop this hook exists for would be silent.)
set -o pipefail
INPUT=$(cat)
FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty')
[ -z "$FILE" ] && exit 0

FAILED=0; REPORT=""
check() { # check <command...>: run it; on failure keep the first 30 lines of its output
  local out; out=$("$@" 2>&1) || { FAILED=1; REPORT="$REPORT$(printf '%s\n' "$out" | head -30)"$'\n'; }
}
# Never let `npx` download a linter: run eslint only when the project has it installed AND configured (a missing config is
# the project's choice, not a lint error to block every edit on).
have_eslint() { [ -x node_modules/.bin/eslint ] && { compgen -G 'eslint.config.*' >/dev/null || compgen -G '.eslintrc*' >/dev/null || jq -e '.eslintConfig' package.json >/dev/null 2>&1; }; }
case "$FILE" in
  *.ts|*.tsx) [ -f tsconfig.json ] && [ -x node_modules/.bin/tsc ] && check npx --no-install tsc --noEmit -p .; have_eslint && check npx --no-install eslint "$FILE" ;;
  *.js|*.jsx) have_eslint && check npx --no-install eslint "$FILE" ;;
  *.py)
    # Skip (exit 0) when ruff isn't installed rather than reporting a false lint failure.
    command -v ruff >/dev/null 2>&1 || exit 0
    check ruff check "$FILE" ;;
  *) exit 0 ;;
esac
if [ "$FAILED" -ne 0 ]; then
  printf '%s' "$REPORT" >&2
  echo "Fix the above before continuing — this file has a lint/type error." >&2
  exit 2
fi
exit 0
