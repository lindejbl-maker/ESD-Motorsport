#!/usr/bin/env bash
# kit-readiness.sh - the production-readiness verdict: READY or NOT READY, for the commit that is checked out.
# It reads the evidence the Kit already keeps and judges the twelve criteria of docs/READINESS_CRITERIA.md. Every criterion must pass; there is no middle level.
#   1 gates-on-commit  every required ci-local step ran on this exact commit, clean tree, and passed   (.claude/dashboard/runs.jsonl)
#   2 reviewed         each commit since the last READY has a recorded review                         (.claude/.recorder.log, committer times)
#   3 tests            ci.tests, the focused-tests check and the no-skips check passed on this commit
#   4 coverage         coverage check passed; .claude/coverage-floor is set and was not lowered without a waiver
#   5 mutation         a passing mutation run under 7 days old; the mutation break is set and was not lowered without a waiver
#   6 security-scans   secrets, security patterns, dependency audit, SAST (and DAST/headers where a web surface exists) passed on this commit
#   7 defects          no open field Critical; field density within the threshold, not rising over the last 3 snapshots
#   8 threat-notes     every security-sensitive path changed since the last READY is named in a docs/security/ note
#   9 reviewer-canary  the reviewer canary passed in the last 30 days
#  10 kit-intact       kit-doctor.sh reports no drift
#  11 server-ci        the hosted pipeline ran plain scripts/ci-local.sh on this commit and passed      (gh api, read-only)
#  12 branch-protection the protected branch requires the hosted check and a review and refuses force pushes (gh api, read-only)
# Usage: scripts/kit-readiness.sh [--check] [--no-write]
#   (none)      evaluate, print the table, one FIX line per failing criterion (highest severity first) and, last, exactly "READY" or
#               "NOT READY: <ids>"; write the verdict for this commit to .claude/.readiness
#   --check     read-only: print READY only when .claude/.readiness is a verdict for the CURRENT commit that says READY and the tracked tree is clean;
#               anything else (missing, for another commit = stale, forged shape, dirty tree) is "NOT READY: <reason>". This is how a release step reads it.
#   --no-write  evaluate and print, write nothing
# A criterion that does not apply: .claude/readiness-na, one line "<id> | <reason of at least 5 words>". A missing or short reason does not count; each N/A
# used is printed. The server-side criteria (11, 12) can never be N/A. Missing evidence is a FAIL, never a skip.
# Read-only except its own verdict file. Everything read from the repository is untrusted text: jq gets it through --arg / --rawfile, no value is ever run
# as a command, control characters are removed before anything is printed. It contacts only the hosting API (gh api, criteria 11 and 12); the token is
# never read, printed or passed on a command line (gh takes it from its own environment or login).
# Needs: bash 3.2+, git, jq; gh for criteria 11 and 12. Exit: 0 READY - 1 NOT READY - 2 cannot run (no git repository, no jq, no commit).
set -u
umask 077
export LC_ALL=C
unset GIT_DIFF_OPTS GIT_EXTERNAL_DIFF
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || SELF_DIR=""
IDS="gates-on-commit reviewed tests coverage mutation security-scans defects threat-notes reviewer-canary kit-intact server-ci branch-protection"
SEV="security-scans defects reviewed threat-notes branch-protection server-ci gates-on-commit tests coverage mutation reviewer-canary kit-intact"
SERVER_SIDE="server-ci branch-protection"
MODE=run; NOWRITE=0
for a in "$@"; do
  case $a in
    --check) MODE=check ;;
    --no-write) NOWRITE=1 ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    *) echo "usage: scripts/kit-readiness.sh [--check] [--no-write]" >&2; exit 2 ;;
  esac
done
command -v jq >/dev/null 2>&1 || { echo "kit-readiness: jq is required, so nothing can be verified" >&2; echo "NOT READY: jq-missing"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "kit-readiness: git is required" >&2; echo "NOT READY: git-missing"; exit 2; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "kit-readiness: not inside a git repository" >&2; echo "NOT READY: not-a-repository"; exit 2; }
HEAD_SHA=$(git rev-parse --verify -q HEAD 2>/dev/null) || { echo "kit-readiness: the repository has no commit yet" >&2; echo "NOT READY: no-commits"; exit 2; }
case $HEAD_SHA in *[!0-9a-f]*) echo "NOT READY: bad-head"; exit 2 ;; esac
[ "${#HEAD_SHA}" -eq 40 ] || { echo "NOT READY: bad-head"; exit 2; }
SHORT=${HEAD_SHA:0:7}

