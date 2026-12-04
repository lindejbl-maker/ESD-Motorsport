#!/bin/bash
# PreToolUse gate: block a release/tag command unless defect-density.sh has
# been run with --enforce (FIELD density — the default --source incident,prod,
# per QUALITY_STANDARD.md §7) and passed for the CURRENT defect log state.
# EDIT RELEASE_PATTERN below for this project's actual release command.
# Fail closed: without jq (or with unparseable, empty, null or non-string hook
# input) COMMAND comes out empty and this gate would silently pass every command.
command -v jq >/dev/null 2>&1 || { echo "Blocked: jq is not installed, so this gate cannot read the command it is meant to check." >&2; exit 2; }
INPUT=$(cat)
# -e + select(type == "string"): empty stdin, null, a missing or non-string
# command all produce NO output (nonzero) instead of an empty COMMAND that
# would pass. The hook only fires for Bash calls, so a real call always
# carries a string.
COMMAND=$(printf '%s' "$INPUT" | jq -er '.tool_input.command | select(type == "string")') \
  || { echo "Blocked: hook input has no readable command string, so this gate cannot check it." >&2; exit 2; }
# case glob, not ${COMMAND//[[:space:]]/}: that substitution is superlinear on
# bash 3.2 (20KB took ~54s), so a big heredoc would hit the hook timeout, and a
# timed-out hook does not block.
case $COMMAND in *[![:space:]]*) ;; *) echo "Blocked: hook input has an empty command, so this gate cannot check it." >&2; exit 2 ;; esac

# A command can be written so that a plain text match does not see it: a backslash-newline inside a word (`terraform \<newline>destroy`), a
# quoted piece (`terraform "destroy"`, `g"i"t tag`). So the command is normalised with jq alone (no other tool can be missing): continuations
# are joined, and a second copy has every quote and backslash removed; the gate matches against both. And a gate that times out does not
# block, so a command over 32 KB that mentions one of tag|release|version|publish|push is refused outright instead of being matched.
if [ "${#COMMAND}" -gt 32768 ] && printf '%s' "$COMMAND" | grep -qiE -- 'tag|release|version|publish|push'; then
  echo "Blocked: this command is larger than 32 KB and mentions tag|release|version|publish|push, so this gate cannot check it in time (a gate that times out does not block). Put the work in a script file." >&2
  exit 2
