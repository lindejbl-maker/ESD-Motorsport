#!/bin/bash
# PreToolUse gate: block a release/tag command unless the density trend
# audit passes, OR — if it's regressing — a written override with a real
# reason is on record for the CURRENT history-file state.
# EDIT RELEASE_PATTERN to match this project's actual release command
# (should match require-release-density.sh's pattern).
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
trap '_kit_rc=$?; if [ "$_kit_rc" -eq 0 ]; then kit_event release.trend-audit allow "allowed"; else kit_event release.trend-audit block "blocked (exit $_kit_rc)"; fi; exit "$_kit_rc"' EXIT
HISTORY=".claude/density-history.jsonl"
[ -f "$HISTORY" ] || exit 0   # no history yet — nothing to audit, same as the underlying script

if scripts/density-trend-audit.sh --enforce >/tmp/trend-audit-output.$$ 2>&1; then
  rm -f /tmp/trend-audit-output.$$
  exit 0   # improving/flat/not-enough-history — frictionless pass, no marker needed
fi

# Regressing: require a written override, keyed to the CURRENT history file
# content — a new release snapshot changes the hash and invalidates any
# prior override, so an old justification can never silently cover a new
# regression.
# Same digest hazard as require-release-density.sh: an empty digest would make
# the override file ".claude/.trend-audit-override-", which would then cover
# EVERY regression. Require a real 64-hex digest.
if ! command -v shasum >/dev/null 2>&1; then
  rm -f /tmp/trend-audit-output.$$
  echo "Blocked: shasum is not installed, so the trend-audit override cannot be keyed to the history file." >&2
  exit 2
fi
HISTORY_HASH=$(shasum -a 256 "$HISTORY" | cut -d' ' -f1)
case "$HISTORY_HASH" in *[!0-9a-f]*|"") HISTORY_HASH="" ;; esac
if [ "${#HISTORY_HASH}" -ne 64 ]; then
  rm -f /tmp/trend-audit-output.$$
  echo "Blocked: could not compute a SHA-256 of $HISTORY (shasum failed)." >&2
  exit 2
fi
OVERRIDE=".claude/.trend-audit-override-$HISTORY_HASH"

if [ ! -s "$OVERRIDE" ]; then
  echo "Blocked: defect density is NOT trending toward target (see below) and no" >&2
  echo "override with a stated reason is on record for the current history state." >&2
  cat /tmp/trend-audit-output.$$ >&2
  rm -f /tmp/trend-audit-output.$$
  echo "" >&2
  echo "Ask the user whether to proceed despite the regression. If yes, write the" >&2
  echo "ACTUAL REASON (not just 'ok') to:" >&2
  echo "  $OVERRIDE" >&2
  echo "e.g.: echo 'Known regression — root cause is the Q3 vendor migration," >&2
  echo "tracked in ADR-0042, fix scheduled for next release.' > $OVERRIDE" >&2
  exit 2
fi
rm -f /tmp/trend-audit-output.$$
echo "⚠️  Releasing despite a density-trend regression — override on record:" >&2
cat "$OVERRIDE" >&2
exit 0