# ---- helpers: nothing read from the repository is ever expanded by a shell ----
clean() { printf '%s' "$*" | LC_ALL=C tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-240; }
CLAUDE_BAD=0
{ [ -L .claude ] || { [ -e .claude ] && [ ! -d .claude ]; }; } && CLAUDE_BAD=1
size_ok() { local s; s=$(wc -c < "$1" 2>/dev/null | tr -d ' '); case $s in ''|*[!0-9]*) return 1 ;; esac; [ "$s" -le "${2:-20000000}" ]; }
# rd_ok <path> [max bytes]: safe to open for reading: a regular file, not a link, not a FIFO or device, not a folder, under the cap, and not under a linked .claude
rd_ok() {
  case $1 in .claude/*|.claude) [ "$CLAUDE_BAD" -eq 0 ] || return 1 ;; esac
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] && size_ok "$1" "${2:-20000000}"
}
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/kit-readiness.XXXXXX" 2>/dev/null) || { echo "kit-readiness: cannot make a temporary folder" >&2; echo "NOT READY: no-tempdir"; exit 2; }
trap 'rm -rf "$TMPD"' EXIT
tree_clean() { [ -z "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]; }
is_num() { case $1 in ''|*[!0-9.]*|*.*.*|.|*.) return 1 ;; esac; return 0; }
cap_list() { # first six words, then (+N more); the words are ids built from [a-z0-9.:()-] only
  local n=0 out="" w
  for w in $1; do n=$((n+1)); [ "$n" -le 6 ] && out="$out $w"; done
  [ "$n" -gt 6 ] && out="$out (+$((n-6)) more)"
  printf '%s' "${out# }"
}
run_limited() { # run_limited <seconds> <outfile> <merge|drop> <command...>: output to the file, stderr merged or dropped, killed after the time limit (exit 124)
  local secs=$1 out=$2 em=$3 pid i=0 tick=0.1 lim
  shift 3
  if [ "$em" = merge ]; then "$@" >"$out" 2>&1 </dev/null & else "$@" >"$out" 2>/dev/null </dev/null & fi
  pid=$!
  sleep 0.1 2>/dev/null || tick=1
  if [ "$tick" = 1 ]; then lim=$secs; else lim=$((secs*10)); fi
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$i" -ge "$lim" ]; then kill "$pid" 2>/dev/null; sleep 1; kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124; fi
    sleep "$tick" 2>/dev/null || sleep 1
    i=$((i+1))
  done
  wait "$pid"
}
: > "$TMPD/results.tsv"; : > "$TMPD/notes"; : > "$TMPD/na.tsv"
res() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$(clean "$3")" "$(clean "${4:-}")" >> "$TMPD/results.tsv"; }
note() { printf '%s\n' "$(clean "$*")" >> "$TMPD/notes"; }

# ---- --check: the reader of the verdict file ----
if [ "$MODE" = check ]; then
  rd_ok .claude/.readiness 1000000 || { echo "NOT READY: no-verdict"; exit 1; }
  V=$(jq -r --arg h "$HEAD_SHA" 'if type != "object" then "bad" elif .version != 1 then "bad" elif .commit != $h then "stale" elif .ready != true then "not-ready" elif .tree_clean != true then "dirty-tree" else "ok" end' .claude/.readiness 2>/dev/null) || V=bad
  case $V in
    ok) tree_clean && { echo "READY"; exit 0; }; echo "NOT READY: dirty-tree"; exit 1 ;;
    stale|not-ready|dirty-tree) echo "NOT READY: $V"; exit 1 ;;
    *) echo "NOT READY: unreadable-verdict"; exit 1 ;;
  esac
fi

# ---- N/A decisions: "<id> | <reason of at least 5 words>" ----
na_reason() { awk -F'\t' -v i="$1" '$1 == i { print $2; exit }' "$TMPD/na.tsv"; }
if [ -e .claude/readiness-na ] || [ -L .claude/readiness-na ]; then
  if rd_ok .claude/readiness-na 65536; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=$(clean "$line")
      case $line in ''|'#'*) continue ;; esac
      case $line in *'|'*) ;; *) continue ;; esac
      nid=$(printf '%s' "${line%%|*}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
      nrs=$(printf '%s' "${line#*|}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
      case " $IDS " in *" $nid "*) ;; *) note "readiness-na: unknown id on a line, ignored"; continue ;; esac
      case " $SERVER_SIDE " in *" $nid "*) note "N/A refused: $nid is a server-side criterion and cannot be N/A"; continue ;; esac
      [ "$(printf '%s' "$nrs" | wc -w | tr -d ' ')" -ge 5 ] || { note "N/A refused: $nid needs a reason of at least 5 words"; continue; }
      [ -n "$(na_reason "$nid")" ] && continue
      printf '%s\t%s\n' "$nid" "$nrs" >> "$TMPD/na.tsv"
    done < .claude/readiness-na
  else
    note "N/A refused: .claude/readiness-na is a link, a special file or over 64 KB, so no N/A counts"
  fi
fi
# ---- baseline: the last READY commit (carried in the previous verdict), else the commit that installed the Kit ----
BASE=""; BASE_WHY="the start of history"
if rd_ok .claude/.readiness 1000000; then
  LR=$(jq -r 'if type == "object" and .version == 1 and (.last_ready | type) == "string" and (.last_ready | test("^[0-9a-f]{40}$")) then .last_ready else empty end' .claude/.readiness 2>/dev/null)
  if [ -n "$LR" ] && git cat-file -e "${LR}^{commit}" 2>/dev/null && git merge-base --is-ancestor "$LR" "$HEAD_SHA" 2>/dev/null; then BASE=$LR; BASE_WHY="last READY ${LR:0:7}"; fi
fi
if [ -z "$BASE" ]; then
  IC=$(git log --diff-filter=A --format=%H -- .claude/.governance-kit-version 2>/dev/null | tail -n 1)
  case $IC in *[!0-9a-f]*) IC="" ;; esac
  if [ "${#IC}" -eq 40 ]; then BASE=$IC; BASE_WHY="Kit install ${IC:0:7}"; fi
fi
base_show() { [ -n "$BASE" ] || return 1; git show "$BASE:$1" 2>/dev/null; }

# ---- run records for this commit: fn -> {st, dirty} (a later record replaces an earlier one) ----
echo '{}' > "$TMPD/latest.json"
if rd_ok .claude/dashboard/runs.jsonl 30000000 && [ ! -L .claude/dashboard ]; then
  jq -Rn --arg h "$HEAD_SHA" '
    reduce (inputs | fromjson? | select(type == "object")) as $r ({};
      if (($r.fn | type) == "string") and ($r.fn | test("^[a-z]+\\.[a-z0-9-]+$"))
         and (($r.commit | type) == "string") and ($r.commit | test("^[0-9a-f]{7,40}$")) and ($h | startswith($r.commit))
         and (($r.kind == "run") or ($r.kind == "event" and $r.status == "skip"))
      then .[$r.fn] = {st: (if $r.kind == "event" then "skip" elif ($r.status == "pass" and $r.exit == 0) then "pass" elif $r.status == "skip" then "skip" else "fail" end), dirty: (($r.dirty // 0) != 0)}
      else . end)' < .claude/dashboard/runs.jsonl > "$TMPD/latest.tmp" 2>/dev/null && mv -f "$TMPD/latest.tmp" "$TMPD/latest.json"
fi
st() { jq -r --arg f "$1" 'if has($f) then (if .[$f].dirty then "dirty" else .[$f].st end) else "none" end' "$TMPD/latest.json" 2>/dev/null || echo none; }
st_any() { # <regex of our own>: pass when any matching function passed here, else the first state seen, else none
  jq -r --arg re "$1" '[to_entries[] | select(.key | test($re)) | (if .value.dirty then "dirty" else .value.st end)] | if length == 0 then "none" elif any(. == "pass") then "pass" else .[0] end' "$TMPD/latest.json" 2>/dev/null || echo none
}
ci_id_of_file() { local b=${1##*/}; printf 'ci.%s' "$(printf '%s' "check $b" | tr 'A-Z' 'a-z' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"; }
required_ci() {
  local pair f
  echo ci.tests
  for pair in check-model-pins.sh:ci.model-pins check-secret-files.sh:ci.secret-files check-ratchets.sh:ci.ratchets check-focused-tests.sh:ci.focused-tests check-file-size.sh:ci.file-size \
              check-diff-tests.sh:ci.tests-with-changes check-security-patterns.sh:ci.security-patterns check-secrets-staged.sh:ci.staged-secrets check-pii.sh:ci.personal-data \
              check-sri.sh:ci.subresource-integrity check-new-dependencies.sh:ci.new-dependencies; do
    [ -f "scripts/${pair%%:*}" ] && echo "${pair#*:}"
  done
  if [ "$CLAUDE_BAD" -eq 0 ]; then
    for f in .claude/ci-checks.d/*.sh; do
      [ -f "$f" ] || continue
      case $f in *.heavy.sh) continue ;; esac   # heavy checks are covered by criteria 5 and 9
      ci_id_of_file "$f"; echo
    done
  fi
}

# ---- ratchets: a value lower (or higher) than at the baseline needs a waiver line of 8+ words naming it ----
waiver_for() { rd_ok .claude/ratchet-waivers.md 1000000 && awk -v l="$1" 'index($0, l) > 0 { if (split($0, w, /[ \t]+/) >= 8) f = 1 } END { exit !f }' .claude/ratchet-waivers.md; }
num_stdin() { sed 's/#.*//' | tr -d '[:space:]'; }
RAT=""   # set by ratchet_loose: the sentence for the detail, empty when the ratchet holds
ratchet_loose() { # <label> <old> <new> <lower|higher>: returns 0 when LOOSENED without a waiver
  local label=$1 old=$2 new=$3 dir=$4 loose=0
  RAT=""
  is_num "$old" || return 1
  if ! is_num "$new"; then loose=1
  elif [ "$dir" = lower ]; then awk -v o="$old" -v n="$new" 'BEGIN { exit !(n + 0 < o + 0) }' && loose=1
  else awk -v o="$old" -v n="$new" 'BEGIN { exit !(n + 0 > o + 0) }' && loose=1; fi
  [ "$loose" -eq 1 ] || return 1
  waiver_for "$label" && return 1
  RAT="$label went from $old to ${new:-unset} since $BASE_WHY with no waiver in .claude/ratchet-waivers.md"
  return 0
}

# ---- 1 ----
c_gates_on_commit() {
  local id s miss="" bad="" total=0 ok=0 fixx="run scripts/ci-local.sh (plain, no flags) on this commit with a clean working tree, so every step is recorded for it"
  [ "${KIT_DASHBOARD:-}" = off ] && fixx="unset KIT_DASHBOARD=off, then run scripts/ci-local.sh (plain, no flags) on this commit"
  [ -f scripts/kit-run-record.sh ] || fixx="install scripts/kit-run-record.sh (the run recorder), then run scripts/ci-local.sh on this commit"
  if ! tree_clean; then res gates-on-commit fail "the working tree has uncommitted changes to tracked files" "commit or stash them, then run scripts/ci-local.sh on the clean commit"; return; fi
  for id in $(required_ci); do
    total=$((total+1)); s=$(st "$id")
    case $s in pass) ok=$((ok+1)) ;; none) miss="$miss $id" ;; *) bad="$bad $id($s)" ;; esac
  done
  if [ -z "$miss" ] && [ -z "$bad" ]; then res gates-on-commit pass "$ok required steps passed on $SHORT"; return; fi
  res gates-on-commit fail "$ok of $total required steps passed on $SHORT; not run:${miss:- none}; failed/skipped/dirty:${bad:- none}" "$fixx"
}
# ---- 2 ----
c_reviewed() {
  local lg total=0 missing=0 skipped=0 ex="" first prev eps
  git log --no-merges --reverse -n 300 --format='%H %ct %ce' ${BASE:+"$BASE..HEAD"} > "$TMPD/commits" 2>/dev/null || { res reviewed fail "cannot list the commits since $BASE_WHY" "run it inside a full (not shallow) clone"; return; }
  if [ ! -s "$TMPD/commits" ]; then res reviewed pass "no commits since $BASE_WHY"; return; fi
  : > "$TMPD/rev.log"
  for lg in .claude/.recorder.log.1 .claude/.recorder.log; do rd_ok "$lg" 5000000 && cat "$lg" >> "$TMPD/rev.log"; done
  jq -R -r 'capture("^(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z) record-review: recorded \\((code-reviewer(-security|-tests)?|human),") | .t | fromdateiso8601' "$TMPD/rev.log" 2>/dev/null | sort -n > "$TMPD/rev.epochs"
  first=$(awk 'NR == 1 { print $1 }' "$TMPD/commits")
  prev=$(git log -n 1 --format=%ct "${first}^" 2>/dev/null); is_num "$prev" || prev=0
  eps=$(head -n 5000 "$TMPD/rev.epochs" | tr '\n' ' ')
  awk -v prev="$prev" -v eps="$eps" 'BEGIN { nr = split(eps, r, " ") }
    { sha = $1; ct = $2 + 0; ce = $3; total++
      if (ce == "noreply@github.com") { skipped++; prev = ct; next }
      hit = 0
      for (i = 1; i <= nr; i++) if (!used[i] && r[i] + 0 >= prev && r[i] + 0 <= ct) { used[i] = 1; hit = 1; break }
      if (!hit) { missing++; if (missing <= 3) ex = ex " " substr(sha, 1, 7) }
      prev = ct }
    END { printf "%d %d %d%s\n", total, missing, skipped, ex }' "$TMPD/commits" > "$TMPD/rev.out" 2>/dev/null
  read -r total missing skipped ex < "$TMPD/rev.out"
  if [ "${missing:-0}" -eq 0 ]; then res reviewed pass "$((total - skipped)) commit(s) since $BASE_WHY each have a recorded review ($skipped hosting-made commit(s) not counted)"; return; fi
  res reviewed fail "$missing of $total commit(s) since $BASE_WHY have no recorded review (first: $(clean "$ex"))" "have the code-reviewer subagent review each unreviewed commit (one recorded PASS per commit, SECURITY-VERDICT: PASS for security-sensitive ones)"
}
# ---- 3 ----
c_tests() {
  local bad="" s
  s=$(st ci.tests); [ "$s" = pass ] || bad="$bad tests($s)"
  s=$(st ci.focused-tests); [ "$s" = pass ] || bad="$bad focused-tests($s)"
  s=$(st_any '^ci\.check-[0-9]+-no-skipped-tests-'); [ "$s" = pass ] || bad="$bad no-skips($s)"
  [ -z "$bad" ] && { res tests pass "tests, focused-tests and no-skips passed on $SHORT"; return; }
  res tests fail "not passing on $SHORT:$bad" "run scripts/ci-local.sh with the test command, scripts/check-focused-tests.sh and the no-skips check installed (--with=no-skips) and passing"
}
# ---- 4 ----
c_coverage() {
  local v old s
  rd_ok .claude/coverage-floor 4096 || { res coverage fail "no readable .claude/coverage-floor" "write the coverage floor (a number) into .claude/coverage-floor and install the coverage check (--with=coverage)"; return; }
  v=$(num_stdin < .claude/coverage-floor)
  if ! is_num "$v" || ! awk -v v="$v" 'BEGIN { exit !(v + 0 > 0) }'; then res coverage fail ".claude/coverage-floor is not a number above 0" "set .claude/coverage-floor to the coverage you measure today"; return; fi
  old=$(base_show .claude/coverage-floor | num_stdin)
  if ratchet_loose coverage-floor "$old" "$v" lower; then res coverage fail "$RAT" "restore the floor, or add a waiver line of 8+ words naming coverage-floor to .claude/ratchet-waivers.md"; return; fi
  s=$(st_any '^ci\.check-[0-9]+-coverage-'); [ "$s" = pass ] || { res coverage fail "the coverage check did not pass on $SHORT ($s); floor $v" "install the coverage check (--with=coverage) and run scripts/ci-local.sh"; return; }
  res coverage pass "coverage check passed on $SHORT; floor $v"
}
# ---- 5 ----
brk_stdin() { # <file name>: reads the file on stdin, prints its Stryker thresholds.break, or nothing
  case $1 in
    package.json) jq -r '.stryker.thresholds.break // empty' 2>/dev/null ;;
    *.json) jq -r '.thresholds.break // empty' 2>/dev/null ;;
    *) grep -Eo '(^|[^A-Za-z0-9_$])["'"'"']?break["'"'"']?[[:space:]]*:[[:space:]]*[0-9]+(\.[0-9]+)?' 2>/dev/null | head -1 | grep -Eo '[0-9]+(\.[0-9]+)?$' ;;
  esac
}
c_mutation() {
  local ep now age cfg c brk old how
  rd_ok .claude/.mutation-last-run 4096 || { res mutation fail "no mutation record (.claude/.mutation-last-run)" "run scripts/ci-local.sh --heavy until the mutation check passes"; return; }
  ep=$(sed -n 's/^epoch=//p' .claude/.mutation-last-run | head -1); now=$(date +%s)
  case $ep in ''|*[!0-9]*) res mutation fail "the mutation record is unreadable" "run scripts/ci-local.sh --heavy"; return ;; esac
  [ "${#ep}" -le 12 ] || { res mutation fail "the mutation record is unreadable" "run scripts/ci-local.sh --heavy"; return; }
  [ "$ep" -le $((now + 300)) ] || { res mutation fail "the mutation record is dated in the future" "run scripts/ci-local.sh --heavy"; return; }
  age=$(( (now - ep) / 86400 ))
  [ $((now - ep)) -le 604800 ] || { res mutation fail "the last passing mutation run was $age days ago (limit 7)" "run scripts/ci-local.sh --heavy"; return; }
  cfg=""
  if [ "$CLAUDE_BAD" -eq 0 ] && [ -s .claude/mutation-command ] && [ -f .claude/mutation-command ] && [ ! -L .claude/mutation-command ]; then how="mutation command"
  else
    for c in stryker.conf.json stryker.conf.js stryker.conf.mjs stryker.conf.cjs stryker.config.json stryker.config.js stryker.config.mjs stryker.config.cjs package.json; do
      rd_ok "$c" 2000000 || continue
      brk=$(brk_stdin "$c" < "$c")
      if [ -n "$brk" ]; then cfg=$c; how="Stryker break $brk in $c"; break; fi
    done
    [ -n "$cfg" ] || { res mutation fail "no mutation break is set (no .claude/mutation-command, no Stryker thresholds.break)" "set thresholds.break in the Stryker config, or write .claude/mutation-command"; return; }
    is_num "$brk" || { res mutation fail "the mutation break in $cfg is not a number" "set thresholds.break to a number"; return; }
    old=$(base_show "$cfg" | brk_stdin "$cfg")
    if ratchet_loose "$cfg(break)" "$old" "$brk" lower; then res mutation fail "$RAT" "restore the break, or add a waiver line of 8+ words naming $cfg to .claude/ratchet-waivers.md"; return; fi
  fi
  res mutation pass "passing run $age day(s) ago; $how"
}
# ---- 6 ----
web_surface() {
  [ "$CLAUDE_BAD" -eq 0 ] || return 1
  [ -f .claude/web-surface ] && return 0
  compgen -G '.claude/ci-checks.d/*dast-zap*.sh' >/dev/null 2>&1 && return 0
  compgen -G '.claude/ci-checks.d/*security-headers*.sh' >/dev/null 2>&1 && return 0
  rd_ok .claude/.kit-decisions 100000 && grep -Eq '^web[[:space:]]+(na|declined)([[:space:]]|$)' .claude/.kit-decisions && return 1
  [ -n "$(git ls-files -- '*.html' '*.tsx' '*.jsx' 2>/dev/null | head -1)" ]
}
c_security_scans() {
  local bad="" web=0
  [ "$(st ci.secret-files)" = pass ] || bad="$bad secret-files"
  [ "$(st_any '^ci\.(staged-secrets|check-[0-9]+-(trufflehog|security-scan)-)')" = pass ] || bad="$bad secrets-scan"
  [ "$(st ci.security-patterns)" = pass ] || bad="$bad security-patterns"
  [ "$(st_any '^ci\.check-[0-9]+-(dependency-audit|supply-chain)-')" = pass ] || bad="$bad dependency-audit"
  [ "$(st_any '^ci\.check-[0-9]+-(sast-plus|security-scan)-')" = pass ] || bad="$bad sast"
  if web_surface; then
    web=1
    [ "$(st_any '^ci\.check-[0-9]+-(dast|zap|nuclei)')" = pass ] || bad="$bad dast"
    [ "$(st_any '^ci\.check-[0-9]+-security-headers-')" = pass ] || bad="$bad security-headers"
  fi
  [ -z "$bad" ] && { res security-scans pass "secrets, patterns, dependency audit and SAST passed on $SHORT$([ "$web" -eq 1 ] && printf ' (DAST and headers too)')"; return; }
  res security-scans fail "no passing record on $SHORT for:$bad" "install the missing scan (--with=security,secrets-plus,deps,sast-plus$([ "$web" -eq 1 ] && printf ',dast,web')) and run scripts/ci-local.sh"
}
# ---- 7 ----
c_defects() {
  local th win n last lastdate crit rising old
  rd_ok .claude/defect-density.config.json 100000 || { res defects fail "no readable .claude/defect-density.config.json" "install the density kit (--with=density) and set the threshold"; return; }
  th=$(jq -r '.thresholdPerKloc // empty | tostring' .claude/defect-density.config.json 2>/dev/null)
  is_num "$th" || { res defects fail "thresholdPerKloc is not set to a number" "set thresholdPerKloc in .claude/defect-density.config.json"; return; }
  old=$(base_show .claude/defect-density.config.json | jq -r '.thresholdPerKloc // empty | tostring' 2>/dev/null)
  if ratchet_loose defect-density.config.json "$old" "$th" higher; then res defects fail "$RAT" "restore the threshold, or add a waiver line of 8+ words naming defect-density.config.json to .claude/ratchet-waivers.md"; return; fi
  rd_ok .claude/defects.jsonl 30000000 || { res defects fail "no readable .claude/defects.jsonl" "install the density kit (--with=density)"; return; }
  rd_ok .claude/density-history.jsonl 5000000 || { res defects fail "no density history (.claude/density-history.jsonl): no release snapshot" "run scripts/defect-density.sh --enforce --record"; return; }
  jq -Rn '[inputs | fromjson? | select(type == "object" and (.density | type) == "number" and (.date | type) == "string")]' < .claude/density-history.jsonl > "$TMPD/hist.json" 2>/dev/null || echo '[]' > "$TMPD/hist.json"
  n=$(jq 'length' "$TMPD/hist.json" 2>/dev/null)
  case $n in ''|*[!0-9]*) n=0 ;; esac
  [ "$n" -ge 1 ] || { res defects fail "the density history has no valid snapshot" "run scripts/defect-density.sh --enforce --record"; return; }
  last=$(jq -r '.[-1].density | tostring' "$TMPD/hist.json"); lastdate=$(jq -r '.[-1].date' "$TMPD/hist.json")
  awk -v d="$last" -v t="$th" 'BEGIN { exit !(d + 0 <= t + 0) }' || { res defects fail "field density $last is over the threshold $th" "fix the field defects and run scripts/defect-density.sh --enforce --record"; return; }
  rising=$(jq -r 'if length >= 3 and .[-3].density < .[-2].density and .[-2].density < .[-1].density then "rising" else "ok" end' "$TMPD/hist.json")
  [ "$rising" = ok ] || { res defects fail "field density rose over the last 3 snapshots" "bring the density down before the next snapshot (scripts/defect-density.sh --enforce --record)"; return; }
  crit=$(jq -Rn --arg since "$lastdate" '[inputs | fromjson? | select(type == "object" and .severity == "Critical" and (.source == "incident" or .source == "prod") and (.date | type) == "string" and .date > $since)] | length' < .claude/defects.jsonl 2>/dev/null)
  case $crit in ''|*[!0-9]*) crit=-1 ;; esac
  [ "$crit" -eq 0 ] || { res defects fail "$crit open field Critical defect(s) logged after the last snapshot ($lastdate)" "resolve them (class fixed, test added), then run scripts/defect-density.sh --enforce --record"; return; }
  res defects pass "no open field Critical; density $last within $th over $n snapshot(s)"
}
# ---- 8 ----
c_threat_notes() {
  local p miss="" n=0 total=0
  rd_ok .claude/security-paths 100000 || { res threat-notes fail "no readable .claude/security-paths (which paths are security-sensitive is unknown)" "install the security option (--with=security) so .claude/security-paths exists"; return; }
  sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' .claude/security-paths | grep -v '^$' > "$TMPD/pats" 2>/dev/null
  [ -s "$TMPD/pats" ] || { res threat-notes fail ".claude/security-paths has no pattern" "list the security-sensitive path patterns in .claude/security-paths"; return; }
  if [ -n "$BASE" ]; then git diff --name-only -z --no-renames --diff-filter=ACMRTD "$BASE" HEAD > "$TMPD/names" 2>/dev/null || { res threat-notes fail "git diff failed since $BASE_WHY" "run it in a full clone"; return; }
  else git ls-tree -r -z --name-only HEAD > "$TMPD/names" 2>/dev/null || { res threat-notes fail "cannot list the files" "run it inside a repository"; return; }; fi
  grep -zEif "$TMPD/pats" "$TMPD/names" > "$TMPD/hits" 2>/dev/null; [ "$?" -le 1 ] || { res threat-notes fail "grep failed on .claude/security-paths (a pattern is invalid?)" "fix the pattern in .claude/security-paths"; return; }
  while IFS= read -r -d '' p; do
    case $p in docs/security/*) continue ;; esac
    total=$((total+1)); [ "$total" -le 500 ] || break
    case $p in *[[:cntrl:]]*) miss="$miss ?"; n=$((n+1)); continue ;; esac
    git grep -qF -e "$p" HEAD -- 'docs/security/*.md' >/dev/null 2>&1 || { n=$((n+1)); [ "$n" -le 3 ] && miss="$miss $(clean "$p")"; }
  done < "$TMPD/hits"
  [ "$n" -eq 0 ] && { res threat-notes pass "$total security-sensitive path(s) changed since $BASE_WHY, each named in docs/security/"; return; }
  res threat-notes fail "$n of $total security-sensitive path(s) changed since $BASE_WHY have no note in docs/security/ (e.g.${miss})" "write docs/security/<change>.md from THREAT_NOTE_TEMPLATE.md naming each changed security-sensitive path, and commit it"
}
# ---- 9 ----
c_reviewer_canary() {
  local n
  rd_ok .claude/canary-results.jsonl 5000000 || { res reviewer-canary fail "no canary results (.claude/canary-results.jsonl)" "run the reviewer canary (scripts/ci-local.sh --heavy with the canary check installed, --with=canary)"; return; }
  n=$(jq -Rn '[inputs | fromjson? | select(type == "object" and (.score | type) == "number" and (.required | type) == "number" and .score >= .required and (.date | type) == "string")
      | ((.date | fromdateiso8601?) as $t | (now - $t))] | map(select(. >= -300 and . <= 2592000)) | length' < .claude/canary-results.jsonl 2>/dev/null)
  case $n in ''|*[!0-9]*) n=0 ;; esac
  [ "$n" -ge 1 ] && { res reviewer-canary pass "a passing canary run in the last 30 days"; return; }
  res reviewer-canary fail "no passing reviewer canary run in the last 30 days" "run the reviewer canary again (scripts/ci-local.sh --heavy with the canary check installed)"
}
# ---- 10 ----
c_kit_intact() {
  local doc="" rc line
  if [ -n "${KIT_DOCTOR:-}" ]; then doc=$KIT_DOCTOR
  elif [ -n "${KIT_DIR:-}" ] && [ -f "$KIT_DIR/kit-doctor.sh" ]; then doc=$KIT_DIR/kit-doctor.sh
  elif [ -f "$ROOT/kit-doctor.sh" ]; then doc=$ROOT/kit-doctor.sh
  elif [ -n "$SELF_DIR" ] && [ -f "$SELF_DIR/../kit-doctor.sh" ]; then doc=$SELF_DIR/../kit-doctor.sh; fi
  [ -n "$doc" ] && [ -f "$doc" ] || { res kit-intact fail "kit-doctor.sh was not found (set KIT_DOCTOR or run from the Kit folder's project)" "run it with KIT_DOCTOR=<Kit folder>/kit-doctor.sh"; return; }
  run_limited 900 "$TMPD/doctor.out" merge bash "$doc"; rc=$?
  [ "$rc" -eq 0 ] && { res kit-intact pass "kit-doctor.sh reports no drift"; return; }
  if [ "$rc" -eq 124 ]; then res kit-intact fail "kit-doctor.sh did not finish in 15 minutes" "run bash <Kit folder>/kit-doctor.sh by hand"; return; fi
  line=$(grep -m1 -E '^(✖|DRIFT|drift|MISSING|differs)' "$TMPD/doctor.out" 2>/dev/null)
  res kit-intact fail "kit-doctor.sh exit $rc: $(clean "${line:-see its report}")" "run bash <Kit folder>/kit-doctor.sh, then bash <Kit folder>/kit-doctor.sh --upgrade (ask the user first)"
}
# ---- 11, 12: hosting API (GitHub, read-only, through gh) ----
SLUG=""; SLUG_WHY=""
resolve_remote() {
  local u s
  u=$(git remote get-url origin 2>/dev/null) || { SLUG_WHY="no origin remote"; return 1; }
  s=$(printf '%s' "$u" | sed -E 's#^(https?://([^@/]*@)?|ssh://git@|git@)github\.com[:/]##; s#\.git/?$##; s#/$##')
  [ "$s" != "$u" ] || { SLUG_WHY="origin is not a github.com remote (only GitHub through gh is supported)"; return 1; }
  printf '%s' "$s" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]{0,99}/[A-Za-z0-9._-]{1,100}$' || { SLUG_WHY="the origin remote name is not a plain owner/repo"; return 1; }
  case $s in *..*) SLUG_WHY="the origin remote name is not a plain owner/repo"; return 1 ;; esac
  SLUG=$s
}
gh_api() { # <api path> <outfile>: 0 and a JSON object in the file, else non-zero; the token is gh's business, stderr is dropped
  command -v gh >/dev/null 2>&1 || return 2
  GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 run_limited 30 "$2" drop gh api -H "Accept: application/vnd.github+json" "$1" || return 1
  jq -e 'type == "object"' "$2" >/dev/null 2>&1
}
: > "$TMPD/hosted-names"
c_server_ci() {
  local f plain=0 tot ok
  git ls-tree -r --name-only HEAD .github/workflows 2>/dev/null | grep -E '^\.github/workflows/[A-Za-z0-9._-]+\.ya?ml$' > "$TMPD/wf" 2>/dev/null
  while IFS= read -r f; do
    git show "HEAD:$f" 2>/dev/null | awk '/^[[:space:]]*#/ { next } /scripts\/ci-local\.sh/ && !/--no-tests|--with-slow|--tests-done|--heavy|--install-hooks/ { f = 1 } END { exit !f }' && plain=1
  done < "$TMPD/wf"
  [ "$plain" -eq 1 ] || { res server-ci fail "no workflow in .github/workflows runs plain scripts/ci-local.sh (no flags) at this commit" "add a hosted job that runs ./scripts/ci-local.sh (see CI_TEMPLATES.md), commit and push it"; return; }
  resolve_remote || { res server-ci fail "$SLUG_WHY, so the hosted run cannot be read" "set an origin remote on github.com and push this commit"; return; }
  command -v gh >/dev/null 2>&1 || { res server-ci fail "gh (the GitHub CLI) is not installed, so the hosted run cannot be read" "install gh and log in (gh auth login), or export GH_TOKEN"; return; }
  gh_api "repos/$SLUG/commits/$HEAD_SHA/check-runs?per_page=100" "$TMPD/runs.json" || { res server-ci fail "gh api failed for the check runs of $SHORT (not logged in, no access, offline, or the commit is not pushed)" "push this commit, wait for the hosted run, and make sure gh is logged in (GH_TOKEN)"; return; }
  tot=$(jq -r '[.check_runs[]? | select(type == "object")] | length' "$TMPD/runs.json" 2>/dev/null)
  ok=$(jq -r '[.check_runs[]? | select(type == "object" and .status == "completed" and .conclusion == "success")] | length' "$TMPD/runs.json" 2>/dev/null)
  case $tot$ok in ''|*[!0-9]*) tot=0; ok=0 ;; esac
  jq -r '.check_runs[]? | select(type == "object" and .status == "completed" and .conclusion == "success") | .name | select(type == "string" and test("^[A-Za-z0-9 ._/:()#,+-]{1,100}$"))' "$TMPD/runs.json" > "$TMPD/hosted-names" 2>/dev/null
  [ "$tot" -ge 1 ] || { res server-ci fail "the host reports no check run for $SHORT" "push this commit and let the hosted pipeline run ./scripts/ci-local.sh"; return; }
  [ "$ok" -eq "$tot" ] || { res server-ci fail "$ok of $tot hosted check run(s) on $SHORT succeeded (the rest failed, are pending or were skipped)" "open the failing hosted run, fix it, push"; return; }
  res server-ci pass "$ok hosted check run(s) succeeded on $SHORT; a workflow runs plain scripts/ci-local.sh"
}
c_branch_protection() {
  local br="" l req nrev force bad="" tie=1
  resolve_remote || { res branch-protection fail "$SLUG_WHY, so branch protection cannot be read" "set an origin remote on github.com"; return; }
  command -v gh >/dev/null 2>&1 || { res branch-protection fail "gh (the GitHub CLI) is not installed, so branch protection cannot be read" "install gh and log in (gh auth login), or export GH_TOKEN"; return; }
  if rd_ok .claude/protected-branches 10000; then
    while IFS= read -r l || [ -n "$l" ]; do
      l=$(printf '%s' "$l" | sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//')
      printf '%s' "$l" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$' || continue
      case $l in *..*|*//*) continue ;; esac
      br=$l; break
    done < .claude/protected-branches
  fi
  [ -n "$br" ] || br=main
  gh_api "repos/$SLUG/branches/$br/protection" "$TMPD/prot.json" || { res branch-protection fail "gh api failed for the protection of branch $br (not logged in, no admin read access, offline, or the branch is not protected)" "protect $br on the host: require the hosted check and one review, no force pushes"; return; }
  jq -r '((.required_status_checks.contexts // []) + [(.required_status_checks.checks // [])[]? | .context]) | map(select(type == "string" and test("^[A-Za-z0-9 ._/:()#,+-]{1,100}$"))) | unique | .[]' "$TMPD/prot.json" > "$TMPD/req-names" 2>/dev/null
  req=$(grep -c . "$TMPD/req-names" 2>/dev/null); case $req in ''|*[!0-9]*) req=0 ;; esac
  nrev=$(jq -r '.required_pull_request_reviews.required_approving_review_count // 0 | tostring' "$TMPD/prot.json" 2>/dev/null); case $nrev in ''|*[!0-9]*) nrev=0 ;; esac
  force=$(jq -r 'if .allow_force_pushes.enabled == false then "no" else "yes" end' "$TMPD/prot.json" 2>/dev/null)
  [ "$req" -ge 1 ] || bad="$bad no-required-status-check"
  [ "$nrev" -ge 1 ] || bad="$bad no-required-review"
  [ "$force" = no ] || bad="$bad force-pushes-allowed-or-unknown"
  if [ -s "$TMPD/hosted-names" ] && [ "$req" -ge 1 ]; then grep -Fxqf "$TMPD/req-names" "$TMPD/hosted-names" 2>/dev/null || { bad="$bad required-check-is-not-the-hosted-run"; tie=0; }; fi
  [ -z "$bad" ] && { res branch-protection pass "$br requires $req status check(s) and $nrev review(s) and refuses force pushes"; return; }
  res branch-protection fail "$br:$bad" "on the host, protect $br: require the status check of the hosted ci-local run, at least one approving review, and forbid force pushes"
}

# ---- run every criterion ----
for id in $IDS; do
  reason=$(na_reason "$id")
  if [ -n "$reason" ]; then res "$id" na "N/A: $reason" ""; continue; fi
  "c_$(printf '%s' "$id" | tr - _)"
done

# ---- verdict ----
FAILING=""; for id in $IDS; do [ "$(awk -F'\t' -v i="$id" '$1 == i { print $2; exit }' "$TMPD/results.tsv")" = fail ] && FAILING="$FAILING $id"; done
FAILING=${FAILING# }
READY=1; [ -z "$FAILING" ] || READY=0
CLEAN=false; tree_clean && CLEAN=true
[ "$CLEAN" = true ] || { [ "$READY" -eq 1 ] && READY=0; FAILING="${FAILING:+$FAILING }tree"; }
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
WHY_NOWRITE=""
write_verdict() {
  local v=.claude/.readiness tmp rj="false" last=""
  [ "$READY" -eq 1 ] && rj=true
  if [ "$CLAUDE_BAD" -eq 1 ]; then WHY_NOWRITE=".claude is a link or not a folder"; return 1; fi
  [ -d .claude ] || mkdir -p .claude 2>/dev/null || { WHY_NOWRITE="cannot create .claude"; return 1; }
  if [ -L "$v" ] || { [ -e "$v" ] && [ ! -f "$v" ]; }; then WHY_NOWRITE=".claude/.readiness is a link, a special file or a folder"; return 1; fi
  [ -n "$BASE" ] && [ "$BASE_WHY" != "${BASE_WHY#last READY}" ] && last=$BASE
  tmp=$(mktemp .claude/.readiness.XXXXXX 2>/dev/null) || { WHY_NOWRITE="cannot create a temporary file in .claude"; return 1; }
  jq -n --arg commit "$HEAD_SHA" --arg time "$NOW" --argjson ready "$rj" --argjson clean "$CLEAN" --arg last "$last" --arg base "$BASE_WHY" \
    --rawfile res "$TMPD/results.tsv" --rawfile notes "$TMPD/notes" '
    ($res | split("\n") | map(select(length > 0) | split("\t") | {id: .[0], result: .[1], detail: .[2]})) as $c
    | {version: 1, commit: $commit, time: $time, ready: $ready, tree_clean: $clean,
       last_ready: (if $ready then $commit elif $last == "" then null else $last end), baseline: $base,
       failing: [$c[] | select(.result == "fail") | .id], na: [$c[] | select(.result == "na") | {id, reason: .detail}],
       notes: ($notes | split("\n") | map(select(length > 0))), criteria: $c}' > "$tmp" 2>/dev/null || { rm -f "$tmp"; WHY_NOWRITE="jq could not build the verdict"; return 1; }
  mv -f "$tmp" "$v" 2>/dev/null || { rm -f "$tmp"; WHY_NOWRITE="could not move the verdict into place"; return 1; }
  return 0
}
if [ "$NOWRITE" -eq 0 ] && ! write_verdict; then READY=0; FAILING="${FAILING:+$FAILING }verdict-file"; fi

# ---- output ----
printf 'kit-readiness: %s on %s (baseline: %s)\n' "$SHORT" "$NOW" "$BASE_WHY"
printf '%-3s %-18s %-5s %s\n' '#' 'criterion' 'result' 'evidence'
n=0
for id in $IDS; do
  n=$((n+1))
  r=$(awk -F'\t' -v i="$id" '$1 == i { print $2; exit }' "$TMPD/results.tsv"); d=$(awk -F'\t' -v i="$id" '$1 == i { print $3; exit }' "$TMPD/results.tsv")
  case $r in pass) w=PASS ;; fail) w=FAIL ;; na) w=N/A ;; *) w=FAIL ;; esac
  printf '%-3s %-18s %-5s %s\n' "$n" "$id" "$w" "$d"
done
if [ -n "$FAILING" ]; then
  echo "Fixes, highest severity first:"
  for id in $SEV; do
    [ "$(awk -F'\t' -v i="$id" '$1 == i { print $2; exit }' "$TMPD/results.tsv")" = fail ] || continue
    printf 'FIX %s: %s\n' "$id" "$(awk -F'\t' -v i="$id" '$1 == i { print $4; exit }' "$TMPD/results.tsv")"
  done
  case " $FAILING " in *" tree "*) echo "FIX tree: commit or stash the uncommitted changes to tracked files, then run again" ;; esac
  case " $FAILING " in *" verdict-file "*) printf 'FIX verdict-file: remove what sits at .claude/.readiness (%s) and run again\n' "$(clean "$WHY_NOWRITE")" ;; esac
fi
awk -F'\t' '$2 == "na" { sub(/^N\/A: /, "", $3); printf "N/A used: %s - %s\n", $1, $3 }' "$TMPD/results.tsv"
while IFS= read -r l; do [ -n "$l" ] && printf '%s\n' "$l"; done < "$TMPD/notes"
if [ "$READY" -eq 1 ]; then echo "READY"; exit 0; fi
echo "NOT READY: $(printf '%s' "$FAILING" | tr ' ' ',')"
exit 1
