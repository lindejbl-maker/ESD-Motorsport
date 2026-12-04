#!/bin/bash
# Mutation testing, ENFORCED locally: does the test suite actually notice broken code?
# REQUIRED on every codebase (2.25.0): the installer turns it on in every install (as 45-mutation.heavy.sh with its companion
# 46-mutation-fresh.slow.sh). The only way out is a recorded reason: install-agent-governance-kit.sh --decline=mutation --reason="why".
# A *.heavy.sh check re-runs the whole suite once per mutant (minutes to hours), so it NEVER
# runs on commit or push. It runs only on `scripts/ci-local.sh --heavy`: by hand, from a local
# cron/launchd job, before a release, or from a hosted pipeline's scheduled job. A passing run is
# recorded in .claude/.mutation-last-run; the fast companion 46-mutation-fresh.slow.sh fails the
# pre-push hook when that record is missing or older than 7 days (so "we run it weekly" is checked,
# not hoped for).
# It FAILS, never skips, when it cannot enforce a floor:
#   .claude/mutation-command   one line (any tool: mutmut, cargo-mutants, ...); must exit non-zero
#                              when the mutation score is below your floor. Wins if present.
#   otherwise Stryker (JavaScript/TypeScript only): a stryker.conf.{json,js,mjs,cjs} (or a
#   "stryker" key in package.json) that sets thresholds.break to a NUMBER. Stryker's default is
#   null, which never fails a run. Set break at the score you measure today, raise it over time,
#   never lower it without a written reason (MUTATION_TESTING.md).
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "mutation: not inside a git repository" >&2; exit 1; }
fail() { rm -f .claude/.mutation-last-run; echo "mutation: $*" >&2; exit 1; }
record() { mkdir -p .claude; printf 'epoch=%s\ndate=%s\ncommit=%s\n' "$(date +%s)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(git rev-parse --short HEAD 2>/dev/null || echo none)" > .claude/.mutation-last-run; }
if [ -f .claude/mutation-command ]; then
  CMD=$(cat .claude/mutation-command); echo "mutation: $CMD"
  # A command that can never fail enforces nothing: refuse the obvious ones, judged on the whole command and on its last non-comment line
  # (a mistake guard, not a defence against someone who means to cheat). It runs under pipefail, so `tool | tee log` still fails when the tool does.
  noop() {
    case $1 in ""|true|:|"exit 0"|exit|/bin/true|/usr/bin/true) return 0 ;; esac
    case $1 in *"|| true"|*"||true"|*"; true"|*";true"|*"|| :"|*"||:"|*"; :"|*";:"|*"|| exit 0"|*"; exit 0"|*";exit 0"|*"|| /bin/true"|*"|| /usr/bin/true"|*"; /bin/true"|*";/bin/true"|*"; /usr/bin/true"|*";/usr/bin/true"|*"; wait"|*";wait"|*"|| wait"|*"||wait"|*"|| echo "*|*"||echo "*) return 0 ;; esac   # a bare `wait` exits 0
    case $1 in *"&&") ;; *"&") return 0 ;; esac   # `tool &` runs it in the background and exits 0
    case $1 in *"&& wait"|*"&&wait") ;; *"& wait"|*"&wait") return 0 ;; esac   # `tool & wait` exits 0; `tool && wait` exits with tool's status
    case $1 in echo\ *) case $1 in *"&"*|*";"*|*"|"*) return 1 ;; *) return 0 ;; esac ;; esac
    return 1
  }
  # strip_comments: cut each line at a # that starts a comment (at the start of the line or after whitespace, outside quotes); a # inside quotes stays
  strip_comments() { awk '{ s = ""; q = ""; n = length($0); for (i = 1; i <= n; i++) { c = substr($0, i, 1); if (c == "\\" && q != "\047" && i < n) { s = s c substr($0, i + 1, 1); i++; continue } if (q == "") { if (c == "\"" || c == "\047") q = c; else if (c == "#" && (i == 1 || substr($0, i - 1, 1) == " " || substr($0, i - 1, 1) == "\t")) break } else if (c == q) q = ""; s = s c } print s }'; }
  CMDX=$(printf '%s' "$CMD" | strip_comments | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//; s/[ ;]*$//; s/^(\([^()]*\))$/\1/; s/[ ;]*$//; s/^ //; s/ $//')
  CMDL=$(printf '%s\n' "$CMD" | strip_comments | awk 'NF{l=$0} END{print l}' | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//; s/[ ;]*$//; s/^(\([^()]*\))$/\1/; s/[ ;]*$//; s/^ //; s/ $//')
  if noop "$CMDX" || noop "$CMDL"; then fail ".claude/mutation-command ('$CMDX') can never fail, so it enforces nothing: it must run a mutation tool and exit non-zero below the floor"; fi
  bash -o pipefail -c "$CMD" || fail "the mutation command failed (score below the floor, or the tool errored)"
  record; echo "mutation: passed, recorded"; exit 0
fi
CONF=""
for c in stryker.conf.json stryker.conf.js stryker.conf.mjs stryker.conf.cjs stryker.config.json stryker.config.js stryker.config.mjs stryker.config.cjs; do [ -f "$c" ] && { CONF=$c; break; }; done
if [ -z "$CONF" ] && [ -f package.json ] && jq -e '.stryker' package.json >/dev/null 2>&1; then CONF=package.json; fi
if [ -z "$CONF" ]; then
  STACK=""
  [ -f package.json ] && STACK="$STACK JavaScript/TypeScript"
  { [ -f pyproject.toml ] || [ -f setup.py ] || [ -f requirements.txt ] || [ -f Pipfile ]; } && STACK="$STACK Python"
  [ -f go.mod ] && STACK="$STACK Go"
  [ -f Cargo.toml ] && STACK="$STACK Rust"
  { [ -f pom.xml ] || [ -f build.gradle ] || [ -f build.gradle.kts ]; } && STACK="$STACK Java/Kotlin"
  { compgen -G '*.csproj' >/dev/null || compgen -G '*.sln' >/dev/null; } && STACK="$STACK .NET"
  fail "mutation testing is REQUIRED and nothing is configured. Stack detected:${STACK:- none known}. Stryker covers JavaScript/TypeScript only (add MUTATION_TESTING.md's stryker.conf.json and set thresholds.break). Any other stack: write .claude/mutation-command, one line that runs your mutation tool and exits non-zero below your floor (MUTATION_TESTING.md has a recipe per stack). To opt out for a stated reason: install-agent-governance-kit.sh --decline=mutation --reason=\"why\""
fi
case $CONF in
  *.json) if [ "$CONF" = package.json ]; then BRK=$(jq -r '.stryker.thresholds.break // empty' "$CONF"); else BRK=$(jq -r '.thresholds.break // empty' "$CONF"); fi ;;
  *) BRK=$(grep -Eo 'break[[:space:]]*:[[:space:]]*[0-9]+' "$CONF" | head -1 | grep -Eo '[0-9]+') ;;
esac
printf '%s' "${BRK:-}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || fail "$CONF does not set thresholds.break to a number, so a run can never fail (Stryker's default is null). Set it at the score you measure today"
echo "mutation: npx stryker run (break at $BRK)"
npx stryker run || fail "Stryker failed (a mutation score below $BRK, or the run errored)"
record; echo "mutation: passed, recorded"
