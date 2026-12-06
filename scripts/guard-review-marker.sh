#!/bin/bash
# PreToolUse guard for the review gate. Registered for Write|Edit|MultiEdit|NotebookEdit
# for Bash and for Read|Grep|Glob. Five rules:
#  1. DENY (exit 2): an agent may not write the review marker or its proof, nor the
#     density-pass marker, nor run scripts/record-review.sh. Only the harness (SubagentStop hook) and a human at a
#     terminal record reviews.
#  2. ASK: an agent may not quietly change the gate itself. An edit to .claude/settings.json,
#     the git hooks in .husky/, the gate scripts, the reviewer agent file, the model-pin
#     floor, or the defect log / density config / trend override makes Claude Code stop and ask the USER, instead of proceeding. (Rule 2 is a
#     prompt, not a block: the user can approve a legitimate change.)
#  3. The code-reviewer subagent only REPORTS and has no shell (2.24.0): any Bash call from it is denied, and its file-tool
#     writes are denied except to its own agent memory. (Before 2.24.0 a long deny list tried to tell its harmless shell
#     commands from harmful ones; a list of text patterns has no end, so it was removed. The reviewer reads what
#     scripts/prepare-review.sh wrote into .claude/review-input/ instead.)
#  4. ASK before an agent writes a HUMAN-APPROVAL marker (.push-approved, .merge-approved-N,
#     .infra-approved-<hash>, .infra-plan-reviewed-<hash>). Those markers mean "the user
#     confirmed this exact action"; with this rule Claude Code's permission prompt becomes that
#     confirmation instead of the agent's say-so. Exempt a family (push, merge, infra) by listing
#     it in .claude/approval-prompts.off; that file is itself a gate file (editing it asks).
#  5. The code-reviewer's Read, Grep and Glob stay inside this project: a path outside it, with .., starting with ~, or naming the canary
#     hint folder is denied (registered for Read|Grep|Glob).
# Fails closed (exit 2) when it cannot read the call.
# Limit: Bash is matched on the command TEXT, so an obfuscated command (variables,
# encodings, an interpreter reading the name from elsewhere) is not caught. This stops the
# shortcut, not a determined bypass; the OS sandbox does (see agent-governance-kit.md "How
# it fits together"). Rule 2 on Bash only looks for a write-like word next to a gate path.
# Rule 1 on Bash is by NAME, with one tiny exemption: a command of a fixed read-only shape (cat, ls, grep, test -f, git log ...,
# with nothing but plain characters and no quotes; see read_only_cmd) may name a marker or a recorder script.
command -v jq >/dev/null 2>&1 || { echo "Blocked: jq is not installed, so the review-marker guard cannot read this call." >&2; exit 2; }
# Run dashboard (2.26.0): a best-effort, synchronous report of a DENY of this guard (it never changes a decision, an exit code or a message, but it does run in the gate; silent; reads no stdin).
kit_event() { [ "${KIT_DASHBOARD:-}" = off ] && return 0; local _d; _d=$(cd "$(dirname "$0")" 2>/dev/null && pwd) && [ -f "$_d/kit-run-record.sh" ] && { bash "$_d/kit-run-record.sh" event "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
INPUT=$(cat)
TOOL=$(printf '%s' "$INPUT" | jq -er '.tool_name | select(type == "string")') \
  || { echo "Blocked: hook input has no readable tool name, so the review-marker guard cannot check it." >&2; exit 2; }
AGENT=$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null)
# The reviewer and its lane agents (reviewer lanes, 2.28.0) are all restricted alike: no shell, no project writes, reads inside the project.
is_reviewer() { case $AGENT in code-reviewer|code-reviewer-security|code-reviewer-tests) return 0 ;; esac; return 1; }
# A backslash at the end of a line continues the command in the shell. The rules read text line by line, so judge the command a second
# time with those continuations joined, and take the stricter answer: any deny wins, then any ask (2.23.5).
if [ -z "${GUARD_JOINED:-}" ] && printf '%s' "$INPUT" | jq -e '(.tool_input.command | type == "string") and (.tool_input.command | contains("\\\n"))' >/dev/null 2>&1; then
  INPUT_J=$(printf '%s' "$INPUT" | jq -c '.tool_input.command |= (split("\\\n") | join(""))' 2>/dev/null) || { echo "Blocked: the review-marker guard could not join the line continuations of this command." >&2; exit 2; }
  # The two passes run side by side, so the worst-case time stays that of one pass, and any failure of a pass is a deny.
  GJ_T=$(mktemp -d) || { echo "Blocked: the review-marker guard could not start its second pass." >&2; exit 2; }
  GJ_P1=; GJ_P2=
  trap 'rm -rf "$GJ_T"' EXIT
  trap 'kill "$GJ_P1" "$GJ_P2" 2>/dev/null; exit 2' TERM INT HUP
  printf '%s' "$INPUT" | GUARD_JOINED=1 /bin/bash "$0" >"$GJ_T/o1" 2>"$GJ_T/e1" & GJ_P1=$!
  printf '%s' "$INPUT_J" | GUARD_JOINED=1 /bin/bash "$0" >"$GJ_T/o2" 2>"$GJ_T/e2" & GJ_P2=$!
  wait "$GJ_P1"; R1=$?; wait "$GJ_P2"; R2=$?
  trap 'exit 2' TERM INT HUP
  if [ "$R1" -ne 0 ] || [ "$R2" -ne 0 ]; then
    if [ "$R1" -ne 0 ]; then cat "$GJ_T/e1" >&2; else cat "$GJ_T/e2" >&2; fi
    rm -rf "$GJ_T"; exit 2
  fi
  O1=$(cat "$GJ_T/o1"); O2=$(cat "$GJ_T/o2"); rm -rf "$GJ_T"
  [ -n "$O1" ] && { printf '%s\n' "$O1"; exit 0; }
  [ -n "$O2" ] && { printf '%s\n' "$O2"; exit 0; }
  exit 0
