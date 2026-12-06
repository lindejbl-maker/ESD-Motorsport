#!/bin/bash
# An audit that is written down as periodic (the weekly test-effectiveness audit, the quarterly standards audit, the monthly reviewer canary) is only
# a habit until something notices it is overdue. This reads .claude/audit-cadence, one line per audit:
#     <name> | <days> | <last-done ISO date>        e.g.   test-effectiveness | 7 | 2026-12-01
# (# comments and blank lines are ignored) and fails when today is later than the last-done date plus the days. A line that does not parse (a name outside
# A-Za-z0-9._-, days not a whole number from 1 to 3650, a date that is not a real YYYY-MM-DD, or one in the future) fails too: a cadence that cannot be read
# is not a cadence that is met. Only validated names and numbers are ever printed.
# No .claude/audit-cadence: a repo that has opted in (the file .claude/audit-cadence-required exists) FAILS, because a missing file would otherwise turn the
# check off; any other repo gets a visible "skipped" line and passes.
# HONEST LIMIT: the file is a record someone typed. Anyone who can edit it can write a recent date without doing the audit. Editing it asks the user (it is
# guard-protected), but the boundary is the hosted run of scripts/ci-local.sh on a protected branch with review, where the date change is a reviewed diff.
# KIT_AUDIT_TODAY=YYYY-MM-DD fixes "today" (for tests). Exit: 0 fine or skipped - 1 overdue, unreadable, or required and absent
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "audit-freshness: not inside a git repository" >&2; exit 1; }
FILE=.claude/audit-cadence
REQ=.claude/audit-cadence-required
if [ ! -f "$FILE" ]; then
  if [ -e "$REQ" ]; then
    echo "audit-freshness: FAILED - $REQ says this repository keeps an audit cadence, but $FILE is missing. Restore it (<name> | <days> | <last-done date>), or remove $REQ if the cadence was dropped on purpose (editing either asks the user)." >&2
    exit 1
  fi
  echo "audit-freshness: SKIPPED - no $FILE, so no audit cadence is recorded here (create it, and $REQ to make its absence a failure)"
  exit 0
fi
TODAY=${KIT_AUDIT_TODAY:-$(date -u +%Y-%m-%d)}
OUT=$(awk -v today="$TODAY" '
  function valid(s,   y, m, d, dim, leap) {
    if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return 0
    y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
    if (y < 1970 || m < 1 || m > 12 || d < 1) return 0
    leap = ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0)
    dim = substr("312831303130313130313031", (m - 1) * 2 + 1, 2) + 0
    if (m == 2 && leap) dim = 29
    return d <= dim
  }
  function dn(s,   y, m, d, a) {
    y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
    a = (m < 3) ? 1 : 0; y = y - a; m = m + 12 * a - 3
    return int((153 * m + 2) / 5) + d - 1 + 365 * y + int(y / 4) - int(y / 100) + int(y / 400)
  }
  function trim(x) { gsub(/^[ \t\r]+/, "", x); gsub(/[ \t\r]+$/, "", x); return x }
  BEGIN { if (!valid(today)) { print "BAD 0 today is not a valid YYYY-MM-DD date"; bad = 1 } else tn = dn(today) }
  { line = $0; sub(/#.*/, "", line); line = trim(line); if (line == "") next
    n = split(line, f, "|")
    if (n != 3) { print "BAD " NR " expected three fields: name | days | last-done date"; next }
    name = trim(f[1]); days = trim(f[2]); last = trim(f[3])
    if (name !~ /^[A-Za-z0-9._-]+$/ || length(name) > 64) { print "BAD " NR " the name must be 1-64 characters from A-Za-z0-9._-"; next }
    if (days !~ /^[0-9]+$/ || length(days) > 4 || days + 0 < 1 || days + 0 > 3650) { print "BAD " NR " (" name ") days must be a whole number from 1 to 3650"; next }
    if (!valid(last)) { print "BAD " NR " (" name ") the last-done date is not a real YYYY-MM-DD date"; next }
    if (bad) next
    if (dn(last) > tn) { print "BAD " NR " (" name ") the last-done date " last " is in the future"; next }
    seen++
    due = dn(last) + days + 0
    if (tn > due) print "OVERDUE " name " " (tn - due) " " last " " days
    else print "OK " name " " (due - tn) " " last " " days
  }
  END { if (!seen) print "NONE" }' "$FILE")
RC=0; BADTXT=""; LATE=""; OKTXT=""; N=0
while IFS= read -r l; do
  case $l in
    BAD\ *) RC=1; BADTXT="$BADTXT
  line ${l#BAD }" ;;
    OVERDUE\ *) RC=1; set -- $l; LATE="$LATE
  $2: $3 day(s) overdue (every $5 day(s); last done $4)" ;;
    OK\ *) set -- $l; N=$((N+1)); OKTXT="$OKTXT $2" ;;
    NONE) ;;
  esac
done <<EOL
$OUT
EOL
if [ -n "$BADTXT" ]; then echo "audit-freshness: FAILED - $FILE has line(s) that cannot be read:$BADTXT" >&2; fi
if [ -n "$LATE" ]; then
  echo "audit-freshness: FAILED - overdue audit(s):$LATE" >&2
  echo "audit-freshness: do the audit, then set its date in $FILE (editing it asks the user)." >&2
fi
if [ "$RC" -ne 0 ]; then exit 1; fi
if [ "$N" -eq 0 ]; then
  if [ -e "$REQ" ]; then echo "audit-freshness: FAILED - $FILE records no audit, and $REQ says this repository keeps a cadence" >&2; exit 1; fi
  echo "audit-freshness: SKIPPED - $FILE records no audit"; exit 0
fi
echo "audit-freshness: $N audit(s) within their cadence:$OKTXT"
exit 0
