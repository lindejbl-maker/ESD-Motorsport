#!/bin/bash
# Counts source lines of code (KLOC = thousands of lines), excluding blanks,
# comments, and common generated/vendor directories. Prefers `cloc` (accurate,
# comment-aware); falls back to a cruder wc-based count if cloc isn't
# installed, with a clear warning that the fallback OVERCOUNTS (it can't
# strip comments/blank lines).
#
# Usage: scripts/count-kloc.sh [root...]
# Roots, in order: the arguments; else the directories listed in .claude/kloc-roots (one per
# line, # comments); else the WHOLE repository (.). Counting the whole repository is the default
# so code outside src/ (lib/, app/, packages/, services/...) is not silently left out, which made
# the density look better than it was. Generated and vendored directories are excluded either way.
# PROJECT CHANGE (owned, see .claude/kit-local-owned): .claude is excluded too. This project counts
# html and css, and .claude holds a generated dashboard page and the worktrees (.claude/worktrees/,
# one full copy of the site each), which would otherwise inflate the KLOC that density divides by.
# Extensions counted: a built-in list of common languages, or the comma-separated list in
# .claude/kloc-extensions (for example: ts,tsx,py). Markdown, JSON and config files are not code.
# Output: a single number (KLOC, e.g. "12.4") on stdout. Nothing else - safe
# to capture with $(...). "0" means nothing was counted, which defect-density.sh treats as an error.
set -euo pipefail
ROOTS=()
if [ $# -gt 0 ]; then
  ROOTS=("$@")
elif [ -r .claude/kloc-roots ]; then
  while IFS= read -r l; do
    l=$(printf '%s' "${l%%#*}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -n "$l" ] && ROOTS+=("$l")
  done < .claude/kloc-roots
fi
[ "${#ROOTS[@]}" -gt 0 ] || ROOTS=(.)
EXISTING_ROOTS=()
for r in "${ROOTS[@]}"; do [ -d "$r" ] && EXISTING_ROOTS+=("$r"); done
if [ "${#EXISTING_ROOTS[@]}" -eq 0 ]; then
  echo "0"
  exit 0
fi
EXTS="ts,tsx,js,jsx,mjs,cjs,py,go,java,rb,cs,php,swift,kt,dart,rs,scala,c,cc,cpp,h,hpp,vue,svelte"
if [ -r .claude/kloc-extensions ]; then
  E=$(sed 's/#.*//' .claude/kloc-extensions | tr -d '[:space:].' )
  [ -n "$E" ] && EXTS=$E
fi

if command -v cloc >/dev/null 2>&1; then
  LINES=$(cloc "${EXISTING_ROOTS[@]}" \
    --exclude-dir=node_modules,dist,build,.next,coverage,vendor,generated,.git,.claude \
    --include-ext="$EXTS" \
    --json 2>/dev/null | jq '.SUM.code // 0')
else
  echo "⚠️  cloc not found — falling back to a cruder line count (blanks/comments" >&2
  echo "   are INCLUDED, so this OVERCOUNTS). Install cloc for accurate KLOC:" >&2
  echo "   brew install cloc  /  apt install cloc  /  choco install cloc" >&2
  NAMES=()
  for e in $(printf '%s' "$EXTS" | tr ',' ' '); do
    [ "${#NAMES[@]}" -gt 0 ] && NAMES+=(-o)
    NAMES+=(-name "*.$e")
  done
  LINES=$(find "${EXISTING_ROOTS[@]}" -type f \
    \( "${NAMES[@]}" \) \
    -not -path '*/node_modules/*' -not -path '*/dist/*' -not -path '*/build/*' \
    -not -path '*/.next/*' -not -path '*/coverage/*' -not -path '*/vendor/*' \
    -not -path '*/generated/*' -not -path '*/.git/*' -not -path '*/.claude/*' \
    -exec cat {} + 2>/dev/null | grep -cve '^[[:space:]]*$' -e '^[[:space:]]*//' -e '^[[:space:]]*#' || true)
fi
python3 -c "print(round(${LINES:-0} / 1000, 3))"
