#!/bin/bash
# Records a code review for the commit gate. The code-reviewer subagent no longer
# writes the marker itself: the harness runs this as a SubagentStop hook when the
# reviewer finishes, so the marker exists only after a real reviewer run that ended
# in a PASS verdict (and whose transcript shows it read the staged diff that scripts/prepare-review.sh wrote). Two legitimate callers, nobody else:
#   1. the SubagentStop hook, matcher "code-reviewer" (hook JSON on stdin);
#   2. a human at a terminal: scripts/record-review.sh --by-human  (break-glass; it
#      refuses without a TTY, so an agent's Bash tool cannot use it).
# Writes .claude/.review-pass (the staged-diff hash) and .claude/.review-pass.proof
# (who recorded it and from which transcript). scripts/verify-review-proof.sh checks
# both. Any run that does not end in a recorded PASS leaves NO marker.
# Limit: against an agent with an unrestricted shell on the same account this is
# friction plus an audit trail, not a cryptographic guarantee - see
# agent-governance-kit.md "How it fits together".
# Exit: 0 done (marker written or not - read the message) - 1 refused - 2 (hook mode
# only) the reviewer ended without a verdict line, so it is told to add one.
set -u
# Run dashboard (2.26.0): a best-effort, synchronous report of what this recorder decided (it never changes a decision, an exit code or a message, but it does run in the gate; silent; reads no stdin).
KIT_SD=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
kit_event() { [ "${KIT_DASHBOARD:-}" = off ] && return 0; [ -n "$KIT_SD" ] && [ -f "$KIT_SD/kit-run-record.sh" ] && { bash "$KIT_SD/kit-run-record.sh" event "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "record-review: not inside a git repository" >&2; exit 1; }
CPD=${CLAUDE_PROJECT_DIR:-}; while [ "${CPD%/}" != "$CPD" ]; do CPD=${CPD%/}; done
case $CPD in /?*) ;; *) CPD="" ;; esac   # empty, relative, or "/" (whose spelling is an empty root, so the pattern below would accept /.claude/review-input/...): no second root
ROOT_RE="($( { printf '%s\n' "$ROOT"; [ -z "$CPD" ] || printf '%s\n' "$CPD"; } | sed 's/[][\.*^$(){}?+|\\\/]/\\&/g' | paste -sd'|' - ))"   # the project root (as git reports it, and as $CLAUDE_PROJECT_DIR spells it) as a regex: the recorders accept only reads of THIS project's prepared files (2.24.2)
LOG=.claude/.recorder.log   # one line per decision, so a run that records nothing can be explained afterwards
rlog() { # one sanitized line: newlines flattened, control characters dropped; a failed append never shows an error; ~256 KB cap
  { [ -L "$LOG" ] && return 0; mkdir -p .claude; [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 262144 ] && mv -f "$LOG" "$LOG.1"
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(printf '%s' "$*" | tr '\n\r' '  ' | tr -d '\000-\037\177')" >> "$LOG"; } 2>/dev/null || true
}
say() { printf '%s\n' "$*" >&2; rlog "$*"; [ "${KIT_EV:-}" = none ] || kit_event gate.review-recorder "${KIT_EV:-warn}" "$*"; }   # a message is a "cannot record" (warn) unless the caller set KIT_EV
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
MARKER=".claude/.review-pass"; PROOF=".claude/.review-pass.proof"
# Reviewer lanes (2.28.0): .claude/review-lanes names the lanes a project requires (correctness = code-reviewer, security = code-reviewer-security,
# tests = code-reviewer-tests), one per line. Absent or empty = single-lane mode (only code-reviewer counts). In lane mode each lane's PASS is kept as a
# record in .claude/.review-lanes.d/<lane>; the marker is written only when every required lane has a record for the SAME staged-diff hash.
LANE_FILE=".claude/review-lanes"; LANE_DIR=".claude/.review-lanes.d"; LANE_MODE=0; REQ=""; LANE=correctness
load_lanes() { # sets REQ (space-separated, correctness first); returns 1 with LANE_ERR set when the file is unusable (fail closed)
  REQ=""; LANE_ERR=""
  [ -e "$LANE_FILE" ] || [ -L "$LANE_FILE" ] || return 0
  if [ -L "$LANE_FILE" ] || [ ! -f "$LANE_FILE" ]; then LANE_ERR="$LANE_FILE is a symlink or not a regular file"; return 1; fi
  [ -r "$LANE_FILE" ] || { LANE_ERR="$LANE_FILE is not readable"; return 1; }
  local ln l seen=""
  while IFS= read -r ln || [ -n "$ln" ]; do
    l=$(printf '%s' "$ln" | sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' | tr -d '\r')
    [ -n "$l" ] || continue
    case $l in correctness|security|tests) ;; *) LANE_ERR="$LANE_FILE names an unknown lane '$l' (known: correctness, security, tests)"; return 1 ;; esac
    case " $seen " in *" $l "*) ;; *) seen="$seen $l" ;; esac
  done < "$LANE_FILE"
  [ -n "$seen" ] || return 0
  REQ="correctness"   # always required when lanes are listed
  for l in $seen; do [ "$l" = correctness ] || REQ="$REQ $l"; done
  return 0
}
void_lanes() { # a FAIL in one lane voids every lane record for this diff
  [ "$LANE_MODE" = 1 ] || return 0
  rm -f "$MARKER" "$PROOF"   # also a marker another lane wrote after this run began
  [ -L "$LANE_DIR" ] && return 0
  local l; for l in correctness security tests; do rm -f "$LANE_DIR/$l" 2>/dev/null; done
  return 0
}
staged_hash() { git diff --cached | shasum -a 256 | cut -d' ' -f1; }   # the one place that hashes the staged diff: plain `git diff --cached`, the text every gate hashes
command -v shasum >/dev/null 2>&1 || { say "record-review: shasum is not installed, cannot hash the staged diff"; exit 1; }

