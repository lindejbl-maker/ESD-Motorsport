#!/bin/bash
# A ratchet only goes one way. Fails when the STAGED change loosens one without a written waiver:
#   .claude/coverage-floor               a lower number is looser
#   Stryker thresholds.break             lower, or removed, is looser (any Stryker config the repo has: stryker.conf|config.*, a second
#                                        stryker.<name>.config.json, package.json "stryker", or a file a --configFile names), and
#                                        the floor the mutation command really uses (--configFile or `stryker run <file>`), so pointing
#                                        it at a NEW config with a lower break is caught too
#   .claude/defect-density.config.json   thresholdPerKloc: a higher number is looser
#   .claude/max-file-lines               a higher number is looser
#   .claude/canary/min-detect            a lower number is looser
# It compares the staged (index) value with HEAD's, so it only acts at commit time; with nothing
# staged, or on a first commit, it passes.
# Waiver: in the SAME commit add a line to .claude/ratchet-waivers.md that names the file and gives a
# reason of at least 8 words. Editing that file asks the user, so an agent cannot waive on its own.
# The reason is still judgment; this makes loosening visible and deliberate, not impossible.
# Exit: 0 fine - 1 a ratchet was loosened without a waiver
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "ratchets: not inside a git repository" >&2; exit 1; }
git rev-parse -q --verify HEAD >/dev/null 2>&1 || { echo "ratchets: no commits yet, nothing to compare"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "ratchets: jq is not installed" >&2; exit 1; }
LOOSE=""   # one item per line, so a file name with a space stays one item
num_file() { sed 's/#.*//' | tr -d '[:space:]'; }
cmp_lower_is_looser() { # <name> <old> <new>
  [ -n "$2" ] && { [ -z "$3" ] || awk -v o="$2" -v n="$3" 'BEGIN{exit !(n+0 < o+0)}'; } && LOOSE="$LOOSE$1:$2->${3:-removed}
"
}
cmp_higher_is_looser() { # <name> <old> <new>
  [ -n "$2" ] && [ -n "$3" ] && awk -v o="$2" -v n="$3" 'BEGIN{exit !(n+0 > o+0)}' && LOOSE="$LOOSE$1:$2->$3
"
}
show() { if [ "$1" = : ]; then git show ":$2" 2>/dev/null; else git show "$1:$2" 2>/dev/null; fi; }   # show <rev> <path>; rev ":" is the index
# coverage floor
if show HEAD .claude/coverage-floor >/dev/null; then
  OLD=$(show HEAD .claude/coverage-floor | num_file); NEW=$(show : .claude/coverage-floor | num_file)
  cmp_lower_is_looser coverage-floor "$OLD" "$NEW"
