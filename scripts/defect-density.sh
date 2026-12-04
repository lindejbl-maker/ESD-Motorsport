#!/bin/bash
# Computes trailing defect density (defects per KLOC) and compares it to the
# ratcheted threshold in .claude/defect-density.config.json. ALWAYS prints a
# report. Exits 1 only when run with --enforce (intended for the RELEASE gate,
# NOT a per-commit/per-PR gate — see the top of DEFECT_DENSITY_KIT.md for why).
#
# --source scopes which log entries count. Defaults to "incident,prod" — the
# FIELD density QUALITY_STANDARD.md §7 calls the number that actually
# validates the process. Pass --source review or --source
# review,incident,prod for a blended/leading-indicator view (dashboards,
# trend-watching) — but never use a blended number as the release threshold;
# it dilutes field risk under a pile of expected, healthy review catches.
#
# Usage:
#   scripts/defect-density.sh                        # field density, report only
#   scripts/defect-density.sh --enforce               # field density, exit 1 if over; a PASS
#                                                     # records the release-gate marker itself
#   scripts/defect-density.sh --enforce --record      # ...and appends a trend-history line (release CI)
#   scripts/defect-density.sh --since <tag>            # window = since <tag>, not days
#   scripts/defect-density.sh --source review          # leading-indicator view only
#   scripts/defect-density.sh --source review,incident,prod   # blended (dashboard) view
set -euo pipefail
ENFORCE=false
RECORD=false
SINCE_TAG=""
SOURCE_FILTER="incident,prod"
while [ $# -gt 0 ]; do
  case "$1" in
    --enforce) ENFORCE=true; shift ;;
    --record) RECORD=true; shift ;;
    --since) SINCE_TAG="${2:-}"; shift 2 ;;
    --source) SOURCE_FILTER="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

CONFIG=".claude/defect-density.config.json"
if [ ! -f "$CONFIG" ]; then
  echo "No $CONFIG found — run scripts/init-defect-density-baseline.sh first." >&2
  exit 1
fi
THRESHOLD=$(jq -r '.thresholdPerKloc' "$CONFIG")
WINDOW_DAYS=$(jq -r '.windowDays // 90' "$CONFIG")
LOG=".claude/defects.jsonl"
[ -f "$LOG" ] || touch "$LOG"

DEFAULT_SINCE=$(date -u -v-"${WINDOW_DAYS}"d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
  || date -u -d "${WINDOW_DAYS} days ago" +%Y-%m-%dT%H:%M:%SZ)
