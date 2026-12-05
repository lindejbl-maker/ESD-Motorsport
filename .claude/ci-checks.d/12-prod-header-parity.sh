#!/bin/bash
# The production image must ship what the scanned test image ships. The DAST and header checks only scan the test
# copy (test-env/), so any other difference in production (deploy/) would be unscanned. This builds the EXPECTED
# production files from the test files by one in-place substitution, then requires exact equality:
#   nginx.conf  = test-env/nginx.conf with its X-Test-Env line replaced IN PLACE by the HSTS line
#   Dockerfile  = test-env/Dockerfile with its nginx.conf path pointing at deploy/nginx.conf
# Whole-line comments, blank lines and indentation are ignored. That is only sound if the checker and the real parsers
# (nginx, Docker) agree on what a comment, a space and a quoted string are, so the script first refuses every input
# where they could disagree (non-ASCII or control bytes, backslashes, malformed or line-spanning quotes, Dockerfile
# parser directives and heredocs). Position matters: HSTS must sit where X-Test-Env sat, because nginx drops the
# server-level headers inside any location block that sets its own add_header.
set -u
export LC_ALL=C
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "header-parity: not inside a git repository" >&2; exit 1; }
fail() { echo "header-parity: $*" >&2; exit 1; }
for f in deploy/nginx.conf test-env/nginx.conf deploy/Dockerfile test-env/Dockerfile; do
  [ -r "$f" ] || fail "$f is missing"
  # Only printable ASCII, tab and newline: nginx and Docker treat space, tab, CR, LF as whitespace and nothing else.
  grep -q $'[^\t -~]' "$f" && fail "$f contains a byte outside printable ASCII, tab or newline (carriage returns included)"
done
TEST_LINE='add_header X-Test-Env "esd-motorsport" always;'
PROD_LINE='add_header Strict-Transport-Security "max-age=31536000" always;'
strip() { grep -vE '^[ 	]*#' "$1" | sed -E 's/^[ 	]+//; s/[ 	]+$//; /^$/d'; }
# Header names are case-insensitive: each identifier must appear exactly once, in its own file only (-i everywhere).
[ "$(grep -ci 'x-test-env' test-env/nginx.conf)" -eq 1 ] || fail "test-env/nginx.conf must mention X-Test-Env exactly once"
[ "$(grep -ci 'strict-transport-security' deploy/nginx.conf)" -eq 1 ] || fail "deploy/nginx.conf must mention Strict-Transport-Security exactly once"
grep -qi 'x-test-env' deploy/nginx.conf && fail "the test-only header is in the production config"
grep -qi 'strict-transport-security' test-env/nginx.conf && fail "HSTS is in the test config: it must stay production-only"
# nginx: no backslashes, and every quote on EVERY line (comments included) must be a well-formed quoted word: it starts
# a word (line start, space or tab before it) and ends one (space, tab, ';' or line end after it). Then no string can
# stay open across a line, so a line starting with '#' is a real comment. The CSP's 'self' sits inside double quotes.
for f in deploy/nginx.conf test-env/nginx.conf; do
  grep -q '\\' "$f" && fail "$f contains a backslash, which the parity check does not allow"
  REST=$(sed -E $'s/(^|[ \t])"[^"]*"/\\1\001/g' "$f")
  printf '%s\n' "$REST" | grep -q "[\"']" && fail "$f has a quote that is not a well-formed double-quoted word"
  printf '%s\n' "$REST" | grep -q $'\001[^ \t;]' && fail "$f has a quoted string glued to the next character"
done
# Dockerfiles: a '#' line is not always a comment. Parser directives (syntax, escape, check, all 'name=value') change
# the build and heredoc bodies are content, so refuse any '=' on a comment line and any heredoc.
for f in deploy/Dockerfile test-env/Dockerfile; do
  grep -E '^[ 	]*#' "$f" | grep -q '=' && fail "$f has a comment line containing '=' (possible parser directive)"
  grep -q '<<' "$f" && fail "$f uses a heredoc, which the parity check does not allow"
done
EXPECTED=$(strip test-env/nginx.conf | awk -v t="$TEST_LINE" -v p="$PROD_LINE" '$0 == t { print p; next } { print }')
ACTUAL=$(strip deploy/nginx.conf)
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "header-parity: deploy/nginx.conf is not test-env/nginx.conf with X-Test-Env replaced in place by HSTS:" >&2
  diff <(printf '%s\n' "$EXPECTED") <(printf '%s\n' "$ACTUAL") >&2
  exit 1
fi
DF_EXPECTED=$(strip test-env/Dockerfile | sed 's#test-env/nginx\.conf#deploy/nginx.conf#')
DF_ACTUAL=$(strip deploy/Dockerfile)
if [ "$DF_EXPECTED" != "$DF_ACTUAL" ]; then
  echo "header-parity: deploy/Dockerfile differs from test-env/Dockerfile beyond the nginx.conf path:" >&2
  diff <(printf '%s\n' "$DF_EXPECTED") <(printf '%s\n' "$DF_ACTUAL") >&2
  exit 1
fi
echo "header-parity: production nginx config and Dockerfile match the scanned test copy"
