#!/bin/bash
# Fails when the change ADDS a line that matches a high-signal insecure pattern. It reads the staged
# diff (at commit) or, with nothing staged and KIT_BASE_REF set, the diff since that ref (a CI job);
# only ADDED lines count, so old code is never blamed. This is a tripwire for the classic mistakes,
# not a scanner: scripts that find real vulnerabilities are the SAST check (security-scan.slow.sh).
#   tls-verify-off   certificate checking turned off (verify=False, rejectUnauthorized:false, InsecureSkipVerify, curl -k)
#   private-key      a private key block in a file
#   aws-key          an AWS access key id
#   world-writable   chmod 777 / 0777
#   privileged       a privileged container
#   open-ingress     0.0.0.0/0 or ::/0 in infrastructure or config files
#   iam-wildcard     an IAM policy with Action "*"
#   public-acl       a public-read(-write) ACL
#   dynamic-exec     eval(...) / new Function(...) in JS, TS or Python
#   shell-injection  shell=True, os.system(, child_process.exec(
#   unsafe-deserial  pickle/marshal loads, yaml.load( without a safe loader, Java ObjectInputStream
#   xss-sink         dangerouslySetInnerHTML, innerHTML =, document.write(, v-html=
#   weak-password-hash   md5/sha1 next to the word password
#   jwt-none         the "none" JWT algorithm
#   unpinned-action  a GitHub Actions step that uses an action by tag or branch, not a full commit SHA (OWASP A08)
# A line is exempt when it carries "kit-security-ok:" followed by a reason of at least 5 words, so the
# reason is in the diff the reviewer reads: `# kit-security-ok: internal test fixture, never deployed anywhere`.
# Lock files, minified files and Markdown are skipped. So is a real binary file: a name whose extension is a known binary format (images, PDF, fonts, archives, jar/class/wasm,
# audio/video, native libraries; any letter case) AND whose staged blob holds a NUL byte in its first 8000 bytes. --text reads a file whose text a .gitattributes line hid, but a compiled
# class's constant pool (a Java class name such as the one the unsafe-deserial pattern looks for) is not an added line of code, and a waiver cannot be put in a binary. The extension alone is the committer's choice and never exempts a
# file: a source file (a -diff .js, a text file renamed x.bin) is still read, and a NUL hidden inside a .js does not exempt it.
# Exit: 0 fine - 1 an insecure pattern was added
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "security-patterns: not inside a git repository" >&2; exit 1; }
unset GIT_DIFF_OPTS GIT_EXTERNAL_DIFF   # the user's diff environment must not change the format this parser reads
export LC_ALL=C   # byte-wise: GNU grep in a UTF-8 locale drops rows that hold bytes it cannot decode, which would let a scan skip a file
# --text: a .gitattributes "-diff" / "binary" line in the same change must not turn a file into "Binary files differ" and hide its added lines.
# T in the filter: a type change (a symlink replaced by a regular file) is scanned too.
if ! git diff --cached --quiet 2>/dev/null; then
  DIFF() { git -c core.quotePath=false diff --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --cached -U0 --inter-hunk-context=0 --no-color --text --diff-filter=ACMRT; }
elif [ -n "${KIT_BASE_REF:-}" ] && git rev-parse -q --verify "$KIT_BASE_REF" >/dev/null 2>&1; then
  DIFF() { git -c core.quotePath=false diff --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ -U0 --inter-hunk-context=0 --no-color --text --diff-filter=ACMRT "$KIT_BASE_REF"...HEAD; }
else
  echo "security-patterns: nothing staged and no KIT_BASE_REF, nothing to check"; exit 0
fi
TMP=$(mktemp); trap 'rm -f "$TMP" "$TMP.c" "$TMP.s" "$TMP.b" "$TMP.n"' EXIT
BLOBREV=""; git diff --cached --quiet 2>/dev/null && BLOBREV=HEAD   # the blob the added lines come from: the index (":path") at commit, HEAD in the CI form
# file<TAB>line<TAB>added text (with a leading space, so a word boundary also works at the start of a line)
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
' | grep -Ev '^[^	]*(\.lock|-lock\.json|\.min\.[a-z]+|\.md|\.map)	' | grep -Ev '^scripts/check-security-patterns\.sh	' > "$TMP" || true
BINEXT='\.(png|jpe?g|gif|webp|ico|bmp|tiff?|pdf|woff2?|ttf|otf|eot|zip|gz|tgz|bz2|xz|7z|jar|war|class|wasm|mp3|mp4|mov|so|dylib|exe|dll|bin)$'
cut -f1 "$TMP" | sort -u | grep -Ei -e "$BINEXT" > "$TMP.c" || true
: > "$TMP.s"
while IFS= read -r bf; do   # binary only when the extension says so AND the blob has a NUL byte in its first 8000 bytes; a name is the committer's choice, and a failed read means "not binary" (the file is scanned)
  [ -n "$bf" ] || continue
  git cat-file -p "$BLOBREV:$bf" 2>/dev/null | head -c 8000 > "$TMP.b"
  [ -s "$TMP.b" ] && [ "$(tr -d '\000' < "$TMP.b" | wc -c | tr -d ' ')" -lt "$(wc -c < "$TMP.b" | tr -d ' ')" ] && printf '%s\n' "$bf" >> "$TMP.s"
