#!/bin/bash
# Writes the files the code-reviewer reads, so the reviewer needs no shell. Usage:
#   scripts/prepare-review.sh              staged + unstaged diff and the security-sensitive file list
#   scripts/prepare-review.sh --pr <N>     also the diff of PR <N> (needs scripts/pr-diff.sh, the PR Workflow Kit)
#   scripts/prepare-review.sh --hook       PreToolUse hook mode (hook JSON on stdin): runs only when the Agent
#                                          call starts the code-reviewer; always exits 0, so it can never block it
# Output, all under .claude/review-input/ (git-ignored):
#   staged.diff   line 1 "DIFF-SHA256: <sha256 of `git diff --cached`>", the diff, last line "END-OF-DIFF: <same sha>"
#                 The diff text is made with --no-ext-diff --no-textconv: a diff or textconv driver in the user's git
#                 config must not change what the reviewer reads. The hash is of plain `git diff --cached`, the text every
#                 gate hashes; the two are the same text unless such a driver is configured.
#   unstaged.diff the same for `git diff` (informational)
#   security-sensitive.txt   what scripts/security-sensitive.sh prints (empty when none; an ERROR: line when that script fails)
#   pr-<N>.diff   the output of scripts/pr-diff.sh <N>, which ends with its PR-HEAD-SHA line
# The recorders (record-review.sh, record-pr-review.sh) record a review only when the reviewer's transcript shows a
# Read of these files whose result carries the hash (and the end marker) that still matches the CURRENT diff.
set -u
HOOK=0; PR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --hook) HOOK=1; shift ;;
    --pr) case "${2:-}" in ''|-*) echo "prepare-review: --pr needs a PR number" >&2; exit 1 ;; esac; PR=$2; shift 2 ;;
    *) echo "prepare-review: unknown argument '$1'" >&2; exit 1 ;;
  esac
