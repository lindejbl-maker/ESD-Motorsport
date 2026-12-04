---
name: project-esd-motorsport-context
description: What this repo is (static GCP-hosted site + AI Governance Kit 2.26.1) and which review findings recur in its Kit config and site reformat reviews
metadata:
  type: project
---

ESD Motorsport is a static marketing site (index.html, styles.css, script.js, assets/) with no backend. It deploys to GCP
(no deploy config in repo as of 2026-12-04; likely GCS bucket or Firebase Hosting). AI Governance Kit 2.26.1 was installed on
2026-12-04 and merged to main via PR #1. From branch agent/enable-test-and-quality-checks (2026-12-04) the site gained
package.json, vitest unit tests (tests/script.test.js loads index.html into jsdom), Playwright e2e, ESLint, Prettier
(.prettierrc.json: singleQuote, printWidth 140) and Stryker; landed in several commits, Prettier reformat first.
Kit scripts are vendor files (doctor reports no drift); project-specific review surface is .gitignore, .claude/.kit-decisions,
.claude/infra-gate*.patterns, .claude/defect-density.config.json, .claude/kloc-extensions, .claude/settings.json, CLAUDE.md.

**Why:** a static site has no owner/tenant boundary, so OWASP A01/A10 are N/A for config-only changes. Kit installs touch
security-sensitive paths (security-paths, security-sensitive.sh, ci-checks examples), so the OWASP top10 scorecard is always required.
A site-only change (html/css/js) leaves security-sensitive.txt empty: no OWASP lines then.

**How to apply:** For Prettier HTML reformats, the risky spots are whitespace-sensitive inline content: check that inline
anchors/buttons with an svg + text keep `></svg\n>Text</a\n>` style (no whitespace added into accessible names / inline gaps),
and that script.js/tests do not read textContent of reflowed elements (as of 2026-12-04 they only read #year, .lb-count,
.form-status, #name-error, all JS-set). Pre-existing (not a diff issue): script.js status.innerHTML interpolates the wa.me url
(user text is encodeURIComponent'd, so attribute-safe).
For infra-gate pattern edits, test each regex against: gcloud release tracks (`gcloud beta run deploy`),
leading global flags (`gcloud --project=x ...`, `bq --location=EU rm`, `kubectl -n x delete`, `pulumi -C dir up`,
`firebase --project p deploy`), combined short flags (`gsutil rsync -rd`), inverse verbs (`billing projects unlink`),
non-delete destructive verbs (`destroy`, `disable`, `gsutil iam ch allUsers`, `gsutil lifecycle set`), and COMMAND ALIASES
(gsutil rm = del/delete/remove; gsutil rb = rmdir/deletebucket/removebucket(s)). Every line must use `\btool\b.*`, not
`\btool\s+sub`. Patterns are matched with `grep -qiE` on the command (plus a quote-stripped copy). For .gitignore, rlog
rotates `.claude/.recorder.log` to `.recorder.log.1` (keep both the plain and the `*` line: the Kit's doctor requires the
plain one). scripts/count-kloc.sh is a locally OWNED copy (see .claude/kit-local-owned) that excludes `.claude`.
