#!/bin/bash
# Fails when the change ADDS a script or stylesheet loaded from another origin without Subresource
# Integrity: a `<script src="https://cdn...">` or `<link rel="stylesheet" href="https://...">` with no
# integrity= hash (a compromised or swapped CDN file would then run in your page), or with a hash but no
# crossorigin= attribute (browsers refuse the hash check on a cross-origin file without it).
# Installed with --with=web. It reads the staged diff (at commit) or, with nothing staged and KIT_BASE_REF
# set, the diff since that ref; only ADDED lines in markup files count (.html .htm .ejs .hbs .njk .vue
# .svelte .php .erb .jsx .tsx .liquid .cshtml). A tag split over several lines is judged on the line that
# carries src= or href=, so put integrity and crossorigin on that line or use one line per tag.
#   .claude/sri-allow   hostnames (one per line, # comments) whose files you control, for example cdn.mycompany.com
# A line is exempt with "kit-sri-ok:" and a reason of at least 5 words (in an HTML comment, for example).
# Exit: 0 fine - 1 an external script or stylesheet without integrity
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "sri: not inside a git repository" >&2; exit 1; }
unset GIT_DIFF_OPTS GIT_EXTERNAL_DIFF   # the user's diff environment must not change the format this parser reads
export LC_ALL=C   # byte-wise: GNU grep in a UTF-8 locale drops rows that hold bytes it cannot decode, which would let a scan skip a file
# --text: a .gitattributes "-diff" / "binary" line in the same change must not turn a file into "Binary files differ" and hide its added lines.
# T in the filter: a type change (a symlink replaced by a regular file) is scanned too.
if ! git diff --cached --quiet 2>/dev/null; then
  DIFF() { git -c core.quotePath=false diff --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --cached -U0 --inter-hunk-context=0 --no-color --text --diff-filter=ACMRT; }
elif [ -n "${KIT_BASE_REF:-}" ] && git rev-parse -q --verify "$KIT_BASE_REF" >/dev/null 2>&1; then
  DIFF() { git -c core.quotePath=false diff --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ -U0 --inter-hunk-context=0 --no-color --text --diff-filter=ACMRT "$KIT_BASE_REF"...HEAD; }
else
  echo "sri: nothing staged and no KIT_BASE_REF, nothing to check"; exit 0
fi
TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
DIFF | tr '\000' ' ' | awk '
  function unq(s,   o, i, c, d) {   # git quotes a name with a quote, a backslash or a control byte: "b/a\"b.js". Only \" and \\ are kept; a tab or newline reads as a space and any other escape as ?, so a name cannot be made to read as an excluded extension
    s = substr(s, 2, length(s) - 2); o = ""
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (c != "\\") { o = o c; continue }
      i++; d = substr(s, i, 1)
      if (d == "\"" || d == "\\") o = o d
      else if (d == "t" || d == "n") o = o " "
      else { o = o "?"; if (d ~ /[0-7]/) i += 2 }
    }
    return o
  }
  /^diff --git / { cnt = 0; file = ""; next }   # every file starts clean: a miscount inside one file can never reach the header of the next
  cnt == 0 && /^\+\+\+ / {   # a file header only between hunks: inside a hunk an added line that reads +++ is content
    n = substr($0, 5); sub(/\t+$/, "", n)
    if (n ~ /^".*"$/) n = unq(n)
    file = (substr(n, 1, 2) == "b/") ? substr(n, 3) : ""
    next
  }
  /^@@/ { s=$0; sub(/^[^+]*\+/,"",s); m=s; sub(/^[0-9]+/,"",m); cnt=1; if (m ~ /^,/) { sub(/^,/,"",m); sub(/[^0-9].*$/,"",m); cnt=m+0 }; sub(/[^0-9].*$/,"",s); ln=s+0; next }
  /^ / { ln++; if (cnt > 0) cnt--; next }   # a context line (only if git config adds some) counts toward the hunk too
  /^\+/ { if (file != "") printf "%s\t%d\t %s\n", file, ln, substr($0,2); ln++; if (cnt > 0) cnt-- }
' | grep -E '^[^	]*\.(html|htm|ejs|hbs|njk|vue|svelte|php|erb|jsx|tsx|liquid|cshtml)	' > "$TMP" || true
[ -s "$TMP" ] || { echo "sri: no added markup lines to check"; exit 0; }
ALLOW_HOSTS=""
[ -r .claude/sri-allow ] && ALLOW_HOSTS=$(sed 's/#.*//; s/[[:space:]]//g' .claude/sri-allow | grep -v '^$' || true)
BAD=""
note() { BAD="$BAD
  $1:$2: $3"; }
while IFS="	" read -r f n text; do
  [ -n "$f" ] || continue
  kind=""
  printf '%s' "$text" | grep -Eiq '<script[^>]*[[:space:]]src=["'"'"']?(https?:)?//' && kind=script
  printf '%s' "$text" | grep -Eiq '<link[^>]*(rel=["'"'"']?stylesheet["'"'"']?[^>]*href=["'"'"']?(https?:)?//|href=["'"'"']?(https?:)?//[^>]*rel=["'"'"']?stylesheet)' && kind=stylesheet
  [ -n "$kind" ] || continue
  host=$(printf '%s' "$text" | grep -Eio '(src|href)=["'"'"']?(https?:)?//[^/"'"'"' >]+' | head -1 | sed -E 's#^[^/]*//##')
  [ -n "$host" ] && [ -n "$ALLOW_HOSTS" ] && printf '%s\n' "$ALLOW_HOSTS" | grep -Fxqi "$host" && continue
  case $text in *kit-sri-ok:*)
    [ "$(printf '%s' "${text#*kit-sri-ok:}" | sed 's/-->//' | wc -w | tr -d ' ')" -ge 5 ] && continue
    note "$f" "$n" "a kit-sri-ok waiver needs a reason of at least 5 words"; continue ;;
  esac
  printf '%s' "$text" | grep -Eiq 'integrity=' || { note "$f" "$n" "external $kind from ${host:-another origin} has no integrity= hash"; continue; }
  printf '%s' "$text" | grep -Eiq 'crossorigin' || note "$f" "$n" "external $kind from ${host:-another origin} has integrity= but no crossorigin= attribute"
done < "$TMP"
if [ -n "$BAD" ]; then
  echo "sri: FAILED - an external resource is loaded without Subresource Integrity:$BAD" >&2
  echo "sri: add integrity=\"sha384-...\" crossorigin=\"anonymous\" (openssl dgst -sha384 -binary FILE | openssl base64 -A), self-host the file, list a host you control in .claude/sri-allow, or add kit-sri-ok: <reason of 5+ words> on the line" >&2
  exit 1
fi
echo "sri: every added external script and stylesheet has integrity"
exit 0
