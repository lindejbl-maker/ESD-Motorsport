#!/bin/bash
# Container scanning, ENFORCED locally: Dockerfile lint (Hadolint), Dockerfile and compose misconfiguration and
# vulnerable dependencies (Trivy), and an image scan when you name one. Opt-in: install with --with=containers, or copy
# this file to .claude/ci-checks.d/37-containers.slow.sh. Runs in the full local CI, before a push and in hosted CI.
# When the repository has no Dockerfile or compose file there is nothing to enforce and it passes; when it has them and a
# tool is missing it FAILS, never skips. Trivy downloads its vulnerability database on first use (network).
#   .claude/containers-command   one line; wins if present (it must exit non-zero on a finding)
#   hadolint --failure-threshold warning <every Dockerfile>
#   trivy config --severity HIGH,CRITICAL --exit-code 1 .       (misconfigurations in Dockerfiles, compose, IaC)
#   trivy fs --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 .   (vulnerable lockfile entries, secrets)
#   trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 <name>  when .claude/trivy-image names an image
#   Native checks: a Dockerfile with no USER line (or a final USER root) runs as root; a compose `ports:` entry with no
#   host address (`- "3000:3000"`) publishes on EVERY network interface: bind to 127.0.0.1 or add a comment
#   `# kit-containers-ok: <reason of at least 5 words>` on that line.
# Accept a known Trivy finding in .trivyignore, with a comment saying why.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "containers: not inside a git repository" >&2; exit 1; }
fail() { echo "containers: $*" >&2; exit 1; }
FAILED=0
run() { echo "containers: $2"; sh -c "$2" || { echo "containers: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
runv() { local label=$1; shift; echo "containers: $label: $*"; "$@" || { echo "containers: FAILED: $label" >&2; FAILED=$((FAILED+1)); }; }   # a command and its arguments, not a string
if [ -f .claude/containers-command ]; then
  run "containers-command" "$(cat .claude/containers-command)"
else
  # Read with -z into arrays: a path with a space, a quote or a non-ASCII byte stays one name.
  DFA=(); while IFS= read -r -d '' p; do DFA+=("$p"); done < <(git ls-files -z 'Dockerfile' '*/Dockerfile' 'Dockerfile.*' '*/Dockerfile.*' '*.dockerfile')
  CPA=(); while IFS= read -r -d '' p; do CPA+=("$p"); done < <(git ls-files -z 'docker-compose*.yml' 'docker-compose*.yaml' '*/docker-compose*.yml' '*/docker-compose*.yaml' 'compose.yml' 'compose.yaml')
  if [ "${#DFA[@]}" -eq 0 ] && [ "${#CPA[@]}" -eq 0 ]; then echo "containers: no Dockerfile or compose file, nothing to scan"; exit 0; fi
  for d in ${DFA[@]+"${DFA[@]}"}; do
    last=$(grep -Ei '^[[:space:]]*USER[[:space:]]' "$d" | tail -1 | awk '{print $2}')
    if [ -z "$last" ] || [ "$last" = root ] || [ "$last" = 0 ]; then echo "containers: FAILED: $d runs as root (no USER line, or a final USER root)" >&2; FAILED=$((FAILED+1)); fi
  done
  for c in ${CPA[@]+"${CPA[@]}"}; do
    awk -v f="$c" '
      /^[[:space:]]*ports:[[:space:]]*$/ { inports=1; next }
      inports && /^[[:space:]]*-[[:space:]]/ {
        l=$0; if (l ~ /kit-containers-ok:/) next
        v=l; sub(/^[[:space:]]*-[[:space:]]*/,"",v); gsub(/["\047]/,"",v); sub(/[[:space:]]*#.*/,"",v)
        if (v ~ /^[0-9]+:[0-9]+/ || v ~ /^[0-9]+$/) { printf "containers: FAILED: %s: published on every interface: %s (bind to 127.0.0.1, or add # kit-containers-ok: <reason>)\n", f, v > "/dev/stderr"; bad=1 }
        next }
      inports && !/^[[:space:]]*-/ { inports=0 }
      END { exit bad }' "$c" || FAILED=$((FAILED+1))
  done
  if [ "${#DFA[@]}" -gt 0 ]; then
    command -v hadolint >/dev/null 2>&1 || fail "Dockerfiles found but hadolint is not installed (brew install hadolint), or set .claude/containers-command"
    runv "hadolint" hadolint --failure-threshold warning "${DFA[@]}"
  fi
  command -v trivy >/dev/null 2>&1 || fail "trivy is not installed (brew install trivy), or set .claude/containers-command"
  run "trivy config" "trivy config --severity HIGH,CRITICAL --exit-code 1 --quiet ."
  run "trivy fs" "trivy fs --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 --quiet ."
  if [ -r .claude/trivy-image ]; then
    IMG=$(sed 's/#.*//' .claude/trivy-image | tr -d '[:space:]' | sed -n '1p')
    [ -n "$IMG" ] && run "trivy image" "trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 --quiet $IMG"
  fi
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "containers: ok"
exit 0
