#!/bin/bash
# A change to source code needs a change to a test, ENFORCED at every commit. Opt-in: --with=diff-tests. A global coverage floor stays green
# when an untested file is added, so "does this change ship with tests?" was left to the reviewer's judgment; this makes the basic case
# mechanical. It reads the staged files (or, with nothing staged and KIT_BASE_REF set, the files changed since that ref, up to KIT_HEAD_REF):
# when the change adds or modifies SOURCE files and touches no TEST file, it fails.
#   Source   common code extensions, outside tests, generated and vendored code, config, docs, migrations, scripts/ and tooling folders.
#   Test     tests/ test/ __tests__/ spec/ e2e/ folders, *.test.* *.spec.* *_test.go test_*.py *_test.py *_spec.rb *Test.java and so on.
#   Small    a change of fewer than 5 source lines (a typo, a rename) passes; the number is the first one in .claude/diff-tests-min-lines.
#   Waiver   .claude/diff-tests.allow: one shell glob per line (matched against the whole path), # comments allowed, for source that really needs
#            no test (a thin re-export, a generated client). Editing it asks the user.
# Limit, stated plainly: it asks for A test file in the change, not for a test OF the change; coverage of the changed lines needs a coverage
# tool (see --with=coverage). Fails closed in KIT_BASE_REF mode when a ref is not a commit.
# Exit: 0 fine - 1 source changed with no test - 2 cannot run
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "diff-tests: not inside a git repository" >&2; exit 2; }
for r in "${KIT_BASE_REF:-}" "${KIT_HEAD_REF:-}"; do
  [ -z "$r" ] || git rev-parse -q --verify "${r}^{commit}" >/dev/null 2>&1 || { echo "diff-tests: '$r' (KIT_BASE_REF / KIT_HEAD_REF) is not a commit here" >&2; exit 2; }
done
if ! git diff --cached --quiet 2>/dev/null; then
  STAT=$(git diff --cached --numstat --no-renames --diff-filter=ACM)
elif [ -n "${KIT_BASE_REF:-}" ]; then
  STAT=$(git diff --numstat --no-renames --diff-filter=ACM "$KIT_BASE_REF"..."${KIT_HEAD_REF:-HEAD}")
else
  echo "diff-tests: nothing staged and no KIT_BASE_REF, nothing to check"; exit 0
fi
MIN=5
[ -r .claude/diff-tests-min-lines ] && { N=$(sed 's/#.*//' .claude/diff-tests-min-lines | tr -c -d '0-9\n' | sed -n '/./{p;q;}'); [ -n "$N" ] && MIN=$N; }
ALLOW=""; [ -r .claude/diff-tests.allow ] && ALLOW=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' .claude/diff-tests.allow | grep -v '^$')
allowed() { [ -n "$ALLOW" ] || return 1; local g; while IFS= read -r g; do case $1 in $g) return 0 ;; esac; done <<EOA
$ALLOW
EOA
  return 1; }
is_test() {
  case $1 in
    test/*|tests/*|*/test/*|*/tests/*|__tests__/*|*/__tests__/*|spec/*|*/spec/*|e2e/*|*/e2e/*|*.test.*|*.spec.*|*_test.go|test_*.py|*/test_*.py|*_test.py|*_spec.rb|*Test.java|*Tests.java|*Test.kt|*Tests.cs|*Test.php) return 0 ;;
  esac
  return 1
}
is_source() {
  case $1 in
    node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|dist/*|*/dist/*|build/*|*/build/*|.next/*|*/.next/*|coverage/*|docs/*|migrations/*|*/migrations/*|prisma/*|scripts/*|.claude/*|.husky/*|.github/*|*.d.ts|*.config.*|*.min.*|*.generated.*|*.pb.go|*_pb2.py) return 1 ;;
  esac
  case $1 in *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.py|*.go|*.rs|*.java|*.kt|*.rb|*.php|*.cs|*.swift|*.scala|*.vue|*.svelte) return 0 ;; esac
  return 1
}
SRC=""; LINES=0; TESTS=0
while IFS="	" read -r add del f; do
  [ -n "$f" ] || continue
  if is_test "$f"; then TESTS=1; continue; fi
  is_source "$f" || continue
  allowed "$f" && continue
  case $add$del in *[!0-9]*) add=${MIN}; del=0 ;; esac   # a binary file counts as "not small"
  SRC="$SRC  $f"$'\n'; LINES=$((LINES + add + del))
done <<EOS
$STAT
EOS
[ -n "$SRC" ] || { echo "diff-tests: no source file changed"; exit 0; }
[ "$TESTS" -eq 0 ] || { echo "diff-tests: source changed and a test file changed with it"; exit 0; }
if [ "$LINES" -lt "$MIN" ]; then echo "diff-tests: $LINES source line(s) changed, under the $MIN-line floor (.claude/diff-tests-min-lines)"; exit 0; fi
echo "diff-tests: FAILED - source changed ($LINES lines) with no test file in the change:" >&2
printf '%s' "$SRC" >&2
echo "  Add or update a test with it. Source that needs none goes in .claude/diff-tests.allow (a glob per line); a tiny change passes under .claude/diff-tests-min-lines." >&2
exit 1
