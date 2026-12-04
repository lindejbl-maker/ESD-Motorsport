#!/bin/bash
# PreToolUse gate: block `git commit` unless a matching code-reviewer pass is on
# record. Runs before every Bash tool call (main thread and subagents).
# Exit 2 blocks and feeds the message back to Claude.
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

# Only gate git commit. Between `git` and `commit` allow flags, the
# `-c key=val` form, and `-C <path>` (path may be quoted and contain spaces),
# so `git -c user.name=x commit` and `git -C "/some dir" commit` are caught
# too. This is a forcing function, not a security boundary — sh -c, aliases
# and heredocs can still evade it; genuine enforcement belongs in CI or the
# git pre-commit hook.
# The -c value may be quoted and contain spaces (`-c "user.name=A B"`); a quote
# may only OPEN a quoted span (`[^ "']`), never start one at a closing quote,
# or a value could swallow `"; next-command -c "`. The plain `[^ ]+` form is
# kept so this matches everything the earlier regex did.
GIT_OPTS='(-C\s+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^ ]+)|-c\s+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^ "'"'"'])+|-{1,2}[^ ]+)'
# A gate that times out does not block, and its regexes are slow on very large commands, so a command larger than 32 KB that
# mentions "commit" is refused outright. Otherwise the command is normalised with jq alone (no other tool can be missing): backslash-newline
# continuations are joined (the shell reads `git \<newline>commit` and `g\<newline>it commit` as `git commit`), and a second copy has
# every quote and backslash removed (`g"i"t commit`). The trigger looks in both; over-matching only gates more.
if [ "${#COMMAND}" -gt 32768 ] && printf '%s' "$COMMAND" | grep -qi -- commit; then
  echo "Blocked: this command is larger than 32 KB and mentions commit, so this gate cannot check it in time (a gate that times out does not block). Put the work in a script file, or commit with a short command." >&2
  exit 2
