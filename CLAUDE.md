
## Security review policy

Security-sensitive changes (the paths listed in `.claude/security-paths`: auth, sessions, tokens, crypto,
permissions, migrations, infrastructure, CI workflows, dependency manifests, key and env files) get extra scrutiny:
- Before building a new endpoint, role, data store, integration, file upload or use of cryptography, write a short
  threat note in `docs/security/<change>.md` from `THREAT_NOTE_TEMPLATE.md`: what is protected, who can reach it,
  what could go wrong, what stops it. It takes minutes, and it is what the reviewer checks the code against.
- The reviewer lanes review such a change (the security lane as an attacker would) and end with
  `SECURITY-VERDICT: PASS` or `FAIL`; the harness records no review for it without that line. Never write a review marker yourself.
- `scripts/check-security-patterns.sh` refuses added lines with classic insecure patterns (certificate checks off,
  `shell=True`, a wildcard IAM action, `0.0.0.0/0`, `eval`, ...). If a line is genuinely safe, put
  `kit-security-ok: <a reason of at least 5 words>` on it; do not reword the code to slip past the pattern.
- Do not turn off certificate verification, widen a policy or open a port to the world to make something work: ask the user.

## Agent Topology — models

- **Main agent: Opus 5.5.** Drives the session (set via `/model`).
- **Dev subagents: Sonnet 5.5, max 10 concurrent.** Spawn with `model: sonnet`
  explicitly — they otherwise inherit the main model. Give each one its own git
  worktree (`isolation: "worktree"`), so no two agents share a working tree or index.
  Hand out disjoint files: two writers never touch the same files. The limit is
  this instruction, not a harness setting; nothing enforces it.
- **Code reviewers: three reviewer lanes, each a SEPARATE read-only Opus 5.5 agent, max 3
  concurrent** — `code-reviewer` (correctness), `code-reviewer-security` (security) and
  `code-reviewer-tests` (tests), defined in `.claude/agents/` and each pinned
  `model: claude-opus-5-5`. `.claude/review-lanes` lists the required lanes (one per line:
  correctness, security, tests). Never use a differently named agent, because the review
  recorder only fires for these agent types. None of them is one of the ten dev subagents.
  The lanes apply to commits only: the PR review before a merge is recorded for `code-reviewer`
  alone (see the PR workflow policy).
- **Worktree agents do not commit.** Every Kit hook runs against `$CLAUDE_PROJECT_DIR`,
  the main working tree: the reviewer is only ever given the main tree's staged diff, and
  the review marker is only recorded for it. So a dev subagent works and tests in its
  worktree, then its change is brought into the main working tree (cherry-pick or
  merge), staged there, reviewed by the three reviewer lanes, and committed from the main tree.
  A commit made inside a worktree is blocked by that worktree's own pre-commit hook; do
  not work around it (a human can record a review there with
  `scripts/record-review.sh --by-human`).
- **The lanes share one marker, written only when every lane has passed.** After staging,
  start all three lane agents in ONE message so they run in parallel on the same staged
  diff. The recorder keeps a per-lane record in `.claude/.review-lanes.d/` and writes the
  commit marker only when every lane listed in `.claude/review-lanes` has a PASS for the
  same diff; one lane's PASS on its own never writes it. A FAIL in any lane (or a lane that
  ends without a verdict) voids every lane's record: fix the findings, re-stage and run all
  three lanes again, so a later PASS cannot hide an earlier FAIL. The lane records are
  one-shot, like the marker: the post-commit hook removes them. Do not run lanes on
  different diffs at the same time.
- **Never set `CLAUDE_CODE_SUBAGENT_MODEL` (or `CLAUDE_CODE_SUBAGENT_MODEL_FORCE`).**
  Per the Claude Code subagent docs, `_FORCE=1` overrides every subagent's
  frontmatter — including the reviewer's Opus pin — and the plain variable
  silently picks the model for any subagent that names none. Keep both unset.
- **Pins do not update themselves, and do not assume a bad pin errors.** The Claude
  Code docs say an organisation allowlist substitutes another model for a blocked one
  (a blocked family alias gets the newest allowed version; any other blocked value runs
  on the inherited model) and that a failed request can fail over to a configured
  fallback; they do not say what a misspelled or nonexistent ID in a subagent's `model:`
  does. So a stale, mistyped or blocked pin may quietly put the mandatory code reviewer
  on a different model. When a newer Opus or Sonnet ships, bump all three agent files
  (`code-reviewer.md`, `code-reviewer-security.md`, `code-reviewer-tests.md`) and this section
  together and raise `.claude/model-pins.floor`; `scripts/check-model-pins.sh`
  exits non-zero when the pin or these versions fall behind it (the pre-commit
  hook and `scripts/ci-local.sh` run it). After changing a pin,
  confirm the reviewer's model on its `/tasks` row while it runs.

## Code review policy

All code changes go through the reviewer lanes (`code-reviewer`, `code-reviewer-security`,
`code-reviewer-tests`) before commit. Stage the change, then delegate to all three lanes
in one message, after any Edit or Write.
A PreToolUse hook blocks `git commit` when no matching review is on record —
if you hit that block, run the reviewer lanes rather than working around it.

The review marker is **one-shot**: a git `post-commit` hook deletes
`.claude/.review-pass` after a successful commit, so every commit needs its
own review. Don't expect a marker to carry over. A commit that fails leaves
the marker in place.

