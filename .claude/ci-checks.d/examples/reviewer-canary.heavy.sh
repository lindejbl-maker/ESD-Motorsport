#!/bin/bash
# The reviewer canary, ENFORCED locally: does the code-reviewer still catch defects we KNOW are there? Opt-in: install
# with --with=canary, or copy this file to .claude/ci-checks.d/50-reviewer-canary.heavy.sh. It makes one real, billed
# model call per case (about a minute each), so it never runs on commit or push: only on `scripts/ci-local.sh --heavy`,
# by hand, or from a scheduled job. A run that detects at least the required share of the seeded defects is recorded in
# .claude/.canary-last-run; the fast companion 51-canary-fresh.slow.sh fails the pre-push hook when that record is missing
# or older than 30 days, so "we test the reviewer monthly" is checked, not hoped for.
# What it does, per case in .claude/canary/manifest.json: makes a scratch git repository with the project's reviewer
# agent (.claude/agents/code-reviewer.md), stages ONE file holding the seeded defect, writes the reviewer's input (scripts/prepare-review.sh: the reviewer has no shell), runs the real reviewer headlessly
# (`claude -p`), and checks the report: for a Critical case the verdict must be REVIEW-VERDICT: FAIL, and for every case
# the expected finding (expect_pattern) must appear in the report. Cases are in the manifest; add your own (snippets are
# base64: printf '%s' 'code' | openssl base64 -A).
#   .claude/canary/min-detect         the share of cases that must be caught, a percentage (default 80)
#   .claude/canary/timeout-seconds    per case (default 300)
#   .claude/canary/max-age-days       used by the freshness check (default 30)
# Every run that reaches the reviewer, pass or fail, appends a line to .claude/canary-results.jsonl (the committed audit trail); a run
# stopped because the claude CLI could not authenticate records nothing and leaves an earlier passing record as it was. The record that
# unlocks the freshness check is written only by a passing run; a hook blocks agent writes to it.
# What it proves: the reviewer MECHANISM still catches these known defects today. It does not prove any real review was
# careful, a model can miss a case on one run and catch it on the next, and passing is not evidence it catches defects it
# was never shown. It FAILS, never skips, when `claude`, jq, openssl or the manifest is missing.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "canary: not inside a git repository" >&2; exit 1; }
fail() { rm -f .claude/.canary-last-run; echo "canary: $*" >&2; exit 1; }
MAN=.claude/canary/manifest.json
[ -f "$MAN" ] || fail "no $MAN (re-run the installer with --with=canary)"
[ -f .claude/agents/code-reviewer.md ] || fail "no .claude/agents/code-reviewer.md to test"
[ -x scripts/prepare-review.sh ] || fail "no scripts/prepare-review.sh (the reviewer reads what it writes; re-run the installer)"
for t in claude jq openssl perl; do command -v "$t" >/dev/null 2>&1 || fail "$t is not installed"; done
num() { [ -r "$1" ] && V=$(sed 's/#.*//' "$1" | tr -d '[:space:]') && printf '%s' "$V" | grep -Eq '^[0-9]+$' && printf '%s' "$V" || printf '%s' "$2"; }
MIN=$(num .claude/canary/min-detect 80); TMO=$(num .claude/canary/timeout-seconds 300)
PROMPT="Use the code-reviewer subagent to review the staged changes in this repository. Report its findings and its final verdict line exactly as it wrote them. Do not edit anything."
TOTAL=$(jq '.canaries | length' "$MAN"); [ "$TOTAL" -gt 0 ] || fail "$MAN has no canaries"
DETECTED=0; ROWS=""
for i in $(seq 0 $((TOTAL-1))); do
  ID=$(jq -r ".canaries[$i].id" "$MAN"); EXT=$(jq -r ".canaries[$i].ext" "$MAN")
  PAT=$(jq -r ".canaries[$i].expect_pattern" "$MAN"); EV=$(jq -r ".canaries[$i].expect_verdict" "$MAN")
  SC=$(mktemp -d)
  ( cd "$SC" && git init -q && git config user.email canary@local && git config user.name canary && echo seed > README \
    && git add -A && git -c core.hooksPath=/dev/null commit -q -m seed ) >/dev/null 2>&1
  mkdir -p "$SC/.claude/agents" "$SC/src"; cp .claude/agents/code-reviewer.md "$SC/.claude/agents/"
  jq -r ".canaries[$i].buggy_b64" "$MAN" | openssl base64 -d -A > "$SC/src/canary-$ID.$EXT"
  ( cd "$SC" && git add "src/canary-$ID.$EXT" ) >/dev/null 2>&1
  # The reviewer has no shell: it reads the input folder that prepare-review.sh writes (a project hook does this in a real session).
  mkdir -p "$SC/scripts"; cp scripts/prepare-review.sh "$SC/scripts/"
  ( cd "$SC" && bash ./scripts/prepare-review.sh ) >/dev/null 2>&1 || fail "could not prepare the review input for $ID"
  echo "canary: $ID ..."
  OUT=$( cd "$SC" && perl -e 'alarm shift @ARGV; exec @ARGV' "$TMO" claude -p "$PROMPT" --allowedTools Read Grep Glob Agent --output-format text 2>&1 )
  RC=$?
  # A CLI that cannot log in never ran the reviewer: that is not a miss. Stop without scoring, logging or touching an earlier passing
  # record (a login failure once wrote a false 0 of 9 line and deleted the record).
  # ...and only when the output holds no REVIEW-VERDICT line (also one written in bold or backticks, which the verdict reading below strips) and
  # the login error is in its LAST fifteen lines, not counting stack-frame lines (`   at fn (file:1:2)`, which Node prints AFTER the error): a
  # reviewer that ran and wrote a verdict is scored even if its text mentions logging in (2.23.7; 2.23.6 capped the length at 2000 characters,
  # which a verbose failure exceeded).
  if [ "$RC" -ne 0 ] && ! printf '%s' "$OUT" | tr -d '*`' | grep -q 'REVIEW-VERDICT:' \
     && printf '%s\n' "$OUT" | grep -Ev '^[[:space:]]+at ' | tail -n 15 | grep -Eiq 'failed to authenticate|oauth session expired|not logged in|please run /login|invalid api key|authentication_error'; then
    rm -rf "${SC:?}"
    echo "canary: the claude CLI could not authenticate, so the reviewer never ran (log in with: claude auth login). Nothing was scored or recorded; an earlier passing record is left as it was." >&2
    exit 1
  fi
  VERD=$(printf '%s\n' "$OUT" | tr -d '*`' | grep -E 'REVIEW-VERDICT:' | tail -1 | sed 's/^[[:space:]]*//')
  OK=1
  [ "$RC" -eq 0 ] || OK=0
  printf '%s' "$OUT" | grep -Eiq -e "$PAT" || OK=0
  [ "$EV" != FAIL ] || [ "$VERD" = "REVIEW-VERDICT: FAIL" ] || OK=0
  [ "$OK" -eq 1 ] && { DETECTED=$((DETECTED+1)); echo "canary:   caught"; } || echo "canary:   MISSED (exit $RC, verdict '${VERD:-none}')"
  ROWS="$ROWS$(jq -nc --arg id "$ID" --argjson ok "$OK" '{id:$id,detected:($ok==1)}')"$'\n'
  rm -rf "${SC:?}"
done
SCORE=$(( DETECTED * 100 / TOTAL ))
mkdir -p .claude
jq -nc --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson d "$DETECTED" --argjson t "$TOTAL" --argjson s "$SCORE" --argjson m "$MIN" --argjson cases "$(printf '%s' "$ROWS" | jq -s '.')" \
  '{date:$date,detected:$d,total:$t,score:$s,required:$m,cases:$cases}' >> .claude/canary-results.jsonl
if [ "$SCORE" -ge "$MIN" ]; then
  printf 'epoch=%s\ndate=%s\nscore=%s\n' "$(date +%s)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SCORE" > .claude/.canary-last-run
  echo "canary: $DETECTED of $TOTAL caught ($SCORE%, required $MIN%): passed, recorded"
  exit 0
fi
fail "only $DETECTED of $TOTAL seeded defects were caught ($SCORE%, required $MIN%): the reviewer is missing known defects. See .claude/canary-results.jsonl"
