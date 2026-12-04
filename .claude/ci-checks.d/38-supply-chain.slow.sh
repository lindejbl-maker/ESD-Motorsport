#!/bin/bash
# Supply-chain checks, ENFORCED locally. Opt-in: install with --with=supply-chain, or copy this file to
# .claude/ci-checks.d/38-supply-chain.slow.sh. Runs in the full local CI, before a push and in hosted CI (it needs the
# network). It FAILS, never skips, when it cannot check. The commit-time half (a note for every NEW dependency) is
# scripts/check-new-dependencies.sh. Here:
#   .claude/supply-chain-command   one line; wins if present (it must exit non-zero on a finding)
#   OSV-Scanner   known vulnerabilities in every lockfile, any ecosystem (npm, pip, go, cargo, ...). Must be installed
#                 (brew install osv-scanner). Tries `osv-scanner scan source --recursive .` and falls back to the older
#                 `osv-scanner --recursive .`; accept a finding in osv-scanner.toml, with a reason.
#   package-lock.json (all native, no extra tool):
#     registry      every `resolved` URL must be on https://registry.npmjs.org/ or a prefix listed in
#                   .claude/allowed-registries (a dependency pulled from a random host or git URL is flagged)
#     integrity     every package must carry an `integrity` hash
#     install scripts  a package that runs install scripts (hasInstallScript) must be listed in .claude/install-scripts.allow
#                   (one package name per line, # comments): it runs code on your machine at `npm install`
#     licences      every package's licence must be allowed by .claude/licence-allow (one SPDX id per line; a package
#                   can also be allowed by name as `pkg:left-pad`). `A OR B` passes if either is allowed, `A AND B`
#                   needs both. A package with no licence is a finding. This file is REQUIRED: you choose what you can ship.
#     signatures    `npm audit signatures` (registry signatures and provenance; needs npm 9.5+ and the network)
#   Python: `pip-licenses --format=json` must be installed for the licence check; other ecosystems: set
#   .claude/supply-chain-command (the licence check is only native for npm).
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "supply-chain: not inside a git repository" >&2; exit 1; }
fail() { echo "supply-chain: $*" >&2; exit 1; }
FAILED=0
run() { echo "supply-chain: $2"; sh -c "$2" || { echo "supply-chain: FAILED: $1" >&2; FAILED=$((FAILED+1)); }; }
bad() { echo "supply-chain: FAILED: $*" >&2; FAILED=$((FAILED+1)); }
if [ -f .claude/supply-chain-command ]; then
  run "supply-chain-command" "$(cat .claude/supply-chain-command)"
else
  command -v osv-scanner >/dev/null 2>&1 || fail "osv-scanner is not installed (brew install osv-scanner), or set .claude/supply-chain-command"
  if osv-scanner scan source --help >/dev/null 2>&1; then run "osv-scanner" "osv-scanner scan source --recursive ."; else run "osv-scanner" "osv-scanner --recursive ."; fi
  # every tracked npm lockfile (a monorepo or a nested package has its own), not only the one in the root
  LOCKS=$({ git ls-files -z -- 'package-lock.json' '*/package-lock.json' 2>/dev/null | tr '\0' '\n'; [ -f package-lock.json ] && echo package-lock.json; } | grep -v '/node_modules/' | sort -u)
  while IFS= read -r PL; do
    [ -n "$PL" ] || continue
    command -v jq >/dev/null 2>&1 || fail "jq is not installed"
    REGS="https://registry.npmjs.org/"
    [ -r .claude/allowed-registries ] && REGS="$REGS
$(sed 's/#.*//; s/[[:space:]]//g' .claude/allowed-registries | grep -v '^$')"
    reg_ok() { # reg_ok <resolved url>: success when it starts with an allowed registry prefix
      local r=$1 p
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        case $r in "$p"*) return 0 ;; esac
      done <<EOR
$REGS
EOR
      return 1
    }
    OFF=$(jq -r '.packages | to_entries[] | select(.key != "") | select(.value.link != true) | select(.value.resolved != null) | "\(.key)\t\(.value.resolved)"' "$PL" | while IFS="	" read -r k r; do
      reg_ok "$r" || printf '%s -> %s\n' "${k#node_modules/}" "$r"
    done)
    [ -z "$OFF" ] || bad "packages resolved from outside the allowed registries (.claude/allowed-registries):
