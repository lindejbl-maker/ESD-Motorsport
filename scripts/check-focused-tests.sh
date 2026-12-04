#!/bin/bash
# Fails when a tracked or staged test file has a FOCUSED test (it makes the runner skip every other
# test, so a green run proves almost nothing) or contains tests but not one assertion.
#   Focus markers   JS/TS  describe.only / it.only / test.only / test.describe.only / .only(  fdescribe( fit( fcontext(
#                   Ruby   fit / fdescribe / fcontext, `focus: true`
#   No assertions   a whole test file in JS/TS, Python or Go that declares tests and has none of the
#                   usual assertion forms. It does NOT see a single empty test inside a file that
#                   asserts elsewhere; that needs a mutation run or the reviewer.
# Test files are recognised by name (*.test.* *.spec.* *_test.go test_*.py *_test.py *_spec.rb) or by
# living under a tests/, test/, __tests__/ or e2e/ directory. Helper files that legitimately hold no
# assertions go in .claude/focused-tests.allow (one path per line, # comments); editing it asks the user.
# Runs on whatever is tracked or staged, so it also works in hosted CI. Comment-only lines are ignored.
# Exit: 0 fine - 1 a focused or assertion-free test file
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "focused-tests: not inside a git repository" >&2; exit 1; }
ALLOW=.claude/focused-tests.allow
allowed() { [ -r "$ALLOW" ] && sed 's/#.*//; s/[[:space:]]*$//' "$ALLOW" | grep -Fxq -- "$1"; }
is_test_file() {
  case $1 in
    node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|dist/*|build/*) return 1 ;;
    *.test.js|*.test.jsx|*.test.ts|*.test.tsx|*.test.mjs|*.test.cjs|*.spec.js|*.spec.jsx|*.spec.ts|*.spec.tsx|*.spec.mjs|*.spec.cjs) return 0 ;;
    *_test.go|test_*.py|*_test.py|*_spec.rb) return 0 ;;
  esac
  case $1 in
    tests/*|test/*|__tests__/*|e2e/*|*/tests/*|*/test/*|*/__tests__/*|*/e2e/*)
      case $1 in *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.py|*.go|*.rb) return 0 ;; esac ;;
  esac
  return 1
}
FOCUS='(\b(describe|it|test|context|suite)(\.[a-z]+)*\.only[[:space:]]*\(|\bfdescribe[[:space:]]*\(|\bfit[[:space:]]*\(|\bfcontext[[:space:]]*\(|^[[:space:]]*(fit|fdescribe|fcontext)[[:space:]]+["'"'"']|\bfocus:[[:space:]]*true)'
BAD=""
note() { BAD="$BAD
  $1"; }
while IFS= read -r -d '' f; do
  is_test_file "$f" || continue
  allowed "$f" && continue
  git cat-file -e ":$f" 2>/dev/null || continue   # the content that will be committed (the index), not the working tree
  BODY=$(git show ":$f" 2>/dev/null | grep -Ev '^[[:space:]]*(//|#|\*|/\*)' || true)
  if printf '%s\n' "$BODY" | grep -Eq "$FOCUS"; then
    note "$f: a focused test (.only / fit / fdescribe / focus: true) - remove it, the other tests are not running"
    continue
  fi
  case $f in
    *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs)
      DECL='\b(it|test)(\.[a-z]+)*[[:space:]]*\('
      ASSERT='\bexpect[[:space:]]*\(|\bassert([.(]|[A-Z_])|\.should\b|\bt\.(is|not|true|false|deepEqual|throws|pass|fail)\b|\bexpect\.' ;;
    *.py)
      DECL='^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test_'
      ASSERT='\bassert\b|pytest\.(raises|fail|warns)|self\.assert|assertRaises|\.assert_' ;;
    *.go)
      DECL='^func[[:space:]]+Test'
      ASSERT='\bt\.(Error|Errorf|Fatal|Fatalf|Fail|FailNow)\b|\b(assert|require)\.' ;;
    *) continue ;;
  esac
  if printf '%s\n' "$BODY" | grep -Eq "$DECL" && ! printf '%s\n' "$BODY" | grep -Eq "$ASSERT"; then
    note "$f: declares tests but contains no assertion at all - a test that cannot fail proves nothing"
  fi
done < <(git ls-files --cached -z)
if [ -n "$BAD" ]; then
  echo "focused-tests: FAILED$BAD" >&2
  exit 1
fi
echo "focused-tests: no focused or assertion-free test files"
exit 0