if [ "${1:-}" = "--by-human" ]; then
  { [ -t 0 ] && [ -t 1 ]; } || { say "record-review: --by-human needs an interactive terminal"; exit 1; }
  git diff --cached --quiet && { say "record-review: nothing is staged"; exit 1; }
  NOW_HASH=$(staged_hash)   # the diff the human is shown; checked again after the confirmation (2.24.3)
  echo "This records that YOU reviewed the staged diff: $(git diff --cached --shortstat)"
  HSS_OUT=""; HSS_RC=0
  [ -x scripts/security-sensitive.sh ] && { HSS_OUT=$(bash scripts/security-sensitive.sh 2>/dev/null); HSS_RC=$?; }
  WANT=reviewed
  if [ -n "$HSS_OUT" ] || [ "$HSS_RC" -ne 0 ]; then
    if [ "$HSS_RC" -eq 0 ]; then echo "It includes security-sensitive files:"; printf '%s\n' "$HSS_OUT" | sed 's/^/  /'
    else
      # fail closed, like the reviewer path (a list script that fails counts as sensitive): no list line is printed (what it printed before failing is not a list), and the human must say so
      echo "It may include security-sensitive files: scripts/security-sensitive.sh FAILED (exit $HSS_RC), so the list is unknown: treat the change as security-sensitive."
      WANT="reviewed security"
    fi
    echo "Confirming also means YOU did the security review (SECURITY_STANDARD.md)."
  fi
  printf 'Type "%s" to confirm: ' "$WANT"; read -r ANS
  [ "$ANS" = "$WANT" ] || { say "record-review: not confirmed, nothing recorded"; exit 1; }
  [ "$(staged_hash)" = "$NOW_HASH" ] || { say "record-review: the staged diff changed while you were reviewing it - nothing recorded; review it again"; exit 1; }
  AGENT_TYPE=human; AGENT_ID="${USER:-unknown}"; TRANSCRIPT=""
  { [ -L "$LANE_DIR" ] || [ ! -d "$LANE_DIR" ]; } || rm -f "$LANE_DIR/correctness" "$LANE_DIR/security" "$LANE_DIR/tests" 2>/dev/null   # a human's record is the full marker: pending lane records are cleared
