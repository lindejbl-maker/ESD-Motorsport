#!/bin/bash
# Local CI: one entry point that runs this project's checks on the developer's own
# machine, from files that live in the repository - no hosted CI service needed.
# A hosted CI (GitHub Actions, Azure Pipelines, CodeBuild, anything) should call
# this same script, so "passes locally" and "passes in CI" are the same claim.
#
# Usage: scripts/ci-local.sh [--no-tests] [--tests-done] [--with-slow] [--heavy] [--install-hooks]
#   --no-tests       pre-commit mode: skip the test step (the hook has already run them)
#                    AND every *.slow.sh project check
#   --with-slow      with --no-tests, still run the *.slow.sh checks (the pre-push hook does). Strict mode: it exports KIT_MUTATION_STRICT=1 (a plain run unsets it,
#                    so a hosted step must call the plain script), and only a --with-slow run records .claude/.slow-pass
#   --tests-done     for a HOSTED job whose tests ran in an earlier step: skip the test step only. Unlike --no-tests it still runs the *.slow.sh
#                    checks, and it is NOT strict, so the hosted skip of the mutation freshness check stays. It records no slow-pass, and it cannot be
#                    combined with --with-slow (exit 2): that would be strict mode, which records a slow-pass, with no tests run.
#   --heavy          also run the *.heavy.sh checks (mutation testing: minutes to hours). Never
#                    part of pre-commit, pre-push or a plain run; run it by hand, on a schedule,
#                    or before a release.
#   --install-hooks  point git at the committed hooks (core.hooksPath .husky). Run it
#                    once after every fresh clone: that git setting is not versioned.
# A hosted CI step calls the plain script (or --tests-done when its tests ran before), NEVER --with-slow: --with-slow is strict mode, which ignores the
# hosted-CI variables, so the mutation freshness check fails there on every build (the check's message says so).
#
# Steps, in order. Every step runs even when an earlier one fails; the exit code
# is the verdict:
#   1. model pins      scripts/check-model-pins.sh, when it is present
#      secret files    scripts/check-secret-files.sh (no tracked .env / keys / state), when present
#      ratchets        scripts/check-ratchets.sh (no staged loosening without a waiver), when present
#      focused tests   scripts/check-focused-tests.sh (no .only / fit, no assertion-free test file), when present
#      file size       scripts/check-file-size.sh (no new or growing file over the line limit), when present
#      tests with changes   scripts/check-diff-tests.sh (changed source files need a changed test file), when present (--with=diff-tests)
#      security        scripts/check-security-patterns.sh (no added insecure pattern), when present (--with=security)
#      more security   check-secrets-staged, check-pii, check-sri, check-new-dependencies, each when present (see --with=)
#   2. tests           .claude/test-command (one line) if present, else detected from
#                      package.json / pytest config / go.mod / Cargo.toml
#   3. project checks  every .claude/ci-checks.d/*.sh in name order. Lint, type-check,
#                      format, build and audits for THIS stack go here, so the script
#                      itself stays stack-agnostic. Each file runs under bash and
#                      fails the build by exiting non-zero. A name ending in .slow.sh
#                      (coverage, UI/E2E...) is skipped by --no-tests, so it runs in the
#                      full local CI, before a push and in hosted CI, not on every commit.
# Environment: CI_LOCAL_REQUIRE_TESTS=1 turns "no test command found" from a warning
# into a failure.
# Exit: 0 every step passed - 1 a step failed - 2 cannot run (not a repo, bad option)
set -u
unset KIT_STEP_ID   # only the per-call prefix (KIT_STEP_ID=<id> step ...) names a dashboard function; an exported value must not rename other steps
RUN_TESTS=1
WITH_SLOW=0
RUN_HEAVY=0
INSTALL_HOOKS=0
TESTS_DONE=0
for a in "$@"; do
  case $a in
    --no-tests) RUN_TESTS=0 ;;
    --tests-done) RUN_TESTS=0; TESTS_DONE=1 ;;
    --with-slow) WITH_SLOW=1 ;;
    --heavy) RUN_HEAVY=1 ;;
    --install-hooks) INSTALL_HOOKS=1 ;;
    *) echo "ci-local: unknown option '$a' (see the header of this script)" >&2; exit 2 ;;
  esac
