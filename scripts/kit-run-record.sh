#!/bin/bash
# Run recorder for the Kit's local run dashboard (2.26.0). It keeps a short LOCAL history of what the Kit's functions did (each ci-local step,
# each gate or guard decision, ...) in .claude/dashboard/, so scripts/kit-dashboard.sh can show the latest run next to the one before.
#   scripts/kit-run-record.sh record <fn> <status> <exit> <seconds> [<output-file>]   a run with output captured in a file
#   scripts/kit-run-record.sh event  <fn> <status> [<summary text...>]                a point event (a block, a verdict); no output file
# Every record has the key "kind": "run" for record, "event" for event; the page branches on it. <fn> is "<group>.<slug>" (lowercase letters, then a dot, then [a-z0-9-]); <status> is pass|fail|skip|block|allow|info|warn.
# It is a REPORT, not evidence: no gate reads what it writes. It is best-effort and synchronous: it never changes a decision, an exit code or a message
# (it ALWAYS exits 0, prints nothing, never reads stdin), but it does run inside the gate, so it is quick (a few git calls, no network, no lock).
# It records nothing when jq is missing, when KIT_DASHBOARD=off, when the name is not valid or when anything goes wrong.
# Everything is encoded with jq (--arg), never spliced into text. Control characters and anything past the caps are removed: summary 200 characters,
# stored output the last 80 lines and at most 4000 bytes, branch 120 characters. The output of a SENSITIVE function (a scanner that may print a
# secret, a personal-data match, a security finding) is never stored: only its status, exit code, line count and digest are. So is the output of a project
# check (ci.check-*) that has no row in scripts/kit-capabilities.tsv; a row with sensitive=0 opts a check in. Writes go only to
# <repository root>/.claude/dashboard/ (git-ignored by its own .gitignore); runs.jsonl is trimmed to the last 3000 lines when it passes 5000.
kit_record_main() {
  [ "${KIT_DASHBOARD:-}" = off ] && return 0
  command -v jq >/dev/null 2>&1 || return 0
  local mode=${1:-} fn=${2:-} status=${3:-} ex=0 secs=0 src="" summary=""
  case $mode in
    record) ex=${4:-}; secs=${5:-}; src=${6:-}
            case $ex in ''|*[!0-9]*) return 0 ;; esac
            case $secs in ''|*[!0-9]*) return 0 ;; esac
            [ "${#ex}" -le 3 ] && [ "${#secs}" -le 7 ] || return 0 ;;
    event)  shift 3 2>/dev/null || shift $#; summary="$*" ;;
    *) return 0 ;;
  esac
  local re='^[a-z]+\.[a-z0-9-]+$'
  [[ $fn =~ $re ]] || return 0
  case $status in pass|fail|skip|block|allow|info|warn) ;; *) return 0 ;; esac
  local root
  root=$(git --no-optional-locks rev-parse --show-toplevel 2>/dev/null) && [ -n "$root" ] && [ -d "$root" ] || return 0
  local dash="$root/.claude/dashboard" out="$root/.claude/dashboard/out" runs="$root/.claude/dashboard/runs.jsonl"
  # a FIFO, a device or a folder where runs.jsonl or the registry belongs would block or misbehave: refuse, record nothing
  [ -p "$runs" ] && return 0
  [ -e "$runs" ] && [ ! -f "$runs" ] && return 0
  [ -p "$root/scripts/kit-capabilities.tsv" ] && return 0
  [ -e "$root/scripts/kit-capabilities.tsv" ] && [ ! -f "$root/scripts/kit-capabilities.tsv" ] && return 0
  # never follow a link out of the repository
  [ -L "$root/.claude" ] || [ -L "$dash" ] || [ -L "$out" ] || [ -L "$runs" ] && return 0
  umask 077
  mkdir -p "$out" 2>/dev/null || return 0
  # a .gitignore that is a (dangling) symlink is left alone: nothing is written through it
  if [ ! -e "$dash/.gitignore" ] && [ ! -L "$dash/.gitignore" ]; then printf '*\n' > "$dash/.gitignore" 2>/dev/null; fi

  # sensitive functions: the hard-coded list, and every row of the registry marked sensitive=1 (column 8).
  # sensitive=2 (a record of a project check, ci.check-*, that has NO row in the registry): its output is not stored either; a registry row
  # with sensitive=0 is how a project opts a check in to storing its output.
  local sensitive=0 reg="$root/scripts/kit-capabilities.tsv" regrow="" regsize=""
  case $fn in ci.staged-secrets|ci.personal-data|ci.subresource-integrity|ci.security-patterns|ci.secret-files|ci.check-26-trufflehog-slow-sh|ci.check-27-sast-plus-slow-sh|ci.check-28-security-scan-slow-sh|ci.check-37-containers-slow-sh|ci.check-50-reviewer-canary-heavy-sh|ci.check-51-canary-fresh-slow-sh|canary.reviewer-canary|canary.canary-fresh) sensitive=1 ;; esac
  # the registry is read only when it is a regular file, not a symlink and at most 1 MB (as in the generator); otherwise it counts as absent, so the unregistered rules apply
  # a registry that EXISTS but is refused (a symlink, over 1 MB) makes every non-hard-coded record store no output (sensitive=3)
  local regok=0 regrefused=0
  if [ -f "$reg" ] && [ ! -L "$reg" ] && [ -r "$reg" ]; then
    regsize=$(wc -c < "$reg" 2>/dev/null | tr -d ' ')
    case $regsize in ''|*[!0-9]*) ;; *) [ "$regsize" -le 1048576 ] && regok=1 ;; esac
  fi
  if [ "$regok" -eq 0 ] && { [ -e "$reg" ] || [ -L "$reg" ]; }; then regrefused=1; fi
  if [ "$sensitive" -eq 0 ] && [ "$regok" -eq 1 ]; then
    regrow=$(awk -F'\t' -v id="$fn" '$0 !~ /^#/ && $1 == id { f = 1; if ($8 == 1) s = 1 } END { if (s) print "sensitive"; else if (f) print "plain" }' "$reg" 2>/dev/null)
  fi
  if [ "$sensitive" -eq 0 ] && [ "$regrefused" -eq 1 ] && [ "$mode" = record ]; then sensitive=3; fi
  if [ "$sensitive" -eq 0 ]; then
    case $regrow in
      sensitive) sensitive=1 ;;
      plain) ;;
      *) case $fn in ci.check-*) [ "$mode" = record ] && sensitive=2 ;; esac ;;
    esac
  fi

  local capped="" lines=0 digest="" stored=0 sum=""
  if [ "$mode" = record ] && [ -n "$src" ] && [ -f "$src" ] && [ -r "$src" ] && [ ! -L "$src" ]; then
    lines=$(awk 'END { print NR }' "$src" 2>/dev/null) || lines=0
    case $lines in ''|*[!0-9]*) lines=0 ;; esac
    # the last 80 lines, tabs as spaces, control characters other than the newline removed, then the last 4000 bytes
    capped=$(LC_ALL=C tail -n 80 "$src" 2>/dev/null | LC_ALL=C tr '\t' ' ' | LC_ALL=C tr -d '\000-\011\013-\037\177' | LC_ALL=C tail -c 4000)
  fi
  if [ -n "$capped" ]; then
    # the digest is the sha256 of exactly what is written to out/<fn>.latest.txt (the capped text and a newline); the first tool that returns
    # exactly 64 hex characters wins (shasum, sha256sum, openssl); with none the digest stays empty and the page says it cannot verify
    local d="" t
    for t in shasum sha256sum openssl; do
      command -v "$t" >/dev/null 2>&1 || continue
      case $t in
        shasum) d=$(printf '%s\n' "$capped" | shasum -a 256 2>/dev/null | awk '{ print $1 }') ;;
        sha256sum) d=$(printf '%s\n' "$capped" | sha256sum 2>/dev/null | awk '{ print $1 }') ;;
        openssl) d=$(printf '%s\n' "$capped" | openssl dgst -sha256 2>/dev/null | awk '{ print $NF }') ;;
      esac
      case $d in *[!0-9a-f]*|"") d="" ;; esac
      [ "${#d}" -eq 64 ] && break
      d=""
    done
    digest=$d
  fi
  if [ "$sensitive" -ge 1 ]; then
    # status, exit code, line count and digest are kept; no text, and an older stored copy is deleted
    rm -f "$out/$fn.latest.txt" "$out/$fn.previous.txt" 2>/dev/null
    case $sensitive in
      1) sum="(output not stored)" ;;
      3) sum="(output not stored: registry refused)" ;;
      *) sum="(output not stored: not in the registry)" ;;
    esac
  else
    # a directory where an output file belongs is never written into (mv would move the file inside it)
    # a run (not an event) always rotates: a run that printed nothing leaves an EMPTY latest (stored stays 0), so the files stay in step with the records
    if [ "$mode" = record ] && [ ! -d "$out/$fn.latest.txt" ] && [ ! -d "$out/$fn.previous.txt" ]; then
      local tmp wrote=0 rotated=1
      tmp=$(mktemp "$out/.rec.XXXXXX" 2>/dev/null) || tmp=""
      if [ -n "$tmp" ]; then
        if [ -n "$capped" ]; then printf '%s\n' "$capped" > "$tmp" 2>/dev/null && wrote=1; else : > "$tmp" 2>/dev/null && wrote=1; fi
      fi
      if [ "$wrote" -eq 1 ]; then
        # if the first move fails, the second is skipped and the stale previous is removed: the page shows a file only when its digest matches its record
        rotated=1
        if [ -f "$out/$fn.latest.txt" ] && [ ! -L "$out/$fn.latest.txt" ]; then
          mv -f "$out/$fn.latest.txt" "$out/$fn.previous.txt" 2>/dev/null || { rotated=0; rm -f "$out/$fn.previous.txt" 2>/dev/null; }
        fi
        if [ "$rotated" -eq 1 ] && mv -f "$tmp" "$out/$fn.latest.txt" 2>/dev/null; then [ -n "$capped" ] && stored=1; else rm -f "$tmp" 2>/dev/null; fi
      elif [ -n "$tmp" ]; then rm -f "$tmp" 2>/dev/null; fi
    fi
    if [ "$mode" = event ]; then sum=${summary:0:2000}
    else sum=$(printf '%s\n' "$capped" | awk 'NF { print; exit }' | sed 's/^[[:space:]]*//'); sum=${sum:0:2000}; fi
  fi
  # one line, control characters turned into spaces or removed, then the character cap inside jq
  sum=$(printf '%s' "$sum" | LC_ALL=C tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177')

  local ts commit branch dirty=0
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # best-effort and synchronous: this runs inside the gate, so it takes no index lock (--no-optional-locks) and an event does not compute "dirty" (it is 0)
  commit=$(git --no-optional-locks -C "$root" rev-parse --short HEAD 2>/dev/null || true)
  branch=$(git --no-optional-locks -C "$root" symbolic-ref --short -q HEAD 2>/dev/null || git --no-optional-locks -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
  if [ "$mode" = record ]; then git --no-optional-locks -C "$root" diff --quiet HEAD -- 2>/dev/null; [ $? -eq 1 ] && dirty=1; fi
  commit=$(printf '%s' "${commit:0:200}" | LC_ALL=C tr -d '\000-\037\177')
  branch=$(printf '%s' "${branch:0:2000}" | LC_ALL=C tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177')
  local rec kind=run
  [ "$mode" = event ] && kind=event
  rec=$(jq -nc --arg kind "$kind" --arg ts "$ts" --arg fn "$fn" --arg status "$status" --argjson exit "$ex" --argjson s "$secs" --argjson lines "$lines" \
    --arg digest "$digest" --argjson stored "$stored" --arg sum "$sum" --arg commit "$commit" --arg branch "$branch" --argjson dirty "$dirty" \
    '{v:1, kind:$kind, ts:$ts, fn:$fn, status:$status, exit:$exit, s:$s, lines:$lines, digest:$digest, stored:$stored, sum:($sum | .[0:200]), commit:($commit | .[0:40]), branch:($branch | .[0:120]), dirty:$dirty}' 2>/dev/null) || return 0
  [ -n "$rec" ] || return 0
  printf '%s\n' "$rec" >> "$runs" 2>/dev/null || return 0
  local n
  n=$(wc -l < "$runs" 2>/dev/null | tr -d ' ')
  case $n in ''|*[!0-9]*) return 0 ;; esac
  if [ "$n" -gt 5000 ]; then
    local t2
    t2=$(mktemp "$dash/.runs.XXXXXX" 2>/dev/null) || return 0
    if tail -n 3000 "$runs" > "$t2" 2>/dev/null; then mv -f "$t2" "$runs" 2>/dev/null || rm -f "$t2" 2>/dev/null; else rm -f "$t2" 2>/dev/null; fi
  fi
  return 0
}
kit_record_main "$@" >/dev/null 2>&1 </dev/null
exit 0
