#!/bin/bash
# Sourced by require-review.sh and require-push-approval.sh (not run directly).
#
# Decides whether a command's `git ... <subcommand>` invocations all target a
# DIFFERENT repository than the one this project lives in, so that a commit or
# push in some other repo is not judged against THIS repo's review marker or
# push approval (which can never match another repo's staged diff or HEAD).
#
#   git_cmds_all_foreign <command> <subcommand> <hook-cwd> <gate-opts-regex>
#     returns 0 ONLY if EVERY `git [opts] <subcommand>` in <command> is
#     positively resolved to a repository whose common git dir differs from
#     this project's. Anything unresolvable returns 1, and the gate applies.
#     <gate-opts-regex> MUST be the gate's own GIT_OPTS: the invocations are
#     enumerated with exactly the regex the gate triggered on, so no invocation
#     the gate matched can go unexamined (a narrower regex here once let
#     `git -C /other commit; git -c "user.name=A<TAB>B" commit` through).
#
# FAILS CLOSED. It never exempts on a guess:
#   - GIT_DIR / GIT_WORK_TREE / --git-dir / --work-tree and friends: gated
#   - `-C` paths must be ABSOLUTE and contain only [[:alnum:]] / . _ + , @ % : = -
#     and quoted spaces (relative paths depend on a cwd that `cd` or the harness
#     may have changed; quotes, $ ` ~ globs \ ; & | etc. mean the shell sees a
#     different path than we would): gated
#   - with no -C, the hook-reported cwd must be a foreign repo AND the command
#     must not contain a cd (any form: `cd x`, `cd;`, `cd<newline>`...),
#     pushd, popd or chdir: otherwise gated
#   - an invocation containing ; & | ( ) < > ` $ \ , or a quote anywhere except
#     around a -C value (e.g. a quoted -c value): gated, since the regex match
#     may then span several commands or split words differently from the shell
#   - more than 20 invocations, or one over 4096 chars: gated
#   - a path that is not a git repo, or does not exist: gated
#   - a repo located INSIDE this project's work tree (nested repo, submodule),
#     or whose git dir / work tree is inside it: gated (that is project code)
#   - push only: a repo sharing a remote with this project, or a command naming
#     one of this project's remotes, is gated (it pushes to OUR remote)
# Repositories are compared by canonical `--git-common-dir`, so a linked
# worktree, a symlink, or a gitfile pointing into this project all still count
# as THIS project.
#
# Not a security boundary against deliberate obfuscation (e.g. a shell function
# named git, `export "GIT_"DIR=...`, eval); like the gates themselves this is a
# forcing function for honest mistakes.
#
# Only short strings go through bash string operators here: bash 3.2's
# substitutions are superlinear on big inputs and a timed-out hook does not
# block. The (possibly huge) command is only ever handed to grep and `case`.

# -C <value> as a whole shell word: the trailing ([[:space:]]|$) stops a quoted
# value from matching a prefix of `"/a b"x` (which the shell reads as `/a bx`).
_GS_C_RE='(^|[[:space:]])-C[[:space:]]+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^[:space:]]+)([[:space:]]|$)'

# canonical absolute common git dir of <dir>, or nothing
_gs_common() {
  local d=$1 c
  [ -d "$d" ] || return 0
  c=$(git -C "$d" rev-parse --git-common-dir 2>/dev/null) || return 0
  [ -n "$c" ] || return 0
  case $c in /*) ;; *) c="$d/$c" ;; esac
  ( cd "$c" 2>/dev/null && pwd -P )
}

# canonical work tree top of <dir>, or nothing (bare repo, not a repo)
_gs_top() {
  local t
  t=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 0
  [ -n "$t" ] || return 0
  ( cd "$t" 2>/dev/null && pwd -P )
}

# remote URLs of the repo at <dir>, normalized to their last two path parts,
# lowercased (git@host:Owner/Repo.git, https://host/owner/repo -> owner/repo)
_gs_remote_keys() {
  local k u
  git -C "$1" config --get-regexp '^remote\..*\.(push)?url$' 2>/dev/null |
  while read -r k u; do
    [ -n "$u" ] || continue
    u=$(printf '%s' "$u" | tr '[:upper:]' '[:lower:]')
    u=${u%/}; u=${u%.git}; u=${u%/}
    u=${u//:/\/}
    printf '%s\n' "${u#"${u%/*/*}"/}"
  done
}

