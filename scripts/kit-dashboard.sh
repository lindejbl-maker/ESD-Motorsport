#!/usr/bin/env bash
# kit-dashboard.sh - ONE local, static report on everything the Kit can do on this repository: the inventory
# (scripts/kit-capabilities.tsv), whether each capability is installed, whether it ever ran, and what changed
# between its latest and its previous run (.claude/dashboard/runs.jsonl and out/, written by scripts/kit-run-record.sh).
#
# Usage: scripts/kit-dashboard.sh [--text] [--out DIR] [--quiet]
#   (none)      write .claude/dashboard/index.html and latest.json (and a .gitignore of * in that folder) and say where
#   --text      print a terminal table instead; it writes no file unless --out is given as well
#   --out DIR   write index.html and latest.json into DIR (created) instead of .claude/dashboard
#   --quiet     say nothing on success
#   KIT_DASHBOARD=off in the environment: no output, no files, exit 0.
# Exit: 0 always (a missing jq or a missing repository is said on stderr), 2 for a bad option.
#
# It is a REPORT, not evidence: no gate, hook, marker or release script reads it (docs/security/run-dashboard.md).
# The page is one self-contained file: no script, no event attribute, no external URL, a Content-Security-Policy
# meta, and every dynamic value HTML-escaped. Records are read only through jq (--arg, --rawfile, --slurpfile); a
# record value is never put into a command, and an id that is not <group>.<slug> ([a-z]+ . [a-z0-9-]+) is never
# used to build a path (it is counted as an unreadable record instead). Needs bash 3.2+, jq and diff(1).
set -u
[ "${KIT_DASHBOARD:-}" = off ] && exit 0

usage() { echo "usage: scripts/kit-dashboard.sh [--text] [--out DIR] [--quiet]"; }
TEXT=0; OUTDIR=""; QUIET=0
while [ $# -gt 0 ]; do
  case $1 in
    --text) TEXT=1 ;;
    --quiet) QUIET=1 ;;
    --out) if [ $# -ge 2 ] && [ -n "$2" ]; then OUTDIR=$2; shift; else echo "kit-dashboard: --out needs a directory" >&2; usage >&2; exit 2; fi ;;
    --out=*) OUTDIR=${1#--out=}; if [ -z "$OUTDIR" ]; then echo "kit-dashboard: --out needs a directory" >&2; usage >&2; exit 2; fi ;;
    -h|--help) usage; exit 0 ;;
    *) echo "kit-dashboard: unknown option '$1'" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

say() { [ "$QUIET" -eq 1 ] || echo "$@"; }
command -v jq >/dev/null 2>&1 || { echo "kit-dashboard: jq is required, nothing written" >&2; exit 0; }
umask 077   # the page and latest.json name files and branches: owner only, like the recorder's files
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || SELF_DIR=""   # before any cd: $0 may be relative
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || ROOT=""
[ -n "$ROOT" ] || { echo "kit-dashboard: not inside a git repository, nothing written" >&2; exit 0; }
cd "$ROOT" || exit 0
REG=""; REGREFUSED=0
# the project's own registry first (its sensitive=0 opt-in rows must apply), then the one next to this script. The first candidate that EXISTS decides:
# a regular file of at most 1 MB is used; anything else (a symlink, a FIFO, over 1 MB) is refused as a whole, as the recorder refuses it, and the page says so.
for c in "$ROOT/scripts/kit-capabilities.tsv" "$SELF_DIR/kit-capabilities.tsv"; do
  { [ -e "$c" ] || [ -L "$c" ]; } || continue
  if [ -f "$c" ] && [ ! -L "$c" ] && [ ! -p "$c" ]; then
    csize=$(wc -c < "$c" 2>/dev/null | tr -d ' ')
    case $csize in ''|*[!0-9]*) csize=9999999 ;; esac
    if [ "$csize" -le 1048576 ]; then REG=$c; else REGREFUSED=1; fi
  else REGREFUSED=1; fi
  break
done
DASH="$ROOT/.claude/dashboard"
TMPD=$(mktemp -d 2>/dev/null) || { echo "kit-dashboard: cannot make a temporary folder, nothing written" >&2; exit 0; }
trap 'rm -rf "$TMPD"' EXIT

# ---- read-only helpers: a file counts only when it is a regular file and not a symlink; copies are capped -------
reg_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
cap_tail() { # cap_tail <src> <lines> <dest> [<bytes>]: the LAST <lines> lines, from the last <bytes> bytes of the file (the END of the file, never the start)
  local bytes=${4:-2097152} size first win
  if reg_file "$1"; then
    size=$(wc -c < "$1" 2>/dev/null | tr -d ' ')
    case $size in ''|*[!0-9]*) size=0 ;; esac
    if [ "$size" -gt "$bytes" ]; then
      win="$TMPD/win.$$"; tail -c "$bytes" "$1" > "$win" 2>/dev/null
      # the byte just before the window: a newline means the window starts on a line start, so its first line is whole and is kept
      first=$(tail -c $((bytes + 1)) "$1" 2>/dev/null | head -c 1 | od -An -tx1 | tr -d ' \n')
      if [ "$first" = 0a ]; then tail -n "$2" "$win" > "$3"
      else
        tail -n +2 "$win" | tail -n "$2" > "$3"
        # one line longer than the window: keep what is left of it, so it is counted as one unreadable record instead of giving nothing
        [ -s "$3" ] || tail -n 1 "$win" > "$3"
      fi
      rm -f "$win"
    else tail -n "$2" "$1" 2>/dev/null > "$3"; fi
  else : > "$3"; fi
}
cap_all() { # cap_all <src> <bytes> <dest>
  if reg_file "$1"; then head -c "$2" "$1" 2>/dev/null > "$3"; else : > "$3"; fi
}
DASH_OK=1
{ [ -L "$ROOT/.claude" ] || [ -L "$DASH" ]; } && DASH_OK=0