fi
# Stryker break: every config the Kit's own Stryker handling knows (stryker.conf|config.{json,js,mjs,cjs}, the guard's pattern for a second one such as
# stryker.db.config.json, and package.json "stryker") that HEAD has, plus any file a --configFile on a command line names (.claude/mutation-command and the
# "scripts" of package.json, as HEAD and the index have them). A .json file is read with jq (.thresholds.break), any other one with grep (break: <number>).
strip_js() { # reads JS text on stdin, prints it with comments dropped (shared by brk_of and unread_js)
  # Comments are dropped by one awk pass that reads the text character by character and knows string literals: ' " and ` (with backslash escapes) are copied through, so a `/*` or a `//`
  # inside a string (a glob such as 'src/*.ts' or '!**/*.spec.ts') starts no comment. Outside a string `/* ... */` is dropped (it may span lines) and `//` drops the rest of the line. An
  # unclosed ' or " ends with its line; an unclosed ` goes on to the next. A /regex/ literal is not parsed.
  awk '{ line = $0; out = ""; n = length(line)
           for (i = 1; i <= n; i++) {
             c = substr(line, i, 1); d = substr(line, i, 2)
             if (inc) { if (d == "*/") { inc = 0; i++; out = out " " }; continue }
             if (q != "") { out = out c; if (c == "\\") { i++; out = out substr(line, i, 1) } else if (c == q) q = ""; continue }
             if (d == "/*") { inc = 1; i++; out = out " "; continue }
             if (d == "//") break
             if (c == "\"" || c == "\047" || c == "`") q = c
             out = out c
           }
           if (q != "" && q != "`") q = ""
           print out }' 2>/dev/null
}
brk_of() { # <name>: reads that file's text on stdin and prints its thresholds.break, or nothing
  case $1 in
    package.json) jq -r '.stryker.thresholds.break // empty' 2>/dev/null ;;
    *.json) jq -r '.thresholds.break // empty' 2>/dev/null ;;
    # The key must start at a word boundary (so `linebreak: 5` is not it; a commented `// break: 0` is dropped by strip_js).
    # Limits of this reader: a /regex/ literal that holds /* is not parsed (it opens a block comment); a break: whose value is on the next line is not seen; a backslash-continued string is not followed;
    # a string that holds `break: N` before `thresholds` is read first (the first match wins), so the string's number is read instead of the real break; a non-numeric break hidden by the same limits is not flagged unreadable.
    # A numeric break hidden by such a limit reads as "no break" (or, for the string case, as the string's number) at HEAD and in the index and is NOT caught; it takes unusual formatting or deliberate evasion. A limit that hides the break only at HEAD is not caught; one that hides it only in the
    # index reads as removed (a false failure if the value was only reformatted). Only a break whose value is not a number (a variable or expression, see "unreadable" below) that the reader cannot read counts as loosened.
    *) strip_js | grep -Eo '(^|[^A-Za-z0-9_$])["'"'"']?break["'"'"']?[[:space:]]*:[[:space:]]*[0-9]+(\.[0-9]+)?' 2>/dev/null | head -1 | grep -Eo '[0-9]+(\.[0-9]+)?$' ;;
  esac
}
unread_js() { # <file>: a JS config tracked at HEAD whose text with comments stripped (strip_js, the text brk_of reads) has a break key whose value token does not start with a digit and is not null or undefined (a variable or an expression, read up to the first space, comma or brace); a numeric token that brk_of did not read sits behind a parser limit, and is not this
  case $1 in package.json|*.json) return 1 ;; esac
  show HEAD "$1" | strip_js | grep -Eo '(^|[^A-Za-z0-9_$])["'"'"']?break["'"'"']?[[:space:]]*:[[:space:]]*[^[:space:],}]+' | sed -E 's/^[^:]*:[[:space:]]*//' | grep -Evq '^([0-9]|(null|undefined)$)'
}
cmd_text() { # <rev>: .claude/mutation-command and the package.json scripts at <rev>
  { show "$1" .claude/mutation-command; show "$1" package.json | jq -r '.scripts // {} | .[]' 2>/dev/null; } | tr '\t' ' '
}
cfg_named() { # <rev>: the file names a --configFile names in the mutation command (every line) and in the package.json scripts that run stryker, at <rev>
  { show "$1" .claude/mutation-command; show "$1" package.json | jq -r '.scripts // {} | .[]' 2>/dev/null | grep -Ei 'stryker'; } | tr '\t' ' ' | grep -Eo -- '--configFile[= ]+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^ ;|&)<>]+)' | sed -E "s/^--configFile[= ]+//; s/^[\"']//; s/[\"']\$//" || true
}
cfg_positional() { # <rev>: the positional form `stryker run <configFile>` (Stryker docs: "npx stryker run alternative-stryker.config.json"): the first word after `run`
  # that is not an option, ends in a config extension and is not the value of a value-taking option such as --mutate "src/**/*.js"
  cmd_text "$1" | sed -E 's/[;|&()<>]/ ; /g' | awk '
    { run = 0; prev = ""; p2 = ""
      for (i = 1; i <= NF; i++) {
        t = $i; gsub("^[\"\047]|[\"\047]$", "", t)
        if (t == ";") { run = 0; prev = ""; p2 = ""; continue }
        if (run == 1) {
          if (t !~ /^-/ && t ~ /\.(json|js|mjs|cjs)$/ && !(prev ~ /^-/ && prev !~ /=/ && prev !~ /^--(force|incremental|dryRunOnly|allowEmpty|ignoreStatic|inPlace|allowConsoleColors)$/)) print t
          prev = t; continue
        }
        if (t == "run" && p2 ~ /stryker$/) run = 1
        p2 = t
      }
    }'
}
clean_names() { sed 's#^\./##' | grep -v -e '^$' -e '^/' -e '\.\.' -e '[$`]' -e '[*?[]' | LC_ALL=C sort -u; }   # a name with .., a leading /, $, a backtick or a glob character is dropped: it is not a plain path in the repository
tracked() { # <rev>: the tracked file names at <rev> (":" is the index)
  if [ "$1" = : ]; then git ls-files 2>/dev/null; else git ls-tree -r --name-only "$1" 2>/dev/null; fi
}
# Every config the repo has (the file-by-file check) ...
CFGS=$({
  echo package.json
  tracked HEAD | grep -Ei '(^|/)stryker(\.[a-z0-9_-]+)*\.conf(ig)?\.(json|js|mjs|cjs)$' || true   # case-insensitive, like the guard's pattern for a gated config (stryker.E2E.config.json)
  cfg_named HEAD; cfg_positional HEAD; cfg_named :; cfg_positional :
} | clean_names)
while IFS= read -r f; do   # a while-read loop: a name with a space stays one name, and a * in a --configFile is never expanded
  [ -n "$f" ] || continue
  show HEAD "$f" >/dev/null || continue
  OLD=$(show HEAD "$f" | brk_of "$f"); NEW=$(show : "$f" | brk_of "$f")
  cmp_lower_is_looser "$f(break)" "$OLD" "$NEW"
  # unreadable: a JS config at HEAD that has a break key with a value (not null/undefined) but no number the check can read (break: someVariable) is not a floor it can compare; if the staged
  # file differs from HEAD's it counts as loosened (waiver needed), never as "nothing to compare". A config with no break key, or `break: null`, has no floor to lose: adding one is fine.
  if [ -z "$OLD" ] && unread_js "$f" && [ "$(show HEAD "$f" | cksum)" != "$(show : "$f" | cksum)" ]; then LOOSE="$LOOSE$f(break):unreadable
