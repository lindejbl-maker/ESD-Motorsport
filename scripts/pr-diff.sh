#!/bin/bash
# Fetches a PR's diff for the reviewer to read. Usage: pr-diff.sh <pr-number>
set -euo pipefail
PR="${1:?Usage: pr-diff.sh <pr-number>}"
case $PR in ''|*[!0-9]*) echo "pr-diff: the PR number must be digits only, got '$PR'" >&2; exit 1 ;; esac
PROVIDER=$(./scripts/detect-provider.sh)

# The head is read BEFORE the diff: a push in between leaves the recorded head older than the
# diff, which the merge gate then rejects (the safe direction). The PR-HEAD-SHA line at the end
# lets scripts/record-pr-review.sh tie a review to the exact commit the reviewer read.
HEAD_SHA=$(./scripts/pr-head.sh "$PR")

if [ "$PROVIDER" = "github" ]; then
  # GitHub's API refuses to serve a diff over 20000 lines (HTTP 406), and a script that
  # exits before the PR-HEAD-SHA line below means a large PR can never get a recorded review.
  # So when `gh pr diff` fails, rebuild the same diff locally: the PR's base tip against the
  # head commit read above, three-dot like GitHub's own PR diff (against the merge base).
  # Fails closed: if the fallback fails too, this exits before printing PR-HEAD-SHA.
  WORK=$(mktemp -d)
  TMP="$WORK/diff"; ERR="$WORK/err"
  trap 'rm -rf "$WORK"' EXIT
  if gh pr diff "$PR" >"$TMP" 2>"$ERR"; then
    cat "$TMP"; cat "$ERR" >&2   # keep gh's warnings
  elif grep -qiE 'HTTP 406|too_large|maximum number of lines' "$ERR"; then
    # Only the "too large" refusal takes the fallback; any other failure (an expired token, no
    # network, a missing PR) is reported as it is and stops here, before PR-HEAD-SHA.
    echo "pr-diff: GitHub refuses diffs over 20000 lines ($(head -c 200 "$ERR" | tr '\n' ' ')); using git diff against the PR's base." >&2
    BASE_SHA=$(gh api "repos/{owner}/{repo}/pulls/$PR" --jq '.base.sha')
    case $BASE_SHA in ''|null|*[!0-9a-f]*) echo "pr-diff: could not read a valid base commit for PR #$PR" >&2; exit 1 ;; esac
    git fetch origin "$BASE_SHA" "$HEAD_SHA" --quiet
    git --no-pager diff --no-color --no-ext-diff --no-textconv "$BASE_SHA...$HEAD_SHA"
  else
    cat "$ERR" >&2
    echo "pr-diff: gh pr diff failed for a reason other than size; not falling back." >&2
    exit 1
  fi
  echo "PR-HEAD-SHA: $HEAD_SHA"
  exit 0
fi

: "${AZURE_DEVOPS_PAT:?Set AZURE_DEVOPS_PAT}"
REMOTE=$(git remote get-url origin)
ORG=$(echo "$REMOTE" | sed -E 's#https://dev.azure.com/([^/]+)/.*#\1#')
REPO=$(basename "$REMOTE")
if echo "$REMOTE" | grep -qE '^https://dev\.azure\.com/[^/]+/_git/'; then
  PROJECT="$REPO"
else
  PROJECT=$(echo "$REMOTE" | sed -E 's#https://dev.azure.com/[^/]+/([^/]+)/_git/.*#\1#')
fi
AUTH=$(printf ':%s' "$AZURE_DEVOPS_PAT" | base64)

PR_INFO=$(curl -sf \
  "https://dev.azure.com/$ORG/$PROJECT/_apis/git/repositories/$REPO/pullrequests/$PR?api-version=7.1" \
  -H "Authorization: Basic $AUTH")
SRC_SHA=$(echo "$PR_INFO" | jq -r '.lastMergeSourceCommit.commitId')
DST_SHA=$(echo "$PR_INFO" | jq -r '.lastMergeTargetCommit.commitId')
git fetch origin "$SRC_SHA" "$DST_SHA" --quiet
git diff "$DST_SHA".."$SRC_SHA"
echo "PR-HEAD-SHA: $HEAD_SHA"
