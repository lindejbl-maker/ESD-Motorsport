#!/bin/bash
# A hard size limit, as a ratchet (CODE_STANDARDS.md 1.3): a source file over the limit may not be
# ADDED, and one already over it may not GROW. The limit is the number in .claude/max-file-lines
# (default 1000 lines). Existing oversized files are left alone until someone touches them, so a
# retrofit is not blocked on day one; split them when you are in there.
# What it looks at: the STAGED files at commit time. With nothing staged, and KIT_BASE_REF set (for
# example origin/main in a hosted CI job), the files changed between that ref and HEAD instead; with
# neither it passes, because there is nothing to compare.
# Counts source files only (common code extensions); skips vendor/, node_modules/, dist/, build/,
# minified, generated and lock files. Paths in .claude/size-allow (one per line, # comments) are
# exempt; editing it asks the user.
# Exit: 0 fine - 1 a file is over the limit and new or growing
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "file-size: not inside a git repository" >&2; exit 1; }
LIMIT=1000
if [ -r .claude/max-file-lines ]; then
  LIMIT=$(tr -d '[:space:]' < .claude/max-file-lines)
  case $LIMIT in ''|*[!0-9]*) echo "file-size: .claude/max-file-lines must hold a whole number, found '$LIMIT'" >&2; exit 1 ;; esac
  [ "$LIMIT" -gt 0 ] || { echo "file-size: .claude/max-file-lines must be above 0" >&2; exit 1; }
fi
ALLOW=.claude/size-allow
allowed() { [ -r "$ALLOW" ] && sed 's/#.*//; s/[[:space:]]*$//' "$ALLOW" | grep -Fxq -- "$1"; }
counted() {
  case $1 in
    node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|dist/*|*/dist/*|build/*|*/build/*) return 1 ;;
    *.min.*|*.generated.*|*.pb.go|*_pb2.py|*.lock|*-lock.json) return 1 ;;
    *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.py|*.go|*.rs|*.java|*.kt|*.kts|*.rb|*.php|*.c|*.cc|*.cpp|*.h|*.hpp|*.cs|*.swift|*.scala|*.sh|*.vue|*.svelte) return 0 ;;
  esac
  return 1
}
if ! git diff --cached --quiet 2>/dev/null; then
  MODE=staged; NEW_REF=":"; OLD_REF="HEAD"
  LIST() { git diff --cached --name-only --diff-filter=AM -z; }
elif [ -n "${KIT_BASE_REF:-}" ] && git rev-parse -q --verify "$KIT_BASE_REF" >/dev/null 2>&1; then
  MODE=range; NEW_REF="HEAD:"; OLD_REF="$KIT_BASE_REF"
  LIST() { git diff --name-only --diff-filter=AM -z "$KIT_BASE_REF"...HEAD; }
else
  echo "file-size: nothing staged and no KIT_BASE_REF, nothing to check"; exit 0
fi
lines() { git show "$1" 2>/dev/null | wc -l | tr -d ' '; }
BAD=""
while IFS= read -r -d '' f; do
  counted "$f" || continue
  allowed "$f" && continue
  if [ "$MODE" = staged ]; then NEW=$(lines ":$f"); else NEW=$(lines "HEAD:$f"); fi
  [ "$NEW" -gt "$LIMIT" ] || continue
  if git cat-file -e "$OLD_REF:$f" 2>/dev/null; then
    OLD=$(lines "$OLD_REF:$f")
    [ "$NEW" -gt "$OLD" ] || continue
    BAD="$BAD
  $f: $NEW lines, over the $LIMIT-line limit and it grew from $OLD - split it instead of growing it"
  else
    BAD="$BAD
  $f: a new file of $NEW lines, over the $LIMIT-line limit - split it"
  fi
done < <(LIST)
if [ -n "$BAD" ]; then
  echo "file-size: FAILED$BAD" >&2
  echo "file-size: change the limit in .claude/max-file-lines (asks the user) or list the file in .claude/size-allow if this one is justified." >&2
  exit 1
fi
echo "file-size: no new or growing file over $LIMIT lines"
exit 0