"; fi
done <<EOCFG
$CFGS
EOCFG
# ... and the floor the mutation run actually uses. The file-by-file check skips a config that is not in HEAD, so changing the command from a config with break 40 to a NEW
# config with break 0 would pass it. effective_floor is the lowest break among the configs the command at <rev> names (--configFile or positional) that exist at <rev>; when
# it names none, among the default-named configs at the root (and package.json "stryker"); when it names configs but none is tracked at <rev>, that is "removed" (an empty floor, the weakest),
# not a fall back to the defaults. A config with no break at all is the weakest: it gives an empty floor.
# Prints "<floor>|<file>" (floor empty = no floor), nothing when no config is found.
effective_floor() { # <rev>
  local rev=$1 f v list named best="" bestf="" nof=""
  named=$({ cfg_named "$rev"; cfg_positional "$rev"; } | clean_names)
  list=$(printf '%s\n' "$named" | while IFS= read -r f; do [ -n "$f" ] && show "$rev" "$f" >/dev/null && printf '%s\n' "$f"; done)
  # a command that names configs of which none is tracked at <rev> has no floor there ("removed"): falling back to the default root configs would let a command pointed at an untracked low-break file pass
  if [ -z "$list" ] && [ -n "$named" ]; then printf '|%s\n' "$(printf '%s\n' "$named" | head -1)"; return 0; fi
  if [ -z "$list" ]; then
    list=$({ tracked "$rev" | grep -Ei '^stryker\.(conf|config)\.(json|js|mjs|cjs)$' || true
             show "$rev" package.json | jq -e '.stryker' >/dev/null 2>&1 && echo package.json; } | clean_names)
  fi
  [ -n "$list" ] || return 0
  while IFS= read -r f; do
    v=$(show "$rev" "$f" | brk_of "$f")
    if [ -z "$v" ]; then nof=${nof:-$f}
    elif [ -z "$best" ] || awk -v a="$v" -v b="$best" 'BEGIN{exit !(a+0 < b+0)}'; then best=$v; bestf=$f; fi
  done <<EOLIST
$list
EOLIST
  if [ -n "$nof" ]; then printf '|%s\n' "$nof"; else printf '%s|%s\n' "$best" "$bestf"; fi
}
EOLDF=$(effective_floor HEAD); ENEWF=$(effective_floor :)
if [ -n "$EOLDF" ]; then
  # the command at HEAD named an unreadable (break: variable) config A and now names another set: the floor it had cannot be compared, so the change is a loosening that needs a waiver
  if [ -z "${EOLDF%%|*}" ] && [ -n "$ENEWF" ] && [ "${EOLDF#*|}" != "${ENEWF#*|}" ] && unread_js "${EOLDF#*|}"; then
    LOOSE="$LOOSE${EOLDF#*|}(break):unreadable
