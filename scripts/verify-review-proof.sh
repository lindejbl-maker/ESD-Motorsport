#!/bin/bash
# Exit 0 only when the review marker is backed by a recorded review. Called by
# scripts/require-review.sh (PreToolUse) and .husky/pre-commit. A bare marker - for
# example one an agent wrote by hand - is not enough: scripts/record-review.sh must
# have recorded it, for THIS staged diff, from the code-reviewer subagent (with its
# transcript still on disk) or from a human at a terminal.
# Exit: 0 backed - 1 not backed (reason on stderr)
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "review-proof: not inside a git repository" >&2; exit 1; }
MARKER=".claude/.review-pass"; PROOF=".claude/.review-pass.proof"
fail() { echo "review-proof: $* A review is recorded by the code-reviewer subagent (or, by a human, scripts/record-review.sh --by-human)." >&2; exit 1; }
[ -r "$MARKER" ] || fail "no review marker."
[ -r "$PROOF" ] || fail "the marker has no recorded review behind it (a marker alone is not enough)."
command -v shasum >/dev/null 2>&1 || fail "shasum is not installed, so the marker cannot be verified."
get() { sed -n "s/^$1=//p" "$PROOF" | head -1; }
MARKED=$(cat "$MARKER")
CURRENT=$(git diff --cached | shasum -a 256 | cut -d' ' -f1)
case "$CURRENT" in *[!0-9a-f]*|"") CURRENT="" ;; esac
[ "${#CURRENT}" -eq 64 ] || fail "could not hash the staged diff."
[ "$(get diff_sha256)" = "$MARKED" ] || fail "the recorded review is for a different diff than the marker."
[ "$MARKED" = "$CURRENT" ] || fail "the staged changes differ from the reviewed ones."
case "$(get agent_type)" in
  human) ;;
  code-reviewer|code-reviewer-security|code-reviewer-tests)
    T=$(get transcript)
    { [ -n "$T" ] && [ -r "$T" ]; } || fail "the reviewer's transcript recorded in the proof is missing."
    [ -n "$(get agent_id)" ] || fail "the proof names no reviewer run (agent_id)." ;;
  *) fail "the proof names an unknown reviewer type." ;;
esac
exit 0
