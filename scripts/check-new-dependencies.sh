#!/bin/bash
# A new dependency is code you did not write running with your permissions, so adding one is a decision
# that should leave a trace. Fails when the STAGED change adds a dependency to a manifest without a line in
# .claude/dependency-notes.md, added in the same commit, that names it and gives a reason of at least 5 words.
# Installed with --with=supply-chain. Manifests read: package.json (dependencies, devDependencies,
# optionalDependencies, peerDependencies), requirements*.txt, go.mod, Cargo.toml, Gemfile. A dependency is
# "new" when its name is absent from the same file at HEAD. Version bumps are not new dependencies.
# On a first commit (no HEAD) there is nothing to compare, so it passes: the baseline is not judged.
# Editing .claude/dependency-notes.md asks the user, so an agent cannot wave its own additions through.
# Exit: 0 fine - 1 a dependency was added without a note
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "new-deps: not inside a git repository" >&2; exit 1; }
git rev-parse -q --verify HEAD >/dev/null 2>&1 || { echo "new-deps: no commits yet, the baseline is not judged"; exit 0; }
git diff --cached --quiet 2>/dev/null && { echo "new-deps: nothing staged"; exit 0; }
names_of() { # names_of <path> reads the manifest on stdin
  case $(basename "$1") in
    package.json) jq -r '[(.dependencies // {}), (.devDependencies // {}), (.optionalDependencies // {}), (.peerDependencies // {})] | add | keys[]' 2>/dev/null ;;
    requirements*.txt) sed 's/#.*//' | grep -Ev '^[[:space:]]*(-|$)' | sed -E 's/[<>=!~;[ @].*//' | tr 'A-Z' 'a-z' ;;
    go.mod) awk '/^require[[:space:]]*\(/{f=1;next} f&&/^\)/{f=0} f{print $1} /^require[[:space:]]+[^(]/{print $2}' ;;
    Cargo.toml) awk '/^\[(dev-|build-)?dependencies\]/{f=1;next} /^\[/{f=0} f&&/^[A-Za-z0-9_-]+[[:space:]]*=/{sub(/[[:space:]]*=.*/,""); print}' ;;
    Gemfile) grep -E "^[[:space:]]*gem[[:space:]]+['\"]" | sed -E "s/^[[:space:]]*gem[[:space:]]+['\"]([^'\"]+).*/\1/" ;;
  esac
}
NOTES=$(git diff --cached -U0 -- .claude/dependency-notes.md 2>/dev/null | grep '^+[^+]' | sed 's/^+//' || true)
MISSING=""
while IFS= read -r -d '' f; do
  case $(basename "$f") in package.json|requirements*.txt|go.mod|Cargo.toml|Gemfile) ;; *) continue ;; esac
  case $f in node_modules/*|*/node_modules/*|vendor/*|*/vendor/*) continue ;; esac
  NEW=$(git show ":$f" 2>/dev/null | tr '\000' ' ' | names_of "$f" | sort -u)
  OLD=$(git show "HEAD:$f" 2>/dev/null | tr '\000' ' ' | names_of "$f" | sort -u)
  for name in $(comm -23 <(printf '%s\n' "$NEW") <(printf '%s\n' "$OLD")); do
    [ -n "$name" ] || continue
    ok=0
    while IFS= read -r line; do
      case $line in *"$name"*) [ "$(printf '%s' "$line" | wc -w | tr -d ' ')" -ge 5 ] && ok=1 ;; esac
    done <<EON
$NOTES
EON
    [ "$ok" -eq 1 ] || MISSING="$MISSING
  $f: $name"
  done
done < <(git diff --cached --name-only --diff-filter=AM -z)
if [ -n "$MISSING" ]; then
  echo "new-deps: FAILED - a dependency was added without a note:$MISSING" >&2
  echo "new-deps: in this commit add a line to .claude/dependency-notes.md for each, naming it and saying why it is needed and why it is trustworthy (at least 5 words)." >&2
  exit 1
fi
echo "new-deps: no dependency added without a note"
exit 0