"
  fi
  if [ -n "$ENEWF" ]; then cmp_lower_is_looser "${ENEWF#*|}(break)" "${EOLDF%%|*}" "${ENEWF%%|*}"
  else cmp_lower_is_looser "stryker-config(break)" "${EOLDF%%|*}" ""; fi
fi
# the reviewer canary's required detection rate: a lower number is looser
if show HEAD .claude/canary/min-detect >/dev/null; then
  OLD=$(show HEAD .claude/canary/min-detect | num_file); NEW=$(show : .claude/canary/min-detect | num_file)
  [ -n "$NEW" ] || NEW=80
  cmp_lower_is_looser canary-min-detect "$OLD" "$NEW"
fi
# hard file-size limit: a higher number (or removing the file, which restores the default 1000) is looser
if show HEAD .claude/max-file-lines >/dev/null; then
  OLD=$(show HEAD .claude/max-file-lines | num_file); NEW=$(show : .claude/max-file-lines | num_file)
  [ -n "$NEW" ] || NEW=1000
  cmp_higher_is_looser max-file-lines "$OLD" "$NEW"
fi
# defect-density threshold
if show HEAD .claude/defect-density.config.json >/dev/null; then
  OLD=$(show HEAD .claude/defect-density.config.json | jq -r '.thresholdPerKloc // empty' 2>/dev/null)
  NEW=$(show : .claude/defect-density.config.json | jq -r '.thresholdPerKloc // empty' 2>/dev/null)
  cmp_higher_is_looser defect-density.config.json "$OLD" "$NEW"
fi
[ -n "$LOOSE" ] || { echo "ratchets: none loosened"; exit 0; }
ADDED=$(git diff --cached -U0 -- .claude/ratchet-waivers.md 2>/dev/null | grep '^+[^+]' | sed 's/^+//')
MISSING=""
while IFS= read -r item; do
  [ -n "$item" ] || continue
  name=${item%%:*}; name=${name%%(*}; [ "$name" = "$item" ] || true
  ok=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case $line in *"$name"*) [ "$(printf '%s' "$line" | wc -w | tr -d ' ')" -ge 8 ] && ok=1 ;; esac
  done <<EOW
$ADDED
EOW
  [ "$ok" -eq 1 ] || MISSING="$MISSING $item"
done <<EOITEMS
$LOOSE
EOITEMS
if [ -n "$MISSING" ]; then
  echo "ratchets: loosened without a waiver:$MISSING" >&2
  echo "  A ratchet only goes one way. To loosen it on purpose, add a line to .claude/ratchet-waivers.md in this commit" >&2
  echo "  that names the file and gives a reason of at least 8 words." >&2
  exit 1
fi
echo "ratchets: loosened WITH a waiver:$(printf '%s' "$LOOSE" | tr '\n' ' ' | sed 's/ $//; s/^/ /')"
