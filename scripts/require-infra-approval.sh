#!/bin/bash
# PreToolUse gate: block a configured list of destructive infrastructure
# commands unless a fresh, command-specific approval marker is on record.
# Exit 2 blocks and feeds the message back to the agent.
#
# Plan-review sub-gate: commands matching
# .claude/infra-gate.plan-required.patterns (auto-approve/non-interactive
# applies, which skip the tool's own plan display) need a SECOND marker
# proving a plan/diff was captured and shown before the apply marker is
# honored. See infra-gate-kit.md for the full rationale.
#
# FAILS CLOSED. Anything that would leave the gate unable to tell what is
# destructive blocks (exit 2) instead of silently passing:
#   - jq or shasum missing, or the hook input not parseable
#   - the patterns file missing or unreadable (an intentionally EMPTY file is still allowed
#     and means "no destructive patterns for this project")
#   - the plan-required file missing (then EVERY matched command needs a plan
#     review — the strictest reading)
#   - an invalid regex in either file (treated as a match)
# and the pattern readers tolerate CRLF line endings and a missing final
# newline, both of which used to make patterns silently never match.
command -v jq >/dev/null 2>&1 || { echo "Blocked: jq is not installed, so the infra gate cannot read the command it is meant to check." >&2; exit 2; }
# Without shasum the marker name would be ".claude/.infra-approved-" (empty
# hash) and one file would approve EVERY command.
command -v shasum >/dev/null 2>&1 || { echo "Blocked: shasum is not installed, so the infra gate cannot compute per-command approval markers." >&2; exit 2; }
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
# block, so a command over 32 KB that mentions one of apply|destroy|delete|terminate|deploy|teardown|remove|drop is refused outright instead of being matched.
if [ "${#COMMAND}" -gt 32768 ] && printf '%s' "$COMMAND" | grep -qiE -- 'apply|destroy|delete|terminate|deploy|teardown|remove|drop'; then
  echo "Blocked: this command is larger than 32 KB and mentions apply|destroy|delete|terminate|deploy|teardown|remove|drop, so this gate cannot check it in time (a gate that times out does not block). Put the work in a script file." >&2
  exit 2
fi
ORIG_COMMAND=$COMMAND
COMMAND=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("\\\\\n";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_DEQ=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("[\"\\x27\\\\]";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }

PATTERNS_FILE=".claude/infra-gate.patterns"
if [ ! -f "$PATTERNS_FILE" ] || [ ! -r "$PATTERNS_FILE" ]; then
  echo "Blocked: $PATTERNS_FILE is missing or unreadable, so the infra gate cannot tell which commands are destructive." >&2
  echo "  Restore it (git checkout -- $PATTERNS_FILE, or re-run install-infra-gate-kit.sh)." >&2
  echo "  An intentionally empty file means \"no destructive patterns\" and is allowed." >&2
  exit 2
fi

# matches <file>: 0 if $COMMAND matches any pattern in <file>. An invalid
# regex or an unreadable file also returns 0 (fail closed) with a warning.
matches() {
  local pattern rc
  if [ ! -r "$1" ]; then
    echo "Warning: $1 is unreadable — treated as a match (fail closed)." >&2
    return 0
  fi
  while IFS= read -r pattern || [ -n "$pattern" ]; do
    # Not ${pattern%$'\r'}: on bash 3.2 that is quadratic when the line does NOT
    # end in CR (120KB ~3s, ~500KB passes the hook timeout). This is linear.
    case $pattern in *$'\r') pattern=${pattern%?} ;; esac
    # case glob, not ${pattern//[[:space:]]/} (superlinear on bash 3.2; see above)
    case $pattern in *[![:space:]]*) ;; *) continue ;; esac
    case "$pattern" in \#*) continue ;; esac
    printf '%s\n' "$COMMAND" | grep -qiE -e "$pattern"; rc=$?
    if [ "$rc" -eq 1 ]; then printf '%s\n' "$GS_DEQ" | grep -qiE -e "$pattern"; rc=$?; fi
    if [ "$rc" -eq 0 ]; then return 0; fi
    if [ "$rc" -ge 2 ]; then
      echo "Warning: invalid regex in $1 treated as a match (fail closed): $pattern" >&2
      return 0
    fi
  done < "$1"
  return 1
}

matches "$PATTERNS_FILE" || exit 0

CMD_HASH=$(printf '%s' "$ORIG_COMMAND" | shasum -a 256 | cut -d' ' -f1)
# shasum can be present but broken (it is a Perl script); the pipeline's
# status is cut's, so validate the output rather than trusting the exit code.
case "$CMD_HASH" in
  *[!0-9a-f]*|"") CMD_HASH="" ;;
esac
if [ "${#CMD_HASH}" -ne 64 ]; then
  echo "Blocked: infra gate could not compute a SHA-256 of the command (shasum failed), so per-command approval markers cannot be checked." >&2
  exit 2
fi
MARKER=".claude/.infra-approved-$CMD_HASH"

PLAN_PATTERNS_FILE=".claude/infra-gate.plan-required.patterns"
if [ -f "$PLAN_PATTERNS_FILE" ]; then
  matches "$PLAN_PATTERNS_FILE" && PLAN_REQUIRED=1 || PLAN_REQUIRED=""
else
  echo "Warning: $PLAN_PATTERNS_FILE is missing — requiring a plan review for every matched command (fail closed)." >&2
  PLAN_REQUIRED=1
fi
PLAN_MARKER=".claude/.infra-plan-reviewed-$CMD_HASH"
if [ -n "$PLAN_REQUIRED" ]; then
  if [ ! -f "$PLAN_MARKER" ]; then
    echo "Blocked: this command bypasses interactive plan display and needs a PLAN REVIEW recorded first, not just an apply confirmation." >&2
    echo "  Command: $COMMAND" >&2
    echo "  Run the read-only plan/diff equivalent, show it to the user, then:" >&2
    echo "    echo ok > $PLAN_MARKER" >&2
    exit 2
  fi
fi

if [ ! -f "$MARKER" ]; then
  echo "Blocked: this command matches a configured destructive-infra pattern in $PATTERNS_FILE." >&2
  echo "  Command: $COMMAND" >&2
  echo "  Ask the user to explicitly confirm THIS command in THIS turn, then run:" >&2
  echo "    echo ok > $MARKER" >&2
  exit 2
fi

# One approval authorizes exactly ONE run of this exact command: consume the apply
# marker and any plan-review marker. This gate is the only consumer. If a marker
# cannot be deleted the gate BLOCKS rather than leave a reusable approval behind
# (a destructive command silently re-approved by a leftover marker is the failure
# this prevents). The apply marker is claimed with an atomic rename first: two
# concurrent runs of the same command (e.g. two subagents) can both pass the checks
# above, but only one rename succeeds, so only one of them is allowed.
CLAIM="$MARKER.consumed.$$"
if ! mv -f "$MARKER" "$CLAIM" 2>/dev/null; then
  echo "Blocked: could not claim $MARKER (already used by a concurrent run of this command, or .claude/ is not writable). Re-confirm this command." >&2
  exit 2
fi
rm -f "$CLAIM" "$PLAN_MARKER" 2>/dev/null
if [ -e "$MARKER" ] || [ -e "$PLAN_MARKER" ]; then
  echo "Blocked: could not delete the infra approval markers after use ($MARKER, $PLAN_MARKER). Fix permissions on .claude/ — an approval must not outlive the command it authorized." >&2
  exit 2
fi
exit 0