else
  command -v jq >/dev/null 2>&1 || { say "record-review: jq is not installed"; exit 1; }
  INPUT=$(cat)
  AGENT_TYPE=$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null)
  rlog "record-review: hook input keys=$(printf '%s' "$INPUT" | jq -r 'keys|join(",")' 2>/dev/null) agent_type='${AGENT_TYPE:-empty}' agent_id='$(printf '%s' "$INPUT" | jq -r '.agent_id // "empty"' 2>/dev/null)' transcript_readable=$(t=$(printf '%s' "$INPUT" | jq -r '.agent_transcript_path // empty' 2>/dev/null); if [ -n "$t" ] && [ -r "$t" ]; then echo yes; else echo no; fi) last_line='$(printf '%s' "$INPUT" | jq -r '.last_assistant_message // empty' 2>/dev/null | awk 'NF{l=$0} END{print substr(l,1,80)}')'"
  case $AGENT_TYPE in
    code-reviewer) LANE=correctness ;;
    code-reviewer-security) LANE=security ;;
    code-reviewer-tests) LANE=tests ;;
    *) KIT_EV=none say "record-review: not the code-reviewer subagent (agent_type='$AGENT_TYPE') - nothing recorded"; exit 0 ;;
  esac
  # an unusable lanes file fails closed: any existing marker, its proof and the lane records go too, so an earlier PASS cannot outlive a run that is not recorded
  load_lanes || { rm -f "$MARKER" "$PROOF"; { [ -L "$LANE_DIR" ] || [ ! -d "$LANE_DIR" ]; } || rm -f "$LANE_DIR/correctness" "$LANE_DIR/security" "$LANE_DIR/tests" 2>/dev/null; say "record-review: $LANE_ERR - nothing recorded, any marker removed (fail closed)"; exit 0; }
  if [ -z "$REQ" ]; then
    [ "$LANE" = correctness ] || { KIT_EV=none say "record-review: agent_type='$AGENT_TYPE' is not a required lane - nothing recorded"; exit 0; }
  else
    LANE_MODE=1
    case " $REQ " in *" $LANE "*) ;; *) KIT_EV=none say "record-review: agent_type='$AGENT_TYPE' is not a required lane (required: $REQ) - nothing recorded"; exit 0 ;; esac
  fi
  TRANSCRIPT=$(printf '%s' "$INPUT" | jq -r '.agent_transcript_path // empty')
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
      rlog "record-review: no final verdict in the transcript yet, retrying $TRIES/$MAXTRIES"
      sleep "$WAITS"
    done
  fi
  rlog "record-review: final message source=$MSG_SRC length=${#MSG} last_line='$(printf '%s' "$MSG" | awk 'NF{l=$0} END{print substr(l,1,80)}')'"
  # A reviewer run that never read the staged diff that scripts/prepare-review.sh wrote (a canary, a PR-audit re-review, a stray
  # invocation) is not a review of it: record nothing and leave any existing marker alone. What it read must also be THIS diff: the hash in
  # the file's first line and its end marker must equal the hash of the staged diff now, so a change staged after the files were
  # prepared (or a reviewer that stopped before the end of the file) records nothing either.
  if [ -n "$TRANSCRIPT" ] && [ -r "$TRANSCRIPT" ]; then
    STAGED_RE='^('"$ROOT_RE"'/)?\.claude/review-input/staged\.diff$'
    if [ -z "$(read_paths "$STAGED_RE")" ]; then
      say "record-review: this reviewer run never read .claude/review-input/staged.diff (scripts/prepare-review.sh writes it) - nothing recorded, any existing marker left alone"; exit 0
    fi
    NOW_HASH=$(staged_hash)
    READ_TXT=$(read_results "$STAGED_RE")
    READ_HASH=$(printf '%s\n' "$READ_TXT" | grep -oE 'DIFF-SHA256: [0-9a-f]{64}' | head -1 | cut -d' ' -f2 || true)
    # The defects of a reviewer run are logged here, also when its hash went stale (the read path alone shows it was a reviewer run). A PR review
    # (it also read a pr-<N>.diff) is logged by record-pr-review.sh instead, so the two recorders never log the same defect (2.24.1).
    [ -n "$(read_paths '^('"$ROOT_RE"'/)?\.claude/review-input/pr-[0-9]+\.diff$')" ] || log_defects
    if ! { printf '%s\n' "$READ_TXT" | grep -qF "DIFF-SHA256: $NOW_HASH" && printf '%s\n' "$READ_TXT" | grep -qF "END-OF-DIFF: $NOW_HASH"; }; then
      say "record-review: what the reviewer read is not the staged diff as it is now, or it stopped before END-OF-DIFF - nothing recorded, any existing marker left alone; run scripts/prepare-review.sh and the reviewer again (hash the reviewer read: ${READ_HASH:-none}; hash of the staged diff now: $NOW_HASH)"; exit 0
    fi
    # Every line of the prepared file must have been read, not only its first and last chunk. The Read tool numbers its lines ("     1<TAB>text");
    # when no numbered line can be found (another format) or the file is gone from disk, this is skipped and the hash and end marker alone count (2.24.1).
    PF=.claude/review-input/staged.diff
    if [ -r "$PF" ]; then
      TOTAL=$(wc -l < "$PF" | tr -d ' ')
      COVER=$(printf '%s\n' "$READ_TXT" | LC_ALL=C grep -oE $'^[[:space:]]*[0-9]+(\xe2\x86\x92|\t)' | grep -oE '[0-9]+' | sort -un | awk -v n="$TOTAL" '$1>=1 && $1<=n' | wc -l | tr -d ' ')
      if [ "$COVER" -gt 0 ] && [ "$COVER" -lt "$TOTAL" ]; then
        say "record-review: the reviewer read $COVER of the $TOTAL lines of staged.diff - nothing recorded, any existing marker left alone; it must read the whole file (in chunks if it is long)"; exit 0
      fi
    fi
  fi
  rm -f "$MARKER" "$PROOF"      # a reviewer run that does not PASS must leave no marker
  AGENT_ID=$(printf '%s' "$INPUT" | jq -r '.agent_id // empty')
  ACTIVE=$(printf '%s' "$INPUT" | jq -r '.stop_hook_active // false')
  VERDICT=$(printf '%s' "$MSG" | tr -d '*`' | awk 'NF{l=$0} END{print l}' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  # The final message could not be read at all (an empty read after the retries): that is not a missing verdict line, so do not tell the
  # reviewer to add one. Say what happened, with the transcript's size and age so a flush race can be told from a truly empty message,
  # record nothing, and do not send the reviewer back (exit 0: fail closed).
  if [ -z "$MSG" ] && [ "$MSG_SRC" = transcript ]; then
    T_BYTES=$(jq -Rrs 'length' "$TRANSCRIPT" 2>/dev/null || echo unknown); T_MTIME=$(stat -f %m "$TRANSCRIPT" 2>/dev/null || stat -c %Y "$TRANSCRIPT" 2>/dev/null || echo unknown)
    say "record-review: the reviewer's final message could not be read from its transcript (${TRIES:-0} retries; transcript $T_BYTES characters, last modified at epoch $T_MTIME, now $(date +%s)): it may not be fully written yet, so nothing was recorded. Re-run the reviewer; this says nothing about the review itself."
    exit 0
  fi
  case $VERDICT in
    "REVIEW-VERDICT: PASS") ;;
    "REVIEW-VERDICT: FAIL") void_lanes; KIT_EV=fail say "record-review: the reviewer's verdict is FAIL - no marker recorded"; exit 0 ;;
    *) if [ "$ACTIVE" != true ]; then
         say "Finish with a last line of exactly 'REVIEW-VERDICT: PASS' (no Critical issue left) or 'REVIEW-VERDICT: FAIL'. The harness records the review from that line; do not write any marker yourself."
         exit 2
       fi
       void_lanes; say "record-review: the reviewer gave no verdict line - no marker recorded"; exit 0 ;;
  esac
  # A change that touches security-sensitive paths (.claude/security-paths, via scripts/security-sensitive.sh)
  # needs the reviewer's SECURITY-VERDICT line as well; without a PASS there is no marker.
  # A list script that FAILS counts as security-sensitive too: a failing check must not read as "nothing to review" (2.24.1).
  SSOUT=""; SSRC=0
  [ -x scripts/security-sensitive.sh ] && { SSOUT=$(bash scripts/security-sensitive.sh 2>/dev/null); SSRC=$?; }
  if [ -x scripts/security-sensitive.sh ] && { [ -n "$SSOUT" ] || [ "$SSRC" -ne 0 ]; }; then
    SECV=$(printf '%s' "$MSG" | tr -d '*`' | grep -E '^[[:space:]]*SECURITY-VERDICT:' | tail -1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case $SECV in
      "SECURITY-VERDICT: PASS")
        # The OWASP scorecard: all of A01..A10, each PASS, FAIL, or N/A with a reason; any FAIL stops it.
        MSGC=$(printf '%s' "$MSG" | tr -d '*`')
        OW_BAD=""; OW_FAIL=""
        # Which scorecards apply: .claude/owasp-lists names them (top10, api, llm); without the file, the Top 10 only.
        OW_LISTS=top10
        [ -r .claude/owasp-lists ] && OW_LISTS=$(sed 's/#.*//' .claude/owasp-lists | tr ',' ' ' | tr -s '[:space:]' ' ')
        OW_IDS=""
        for lst in $OW_LISTS; do
          case $lst in
            top10) OW_IDS="$OW_IDS A01 A02 A03 A04 A05 A06 A07 A08 A09 A10" ;;
            api) OW_IDS="$OW_IDS API1 API2 API3 API4 API5 API6 API7 API8 API9 API10" ;;
            llm) OW_IDS="$OW_IDS LLM01 LLM02 LLM03 LLM04 LLM05 LLM06 LLM07 LLM08 LLM09 LLM10" ;;
          esac
        done
        [ -n "$OW_IDS" ] || OW_IDS="A01 A02 A03 A04 A05 A06 A07 A08 A09 A10"
        for n in $OW_IDS; do
          L=$(printf '%s\n' "$MSGC" | grep -E "^[[:space:]]*([-+]|[0-9]+[.)])?[[:space:]]*OWASP $n:" | tail -1 | sed -E 's/^[[:space:]]*([-+]|[0-9]+[.)])?[[:space:]]*//')
          case $L in
            "OWASP $n: PASS"*) ;;
            "OWASP $n: FAIL"*) OW_FAIL="$OW_FAIL $n" ;;
            "OWASP $n: N/A"*) RSN=$(printf '%s' "${L#OWASP $n: N/A}" | sed 's/^[^[:alnum:]]*//'); [ "$(printf '%s' "$RSN" | wc -w | tr -d ' ')" -ge 3 ] || OW_BAD="$OW_BAD $n(N/A needs a reason of 3+ words)" ;;
            *) OW_BAD="$OW_BAD $n" ;;
          esac
        done
        if [ -n "$OW_FAIL" ]; then void_lanes; KIT_EV=fail say "record-review: the OWASP scorecard has a FAIL ($OW_FAIL ) - no marker recorded"; exit 0; fi
        if [ -n "$OW_BAD" ]; then
          if [ "$ACTIVE" != true ]; then
            say "The OWASP scorecard is incomplete:$OW_BAD. For a security-sensitive change add ten lines, one per line, each starting with the id (a leading bullet or number is accepted): 'OWASP A01: PASS|FAIL|N/A <evidence or reason>' through 'OWASP A10:' (see the security section of your instructions), then the SECURITY-VERDICT and REVIEW-VERDICT lines."
            exit 2
          fi
          void_lanes; say "record-review: incomplete OWASP scorecard ($OW_BAD ) - no marker recorded"; exit 0
        fi ;;
      "SECURITY-VERDICT: FAIL") void_lanes; KIT_EV=fail say "record-review: the reviewer's security verdict is FAIL - no marker recorded"; exit 0 ;;
      *) if [ "$ACTIVE" != true ]; then
           say "This change touches security-sensitive files ($(bash scripts/security-sensitive.sh | head -3 | tr '\n' ' ')...). Do the security review and add a line exactly 'SECURITY-VERDICT: PASS' or 'SECURITY-VERDICT: FAIL' before the REVIEW-VERDICT line. The harness records no review without it."
           exit 2
         fi
         void_lanes; say "record-review: no SECURITY-VERDICT line for a security-sensitive change - no marker recorded"; exit 0 ;;
    esac
  fi
  [ -n "$AGENT_ID" ] || { say "record-review: hook input has no agent_id - no marker recorded"; exit 0; }
  { [ -n "$TRANSCRIPT" ] && [ -r "$TRANSCRIPT" ]; } || { say "record-review: hook input names no readable reviewer transcript - no marker recorded"; exit 0; }
  git diff --cached --quiet && { say "record-review: nothing is staged, so there is nothing to bind the review to - stage the changes and re-run the reviewer"; exit 0; }
  # The review is of the diff the reviewer's Read carried (NOW_HASH). Something may have staged a change since: the marker is written from
  # the hash that was checked, and nothing is recorded when the staged diff no longer equals it (2.24.3).
  [ "$(staged_hash)" = "${NOW_HASH:-}" ] || { say "record-review: the staged diff changed while the review ran (after what the reviewer read was checked) - nothing recorded; stage the final changes and re-run the reviewer"; exit 0; }