$(printf '%s\n' "$OFF" | sed 's/^/  /')"
    NOINT=$(jq -r '.packages | to_entries[] | select(.key != "") | select(.value.link != true) | select(.value.resolved != null) | select(.value.integrity == null) | .key' "$PL" | sed 's#^node_modules/##')
    [ -z "$NOINT" ] || bad "packages with no integrity hash in $PL:
$(printf '%s\n' "$NOINT" | sed 's/^/  /')"
    INST=$(jq -r '.packages | to_entries[] | select(.key != "") | select(.value.hasInstallScript == true) | .key' "$PL" | sed 's#^.*node_modules/##' | sort -u)
    if [ -n "$INST" ]; then
      ALLOWED=""; [ -r .claude/install-scripts.allow ] && ALLOWED=$(sed 's/#.*//; s/[[:space:]]//g' .claude/install-scripts.allow | grep -v '^$')
      UNLISTED=""; for p in $INST; do printf '%s\n' "$ALLOWED" | grep -Fxq "$p" || UNLISTED="$UNLISTED
  $p"; done
      [ -z "$UNLISTED" ] || bad "packages that run install scripts and are not in .claude/install-scripts.allow:$UNLISTED"
    fi
    if [ -r .claude/licence-allow ]; then
      ALLOWLIC=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' .claude/licence-allow | grep -v '^$')
      lic_ok() { # lic_ok <SPDX expression>: success when the expression is allowed (OR: any; AND: all)
        local alt part l ok
        while IFS= read -r alt; do
          [ -n "$alt" ] || continue
          ok=1
          while IFS= read -r l; do
            l=$(printf '%s' "$l" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
            [ -n "$l" ] || continue
            printf '%s\n' "$ALLOWLIC" | grep -Fxq "$l" || { ok=0; break; }
          done <<EOP
$(printf '%s' "$alt" | awk '{gsub(/ AND /,"\n"); print}')
EOP
          [ "$ok" -eq 1 ] && return 0
        done <<EOA
$(printf '%s' "$1" | tr -d '()' | awk '{gsub(/ OR /,"\n"); print}')
EOA
        return 1
      }
      BADLIC=$(jq -r '.packages | to_entries[] | select(.key != "") | select(.value.link != true) | "\(.key | sub("^.*node_modules/";""))\t\(.value.license // "NONE")"' "$PL" | sort -u | while IFS="	" read -r name lic; do
        printf '%s\n' "$ALLOWLIC" | grep -Fxq "pkg:$name" && continue
        [ "$lic" = NONE ] && { printf '%s: no licence declared\n' "$name"; continue; }
        lic_ok "$lic" || printf '%s: %s\n' "$name" "$lic"; done)
      [ -z "$BADLIC" ] || bad "packages under a licence not in .claude/licence-allow:
$(printf '%s\n' "$BADLIC" | sed 's/^/  /')"
    else
      bad ".claude/licence-allow is missing: list the licences you can ship (one SPDX id per line, for example MIT, ISC, Apache-2.0, BSD-3-Clause)"
    fi
    echo "supply-chain: npm audit signatures ($PL)"; ( cd "$(dirname "$PL")" && npm audit signatures ) || { echo "supply-chain: FAILED: npm audit signatures ($PL)" >&2; FAILED=$((FAILED+1)); }
  done < <(printf '%s\n' "$LOCKS")
  if [ -f requirements.txt ] || [ -f pyproject.toml ]; then
    command -v pip-licenses >/dev/null 2>&1 || fail "a Python project was found but pip-licenses is not installed (pip install pip-licenses), or set .claude/supply-chain-command"
    if [ -r .claude/licence-allow ]; then
      ALLOWLIC=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' .claude/licence-allow | grep -v '^$')
      PYBAD=$(pip-licenses --format=json 2>/dev/null | jq -r '.[] | "\(.Name)\t\(.License)"' | while IFS="	" read -r n l; do printf '%s\n' "$ALLOWLIC" | grep -Fxq "pkg:$n" && continue; printf '%s\n' "$ALLOWLIC" | grep -Fxq "$l" || printf '%s: %s\n' "$n" "$l"; done)
      [ -z "$PYBAD" ] || bad "Python packages under a licence not in .claude/licence-allow:
$(printf '%s\n' "$PYBAD" | sed 's/^/  /')"
    else bad ".claude/licence-allow is missing (see above)"; fi
  fi
fi
[ "$FAILED" -eq 0 ] || exit 1
echo "supply-chain: ok"
exit 0
