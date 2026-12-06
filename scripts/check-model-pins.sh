#!/bin/bash
# Fails when the code-reviewer's model pin is stale, malformed, or does not match
# the project's written instructions. scripts/ci-local.sh (and so the pre-commit
# hook and any hosted CI that calls it) runs it - see agent-governance-kit.md §5b.
#
# Inputs - all required; a missing or unreadable one exits 2, never a silent pass:
#   .claude/agents/code-reviewer.md   the pin is its FRONTMATTER `model:` key
#                                     (exactly one; a `model:` line in the body is
#                                     not a pin)
#   .claude/model-pins.floor          lines `opus X.Y` and `sonnet X.Y`: the oldest
#                                     versions you accept (# comments and blank
#                                     lines ignored; each family at most once).
#                                     `opus` is required.
#   CLAUDE.md (or $1)                 the instructions that name the models
# Paths are relative to the repo root (the script cd's there), so it works from
# any subdirectory.
# Exit: 0 ok · 1 stale or disagreeing · 2 cannot check (missing/malformed input)
#
# Checks:
#   1. the pin is a FULL Opus ID - claude-opus-<major>-<minor>, optionally with a
#      -YYYYMMDD suffix - not an alias, not another family
#   2. the pin's version is >= the opus floor
#   3. the instructions contain the pin as a WHOLE token (claude-opus-5-55 does
#      not satisfy a claude-opus-5-5 pin)
#   4. the HIGHEST "Opus X.Y" / "Sonnet X.Y" in the instructions is >= its floor
#      (a family with no floor line is not checked)
# Known limits: check 3 cannot tell a current mention from a history note, and
# check 4 only proves that SOME mention reaches the floor, not that the current
# topology section does. It reads text; it cannot confirm a model actually exists.
set -u
ORIG=$PWD
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" || exit 2
AGENT=".claude/agents/code-reviewer.md"
FLOOR=".claude/model-pins.floor"
INSTR="${1:-CLAUDE.md}"
case $INSTR in /*) ;; *) [ -r "$INSTR" ] || INSTR="$ORIG/$INSTR" ;; esac

for f in "$AGENT" "$FLOOR" "$INSTR"; do
  [ -r "$f" ] || { echo "model-pins: cannot read $f - cannot check" >&2; exit 2; }
done

# The pin is the frontmatter `model:` key: the file must open with '---' and the
# block must close; take only what is between the two '---' lines.
FM=$(awk '
  NR==1 { if ($0 !~ /^---[[:space:]]*$/) { bad=1; exit } next }
  /^---[[:space:]]*$/ { closed=1; exit }
  { print }
  END { if (bad) exit 3; if (!closed) exit 4 }' "$AGENT")
case $? in
  0) ;;
  3) echo "model-pins: $AGENT does not start with a '---' frontmatter block - cannot check" >&2; exit 2 ;;
  *) echo "model-pins: $AGENT has an unterminated frontmatter block - cannot check" >&2; exit 2 ;;
esac
NMODEL=$(printf '%s\n' "$FM" | grep -c '^model:')
[ "$NMODEL" -eq 1 ] || { echo "model-pins: want exactly one 'model:' key in the frontmatter of $AGENT, found $NMODEL - cannot check" >&2; exit 2; }
PIN=$(printf '%s\n' "$FM" | sed -n 's/^model:[[:space:]]*//p' \
  | sed 's/[[:space:]][[:space:]]*#.*$//; s/[[:space:]]*$//' \
  | sed "s/^\"\(.*\)\"\$/\1/; s/^'\(.*\)'\$/\1/")
[ -n "$PIN" ] || { echo "model-pins: the 'model:' key in $AGENT is empty - cannot check" >&2; exit 2; }