done < "$TMP.c"
[ -s "$TMP.s" ] && awk -F'\t' 'NR==FNR { skip[$0] = 1; next } !($1 in skip)' "$TMP.s" "$TMP" > "$TMP.n" && mv "$TMP.n" "$TMP"
[ -s "$TMP" ] || { echo "security-patterns: no added lines to check"; exit 0; }
BAD=""
check() { # check <name> <line regex> [file regex] [exclude regex]
  local hits
  hits=$(grep -Ei -e "^${3:-}[^	]*	[0-9]+	.*($2)" "$TMP" 2>/dev/null || true)
  [ -n "${4:-}" ] && hits=$(printf '%s\n' "$hits" | grep -Eiv -e "$4" || true)
  [ -n "$hits" ] || return 0
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    f=${l%%	*}; rest=${l#*	}; n=${rest%%	*}; txt=${rest#*	}
    case $txt in *kit-security-ok:*)
      reason=${txt#*kit-security-ok:}
      if [ "$(printf '%s' "$reason" | wc -w | tr -d ' ')" -ge 5 ]; then continue; fi
      BAD="$BAD
  $f:$n: $1 (a kit-security-ok waiver needs a reason of at least 5 words)"; continue ;;
    esac
    BAD="$BAD
  $f:$n: $1"
  done <<EOH
$hits
EOH
}
IAC='[^	]*\.(tf|tfvars|bicep|ya?ml|json|template|hcl)'
check tls-verify-off 'verify[[:space:]]*=[[:space:]]*False|rejectUnauthorized[[:space:]]*:[[:space:]]*false|InsecureSkipVerify[[:space:]]*:[[:space:]]*true|NODE_TLS_REJECT_UNAUTHORIZED[[:space:]]*=[[:space:]]*.?0|curl[^|;&]*[[:space:]](-k|--insecure)([[:space:]]|$)|CURLOPT_SSL_VERIFYPEER[^|;&]*(false|0)'
check private-key '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----'
check aws-key '(^|[^A-Z0-9])AKIA[0-9A-Z]{16}([^A-Z0-9]|$)'
check world-writable 'chmod[[:space:]]+(-[A-Za-z]+[[:space:]]+)?0?777|0o777'
check privileged 'privileged:[[:space:]]*true|--privileged'
check open-ingress '0\.0\.0\.0/0|::/0' "$IAC"
check iam-wildcard '"?Action"?[[:space:]]*[:=][[:space:]]*(\[[[:space:]]*)?"\*"' "$IAC"
check public-acl 'acl[[:space:]]*=[[:space:]]*"public-read(-write)?"' "$IAC"
check dynamic-exec '(^|[^A-Za-z_.])eval[[:space:]]*\(|new Function[[:space:]]*\(' '[^	]*\.(js|jsx|ts|tsx|mjs|cjs|py)'
check shell-injection 'shell[[:space:]]*=[[:space:]]*True|os\.system[[:space:]]*\(|child_process\.exec(Sync)?[[:space:]]*\(' '[^	]*\.(js|jsx|ts|tsx|mjs|cjs|py)'
check unsafe-deserial 'pickle\.loads?[[:space:]]*\(|marshal\.loads?[[:space:]]*\(|yaml\.load[[:space:]]*\(|ObjectInputStream' '' 'SafeLoader|safe_load|CSafeLoader'
check xss-sink 'dangerouslySetInnerHTML|\.innerHTML[[:space:]]*\+?=|document\.write[[:space:]]*\(|v-html[[:space:]]*='
check weak-password-hash '(md5|sha-?1)[^;]*password|password[^;]*(md5|sha-?1)'
check jwt-none 'alg(orithm)?s?["'"'"']?[[:space:]]*[:=][[:space:]]*\[?["'"'"']none["'"'"']'
check unpinned-action 'uses:[[:space:]]*[^[:space:]]+@[^[:space:]]+' '[^	]*\.github/workflows/[^	]*\.ya?ml' 'uses:[[:space:]]*(\./|docker://)|@[0-9a-f]{40}([[:space:]]|$)'
if [ -n "$BAD" ]; then
  echo "security-patterns: FAILED - an insecure pattern was added:$BAD" >&2
  echo "security-patterns: fix it, or on that line add: kit-security-ok: <a reason of at least 5 words>" >&2
  exit 1
fi
echo "security-patterns: no insecure pattern added"
exit 0
