#!/bin/bash
# Tests for the vendored AI Governance Kit gate scripts that decide whether a commit is allowed (Kit 2.28.0). Plain bash, no framework:
# each case builds a throwaway git repository under a private temp folder, copies the scripts under test into it, runs them with stub hook
# input, and asserts exit codes and the files left behind. Nothing here touches this repository's own markers, lane records or hooks.
# Run:  bash tests/kit/run-kit-gate-tests.sh        (also run on every commit by .claude/ci-checks.d/14-kit-gate-tests.sh)
# Covers: lane-quorum review recorder + proof check + guard + prepare-review lane list, the parallel check runner in ci-local.sh,
# check-model-pins.sh (lane pins), and the three advisory checks (audit-freshness, allowlist-expiry, pr-template) with 12-kit-advisory.sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "${KIT_GATE_TEST_REPO:-$HERE/../..}" && pwd -P)   # KIT_GATE_TEST_REPO: run against a (deliberately broken) copy to see the tests fail
export KIT_DASHBOARD=off
for t in jq git shasum awk sed; do command -v "$t" >/dev/null 2>&1 || { echo "kit-gate-tests: $t is not installed, cannot run" >&2; exit 2; }; done

# A hook (pre-commit) exports GIT_INDEX_FILE and sometimes GIT_DIR / GIT_WORK_TREE: none may reach the throwaway repositories below.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_QUARANTINE_PATH
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
# The temp folder must exist before anything is resolved or deleted: `cd ""` succeeds in bash, so an empty mktemp result must never reach it.
TMP_RAW=$(mktemp -d "${TMPDIR:-/tmp}/kit-gate-tests.XXXXXX") || { echo "kit-gate-tests: cannot create a temporary folder" >&2; exit 2; }
{ [ -n "$TMP_RAW" ] && [ -d "$TMP_RAW" ]; } || { echo "kit-gate-tests: cannot create a temporary folder" >&2; exit 2; }
TMP_ROOT=$(cd "$TMP_RAW" && pwd -P) || exit 2
cleanup() { case $TMP_ROOT in */kit-gate-tests.??????) rm -rf "$TMP_ROOT" ;; esac; }   # only ever a folder this run made
trap cleanup EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1" >&2; }
expect_rc() { # expect_rc <name> <want> <got>
  if [ "$2" = "$3" ]; then ok; else bad "$1 (exit $3, wanted $2)"; fi
}
expect_has() { # expect_has <name> <text> <needle>
  case $2 in *"$3"*) ok ;; *) bad "$1 (output lacks '$3'): $(printf '%s' "$2" | head -c 300)" ;; esac
}
expect_file() { if [ -e "$2" ]; then ok; else bad "$1 (missing $2)"; fi; }
expect_nofile() { if [ ! -e "$2" ] && [ ! -L "$2" ]; then ok; else bad "$1 (unexpected $2)"; fi; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else bad "$1 ('$3' != '$2')"; fi; }

new_repo() { # new_repo <name> <script...>: a git repo in $TMP_ROOT/<name> with the named scripts copied from this repository
  local d="$TMP_ROOT/$1"; shift
  mkdir -p "$d/scripts" "$d/.claude" && cd "$d" || exit 2
  git init -q . || exit 2
  [ "$(git rev-parse --absolute-git-dir 2>/dev/null)" = "$d/.git" ] || { echo "kit-gate-tests: git is not using the throwaway repository $d, refusing to go on" >&2; exit 2; }
  git config user.email t@example.invalid && git config user.name t && git config commit.gpgsign false
  local s; for s in "$@"; do cp "$REPO/scripts/$s" "scripts/$s"; done
  R=$d
}

export GIT_CEILING_DIRECTORIES="$TMP_ROOT"
if [ "${1:-}" = "--env-check" ]; then new_repo envchk; git rev-parse --absolute-git-dir; exit 0; fi   # used by the hook-environment test below

echo "kit-gate-tests: git hook environment cannot reach another repository"
SENT="$TMP_ROOT/sentinel"; mkdir -p "$SENT" && git -C "$SENT" init -q . && git -C "$SENT" config user.name sentinel
SENT_CFG=$(cat "$SENT/.git/config"); SENT_IDX=$(ls -la "$SENT/.git" | grep -c index || true)
CHK=$(cd "$TMP_ROOT" && GIT_DIR="$SENT/.git" GIT_WORK_TREE="$SENT" GIT_INDEX_FILE="$SENT/.git/index" bash "$HERE/run-kit-gate-tests.sh" --env-check 2>&1); CRC=$?
expect_rc "hook env: the harness runs with GIT_DIR and GIT_INDEX_FILE set" 0 "$CRC"
expect_has "hook env: its git works in a throwaway repository" "$CHK" "/envchk/.git"
case $CHK in *"$SENT"*) bad "hook env: its git used the sentinel repository" ;; *) ok ;; esac
expect_eq "hook env: the sentinel's config is unchanged" "$SENT_CFG" "$(cat "$SENT/.git/config")"
expect_eq "hook env: the sentinel has no new index" "$SENT_IDX" "$(ls -la "$SENT/.git" | grep -c index || true)"
expect_eq "hook env: the sentinel has no remote" "" "$(git -C "$SENT" remote)"
BAD_TMP=$(cd "$TMP_ROOT" && TMPDIR=/nonexistent-kit-gate-dir bash "$HERE/run-kit-gate-tests.sh" --env-check 2>&1); expect_rc "temp folder: an unusable TMPDIR exits 2 and deletes nothing" 2 "$?"
expect_file "temp folder: the harness's own files are untouched after that" "$HERE/run-kit-gate-tests.sh"
cd "$TMP_ROOT"

