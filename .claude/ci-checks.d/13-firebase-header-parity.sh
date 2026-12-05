#!/bin/bash
# Firebase Hosting must send exactly the headers the scanned test copy (test-env/nginx.conf) sends, minus the test-only
# X-Test-Env line. Names compare case-insensitively, values exactly. HSTS is not in the test config, so it must not be
# in firebase.json either (Firebase may add its own; verify it live; if it does not, change this check in the same
# reviewed PR that adds the header). Also: hosting.public and the pre-upload build step are pinned, and the hosting-dir
# build script's allow-list must equal the site-file entries of .dockerignore.
set -u
export LC_ALL=C
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "firebase-parity: not inside a git repository" >&2; exit 1; }
fail() { echo "firebase-parity: $*" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is required but not installed"
for f in firebase.json test-env/nginx.conf scripts/build-hosting-dir.sh .dockerignore; do
  [ -r "$f" ] || fail "$f is missing"
done
jq -e . firebase.json >/dev/null 2>&1 || fail "firebase.json is not valid JSON"

# Structure: exactly one headers entry, source "**", with a headers array.
[ "$(jq -r '(.hosting.headers | type)' firebase.json)" = "array" ] || fail "hosting.headers is not an array"
# Publish root and the build step that fills it are pinned: pointing Hosting at the repo root would publish docs/, tests/ etc.
[ "$(jq -r '.hosting.public' firebase.json)" = ".firebase-public" ] || fail "hosting.public must be .firebase-public"
[ "$(jq -c '.hosting.predeploy' firebase.json)" = '["bash scripts/build-hosting-dir.sh"]' ] || fail "the hosting pre-upload build step must be exactly bash scripts/build-hosting-dir.sh"
[ "$(jq -r '.hosting.headers | length' firebase.json)" -eq 1 ] || fail "hosting.headers must have exactly one entry"
[ "$(jq -r '.hosting.headers[0].source' firebase.json)" = "**" ] || fail "the hosting.headers entry must have source '**'"
[ "$(jq -r '(.hosting.headers[0].headers | type)' firebase.json)" = "array" ] || fail "the '**' entry has no headers array"
jq -e '[.hosting.headers[0].headers[] | (.key | type) == "string" and (.value | type) == "string"] | all' firebase.json >/dev/null 2>&1 || fail "every header needs a string key and string value"

# No rewrites, redirects or post-upload steps: any of them (e.g. a redirect off-site) needs its own reviewed change here.
for k in rewrites redirects postdeploy; do
  [ "$(jq -r --arg k "$k" '.hosting | has($k)' firebase.json)" = "false" ] || fail "hosting.$k is not allowed"
done

# Forbidden names anywhere in the file (case-insensitive).
grep -qi 'x-test-env' firebase.json && fail "firebase.json contains X-Test-Env (test-only header)"
grep -qi 'strict-transport-security' firebase.json && fail "firebase.json contains Strict-Transport-Security (not in the scanned config)"

# Expected: add_header NAME "VALUE" always; lines, minus X-Test-Env. Output: lowercased-name TAB value, sorted.
EXPECTED=$(sed -nE 's/^[ 	]*add_header[ 	]+([A-Za-z0-9-]+)[ 	]+"(.*)"[ 	]+always;[ 	]*$/\1	\2/p' test-env/nginx.conf \
  | awk -F'\t' 'BEGIN{OFS="\t"} tolower($1) != "x-test-env" { $1 = tolower($1); print }' | sort)
[ -n "$EXPECTED" ] || fail "found no add_header lines in test-env/nginx.conf"
[ "$(grep -cE '^[ 	]*add_header[ 	]' test-env/nginx.conf)" -eq "$(sed -nE '/^[ 	]*add_header[ 	]+[A-Za-z0-9-]+[ 	]+".*"[ 	]+always;[ 	]*$/p' test-env/nginx.conf | wc -l | tr -d ' ')" ] \
  || fail "test-env/nginx.conf has an add_header line the parity check cannot parse"
ACTUAL=$(jq -r '.hosting.headers[0].headers[] | [(.key | ascii_downcase), .value] | @tsv' firebase.json | sort)
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "firebase-parity: firebase.json headers differ from test-env/nginx.conf (minus X-Test-Env); < expected, > actual:" >&2
  diff <(printf '%s\n' "$EXPECTED") <(printf '%s\n' "$ACTUAL")  >&2
  exit 1
fi

# Build allow-list vs .dockerignore site-file entries.
DOCKER_SET=$(grep -E '^![^ ]+$' .dockerignore | sed 's/^!//' | grep -vE '^(test-env|deploy)/?$' | sort)
BUILD_FILES=$(sed -nE 's/^FILES="([^"]*)"$/\1/p' scripts/build-hosting-dir.sh)
BUILD_DIRS=$(sed -nE 's/^DIRS="([^"]*)"$/\1/p' scripts/build-hosting-dir.sh)
BUILD_SET=$( { for f in $BUILD_FILES; do echo "$f"; done; for d in $BUILD_DIRS; do echo "${d%/}/"; done; } | sort)
if [ "$DOCKER_SET" != "$BUILD_SET" ]; then
  echo "firebase-parity: scripts/build-hosting-dir.sh allow-list differs from .dockerignore site entries; < dockerignore, > build script:" >&2
  diff <(printf '%s\n' "$DOCKER_SET") <(printf '%s\n' "$BUILD_SET") >&2
  exit 1
fi
echo "firebase-parity: firebase.json headers match the scanned test config and the build allow-list matches .dockerignore"
