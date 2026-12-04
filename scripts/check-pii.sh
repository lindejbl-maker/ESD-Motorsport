#!/bin/bash
# Fails when the change ADDS personal or payment data, or a log line that prints a sensitive variable.
# It reads the staged diff (at commit) or, with nothing staged and KIT_BASE_REF set, the diff since that
# ref (a CI job); only ADDED lines count. Installed with --with=pii. What it flags:
#   email           an email address, except example.com/.org/.net, *.test, *.invalid, *.localhost, noreply@, git@
#                   and any pattern listed in .claude/pii-allow (one extended regex per line, # comments)
#   sa-id           a South African ID number: 13 digits, a valid YYMMDD, citizenship digit 0 or 1, Luhn-valid
#   card-number     a payment card number (15-19 digits, spaces or dashes allowed) that passes the Luhn check,
#                   except the published test numbers (4111 1111 1111 1111, 4242 4242 4242 4242, ...)
#   log-sensitive   a logging or print call that mentions password, secret, token, api key, authorization,
#                   ssn, id number, card number, cvv or a private key as a VARIABLE (text inside quotes is ignored,
#                   but ${...} inside a template string is not)
# A line is exempt when it carries "kit-pii-ok:" followed by a reason of at least 5 words, so the reason is
# in the diff the reviewer reads. Lock files, minified files, source maps and Markdown are skipped, and so is a real binary file: a name with a well-known binary extension (images, PDF,
# fonts, archives, jar/class/wasm, audio/video, native libraries; any letter case) AND a NUL byte in the first 8000 bytes of its staged blob. --text reads a file whose text a .gitattributes
# line hid, but a PDF's xref lines (ten digits, five digits, n) would pass the card check one time in ten, with no place to put a waiver. The extension alone is the committer's choice and
# never exempts a file: a source file renamed x.bin, or a -diff .js, is still read.
# It is a heuristic: it misses most personal data and sometimes flags test data. Real fixtures should use
# invented values.
# Exit: 0 fine - 1 personal data or a sensitive log line was added
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "pii: not inside a git repository" >&2; exit 1; }
unset GIT_DIFF_OPTS GIT_EXTERNAL_DIFF   # the user's diff environment must not change the format this parser reads
export LC_ALL=C   # byte-wise: GNU grep in a UTF-8 locale drops rows that hold bytes it cannot decode, which would let a scan skip a file
# --text: a .gitattributes "-diff" / "binary" line in the same change must not turn a file into "Binary files differ" and hide its added lines.
# T in the filter: a type change (a symlink replaced by a regular file) is scanned too.
if ! git diff --cached --quiet 2>/dev/null; then
  DIFF() { git -c core.quotePath=false diff --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --cached -U0 --inter-hunk-context=0 --no-color --text --diff-filter=ACMRT; }
elif [ -n "${KIT_BASE_REF:-}" ] && git rev-parse -q --verify "$KIT_BASE_REF" >/dev/null 2>&1; then
  DIFF() { git -c core.quotePath=false diff --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ -U0 --inter-hunk-context=0 --no-color --text --diff-filter=ACMRT "$KIT_BASE_REF"...HEAD; }
else
  echo "pii: nothing staged and no KIT_BASE_REF, nothing to check"; exit 0
fi
TMP=$(mktemp); trap 'rm -f "$TMP" "$TMP.card" "$TMP.c" "$TMP.s" "$TMP.b" "$TMP.n"' EXIT
BLOBREV=""; git diff --cached --quiet 2>/dev/null && BLOBREV=HEAD   # the blob the added lines come from: the index (":path") at commit, HEAD in the CI form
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
' | grep -Ev '^[^	]*(\.lock|-lock\.json|\.min\.[a-z]+|\.map|\.md|\.svg)	' | grep -Ev '^scripts/check-pii\.sh	' > "$TMP" || true
BINEXT='\.(png|jpe?g|gif|webp|ico|bmp|tiff?|pdf|woff2?|ttf|otf|eot|zip|gz|tgz|bz2|xz|7z|jar|war|class|wasm|mp3|mp4|mov|so|dylib|exe|dll|bin)$'
cut -f1 "$TMP" | sort -u | grep -Ei -e "$BINEXT" > "$TMP.c" || true
: > "$TMP.s"
while IFS= read -r bf; do   # binary only when the extension says so AND the blob has a NUL byte in its first 8000 bytes; a name is the committer's choice, and a failed read means "not binary" (the file is scanned)
  [ -n "$bf" ] || continue
  git cat-file -p "$BLOBREV:$bf" 2>/dev/null | head -c 8000 > "$TMP.b"
  [ -s "$TMP.b" ] && [ "$(tr -d '\000' < "$TMP.b" | wc -c | tr -d ' ')" -lt "$(wc -c < "$TMP.b" | tr -d ' ')" ] && printf '%s\n' "$bf" >> "$TMP.s"