The reviewers only report; they never edit your code. If any lane returns FAIL (or reports
Critical issues), fix them yourself, re-stage, and run all three lanes again.

Never write, edit or delete the review marker (`.claude/.review-pass`), its proof or the
lane records (`.claude/.review-lanes.d/`) yourself, and never run `scripts/record-review.sh`.
The harness records a review when every lane has finished with a PASS verdict on the same
staged diff; a hook blocks anything else. `.claude/review-lanes` is a gate file: ask the
user before changing it. If the gate blocks you, run the reviewer lanes — or tell the user,
who can record a review from a terminal with `scripts/record-review.sh --by-human`.

## Defect density policy

Every Critical/Warning a reviewer lane reports is logged by the review
recorder from the reviewer's `DEFECT:` lines (the reviewers have no shell): do
not log those again by hand. Every production incident you log yourself:
`scripts/log-defect.sh --severity ... --class ... --files ... --source incident`.
Name the bug's CLASS (see DEFECT_DISCIPLINE.md Rule 1), not just the instance.

Defect density (`scripts/defect-density.sh`) is reported on every PR for
visibility — it never blocks a PR, only a release. Releases are gated on
**field defects only** (`--source incident,prod`, the script's default —
review catches are a leading indicator, not the release-gate number, per
QUALITY_STANDARD.md §7): `scripts/require-release-density.sh` blocks
tagging/publishing a release unless `defect-density.sh --enforce` has passed
for the current defect log. The threshold in
`.claude/defect-density.config.json` is a ratchet — lower it as the codebase
matures, never raise it without a comment explaining why.

Releases are ALSO gated on trend: `scripts/require-trend-audit.sh` blocks a
release if density isn't trending toward target over the last 3 releases
(`scripts/density-trend-audit.sh`), unless a written override — an actual
reason, not just "ok" — is on record at
`.claude/.trend-audit-override-<hash-of-density-history.jsonl>`. If you hit
this block: run `scripts/density-trend-audit.sh` yourself, read the output,
and ask the user whether to proceed and why — don't write a placeholder
override just to get past the gate.

## Push policy

This repo requires explicit, per-push confirmation before `git push` to the
remote. A general "yes, push things" earlier in the conversation does not
count — re-confirm every time, especially after a compacted summary.

A PreToolUse hook blocks `git push` unless `.claude/.push-approved` exists
and contains the current `HEAD` SHA (write it only after the user's explicit
go-ahead: `git rev-parse HEAD > .claude/.push-approved`). A git `pre-push`
hook enforces the same check as the real boundary. If you hit either block,
that means push wasn't actually confirmed — go back and ask, don't work
around it.

The approval is **one-shot**: the `pre-push` hook deletes
`.claude/.push-approved` as soon as it lets through a push of the approved SHA
(an already-up-to-date push sends no refs and consumes nothing). git has no
post-push hook, so that also happens for `git push --dry-run` and for a push
the remote later rejects. Write the approval in its own command right before
the one push the user approved (not in the same command: the gate checks
before the push runs), and re-confirm before the next. A push that skips git
hooks (`--no-verify`, a `core.hooksPath` override) never reaches `pre-push`,
so the PreToolUse gate consumes the approval for it instead.

## PR workflow policy

Work happens on feature branches (`agent/<short-slug>`), not direct commits
to `main`. Feature branches push freely, no confirmation needed. Opening a
PR: `scripts/pr-open.sh <base> <title> [body]`.

Before merging: delegate to the `code-reviewer` subagent against the PR's
actual diff (`scripts/pr-diff.sh <pr-number>`), not just the local working
tree. A PASS verdict is recorded by the harness as `.claude/.pr-review-pass-<PR#>`
(the PR's head SHA); never write that marker yourself. A commit pushed after the
review invalidates it: re-run the reviewer.

Clean review does not authorize merging by itself — merging needs its own
fresh confirmation: ask the user to confirm merging *this specific PR* in
*this turn*, then write `.claude/.merge-approved-<PR#>` with the same head
SHA. A PreToolUse hook blocks the merge call unless both markers exist and
match; branch protection on the remote is the real boundary.

Both merge markers are **one-shot**: the gate deletes
`.pr-review-pass-<PR#>` and `.merge-approved-<PR#>` the moment it allows the
merge, before the merge runs (and blocks if it cannot), so a merge that then
fails still uses them up. One merge per command, and each merge needs its own
review and its own confirmation.

## Infra change policy

Destructive infrastructure commands (see `.claude/infra-gate.patterns` for
this project's exact list — Terraform apply/destroy, cloud delete calls,
billing changes, prod migrations, prod registry pushes) require the user's
explicit, command-specific confirmation in the current turn. A prior general
go-ahead does not count — re-confirm every distinct command.

A PreToolUse hook blocks any matching command unless
`.claude/.infra-approved-<hash-of-that-exact-command>` exists. This is a
soft, agent-facing nudge, not the real boundary — see infra-gate-kit.md §5
for this project's actual provider-side protection.

Approvals are **one-shot**: when the gate allows a command it deletes that
command's `.infra-approved-<hash>` marker (and any
`.infra-plan-reviewed-<hash>`) before the command runs. Running the same
command again, including a retry after it fails, needs a fresh, explicit
confirmation.
