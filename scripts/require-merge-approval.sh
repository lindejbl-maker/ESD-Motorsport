#!/bin/bash
# PreToolUse gate: block a PR-merge command unless BOTH markers are present
# and fresh for the PR being merged. Exit 2 blocks.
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

# A command can be written so that a plain text match does not see it: a backslash-newline inside a word (`terraform \<newline>destroy`), a
# quoted piece (`terraform "destroy"`, `g"i"t tag`). So the command is normalised with jq alone (no other tool can be missing): continuations
# are joined, and a second copy has every quote and backslash removed; the gate matches against both. And a gate that times out does not
# block, so a command over 32 KB that mentions one of merge|pulls is refused outright instead of being matched.
if [ "${#COMMAND}" -gt 32768 ] && printf '%s' "$COMMAND" | grep -qiE -- 'merge|pulls'; then
  echo "Blocked: this command is larger than 32 KB and mentions merge|pulls, so this gate cannot check it in time (a gate that times out does not block). Put the work in a script file." >&2
  exit 2
fi
COMMAND=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("\\\\\n";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }
GS_DEQ=$(printf '%s' "$COMMAND" | jq -Rrs 'gsub("[\"\\x27\\\\]";"")') || { echo "Blocked: could not normalise the command, so this gate cannot check it." >&2; exit 2; }

# A merge is: `gh pr merge`, GitHub's REST endpoint (`.../pulls/<n>/merge`, with gh api or curl), or Azure DevOps' PATCH of a pull request.
# GitHub's GraphQL merge mutations name a PR by node id, so no PR number can be read from them: they are refused, not matched.
merge_in() { # merge_in <text>
  { printf '%s\n' "$1" | grep -qiE '\bgh\b' && printf '%s\n' "$1" | grep -qE '\bpr\s+merge\b'; } \
    || { printf '%s\n' "$1" | grep -qE 'pullrequests/[0-9]+\?api-version' && printf '%s\n' "$1" | grep -qE '(-X|--request)\s*PATCH'; } \
    || printf '%s\n' "$1" | grep -qE 'pulls/[0-9]+/merge'
}
if printf '%s\n' "$COMMAND" "$GS_DEQ" | grep -qE 'mergePullRequest|enablePullRequestAutoMerge'; then
  echo "Blocked: a GraphQL merge names the pull request by node id, so this gate cannot tell which PR it merges. Merge with: gh pr merge <number> (after the review and the confirmation)." >&2
  exit 2
fi
MATCHED=""
if merge_in "$COMMAND"; then
  MATCHED=1
elif merge_in "$GS_DEQ"; then
  echo "Blocked: this command merges a pull request but writes the merge in a way that hides it (a quoted word or a line continuation inside it). Write it plainly: gh pr merge <number>." >&2
  exit 2
fi
[ -z "$MATCHED" ] && exit 0
# Run dashboard (2.26.0): from here on this is a decision about a PR merge command; report it on the way out (the exit status is kept).
trap '_kit_rc=$?; if [ "$_kit_rc" -eq 0 ]; then kit_event gate.merge-approval allow "allowed"; else kit_event gate.merge-approval block "blocked (exit $_kit_rc)"; fi; exit "$_kit_rc"' EXIT

# One approval authorizes ONE merge, so one merge per command: `merge 5 && merge 6`
# must not ride PR 5's markers. Newlines/tabs flattened so a line-continued
# command is still a single match.
FLAT=$(printf '%s' "$COMMAND" | tr '\n\r\t' '   ')
NMERGE=$(printf '%s\n' "$FLAT" | grep -oE '\bpr\s+merge\b|pullrequests/[0-9]+\?api-version|pulls/[0-9]+/merge' | wc -l | tr -d ' ')
if [ "$NMERGE" -gt 1 ]; then
  echo "Blocked: this command contains more than one PR merge. Each merge needs its own review and confirmation — run one merge per command." >&2
  exit 2
fi