done < "$TMP.c"
[ -s "$TMP.s" ] && awk -F'\t' 'NR==FNR { skip[$0] = 1; next } !($1 in skip)' "$TMP.s" "$TMP" > "$TMP.n" && mv "$TMP.n" "$TMP"
[ -s "$TMP" ] || { echo "pii: no added lines to check"; exit 0; }
ALLOW_RE=""
[ -r .claude/pii-allow ] && ALLOW_RE=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' .claude/pii-allow | grep -v '^$' | paste -sd'|' -)
BAD=""
note() { BAD="$BAD
  $1:$2: $3"; }
luhn() { # luhn <digits>: success when the Luhn checksum is valid
  printf '%s' "$1" | awk '{n=length($0); s=0; for(i=n;i>=1;i--){d=substr($0,i,1)+0; if((n-i)%2==1){d*=2; if(d>9)d-=9} s+=d} exit !(s%10==0)}'
}
TESTCARDS=" 4111111111111111 4242424242424242 5555555555554444 5105105105105100 378282246310005 371449635398431 6011111111111117 3530111333300000 4000056655665556 2223003122003222 "
while IFS="	" read -r f n text; do
  [ -n "$f" ] || continue
  case $text in *kit-pii-ok:*)
    reason=${text#*kit-pii-ok:}
    [ "$(printf '%s' "$reason" | wc -w | tr -d ' ')" -ge 5 ] && continue
    note "$f" "$n" "a kit-pii-ok waiver needs a reason of at least 5 words"; continue ;;
  esac
  # emails
  for m in $(printf '%s' "$text" | grep -Eo '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' || true); do
    printf '%s' "$m" | grep -Eiq '@(example\.(com|org|net)|[a-z0-9.-]*\.(test|invalid|localhost|example))$|^(noreply|no-reply|donotreply|git)@' && continue
    [ -n "$ALLOW_RE" ] && printf '%s' "$m" | grep -Eq "$ALLOW_RE" && continue
    note "$f" "$n" "email-address ($m)"; break
  done
  # South African ID numbers, and card numbers
  for d in $(printf ' %s ' "$text" | grep -Eo '(^|[^0-9])[0-9]{13}([^0-9]|$)' | tr -cd '0-9\n' || true); do
    [ ${#d} -eq 13 ] || continue
    mm=${d:2:2}; dd=${d:4:2}; c=${d:10:1}
    [ "$mm" -ge 1 ] && [ "$mm" -le 12 ] && [ "$dd" -ge 1 ] && [ "$dd" -le 31 ] && { [ "$c" = 0 ] || [ "$c" = 1 ]; } && luhn "$d" && { note "$f" "$n" "sa-id (a valid South African ID number)"; break; }
  done
  # A real UUID is not a card number, so take it out of the text first. Only one with a hex LETTER in its first three
  # groups: digits in 8-4-4 groups followed by a hex tail can be a card number written with dashes. (The all-zero UUID is also
  # stripped, so it cannot run into a real card number next to it; any other all-digit UUID is left alone.) Without perl nothing is stripped.
  ctext=$text
  case $ctext in *-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-*) command -v perl >/dev/null 2>&1 && ctext=$(printf '%s' "$ctext" | perl -pe 's/(?<![0-9a-f])(?:(?=[0-9a-f-]{0,17}[a-f])[0-9a-f]{8}-([0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})|0{8}-(0{4}-0{4}-0{4}-0{12}))(?![0-9a-f])/UUID $1$2/gi') ;; esac
  printf '%s' "$ctext" | grep -Eo '[0-9]([ -]?[0-9]){14,18}' | while IFS= read -r cand; do
    digits=$(printf '%s' "$cand" | tr -cd '0-9')
    [ ${#digits} -ge 15 ] && [ ${#digits} -le 19 ] || continue
    [ -z "$(printf '%s' "$digits" | tr -d "${digits:0:1}")" ] && continue   # one repeated digit (0000..., 1111...) is a placeholder
    case "$TESTCARDS" in *" $digits "*) continue ;; esac
    luhn "$digits" && { echo "$f	$n	card-number (passes the Luhn check)"; break; }
  done > "$TMP.card" 2>/dev/null
  if [ -s "$TMP.card" ]; then IFS="	" read -r cf cn cm < "$TMP.card"; note "$cf" "$cn" "$cm"; fi
  rm -f "$TMP.card"
  # logging a sensitive variable
  stripped=$(printf '%s' "$text" | perl -pe 's/`([^`]*)`/ join(" ", $1 =~ m#\$\{([^}]*)\}#g) /ge; s/"(?:[^"\\]|\\.)*"//g; s/\x27(?:[^\x27\\]|\\.)*\x27//g' 2>/dev/null || printf '%s' "$text")
  if printf '%s' "$stripped" | grep -Eiq '(console\.(log|info|warn|error|debug)|logger\.[a-z]+|logging\.[a-z]+|(^|[^A-Za-z_.])log\.[a-z]+|(^|[^A-Za-z_.])print(ln|f)?|fmt\.Print[a-z]*|(^|[^A-Za-z_.])puts)[[:space:]]*\(' \
     && printf '%s' "$stripped" | grep -Eiq '(password|passwd|secret|token|api_?key|authorization|bearer|ssn|id_?number|national_?id|credit_?card|card_?number|cvv|private_?key)'; then
    note "$f" "$n" "log-sensitive (a log or print call names a sensitive variable)"
  fi
done < "$TMP"
if [ -n "$BAD" ]; then
  echo "pii: FAILED - personal or sensitive data was added:$BAD" >&2
  echo "pii: use invented values, or on that line add: kit-pii-ok: <a reason of at least 5 words>; allowed email patterns go in .claude/pii-allow" >&2
  exit 1
fi
echo "pii: no personal data or sensitive log line added"
exit 0