# ---------------------------------------------------------------------------------------------------------------------------------
# A. Lane-quorum review recorder, proof check, guard, prepare-review
# ---------------------------------------------------------------------------------------------------------------------------------
echo "kit-gate-tests: lane-quorum recorder"
new_repo rec record-review.sh verify-review-proof.sh
M=.claude/.review-pass; P=.claude/.review-pass.proof; LD=.claude/.review-lanes.d
mkdir -p .claude/review-input && printf 'x\n' > a.txt && git add a.txt
shash() { git diff --cached | shasum -a 256 | cut -d' ' -f1; }
H=$(shash)
mk_transcript() { # mk_transcript <file> <hash>: a reviewer transcript that Read the prepared staged diff (carrying that hash and the end marker)
  jq -nc --arg p "$R/.claude/review-input/staged.diff" '{type:"assistant",message:{content:[{type:"tool_use",id:"t1",name:"Read",input:{file_path:$p}}]}}' > "$1"
  jq -nc --arg t "DIFF-SHA256: $2
body
END-OF-DIFF: $2" '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"t1",content:$t}]}}' >> "$1"
}
run_lane() { # run_lane <agent_type> <last line> [hash for the transcript] -> recorder output; sets RC
  local at=$1 verdict=$2 th=${3:-$H} tr="$R/.tr-$1"
  mk_transcript "$tr" "$th"
  OUT=$(jq -nc --arg a "$at" --arg m "reviewed.
$verdict" --arg t "$tr" --arg id "id-$at" '{agent_type:$a,agent_id:$id,agent_transcript_path:$t,last_assistant_message:$m}' | bash scripts/record-review.sh 2>&1); RC=$?
}
lane_hash() { sed -n 's/^diff_sha256=//p' "$LD/$1" 2>/dev/null | head -1; }

# single-lane mode (no lanes file): only code-reviewer counts, and a PASS writes the marker
run_lane code-reviewer-tests "REVIEW-VERDICT: PASS"; expect_rc "single-lane: tests agent exits 0" 0 "$RC"
expect_nofile "single-lane mode: a lane agent alone records nothing" "$M"
run_lane code-reviewer "REVIEW-VERDICT: PASS"; expect_rc "single-lane: reviewer PASS exits 0" 0 "$RC"
expect_eq "single-lane: marker holds the staged hash" "$H" "$(cat "$M" 2>/dev/null)"
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check accepts a recorded single-lane review" 0 $?
run_lane code-reviewer "REVIEW-VERDICT: FAIL"; expect_nofile "single-lane: a FAIL removes the marker" "$M"
run_lane code-reviewer "no verdict here"; expect_rc "no verdict line asks the reviewer to add one (exit 2)" 2 "$RC"; expect_nofile "no verdict line leaves no marker" "$M"
run_lane code-reviewer "REVIEW-VERDICT: PASS" "$(printf '0%.0s' $(seq 64))"; expect_nofile "a transcript that read another diff records nothing" "$M"
OUT=$(printf '{"agent_type":"general-purpose","agent_id":"x"}' | bash scripts/record-review.sh 2>&1); expect_rc "a non-reviewer agent_type exits 0" 0 $?; expect_nofile "a non-reviewer agent_type records nothing" "$M"

# lane mode: all three lanes required
printf 'correctness\nsecurity\ntests\n' > .claude/review-lanes
rm -f "$M" "$P"; rm -rf "$LD"
run_lane code-reviewer "REVIEW-VERDICT: PASS"; expect_nofile "lanes: correctness alone writes no marker" "$M"
expect_eq "lanes: correctness record holds the hash" "$H" "$(lane_hash correctness)"
expect_has "lanes: the message names the missing lanes" "$OUT" "still waiting for lanes: security tests"
run_lane code-reviewer-security "REVIEW-VERDICT: PASS"; expect_nofile "lanes: two of three writes no marker" "$M"
expect_eq "lanes: security record holds the hash" "$H" "$(lane_hash security)"
run_lane code-reviewer-tests "REVIEW-VERDICT: PASS"; expect_eq "lanes: the third PASS writes the marker" "$H" "$(cat "$M" 2>/dev/null)"
expect_has "lanes: the proof lists the lanes" "$(cat "$P" 2>/dev/null)" "lanes=correctness,security,tests"
for l in correctness security tests; do expect_has "lanes: the proof names the $l lane run" "$(cat "$P" 2>/dev/null)" "lane_${l}_agent_id=id-"; done
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check accepts a full-quorum review" 0 $?
run_lane code-reviewer-tests "REVIEW-VERDICT: PASS"; expect_eq "lanes: a second run of the same lane keeps the same marker (idempotent)" "$H" "$(cat "$M" 2>/dev/null)"
# a FAIL in one lane voids the marker, the proof and every lane record
run_lane code-reviewer-security "REVIEW-VERDICT: FAIL"
expect_nofile "lanes: a FAIL removes the marker" "$M"; expect_nofile "lanes: a FAIL removes the proof" "$P"
for l in correctness security tests; do expect_nofile "lanes: a FAIL removes the $l record" "$LD/$l"; done
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check rejects after a FAIL" 1 $?
# a lane that passes after the staged diff changed does not combine with records of the old diff
run_lane code-reviewer "REVIEW-VERDICT: PASS"; run_lane code-reviewer-security "REVIEW-VERDICT: PASS"
printf 'y\n' > b.txt && git add b.txt; H2=$(shash)
run_lane code-reviewer-tests "REVIEW-VERDICT: PASS" "$H2"
expect_nofile "lanes: two stale records plus a fresh one write no marker" "$M"
expect_nofile "lanes: the stale correctness record is removed" "$LD/correctness"
expect_nofile "lanes: the stale security record is removed" "$LD/security"
expect_eq "lanes: the fresh tests record is kept" "$H2" "$(lane_hash tests)"
H=$H2
# the lane list fails closed
run_lane code-reviewer "REVIEW-VERDICT: PASS"; run_lane code-reviewer-security "REVIEW-VERDICT: PASS"; run_lane code-reviewer-tests "REVIEW-VERDICT: PASS"
expect_file "setup: a marker exists before the lane list goes bad" "$M"
printf 'correctness\nbogus\n' > .claude/review-lanes
run_lane code-reviewer "REVIEW-VERDICT: PASS"; expect_nofile "unknown lane name: no marker (fail closed)" "$M"
expect_nofile "unknown lane name: lane records cleared" "$LD/security"
expect_has "unknown lane name is reported" "$OUT" "unknown lane 'bogus'"
printf 'correctness\nsecurity\ntests\n' > .claude/review-lanes
run_lane code-reviewer "REVIEW-VERDICT: PASS"; run_lane code-reviewer-security "REVIEW-VERDICT: PASS"; run_lane code-reviewer-tests "REVIEW-VERDICT: PASS"
expect_file "setup: a marker exists before the lane list becomes a symlink" "$M"
rm -f .claude/review-lanes; printf 'tests\n' > "$R/real-lanes"; ln -s "$R/real-lanes" .claude/review-lanes
run_lane code-reviewer "REVIEW-VERDICT: PASS"; expect_nofile "symlinked lane list: no marker (fail closed)" "$M"
expect_has "symlinked lane list is reported" "$OUT" "symlink"
rm -f .claude/review-lanes; printf 'security\n' > .claude/review-lanes   # correctness is always added
rm -rf "$LD"; run_lane code-reviewer-security "REVIEW-VERDICT: PASS"; expect_nofile "correctness is required even when the file omits it" "$M"
run_lane code-reviewer "REVIEW-VERDICT: PASS"; expect_file "correctness plus the listed lane writes the marker" "$M"
run_lane code-reviewer-tests "REVIEW-VERDICT: PASS"; expect_has "a lane that is not listed records nothing" "$OUT" "not a required lane"
# the lane directory must be a real directory
printf 'correctness\nsecurity\ntests\n' > .claude/review-lanes
rm -rf "$LD" "$M" "$P"; mkdir "$R/elsewhere"; ln -s "$R/elsewhere" "$LD"
run_lane code-reviewer "REVIEW-VERDICT: PASS"
expect_nofile "a symlinked lane directory: nothing recorded" "$M"; expect_eq "a symlinked lane directory: nothing written through it" "" "$(ls "$R/elsewhere")"
expect_has "a symlinked lane directory is reported" "$OUT" "symlink or not a directory"
rm -f "$LD"
# the proof check on forged or broken proofs
rm -f "$M" "$P"
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: no marker" 1 $?
printf '%s\n' "$H" > "$M"; bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: a marker without a proof is refused" 1 $?
printf 'diff_sha256=%s\nagent_type=something-else\nagent_id=x\ntranscript=%s\n' "$H" "$R/.tr-code-reviewer" > "$P"
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: an unknown agent type is refused" 1 $?
printf 'diff_sha256=%s\nagent_type=code-reviewer-tests\nagent_id=x\ntranscript=%s\n' "$H" "$R/does-not-exist" > "$P"
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: a lane agent with no transcript on disk is refused" 1 $?
printf 'diff_sha256=%s\nagent_type=code-reviewer-tests\nagent_id=\ntranscript=%s\n' "$H" "$R/.tr-code-reviewer" > "$P"
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: a proof with no agent_id is refused" 1 $?
printf 'diff_sha256=%s\nagent_type=code-reviewer-tests\nagent_id=x\ntranscript=%s\n' "$H" "$R/.tr-code-reviewer" > "$P"
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: a complete lane proof is accepted" 0 $?
printf 'z\n' > c.txt && git add c.txt
bash scripts/verify-review-proof.sh >/dev/null 2>&1; expect_rc "proof check: a staged change after the review is refused" 1 $?

echo "kit-gate-tests: reviewer-lane guard"
new_repo grd guard-review-marker.sh
guard() { # guard <json> -> OUT (stdout+stderr), RC
  OUT=$(printf '%s' "$1" | bash scripts/guard-review-marker.sh 2>&1); RC=$?
}
gw() { jq -nc --arg a "$1" --arg t "$2" --arg p "$3" '{tool_name:$t,agent_type:$a,tool_input:{file_path:$p}}'; }
gb() { jq -nc --arg a "$1" --arg c "$2" '{tool_name:"Bash",agent_type:$a,tool_input:{command:$c}}'; }
guard "$(gw code-reviewer-tests Write .claude/agent-memory/code-reviewer/x.md)"; expect_rc "guard: the tests lane may not write another lane's memory" 2 "$RC"
guard "$(gw code-reviewer-security Write .claude/agent-memory/code-reviewer-tests/x.md)"; expect_rc "guard: the security lane may not write the tests lane's memory" 2 "$RC"
guard "$(gw code-reviewer-tests Write .claude/agent-memory/code-reviewer-tests/x.md)"; expect_rc "guard: a lane may write its own memory" 0 "$RC"
guard "$(gw code-reviewer-tests Write "$R/.claude/agent-memory/code-reviewer-tests/x.md")"; expect_rc "guard: a lane may write its own memory by absolute path" 0 "$RC"
guard "$(gw code-reviewer-tests Write .claude/agent-memory/code-reviewer-tests/../code-reviewer/x.md)"; expect_rc "guard: a lane memory path with .. is refused" 2 "$RC"
guard "$(gw code-reviewer-security Write src/app.js)"; expect_rc "guard: a lane may not write project files" 2 "$RC"
guard "$(gw general-purpose Write .claude/.review-lanes.d/tests)"; expect_rc "guard: no agent may write a lane record" 2 "$RC"
guard "$(gw general-purpose Edit .claude/.review-pass)"; expect_rc "guard: no agent may write the review marker" 2 "$RC"
guard "$(gw general-purpose Write .claude/.REVIEW-PASS.proof)"; expect_rc "guard: the marker proof is refused in any letter case" 2 "$RC"
guard "$(gw general-purpose Write .claude/review-lanes)"; expect_rc "guard: the lane list is a gate file: ask, not deny" 0 "$RC"; expect_has "guard: the lane list asks the user" "$OUT" '"permissionDecision": "ask"'
guard "$(gw general-purpose Write .claude/agents/code-reviewer-tests.md)"; expect_has "guard: the tests lane agent file asks the user" "$OUT" '"permissionDecision": "ask"'
guard "$(gw general-purpose Write .claude/agents/code-reviewer-security.md)"; expect_has "guard: the security lane agent file asks the user" "$OUT" '"permissionDecision": "ask"'
guard "$(gw general-purpose Write scripts/check-pr-template.sh)"; expect_has "guard: a new advisory script asks the user" "$OUT" '"permissionDecision": "ask"'
guard "$(gw general-purpose Write docs/notes.md)"; expect_rc "guard: an ordinary file passes" 0 "$RC"; expect_eq "guard: an ordinary file produces no prompt" "" "$OUT"
for a in code-reviewer code-reviewer-security code-reviewer-tests; do
  guard "$(gb "$a" "ls")"; expect_rc "guard: $a has no shell" 2 "$RC"
done
guard "$(gb general-purpose "echo x > .claude/.review-lanes.d/tests")"; expect_rc "guard: a command writing a lane record is denied" 2 "$RC"
guard "$(gb general-purpose "cat .claude/.review-lanes.d/tests")"; expect_rc "guard: a plain read of a lane record is allowed" 0 "$RC"
guard "$(gb general-purpose "bash scripts/record-review.sh")"; expect_rc "guard: running the recorder is denied" 2 "$RC"
guard "$(gb general-purpose "ls docs")"; expect_rc "guard: an ordinary command passes" 0 "$RC"
rd() { jq -nc --arg a "$1" --arg p "$2" '{tool_name:"Read",agent_type:$a,tool_input:{file_path:$p}}'; }
for a in code-reviewer code-reviewer-security code-reviewer-tests; do
  guard "$(rd "$a" /etc/passwd)"; expect_rc "guard: $a may not read outside the project" 2 "$RC"
  guard "$(rd "$a" "$R/.claude/review-input/staged.diff")"; expect_rc "guard: $a may read the prepared diff" 0 "$RC"
  guard "$(rd "$a" "$R/../outside.txt")"; expect_rc "guard: $a may not read with .." 2 "$RC"
done
guard '{"tool_name":'; expect_rc "guard: unreadable hook input fails closed" 2 "$RC"

echo "kit-gate-tests: prepare-review lane matching"
new_repo prep prepare-review.sh
printf 'x\n' > a.txt && git add a.txt
hook() { printf '%s' "{\"tool_input\":{\"subagent_type\":\"$1\",\"prompt\":\"review\"}}" | bash scripts/prepare-review.sh --hook >/dev/null 2>&1; }
STAGED=.claude/review-input/staged.diff
for a in code-reviewer code-reviewer-security code-reviewer-tests; do
  rm -rf .claude/review-input; hook "$a"; expect_file "prepare-review: hook mode prepares input for $a" "$STAGED"
  expect_eq "prepare-review: the prepared diff carries the staged hash ($a)" "DIFF-SHA256: $(git diff --cached | shasum -a 256 | cut -d' ' -f1)" "$(head -1 "$STAGED")"
done
rm -rf .claude/review-input; hook general-purpose; expect_nofile "prepare-review: hook mode ignores other agents" "$STAGED"
rm -rf .claude/review-input; hook code-reviewer-other; expect_nofile "prepare-review: hook mode ignores a lookalike agent name" "$STAGED"
bash scripts/prepare-review.sh --bogus >/dev/null 2>&1; expect_rc "prepare-review: an unknown argument exits 1" 1 $?

# ---------------------------------------------------------------------------------------------------------------------------------
# B. Parallel check runner, model pins, advisory checks
# ---------------------------------------------------------------------------------------------------------------------------------
echo "kit-gate-tests: lane void on every verdict path (security-sensitive change)"
new_repo sec record-review.sh verify-review-proof.sh security-sensitive.sh
chmod +x scripts/security-sensitive.sh
mkdir -p .claude/review-input; printf '^a\\.txt$\n' > .claude/security-paths; printf 'correctness\nsecurity\ntests\n' > .claude/review-lanes
printf 'x\n' > a.txt && git add a.txt; H=$(shash)
run_msg() { # run_msg <agent_type> <full final message> [stop_hook_active true|false] -> OUT, RC
  local at=$1 msg=$2 act=${3:-false} tr="$R/.tr-$1"
  mk_transcript "$tr" "$H"
  OUT=$(jq -nc --arg a "$at" --arg m "$msg" --arg t "$tr" --arg id "id-$at" --argjson act "$act" '{agent_type:$a,agent_id:$id,agent_transcript_path:$t,last_assistant_message:$m,stop_hook_active:$act}' | bash scripts/record-review.sh 2>&1); RC=$?
}
owasp() { local i; for i in 01 02 03 04 05 06 07 08 09 10; do printf 'OWASP A%s: N/A not applicable here\n' "$i"; done; }
SECOK="reviewed.
$(owasp)
SECURITY-VERDICT: PASS
REVIEW-VERDICT: PASS"
arm() { # two lanes passed on the sensitive diff, security still to come
  rm -rf "$LD" "$M" "$P"
  run_msg code-reviewer "$SECOK"; run_msg code-reviewer-tests "$SECOK"
  expect_file "setup: correctness record exists" "$LD/correctness"; expect_file "setup: tests record exists" "$LD/tests"
}
voided() { expect_nofile "$1: marker" "$M"; expect_nofile "$1: correctness record voided" "$LD/correctness"; expect_nofile "$1: tests record voided" "$LD/tests"; }
kept() { expect_file "$1: correctness record kept" "$LD/correctness"; expect_file "$1: tests record kept" "$LD/tests"; }
arm; run_msg code-reviewer-security "$SECOK"; expect_eq "sensitive: a full scorecard from every lane writes the marker" "$H" "$(cat "$M" 2>/dev/null)"
arm; run_msg code-reviewer-security "reviewed.
$(owasp)
SECURITY-VERDICT: FAIL
REVIEW-VERDICT: PASS"; voided "sensitive: SECURITY-VERDICT FAIL"
arm; run_msg code-reviewer-security "reviewed.
$(owasp | sed 's/^OWASP A03: .*/OWASP A03: FAIL injectable/')
SECURITY-VERDICT: PASS
REVIEW-VERDICT: PASS"; voided "sensitive: an OWASP FAIL line"
arm; run_msg code-reviewer-security "reviewed.
SECURITY-VERDICT: PASS
REVIEW-VERDICT: PASS" false; expect_rc "sensitive: an incomplete scorecard asks the reviewer to finish (exit 2)" 2 "$RC"; kept "sensitive: incomplete scorecard, first stop"
run_msg code-reviewer-security "reviewed.
SECURITY-VERDICT: PASS
REVIEW-VERDICT: PASS" true; expect_rc "sensitive: an incomplete scorecard on the repeat stop exits 0" 0 "$RC"; voided "sensitive: incomplete scorecard, repeat stop"
arm; run_msg code-reviewer-security "reviewed.
REVIEW-VERDICT: PASS" false; expect_rc "sensitive: no SECURITY-VERDICT asks the reviewer to add one (exit 2)" 2 "$RC"; kept "sensitive: no security verdict, first stop"
run_msg code-reviewer-security "reviewed.
REVIEW-VERDICT: PASS" true; voided "sensitive: no security verdict, repeat stop"
arm; run_msg code-reviewer-security "reviewed. nothing else" false; expect_rc "sensitive: no REVIEW-VERDICT asks the reviewer to add one (exit 2)" 2 "$RC"; kept "sensitive: no review verdict, first stop"
run_msg code-reviewer-security "reviewed. nothing else" true; expect_rc "sensitive: no REVIEW-VERDICT on the repeat stop exits 0" 0 "$RC"; voided "sensitive: no review verdict, repeat stop"
# a symlinked individual lane record counts as missing
arm; cp "$LD/correctness" "$R/copy-of-correctness"; rm -f "$LD/correctness"; ln -s "$R/copy-of-correctness" "$LD/correctness"
run_msg code-reviewer-security "$SECOK"; expect_nofile "a symlinked lane record counts as missing: no marker" "$M"
# a lane that is not an agent of the project is not required, and the lane order does not matter
arm; run_msg code-reviewer-security "$SECOK"; expect_file "lanes finishing in any order still write the marker" "$M"

echo "kit-gate-tests: post-commit clears one-shot gate state"
new_repo pc
mkdir -p .husky .claude/.review-lanes.d && cp "$REPO/.husky/post-commit" .husky/post-commit && chmod +x .husky/post-commit
git config core.hooksPath .husky
printf 'x\n' > a.txt && git add a.txt
printf 'h\n' > .claude/.review-pass; printf 'p\n' > .claude/.review-pass.proof; printf 'diff_sha256=h\n' > .claude/.review-lanes.d/correctness
git commit -q -m "chore: test" >/dev/null 2>&1; expect_rc "post-commit: the commit succeeds" 0 $?
expect_nofile "post-commit: the marker is removed" "$M"; expect_nofile "post-commit: the proof is removed" "$P"; expect_nofile "post-commit: the lane records are removed" "$LD"

echo "kit-gate-tests: prepare-review without jq"
new_repo nojq prepare-review.sh
mkdir -p .claude/review-input; printf 'x\n' > a.txt && git add a.txt
SAFE_PATH=/usr/bin:/bin:/usr/sbin:/sbin
if PATH=$SAFE_PATH command -v jq >/dev/null 2>&1 || ! PATH=$SAFE_PATH command -v git >/dev/null 2>&1; then echo "  (skipped: no jq-free PATH with git here)"
else
  nojq() { printf '%s' "{\"tool_input\":{\"subagent_type\":\"$1\"}}" | PATH=$SAFE_PATH bash scripts/prepare-review.sh --hook >/dev/null 2>&1; }
  for a in code-reviewer code-reviewer-security code-reviewer-tests; do
    printf 'old\n' > .claude/review-input/staged.diff; nojq "$a"; expect_nofile "prepare-review: without jq, a stale prepared diff is removed for $a" .claude/review-input/staged.diff
  done
  printf 'old\n' > .claude/review-input/staged.diff; nojq code-reviewer-other; expect_file "prepare-review: without jq, a lookalike name leaves the files alone" .claude/review-input/staged.diff
  printf 'old\n' > .claude/review-input/staged.diff; nojq general-purpose; expect_file "prepare-review: without jq, another agent leaves the files alone" .claude/review-input/staged.diff
fi

echo "kit-gate-tests: guard gate-file lists (Bash and Write paths)"
cd "$TMP_ROOT/grd" && R=$TMP_ROOT/grd
for f in .claude/audit-cadence .claude/audit-cadence-required .claude/pr-template-required .claude/audit-accepted .claude/review-lanes .claude/agents/code-reviewer-security.md .claude/agents/code-reviewer-tests.md scripts/check-audit-freshness.sh scripts/check-allowlist-expiry.sh scripts/check-pr-template.sh; do
  guard "$(gw general-purpose Write "$f")"; expect_has "guard: a Write to $f asks the user" "$OUT" '"permissionDecision": "ask"'
  guard "$(gw general-purpose Edit "$R/$f")"; expect_has "guard: an Edit to $f by absolute path asks the user" "$OUT" '"permissionDecision": "ask"'
  guard "$(gb general-purpose "echo x > $f")"; expect_has "guard: a shell redirect into $f asks the user" "$OUT" '"permissionDecision": "ask"'
  guard "$(gb general-purpose "cat $f")"; expect_eq "guard: a plain read of $f passes without a prompt" "" "$OUT"
done
guard "$(gb general-purpose "sed -i s/5-5/5-4/ .claude/agents/code-reviewer-tests.md")"; expect_has "guard: sed -i on a lane agent file asks" "$OUT" '"permissionDecision": "ask"'
guard "$(gb general-purpose "rm .claude/audit-cadence-required")"; expect_has "guard: rm of the cadence opt-in asks" "$OUT" '"permissionDecision": "ask"'
guard "$(gb general-purpose "cp /dev/null scripts/check-allowlist-expiry.sh")"; expect_has "guard: cp over an advisory script asks" "$OUT" '"permissionDecision": "ask"'
guard "$(gb general-purpose "echo correctness > .claude/review-lanes")"; expect_has "guard: rewriting the lane list from the shell asks" "$OUT" '"permissionDecision": "ask"'

echo "kit-gate-tests: ci-local interrupt cleanup"
new_repo intr ci-local.sh
mkdir -p .claude/ci-checks.d tmpd; echo 'sleep 31.7' > .claude/ci-checks.d/10-a.sh; echo 'exit 0' > .claude/ci-checks.d/20-b.sh
TMPDIR="$R/tmpd" KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests >/dev/null 2>&1 &
CIPID=$!; sleep 2; kill -TERM "$CIPID" 2>/dev/null; wait "$CIPID" 2>/dev/null; RC=$?; sleep 0.5
expect_rc "ci-local: TERM during a parallel group exits 143" 143 "$RC"
expect_eq "ci-local: TERM leaves no private temp folder" "" "$(ls "$R/tmpd" 2>/dev/null)"
if ps -A -o command= 2>/dev/null | grep -q '[s]leep 31\.7'; then bad "ci-local: TERM left a check's child running"; pkill -f 'sleep 31.7' 2>/dev/null; else ok; fi

echo "kit-gate-tests: ci-local parallel runner"
new_repo ci ci-local.sh
mkdir -p .claude/ci-checks.d
runci() { OUT=$("$@" 2>&1); RC=$?; }   # runci env... bash scripts/ci-local.sh args
echo 'exit 0' > .claude/ci-checks.d/10-a.sh; echo 'exit 0' > .claude/ci-checks.d/20-b.sh
runci env KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: every check passing exits 0" 0 "$RC"; expect_has "ci-local: says all steps passed" "$OUT" "all steps passed"
echo 'exit 1' > .claude/ci-checks.d/20-b.sh
runci env KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: one failing parallel check exits 1" 1 "$RC"; expect_has "ci-local: the failing check is named" "$OUT" "FAILED: check 20-b.sh"
expect_has "ci-local: the passing check is still reported ok" "$OUT" "ok: check 10-a.sh"
runci env KIT_CI_JOBS=1 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: the serial run also exits 1" 1 "$RC"; expect_has "ci-local: the serial run names the failing check" "$OUT" "FAILED: check 20-b.sh"
for j in abc 0 -3 ""; do
  runci env KIT_CI_JOBS="$j" bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: KIT_CI_JOBS='$j' falls back to a default and still fails the build" 1 "$RC"
done
# reporting order follows the queue order, not completion order
printf 'sleep 1\necho SLOWONE\nexit 0\n' > .claude/ci-checks.d/10-a.sh; printf 'echo FASTTWO\nexit 0\n' > .claude/ci-checks.d/20-b.sh
runci env KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: ordering run exits 0" 0 "$RC"
A_AT=$(printf '%s\n' "$OUT" | grep -n 'SLOWONE' | head -1 | cut -d: -f1); B_AT=$(printf '%s\n' "$OUT" | grep -n 'FASTTWO' | head -1 | cut -d: -f1)
if [ -n "$A_AT" ] && [ -n "$B_AT" ] && [ "$A_AT" -lt "$B_AT" ]; then ok; else bad "ci-local: output is not in queue order (slow check at line '$A_AT', fast at '$B_AT')"; fi
# a worker killed before it wrote its status file counts as failed
printf 'kill -9 $PPID\nexit 0\n' > .claude/ci-checks.d/10-a.sh; echo 'exit 0' > .claude/ci-checks.d/20-b.sh
runci env KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: a worker killed without a status file fails the build" 1 "$RC"; expect_has "ci-local: the killed check is named" "$OUT" "FAILED: check 10-a.sh"
# no private temp folder: the queue still runs, one at a time, and still propagates the failure
echo 'exit 1' > .claude/ci-checks.d/10-a.sh
runci env KIT_CI_JOBS=4 TMPDIR=/nonexistent-kit-gate-dir bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: the serial fallback (no temp folder) propagates a failure" 1 "$RC"
echo 'exit 0' > .claude/ci-checks.d/10-a.sh
runci env KIT_CI_JOBS=4 TMPDIR=/nonexistent-kit-gate-dir bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: the serial fallback exits 0 when every check passes" 0 "$RC"
# slow and serial checks
echo 'exit 1' > .claude/ci-checks.d/30-x.slow.sh
runci env KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: --no-tests skips a failing slow check" 0 "$RC"; expect_has "ci-local: the skipped slow check is announced" "$OUT" "skipped slow check 30-x.slow.sh"
rm -f .claude/ci-checks.d/30-x.slow.sh; echo 'exit 1' > .claude/ci-checks.d/30-y.serial.sh
runci env KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests; expect_rc "ci-local: a failing serial check exits 1" 1 "$RC"; expect_has "ci-local: the serial check is named" "$OUT" "FAILED: check 30-y.serial.sh"
rm -f .claude/ci-checks.d/30-y.serial.sh
# the check runs with stdin closed and cannot read the caller's input
printf 'read -t 1 x && exit 1\nexit 0\n' > .claude/ci-checks.d/10-a.sh
OUT=$(printf 'input\n' | KIT_CI_JOBS=4 bash scripts/ci-local.sh --no-tests 2>&1); expect_rc "ci-local: a parallel check does not see the caller's stdin" 0 $?
echo 'exit 0' > .claude/ci-checks.d/10-a.sh
runci bash scripts/ci-local.sh --bogus; expect_rc "ci-local: an unknown option exits 2" 2 "$RC"
runci bash scripts/ci-local.sh --tests-done --with-slow; expect_rc "ci-local: --tests-done with --with-slow exits 2" 2 "$RC"

echo "kit-gate-tests: model pins"
new_repo pins check-model-pins.sh
mkdir -p .claude/agents
agent() { printf -- '---\nname: %s\nmodel: %s\n---\nbody\n' "$2" "$3" > ".claude/agents/$1.md"; }
agent code-reviewer code-reviewer claude-opus-5-5
agent code-reviewer-security code-reviewer-security claude-opus-5-5
agent code-reviewer-tests code-reviewer-tests claude-opus-5-5
printf 'opus 5.5\nsonnet 5.5\n' > .claude/model-pins.floor
printf 'Main agent: Opus 5.5. Dev: Sonnet 5.5. Reviewer pin claude-opus-5-5.\n' > CLAUDE.md
runpins() { OUT=$(bash scripts/check-model-pins.sh 2>&1); RC=$?; }
runpins; expect_rc "pins: matching pins pass" 0 "$RC"
agent code-reviewer-tests code-reviewer-tests claude-opus-5-4; runpins; expect_rc "pins: a tests lane pinned below the floor fails" 1 "$RC"; expect_has "pins: the stale tests lane is named" "$OUT" "code-reviewer-tests.md"; expect_has "pins: the floor is the reason" "$OUT" "is older than the floor"
printf 'opus 5.4\nsonnet 5.5\n' > .claude/model-pins.floor; runpins; expect_has "pins: below the code-reviewer pin but above the floor still differs" "$OUT" "differs from the code-reviewer pin"
printf 'opus 5.5\nsonnet 5.5\n' > .claude/model-pins.floor
agent code-reviewer-tests code-reviewer-tests claude-opus-5-6; runpins; expect_rc "pins: a tests lane pin that differs from the reviewer's fails" 1 "$RC"; expect_has "pins: the difference is reported" "$OUT" "differs from the code-reviewer pin"
agent code-reviewer-tests code-reviewer-tests claude-opus-5-5
agent code-reviewer-security code-reviewer-security opus; runpins; expect_rc "pins: an alias on the security lane fails" 1 "$RC"
agent code-reviewer-security code-reviewer-security claude-opus-5-4; runpins; expect_rc "pins: a stale security lane fails" 1 "$RC"
printf -- '---\nname: x\nmodel: claude-opus-5-5\nmodel: claude-opus-5-5\n---\n' > .claude/agents/code-reviewer-security.md; runpins; expect_rc "pins: two model keys on a lane fail" 1 "$RC"
printf -- '---\nname: x\nmodel: claude-opus-5-5\n' > .claude/agents/code-reviewer-security.md; runpins; expect_rc "pins: a lane without a closing --- fails" 1 "$RC"
printf 'no frontmatter\nmodel: claude-opus-5-5\n' > .claude/agents/code-reviewer-security.md; runpins; expect_rc "pins: a lane whose frontmatter does not open fails" 1 "$RC"
printf -- '---\nname: x\nmodel:\n---\n' > .claude/agents/code-reviewer-security.md; runpins; expect_rc "pins: a lane with an empty model fails" 1 "$RC"
rm -f .claude/agents/code-reviewer-security.md; runpins; expect_rc "pins: a missing optional lane file is not an error" 0 "$RC"
agent code-reviewer-security code-reviewer-security claude-opus-5-5
agent code-reviewer code-reviewer claude-opus-5-4; runpins; expect_rc "pins: a stale code-reviewer fails" 1 "$RC"
agent code-reviewer code-reviewer claude-opus-5-5
printf 'Opus 5.5 and Sonnet 5.5 only, no id.\n' > CLAUDE.md; runpins; expect_rc "pins: instructions that do not name the pinned id fail" 1 "$RC"; expect_has "pins: the missing pinned id is the reason" "$OUT" "does not name the pinned ID"
printf 'Sonnet 5.5 and claude-opus-5-5 only.\n' > CLAUDE.md; runpins; expect_rc "pins: instructions with no Opus version fail" 1 "$RC"
printf 'Opus 5.5. Sonnet 5.5. claude-opus-5-5.\n' > CLAUDE.md
rm -f .claude/model-pins.floor; runpins; expect_rc "pins: a missing floor file cannot be checked (exit 2)" 2 "$RC"

echo "kit-gate-tests: audit-freshness"
new_repo aud check-audit-freshness.sh
runaud() { OUT=$(KIT_AUDIT_TODAY="$1" bash scripts/check-audit-freshness.sh 2>&1); RC=$?; }
runaud 2026-12-09; expect_rc "audit: no cadence file is skipped" 0 "$RC"; expect_has "audit: the skip is visible" "$OUT" "SKIPPED"
: > .claude/audit-cadence-required; runaud 2026-12-09; expect_rc "audit: required but missing fails" 1 "$RC"
printf '# a comment\n\ntest-effectiveness | 7 | 2026-12-01\n' > .claude/audit-cadence
runaud 2026-12-08; expect_rc "audit: the due day itself is fine" 0 "$RC"
runaud 2026-12-09; expect_rc "audit: one day late fails" 1 "$RC"; expect_has "audit: the lateness is stated" "$OUT" "1 day(s) overdue"
runaud 2026-11-30; expect_rc "audit: a last-done date in the future fails" 1 "$RC"; expect_has "audit: the future date is stated" "$OUT" "in the future"
printf 'x | 7 | 2026-02-30\n' > .claude/audit-cadence; runaud 2026-12-09; expect_rc "audit: an impossible date fails" 1 "$RC"
printf 'x | 0 | 2026-12-01\n' > .claude/audit-cadence; runaud 2026-12-02; expect_rc "audit: zero days fails" 1 "$RC"
printf 'x | 99999 | 2026-12-01\n' > .claude/audit-cadence; runaud 2026-12-02; expect_rc "audit: an out-of-range day count fails" 1 "$RC"
printf 'bad name | 7 | 2026-12-01\n' > .claude/audit-cadence; runaud 2026-12-02; expect_rc "audit: a name with a space fails" 1 "$RC"
printf 'only-two | 7\n' > .claude/audit-cadence; runaud 2026-12-02; expect_rc "audit: a line with two fields fails" 1 "$RC"
printf 'x | 7 | 2026-12-01\n' > .claude/audit-cadence; runaud nonsense; expect_rc "audit: an invalid today fails" 1 "$RC"
printf '# only comments\n' > .claude/audit-cadence; runaud 2026-12-02; expect_rc "audit: a file with no audit but a required marker fails" 1 "$RC"
rm -f .claude/audit-cadence-required; runaud 2026-12-02; expect_rc "audit: a file with no audit and no marker is skipped" 0 "$RC"
printf 'a | 7 | 2026-12-01\nb | 30 | 2026-11-01\n' > .claude/audit-cadence; runaud 2026-12-02; expect_rc "audit: one overdue line among several fails" 1 "$RC"; expect_has "audit: the overdue audit is named" "$OUT" "b:"

echo "kit-gate-tests: allowlist-expiry"
new_repo alw check-allowlist-expiry.sh
runalw() { OUT=$(KIT_ALLOWLIST_TODAY="$1" bash scripts/check-allowlist-expiry.sh 2>&1); RC=$?; }
runalw 2026-12-06; expect_rc "allowlist: no allowlist file passes" 0 "$RC"; expect_has "allowlist: says nothing to check" "$OUT" "nothing to check"
printf 'secret-a # expires: 2026-12-05\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: a past expiry fails" 1 "$RC"; expect_has "allowlist: the expired entry is shown" "$OUT" "expired 2026-12-05"
printf 'secret-a # expires: 2026-12-06\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: expiry today is still fine" 0 "$RC"
printf 'secret-a # expires: 2026-13-01\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: an impossible expiry date fails" 1 "$RC"
printf 'secret-a # expires:\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: an empty expires: value fails" 1 "$RC"
printf '# expires: 2026-12-05\nsecret-a\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: an expiry on the comment line above an entry applies" 1 "$RC"
printf '# expires: 2027-01-01\nsecret-a\n\nsecret-b\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: the comment expiry covers only the next entry" 0 "$RC"; expect_has "allowlist: an entry with no expiry only warns" "$OUT" "without an expires: date"
printf 'secret-a\n' > .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: an entry with no expiry passes with a warning" 0 "$RC"
rm -f .gitleaksignore; printf 'real-secret # expires: 2026-01-01\n' > "$R/target.txt"; ln -s "$R/target.txt" .gitleaksignore; runalw 2026-12-06; expect_rc "allowlist: a symlinked allowlist is skipped" 0 "$RC"; rm -f .gitleaksignore
printf 'finding-1 # expires: 2026-01-01\n' > .claude/audit-accepted; runalw 2026-12-06; expect_rc "allowlist: .claude/audit-accepted is read" 1 "$RC"
rm -f .claude/audit-accepted; printf 'a.js # expires: 2026-01-01\n' > .claude/size-allow; runalw 2026-12-06; expect_rc "allowlist: a Kit .allow file is read" 1 "$RC"
rm -f .claude/size-allow; printf 'x # expires: 2026-12-06\n' > .claude/size-allow; runalw nonsense; expect_rc "allowlist: an invalid today fails an entry that has a date" 1 "$RC"

echo "kit-gate-tests: pr-template"
new_repo prt check-pr-template.sh
runprt() { OUT=$(bash scripts/check-pr-template.sh 2>&1); RC=$?; }
runprt; expect_rc "pr-template: no remote is skipped" 0 "$RC"; expect_has "pr-template: the skip is visible" "$OUT" "SKIPPED"
git remote add origin https://gitlab.com/x/y.git; runprt; expect_rc "pr-template: a non-GitHub remote is skipped" 0 "$RC"
git remote remove origin; git remote add origin https://github.com/x/y.git
runprt; expect_rc "pr-template: GitHub with no template only warns" 0 "$RC"; expect_has "pr-template: the warning is shown" "$OUT" "WARNING"
: > .claude/pr-template-required; runprt; expect_rc "pr-template: opted in with no template fails" 1 "$RC"
mkdir -p .github; printf '## Checklist\n' > .github/pull_request_template.md; runprt; expect_rc "pr-template: an untracked template does not count" 1 "$RC"
git add .github/pull_request_template.md; runprt; expect_rc "pr-template: a tracked template passes" 0 "$RC"; expect_has "pr-template: names the template" "$OUT" "pull_request_template.md"
: > .github/pull_request_template.md; git add .github/pull_request_template.md; runprt; expect_rc "pr-template: an empty tracked template fails" 1 "$RC"
git rm -q -f .github/pull_request_template.md; mkdir -p .github/PULL_REQUEST_TEMPLATE; printf 'x\n' > .github/PULL_REQUEST_TEMPLATE/a.md; git add .github/PULL_REQUEST_TEMPLATE/a.md
runprt; expect_rc "pr-template: a template in the PULL_REQUEST_TEMPLATE folder passes" 0 "$RC"
git rm -q -f .github/PULL_REQUEST_TEMPLATE/a.md; rm -rf .github; printf 'x\n' > "$R/real.md"; mkdir -p .github; ln -s "$R/real.md" .github/pull_request_template.md; git add -f .github/pull_request_template.md
runprt; expect_rc "pr-template: a symlinked template does not count" 1 "$RC"

echo "kit-gate-tests: 12-kit-advisory.sh runs all three"
new_repo adv check-audit-freshness.sh check-pr-template.sh check-allowlist-expiry.sh
cp "$REPO/.claude/ci-checks.d/12-kit-advisory.sh" .claude/12-kit-advisory.sh
runadv() { OUT=$(KIT_AUDIT_TODAY=2026-12-09 KIT_ALLOWLIST_TODAY=2026-12-09 bash .claude/12-kit-advisory.sh 2>&1); RC=$?; }
runadv; expect_rc "advisory: nothing recorded passes" 0 "$RC"
expect_has "advisory: audit-freshness ran" "$OUT" "audit-freshness"; expect_has "advisory: pr-template ran" "$OUT" "pr-template"; expect_has "advisory: allowlist-expiry ran" "$OUT" "allowlist-expiry"
printf 'x | 7 | 2026-12-01\n' > .claude/audit-cadence; printf 'a # expires: 2026-01-01\n' > .gitleaksignore; runadv
expect_rc "advisory: failures in two checks exit 1" 1 "$RC"; expect_has "advisory: the audit failure is reported" "$OUT" "overdue"; expect_has "advisory: a later check still ran after the first failed" "$OUT" "expired"
rm -f scripts/check-pr-template.sh; rm -f .claude/audit-cadence .gitleaksignore; runadv; expect_rc "advisory: a missing check script fails the check" 1 "$RC"; expect_has "advisory: the missing script is named" "$OUT" "check-pr-template.sh is missing"

echo
echo "kit-gate-tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