fi

rm -f "$MARKER" "$PROOF"
HASH=${NOW_HASH:-}
[ -n "$HASH" ] || HASH=$(staged_hash)
case "$HASH" in *[!0-9a-f]*|"") HASH="" ;; esac
[ "${#HASH}" -eq 64 ] || { say "record-review: could not hash the staged diff"; exit 1; }
mkdir -p .claude
LANES_LINE=""
if [ "$LANE_MODE" = 1 ]; then
  # Keep this lane's PASS as a record, then write the marker only when every required lane has a record for THIS staged-diff hash.
  { [ -L "$LANE_DIR" ] || { [ -e "$LANE_DIR" ] && [ ! -d "$LANE_DIR" ]; }; } && { say "record-review: $LANE_DIR is a symlink or not a directory - nothing recorded (fail closed)"; exit 0; }
  mkdir -p "$LANE_DIR" 2>/dev/null; [ -d "$LANE_DIR" ] && [ ! -L "$LANE_DIR" ] || { say "record-review: cannot create $LANE_DIR - nothing recorded"; exit 0; }
  for l in $REQ; do   # a record for another diff is stale: it does not count and goes when a newer record is written
    [ "$l" = "$LANE" ] && continue
    [ -f "$LANE_DIR/$l" ] && [ "$(sed -n 's/^diff_sha256=//p' "$LANE_DIR/$l" | head -1)" != "$HASH" ] && rm -f "$LANE_DIR/$l"
  done
  LTMP="$LANE_DIR/.$LANE.$$.tmp"
  { echo "version=1"; echo "lane=$LANE"; echo "diff_sha256=$HASH"; echo "agent_type=$AGENT_TYPE"; echo "agent_id=$AGENT_ID"
    echo "transcript=$TRANSCRIPT"; echo "recorded_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$LTMP" && mv -f "$LTMP" "$LANE_DIR/$LANE" || { rm -f "$LTMP"; say "record-review: could not write the lane record for $LANE - nothing recorded"; exit 0; }
  MISSING=""
  for l in $REQ; do
    if [ -f "$LANE_DIR/$l" ] && [ ! -L "$LANE_DIR/$l" ] && [ "$(sed -n 's/^diff_sha256=//p' "$LANE_DIR/$l" | head -1)" = "$HASH" ]; then :; else MISSING="$MISSING $l"; fi
  done
  if [ -n "$MISSING" ]; then
    rlog "record-review: lane $LANE passed (diff ${HASH%${HASH#????????}}); still waiting for:$MISSING"
    kit_event gate.review-recorder pass "lane $LANE passed; waiting for:$MISSING"
    echo "record-review: lane $LANE passed (diff ${HASH%${HASH#????????}}); no marker yet, still waiting for lanes:$MISSING"
    exit 0
  fi
  LANES_LINE=$(printf '%s' "$REQ" | tr ' ' ',')
fi
{ echo "version=1"; echo "diff_sha256=$HASH"; echo "agent_type=$AGENT_TYPE"; echo "agent_id=$AGENT_ID"
  echo "transcript=$TRANSCRIPT"; echo "recorded_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  if [ -n "$LANES_LINE" ]; then
    echo "lanes=$LANES_LINE"
    for l in $REQ; do echo "lane_${l}_agent_id=$(sed -n 's/^agent_id=//p' "$LANE_DIR/$l" | head -1)"; echo "lane_${l}_transcript=$(sed -n 's/^transcript=//p' "$LANE_DIR/$l" | head -1)"; done
  fi; } > "$PROOF"
printf '%s\n' "$HASH" > "$MARKER"
# The lane records stay until the commit (the post-commit hook removes them; a newer diff makes them stale): a second recorder run for the same lane,
# such as a hook matcher that fires twice, then finds every record again and writes the same marker instead of losing it.
rlog "record-review: recorded ($AGENT_TYPE, diff ${HASH%${HASH#????????}})"
kit_event gate.review-recorder pass "recorded a review ($AGENT_TYPE)"
echo "record-review: recorded ($AGENT_TYPE, diff ${HASH%${HASH#????????}})"
exit 0