fi
COMMAND=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("\\\\\n";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_DEQ=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("[\"\\x27\\\\]";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_TRIGGER="\\bgit\\s+(${GIT_OPTS}\\s+)*commit\\b"
{ printf '%s\n' "$COMMAND" | grep -qiE "$GS_TRIGGER"; } || { printf '%s\n' "$GS_DEQ" | grep -qiE "$GS_TRIGGER"; } || exit 0

# Scope: a commit in some OTHER repository is not this repo's business — its staged diff
# can never match this repo's review marker. Exempt ONLY when every `git ... commit` in the
# command is positively resolved to a different repository (see git-scope.sh); anything
# unresolvable (relative -C, cd, GIT_DIR, variables, unknown paths...) stays gated.
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/git-scope.sh" 2>/dev/null \
  || { echo "Blocked: scripts/git-scope.sh is missing or unreadable, so this gate cannot tell which repository the command targets." >&2; exit 2; }
HOOK_CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
# Exempt only when EVERY commit in the command is a resolved foreign one: if the quote- and backslash-stripped text
# holds more `git ... commit` than the text as written (`g"i"t commit`), something is hiding and the gate applies.
N_RAW=$(printf '%s\n' "$COMMAND" | grep -oiE "$GS_TRIGGER" | wc -l | tr -d ' ')
N_DEQ=$(printf '%s\n' "$GS_DEQ" | grep -oiE "$GS_TRIGGER" | wc -l | tr -d ' ')
if [ "$N_DEQ" -le "$N_RAW" ] && git_cmds_all_foreign "$COMMAND" commit "$HOOK_CWD" "$GIT_OPTS"; then exit 0; fi

# Run dashboard (2.26.0): from here on this is a decision about a git commit command; report it on the way out (the exit status is kept).
trap '_kit_rc=$?; if [ "$_kit_rc" -eq 0 ]; then kit_event gate.commit-review allow "allowed"; else kit_event gate.commit-review block "blocked (exit $_kit_rc)"; fi; exit "$_kit_rc"' EXIT
# A commit that skips the git hooks skips the tests, the secret scan, the diff-size check and
# the pin check, so refuse it (the push gate does the same for pushes). Quoted text is removed
# first so a message that merely mentions the flag is not refused. --no-verify (git also accepts any
# unambiguous abbreviation such as --no-veri, so every --no-v* is refused), -n (also inside a
# cluster such as -anm) and a core.hooksPath override all disable the hooks.
# Only what a commit message says is data: heredoc bodies and the quoted value of -m/--message are dropped (the flag stays, so
# a cluster such as -nm is still seen); every other quote or backslash is removed, so "--no-verify", '--no-verify' and
# \--no-verify are read as --no-verify.
UNQUOTED=$(printf '%s\n' "$COMMAND" | jq -Rrs '
  gsub("<<-?[ \t]*[\"\\x27]?(?<w>[A-Za-z_][A-Za-z0-9_]*)[\"\\x27]?(?<r>[^\n]*)\n(?s:.*?)\n[\t]*\\k<w>[ \t]*(\n|$)"; "\(.r)\n")
  | gsub("(?<f>-[A-Za-z]*m|--message)(\\s*|=)\"[^\"]*\""; "\(.f)")
  | gsub("(?<f>-[A-Za-z]*m|--message)(\\s*|=)\\x27[^\\x27]*\\x27"; "\(.f)")
  | gsub("\\$(?=[\"\\x27])"; "")
  | gsub("[\"\\x27\\\\]"; "")') || { echo "Blocked: could not read the command, so this gate cannot check it." >&2; exit 2; }
AFTER_COMMIT=${UNQUOTED#*commit}   # an unrelated -n earlier in a chained command is not a commit flag
if printf '%s' "$UNQUOTED" | grep -qiE 'core\.hooksPath' \
   || printf '%s' "${COMMAND#*commit}" | grep -qE "[$]['\"][^'\"]*\\\\" \
   || printf '%s' "$AFTER_COMMIT" | grep -qE '(^|[[:space:]])(--no-v[a-z-]*|-[A-Za-z]*n[A-Za-z]*)([[:space:]]|$)'; then
  echo "Blocked: this commit would skip the git hooks (--no-verify, -n, a core.hooksPath override, or a $'...\\' escape that hides one), which run the tests, the secret scan and the pin check. Commit normally, in a command of its own (a -n later on the same line, such as grep -n, is read as the commit flag; write the flag plainly; for a multi-line message use -F or a quoted heredoc); if a check is wrong, fix the check or ask the user." >&2
  exit 2
fi

MARKER=".claude/.review-pass"
if [ ! -f "$MARKER" ]; then
  echo "Blocked: no review on record. Delegate to the code-reviewer subagent first. If a review ran and nothing was recorded, .claude/.recorder.log says why (one line per decision)." >&2
  exit 2
fi

# shasum can be missing or installed-but-broken (it is a Perl script; the
# pipeline's status is cut's). An empty CURRENT would equal an empty marker
# file and pass the review gate, so require a real 64-hex digest.
command -v shasum >/dev/null 2>&1 || { echo "Blocked: shasum is not installed, so the review marker cannot be verified." >&2; exit 2; }
CURRENT=$(git diff --cached | shasum -a 256 | cut -d' ' -f1)
case "$CURRENT" in *[!0-9a-f]*|"") CURRENT="" ;; esac
if [ "${#CURRENT}" -ne 64 ]; then
  echo "Blocked: could not compute a SHA-256 of the staged diff (shasum failed), so the review marker cannot be verified." >&2
  exit 2
fi
if [ "$CURRENT" != "$(cat "$MARKER")" ]; then
  echo "Blocked: staged changes differ from what was reviewed. Re-run code-reviewer. (.claude/.recorder.log shows the hashes of the last review.)" >&2
  exit 2
fi
# The marker must be backed by a review the harness recorded (scripts/record-review.sh),
# not just present: a hand-written marker would otherwise pass.
[ -f "$SCRIPT_DIR/verify-review-proof.sh" ] \
  || { echo "Blocked: scripts/verify-review-proof.sh is missing, so the marker cannot be checked against a recorded review." >&2; exit 2; }
bash "$SCRIPT_DIR/verify-review-proof.sh" \
  || { echo "Blocked: the review marker has no recorded review behind it (see above). Delegate to the code-reviewer subagent." >&2; exit 2; }
exit 0