BOM=$(printf '\357\273\277')
FLOORTXT=$(LC_ALL=C sed "1s/^$BOM//" "$FLOOR")
OPUS_FLOOR=""; SONNET_FLOOR=""
while IFS= read -r raw || [ -n "$raw" ]; do
  line=$(printf '%s' "$raw" | sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//')
  [ -z "$line" ] && continue
  if printf '%s' "$line" | grep -Eq '^(opus|sonnet)[[:space:]]+[0-9]+\.[0-9]+$'; then
    fam=$(printf '%s' "$line" | awk '{print $1}'); ver=$(printf '%s' "$line" | awk '{print $2}')
    if [ "$fam" = opus ]; then
      [ -z "$OPUS_FLOOR" ] || { echo "model-pins: duplicate 'opus' line in $FLOOR - cannot check" >&2; exit 2; }
      OPUS_FLOOR=$ver
    else
      [ -z "$SONNET_FLOOR" ] || { echo "model-pins: duplicate 'sonnet' line in $FLOOR - cannot check" >&2; exit 2; }
      SONNET_FLOOR=$ver
    fi
  else
    echo "model-pins: malformed line in $FLOOR: '$line' (want 'opus X.Y' or 'sonnet X.Y')" >&2; exit 2
  fi
done <<FLOOR_EOF
$FLOORTXT
FLOOR_EOF
[ -n "$OPUS_FLOOR" ] || { echo "model-pins: $FLOOR has no 'opus X.Y' line - cannot check" >&2; exit 2; }

# ge A B: true when version A >= version B (both X.Y, compared numerically)
ge() { awk -v a="$1" -v b="$2" 'BEGIN{split(a,x,".");split(b,y,"."); exit !((x[1]+0>y[1]+0)||(x[1]+0==y[1]+0&&x[2]+0>=y[2]+0))}'; }
# highest FAMILY X.Y mentioned in the instructions (empty if none)
highest() { grep -Eo "$1 [0-9]+\.[0-9]+" "$INSTR" | sed "s/^$1 //" | sort -t. -k1,1n -k2,2n | tail -1; }

rc=0
bad() { echo "model-pins: $*" >&2; rc=1; }

if printf '%s' "$PIN" | grep -Eq '^claude-opus-[0-9]+-[0-9]+(-[0-9]{8})?$'; then
  PIN_VER=$(printf '%s' "$PIN" | sed -E 's/^claude-opus-([0-9]+)-([0-9]+).*$/\1.\2/')
  ge "$PIN_VER" "$OPUS_FLOOR" || bad "pinned Opus $PIN_VER is older than the floor $OPUS_FLOOR"
else
  bad "pin '$PIN' is not a full Opus model ID (want claude-opus-<major>-<minor>[-YYYYMMDD]; an alias or another family is not accepted)"
fi

grep -Eq "(^|[^A-Za-z0-9-])${PIN}([^A-Za-z0-9-]|\$)" "$INSTR" || bad "$INSTR does not name the pinned ID '$PIN' as a whole token - instructions and agent file disagree"

for fam in Opus Sonnet; do
  case $fam in Opus) floor=$OPUS_FLOOR ;; Sonnet) floor=$SONNET_FLOOR ;; esac
  [ -n "$floor" ] || continue
  top=$(highest "$fam")
  if [ -z "$top" ]; then bad "$INSTR names no '$fam X.Y' version (floor is $floor)"
  elif ! ge "$top" "$floor"; then bad "$INSTR names $fam $top at most, older than the floor $floor"
  fi
done

# Reviewer lanes (2.28.0): a lane agent file, when present, is held to the same pin rules, and its pin must equal the code-reviewer's (a stale pin on a
# lane would quietly run that lane on another model).
for LANE in .claude/agents/code-reviewer-security.md .claude/agents/code-reviewer-tests.md; do
  [ -e "$LANE" ] || continue
  [ -r "$LANE" ] || { bad "cannot read $LANE"; continue; }
  LFM=$(awk 'NR==1 { if ($0 !~ /^---[[:space:]]*$/) { bad=1; exit } next } /^---[[:space:]]*$/ { closed=1; exit } { print } END { if (bad) exit 3; if (!closed) exit 4 }' "$LANE") \
    || { bad "$LANE has no closed '---' frontmatter block, so its pin cannot be read"; continue; }
  [ "$(printf '%s\n' "$LFM" | grep -c '^model:')" -eq 1 ] || { bad "want exactly one 'model:' key in the frontmatter of $LANE"; continue; }
  LPIN=$(printf '%s\n' "$LFM" | sed -n 's/^model:[[:space:]]*//p' | sed 's/[[:space:]][[:space:]]*#.*$//; s/[[:space:]]*$//' | sed "s/^\"\(.*\)\"\$/\1/; s/^'\(.*\)'\$/\1/")
  if printf '%s' "$LPIN" | grep -Eq '^claude-opus-[0-9]+-[0-9]+(-[0-9]{8})?$'; then
    LVER=$(printf '%s' "$LPIN" | sed -E 's/^claude-opus-([0-9]+)-([0-9]+).*$/\1.\2/')
    ge "$LVER" "$OPUS_FLOOR" || bad "$LANE: pinned Opus $LVER is older than the floor $OPUS_FLOOR"
    [ "$LPIN" = "$PIN" ] || bad "$LANE: pin '$LPIN' differs from the code-reviewer pin '$PIN'"
  else
    bad "$LANE: pin '$LPIN' is not a full Opus model ID (want claude-opus-<major>-<minor>[-YYYYMMDD])"
  fi
done

[ "$rc" -eq 0 ] && echo "model-pins: ok (pin $PIN, floors opus $OPUS_FLOOR${SONNET_FLOOR:+, sonnet $SONNET_FLOOR})"
exit "$rc"
