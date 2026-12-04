#!/bin/bash
# The git commit-msg hook (installed with --with=commit-msg): refuses a commit whose first line does
# not follow the project's convention. Usage: check-commit-msg.sh <message-file>   (git passes it)
# The convention is one extended regex in .claude/commit-msg-pattern, matched against the first line;
# the default is Conventional Commits: type(optional scope)(optional !): subject, with type one of
# feat fix perf security chore docs refactor test ci build style revert. Merge, "Revert", fixup! and
# squash! commits are let through. Editing the pattern file asks the user. A commit made with
# --no-verify skips this hook, which the commit gate already refuses.
# Exit: 0 fine - 1 refused
set -u
MSG_FILE="${1:-}"
[ -n "$MSG_FILE" ] && [ -r "$MSG_FILE" ] || { echo "commit-msg: no message file given (git passes one)" >&2; exit 1; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || true
PATTERN='^(feat|fix|perf|security|chore|docs|refactor|test|ci|build|style|revert)(\([^)]+\))?!?: .+'
if [ -r .claude/commit-msg-pattern ]; then
  P=$(grep -v '^[[:space:]]*#' .claude/commit-msg-pattern | sed -n '/[^[:space:]]/{p;q;}')
  [ -n "$P" ] && PATTERN=$P
fi
FIRST=$(grep -v '^[[:space:]]*#' "$MSG_FILE" | sed -n '/[^[:space:]]/{p;q;}')
case $FIRST in
  "Merge "*|"Revert \""*|"fixup! "*|"squash! "*|"amend! "*) exit 0 ;;
esac
if [ -z "$FIRST" ]; then echo "commit-msg: the commit message is empty" >&2; exit 1; fi
if printf '%s\n' "$FIRST" | grep -Eq -e "$PATTERN"; then exit 0; fi
echo "commit-msg: the first line does not follow this project's convention:" >&2
echo "  $FIRST" >&2
echo "  expected to match: $PATTERN" >&2
echo "  example: fix(auth): reject expired tokens" >&2
exit 1