done
# The project root as an ABSOLUTE path, found before anything can fail, so the cleanup below never depends on the working directory (a hook
# started in a subdirectory used to leave the root's old files). Order: git, $CLAUDE_PROJECT_DIR, then the nearest parent that holds a
# .claude/review-input folder. Empty when none is known; "/" is never a root.
CR=$(git rev-parse --show-toplevel 2>/dev/null) || CR=""
if [ -z "$CR" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
  CR=$CLAUDE_PROJECT_DIR; while [ "${CR%/}" != "$CR" ]; do CR=${CR%/}; done
fi
if [ -z "$CR" ]; then
  CRD=$PWD
  while [ -n "$CRD" ]; do [ -d "$CRD/.claude/review-input" ] && { CR=$CRD; break; }; CRD=${CRD%/*}; done
fi
case $CR in /?*) ;; *) CR="" ;; esac
FRESH=0   # 1 once this run has written its own staged.diff and security-sensitive.txt
fail() { # hook mode never blocks, but a failure before the files are written must not leave the PREVIOUS run's files for the reviewer to read as current (2.24.3)
  if [ "$HOOK" -eq 1 ]; then
    local what="no review input was prepared"   # say only what is true: it depends on how far this run got and on whether the old files could be removed
    if [ "$FRESH" -eq 1 ]; then
      what="this run's staged.diff and security-sensitive.txt were written, but the step named above did not finish"
    elif [ -n "$CR" ] && [ ! -L "$CR/.claude" ] && [ ! -L "$CR/.claude/review-input" ]; then
      rm -f "$CR/.claude/review-input/staged.diff" "$CR/.claude/review-input/security-sensitive.txt"
      what="$what; an earlier run's staged.diff and security-sensitive.txt are removed"
    else
      what="$what; the project root is unknown or .claude is a symlink, so an earlier run's files could NOT be removed here"
    fi
    echo "prepare-review: $* ($what)" >&2
    exit 0
  fi
  echo "prepare-review: $*" >&2; exit 1
}
if [ "$HOOK" -eq 1 ]; then
  INPUT=$(cat)
  if ! command -v jq >/dev/null 2>&1; then
    # Without jq the call cannot be parsed: a crude look decides whether the code-reviewer is starting; if it is, the old input goes
    # (the reviewer then finds none and says so) instead of staying behind as if it were current.
    printf '%s' "$INPUT" | grep -Eq '"subagent_type"[[:space:]]*:[[:space:]]*"code-reviewer(-security|-tests)?"' && fail "jq is not installed, so the hook input cannot be read"
    exit 0
  fi
  # the reviewer and its lane agents (2.28.0) each get fresh input: the files are written atomically, so lanes started together do not clash
  case $(printf '%s' "$INPUT" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null) in code-reviewer|code-reviewer-security|code-reviewer-tests) ;; *) exit 0 ;; esac
  # The PR number is not structured input: take it from the prompt when it names one ("PR 12", "PR #12", "pull request 12").
  PROMPT=$(printf '%s' "$INPUT" | jq -r '.tool_input.prompt // empty' 2>/dev/null)
  PR=$(printf '%s' "$PROMPT" | grep -oiE '(^|[^[:alnum:]])(pr|pull request)[[:space:]]*#?[0-9]+' | head -1 | grep -oE '[0-9]+$' || true)
fi
case $PR in *[!0-9]*) fail "the PR number must be digits only, got '$PR'" ;; esac
command -v shasum >/dev/null 2>&1 || fail "shasum is not installed"
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || fail "not inside a git repository"
D=.claude/review-input
[ -L .claude ] && fail ".claude is a symlink"
[ -L "$D" ] && fail "$D is a symlink"
mkdir -p "$D" || fail "cannot create $D"

plain_hash() { # sha256 of plain `git diff --cached`, the text every gate hashes; prints nothing and fails when git or the hashing fails
  local p="" rc=1; p=$(mktemp "$D/plain.XXXXXX") || return 1
  if git diff --cached > "$p" 2>/dev/null; then shasum -a 256 < "$p" | cut -d' ' -f1; rc=0; fi
  rm -f "$p"; return $rc
}
write_diff() { # write_diff <out-file> <bind> <git diff args...>: header hash, the diff, end marker. bind=text: the hash is of the diff text itself;
  # bind=cached: the hash is of plain `git diff --cached`, the text the commit gate and the recorders hash (the same text unless a diff driver is configured).
  # With bind=cached the plain hash is taken BEFORE and AFTER the text is written and the two must agree: if something stages a change in between, the
  # text would belong to one state and the hash to another, and a PASS would be recorded for a diff the reviewer never read (2.25.12).
  local out=$1 bind=$2; shift 2
  local tmp="" new="" h="" h2=""; tmp=$(mktemp "$out.tmp.XXXXXX") && new=$(mktemp "$out.new.XXXXXX") || { rm -f "$tmp" "$new"; fail "cannot create a temporary file in $D"; }
  if [ "$bind" = cached ]; then h=$(plain_hash) || { rm -f "$tmp" "$new" "$out"; fail "git diff --cached failed"; }; fi
  git "$@" > "$tmp" 2>/dev/null || { rm -f "$tmp" "$new" "$out"; fail "git $* failed"; }
  if [ "$bind" = cached ]; then
    h2=$(plain_hash) || { rm -f "$tmp" "$new" "$out"; fail "git diff --cached failed"; }
    [ "$h" = "$h2" ] || { rm -f "$tmp" "$new" "$out"; fail "the staged change changed while the diff was being written, so no diff was written: stage first, then run this again"; }
  else
    h=$(shasum -a 256 < "$tmp" | cut -d' ' -f1)
  fi
  case $h in *[!0-9a-f]*|"") rm -f "$tmp" "$new" "$out"; fail "could not hash the diff" ;; esac
  { printf 'DIFF-SHA256: %s\n' "$h"; cat "$tmp"; printf 'END-OF-DIFF: %s\n' "$h"; } > "$new" && mv -f "$new" "$out" || { rm -f "$tmp" "$new" "$out"; fail "could not write $out"; }   # a failed write must not leave an earlier run's file to be read as current
  rm -f "$tmp" "$new"
}
write_diff "$D/staged.diff" cached diff --cached --no-ext-diff --no-textconv --no-color
write_diff "$D/unstaged.diff" text diff --no-ext-diff --no-textconv --no-color
SSTMP=$(mktemp "$D/security-sensitive.txt.XXXXXX") || fail "cannot create a temporary file in $D"
if [ -x scripts/security-sensitive.sh ]; then
  # A failing list script must not read as "nothing is security-sensitive": say so in the file the reviewer reads (2.24.1).
  bash scripts/security-sensitive.sh > "$SSTMP" 2>/dev/null || echo "ERROR: scripts/security-sensitive.sh failed, so the list of security-sensitive files is unknown: do the full security review" > "$SSTMP"
else : > "$SSTMP"; fi
# a rename, so a symlink planted at the final name is replaced, not followed (2.24.3); a failed rename must not leave the previous list (or none) to be read as current
mv -f "$SSTMP" "$D/security-sensitive.txt" || { rm -f "$SSTMP" "$D/security-sensitive.txt"; fail "could not write $D/security-sensitive.txt"; }
FRESH=1
if [ -n "$PR" ]; then
  if [ -x scripts/pr-diff.sh ]; then
    PRTMP=""; PRERR=""
    PRTMP=$(mktemp "$D/pr-$PR.diff.XXXXXX") && PRERR=$(mktemp "$D/pr-$PR.err.XXXXXX") || { rm -f "$PRTMP" "$PRERR"; fail "cannot create a temporary file in $D"; }
    if ./scripts/pr-diff.sh "$PR" > "$PRTMP" 2>"$PRERR"; then mv -f "$PRTMP" "$D/pr-$PR.diff"; rm -f "$PRERR"; else rm -f "$PRTMP" "$D/pr-$PR.diff"; MSGE=$(head -c 200 "$PRERR" | tr '\n' ' '); rm -f "$PRERR"; fail "scripts/pr-diff.sh $PR failed: $MSGE"; fi
  else
    fail "scripts/pr-diff.sh is not installed (PR Workflow Kit)"
  fi
fi
[ "$HOOK" -eq 1 ] || echo "prepare-review: wrote $D/ (staged $(git diff --cached --shortstat | sed 's/^ *//'))"
exit 0
