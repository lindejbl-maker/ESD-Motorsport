#!/bin/bash
# An accepted finding is a decision made on one day. An allowlist entry may say when it stops being true: put  expires: YYYY-MM-DD  on the entry's line, or
# on the comment line directly above it (use the line above in .gitleaksignore and .trivyignore, whose tools read the rest of an entry line as part of the
# entry). This fails on an entry whose date has passed (the date itself is still fine), and on an expires: value that is not a real date. An entry with no
# expires: stays allowed and is only counted, as a warning: the Kit does not force a date on every entry.
# Files read (each only when present, regular, not a symlink): .gitleaksignore, .trivyignore, .claude/audit-accepted (accepted audit findings: an id,
# then  # reason; expires: date), .claude/ratchet-waivers.md, and the Kit's .allow / allowlist files (size-allow, focused-tests.allow, diff-tests.allow,
# secret-files.allow, install-scripts.allow, pii-allow, sri-allow, licence-allow). An entry is a non-blank line that does not start with #.
# HONEST LIMIT: this fails the build on an expired entry; it cannot stop the scanner that reads the entry from still honouring it until the entry is
# removed or renewed (editing these files asks the user). Text from an entry is shown with control characters removed and cut to 60 characters.
# KIT_ALLOWLIST_TODAY=YYYY-MM-DD fixes "today" (for tests). Exit: 0 no expired entry - 1 an expired or unreadable expires:
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "allowlist-expiry: not inside a git repository" >&2; exit 1; }
TODAY=${KIT_ALLOWLIST_TODAY:-$(date -u +%Y-%m-%d)}
FILES=".gitleaksignore .trivyignore .claude/audit-accepted .claude/ratchet-waivers.md .claude/size-allow .claude/focused-tests.allow .claude/diff-tests.allow .claude/secret-files.allow .claude/install-scripts.allow .claude/pii-allow .claude/sri-allow .claude/licence-allow"
NOEXP=0; ENTRIES=0; BAD=""; SEEN=""
for f in $FILES; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  SEEN="$SEEN $f"
  OUT=$(awk -v today="$TODAY" -v file="$f" '
    function valid(s,   y, m, d, dim, leap) {
      if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return 0
      y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
      if (y < 1970 || m < 1 || m > 12 || d < 1) return 0
      leap = ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0)
      dim = substr("312831303130313130313031", (m - 1) * 2 + 1, 2) + 0
      if (m == 2 && leap) dim = 29
      return d <= dim
    }
    # the value after "expires:" on a line: "" when the line has none, "?" when it has one that is empty
    function expval(l,   p, r, v) {
      p = index(l, "expires:"); if (p == 0) return ""
      r = substr(l, p + 8); sub(/^[ \t]+/, "", r)
      v = r; sub(/[ \t,;)].*$/, "", v); if (v == "") return "?"
      return v
    }
    function show(l) { gsub(/\r/, "", l); sub(/^[ \t]+/, "", l); return substr(l, 1, 60) }
    BEGIN { ok = valid(today) }
    { l = $0; gsub(/\r/, "", l)
      if (l ~ /^[ \t]*$/) { prev = ""; next }
      if (l ~ /^[ \t]*#/) { prev = (index(l, "expires:") ? expval(l) : ""); next }
      print "ENTRY"
      v = expval(l); if (v == "") v = prev; prev = ""
      if (v == "") { print "NOEXP"; next }
      if (!valid(v)) { print "BAD " file ":" NR ": expires: is not a real YYYY-MM-DD date: " show(l); next }
      if (!ok) { print "BAD " file ":" NR ": today is not a valid date"; next }
      if (v < today) print "BAD " file ":" NR ": expired " v ": " show(l)
    }' "$f" | LC_ALL=C tr -d '\000-\010\013-\037\177')
  while IFS= read -r l; do
    case $l in
      ENTRY) ENTRIES=$((ENTRIES+1)) ;;
      NOEXP) NOEXP=$((NOEXP+1)) ;;
      BAD\ *) BAD="$BAD
  ${l#BAD }" ;;
    esac
  done <<EOL
$OUT
EOL
done
if [ -n "$BAD" ]; then
  echo "allowlist-expiry: FAILED - expired or unreadable allowlist entry/entries:$BAD" >&2
  echo "allowlist-expiry: re-check the finding, then remove the entry or give it a new expires: date (editing these files asks the user)." >&2
  [ "$NOEXP" -eq 0 ] || echo "allowlist-expiry: warning: $NOEXP other entry/entries have no expires: date" >&2
  exit 1
fi
if [ -z "$SEEN" ]; then echo "allowlist-expiry: no allowlist file here, nothing to check"; exit 0; fi
echo "allowlist-expiry: no expired entry in$SEEN ($ENTRIES entr$([ "$ENTRIES" -eq 1 ] && echo y || echo ies))"
if [ "$NOEXP" -gt 0 ]; then echo "allowlist-expiry: warning: $NOEXP entr$([ "$NOEXP" -eq 1 ] && echo y || echo ies) without an expires: date stay allowed; add expires: YYYY-MM-DD to have them fail when due" >&2; fi
exit 0
