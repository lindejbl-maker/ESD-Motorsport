---
name: project-esd-motorsport-context
description: What this repo is (static GCP-hosted site + AI Governance Kit 2.26.1) and which review findings recur in its Kit config
metadata:
  type: project
---

ESD Motorsport is a static marketing site (index.html, styles.css, script.js, assets/) with no package.json, no tests and no
backend. It deploys to GCP (no deploy config in repo as of 2026-12-04; likely GCS bucket or Firebase Hosting). AI Governance
Kit 2.26.1 was installed on branch agent/install-governance-kit (reviewed twice 2026-12-04, both PASS with Warnings).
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
quote-stripped copy). For .gitignore, rlog rotates `.claude/.recorder.log` to `.recorder.log.1`. count-kloc.sh walks the
whole repo incl. `.claude/`, so with html in kloc-extensions a generated `.claude/dashboard/index.html` gets counted.