done
if [ "$TESTS_DONE" -eq 1 ] && [ "$WITH_SLOW" -eq 1 ]; then
  echo "ci-local: --tests-done cannot be combined with --with-slow: --with-slow is strict mode and records .claude/.slow-pass, and with --tests-done no step here ran the tests. Use --no-tests --with-slow (the pre-push mode, after the hook ran the tests) or a plain run" >&2; exit 2
fi
RUN_SLOW=1; { [ "$RUN_TESTS" -eq 0 ] && [ "$WITH_SLOW" -eq 0 ] && [ "$TESTS_DONE" -eq 0 ]; } && RUN_SLOW=0
# Strict mode: whenever this runs with --with-slow (the pre-push hook, and the by-hand slow run the slow-gate merge message asks for), a hosted-CI variable must not switch
# the mutation freshness check off, or `CI=1 git push` would skip it. A hosted pipeline calls the plain script (which runs the slow checks anyway), gets no marker, and
# keeps the hosted skip: a hosted step must NOT pass --with-slow (2.25.1).
if [ "$WITH_SLOW" -eq 1 ]; then export KIT_MUTATION_STRICT=1; else unset KIT_MUTATION_STRICT; fi
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "ci-local: not inside a git repository" >&2; exit 2; }

if [ "$INSTALL_HOOKS" -eq 1 ]; then
  git config core.hooksPath .husky && echo "ci-local: git hooks now read from .husky"
fi
HP=$(git config core.hooksPath 2>/dev/null || true)
if [ -z "$HP" ] || [ ! -f "$HP/pre-commit" ]; then
  echo "ci-local: WARNING - git is not using this project's committed hooks, so the commit gates" >&2
  echo "          are not running locally. Fix: scripts/ci-local.sh --install-hooks" >&2
fi

