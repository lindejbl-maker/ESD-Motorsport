#!/bin/bash
# Fails when a file that should never be committed is tracked or staged: real .env files, private
# keys, keystores, Terraform state, cloud credential files. Examples are fine (.env.example,
# .env.sample, .env.template, .env.dist). It reads git's index, so at commit time it sees newly
# staged files, and at any other time every tracked file.
# Exceptions: .claude/secret-files.allow, one shell glob per line (matched against the whole path),
# # comments allowed. Editing that file asks the user.
# If a hit was ever pushed, removing it is not enough: rotate the secret.
# Exit: 0 clean - 1 found
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "secret-files: not inside a git repository" >&2; exit 1; }
ALLOW=""
[ -r .claude/secret-files.allow ] && ALLOW=$(sed 's/#.*//' .claude/secret-files.allow | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$')
allowed() { # allowed <path>
  [ -n "$ALLOW" ] || return 1
  while IFS= read -r g; do case $1 in $g) return 0 ;; esac; done <<EOA
$ALLOW
EOA
  return 1
}
# Names are matched case-insensitively (a `.ENV` is the same file on a case-insensitive volume, the macOS default).
is_secret_name() { # is_secret_name <base name> <path>: 0 when it looks like a secret file
  local b=$1 f=$2 rc=0
  shopt -s nocasematch
  case $b in
    .env.example|.env.sample|.env.template|.env.dist|*.env.example|*.env.sample|*.env.template) rc=1 ;;
    .env|.env.*|*.env|*.pem|*.p12|*.pfx|*.jks|*.keystore|*.tfstate|*.tfstate.backup) ;;
    id_rsa|id_dsa|id_ecdsa|id_ed25519|.netrc|.pgpass|.htpasswd) ;;
    credentials.json|service-account*.json|serviceAccount*.json|secrets.json|secrets.yml|secrets.yaml) ;;
    *) case $f in .aws/credentials|*/.aws/credentials) ;; *) rc=1 ;; esac ;;
  esac
  shopt -u nocasematch
  return $rc
}
FOUND=""
while IFS= read -r -d '' f; do   # -z: a path git would quote (a non-ASCII byte, a quote, a tab) is matched by its real name
  [ -n "$f" ] || continue
  base=${f##*/}
  is_secret_name "$base" "$f" || continue
  allowed "$f" && continue
  FOUND="$FOUND  $f"$'\n'
done < <(git ls-files -z)
if [ -n "$FOUND" ]; then
  echo "secret-files: these files look like secrets and are tracked or staged:" >&2
  printf '%s' "$FOUND" >&2
  echo "  Fix: git rm --cached <file>, add it to .gitignore, and ROTATE the secret if it was ever pushed." >&2
  echo "  A deliberate exception (a test fixture, a public key) goes in .claude/secret-files.allow." >&2
  exit 1
fi
echo "secret-files: none tracked"
