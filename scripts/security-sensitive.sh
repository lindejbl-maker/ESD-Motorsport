#!/bin/bash
# Prints the staged files that touch security-sensitive areas, one per line (nothing if none). Deleted files count: removing a
# workflow or an auth module is a security-relevant change too, and a rename lists both names (--no-renames: the old path is a deletion).
# "Sensitive" is defined by .claude/security-paths: one extended regex per line (# comments), each
# matched case-insensitively against the file's path. The code-reviewer runs this; when it prints
# anything, the reviewer must do the security review below and end with a SECURITY-VERDICT line, and
# the harness records no review without one (scripts/record-review.sh). Editing the list asks the user.
# With nothing staged and KIT_BASE_REF set (a CI job), it lists the files changed since that ref, up to KIT_HEAD_REF
# (default HEAD): set both to look at a PR (KIT_BASE_REF=origin/main KIT_HEAD_REF=origin/<branch>) while another branch is checked out.
# Exit: 0 (a missing list means nothing is sensitive); 2 when KIT_BASE_REF or KIT_HEAD_REF is set but is not a commit, or when git or grep fails.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || exit 0
[ -r .claude/security-paths ] || exit 0
PATS=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' .claude/security-paths | grep -v '^$' || true)
[ -n "$PATS" ] || exit 0
# a ref that is set but is not a commit must not read as "nothing is sensitive" (that would silently drop the security review)
for r in "${KIT_BASE_REF:-}" "${KIT_HEAD_REF:-}"; do
  [ -z "$r" ] || git rev-parse -q --verify "${r}^{commit}" >/dev/null 2>&1 || { echo "security-sensitive: '$r' (KIT_BASE_REF / KIT_HEAD_REF) is not a commit here, so the list of sensitive files cannot be computed" >&2; exit 2; }
done
# Names are read NUL-separated (-z): git never quotes them (a quoted "auth/\303\251.py" would not match the anchored
# patterns). Byte-wise (LC_ALL=C): GNU grep in a UTF-8 locale drops a line that holds
# bytes it cannot decode, so a non-UTF-8 name would vanish from the list. A failing git or grep is exit 2, never "nothing is sensitive".
export LC_ALL=C
TD=$(mktemp -d "${TMPDIR:-/tmp}/kit-ss.XXXXXX") || { echo "security-sensitive: cannot make a temporary folder, so the list of sensitive files cannot be computed" >&2; exit 2; }
trap 'rm -rf "$TD"' EXIT
ssfail() { echo "security-sensitive: $1, so the list of sensitive files cannot be computed" >&2; exit 2; }
if ! git diff --cached --quiet 2>/dev/null; then
  git diff --cached --name-only -z --no-renames --diff-filter=ACMRTD > "$TD/names" 2>/dev/null || ssfail "git diff failed"
elif [ -n "${KIT_BASE_REF:-}" ]; then
  git diff --name-only -z --no-renames --diff-filter=ACMRTD "$KIT_BASE_REF"..."${KIT_HEAD_REF:-HEAD}" > "$TD/names" 2>/dev/null || ssfail "git diff failed for $KIT_BASE_REF...${KIT_HEAD_REF:-HEAD} (no merge base, or a shallow clone?)"
else
  exit 0
fi
grep -zEif <(printf '%s\n' "$PATS") "$TD/names" > "$TD/hits" 2>/dev/null; rc=$?
[ "$rc" -le 1 ] || ssfail "grep failed (status $rc)"
tr '\000' '\n' < "$TD/hits"
exit 0