# ---- the jq programs (files, so the quotes in the CSP never meet the shell) ----------------------------------
cat > "$TMPD/common.jq" <<'EOF'
def validfn: type == "string" and length > 0 and length <= 80
  and (split(".") as $p | ($p | length) == 2 and ($p[0] | length) > 0 and ($p[1] | length) > 0
       and ($p[0] | explode | all(. >= 97 and . <= 122))
       and ($p[1] | explode | all((. >= 97 and . <= 122) or (. >= 48 and . <= 57) or . == 45)));
def badcp: (. < 32 and . != 9 and . != 10) or . == 127 or (. >= 128 and . <= 159) or (. >= 8203 and . <= 8207)
  or (. >= 8234 and . <= 8238) or (. >= 8294 and . <= 8297) or . == 65279;
def clean: tostring | explode | map(select(badcp | not)) | implode;
def num: try tonumber catch null;
def isevent: . as $x | $x.kind == "event" or ($x.kind != "run" and (["block","allow","info","warn","skip","pass","fail"] | index($x.status)) != null
  and $x.stored == 0 and $x.digest == "" and (($x.lines // 0) == 0));
EOF

cat > "$TMPD/reg.jq" <<'EOF'
[ inputs | select(length > 0 and (startswith("#") | not)) | split("\t") | select(length >= 9)
  | { id: .[0], group: .[1], name: .[2], trigger: .[3], status: .[4], script: .[5], option: .[6],
      sensitive: (.[7] == "1"), description: (.[8:] | join(" ")) }
  | select(.id | validfn) ]
EOF

cat > "$TMPD/fns.jq" <<'EOF'
# the ids that have a valid record and are not sensitive: the shell reads their stored output
($hard | split(",")) as $h
| ([$reg[0][] | select(.sensitive) | .id] + $h) as $sens
| ([$reg[0][] | .id]) as $regids
| ($runs | split("\n") | map(select(length > 0)) | map(try fromjson catch null)
   | map(select(type == "object" and (.fn | validfn) and (.status | type == "string")))
   | reduce .[] as $r ({}; if $r.status == "skip" then . else .[$r.fn] = { l: (($r.digest // "") | tostring | .[0:64]), p: (.[$r.fn].l // "") } end)
   | to_entries)
| map(select(.key as $f | $sens | index($f) | not))
| map(select(.key as $f | (($f | startswith("ci.check-")) and ($regids | index($f) | not)) | not))
| .[] | "\(.key):\(.value.l):\(.value.p)"
EOF

cat > "$TMPD/model.jq" <<'EOF'
def rec: { ts: ((.ts // "") | tostring | .[0:40]), fn: .fn, status: (.status | .[0:20]),
           exit: (.exit | num), s: (.s | num), lines: (.lines | num),
           digest: ((.digest // "") | tostring | .[0:64]), stored: ((.stored | num) // 0),
           kind: ((.kind // "") | tostring | .[0:10]),
           sum: ((.sum // "") | tostring | .[0:200]), commit: ((.commit // "") | tostring | .[0:40]),
           branch: ((.branch // "") | tostring | .[0:120]) };
def cmp($l; $p): if $p == null then null else
  { from: $p.status, to: $l.status, changed: ($p.status != $l.status),
    ds: (if $l.s != null and $p.s != null then ($l.s - $p.s) else null end),
    dl: (if $l.lines != null and $p.lines != null then ($l.lines - $p.lines) else null end),
    digest: (if ($l.digest != "") and ($p.digest != "") then ($l.digest != $p.digest) else null end) } end;
($hard | split(",")) as $h
| ($reg[0]) as $rows
| ([$rows[] | select(.sensitive) | .id] + $h) as $sens
| ($runs | split("\n") | map(select(length > 0))) as $lines
| ($lines | map(try fromjson catch null)) as $parsed
| ($parsed | map(select(type == "object" and (.fn | validfn) and (.status | type == "string")))) as $good
| (($lines | length) - ($good | length)) as $bad
| (reduce ($good[] | rec) as $r ({};
    .[$r.fn] as $e
    | if $r.status == "skip"
      then .[$r.fn] = { latest: ($e.latest // null), previous: ($e.previous // null), n: ($e.n // 0), skip: $r, nskip: (($e.nskip // 0) + 1) }
      else .[$r.fn] = { latest: $r, previous: ($e.latest // null), n: (($e.n // 0) + 1), skip: ($e.skip // null), nskip: ($e.nskip // 0) } end)
   | map_values(if .latest == null then . + { latest: .skip, n: .nskip } else . end)) as $runmap
| ($flags | split("\n")) as $fl
| ($decisions | split("\n") | map(split(" ") | select(length >= 2) | { key: .[0], value: .[1] }) | from_entries) as $dec
| ([ range(0; $rows | length) as $i | $rows[$i] | . + { installed: ($fl[$i] // "n") } ]) as $regrows
| ($regrows | map(.id)) as $regids
| def mk($r; $ent):
    ($r + { rec: $ent, cmp: (if $ent then cmp($ent.latest; $ent.previous) else null end),
            sensitive: ($r.sensitive or ($sens | index($r.id) != null)),
            unreg: (($r.unregistered // false) and ($r.id | startswith("ci.check-"))) }
     | . + { decision: (if .option != "-" then ($dec[.option] // null) else null end) }
     | . + { state: (if .rec != null then .rec.latest.status
                     elif .installed == "n" and (.status == "ADVISORY" or .status == "TEMPLATE") then "advisory"
                     elif .installed == "0" and (.decision == "declined" or .decision == "na") then "off"
                     elif .installed == "0" then "not installed"
                     else "never ran" end) });
  ([ $regrows[] | mk(.; $runmap[.id]) ]
   + [ $runmap | to_entries[] | select(.key as $k | $regids | index($k) | not)
       | mk({ id: .key, group: "project checks", name: .key, trigger: "-", status: "-", script: "-", option: "-",
              sensitive: false, unregistered: true, description: "recorded by the Kit but not in the capability registry", installed: "1" }; .value) ]) as $all
| { meta: $meta[0],
    unreadable: $bad,
    legacy: $legacy[0],
    rows: $all,
    totals: {
      pass: ($all | map(select(.state == "pass")) | length),
      fail: ($all | map(select(.state == "fail")) | length),
      other: ($all | map(select(.rec != null and .state != "pass" and .state != "fail")) | length),
      never_ran: ($all | map(select(.state == "never ran")) | length),
      not_installed: ($all | map(select(.state == "not installed")) | length),
      off: ($all | map(select(.state == "off")) | length),
      advisory: ($all | map(select(.state == "advisory")) | length),
      changed: ($all | map(select(.cmp != null and .cmp.changed)) | length),
      total: ($all | length) } }
EOF

cat > "$TMPD/legacy.jq" <<'EOF'
def scal: (.value | type) as $t | $t == "string" or $t == "number" or $t == "boolean";
def lastn($n): split("\n") | map(select(length > 0)) | .[-$n:]
  | map(try fromjson catch null
        | if type == "object" then (to_entries | map(select(scal) | "\(.key)=\(.value | tostring)") | join(" ") | clean | .[0:400])
          else "(unreadable line)" end);
def kv: split("\n") | map(select(length > 0)) | .[0:12] | map(clean | .[0:200]);
{ density: ($density | lastn(2)),
  canary: ($canary | lastn(2)),
  recorder: ($recorder | split("\n") | map(select(length > 0)) | .[-2:] | map(clean | .[0:300])),
  defects: ($defects | split("\n") | map(select(length > 0)) | map(try fromjson catch null | select(type == "object")) as $d
            | { total: ($d | length),
                severity: ($d | group_by(.severity) | map({ key: (.[0].severity | tostring | clean | .[0:30]), value: length }) | from_entries),
                source: ($d | group_by(.source) | map({ key: (.[0].source | tostring | clean | .[0:30]), value: length }) | from_entries) }),
  slow_pass: ($slowpass | kv),
  mutation_run: ($mutation | kv),
  canary_run: ($canaryrun | kv),
  kit_version: ($kitver | kv),
  hooks_path: ($hooks | clean | .[0:200]) }
EOF

cat > "$TMPD/style.css" <<'EOF'
:root { color-scheme: light dark; --bg: #f6f7f9; --fg: #1b1f24; --mut: #5b6573; --card: #ffffff; --line: #d5dae1;
  --ok: #1a7f37; --bad: #cf222e; --warn: #9a6700; --idle: #57606a; --adv: #6639ba; --addbg: #dafbe1; --delbg: #ffebe9; --code: #eef1f5; }
@media (prefers-color-scheme: dark) { :root { --bg: #0d1117; --fg: #e6edf3; --mut: #9aa4b2; --card: #161b22; --line: #30363d;
  --ok: #3fb950; --bad: #f85149; --warn: #d29922; --idle: #8b949e; --adv: #a371f7; --addbg: #12261e; --delbg: #2d1417; --code: #1f2630; } }
* { box-sizing: border-box; }
body { margin: 0; padding: 16px; background: var(--bg); color: var(--fg); font: 15px/1.45 -apple-system, BlinkMacSystemFont, Segoe UI, Helvetica, Arial, sans-serif; }
main { max-width: 1000px; margin: 0 auto; }
h1 { font-size: 1.5rem; margin: 0 0 8px; }
h2 { font-size: 1.15rem; margin: 28px 0 8px; border-bottom: 1px solid var(--line); padding-bottom: 4px; }
h3 { font-size: 1rem; margin: 16px 0 4px; }
h4 { font-size: .85rem; margin: 12px 0 4px; color: var(--mut); text-transform: uppercase; letter-spacing: .04em; }
.note { background: var(--card); border: 1px solid var(--line); border-left: 4px solid var(--warn); padding: 8px 12px; border-radius: 6px; }
.meta { display: grid; grid-template-columns: max-content 1fr; gap: 2px 12px; margin: 12px 0; }
.meta dt, .kv dt { color: var(--mut); }
.meta dd, .kv dd { margin: 0; overflow-wrap: anywhere; }
.totals { display: flex; flex-wrap: wrap; gap: 8px; margin: 12px 0; }
.chip { background: var(--card); border: 1px solid var(--line); border-radius: 999px; padding: 2px 12px; }
.chip b { font-variant-numeric: tabular-nums; }
details.cap { background: var(--card); border: 1px solid var(--line); border-radius: 8px; margin: 6px 0; }
details.cap > summary { cursor: pointer; padding: 8px 12px; display: flex; flex-wrap: wrap; gap: 4px 10px; align-items: center; }
.b { display: inline-block; min-width: 6.5em; text-align: center; border-radius: 4px; padding: 0 6px; font-size: .8rem; font-weight: 600; border: 1px solid currentColor; }
.b.ok { color: var(--ok); } .b.bad { color: var(--bad); } .b.warn { color: var(--warn); } .b.idle { color: var(--idle); } .b.adv { color: var(--adv); } .b.other { color: var(--warn); }
.nm { font-weight: 600; overflow-wrap: anywhere; }
code, pre { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: .82rem; }
code { background: var(--code); border-radius: 4px; padding: 0 4px; overflow-wrap: anywhere; }
.when { color: var(--mut); font-size: .85rem; }
.chg { color: var(--bad); font-weight: 600; font-size: .85rem; }
.body { padding: 0 12px 12px; }
.kv { display: grid; grid-template-columns: max-content 1fr; gap: 2px 12px; margin: 8px 0; }
.scroll { overflow-x: auto; }
table { border-collapse: collapse; font-size: .85rem; }
th, td { border: 1px solid var(--line); padding: 2px 8px; text-align: left; white-space: nowrap; }
pre { background: var(--code); border-radius: 6px; padding: 8px; overflow-x: auto; margin: 4px 0; white-space: pre-wrap; overflow-wrap: anywhere; max-height: 28em; overflow-y: auto; }
pre span { display: inline; }
.add { background: var(--addbg); } .del { background: var(--delbg); } .hunk { color: var(--mut); }
.foot { color: var(--mut); font-size: .85rem; margin-top: 28px; }
EOF

cat > "$TMPD/html.jq" <<'EOF'
def esc: tostring | explode
  | map(if . == 38 then "&amp;" elif . == 60 then "&lt;" elif . == 62 then "&gt;" elif . == 34 then "&quot;" elif . == 39 then "&#39;"
        elif badcp then "" else ([.] | implode) end)
  | join("");
def cls: if . == "pass" then "ok" elif . == "fail" then "bad"
  elif . == "never ran" or . == "not installed" or . == "off" then "idle"
  elif . == "advisory" then "adv" elif . == "block" or . == "warn" then "warn" else "other" end;
def sgn: if . == null then "-" elif . > 0 then "+\(.)" else tostring end;
def yn: if . == null then "-" elif . then "yes" else "no" end;
def difflines: split("\n") | map(
    (if startswith("+") then "<span class=\"add\">" elif startswith("-") then "<span class=\"del\">"
     elif startswith("@@") then "<span class=\"hunk\">" else "<span>" end) + esc + "</span>") | join("\n");
def runrow($label; $x): if $x == null then "<tr><th>" + $label + "</th><td colspan=\"8\">-</td></tr>" else
  "<tr><th>" + $label + "</th><td>" + ($x.ts | esc) + "</td><td>" + ($x.status | esc) + "</td><td>" + (($x.exit // "-") | esc) + "</td><td>"
  + (($x.s // "-") | esc) + "</td><td>" + (($x.lines // "-") | esc) + "</td><td>" + ($x.digest | .[0:12] | esc) + "</td><td>" + ($x.commit | esc)
  + "</td><td>" + ($x.branch | esc) + "</td></tr>" end;
def card($tx; $ref): . as $r | ($tx[$r.id]) as $t | $r.state as $st
  | "<details class=\"cap " + ($st | cls) + "\"" + (if $st == "fail" then " open" else "" end) + "><summary><span class=\"b " + ($st | cls) + "\">" + ($st | esc) + "</span>"
  + "<span class=\"nm\">" + ($r.name | esc) + "</span><code>" + ($r.id | esc) + "</code>"
  + (if $r.rec != null then "<span class=\"when\">" + ($r.rec.latest.ts | esc) + "</span>" else "" end)
  + (if $r.cmp != null and $r.cmp.changed then "<span class=\"chg\">" + (($r.cmp.from + "->" + $r.cmp.to) | esc) + "</span>" else "" end)
  + (if $r.rec != null and $r.rec.skip != null and $r.rec.latest.status != "skip" then "<span class=\"when\">last skipped " + ($r.rec.skip.ts | esc) + "</span>" else "" end)
  + "</summary><div class=\"body\"><dl class=\"kv\"><dt>What</dt><dd>" + ($r.description | esc) + "</dd>"
  + "<dt>Trigger</dt><dd>" + ($r.trigger | esc) + "</dd><dt>Matrix status</dt><dd>" + ($r.status | esc) + "</dd>"
  + "<dt>Installed by</dt><dd>" + (if $r.script == "-" then "-" else "<code>" + ($r.script | esc) + "</code>" end) + "</dd>"
  + "<dt>Option</dt><dd>" + (if $r.option == "-" then "-" else "<code>--with=" + ($r.option | esc) + "</code>" end)
  + (if $r.decision != null then " (recorded decision: " + ($r.decision | esc) + ")" else "" end) + "</dd>"
  + (if $r.sensitive then "<dt>Output</dt><dd>sensitive function: status, exit code, line count and digest only; the text is never stored</dd>"
     elif $r.unreg then "<dt>Output</dt><dd>not stored: this check has no row in scripts/kit-capabilities.tsv (a row with sensitive=0 opts it in)</dd>" else "" end)
  + "</dl>"
  + (if $r.rec != null then
      "<h4>Runs recorded: " + ($r.rec.n | esc) + "</h4><div class=\"scroll\"><table><tr><th></th><th>when</th><th>status</th><th>exit</th><th>seconds</th><th>lines</th><th>digest</th><th>commit</th><th>branch</th></tr>"
      + runrow("latest"; $r.rec.latest) + runrow("previous"; $r.rec.previous) + "</table></div>"
      + "<dl class=\"kv\"><dt>Changed</dt><dd>" + (if $r.cmp == null then "no previous run" elif $r.cmp.changed then (($r.cmp.from + "->" + $r.cmp.to) | esc) else "same (" + ($r.cmp.to | esc) + ")" end) + "</dd>"
      + (if $r.cmp != null then "<dt>Duration delta</dt><dd>" + ($r.cmp.ds | sgn | esc) + " s</dd><dt>Line delta</dt><dd>" + ($r.cmp.dl | sgn | esc) + "</dd><dt>Digest changed</dt><dd>" + ($r.cmp.digest | yn) + "</dd>" else "" end)
      + (if $r.rec.skip != null and $r.rec.latest.status != "skip" then "<dt>Last skipped</dt><dd>" + ($r.rec.skip.ts | esc) + " (" + ($r.rec.skip.sum | esc) + ")</dd>" else "" end)
      + "<dt>Summary</dt><dd>" + ($r.rec.latest.sum | esc) + "</dd></dl>"
      + "<h4>Latest output</h4><pre>"
      + (if $r.sensitive then "(output not stored: sensitive function)"
         elif $r.unreg then "(output not stored: not in the registry)"
         elif $ref then "(registry refused: outputs are not stored/shown)"
         elif $r.rec.latest.stored != 1 then (if ($r.rec.latest | isevent) then "(an event: no output)"
                                              elif ($r.rec.latest.lines // 0) == 0 then "(this run printed nothing)" else "(no output stored)" end)
         elif $t != null and $t.latest != null then ($t.latest | esc)
         elif $t != null and $t.lcv then "(cannot verify: the record has no digest or no sha256 tool is available here)"
         elif $t != null and $t.lmis then "(the stored output does not match this record)"
         else "(the stored output is missing)" end)
      + "</pre><h4>diff -u previous latest</h4><pre>"
      + (if $r.sensitive then "(not stored: sensitive function)"
         elif $r.unreg then "(not stored: not in the registry)"
         elif $r.rec.latest.stored == 1 and ($r.rec.previous.stored // 0) == 1 and $t != null and $t.diff != null then ($t.diff | difflines)
         else "(no previous output to compare)" end) + "</pre>"
    else "<p class=\"when\">" + (if $st == "advisory" then "A standard or a template: nothing runs, so nothing is recorded."
        elif $st == "not installed" then "Not installed in this repository: the script above is absent."
        elif $st == "off" then "Switched off: a decision is recorded for this option (see .claude/.kit-decisions)."
        else "Installed, and no run is recorded yet." end) + "</p>" end)
  + "</div></details>";
def legblock($title; $lines): "<h3>" + ($title | esc) + "</h3><pre>" + (if ($lines | length) == 0 then "(none)" else ($lines | map(esc) | join("\n")) end) + "</pre>";
def groups: [ {k: "ci", t: "Local CI steps and project checks (scripts/ci-local.sh)"}, {k: "gate", t: "Commit, push and merge gates, recorders"},
  {k: "guard", t: "Hook guards"}, {k: "release", t: "Release gates"}, {k: "density", t: "Defect density"}, {k: "canary", t: "Reviewer canary"},
  {k: "kit", t: "Kit tools: doctor, installers, options, dashboard"}, {k: "doc", t: "Standards and templates (advisory)"} ];
($texts | map({ key: .fn, value: . }) | from_entries) as $tx
| $m[0] as $M | $M.meta as $me | $M.totals as $t | $M.legacy as $lg
| ($M.rows) as $rows
| "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
+ "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'\">"
+ "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>Kit run dashboard</title><style>" + $css + "</style></head><body><main>"
+ "<h1>Kit run dashboard</h1>"
+ "<p class=\"note\">Local report. It is not evidence for any gate: no gate reads it. It may name files and branches.</p>"
+ (if $me.refused then "<p class=\"note\">registry refused: outputs are not stored/shown. scripts/kit-capabilities.tsv is a symlink, over 1 MB, or a special file (a FIFO or a folder), so the inventory is not available and no output is shown. For a symlink to a regular file, a dangling symlink or an oversized file the recorder still records status, exit code, line count and digest but stores no output; for a FIFO, a folder or another special file, or a symlink to one, it records nothing at all, so runs may be missing below.</p>" else "" end)
+ "<dl class=\"meta\"><dt>Kit version</dt><dd>" + ($me.version | esc) + "</dd><dt>Repository</dt><dd>" + ($me.repo | esc) + "</dd>"
+ "<dt>Branch</dt><dd>" + ($me.branch | esc) + "</dd><dt>Commit</dt><dd>" + ($me.commit | esc) + "</dd>"
+ "<dt>Generated</dt><dd>" + ($me.generated | esc) + "</dd><dt>Hooks path</dt><dd>" + (if $lg.hooks_path == "" then "(not set)" else ($lg.hooks_path | esc) end) + "</dd>"
+ "<dt>Unreadable records</dt><dd>" + ($M.unreadable | esc) + " unreadable records" + (if $M.unreadable > 0 then " (skipped)" else "" end) + "</dd></dl>"
+ "<div class=\"totals\"><span class=\"chip\">ran-pass <b>" + ($t.pass | esc) + "</b></span><span class=\"chip\">ran-fail <b>" + ($t.fail | esc) + "</b></span>"
+ "<span class=\"chip\">ran-other <b>" + ($t.other | esc) + "</b></span><span class=\"chip\">never ran <b>" + ($t.never_ran | esc) + "</b></span>"
+ "<span class=\"chip\">not installed <b>" + ($t.not_installed | esc) + "</b></span><span class=\"chip\">off <b>" + ($t.off | esc) + "</b></span>"
+ "<span class=\"chip\">advisory <b>" + ($t.advisory | esc) + "</b></span><span class=\"chip\">changed since the run before <b>" + ($t.changed | esc) + "</b></span></div>"
+ ([ groups[] | . as $g | ($rows | map(select(.group == $g.k))) as $rs | select(($rs | length) > 0)
     | "<section><h2>" + ($g.t | esc) + " (" + ($rs | length | esc) + ")</h2>" + ($rs | map(card($tx; $me.refused)) | join("")) + "</section>" ] | join(""))
+ ([ $rows | map(. as $r | select($r.group == "project checks" or ([groups[].k] | index($r.group) | not))) | select(length > 0)
     | "<section><h2>Project checks (" + (length | esc) + ")</h2><p class=\"when\">Recorded by the Kit, not part of its capability inventory (for example a check you added to .claude/ci-checks.d). Their output is not stored unless a row in scripts/kit-capabilities.tsv with sensitive=0 opts the check in.</p>" + (map(card($tx; $me.refused)) | join("")) + "</section>" ] | join(""))
+ "<section><h2>Legacy evidence (last two entries of each source)</h2>"
+ legblock(".claude/density-history.jsonl"; $lg.density) + legblock(".claude/canary-results.jsonl"; $lg.canary)
+ legblock(".claude/.recorder.log (last two decisions)"; $lg.recorder)
+ legblock(".claude/defects.jsonl (counts)"; [ "total: \($lg.defects.total)", "by severity: " + ($lg.defects.severity | to_entries | map("\(.key)=\(.value)") | join(" ")), "by source: " + ($lg.defects.source | to_entries | map("\(.key)=\(.value)") | join(" ")) ])
+ legblock(".claude/.slow-pass"; $lg.slow_pass) + legblock("the last mutation run record"; $lg.mutation_run) + legblock("the last canary run record"; $lg.canary_run)
+ legblock(".claude/.governance-kit-version (installed version)"; $lg.kit_version)
+ "</section><p class=\"foot\">Only blocks and decisions of the guards are recorded, not every allowed tool call. Records are local and git-ignored; an agent or a person can edit them, which is why no gate reads them. Generated by scripts/kit-dashboard.sh.</p></main></body></html>\n"
EOF

cat > "$TMPD/text.jq" <<'EOF'
def pad($n): clean | . + (([range(([$n - length, 0] | max))] | map(" ")) | join(""));
def sgn: if . == null then "-" elif . > 0 then "+\(.)" else tostring end;
def groups: ["ci", "gate", "guard", "release", "density", "canary", "kit", "doc"];
$m[0] as $M | $M.meta as $me | $M.totals as $t | $M.rows as $rows
| ( "Kit run dashboard (local report, not evidence for any gate: no gate reads it; it may name files and branches)",
    (if $me.refused then "registry refused: outputs are not stored/shown (scripts/kit-capabilities.tsv is a symlink, a special file or over 1 MB)" else empty end),
    "kit \($me.version | clean)  repo \($me.repo | clean)  branch \($me.branch | clean)  commit \($me.commit | clean)  generated \($me.generated | clean)",
    "ran-pass \($t.pass)  ran-fail \($t.fail)  ran-other \($t.other)  never ran \($t.never_ran)  not installed \($t.not_installed)  off \($t.off)  advisory \($t.advisory)  changed \($t.changed)  unreadable records \($M.unreadable)",
    "",
    (groups + ["project checks"])[] as $g
    | ($rows | map(. as $r | select($r.group == $g or ($g == "project checks" and (groups | index($r.group) | not))))) as $rs
    | select(($rs | length) > 0)
    | ("[\($g)]"),
      ($rs[] | (.state | pad(14)) + (.id | pad(48)) + ((if .rec != null then .rec.latest.ts else "-" end) | pad(22))
         + ((if .cmp != null then (if .cmp.changed then "\(.cmp.from)->\(.cmp.to)" else "same" end) else "-" end) | pad(14))
         + (if .cmp != null then "s \(.cmp.ds | sgn) lines \(.cmp.dl | sgn) digest " + (if .cmp.digest == null then "-" elif .cmp.digest then "changed" else "same" end) else "" end)),
      "" )
EOF

# ---- 1. the registry ------------------------------------------------------------------------------------------
if [ -n "$REG" ]; then cat "$REG" | jq -R -n "$(cat "$TMPD/common.jq" "$TMPD/reg.jq")" > "$TMPD/reg.json" 2>/dev/null || echo '[]' > "$TMPD/reg.json"
else echo '[]' > "$TMPD/reg.json"; fi
[ -s "$TMPD/reg.json" ] || echo '[]' > "$TMPD/reg.json"

# installed flag per registry row, in row order: 1 present, 0 absent, n = no script. A path that is empty, absolute,
# holds .. or an odd character is "absent": the registry is data, and it never makes the shell look outside the repository.
: > "$TMPD/flags.txt"
jq -r '.[].script' "$TMPD/reg.json" 2>/dev/null > "$TMPD/scripts.txt" || : > "$TMPD/scripts.txt"
while IFS= read -r sp; do
  case $sp in
    -) echo n ;;
    ''|/*|*..*|*[!A-Za-z0-9._/-]*) echo 0 ;;
    *) if [ -e "$ROOT/$sp" ]; then echo 1; else echo 0; fi ;;
  esac
done < "$TMPD/scripts.txt" > "$TMPD/flags.txt"

# ---- 2. the records -------------------------------------------------------------------------------------------
HARD="ci.staged-secrets,ci.personal-data,ci.subresource-integrity,ci.security-patterns,ci.secret-files,ci.check-26-trufflehog-slow-sh,ci.check-27-sast-plus-slow-sh,ci.check-28-security-scan-slow-sh,ci.check-50-reviewer-canary-heavy-sh,ci.check-37-containers-slow-sh,ci.check-51-canary-fresh-slow-sh,canary.reviewer-canary,canary.canary-fresh"
: > "$TMPD/runs.txt"; : > "$TMPD/texts.jsonl"
if [ "$DASH_OK" -eq 1 ]; then cap_tail "$DASH/runs.jsonl" 5000 "$TMPD/runs.txt"; fi
jq -n -r --rawfile runs "$TMPD/runs.txt" --slurpfile reg "$TMPD/reg.json" --arg hard "$HARD" "$(cat "$TMPD/common.jq" "$TMPD/fns.jq")" > "$TMPD/fns.txt" 2>/dev/null || : > "$TMPD/fns.txt"

[ "$REGREFUSED" -eq 1 ] && : > "$TMPD/fns.txt"   # a refused registry: no output is read or shown
# the stored output of each non-sensitive function, and `diff -u previous latest`; the id is re-checked here before it is a path.
# An output file is shown ONLY when its sha256 equals the digest of the record it belongs to (the recorder hashes the same bytes: the capped
# output plus a newline, which is exactly what it writes to the file), so a file that is out of step with the records is never shown as theirs.
file_sha() { # the sha256 of a file: the first of shasum, sha256sum, openssl that returns exactly 64 hex characters; nothing when none does
  local t d=""
  for t in shasum sha256sum openssl; do
    command -v "$t" >/dev/null 2>&1 || continue
    case $t in
      shasum) d=$(shasum -a 256 < "$1" 2>/dev/null | awk '{ print $1 }') ;;
      sha256sum) d=$(sha256sum < "$1" 2>/dev/null | awk '{ print $1 }') ;;
      openssl) d=$(openssl dgst -sha256 < "$1" 2>/dev/null | awk '{ print $NF }') ;;
    esac
    case $d in *[!0-9a-f]*|"") d="" ;; esac
    if [ "${#d}" -eq 64 ]; then printf '%s\n' "$d"; return 0; fi
    d=""
  done
  return 0
}
while IFS=: read -r fn dl dp; do
  case $fn in ''|*[!a-z0-9.-]*) continue ;; esac
  case $dl in *[!0-9a-f]*) dl="" ;; esac
  case $dp in *[!0-9a-f]*) dp="" ;; esac
  [ "$DASH_OK" -eq 1 ] || break
  hl=0; hp=0; ml=0; mp=0; cl=0; cp=0
  if reg_file "$DASH/out/$fn.latest.txt"; then
    fs=$(file_sha "$DASH/out/$fn.latest.txt")
    if [ -z "$dl" ] || [ -z "$fs" ]; then cl=1   # no digest on the record, or no sha256 tool here: cannot verify, so not shown
    elif [ "$fs" = "$dl" ]; then head -c 20000 "$DASH/out/$fn.latest.txt" > "$TMPD/l.txt" 2>/dev/null && hl=1; else ml=1; fi
  fi
  if reg_file "$DASH/out/$fn.previous.txt"; then
    fs=$(file_sha "$DASH/out/$fn.previous.txt")
    if [ -z "$dp" ] || [ -z "$fs" ]; then cp=1
    elif [ "$fs" = "$dp" ]; then head -c 20000 "$DASH/out/$fn.previous.txt" > "$TMPD/p.txt" 2>/dev/null && hp=1; else mp=1; fi
  fi
  [ "$hl" -eq 1 ] || : > "$TMPD/l.txt"
  [ "$hp" -eq 1 ] || : > "$TMPD/p.txt"
  : > "$TMPD/d.txt"
  if [ "$hl" -eq 1 ] && [ "$hp" -eq 1 ]; then
    if diff -u "$TMPD/p.txt" "$TMPD/l.txt" > "$TMPD/d.raw" 2>/dev/null; then echo "(identical to the previous output)" > "$TMPD/d.txt"
    else { echo "--- previous"; echo "+++ latest"; tail -n +3 "$TMPD/d.raw" | head -n 200; } | head -c 20000 > "$TMPD/d.txt"; fi
  fi
  [ "$hl" -eq 1 ] || [ "$hp" -eq 1 ] || [ "$ml" -eq 1 ] || [ "$mp" -eq 1 ] || [ "$cl" -eq 1 ] || [ "$cp" -eq 1 ] || continue
  jq -nc --arg fn "$fn" --rawfile l "$TMPD/l.txt" --rawfile d "$TMPD/d.txt" --argjson hl "$hl" --argjson hp "$hp" --argjson ml "$ml" --argjson mp "$mp" --argjson cl "$cl" \
    '{ fn: $fn, latest: (if $hl == 1 then $l else null end), lmis: ($ml == 1), lcv: ($cl == 1), pmis: ($mp == 1), diff: (if $hl == 1 and $hp == 1 then $d else null end) }' >> "$TMPD/texts.jsonl" 2>/dev/null || true
done < "$TMPD/fns.txt"

# ---- 3. the legacy evidence -----------------------------------------------------------------------------------
cap_tail "$ROOT/.claude/density-history.jsonl" 2 "$TMPD/density.txt" 65536
cap_tail "$ROOT/.claude/canary-results.jsonl" 2 "$TMPD/canary.txt" 65536
cap_tail "$ROOT/.claude/.recorder.log" 2 "$TMPD/recorder.txt" 65536
cap_all "$ROOT/.claude/defects.jsonl" 2097152 "$TMPD/defects.txt"
cap_all "$ROOT/.claude/.slow-pass" 4096 "$TMPD/slowpass.txt"
MUT_REC=".claude/.mutation-last-""run"; CAN_REC=".claude/.canary-last-""run"
cap_all "$ROOT/$MUT_REC" 4096 "$TMPD/mutation.txt"
cap_all "$ROOT/$CAN_REC" 4096 "$TMPD/canaryrun.txt"
cap_all "$ROOT/.claude/.governance-kit-version" 4096 "$TMPD/kitver.txt"
cap_all "$ROOT/.claude/.kit-decisions" 65536 "$TMPD/decisions.txt"
HOOKS=$(git config --get core.hooksPath 2>/dev/null | head -n 1) || HOOKS=""
jq -n --rawfile density "$TMPD/density.txt" --rawfile canary "$TMPD/canary.txt" --rawfile recorder "$TMPD/recorder.txt" \
  --rawfile defects "$TMPD/defects.txt" --rawfile slowpass "$TMPD/slowpass.txt" --rawfile mutation "$TMPD/mutation.txt" \
  --rawfile canaryrun "$TMPD/canaryrun.txt" --rawfile kitver "$TMPD/kitver.txt" --arg hooks "$HOOKS" \
  "$(cat "$TMPD/common.jq" "$TMPD/legacy.jq")" > "$TMPD/legacy.json" 2>/dev/null || echo '{}' > "$TMPD/legacy.json"
[ -s "$TMPD/legacy.json" ] || echo '{}' > "$TMPD/legacy.json"

# ---- 4. the model -----------------------------------------------------------------------------------------------
BRANCH=$(git symbolic-ref --short -q HEAD 2>/dev/null) || BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || BRANCH=""
COMMIT=$(git rev-parse --short HEAD 2>/dev/null) || COMMIT=""
VER=$(sed -n '1s/^[^:]*: *//p' "$TMPD/kitver.txt" 2>/dev/null | head -n 1)
if [ -z "$VER" ] && reg_file "$ROOT/VERSION"; then VER=$(head -n 1 "$ROOT/VERSION" | head -c 40); fi
[ -n "$VER" ] || VER="unknown"
jq -n --arg repo "$(basename "$ROOT")" --arg branch "${BRANCH:-none}" --arg commit "${COMMIT:-none}" --arg ver "$VER" --argjson refused "$REGREFUSED" \
  --arg gen "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{ refused: ($refused == 1), repo: ($repo | .[0:120]), branch: ($branch | .[0:120]), commit: $commit, version: ($ver | .[0:40]), generated: $gen }' > "$TMPD/meta.json" 2>/dev/null || echo '{}' > "$TMPD/meta.json"
if ! jq -n --rawfile runs "$TMPD/runs.txt" --slurpfile reg "$TMPD/reg.json" --rawfile flags "$TMPD/flags.txt" --rawfile decisions "$TMPD/decisions.txt" \
    --slurpfile meta "$TMPD/meta.json" --slurpfile legacy "$TMPD/legacy.json" --arg hard "$HARD" \
    "$(cat "$TMPD/common.jq" "$TMPD/model.jq")" > "$TMPD/model.json" 2>"$TMPD/model.err" || [ ! -s "$TMPD/model.json" ]; then
  echo "kit-dashboard: could not build the report, nothing written" >&2; exit 0
fi

# ---- 5. output --------------------------------------------------------------------------------------------------
if [ "$TEXT" -eq 1 ]; then
  jq -n -r --slurpfile m "$TMPD/model.json" "$(cat "$TMPD/common.jq" "$TMPD/text.jq")"
  [ -z "$OUTDIR" ] && exit 0
fi

if [ -z "$OUTDIR" ]; then
  [ "$DASH_OK" -eq 1 ] || { echo "kit-dashboard: .claude or .claude/dashboard is a symlink, nothing written" >&2; exit 0; }
  OUTDIR=$DASH
  mkdir -p "$OUTDIR" 2>/dev/null || { echo "kit-dashboard: cannot create $OUTDIR" >&2; exit 0; }
  # a .gitignore that is a (dangling) symlink is left alone: nothing is written through it
  { [ -e "$OUTDIR/.gitignore" ] || [ -L "$OUTDIR/.gitignore" ]; } || printf '*\n' > "$OUTDIR/.gitignore" 2>/dev/null
else
  mkdir -p "$OUTDIR" 2>/dev/null || { echo "kit-dashboard: cannot create $OUTDIR" >&2; exit 0; }
fi
if [ -d "$OUTDIR/index.html" ] || [ -d "$OUTDIR/latest.json" ]; then echo "kit-dashboard: a folder sits where index.html or latest.json belongs, nothing written" >&2; exit 0; fi
HT=$(mktemp "$OUTDIR/.index.XXXXXX" 2>/dev/null) || { echo "kit-dashboard: cannot write into $OUTDIR" >&2; exit 0; }
LT=$(mktemp "$OUTDIR/.latest.XXXXXX" 2>/dev/null) || { rm -f "$HT"; echo "kit-dashboard: cannot write into $OUTDIR" >&2; exit 0; }
if jq -n -r --slurpfile m "$TMPD/model.json" --slurpfile texts "$TMPD/texts.jsonl" --rawfile css "$TMPD/style.css" "$(cat "$TMPD/common.jq" "$TMPD/html.jq")" > "$HT" 2>/dev/null \
   && jq '{ meta: .meta, unreadable_records: .unreadable, totals: .totals,
            capabilities: [ .rows[] | { id: .id, group: .group, state: .state, last_run: (.rec.latest.ts // null), last_status: (.rec.latest.status // null),
              previous_status: (.rec.previous.status // null), last_skipped: (.rec.skip.ts // null), changed: (.cmp.changed // false), duration_delta: (.cmp.ds // null),
              line_delta: (.cmp.dl // null), digest_changed: (.cmp.digest // null), runs_recorded: (.rec.n // 0) } ] }' "$TMPD/model.json" > "$LT" 2>/dev/null; then
  mv -f "$HT" "$OUTDIR/index.html" && mv -f "$LT" "$OUTDIR/latest.json" && say "kit-dashboard: wrote $OUTDIR/index.html and latest.json"
else
  rm -f "$HT" "$LT"; echo "kit-dashboard: could not render the page, nothing written" >&2
fi
exit 0