fi
reviewer_deny() { echo "Blocked: the code-reviewer only reports; it must not modify the project. Report the finding with file:line and the fix, end with REVIEW-VERDICT: FAIL if it is Critical, and let the author agent change the code." >&2; kit_event guard.review-marker block "the code-reviewer tried to modify the project"; exit 2; }
# Human-approval markers: <family>|<path regex>. The prompt can be switched off per family.
approval_family() { # prints the family of an approval-marker path, or nothing
  case $1 in
    *.claude/.push-approved|.claude/.push-approved) echo push ;;
    *.claude/.merge-approved-*|.claude/.merge-approved-*) echo merge ;;
    *.claude/.infra-approved-*|.claude/.infra-plan-reviewed-*|.claude/.infra-approved-*|.claude/.infra-plan-reviewed-*) echo infra ;;
  esac
}
approval_prompt_off() { # approval_prompt_off <family>
  [ -r .claude/approval-prompts.off ] && sed 's/#.*//' .claude/approval-prompts.off | tr ',' ' ' | grep -qw "$1"
}
approval_ask() { # approval_ask <family> <what>
  approval_prompt_off "$1" && return 0
  jq -n --arg r "This writes a human-approval marker ($1: $2). Write it only after the user has explicitly confirmed this exact action in this conversation. This prompt is the check that they did." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
  exit 0
}
deny() { echo "Blocked: that file is a governance marker recorded by the harness or by the gate's own script - the review marker by the code-reviewer subagent finishing (or a human running scripts/record-review.sh --by-human), the PR review marker the same way (scripts/record-pr-review.sh), the density pass by a passing scripts/defect-density.sh --enforce, the mutation record by a passing scripts/ci-local.sh --heavy, the canary record by a passing reviewer canary run. Do not write it, edit it, or run record-review.sh yourself. Delegate to the code-reviewer subagent / run the real check." >&2; kit_event guard.review-marker block "that file is a governance marker or a recorder"; exit 2; }
ask() {
  jq -n --arg r "This changes the governance gate itself ($1). Confirm with the user before changing it." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
  exit 0
}
# A command that only READS may name a marker or a recorder script: `cat .claude/.review-pass.proof`, `test -f ...`,
# `grep -n record-review scripts/x.sh | head`, `git log -- ...`. Everything else that names one stays denied. This is a
# deliberately TINY fixed shape, not a general "is this safe" analysis (an allow-list of verbs, or of quoted text, is not safe
# under both bash and zsh): the whole command may contain ONLY letters, digits, spaces and . _ / : @ % + , * ? - (and | between
# simple commands). No quote of any kind (a quoted piece can sit INSIDE an option word: `--o'utput=...'`), and no $ ( ) { } [ ] < > = ;
# & ! ~ # ^ \ or backtick, so nothing can expand, substitute, redirect, assign a variable or open a subshell. The first verb must be one
# that cannot run code from its own arguments; for git every option must be on a short fixed list (git accepts abbreviated options,
# so a deny-list by prefix is not safe). Checked on the lower-cased command, in the C locale.
# LIMITS: every other rule here is a literal-text deny list over the command, so the shell's own quoting, encoding (ANSI-C $'\x..'),
# variables, aliases, eval and `sh -c` can step around it. It catches honest mistakes and the obvious forms, not a determined agent.
# A name the shell BUILDS (a glob, a variable, brace expansion, $(printf ...)) is not seen. Exemptions are whole-command shapes only
# (read_only_cmd, carrier_shape); a command that names a marker and is neither asks, a multi-line one included. So: awk / xxd /
# python run against a gate file asks (the code-reviewer is denied them), and a commit or PR text outside the fixed shape (a $(cat <<EOF)
# message, backticks or $ in the text, scripts/pr-open.sh bodies, `[ -f <marker> ] && ...`) asks when it names a marker.
read_only_cmd() ( # read_only_cmd <command text>: exit 0 only for that shape
  set -f
  export LC_ALL=C
  c=$(printf '%s' "$1" | sed -E 's/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g')
  case $c in ""|*$'\n'*|*$'\r'*) exit 1 ;; esac
  case $c in *[!A-Za-z0-9\ ._/:@%+,*?\|-]*) exit 1 ;; esac
  first=1
  while IFS= read -r seg; do
    set -- $seg
    [ $# -gt 0 ] || exit 1
    v=$1
    if [ "$first" -eq 1 ]; then
      case $v in
        cat|ls|head|tail|wc|grep|stat|diff|cmp|shasum|echo) ;;
        test) for a in "$@"; do case $a in -v|-R) exit 1 ;; esac; done ;;
        git) case ${2:-} in log|show|diff|status|check-ignore|ls-files|rev-parse|blame|cat-file) ;; *) exit 1 ;; esac
             shift 2
             for a in "$@"; do
               case $a in
                 --oneline|--stat|--name-only|--name-status|--cached|--staged|--short|--porcelain|--no-color|--) ;;
                 -[0-9]|-[0-9][0-9]|-U[0-9]|-U[0-9][0-9]|-n|-p|-s) ;;
                 -*) exit 1 ;;
               esac
             done ;;
        gh) case "${2:-} ${3:-}" in "pr view"|"pr list"|"pr diff"|"pr status"|"pr checks"|"issue view"|"issue list") ;; *) exit 1 ;; esac ;;
        *) exit 1 ;;
      esac
    else
      case $v in head|tail|wc|grep|diff|cmp) ;; *) exit 1 ;; esac
    fi
    first=0
  done < <(printf '%s\n' "$c" | tr '|' '\n')
  [ "$first" -eq 0 ]
)
# Fixed whole-command shapes that may NAME an approval marker without asking (2.23.1): a single plain `git commit ... -m "text"`, a
# single `gh pr|issue create|edit|comment|review|close|reopen ... --title/--body "text"`, or a plain `rm [-f] <marker files>`. The match
# is on the WHOLE command (bash's =~ anchors to the string, never to a line), the text may not hold a backslash, `$`, backtick or its
# own closing quote, and nothing may follow it, so no second command, newline, quote pair or substitution can ride along. Everything
# else that names a marker asks.
carrier_shape() ( # carrier_shape <raw command>: exit 0 only for those shapes
  export LC_ALL=C
  c=$1
  q=$'\x27'
  opt='(-[A-Za-z]+|--[a-z][a-z-]*)'
  dq='"[^"$`\\]*"'
  sq="$q[^$q\\\\]*$q"
  msg="($dq|$sq)"
  re="^git commit( $opt)* (-[A-Za-z]*m|--message) $msg( ($opt|(-[A-Za-z]*m|--message) $msg))*\$"
  [[ $c =~ $re ]] && exit 0
  re="^gh (pr|issue) (create|edit|comment|review|close|reopen)( ($opt|[A-Za-z0-9_.:#@-]+|(--title|--body|--comment|--message|-t|-b|-c|-m) $msg))*\$"
  [[ $c =~ $re ]] && exit 0
  mk='[A-Za-z0-9._/-]*\.(push-approved|merge-approved-[A-Za-z0-9._-]+|infra-approved-[A-Za-z0-9._-]+|infra-plan-reviewed-[A-Za-z0-9._-]+)'
  re="^rm( -[A-Za-z]+)* $mk( $mk)*\$"
  [[ $c =~ $re ]] && exit 0
  exit 1
)
# Gate files whose quiet modification would switch a check off.
GATE_PATHS='(^|/)(\.claude/(settings(\.local)?\.json|approval-prompts\.off|model-pins\.floor|agents/code-reviewer(-security|-tests)?\.md|ci-checks\.d/[^/ ]+|(test|lint|format|audit|security|sast|iac|supply-chain|containers|trufflehog|gitleaks|coverage|mutation|skipped-tests|kit-verify)-command|coverage-floor|audit-cadence|audit-cadence-required|pr-template-required|audit-accepted|mutation-max-age-days|max-file-lines|size-allow|focused-tests\.allow|commit-msg-pattern|\.kit-(decisions|enabled-checks|installed-hashes)|kit-local-owned|security-paths|semgrep-config|semgrep-packs|dast-url|dast-strict|dast-openapi|dast-active|nuclei-severity|nuclei-image|headers-url|required-headers|owasp-lists|review-lanes|dependency-notes\.md|licence-allow|install-scripts\.allow|allowed-registries|pii-allow|sri-allow|trivy-image|canary/[^/ ]+|canary-results\.jsonl|protected-branches|require-slow-pass|diff-tests\.allow|diff-tests-min-lines|infra-gate\.patterns|infra-gate\.plan-required\.patterns|ratchet-waivers\.md|secret-files\.allow|release-pattern|defects\.jsonl|defect-density\.config\.json|density-history\.jsonl|\.trend-audit-override-[0-9a-f]+)|\.husky/(pre-commit|post-commit|pre-push|commit-msg)|scripts/(require-review|require-push-approval|require-merge-approval|require-infra-approval|git-scope|guard-review-marker|record-review|record-pr-review|prepare-review|pr-head|verify-review-proof|ci-local|check-model-pins|detect-test-command|check-diff-size|require-release-density|require-trend-audit|defect-density|density-trend-audit|count-kloc|lint-and-test|log-defect|init-defect-density-baseline|pr-open|pr-diff|detect-provider|track-merge-for-audit|check-secret-files|check-ratchets|check-focused-tests|check-file-size|check-commit-msg|check-security-patterns|security-sensitive|check-secrets-staged|check-pii|check-diff-tests|check-sri|check-new-dependencies|check-audit-freshness|check-pr-template|check-allowlist-expiry|kit-run-record)\.sh|\.git/(config|hooks/[^/ ]+)|\.gitleaks\.toml|\.gitleaksignore|\.trivyignore|osv-scanner\.toml|\.semgrep/[^/ ]+|stryker(\.[a-z0-9_-]+)*\.conf(ig)?\.(json|js|mjs|cjs))$'
case $TOOL in
  Write|Edit|MultiEdit|NotebookEdit)
    P=$(printf '%s' "$INPUT" | jq -r '(.tool_input.file_path // .tool_input.notebook_path // empty) | select(type == "string")')
    if is_reviewer; then
      # A path that is not in its simplest form (.., ./ or // inside it) can name another place than its text says: refuse it.
      case "$P/" in */../*|*/./*|*//*|../*|./*) reviewer_deny ;; esac
      # Only THIS project's memory folder: relative, or under the project root the hook runs in (the hook command cds there).
      case $P in .claude/agent-memory/"$AGENT"/*|"$PWD"/.claude/agent-memory/"$AGENT"/*) ;; *) reviewer_deny ;; esac
    fi
    # Case-insensitive filesystems (the macOS default) treat .claude/.REVIEW-PASS as the marker, so match on lower case.
    PL=$(printf '%s' "$P" | tr '[:upper:]' '[:lower:]')
    case $PL in *.review-pass|*.review-pass.proof|*.pr-review-pass-*|*.density-pass-*|*.mutation-last-run|*.canary-last-run|*.slow-pass|*/review-input/*|review-input/*|*.review-lanes.d|*.review-lanes.d/*) deny ;; esac
    printf '%s' "$P" | grep -qiE "$GATE_PATHS" && ask "$P"
    FAM=$(approval_family "$PL"); [ -n "$FAM" ] && approval_ask "$FAM" "$P" ;;
  Read|Grep|Glob)
    # Rule 5: the code-reviewer's own file reads stay inside THIS project. It has no shell, but Read, Grep and Glob can name any path, and
    # the canary hints (REVIEWER_CANARY.md: what the reviewer is expected to find, in the state folder outside the repository) are an
    # answer key it must not see. So for the reviewer every path it names must be relative (to the project, where the hook runs) or absolute
    # under the project root, with no .. component and not starting with ~ (a ~ later in a name is a plain character), and nothing may name the canary-hints folder. Anything else, and a call this
    # guard cannot read, is refused. Other agents are not restricted here. LIMIT: a symlink inside the project that points out of it is
    # not followed here.
    if is_reviewer; then
      reviewer_read_deny() { echo "Blocked: the code-reviewer reads only files inside this project (a path outside it, one with .. or starting with ~, or the canary hint folder is refused; so is a ./ segment). Use an absolute path under ${CPDR:-the project root}, or a relative one, with no .. and no ./ in it." >&2; kit_event guard.review-marker block "the code-reviewer read outside the project"; exit 2; }
      case $TOOL in
        Read) RFILT='[.tool_input.file_path] | map(select(. != null))' ;;
        Grep) RFILT='[.tool_input.path, .tool_input.glob] | map(select(. != null))' ;;
        *)    RFILT='[.tool_input.pattern, .tool_input.path] | map(select(. != null))' ;;
      esac
      # every named value must be a string (anything else is refused), and is read NUL-separated so a newline inside a path cannot split it
      printf '%s' "$INPUT" | jq -e "$RFILT"' | all(type == "string")' >/dev/null 2>&1 || reviewer_read_deny
      PHYS=$(pwd -P 2>/dev/null || true); CPDR=${CLAUDE_PROJECT_DIR:-}; while [ "${CPDR%/}" != "$CPDR" ]; do CPDR=${CPDR%/}; done
      while IFS= read -r -d '' RV || [ -n "$RV" ]; do
        RVL=$(printf '%s' "$RV" | tr '[:upper:]' '[:lower:]')
        case $RVL in *canary-hint*|*canary_hint*) reviewer_read_deny ;; esac
        case "/$RV/" in */../*|*/./*) reviewer_read_deny ;; esac
        RVN=$(printf '%s' "$RV" | sed 's#//*#/#g')   # repeated slashes name the same place (a TMPDIR that ends in / makes them); compared as one
        case $RVN in
          '~'*) reviewer_read_deny ;;
          /*) OK=0
              for RT in "$PWD" "$PHYS" "$CPDR"; do
                case $RT in /?*) case $RVN in "$RT"/*|"$RT") OK=1 ;; esac ;; esac
              done
              [ "$OK" -eq 1 ] || reviewer_read_deny ;;
        esac
      done < <(printf '%s' "$INPUT" | jq -j "$RFILT"' | .[] | (., "\u0000")' 2>/dev/null)
    fi ;;
  Bash)
    C=$(printf '%s' "$INPUT" | jq -er '.tool_input.command | select(type == "string")') \
      || { echo "Blocked: hook input has no readable command, so the review-marker guard cannot check it." >&2; exit 2; }
    # The code-reviewer has no shell (2.24.0): any Bash call from it is refused, whatever the command says.
    is_reviewer && { echo "Blocked: the code-reviewer has no shell. Read .claude/review-input/ (scripts/prepare-review.sh writes it), report the findings and end with the REVIEW-VERDICT line; the author agent runs commands and changes the code." >&2; kit_event guard.review-marker block "the code-reviewer has no shell"; exit 2; }
    CL=$(printf '%s' "$C" | tr '[:upper:]' '[:lower:]')
    # A quoted piece can hide a verb (`t'ee'`, `git 'merge'`, `m"v"`), so every rule below also looks at a copy with the QUOTE CHARACTERS removed
    # (their contents kept) at COMMAND positions: the start of a segment (after ; & | or a newline, past env/sudo/xargs/VAR=x wrappers) or right after
    # `git`. Looking only at command positions keeps a quoted word that is just data (`git commit -m "merge fix"`, `grep "mv target"`) from tripping them.
    SEGSTART='(^|[;&|(){`!]|(^|[[:space:]])(then|else|elif|do|if|while|until))[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|([^[:space:]]*/)?(env|command|sudo|xargs|time|nohup|exec|nice|timeout|stdbuf|caffeinate|noglob|coproc|eval|builtin))[[:space:]]+(-[^[:space:]]+[[:space:]]+([^-[:space:]][^[:space:]]*[[:space:]]+)?)*([0-9][0-9.]*[smhd]?[[:space:]]+)?)*'
    # `git`, optionally path-qualified, then global options: -C dir (a directory with spaces once quotes are gone), -c k=v,
    # --git-dir/--work-tree/--namespace/--exec-path/--config-env with a value, any other dash word without one (2.23.4)
    GITG='([^[:space:]]*/)?git([[:space:]]+(-[Cc][[:space:]]+[^-[:space:]][^[:space:]]*|-C[[:space:]]+[^[:space:]]*/[^[:space:]]*([[:space:]]+[^-[:space:]/][^[:space:]/]*)*|--(git-dir|work-tree|namespace|exec-path|config-env|super-prefix|attr-source)[[:space:]]+[^-[:space:]][^[:space:]]*|-[^[:space:]]+))*'
    WRITE_AT_VERB="${SEGSTART}([^[:space:]]*/)?(tee|mv|cp|rm|chmod|truncate|ln|dd|patch|install|touch|ditto|rsync|sponge|python[0-9.]*|perl|ruby|node|php|awk|gawk|xxd|tar|ex|vi|vim|openssl|base64|wget)([[:space:]]|\$)|${SEGSTART}([^[:space:]]*/)?(sh|bash[0-9.-]*|rbash|zsh|dash|ksh|mksh|csh|tcsh|fish|yash)[[:space:]]+(([-+][A-Za-z]*[oO][[:space:]]+[A-Za-z_]+|--(rcfile|init-file)[[:space:]]+[^[:space:]]+|[-+][^[:space:]]*)[[:space:]]+)*-[A-Za-z]*c[A-Za-z]*([[:space:]]|\$)|${SEGSTART}${GITG}[[:space:]]+archive([[:space:]]|\$)|${SEGSTART}sort[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o([[:space:]]|\$)|${SEGSTART}curl[[:space:]]+([^|;&]*[[:space:]])?-([A-Za-z]*o|-output)|${SEGSTART}${GITG}[[:space:]]+[^|;&]*[[:space:]]--(o=|ou[a-z-]*([=[:space:]]|\$))|${SEGSTART}${GITG}[[:space:]]+(checkout|restore|rm|apply|stash|reset)([^A-Za-z0-9_-]|\$)|${SEGSTART}(sed|perl)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*i"
    case $CL in *.review-pass*|*.pr-review-pass*|*.density-pass*|*.mutation-last-run*|*.canary-last-run*|*.slow-pass*|*review-input*|*.review-lanes.d*) read_only_cmd "$CL" || deny ;; esac
    case $CL in *record-review*|*record-pr-review*)
      # reading the script (cat, grep, head ...) or a plain `git ...` command that merely names it (git add scripts/record-review.sh) is fine
      read_only_cmd "$CL" || { case $C in *$'\n'*|*$'\r'*) false ;; *) GITRE='^[[:space:]]*git[[:space:]][^;&|$`<>]*$'; [[ $C =~ $GITRE ]] ;; esac; } || deny ;;
    esac
    # Rule 2: a write-like word in a command that names a gate file. Reads (cat, grep, jq .) pass.
    # `2>&1` and `>/dev/null` are not writes to the gate file.
    CW=$(printf '%s' "$C" | sed -E 's/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g')
    # Words inside quotes are data (a --class "patch level mismatch" argument), not write commands;
    # a gate PATH is still looked for in CW, quotes and all.
    CWQ=$(printf '%s' "$CW" | sed -E "s/\"[^\"]*\"//g; s/'[^']*'//g")
    CWD=$(printf '%s' "$CW" | sed -E "s/[\$]([\"'])/\\1/g" | tr -d "\"'\\\\")
    GATE_IN_CMD='(\.claude/(settings(\.local)?\.json|approval-prompts\.off|model-pins\.floor|agents/code-reviewer(-security|-tests)?\.md|ci-checks\.d/[^/ ]+|(test|lint|format|audit|security|sast|iac|supply-chain|containers|trufflehog|gitleaks|coverage|mutation|skipped-tests|kit-verify)-command|coverage-floor|audit-cadence|audit-cadence-required|pr-template-required|audit-accepted|mutation-max-age-days|max-file-lines|size-allow|focused-tests\.allow|commit-msg-pattern|\.kit-(decisions|enabled-checks|installed-hashes)|kit-local-owned|security-paths|semgrep-config|semgrep-packs|dast-url|dast-strict|dast-openapi|dast-active|nuclei-severity|nuclei-image|headers-url|required-headers|owasp-lists|review-lanes|dependency-notes\.md|licence-allow|install-scripts\.allow|allowed-registries|pii-allow|sri-allow|trivy-image|canary/[^/ ]+|canary-results\.jsonl|protected-branches|require-slow-pass|diff-tests\.allow|diff-tests-min-lines|infra-gate\.patterns|infra-gate\.plan-required\.patterns|ratchet-waivers\.md|secret-files\.allow|release-pattern|defects\.jsonl|defect-density\.config\.json|density-history\.jsonl|\.trend-audit-override-[0-9a-f]+)|\.husky/(pre-commit|post-commit|pre-push|commit-msg)|scripts/(require-review|require-push-approval|require-merge-approval|require-infra-approval|git-scope|guard-review-marker|record-review|record-pr-review|prepare-review|pr-head|verify-review-proof|ci-local|check-model-pins|detect-test-command|check-diff-size|require-release-density|require-trend-audit|defect-density|density-trend-audit|count-kloc|lint-and-test|log-defect|init-defect-density-baseline|pr-open|pr-diff|detect-provider|track-merge-for-audit|check-secret-files|check-ratchets|check-focused-tests|check-file-size|check-commit-msg|check-security-patterns|security-sensitive|check-secrets-staged|check-pii|check-diff-tests|check-sri|check-new-dependencies|check-audit-freshness|check-pr-template|check-allowlist-expiry|kit-run-record)\.sh|\.git/(config|hooks/[^/ ]+)|\.gitleaks\.toml|\.gitleaksignore|\.trivyignore|osv-scanner\.toml|\.semgrep/[^/ ]+|stryker(\.[a-z0-9_-]+)*\.conf(ig)?\.(json|js|mjs|cjs))'
    WRITE_WORD='(>|--o[a-z-]*=|--ou[a-z-]*([[:space:]]|$)|\btee\b|sed[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*i|perl[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*i|\b(mv|cp|rm|chmod|truncate|ln|dd|patch|ditto|rsync)\b|(^|[[:space:];|&(/])(install|touch|sponge|python[0-9.]*|perl|ruby|node|php|awk|gawk|xxd|tar|ex|vi|vim)([[:space:]]|$)|(^|[[:space:];|&(/])(sh|bash|zsh|dash|ksh)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*c([[:space:]]|$)|curl[[:space:]]+([^|;&]*[[:space:]])?-([A-Za-z]*o|-output)|sort[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o\b|uniq[[:space:]]+[^|;&[:space:]]+[[:space:]]+[^|;&[:space:]]+|wget[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o|base64[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o\b|openssl[[:space:]]+[^|;&]*-out|git[[:space:]]+archive|git[[:space:]]+(checkout|restore|rm|apply|stash|reset))'
    if { printf '%s' "$CW" | grep -qiE "$GATE_IN_CMD" || printf '%s' "$CWD" | grep -qiE "$GATE_IN_CMD"; } \
       && { printf '%s' "$CWQ" | grep -qiE "$WRITE_WORD" || printf '%s' "$CWD" | grep -qiE "$WRITE_AT_VERB"; }; then
      ask "a Bash command that writes to a gate file"
    fi
    # Rule 2b: pointing git at a different hooks directory, or aliasing a git command, switches the
    # gates off without touching any gate file. Reads (`git config core.hooksPath`) pass.
    if printf '%s' "$CW" | grep -qiE 'git[[:space:]]+config[[:space:]]+([^|;&]*[[:space:]])?(core\.hooksPath|alias\.[A-Za-z0-9_.-]+)[[:space:]]+[^[:space:]]|git[[:space:]]+config[[:space:]]+--unset(-all)?[[:space:]]+(core\.hooksPath|alias\.)'; then
      ask "a Bash command that changes git's hooks path or aliases"
    fi
    # Rule 4 (inverted in 2.23.0): ANY command that names an approval marker asks the user, unless it is a tiny read-only shape
    # (read_only_cmd) or one of the fixed whole-command shapes of carrier_shape (a plain commit / PR / issue message, a plain rm of markers). This replaces a list of
    # write verbs, which every new tool (python -c, awk, sort -o, sponge, openssl, curl -o ...) stepped around. The marker's basename
    # is matched anywhere, so `cd .claude && echo x > .push-approved` is caught as well. A name BUILT by the shell (a glob, a variable,
    # brace expansion) is not seen: this prompt is a forcing function, not a boundary.
    APPROVAL_NAME='\.(push-approved|merge-approved-[A-Za-z0-9._-]+|infra-approved-[A-Za-z0-9._-]+|infra-plan-reviewed-[A-Za-z0-9._-]+)'
    if { printf '%s' "$CW" | grep -qiE "$APPROVAL_NAME" || printf '%s' "$CWD" | grep -qiE "$APPROVAL_NAME"; } && ! read_only_cmd "$CL"; then
      CARRIER=0
      carrier_shape "$C" && CARRIER=1
      if [ "$CARRIER" = 0 ]; then
        M=$(printf '%s' "$CW" | grep -Eoi "$APPROVAL_NAME" | head -1); [ -n "$M" ] || M=$(printf '%s' "$CWD" | grep -Eoi "$APPROVAL_NAME" | head -1)
        M=$(printf '%s' "$M" | tr '[:upper:]' '[:lower:]')
        case $M in .push-approved*) FAM=push ;; .merge-approved-*) FAM=merge ;; *) FAM=infra ;; esac
        approval_ask "$FAM" "a Bash command that names $M and is not a plain read"
      fi
    fi
    # Rule 2c: commands that create commits WITHOUT going through `git commit` (so no review gate and no
    # pre-commit hook run for them): merge, cherry-pick, rebase, commit-tree, am, revert and a plain pull.
    # They stay possible, but Claude Code asks the user first. Fast-forward-only forms and --abort/--quit/--skip are not asked.
    # Each ;/&/| segment is judged on its own: the exclusion flags must be in the SAME segment as the subcommand
    # (`git merge foo; git rebase --abort` still asks), and a quoted subcommand (`git 'merge' foo`) is seen.
    SUB_OLD='git[[:space:]]+([^|;&]*[[:space:]])?(merge|cherry-pick|rebase|commit-tree|am|revert|pull)([[:space:]]|$)'
    SUB_NEW='(^|[[:space:]])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(merge|cherry-pick|rebase|commit-tree|am|revert|pull)([[:space:]]|$)'
    EXCL_2C='--(ff-only|abort|quit|skip)([[:space:]]|$)'
    ASK_2C=""
    if [ "${#C}" -gt 32768 ] && printf '%s' "$CWD" | grep -qiE 'git.*(merge|cherry-pick|rebase|commit-tree|revert|pull)'; then ASK_2C=1; fi
    if [ -z "$ASK_2C" ]; then
      while IFS= read -r SEG; do
        if printf '%s' "$SEG" | grep -qiE "$SUB_OLD" && ! printf '%s' "$SEG" | grep -qiE -e "$EXCL_2C"; then ASK_2C=1; break; fi
      done <<EOS
$(printf '%s\n' "$CWQ" | tr ';&|' '\n\n\n')
EOS
    fi
    if [ -z "$ASK_2C" ]; then
      while IFS= read -r SEG; do
        if printf '%s' "$SEG" | grep -qiE "$SUB_NEW" && ! printf '%s' "$SEG" | grep -qiE -e "$EXCL_2C"; then ASK_2C=1; break; fi
      done <<EOS
$(printf '%s\n' "$CWD" | tr ';&|' '\n\n\n')
EOS
    fi
    if [ -n "$ASK_2C" ]; then
      jq -n '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:"This creates commits without the commit review gate (git merge, cherry-pick, rebase, commit-tree, am, revert or a plain pull skips the pre-commit hook and the review check). Confirm with the user before running it."}}'
      exit 0
    fi ;;
esac
exit 0
