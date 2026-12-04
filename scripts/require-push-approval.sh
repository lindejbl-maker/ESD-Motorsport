#!/bin/bash
# PreToolUse gate: block `git push` unless a matching push-approval marker is on
# record for the current HEAD. Runs before every Bash tool call (main thread and
# subagents). Exit 2 blocks and feeds the message back to Claude.
# Fail closed: without jq (or with unparseable, empty, null or non-string hook
# input) COMMAND comes out empty and this gate would silently pass every command.
command -v jq >/dev/null 2>&1 || { echo "Blocked: jq is not installed, so this gate cannot read the command it is meant to check." >&2; exit 2; }
# Run dashboard (2.26.0): a best-effort, synchronous report of this gate's decision (it never changes a decision, an exit code or a message, but it does run in the gate; silent; reads no stdin).
kit_event() { [ "${KIT_DASHBOARD:-}" = off ] && return 0; local _d; _d=$(cd "$(dirname "$0")" 2>/dev/null && pwd) && [ -f "$_d/kit-run-record.sh" ] && { bash "$_d/kit-run-record.sh" event "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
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

# Between `git` and `push` allow flags, `-c key=val`, and `-C <path>` (path
# may be quoted and contain spaces), so `git -C "/some dir" push` is caught.
# The -c value may be quoted and contain spaces (`-c "user.name=A B"`); a quote
# may only OPEN a quoted span (`[^ "']`), never start one at a closing quote,
# or a value could swallow `"; next-command -c "`. The plain `[^ ]+` form is
# kept so this matches everything the earlier regex did.
GIT_OPTS='(-C\s+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^ ]+)|-c\s+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^ "'"'"'])+|-{1,2}[^ ]+)'
# A gate that times out does not block, and its regexes are slow on very large commands, so a command larger than 32 KB that
# mentions "push" is refused outright. Otherwise the command is normalised with jq alone (no other tool can be missing): backslash-newline
# continuations are joined (the shell reads `git \<newline>commit` and `g\<newline>it commit` as `git commit`), and a second copy has
# every quote and backslash removed (`g"i"t commit`). The trigger looks in both; over-matching only gates more.
if [ "${#COMMAND}" -gt 32768 ] && printf '%s' "$COMMAND" | grep -qi -- push; then
  echo "Blocked: this command is larger than 32 KB and mentions push, so this gate cannot check it in time (a gate that times out does not block). Put the work in a script file, or push with a short command." >&2
  exit 2
fi
COMMAND=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("\\\\\n";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_DEQ=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("[\"\\x27\\\\]";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_TRIGGER="\\bgit\\s+(${GIT_OPTS}\\s+)*push\\b"
{ printf '%s\n' "$COMMAND" | grep -qiE "$GS_TRIGGER"; } || { printf '%s\n' "$GS_DEQ" | grep -qiE "$GS_TRIGGER"; } || exit 0

# Scope: a push in some OTHER repository is not this repo's business — its HEAD
# can never match this repo's push approval. Exempt ONLY when every `git ... push` in the
# command is positively resolved to a different repository (see git-scope.sh); anything
# unresolvable (relative -C, cd, GIT_DIR, variables, unknown paths...) stays gated.
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/git-scope.sh" 2>/dev/null \
  || { echo "Blocked: scripts/git-scope.sh is missing or unreadable, so this gate cannot tell which repository the command targets." >&2; exit 2; }
HOOK_CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
# Exempt only when EVERY push in the command is a resolved foreign one (a `g"i"t push` that only shows once quotes are
# removed means something is hiding: the gate applies).
N_RAW=$(printf '%s\n' "$COMMAND" | grep -oiE "$GS_TRIGGER" | wc -l | tr -d ' ')
N_DEQ=$(printf '%s\n' "$GS_DEQ" | grep -oiE "$GS_TRIGGER" | wc -l | tr -d ' ')
if [ "$N_DEQ" -le "$N_RAW" ] && git_cmds_all_foreign "$COMMAND" push "$HOOK_CWD" "$GIT_OPTS"; then exit 0; fi

# Run dashboard (2.26.0): from here on this is a decision about a git push command; report it on the way out (the exit status is kept).
trap '_kit_rc=$?; if [ "$_kit_rc" -eq 0 ]; then kit_event gate.push-approval allow "allowed"; else kit_event gate.push-approval block "blocked (exit $_kit_rc)"; fi; exit "$_kit_rc"' EXIT
MARKER=".claude/.push-approved"
HEAD_SHA=$(git rev-parse HEAD 2>/dev/null)
# An unresolvable HEAD yields an empty (or, on some git versions, non-hex)
# HEAD_SHA; an empty marker file would then equal an empty HEAD_SHA and pass.
# Require a real object id: 40 hex (sha1) or 64 hex (sha256 repos).
case "$HEAD_SHA" in *[!0-9a-f]*|"") HEAD_SHA="" ;; esac
if [ "${#HEAD_SHA}" -ne 40 ] && [ "${#HEAD_SHA}" -ne 64 ]; then
  echo "Blocked: cannot resolve HEAD to a commit, so a push approval cannot be checked." >&2
  exit 2
fi

if [ ! -f "$MARKER" ]; then
  echo "Blocked: no push approval on record for HEAD ($HEAD_SHA). Ask the user to explicitly confirm THIS push in THIS turn, then write \"$HEAD_SHA\" to $MARKER before retrying." >&2
  exit 2
fi

APPROVED_SHA=$(cat "$MARKER")
if [ "$APPROVED_SHA" != "$HEAD_SHA" ]; then
  echo "Blocked: push approval is stale (approved $APPROVED_SHA, HEAD is now $HEAD_SHA). Re-confirm with the user before pushing — do not reuse an old approval." >&2
  exit 2
fi
# The approval is one-shot and normally consumed by the git pre-push hook. A push
# that skips git hooks (--no-verify, which git also accepts abbreviated down to
# --no-veri, or a core.hooksPath override) never runs pre-push, so the approval
# would survive and authorize the next push of this HEAD. Consume it here instead.
# Over-matching only costs a re-approval.
if printf '%s\n' "$COMMAND" "$GS_DEQ" | grep -qiE -e '--no-veri|hookspath'; then
  rm -f "$MARKER" 2>/dev/null
  if [ -e "$MARKER" ]; then
    echo "Blocked: this push skips git hooks, so the push approval must be consumed here, but $MARKER could not be deleted. Fix permissions on .claude/." >&2
    exit 2
  fi
fi
exit 0