FULL_WINDOW=true
if [ -n "$SINCE_TAG" ]; then
  # --since takes a real release TAG. A commit such as HEAD would make the window nearly empty, so a
  # density of 0 would "pass" while measuring nothing.
  git rev-parse -q --verify "refs/tags/$SINCE_TAG" >/dev/null 2>&1 \
    || { echo "--since needs an existing git tag (got '$SINCE_TAG')" >&2; exit 1; }
  SINCE_EPOCH=$(git log -1 --format=%ct "$SINCE_TAG")
  SINCE_DATE=$(date -u -r "$SINCE_EPOCH" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$SINCE_EPOCH" +%Y-%m-%dT%H:%M:%SZ)
  # A window shorter than the configured one is a per-release VIEW; it cannot approve a release.
  [ "$SINCE_DATE" \> "$DEFAULT_SINCE" ] && FULL_WINDOW=false
else
  SINCE_DATE=$DEFAULT_SINCE
fi

# Build a jq "IN" set from the comma-separated --source list.
SOURCE_JSON=$(python3 -c "import json,sys; print(json.dumps(sys.argv[1].split(',')))" "$SOURCE_FILTER")

DEFECT_COUNT=$(jq -sc --arg since "$SINCE_DATE" --argjson sources "$SOURCE_JSON" \
  '[.[] | select(.date >= $since) | select(.source as $s | $sources | index($s))] | length' "$LOG")
KLOC=$(scripts/count-kloc.sh)
# KLOC 0 means nothing was counted (wrong roots or extensions), not a perfect codebase: a density
# computed from it would be meaningless, so it is reported as n/a and --enforce refuses to pass.
NO_KLOC=$(python3 -c "print(1 if float('${KLOC:-0}') <= 0 else 0)")
if [ "$NO_KLOC" = "1" ]; then DENSITY="n/a"; else DENSITY=$(python3 -c "print(round($DEFECT_COUNT / $KLOC, 3))"); fi

echo "── Defect Density Report ──────────────────────────────"
echo "  Window:     since $SINCE_DATE"
echo "  Sources:    $SOURCE_FILTER"
echo "  Defects:    $DEFECT_COUNT"
echo "  KLOC:       $KLOC"
echo "  Density:    $DENSITY defects/KLOC"
echo "  Threshold:  $THRESHOLD defects/KLOC"
echo "─────────────────────────────────────────────────────────"
if [ "$SOURCE_FILTER" != "incident,prod" ]; then
  echo "⚠️  Non-default --source: this is a leading-indicator/dashboard view," >&2
  echo "   not the field-defect number the release gate uses by default." >&2
fi

if [ "$NO_KLOC" = "1" ]; then
  echo "⚠️  scripts/count-kloc.sh counted 0 lines, so no density can be computed. Check .claude/kloc-roots" >&2
  echo "   and .claude/kloc-extensions (the default counts the whole repository)." >&2
  [ "$ENFORCE" = true ] && { echo "❌ Cannot enforce a density without a code size." >&2; exit 1; }
fi

if [ "$ENFORCE" = true ]; then
  OVER=$(python3 -c "print(1 if $DENSITY > $THRESHOLD else 0)")
  if [ "$OVER" = "1" ]; then
    echo "❌ Over threshold — release blocked. Fix defects, or if the threshold" >&2
    echo "   itself is wrong, raise it DELIBERATELY with a comment explaining why" >&2
    echo "   in .claude/defect-density.config.json — never loosen it silently" >&2
    echo "   (same ratchet discipline as the coverage policy in TESTING_HANDOFF §4)." >&2
    exit 1
  fi
  # A passing FIELD-density run (the default --source) records the pass that
  # scripts/require-release-density.sh looks for, keyed to the current defect log.
  # Only this script writes it: creating the marker by hand would approve a release
  # without any check having run, and the guard hook refuses agent writes to it.
  # The pass only counts for the full configured window: a shorter --since window is a view.
  if [ "$SOURCE_FILTER" = "incident,prod" ] && [ "$FULL_WINDOW" = true ]; then
    LOG_HASH=$(shasum -a 256 "$LOG" | cut -d' ' -f1)
    case "$LOG_HASH" in *[!0-9a-f]*|"") LOG_HASH="" ;; esac
    if [ "${#LOG_HASH}" -eq 64 ]; then
      rm -f .claude/.density-pass-*      # older passes are for older logs; the release gate also expires a pass after 24 hours
      touch ".claude/.density-pass-$LOG_HASH"
    else echo "⚠️  Could not hash $LOG, so no release-gate pass was recorded." >&2; fi
  elif [ "$SOURCE_FILTER" = "incident,prod" ]; then
    echo "ℹ️  --since $SINCE_TAG is shorter than the configured ${WINDOW_DAYS}-day window, so this run is a view: no release-gate pass was recorded. Run --enforce without --since." >&2
  fi
  # A passing field-density run also appends to the trend history, so scripts/density-trend-audit.sh has
  # something to read without anyone remembering --record. --record still works (and also records a
  # non-default --source). Identical consecutive lines are not repeated.
  if [ "$RECORD" = true ] || { [ "$SOURCE_FILTER" = "incident,prod" ] && [ "$FULL_WINDOW" = true ]; }; then
    mkdir -p .claude
    TAG=$(git describe --tags --exact-match 2>/dev/null || echo "untagged-$(git rev-parse --short HEAD 2>/dev/null || echo none)")
    LINE=$(jq -nc --arg tag "$TAG" --argjson density "$DENSITY" --argjson kloc "$KLOC" --argjson defects "$DEFECT_COUNT" \
      '{tag:$tag, density:$density, kloc:$kloc, defects:$defects}')
    LAST=$(tail -n 1 .claude/density-history.jsonl 2>/dev/null | jq -c 'del(.date)' 2>/dev/null || true)
    if [ "$LAST" != "$LINE" ]; then
      jq -nc --arg tag "$TAG" --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --argjson density "$DENSITY" --argjson kloc "$KLOC" --argjson defects "$DEFECT_COUNT" \
        '{tag:$tag, date:$date, density:$density, kloc:$kloc, defects:$defects}' \
        >> .claude/density-history.jsonl
    fi
  fi
  echo "✅ Within threshold."
fi