FAILED=0; FAILS=""; SKIPPED_SLOW=""; RAN_SLOW=""
# A slow run starts by dropping the record of the last one: only a run that passes writes it again.
[ "$RUN_SLOW" -eq 1 ] && rm -f .claude/.slow-pass
# Run dashboard (2.26.0): when scripts/kit-run-record.sh is present and KIT_DASHBOARD is not "off", each step's output is also copied to a temp file and handed to the
# recorder with the step's exit code and seconds. The copy is made by two `tee` processes (process substitution), one per stream, so stdout and stderr stay separate
# and keep streaming to the terminal while the step runs; the step's exit code is the command's own. A step returns as soon as its command exits: a background child
# that still holds the pipes (a dev server a check started, say) is waited for at most 2 seconds, never until it exits. Two effects remain: the order in which stdout
# and stderr lines reach a shared terminal may differ from the order they were written in, and a step's output is a pipe, not a terminal. A recording failure changes
# nothing: not the text, FAILED, nor the exit code. An interrupted run removes its temp files (the EXIT trap; none was set before). Limits: a step that kills or waits for
# its own children (pkill -P $$, wait until there is no child left) can lose captured output, or wait up to those 2 seconds. A sensitive step's output sits in the temp file (mode 600) until the step ends.
KIT_REC=0; [ "${KIT_DASHBOARD:-}" != off ] && [ -f scripts/kit-run-record.sh ] && command -v tee >/dev/null 2>&1 && KIT_REC=1
KT=""
trap 'rm -f "${KT:-}" "${KT:-}.o" "${KT:-}.e" 2>/dev/null' EXIT
kit_rec() { [ "$KIT_REC" -eq 1 ] && { bash scripts/kit-run-record.sh "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
kit_id() { printf 'ci.%s' "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"; }
kit_skip() { [ "$KIT_REC" -eq 1 ] && kit_rec event "$(kit_id "$1")" skip "$2"; return 0; }
step() { # step <name> <command...>   (KIT_STEP_ID=<id> in front names the dashboard function when it is not derived from the name)
  name=$1; shift
  echo "-- ci-local: $name"
  KT=""; KE=0
  [ "$KIT_REC" -eq 1 ] && KT=$(mktemp "${TMPDIR:-/tmp}/ci-local-step.XXXXXX" 2>/dev/null)
  if [ -n "$KT" ]; then
    KS=$(date +%s)
    rm -f "$KT.o" "$KT.e"
    "$@" > >(tee -a "$KT"; [ -e "$KT" ] && : > "$KT.o") 2> >(tee -a "$KT" >&2; [ -e "$KT" ] && : > "$KT.e")
    KRC=$?
    KE=$(( $(date +%s) - KS ))
    # each tee leaves a marker when it has copied everything; wait for both, but at most about 2 seconds (a background child may hold the pipes open)
    KW=0
    while { [ ! -e "$KT.o" ] || [ ! -e "$KT.e" ]; } && [ "$KW" -lt 20 ]; do
      if sleep 0.1 2>/dev/null; then KW=$((KW+1)); else sleep 1; KW=$((KW+10)); fi
    done
  else
    "$@"; KRC=$?
  fi
  if [ "$KRC" -eq 0 ]; then echo "   ok: $name"; else echo "   FAILED: $name" >&2; FAILED=$((FAILED+1)); FAILS="$FAILS [$name]"; fi
  if [ -n "$KT" ]; then
    if [ "$KRC" -eq 0 ]; then KST=pass; else KST=fail; fi
    kit_rec record "${KIT_STEP_ID:-$(kit_id "$name")}" "$KST" "$KRC" "$KE" "$KT"
    rm -f "$KT" "$KT.o" "$KT.e"
  fi
}

[ -f scripts/check-model-pins.sh ] && step "model pins" bash scripts/check-model-pins.sh
[ -f scripts/check-secret-files.sh ] && step "secret files" bash scripts/check-secret-files.sh
[ -f scripts/check-ratchets.sh ] && step "ratchets" bash scripts/check-ratchets.sh
[ -f scripts/check-focused-tests.sh ] && step "focused tests" bash scripts/check-focused-tests.sh
[ -f scripts/check-file-size.sh ] && step "file size" bash scripts/check-file-size.sh
[ -f scripts/check-diff-tests.sh ] && step "tests with changes" bash scripts/check-diff-tests.sh
[ -f scripts/check-security-patterns.sh ] && step "security patterns" bash scripts/check-security-patterns.sh
[ -f scripts/check-secrets-staged.sh ] && step "staged secrets" bash scripts/check-secrets-staged.sh
[ -f scripts/check-pii.sh ] && step "personal data" bash scripts/check-pii.sh
[ -f scripts/check-sri.sh ] && step "subresource integrity" bash scripts/check-sri.sh
[ -f scripts/check-new-dependencies.sh ] && step "new dependencies" bash scripts/check-new-dependencies.sh

if [ "$TESTS_DONE" -eq 1 ]; then
  kit_skip tests "--tests-done: an earlier step of this job ran them"
  echo "-- ci-local: tests skipped (--tests-done: an earlier step of this job ran them)"
elif [ "$RUN_TESTS" -eq 1 ]; then
  if [ -f scripts/detect-test-command.sh ]; then TEST_CMD=$(bash scripts/detect-test-command.sh)
  else TEST_CMD=""; echo "   FAILED: scripts/detect-test-command.sh is missing, so the tests cannot be located" >&2; FAILED=$((FAILED+1)); FAILS="$FAILS [tests]"
  fi
  if [ -n "$TEST_CMD" ]; then
    KIT_STEP_ID=ci.tests step "tests ($TEST_CMD)" sh -c "$TEST_CMD"
  elif [ "${CI_LOCAL_REQUIRE_TESTS:-0}" = 1 ]; then
    echo "   FAILED: no test command found (set .claude/test-command)" >&2; FAILED=$((FAILED+1)); FAILS="$FAILS [tests]"
  else
    echo "ci-local: WARNING - no test command found, tests are NOT being run (set .claude/test-command)" >&2
  fi
else
  kit_skip tests "--no-tests: the pre-commit hook has already run them"
fi

for f in .claude/ci-checks.d/*.sh; do
  [ -f "$f" ] || continue
  case $f in *.heavy.sh) if [ "$RUN_HEAVY" -eq 0 ]; then kit_skip "check $(basename "$f")" "heavy check: not run without --heavy"; echo "-- ci-local: skipped heavy check $(basename "$f") (run: scripts/ci-local.sh --heavy)"; continue; fi ;; esac
  case $f in *.slow.sh) if [ "$RUN_SLOW" -eq 0 ]; then kit_skip "check $(basename "$f")" "slow check: not run by this invocation"; echo "-- ci-local: skipped slow check $(basename "$f") (not run by this invocation)"; SKIPPED_SLOW="$SKIPPED_SLOW $(basename "$f")"; continue; fi ;; esac
  case $f in *.slow.sh) RAN_SLOW="$RAN_SLOW $(basename "$f")" ;; esac
  step "check $(basename "$f")" bash "$f"
done
if [ -n "$SKIPPED_SLOW" ]; then
  # Say plainly what did NOT run and what would run it, so a green result is not read as "everything passed".
  if grep -rqs 'ci-local' .github/workflows azure-pipelines.yml azure-pipelines .gitlab-ci.yml .circleci Jenkinsfile 2>/dev/null; then HOSTED="a hosted CI workflow in this repository calls scripts/ci-local.sh"
  else HOSTED="no hosted CI workflow in this repository calls scripts/ci-local.sh"; fi
  echo "ci-local: NOT RUN here, $(printf '%s\n' $SKIPPED_SLOW | wc -l | tr -d ' ') slow check(s):$SKIPPED_SLOW" >&2
  echo "          They run on a push of a protected branch, and with scripts/ci-local.sh --with-slow; nothing else runs them ($HOSTED)." >&2
fi

if [ "$FAILED" -gt 0 ]; then echo "ci-local: $FAILED step(s) failed:$FAILS" >&2; exit 1; fi
# A passing --with-slow run (strict mode: the mutation freshness check cannot be skipped by a CI variable) that ran the slow checks records WHICH commit they
# passed on (.claude/.slow-pass). Nothing else writes it: a plain run (a hosted pipeline's call, or CI=1 by hand) runs the slow checks but records nothing, so a hosted
# skip can never become a pass the slow-gate merge option accepts (2.25.2). The merge gate can require it for the PR's head (the slow-gate option).
if [ "$WITH_SLOW" -eq 1 ] && [ -n "$RAN_SLOW" ]; then
  DIRTY=0; [ -n "$(git status --porcelain --untracked-files=normal 2>/dev/null)" ] && DIRTY=1
  mkdir -p .claude
  { echo "version=1"; echo "commit=$(git rev-parse HEAD 2>/dev/null || echo none)"; echo "dirty=$DIRTY"; echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; echo "checks=$(printf '%s' "$RAN_SLOW" | sed 's/^ //')"; } > .claude/.slow-pass
  [ "$DIRTY" -eq 0 ] && echo "ci-local: the slow checks passed on $(git rev-parse --short HEAD 2>/dev/null) (recorded in .claude/.slow-pass)" || echo "ci-local: the slow checks passed, but the working tree has uncommitted changes, so the record does not cover a commit"
fi
echo "ci-local: all steps passed"
exit 0
