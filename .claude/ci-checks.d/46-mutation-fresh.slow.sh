#!/bin/bash
# Companion to mutation.heavy.sh: fails when no passing mutation run is on record or the last one
# is too old. Fast, so it can run in the pre-push hook and the full local CI. REQUIRED (2.25.0):
# installed with the mutation check in every install (as .claude/ci-checks.d/46-mutation-fresh.slow.sh).
# The record is .claude/.mutation-last-run, written ONLY by a passing mutation.heavy.sh; the
# guard hook blocks agent writes to it. Max age: 7 days, or the number of days in
# .claude/mutation-max-age-days. A record dated in the future is refused (clock error or tampering).
# On a hosted CI checkout (CI, GITHUB_ACTIONS, TF_BUILD, ... set; CI=false, 0, no or off does not count) it skips itself and says so: the record is local, so it cannot exist there.
# A runner that sets none of them (a docker run without env forwarding, a system not listed) must export CI=true for the ci-local step.
# In strict mode these variables are ignored, so they cannot turn the check off: ci-local sets KIT_MUTATION_STRICT=1 whenever it runs with --with-slow (the pre-push hook, a by-hand
# slow run) and the release gate sets it too; any non-empty value counts. A hosted step must therefore call plain ./scripts/ci-local.sh, never --with-slow (2.25.1).
# The fix is always the same: run `scripts/ci-local.sh --heavy` (it takes a while) and push again.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "mutation-fresh: not inside a git repository" >&2; exit 1; }
# A hosted CI checkout runs this too (plain scripts/ci-local.sh runs every *.slow.sh), and the pass record (.claude/.mutation-last-run) is local and git-ignored, so it can
# never exist there: the check cannot be verified on that side. It says so and passes; the requirement is enforced at pre-push on the developer's machine (2.25.0).
for v in CI GITHUB_ACTIONS TF_BUILD CODEBUILD_BUILD_ID GITLAB_CI CIRCLECI JENKINS_URL BUILDKITE TEAMCITY_VERSION BITBUCKET_BUILD_NUMBER DRONE TRAVIS; do
  [ -z "${KIT_MUTATION_STRICT:-}" ] || break   # the pre-push hook (ci-local sets this) and the release gate ignore the hosted variables: CI=1 on a push must not skip the check (2.25.1)
  case ${!v:-} in ""|false|FALSE|False|0|no|NO|No|off|OFF|Off) continue ;; esac   # CI=false / 0 / no / off (some developers export one) does not mean a hosted checkout
  if [ -n "${!v:-}" ]; then echo "mutation-fresh: a hosted CI checkout (\$$v is set): the pass record is local, so it cannot be verified here; enforced at pre-push on the developer's machine"; exit 0; fi
done
fail() {
  if [ -n "${KIT_MUTATION_STRICT:-}" ]; then echo "mutation-fresh: $* Run: scripts/ci-local.sh --heavy (strict mode: the pre-push hook, a --with-slow run and the release gate ignore the hosted CI variables; a hosted pipeline step must call plain ./scripts/ci-local.sh, without --with-slow)" >&2
  else echo "mutation-fresh: $* Run: scripts/ci-local.sh --heavy (on a hosted CI runner that sets none of the usual CI variables, export CI=true for the ci-local step)" >&2; fi
  exit 1
}
MAX=7
if [ -r .claude/mutation-max-age-days ]; then
  V=$(sed 's/#.*//' .claude/mutation-max-age-days | tr -d '[:space:]')
  printf '%s' "$V" | grep -Eq '^[0-9]+$' && [ "$V" -gt 0 ] && MAX=$V
fi
[ -r .claude/.mutation-last-run ] || fail "no passing mutation run is on record."
EPOCH=$(sed -n 's/^epoch=//p' .claude/.mutation-last-run | head -1)
printf '%s' "$EPOCH" | grep -Eq '^[0-9]+$' || fail "the mutation record is unreadable."
NOW=$(date +%s)
[ "$EPOCH" -le "$((NOW + 300))" ] || fail "the mutation record is dated in the future."
AGE=$(( (NOW - EPOCH) / 86400 ))
[ "$AGE" -le "$MAX" ] || fail "the last passing mutation run was $AGE days ago (limit $MAX)."
echo "mutation-fresh: last passing run $AGE day(s) ago (limit $MAX)"
