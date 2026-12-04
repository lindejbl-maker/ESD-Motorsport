#!/bin/bash
# Records a PR review for the merge gate. As with scripts/record-review.sh, the code-reviewer
# does not write the marker itself: the harness runs this as a SubagentStop hook when the
# reviewer finishes, and it records .claude/.pr-review-pass-<PR#> (the PR's head SHA) plus
# .claude/.pr-review-pass-<PR#>.proof only when
#   - the reviewer's transcript shows it read ONE PR's diff, .claude/review-input/pr-<PR#>.diff (written by
#     scripts/prepare-review.sh --pr <PR#> from scripts/pr-diff.sh), including its PR-HEAD-SHA line,
#   - the reviewer ended with REVIEW-VERDICT: PASS, and
#   - the host still reports that same SHA as the PR's head (nothing was pushed since).
# Callers: the SubagentStop hook (hook JSON on stdin), or a human at a terminal:
#   scripts/record-pr-review.sh --by-human <PR#>      (refuses without a TTY)
# A reviewer run that is not a PR review (no read of a pr-<PR#>.diff in its transcript) is ignored and
# leaves every marker alone, so this and record-review.sh never collide.
# Limit: against an agent with an unrestricted shell this is friction plus an audit trail,
# not a cryptographic guarantee (see agent-governance-kit.md "How it fits together").
# Exit: 0 done (marker written or not - read the message) - 1 refused - 2 (hook mode only)
# the reviewer ended without a verdict line, so it is told to add one.
set -u
# Run dashboard (2.26.0): a best-effort, synchronous report of what this recorder decided (it never changes a decision, an exit code or a message, but it does run in the gate; silent; reads no stdin).
KIT_SD=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
kit_event() { [ "${KIT_DASHBOARD:-}" = off ] && return 0; [ -n "$KIT_SD" ] && [ -f "$KIT_SD/kit-run-record.sh" ] && { bash "$KIT_SD/kit-run-record.sh" event "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "record-pr-review: not inside a git repository" >&2; exit 1; }
CPD=${CLAUDE_PROJECT_DIR:-}; while [ "${CPD%/}" != "$CPD" ]; do CPD=${CPD%/}; done
case $CPD in /?*) ;; *) CPD="" ;; esac   # empty, relative, or "/" (whose spelling is an empty root, so the pattern below would accept /.claude/review-input/...): no second root
ROOT_RE="($( { printf '%s\n' "$ROOT"; [ -z "$CPD" ] || printf '%s\n' "$CPD"; } | sed 's/[][\.*^$(){}?+|\\\/]/\\&/g' | paste -sd'|' - ))"   # the project root (as git reports it, and as $CLAUDE_PROJECT_DIR spells it) as a regex: the recorders accept only reads of THIS project's prepared files (2.24.2)
LOG=.claude/.recorder.log   # one line per decision, so a run that records nothing can be explained afterwards
rlog() { # one sanitized line: newlines flattened, control characters dropped; a failed append never shows an error; ~256 KB cap
  { [ -L "$LOG" ] && return 0; mkdir -p .claude; [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 262144 ] && mv -f "$LOG" "$LOG.1"
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(printf '%s' "$*" | tr '\n\r' '  ' | tr -d '\000-\037\177')" >> "$LOG"; } 2>/dev/null || true
}
say() { printf '%s\n' "$*" >&2; rlog "$*"; [ "${KIT_EV:-}" = none ] || kit_event gate.pr-review-recorder "${KIT_EV:-warn}" "$*"; }   # a message is a "cannot record" (warn) unless the caller set KIT_EV
# What the reviewer READ. `read_paths <regex>` = the file_path of each Read call whose path matches; `read_results <regex>` = the result text of
# those calls and only of those. Text the reviewer merely wrote, echoed or was told does not count. The recorder trusts the files that
# scripts/prepare-review.sh wrote and the hash they carry, not a command the reviewer ran (it has no shell).
read_paths() {
  jq -rs --arg re "$1" '[.[] | (.message.content // .content // []) | arrays[] | select(.type=="tool_use" and .name=="Read" and ((.input.file_path // "") | test($re))) | .input.file_path] | .[]' "$TRANSCRIPT" 2>/dev/null || true
}
read_results() {
  jq -rs --arg re "$1" '([.[] | (.message.content // .content // []) | arrays[] | select(.type=="tool_use" and .name=="Read" and ((.input.file_path // "") | test($re))) | .id]) as $ids | .[] | (.message.content // .content // []) | arrays[] | select(.type=="tool_result" and ((.tool_use_id // "") as $i | ($ids | index($i)) != null)) | (.content | if type=="array" then map(.text? // "") | join("\n") elif type=="string" then . else "" end)' "$TRANSCRIPT" 2>/dev/null || true
}
# Defects the reviewer reported as "DEFECT: <Critical|Warning> | <class> | <files>" lines are logged here with scripts/log-defect.sh, once each
# (an identical entry for the current commit is skipped). The reviewer has no shell, so it cannot run that script itself.
log_defects() {
  [ -x scripts/log-defect.sh ] || return 0
  local hd dl sev cls files
  hd=$(git rev-parse HEAD 2>/dev/null) || hd=unknown
  printf '%s\n' "$MSG" | tr -d '*`' | grep -E '^[[:space:]]*DEFECT:' | head -40 | while IFS= read -r dl; do
    dl=${dl#*DEFECT:}
    # severity = before the FIRST "|", files = after the LAST "|", class = everything between (a "|" inside the class text stays in the class)
    # ONE awk, one linear pass over the line (no regex that can backtrack): index() finds the first "|", match() the last; the three fields come back one per line
    parsed=$(printf '%s\n' "$dl" | awk 'function tw(s,  i, n, c) { i = 1; n = length(s); while (i <= n && ((c = substr(s, i, 1)) == " " || c == "\t")) i++; while (n >= i && ((c = substr(s, n, 1)) == " " || c == "\t")) n--; return substr(s, i, n - i + 1) }
      function ts(s,  i, n) { i = 1; n = length(s); while (i <= n && substr(s, i, 1) == " ") i++; while (n >= i && substr(s, n, 1) == " ") n--; return substr(s, i, n - i + 1) }
      { line = $0; i = index(line, "|"); cls = ""; files = ""
        if (i == 0) sev = line
        else { sev = substr(line, 1, i - 1); rest = substr(line, i + 1)
          if (match(rest, /\|[^|]*$/)) { files = substr(rest, RSTART + 1); cls = substr(rest, 1, RSTART - 1) } else cls = rest }
        print tw(sev); print tw(cls); n = split(tw(files), parts, ",")
        for (k = 1; k <= n; k++) printf "%s%s", (k > 1 ? "," : ""), ts(parts[k])
        printf "\n" }')
    sev=""; cls=""; files=""
    { IFS= read -r sev; IFS= read -r cls; IFS= read -r files; } <<KIT_DEFECT_PARSED || true
$parsed
KIT_DEFECT_PARSED
    case $sev in Critical|Warning) ;; *) continue ;; esac
    [ -n "$cls" ] || continue
    if [ -f .claude/defects.jsonl ] && jq -es --arg s "$sev" --arg c "$cls" --arg f "$files" --arg m "$hd" 'any(.[]; .severity==$s and .class==$c and ((.files // []) | join(","))==$f and .commit==$m)' .claude/defects.jsonl >/dev/null 2>&1; then continue; fi
    ./scripts/log-defect.sh --severity "$sev" --class "$cls" --files "$files" --source review >/dev/null 2>&1 && rlog "defect logged: $sev / $cls"
  done
}
command -v jq >/dev/null 2>&1 || { say "record-pr-review: jq is not installed"; exit 1; }
[ -x ./scripts/pr-head.sh ] || { say "record-pr-review: scripts/pr-head.sh is missing"; exit 1; }

if [ "${1:-}" = "--by-human" ]; then
  PR="${2:-}"
  case $PR in ''|*[!0-9]*) say "usage: scripts/record-pr-review.sh --by-human <pr-number>"; exit 1 ;; esac
  { [ -t 0 ] && [ -t 1 ]; } || { say "record-pr-review: --by-human needs an interactive terminal"; exit 1; }
  HEAD=$(./scripts/pr-head.sh "$PR" 2>/dev/null || true)
  [ -n "$HEAD" ] || { say "record-pr-review: could not read PR #$PR's head from the host"; exit 1; }
  echo "This records that YOU reviewed PR #$PR at commit $HEAD."
  printf 'Type "reviewed" to confirm: '; read -r ANS
  [ "$ANS" = reviewed ] || { say "record-pr-review: not confirmed, nothing recorded"; exit 1; }
  AGENT_TYPE=human; AGENT_ID="${USER:-unknown}"; TRANSCRIPT=""
