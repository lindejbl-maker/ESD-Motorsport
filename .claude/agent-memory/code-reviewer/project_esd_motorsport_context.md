---
name: project-esd-motorsport-context
description: What this repo is (static GCP-hosted site + AI Governance Kit 2.26.1) and which review findings recur in its Kit config
metadata:
  type: project
---

ESD Motorsport is a static marketing site (index.html, styles.css, script.js, assets/) with no package.json, no tests and no
backend. It deploys to GCP (no deploy config in repo as of 2026-12-04; likely GCS bucket or Firebase Hosting). AI Governance
Kit 2.26.1 was installed on 2026-12-04 and merged to main via PR #1 (merge commit 4d57bec, branch since deleted); its
commits each passed review, with Warnings fixed or logged in .claude/defects.jsonl.
Kit scripts are vendor files (doctor reports no drift); project-specific review surface is .gitignore, .claude/.kit-decisions,
.claude/infra-gate*.patterns, .claude/defect-density.config.json, .claude/kloc-extensions, .claude/settings.json, CLAUDE.md.

**Why:** a static site has no owner/tenant boundary, so OWASP A01/A10 are N/A for config-only changes. Kit installs touch
security-sensitive paths (security-paths, security-sensitive.sh, ci-checks examples), so the OWASP top10 scorecard is always required.

**How to apply:** For infra-gate pattern edits, test each regex against: gcloud release tracks (`gcloud beta run deploy`),
leading global flags (`gcloud --project=x ...`, `bq --location=EU rm`, `kubectl -n x delete`, `pulumi -C dir up`,
`firebase --project p deploy`), combined short flags (`gsutil rsync -rd`), inverse verbs (`billing projects unlink`),
non-delete destructive verbs (`destroy`, `disable`, `gsutil iam ch allUsers`, `gsutil lifecycle set`), and COMMAND ALIASES
(gsutil rm = del/delete/remove; gsutil rb = rmdir/deletebucket/removebucket(s)). Every line must use `\btool\b.*`, not
`\btool\s+sub` (round 2 still had `\bgcloud\s+storage\b`). Patterns are matched with `grep -qiE` on the command (plus a
quote-stripped copy). For .gitignore, rlog rotates `.claude/.recorder.log` to `.recorder.log.1` (keep both the plain and the
`*` line: the Kit's doctor requires the plain one). scripts/count-kloc.sh is a locally OWNED copy (see .claude/kit-local-owned)
that excludes `.claude` (cloc `--exclude-dir` and the `find` fallback), so the generated dashboard page and the per-agent
worktrees under `.claude/worktrees/` are not counted even though html and css are in kloc-extensions.
