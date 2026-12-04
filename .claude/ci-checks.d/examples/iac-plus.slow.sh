#!/bin/bash
# More infrastructure-as-code scanners, ENFORCED locally: Kubernetes (kube-linter), CloudFormation (cfn-lint, and
# cfn_nag_scan when installed) and your own conftest/OPA policies. Opt-in: install with --with=iac-plus, or copy this
# file to .claude/ci-checks.d/34-iac-plus.slow.sh. Terraform is covered by security-scan.slow.sh (checkov / tfsec).
# Runs in the full local CI, before a push and in hosted CI. When the repository has NO files of a kind there is
# nothing to enforce and that part passes; when it has them and the scanner is missing it FAILS, never skips.
#   .claude/iac-command   one line; wins if present (it must exit non-zero on a finding)
#   Kubernetes manifests = tracked .yaml/.yml files with a top-level `apiVersion:` and `kind:` (not CI workflows,
#     not docker-compose) -> `kube-linter lint <files>`
#   CloudFormation       = tracked .yaml/.yml/.json/.template files containing AWSTemplateFormatVersion or `Type: AWS::`
#     -> `cfn-lint <files>`
#   Policies             = *.rego files under policy/ -> `conftest test <Kubernetes and CloudFormation files> -p policy`
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "iac-plus: not inside a git repository" >&2; exit 1; }
fail() { echo "iac-plus: $*" >&2; exit 1; }
FAILED=0
run() { echo "iac-plus: $2"; sh -c "$2" || { echo "iac-plus: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
if [ -f .claude/iac-command ]; then
  run "iac-command" "$(cat .claude/iac-command)"
else
  K8S=""; CFN=""
  while IFS= read -r -d '' f; do
    case $f in .github/*|*/.github/*|docker-compose*|*/docker-compose*|compose.y*|*/compose.y*|node_modules/*|*/node_modules/*) continue ;; esac
    if grep -Eq '^apiVersion:' "$f" 2>/dev/null && grep -Eq '^kind:' "$f" 2>/dev/null; then K8S="$K8S $f"; fi
    if grep -Eq 'AWSTemplateFormatVersion|Type:[[:space:]]*"?AWS::' "$f" 2>/dev/null; then CFN="$CFN $f"; fi
  done < <(git ls-files -z '*.yaml' '*.yml' '*.json' '*.template')
  if [ -n "$K8S" ]; then
    command -v kube-linter >/dev/null 2>&1 || fail "Kubernetes manifests found but kube-linter is not installed (brew install kube-linter), or set .claude/iac-command"
    run "kube-linter" "kube-linter lint$K8S"
  fi
  if [ -n "$CFN" ]; then
    command -v cfn-lint >/dev/null 2>&1 || fail "CloudFormation templates found but cfn-lint is not installed (pip install cfn-lint), or set .claude/iac-command"
    run "cfn-lint" "cfn-lint$CFN"
    if command -v cfn_nag_scan >/dev/null 2>&1; then for t in $CFN; do run "cfn_nag" "cfn_nag_scan --input-path $t"; done
    else echo "iac-plus: note: cfn_nag_scan is not installed, so only cfn-lint checked the CloudFormation templates"; fi
  fi
  if [ -n "$(ls policy/*.rego 2>/dev/null | head -1)" ] && [ -n "$K8S$CFN" ]; then
    command -v conftest >/dev/null 2>&1 || fail "policy/*.rego found but conftest is not installed (brew install conftest), or set .claude/iac-command"
    run "conftest" "conftest test$K8S$CFN -p policy"
  fi
  [ -n "$K8S$CFN" ] || echo "iac-plus: no Kubernetes or CloudFormation files, nothing to scan"
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "iac-plus: ok"
exit 0