git_cmds_all_foreign() {
  local cmd=$1 sub=$2 base=$3 opts=$4 proj ptop pkeys m n=0 dir rest arg first has_cd=0 t x
  [ -n "$opts" ] || return 1
  proj=$(_gs_common "$PWD")
  [ -n "$proj" ] || return 1
  ptop=$(_gs_top "$PWD")
  [ -n "$ptop" ] || return 1

  case $cmd in
    *GIT_DIR*|*GIT_WORK_TREE*|*GIT_COMMON_DIR*|*GIT_INDEX_FILE*|*GIT_NAMESPACE*|*--git-dir*|*--work-tree*|*--namespace*) return 1 ;;
  esac
  # any `cd` word, whatever follows it (`cd x`, `cd;`, `cd&&`, `cd` + newline,
  # bare `cd` = $HOME), plus pushd/popd/chdir. Over-matching only gates more.
  case $cmd in
    cd|cd[![:alnum:]_-]*|*[![:alnum:]_-]cd|*[![:alnum:]_-]cd[![:alnum:]_-]*|*pushd*|*popd*|*chdir*) has_cd=1 ;;
  esac
  case $base in /*) ;; *) base="" ;; esac
  [ -n "$base" ] && [ ! -d "$base" ] && base=""

  if [ "$sub" = push ]; then
    # a push naming one of OUR remotes goes to our remote, whatever repo it runs in
    pkeys=$(_gs_remote_keys "$PWD")
    if [ -n "$pkeys" ] && grep -qiF -- "$pkeys" <<<"$cmd"; then return 1; fi
  fi

  while IFS= read -r m; do
    n=$((n + 1))
    [ "$n" -le 20 ] || return 1
    [ "${#m}" -le 4096 ] || return 1
    # One match must be ONE git invocation. A control operator, substitution or
    # escape inside it means the regex spanned more than one command or code we
    # cannot see through: `-c "x=$(git commit)"`, `-c "a\"b" -C /other x; git -c "y" commit`.
    case $m in *[\;\&\|\(\)\<\>\`\$\\]*) return 1 ;; esac
    rest=$m
    dir=""
    first=1
    while [[ $rest =~ $_GS_C_RE ]]; do
      arg=${BASH_REMATCH[2]}
      # quotes OUTSIDE a -C value mean our word split may not be the shell's:
      # `-c a" -C /other "b <sub>` is ONE -c value, then <sub> runs in the cwd
      x=${rest%%"${BASH_REMATCH[0]}"*}
      case $x in *[\"\']*) return 1 ;; esac
      rest=${rest#*"${BASH_REMATCH[0]}"}
      case $arg in
        \"*\") arg=${arg#\"}; arg=${arg%\"} ;;
        \'*\') arg=${arg#\'}; arg=${arg%\'} ;;
      esac
      # whitelist: anything else (quotes, $ ` ~ globs \ ; & | < > ( ) # ! ...)
      # means the shell may resolve a different path than the literal we test
      case $arg in
        ""|*[![:alnum:]/._\ +,@%:=-]*) return 1 ;;
      esac
      if [ "$first" -eq 1 ]; then
        case $arg in /*) dir=$arg ;; *) return 1 ;; esac   # first -C must be absolute
        first=0
      else
        case $arg in /*) dir=$arg ;; *) dir="$dir/$arg" ;; esac
      fi
    done
    case $rest in *[\"\']*) return 1 ;; esac
    if [ -z "$dir" ]; then
      # no -C: the command runs in the session cwd, which cd/pushd could have changed
      [ "$has_cd" -eq 0 ] || return 1
      [ -n "$base" ] || return 1
      dir=$base
    fi
    t=$(_gs_common "$dir")
    [ -n "$t" ] || return 1
    [ "$t" != "$proj" ] || return 1
    # a nested repo / submodule inside this project is still project code
    for x in "$(cd "$dir" 2>/dev/null && pwd -P)" "$t" "$(_gs_top "$dir")"; do
      case $x in "$ptop"|"$ptop"/*) return 1 ;; esac
    done
    if [ -n "$pkeys" ]; then
      # captured, not piped into grep -q: under pipefail the SIGPIPE'd producer
      # would turn a match into "no match" (fail open)
      x=$(_gs_remote_keys "$dir")
      if [ -n "$x" ] && grep -qxF -- "$pkeys" <<<"$x"; then return 1; fi
    fi
  done < <(printf '%s\n' "$cmd" | grep -oiE "\\bgit\\s+(${opts}\\s+)*${sub}\\b")

  [ "$n" -gt 0 ]
}
