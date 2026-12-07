#!/bin/bash
# Recreates .firebase-public/ from scratch with ONLY the site files that ship (same allow-list as .dockerignore),
# taken from the committed HEAD (not the working tree), so untracked or git-ignored files can never be published.
# It also runs as the Hosting pre-upload step, so it refuses to build unless the deploy inputs are the reviewed ones:
# a clean tree (firebase.json is read from the working tree by the CLI), HEAD equal to origin/main, and header parity.
set -euo pipefail
ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
OUT=.firebase-public
FILES="index.html script.js styles.css"
DIRS="assets .well-known"
[ -z "$(git status --porcelain)" ] || { echo "build-hosting-dir: working tree is not clean; commit or stash first" >&2; exit 1; }
[ "$(git rev-parse HEAD)" = "$(git rev-parse refs/remotes/origin/main 2>/dev/null || echo none)" ] \
  || { echo "build-hosting-dir: HEAD is not origin/main (run: git fetch origin && git checkout main && git pull)" >&2; exit 1; }
bash .claude/ci-checks.d/13-firebase-header-parity.sh
rm -rf "$OUT"
mkdir "$OUT"
# shellcheck disable=SC2086
git archive HEAD -- $FILES $DIRS | tar -x -C "$OUT"
[ -z "$(find "$OUT" -type l)" ] || { echo "build-hosting-dir: symlink in the output, refusing" >&2; exit 1; }
for f in $FILES; do [ -f "$OUT/$f" ] || { echo "build-hosting-dir: $f is not committed" >&2; exit 1; }; done
for d in $DIRS; do [ -d "$OUT/$d" ] || { echo "build-hosting-dir: $d/ is not committed" >&2; exit 1; }; done
echo "build-hosting-dir: $OUT ready"
