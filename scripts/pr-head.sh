#!/bin/bash
# Prints the head commit SHA of a PR as the host (GitHub / Azure DevOps) reports it, or
# fails. Used by pr-diff.sh, record-pr-review.sh and the merge gate, so a commit pushed
# after a review can be told apart from the commit that was reviewed.
# Usage: pr-head.sh <pr-number>
set -euo pipefail
PR="${1:?Usage: pr-head.sh <pr-number>}"
PROVIDER=$(./scripts/detect-provider.sh)

if [ "$PROVIDER" = "github" ]; then
  SHA=$(gh pr view "$PR" --json headRefOid -q .headRefOid)
else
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
  SHA=$(curl -sf \
    "https://dev.azure.com/$ORG/$PROJECT/_apis/git/repositories/$REPO/pullrequests/$PR?api-version=7.1" \
    -H "Authorization: Basic $AUTH" | jq -r '.lastMergeSourceCommit.commitId')
fi
case "$SHA" in ""|null|*[!0-9a-f]*) echo "pr-head: no usable head commit for PR $PR" >&2; exit 1 ;; esac
printf '%s\n' "$SHA"
