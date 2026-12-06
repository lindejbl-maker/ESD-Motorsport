#!/bin/bash
# The Kit's pull-request checklist (pr-template.md) only helps if GitHub shows it on every new PR. A repository with a GitHub remote and no pull request
# template only WARNS here (exit 0) unless it opted in with a file .claude/pr-template-required (any content), when it FAILS. Where GitHub looks: .github/pull_request_template.md, pull_request_template.md or docs/pull_request_template.md (any letter case of
# the name), or one or more files in .github/PULL_REQUEST_TEMPLATE/. The file must be tracked (in the index or in HEAD): an untracked copy is not there
# for the hosted checkout. It must not be empty. The Kit installs its own: install-agent-governance-kit.sh --pr-template writes
# .github/pull_request_template.md (and never overwrites a file that is there).
# No remote, or a remote that is not github.com: passes with a visible note (the Azure DevOps path is .azuredevops/pull_request_template.md; it is not checked).
# Exit: 0 fine, not a GitHub repository, or a GitHub repository with no template that has not opted in (a warning line on stderr) - 1 no template and .claude/pr-template-required exists
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "pr-template: not inside a git repository" >&2; exit 1; }
GH=0
while IFS= read -r r; do
  [ -n "$r" ] || continue
  u=$(git remote get-url -- "$r" 2>/dev/null || true)
  case $u in
    https://github.com/*|http://github.com/*|ssh://git@github.com/*|ssh://git@github.com:*|git@github.com:*|git://github.com/*|https://*@github.com/*) GH=1 ;;
  esac
done <<EOR
$(git remote 2>/dev/null)
EOR
if [ "$GH" -eq 0 ]; then
  echo "pr-template: SKIPPED - no github.com remote, so GitHub's pull request template does not apply here"
  exit 0
fi
FOUND=""
while IFS= read -r -d '' f; do
  case $f in
    .github/[Pp][Uu][Ll][Ll]_[Rr][Ee][Qq][Uu][Ee][Ss][Tt]_[Tt][Ee][Mm][Pp][Ll][Aa][Tt][Ee].md|[Pp][Uu][Ll][Ll]_[Rr][Ee][Qq][Uu][Ee][Ss][Tt]_[Tt][Ee][Mm][Pp][Ll][Aa][Tt][Ee].md|docs/[Pp][Uu][Ll][Ll]_[Rr][Ee][Qq][Uu][Ee][Ss][Tt]_[Tt][Ee][Mm][Pp][Ll][Aa][Tt][Ee].md) ;;
    .github/PULL_REQUEST_TEMPLATE/*.md) ;;
    *) continue ;;
  esac
  [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ] && FOUND=$f && break
done < <(git ls-files -z -- .github pull_request_template.md PULL_REQUEST_TEMPLATE.md docs 2>/dev/null)
if [ -z "$FOUND" ]; then
  if [ -e .claude/pr-template-required ]; then
    echo "pr-template: FAILED - this repository has a github.com remote and no pull request template (.github/pull_request_template.md)." >&2
    echo "pr-template: install the Kit's checklist: bash <Kit folder>/install-agent-governance-kit.sh --pr-template   (then commit the file), or add your own template." >&2
    exit 1
  fi
  echo "pr-template: WARNING - this repository has a github.com remote and no pull request template (.github/pull_request_template.md). Install the Kit's checklist: bash <Kit folder>/install-agent-governance-kit.sh --pr-template   (then commit the file), or create .claude/pr-template-required to make this check fail." >&2
  exit 0
fi
echo "pr-template: found $(printf '%s' "$FOUND" | tr -d '\000-\037\177')"
exit 0
