#!/usr/bin/env bash
# kit-loop.sh - run the gates, judge production readiness, name the next fix, and go round again only when something changed.
# Usage: scripts/kit-loop.sh [--max N] [--wait SECONDS] [--no-ci]
#   --max N         at most N rounds (default 3, hard cap 20)
#   --wait SECONDS  between rounds, wait up to this long (default 0, cap 3600) for HEAD or the working tree to change, polling every 2 seconds;
#                   with 0 the loop does not wait: it stops as soon as a round ends with nothing changed
#   --no-ci         skip scripts/ci-local.sh and judge the evidence that is already recorded
# One round: scripts/ci-local.sh (plain, no flags: the full gates, tests and slow checks), then scripts/kit-readiness.sh, then the next fix is printed.
# A further round runs ONLY after HEAD or the working tree changed since the round before (so the loop never spins on the same state). The loop stops at
# READY, at the round limit, or when nothing changed since the last round: apply the fix named above (or have an agent do it), then run it again.
# What it never does: change history or the remote, approve or record anything. It runs two scripts and reads the repository to compare states; it contains
# no command that writes a repository file, a marker or a record, and the only file its children write is the readiness verdict (.claude/.readiness).
# Output of the children is shown with control characters removed. Exit: 0 READY - 1 not READY (limit reached or nothing changed) - 2 cannot run.
set -u
export LC_ALL=C
MAX=3; WAIT=0; RUNCI=1
while [ $# -gt 0 ]; do
  case $1 in
    --max) [ $# -ge 2 ] || { echo "kit-loop: --max needs a number" >&2; exit 2; }; MAX=$2; shift ;;
    --max=*) MAX=${1#--max=} ;;
    --wait) [ $# -ge 2 ] || { echo "kit-loop: --wait needs a number of seconds" >&2; exit 2; }; WAIT=$2; shift ;;
    --wait=*) WAIT=${1#--wait=} ;;
    --no-ci) RUNCI=0 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "kit-loop: unknown option '$1'" >&2; echo "usage: scripts/kit-loop.sh [--max N] [--wait SECONDS] [--no-ci]" >&2; exit 2 ;;
  esac
  shift
done
case $MAX in ''|*[!0-9]*) echo "kit-loop: --max must be a whole number from 1 to 20" >&2; exit 2 ;; esac
case $WAIT in ''|*[!0-9]*) echo "kit-loop: --wait must be a whole number of seconds" >&2; exit 2 ;; esac
[ "${#MAX}" -le 3 ] && [ "$MAX" -ge 1 ] && [ "$MAX" -le 20 ] || { echo "kit-loop: --max must be from 1 to 20" >&2; exit 2; }
[ "${#WAIT}" -le 5 ] && [ "$WAIT" -le 3600 ] || { echo "kit-loop: --wait is at most 3600 seconds" >&2; exit 2; }
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || { echo "kit-loop: cannot find its own folder" >&2; exit 2; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "kit-loop: not inside a git repository" >&2; exit 2; }
READINESS="$SELF_DIR/kit-readiness.sh"
[ -f "$READINESS" ] || { echo "kit-loop: scripts/kit-readiness.sh is missing next to this script" >&2; exit 2; }
if [ "$RUNCI" -eq 1 ] && [ ! -f scripts/ci-local.sh ]; then echo "kit-loop: scripts/ci-local.sh is missing (use --no-ci to judge recorded evidence only)" >&2; exit 2; fi
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/kit-loop.XXXXXX" 2>/dev/null) || { echo "kit-loop: cannot make a temporary folder" >&2; exit 2; }
trap 'rm -rf "$TMPD"' EXIT
show() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }   # keep newline and tab only
# fingerprint: HEAD, the tracked changes, and the names and checksums of untracked files that git does not ignore (regular files only, so a FIFO cannot block it).
# The loop's own verdict file is left out, or every round would see its own output as a change.
fingerprint() {
  {
    git rev-parse HEAD 2>/dev/null
    git status --porcelain --untracked-files=no 2>/dev/null
    git diff HEAD 2>/dev/null | cksum
    n=0
    git ls-files --others --exclude-standard -z 2>/dev/null | while IFS= read -r -d '' f; do
      case $f in .claude/.readiness|.claude/.readiness.*) continue ;; esac
      n=$((n+1)); [ "$n" -le 500 ] || break
      printf '%s\n' "$f"
      [ -f "$f" ] && [ ! -L "$f" ] && cksum < "$f" 2>/dev/null
    done
  } | cksum
}
round=0
while :; do
  round=$((round+1))
  echo "== kit-loop: round $round of $MAX =="
  fp_start=$(fingerprint)
  if [ "$RUNCI" -eq 1 ]; then
    echo "-- running scripts/ci-local.sh"
    bash scripts/ci-local.sh > "$TMPD/ci.out" 2>&1; ci_rc=$?
    tail -n 25 "$TMPD/ci.out" | show
    echo "-- scripts/ci-local.sh exit $ci_rc"
  fi
  echo "-- running scripts/kit-readiness.sh"
  bash "$READINESS" > "$TMPD/ready.out" 2>&1; rd_rc=$?
  show < "$TMPD/ready.out"
  if [ "$rd_rc" -eq 0 ]; then echo "kit-loop: READY after $round round(s)"; exit 0; fi
  nxt=$(grep -m1 '^FIX ' "$TMPD/ready.out" | show | cut -c1-300)
  if [ -n "$nxt" ]; then echo "kit-loop: next fix -> ${nxt#FIX }"; else echo "kit-loop: not READY, and no fix line was printed (exit $rd_rc): read the output above"; fi
  if [ "$rd_rc" -eq 2 ]; then echo "kit-loop: readiness could not run; stopping"; exit 2; fi
  if [ "$round" -ge "$MAX" ]; then echo "kit-loop: stopping at the limit of $MAX round(s)"; exit 1; fi
  # another round only when HEAD or the working tree changed: during this round (the evidence may be stale) or, with --wait, within the wait
  fp=$(fingerprint); waited=0
  while [ "$fp" = "$fp_start" ] && [ "$waited" -lt "$WAIT" ]; do
    sleep 2 2>/dev/null || sleep 1
    waited=$((waited+2)); fp=$(fingerprint)
  done
  if [ "$fp" = "$fp_start" ]; then
    echo "kit-loop: nothing changed since this round started, so another round would repeat it. Apply the fix above, then run scripts/kit-loop.sh again."
    exit 1
  fi
done