# The PR number is taken from AFTER the merge verb (or from the Azure URL), not
# the first number anywhere: `sleep 3; <merge> 6` must check PR 6's markers, not 3's.
if printf '%s\n' "$FLAT" | grep -qE '\bpr\s+merge\b'; then
  # The first positional word after `pr merge` is the selector (number, URL, or branch name).
  # Flags and the values of the flags that take one are skipped, so `feature-7` is never read as PR 7.
  ARGS=$(printf '%s\n' "$FLAT" | grep -oE '\bpr\s+merge\b.*' | head -1 | sed -E "s/^pr[[:space:]]+merge//; s/\"[^\"]*\"/Q/g; s/'[^']*'/Q/g; s/[;&|].*\$//")
  SEL=""; SKIP=""
  for TOK in $ARGS; do
    if [ -n "$SKIP" ]; then SKIP=""; continue; fi
    case $TOK in
      '\') ;;
      -b|--body|-t|--subject|-F|--body-file|-R|--repo|-A|--author-email|--match-head-commit) SKIP=1 ;;
      -*) ;;
      *) SEL=$TOK; break ;;
    esac
  done
  case $SEL in
    "")        PR=$(gh pr view --json number -q .number 2>/dev/null || true) ;;
    *[!0-9]*)  if printf '%s' "$SEL" | grep -qE '/pull/[0-9]+'; then
                 PR=$(printf '%s' "$SEL" | grep -oE '/pull/[0-9]+' | head -1 | grep -oE '[0-9]+')
               else
                 PR=$(gh pr view "$SEL" --json number -q .number 2>/dev/null || true)
               fi ;;
    *)         PR=$SEL ;;
  esac
elif printf '%s\n' "$FLAT" | grep -qE 'pulls/[0-9]+/merge'; then
  PR=$(printf '%s\n' "$FLAT" | grep -oE 'pulls/[0-9]+/merge' | head -1 | grep -oE '[0-9]+' | head -1)
else
  PR=$(printf '%s\n' "$FLAT" | grep -oE 'pullrequests/[0-9]+\?api-version' | head -1 | grep -oE '[0-9]+' | head -1)
fi
if [ -z "$PR" ]; then
  echo "Blocked: could not determine PR number from command; approve manually or fix this script's PR-number extraction." >&2
  exit 2
fi

REVIEW_MARKER=".claude/.pr-review-pass-$PR"
MERGE_MARKER=".claude/.merge-approved-$PR"

if [ ! -f "$REVIEW_MARKER" ]; then
  echo "Blocked: no clean independent review on record for PR #$PR. Run the reviewer against this PR's diff first." >&2
  exit 2
fi
if [ ! -f "$MERGE_MARKER" ]; then
  echo "Blocked: PR #$PR passed review, but merging still needs a separate, fresh human confirmation. Ask the user to confirm merging THIS PR in THIS turn, then write its head SHA to $MERGE_MARKER." >&2
  exit 2
fi

REVIEWED_SHA=$(cat "$REVIEW_MARKER")
APPROVED_SHA=$(cat "$MERGE_MARKER")
# Two empty (or whitespace-only) marker files compare equal and would pass.
# case globs, not ${VAR//[[:space:]]/}: that substitution is superlinear on bash
# 3.2, and marker contents are written by the agent, so a big marker could stall
# this gate until the hook timeout — and a timed-out hook does not block.
BLANK=""
case $REVIEWED_SHA in *[![:space:]]*) ;; *) BLANK=1 ;; esac
case $APPROVED_SHA in *[![:space:]]*) ;; *) BLANK=1 ;; esac
if [ -n "$BLANK" ]; then
  echo "Blocked: an empty review or merge-approval marker is not a valid approval — write the PR's head SHA to it." >&2
  exit 2
fi
if [ "$REVIEWED_SHA" != "$APPROVED_SHA" ]; then
  echo "Blocked: the reviewed commit ($REVIEWED_SHA) and the merge-approved commit ($APPROVED_SHA) don't match — the PR moved since one of these was written. Re-review and re-confirm." >&2
  exit 2
fi

# The review must have been RECORDED by the harness (scripts/record-pr-review.sh, run by the
# SubagentStop hook when the code-reviewer finishes, or by a human at a terminal), not typed
# into the marker by an agent. A bare marker is refused.
PROOF="$REVIEW_MARKER.proof"
pget() { sed -n "s/^$1=//p" "$PROOF" 2>/dev/null | head -1; }
if [ ! -r "$PROOF" ]; then
  echo "Blocked: the review marker for PR #$PR has no recorded review behind it (a marker alone is not enough). Run the code-reviewer subagent on scripts/pr-diff.sh $PR; the harness records its PASS." >&2
  exit 2