else
  INPUT=$(cat)
  AGENT_TYPE=$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null)
  rlog "record-pr-review: hook input keys=$(printf '%s' "$INPUT" | jq -r 'keys|join(",")' 2>/dev/null) agent_type='${AGENT_TYPE:-empty}' agent_id='$(printf '%s' "$INPUT" | jq -r '.agent_id // "empty"' 2>/dev/null)' transcript_readable=$(t=$(printf '%s' "$INPUT" | jq -r '.agent_transcript_path // empty' 2>/dev/null); if [ -n "$t" ] && [ -r "$t" ]; then echo yes; else echo no; fi) last_line='$(printf '%s' "$INPUT" | jq -r '.last_assistant_message // empty' 2>/dev/null | awk 'NF{l=$0} END{print substr(l,1,80)}')'"
  [ "$AGENT_TYPE" = code-reviewer ] || { rlog "record-pr-review: not the code-reviewer (agent_type='${AGENT_TYPE:-empty}') - nothing recorded"; exit 0; }
  TRANSCRIPT=$(printf '%s' "$INPUT" | jq -r '.agent_transcript_path // empty')
  { [ -n "$TRANSCRIPT" ] && [ -r "$TRANSCRIPT" ]; } || { rlog "record-pr-review: hook input names no readable transcript - nothing recorded"; exit 0; }
  # Some Claude Code versions put the reviewer's final message in the hook input (last_assistant_message); others do
  # not, so fall back to the final assistant message in the subagent's own transcript. No message from either source
  # means no marker (fail closed).
  MSG=$(printf '%s' "$INPUT" | jq -r '.last_assistant_message // empty' 2>/dev/null); MSG_SRC="hook field"
  # The SubagentStop hook can fire while the last records (the handback and its result) are still being written, so a transcript
  # read at that instant can stop short, even after an INTERIM assistant text that carries a verdict. So: re-read (default 6 tries,
  # 1 s apart) and stop only when the message came from a SubagentHandback (the final deliverable) or when the file did not grow
  # between two reads. No verdict after that means no marker (fail closed). Each retry is logged.
  if [ -z "$MSG" ] && [ -n "$TRANSCRIPT" ] && [ -r "$TRANSCRIPT" ]; then
    MSG_SRC=transcript; TRIES=0; PREV=-1
    case ${KIT_RECORDER_RETRIES:-6} in ''|*[!0-9]*) MAXTRIES=6 ;; *) MAXTRIES=${KIT_RECORDER_RETRIES:-6} ;; esac
    case ${KIT_RECORDER_WAIT:-1} in ''|*[!0-9]*) WAITS=1 ;; *) WAITS=${KIT_RECORDER_WAIT:-1} ;; esac
    while :; do
      RES=$(jq -rs 'def blocks: (.message.content // .content // []) | if type=="array" then . elif type=="string" then [{"type":"text","text":.}] else [] end; def txt: [blocks[] | select(.type=="text") | .text] | join("\n"); def hb: [blocks[] | select(.type=="tool_use" and .name=="SubagentHandback") | (.input.message // "")] | join("\n"); def other: [blocks[] | select(.type=="tool_use" and .name!="SubagentHandback")] | length; (reduce .[] as $r ({t:"",h:"",l:false}; ($r.type // $r.role // "") as $k | if $k=="assistant" then (($r|txt) as $x | ($r|hb) as $y | ($r|other) as $o | .t = (if $x=="" then .t elif .t=="" then $x else .t + "\n" + $x end) | (if $o>0 then (.h="" | .l=false) else . end) | (if $y!="" then (.h=$y | .l=true) else . end)) elif $k=="user" then (.t="" | .l=false) else . end)) | (if .l then {m:.h,b:true} elif .t != "" then {m:.t,b:false} else {m:.h,b:(.h != "")} end) | [.b, .m] | @json' "$TRANSCRIPT" 2>/dev/null || true)
      HB=$(printf '%s' "$RES" | jq -r '.[0]' 2>/dev/null || true); MSG=$(printf '%s' "$RES" | jq -r '.[1] // empty' 2>/dev/null || true)
      SZ=$(jq -Rrs 'length' "$TRANSCRIPT" 2>/dev/null || echo "?")
      if printf '%s\n' "$MSG" | grep -q 'REVIEW-VERDICT:'; then
        [ "$HB" = true ] && break
        [ "$SZ" = "$PREV" ] && break
      fi
      PREV=$SZ
      TRIES=$((TRIES+1)); [ "$TRIES" -ge "$MAXTRIES" ] && break
      rlog "record-pr-review: no final verdict in the transcript yet, retrying $TRIES/$MAXTRIES"
      sleep "$WAITS"
    done
  fi
  rlog "record-pr-review: final message source=$MSG_SRC length=${#MSG} last_line='$(printf '%s' "$MSG" | awk 'NF{l=$0} END{print substr(l,1,80)}')'"
  PRS=$(read_paths '^('"$ROOT_RE"'/)?\.claude/review-input/pr-[0-9]+\.diff$' | grep -oE 'pr-[0-9]+\.diff$' | grep -oE '[0-9]+' | sort -u)
  [ -n "$PRS" ] || { rlog "record-pr-review: not a PR review (no read of .claude/review-input/pr-<PR#>.diff in the transcript) - nothing recorded"; exit 0; }
  if [ "$(printf '%s\n' "$PRS" | wc -l | tr -d ' ')" -ne 1 ]; then
    say "record-pr-review: this reviewer run read more than one PR's diff - nothing recorded (review one PR per run)"; exit 0
  fi
  PR=$PRS
  log_defects
  rm -f ".claude/.pr-review-pass-$PR" ".claude/.pr-review-pass-$PR.proof"
  AGENT_ID=$(printf '%s' "$INPUT" | jq -r '.agent_id // empty')
  ACTIVE=$(printf '%s' "$INPUT" | jq -r '.stop_hook_active // false')
  VERDICT=$(printf '%s' "$MSG" | tr -d '*`' | awk 'NF{l=$0} END{print l}' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  # The final message could not be read at all (an empty read after the retries): that is not a missing verdict line, so do not tell the
  # reviewer to add one. Say what happened, with the transcript's size and age so a flush race can be told from a truly empty message,
  # record nothing, and do not send the reviewer back (exit 0: fail closed).
  if [ -z "$MSG" ] && [ "$MSG_SRC" = transcript ]; then
    T_BYTES=$(jq -Rrs 'length' "$TRANSCRIPT" 2>/dev/null || echo unknown); T_MTIME=$(stat -f %m "$TRANSCRIPT" 2>/dev/null || stat -c %Y "$TRANSCRIPT" 2>/dev/null || echo unknown)
    say "record-pr-review: the reviewer's final message could not be read from its transcript (${TRIES:-0} retries; transcript $T_BYTES characters, last modified at epoch $T_MTIME, now $(date +%s)): it may not be fully written yet, so nothing was recorded. Re-run the reviewer; this says nothing about the review itself."
    exit 0
  fi
  case $VERDICT in
    "REVIEW-VERDICT: PASS") ;;
    "REVIEW-VERDICT: FAIL") KIT_EV=fail say "record-pr-review: the reviewer's verdict is FAIL - no marker recorded for PR #$PR"; exit 0 ;;
    *) if [ "$ACTIVE" != true ]; then
         say "Finish with a last line of exactly 'REVIEW-VERDICT: PASS' (no Critical issue left) or 'REVIEW-VERDICT: FAIL'. The harness records the review from that line; do not write any marker yourself."
         exit 2
       fi
       say "record-pr-review: the reviewer gave no verdict line - no marker recorded"; exit 0 ;;
  esac
  [ -n "$AGENT_ID" ] || { say "record-pr-review: hook input has no agent_id - no marker recorded"; exit 0; }
  SEEN=$(read_results '^('"$ROOT_RE"'/)?\.claude/review-input/pr-'"$PR"'\.diff$' | grep -oE 'PR-HEAD-SHA: [0-9a-f]{40,64}' | tail -1 | sed 's/^PR-HEAD-SHA: //')
  [ -n "$SEEN" ] || { say "record-pr-review: the reviewer's transcript has no PR-HEAD-SHA line from .claude/review-input/pr-$PR.diff (read to its end) - no marker recorded"; exit 0; }
  # Every line of the prepared PR diff must have been read (see record-review.sh); skipped when no numbered line can be found or the file is gone (2.24.1).
  PRF=".claude/review-input/pr-$PR.diff"
  if [ -r "$PRF" ]; then
    TOTAL=$(wc -l < "$PRF" | tr -d ' ')
    COVER=$(read_results '^('"$ROOT_RE"'/)?\.claude/review-input/pr-'"$PR"'\.diff$' | LC_ALL=C grep -oE $'^[[:space:]]*[0-9]+(\xe2\x86\x92|\t)' | grep -oE '[0-9]+' | sort -un | awk -v n="$TOTAL" '$1>=1 && $1<=n' | wc -l | tr -d ' ')
    if [ "$COVER" -gt 0 ] && [ "$COVER" -lt "$TOTAL" ]; then
      say "record-pr-review: the reviewer read $COVER of the $TOTAL lines of pr-$PR.diff - no marker recorded; it must read the whole file (in chunks if it is long)"; exit 0
    fi
  fi
  HEAD=$(./scripts/pr-head.sh "$PR" 2>/dev/null || true)
  [ -n "$HEAD" ] || { say "record-pr-review: could not read PR #$PR's head from the host - no marker recorded"; exit 0; }
  if [ "$SEEN" != "$HEAD" ]; then
    say "record-pr-review: PR #$PR moved after the diff was read ($SEEN, now $HEAD) - no marker recorded; re-run the reviewer"; exit 0
  fi
fi

mkdir -p .claude
M=".claude/.pr-review-pass-$PR"
rm -f "$M" "$M.proof"
{ echo "version=1"; echo "pr=$PR"; echo "head_sha=$HEAD"; echo "agent_type=$AGENT_TYPE"; echo "agent_id=$AGENT_ID"
  echo "transcript=$TRANSCRIPT"; echo "recorded_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$M.proof"
printf '%s\n' "$HEAD" > "$M"
rlog "record-pr-review: recorded PR #$PR"
kit_event gate.pr-review-recorder pass "recorded a review of PR #$PR ($AGENT_TYPE)"
echo "record-pr-review: recorded PR #$PR ($AGENT_TYPE, head ${HEAD%${HEAD#????????}})"
exit 0