fi
COMMAND=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("\\\\\n";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_DEQ=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("[\"\\x27\\\\]";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }

# git tag with any tag name that contains a digit (annotated/signed forms included), pushing a
# tag or --tags, gh release create, npm/yarn/pnpm version or publish, cargo release or publish. `git tag -l 'v*'` is not a release.
RELEASE_PATTERN='(\bgit\s+(-C\s+\S+\s+)?tag\b[^|;&]*[[:space:]]([0-9]|[^-[:space:]][^[:space:]]*[0-9]))|(\bgit\s+(-C\s+\S+\s+)?push\b[^|;&]*(--tags|[[:space:]]v?[0-9]+\.[0-9]+))|(\bgh\s+release\s+create\b)|(\b(npm|yarn|pnpm)\s+(version|publish)\b)|(\bcargo\s+(release|publish)\b)'
# A project can replace it without editing this script: one ERE on the first non-comment line of
# .claude/release-pattern (editing that file asks the user). An empty file is ignored.
OVR=$(grep -v '^[[:space:]]*#' .claude/release-pattern 2>/dev/null | grep -v '^[[:space:]]*$' | head -1)
[ -n "$OVR" ] && RELEASE_PATTERN=$OVR
{ printf '%s\n' "$COMMAND" | grep -qiE "$RELEASE_PATTERN"; } || { printf '%s\n' "$GS_DEQ" | grep -qiE "$RELEASE_PATTERN"; } || exit 0

# Run dashboard (2.26.0): a best-effort, synchronous report of this gate's decision (it never changes a decision, an exit code or a message, but it does run in the gate; silent; reads no stdin).
kit_event() { [ "${KIT_DASHBOARD:-}" = off ] && return 0; local _d; _d=$(cd "$(dirname "$0")" 2>/dev/null && pwd) && [ -f "$_d/kit-run-record.sh" ] && { bash "$_d/kit-run-record.sh" event "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
# Run dashboard (2.26.0): from here on this is a decision about a release command; report it on the way out (the exit status is kept).
trap '_kit_rc=$?; if [ "$_kit_rc" -eq 0 ]; then kit_event release.density-gate allow "allowed"; else kit_event release.density-gate block "blocked (exit $_kit_rc)"; fi; exit "$_kit_rc"' EXIT
LOG=".claude/defects.jsonl"
[ -f "$LOG" ] || touch "$LOG"
# shasum can be missing or installed-but-broken (a Perl script; the pipeline's
# status is cut's). An empty digest would make the marker ".claude/.density-pass-"
# and that one file would approve every release, so require a real 64-hex digest.
command -v shasum >/dev/null 2>&1 || { echo "Blocked: shasum is not installed, so the density marker cannot be keyed to the defect log." >&2; exit 2; }
DEFECT_LOG_HASH=$(shasum -a 256 "$LOG" | cut -d' ' -f1)
case "$DEFECT_LOG_HASH" in *[!0-9a-f]*|"") DEFECT_LOG_HASH="" ;; esac
[ "${#DEFECT_LOG_HASH}" -eq 64 ] || { echo "Blocked: could not compute a SHA-256 of $LOG (shasum failed)." >&2; exit 2; }
MARKER=".claude/.density-pass-$DEFECT_LOG_HASH"

if [ ! -f "$MARKER" ]; then
  echo "Blocked: no passing defect-density check on record for the current defect log state." >&2
  echo "  Run: scripts/defect-density.sh --enforce   (a passing run records the pass itself;" >&2
  echo "  do not create the marker by hand - nothing would have been checked)." >&2
  echo "  A new defect logged after this changes the hash and requires a fresh pass." >&2
  exit 2
fi
# A pass is good for 24 hours, not forever: otherwise one pass would approve every later release
# until the next defect is logged. (Edit the 1440 minutes here if releases take longer.)
if [ -n "$(find "$MARKER" -mmin +1440 2>/dev/null)" ]; then
  echo "Blocked: the passing defect-density check on record is older than 24 hours. Run scripts/defect-density.sh --enforce again." >&2
  exit 2
fi
# Mutation testing is REQUIRED (2.25.0): a release also needs a passing mutation run no older than the mutation check's limit. With the check installed
# its own freshness script decides; with a recorded decision for mutation the gate stands aside (the doctor reports the decision); with the agent kit
# installed and neither, the release is blocked.
MUT=.claude/ci-checks.d/46-mutation-fresh.slow.sh
if [ -f "$MUT" ]; then
  # run in strict mode (the check then ignores the hosted-CI variables): a release cut where the pass record cannot be verified fails closed (2.25.0, one list of variables since 2.25.1)
  if ! MOUT=$(KIT_MUTATION_STRICT=1 bash "$MUT" 2>&1); then
    echo "Blocked: mutation testing is required for a release and its freshness check failed:" >&2
    printf '%s\n' "$MOUT" | head -5 >&2
    exit 2
  fi
elif grep '^mutation ' .claude/.kit-decisions 2>/dev/null | grep -vE '^mutation na profile (standard|strict): (not detected here|tool missing)' | awk 'NF >= 5 { f = 1 } END { exit !f }'; then   # a decision needs a reason of 3+ words
  :
elif grep -qs '^agent-governance-kit:' .claude/.governance-kit-version; then
  echo "Blocked: mutation testing is required, and it is neither installed nor declined with a reason. Run: install-agent-governance-kit.sh (it turns it on), or --decline=mutation --reason=\"why\"." >&2
  exit 2
fi
exit 0