fi
if [ "$(pget pr)" != "$PR" ] || [ "$(pget head_sha)" != "$REVIEWED_SHA" ]; then
  echo "Blocked: the recorded review is for a different PR or commit than the marker. Re-run the reviewer." >&2
  exit 2
fi
case "$(pget agent_type)" in
  human) ;;
  code-reviewer)
    T=$(pget transcript)
    if [ -z "$T" ] || [ ! -r "$T" ] || [ -z "$(pget agent_id)" ]; then
      echo "Blocked: the reviewer run recorded for PR #$PR cannot be found (transcript or agent id missing). Re-run the reviewer." >&2
      exit 2
    fi ;;
  *) echo "Blocked: the recorded review names an unknown reviewer type." >&2; exit 2 ;;
esac
# The PR's REAL head, from the host: a commit pushed after the review makes it differ.
if [ ! -x ./scripts/pr-head.sh ]; then
  echo "Blocked: scripts/pr-head.sh is missing, so the PR's real head cannot be checked." >&2
  exit 2
fi
REAL_HEAD=$(./scripts/pr-head.sh "$PR" 2>/dev/null || true)
if [ -z "$REAL_HEAD" ]; then
  echo "Blocked: could not read PR #$PR's head commit from the host (is gh logged in / AZURE_DEVOPS_PAT set?), so the review cannot be tied to what would be merged." >&2
  exit 2
fi
if [ "$REAL_HEAD" != "$REVIEWED_SHA" ]; then
  echo "Blocked: PR #$PR is at $REAL_HEAD but the review and approval are for $REVIEWED_SHA. A commit was pushed after the review: re-review and re-confirm." >&2
  exit 2
fi

# slow-gate (optional, --with=slow-gate): the slow checks must have passed on THIS commit. `scripts/ci-local.sh --with-slow` records the commit
# it passed on in .claude/.slow-pass; nothing else writes it. This is what makes the slow checks run somewhere when no hosted CI does.
if [ -f .claude/require-slow-pass ]; then
  SP=.claude/.slow-pass
  spget() { sed -n "s/^$1=//p" "$SP" 2>/dev/null | head -1; }
  if [ ! -r "$SP" ] || [ "$(spget commit)" != "$REAL_HEAD" ] || [ "$(spget dirty)" != 0 ]; then
    echo "Blocked: this project requires the slow checks (coverage, audits, e2e ...) to have passed on the PR's head ($REAL_HEAD) before a merge, and none is recorded for it. Check out the PR branch and run: scripts/ci-local.sh --with-slow" >&2
    exit 2
  fi
fi

# One review + one confirmation authorize exactly ONE merge: consume both markers.
# This gate is the only consumer (there is no git hook for `gh pr merge`), so
# deleting here cannot break a later check. If a marker cannot be deleted the gate
# BLOCKS rather than leave a reusable approval behind. The optional audit tracker
# is called from here, not as a parallel hook, so the markers still exist for it.
# It reads the hook JSON from stdin (as when it was its own hook); this gate has
# already consumed stdin, so hand it the saved input.
if [ -x ./scripts/track-merge-for-audit.sh ]; then
  printf '%s' "$INPUT" | ./scripts/track-merge-for-audit.sh "$PR" "$APPROVED_SHA" >&2 || true
fi
# Claim the merge marker with an atomic rename first: two concurrent gate runs
# (e.g. two subagents) can both pass the checks above, but only one rename
# succeeds, so only one of them is allowed.
CLAIM="$MERGE_MARKER.consumed.$$"
if ! mv -f "$MERGE_MARKER" "$CLAIM" 2>/dev/null; then
  echo "Blocked: could not claim $MERGE_MARKER (already used by a concurrent merge, or .claude/ is not writable). Re-confirm this merge." >&2
  exit 2
fi
rm -f "$CLAIM" "$REVIEW_MARKER" "$PROOF" 2>/dev/null
if [ -e "$REVIEW_MARKER" ] || [ -e "$MERGE_MARKER" ]; then
  echo "Blocked: could not delete the merge approval markers after use ($REVIEW_MARKER, $MERGE_MARKER). Fix permissions on .claude/ — a merge approval must not outlive the merge it authorized." >&2
  exit 2
fi
exit 0
