---
name: project-esd-motorsport-context
description: What this repo is (static GCP-hosted site + AI Governance Kit 2.26.1) and which review findings recur in its Kit config, hosting/header-parity and site reformat reviews
metadata:
  type: project
---

ESD Motorsport is a static marketing site (index.html, styles.css, script.js, assets/) with no backend. GCP project
`esdmotorsport-prod`. Production was Cloud Run (deploy/ nginx image, docs/security/cloud-run-deployment.md, budget alert USD 10
verified there); branch agent/firebase-hosting (2026-12-05) moves it to Firebase Hosting (firebase.json public=.firebase-public,
scripts/build-hosting-dir.sh, check .claude/ci-checks.d/13-firebase-header-parity.sh). AI Governance Kit 2.26.1 was installed on
2026-12-04 and merged to main via PR #1. From branch agent/enable-test-and-quality-checks (2026-12-04) the site gained
package.json, vitest unit tests (tests/script.test.js loads index.html into jsdom), Playwright e2e, ESLint, Prettier
(.prettierrc.json: singleQuote, printWidth 140) and Stryker; landed in several commits, Prettier reformat first.
Kit scripts are vendor files (doctor reports no drift); project-specific review surface is .gitignore, .claude/.kit-decisions,
.claude/infra-gate*.patterns, .claude/defect-density.config.json, .claude/kloc-extensions, .claude/settings.json, CLAUDE.md.

**Why:** a static site has no owner/tenant boundary, so OWASP A01/A10 are N/A for config-only changes. Kit installs touch
security-sensitive paths (security-paths, security-sensitive.sh, ci-checks examples), so the OWASP top10 scorecard is always required.
A site-only change (html/css/js) leaves security-sensitive.txt empty: no OWASP lines then. .claude/owasp-lists = top10 only.

**How to apply:** For hosting/header-parity reviews: test-env/nginx.conf is the scanned source of truth; 12-prod-header-parity
compares deploy/, 13 compares firebase.json. Check that parity checks also pin WHAT gets published (firebase.json `hosting.public`,
ignore list does not cover docs/tests/scripts), and that threat notes do not claim 36-security-headers.slow.sh verifies more than
it does (presence of CSP/nosniff/referrer-policy/HSTS-on-https + frame protection only, first header instance only; extra names via
.claude/required-headers). Firebase HSTS: verified 2026-12-05 on esdmotorsport-prod.web.app ONLY (max-age=31556926; includeSubDomains; preload, one
header); custom domain not yet verified, so flag docs that extend it to the custom domain as fact. web.app is itself a preloaded
TLD. Preload header meets hstspreload.org bar, and anyone (not just the owner) can submit a qualifying apex domain.
build-hosting-dir.sh builds site files from `git archive HEAD` but the Firebase CLI reads the WORKING-TREE firebase.json
(headers) and check 13 only runs at commit/CI (no .github/workflows: CI is local only), so check that deploy-time
guards cover a dirty tree / non-main HEAD. As of round 3 (2026-12-05) the guard is the firebase.json `predeploy` hook itself, so
it is self-referential: a working-tree edit dropping predeploy, `firebase deploy --config x`, or `git update-index
--skip-worktree firebase.json` bypass it (flag docs that say "cannot"). Firebase `hosting.source` (frameworks) / multi-site
arrays are not pinned by check 13 beyond the forbidden rewrites/redirects/postdeploy list. No .gitattributes (export-ignore/subst not a concern as of 2026-12-05).
Generated build dirs (.firebase-public/, .firebase/) must be in .gitignore, .prettierignore AND eslint.config.js global
ignores (round 4: lint of the build copy broke pre-commit); check new generated dirs against all three.
For Prettier HTML reformats, the risky spots are whitespace-sensitive inline content: check that inline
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
Defect-log PRs (agent/defect-log-N) only append recorder lines to .claude/defects.jsonl; key order is
date,severity,class,files,source,commit,kloc_at_fix. The `commit` field is HEAD at review time (often the prior merge commit,
not the fix commit), so a mismatch with the reviewed branch's own commit is expected, not a defect. security-sensitive.txt is empty for these.
For PR reviews (`prepare-review.sh --pr N`) security-sensitive.txt is computed from the empty staged diff, so check .claude/security-paths against the PR's files yourself (docs/security/ matches).
