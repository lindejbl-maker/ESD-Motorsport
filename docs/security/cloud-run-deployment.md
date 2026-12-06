# Threat note: production deployment on Google Cloud Run

- **Change:** adds `deploy/` (Dockerfile and nginx config for the production image), a header-parity check, and deploys the static site to a new Google Cloud project (`esdmotorsport-prod`, region africa-south1) as a public Cloud Run service, with the image in Artifact Registry, billed to the owner's billing account.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-05
- **Status:** reviewed (see section 9); owner acceptance not recorded; superseded by `firebase-hosting.md`; the Cloud Run service this note describes was deleted on 2026-12-05; this note is kept as a historical record

## 1. What is protected

- The public marketing site's integrity: visitors must get the real pages, not altered ones (no defacement, no injected script).
- The cloud project and its billing account: nobody else should be able to deploy, change settings or run up cost.
- Data class: public content only. The service stores no data, has no database, no secrets and no user accounts. The contact flow opens WhatsApp client-side; nothing is sent to the service.

## 2. Who can reach it

- Anyone on the internet can read the site (`allUsers` invoker is required for a public site). That is intended.
- Only people with IAM roles on the project can change it. The project owner is the deploying Google account. The deploy must not add other IAM members and must not create service account keys (see "Deploy requirements").
- The container runs as a dedicated service account with no project roles, not the Compute Engine default account (which often holds Editor). Code running in the container therefore cannot use the metadata server to change the project or spend money.

## 3. Trust boundaries and data flow

- Visitor browser -> Google front end (TLS) -> Cloud Run container (nginx, non-root, content owned by root). Fonts load from Google Fonts in the visitor's browser; the CSP allows only that origin.
- Deploy path: developer machine -> local `docker build` -> push to Artifact Registry -> Cloud Run revision. Credentials stay in the developer's gcloud login; none are written to the repo.

## 4. What could go wrong

- Missing or weaker headers than the scanned test copy -> the production nginx.conf keeps the same policy lines; verify with the headers and TLS checks against the live URL after deploy.
- Config drift between the scanned test copy and production -> `.claude/ci-checks.d/12-prod-header-parity.sh` fails the commit unless the production nginx config is identical to the test config with its X-Test-Env line replaced in place by the HSTS line (position matters, because nginx drops inherited headers inside a location that sets its own), and the production Dockerfile is identical to the test one apart from the config path. Comments, blank lines and indentation are ignored, but only because the check first refuses every input where it and the real parsers could disagree about what a comment is: any byte outside printable ASCII, tab or newline (so no carriage returns, form feeds or Unicode spaces); backslashes and any quote that is not a well-formed double-quoted word in the nginx configs (so no string can span lines); and Dockerfile comment lines containing `=` (parser directives) or heredocs. Header names are matched case-insensitively. This is a guard against accidental or careless drift, tested with 25 mutations, not a proof against a determined committer: the backstop is the review of any change to these files plus the post-deploy check of the live headers. The check reads the working tree, so run it on a clean tree before deploying.
- Cost abuse (traffic flood) -> see "Deploy requirements": instance cap, small memory, explicit concurrency and a billing budget alert.
- Unwanted access to the project -> least privilege per "Deploy requirements"; owner account protected by 2-step verification (owner's responsibility).
- Vulnerable base image -> pinned by digest in `deploy/Dockerfile`; rebuild and redeploy with a newer digest on purpose to pick up patches.
- Public service is meant to be public: `allUsers` invoker is a deliberate IAM grant, recorded here.

### Deploy requirements

The commands that deploy this must do all of the following; this note is only true if they do:

- Build the image with `docker build --platform linux/amd64 -f deploy/Dockerfile .` and deploy that exact image from Artifact Registry; never use the source-based deploy, which would bypass `deploy/Dockerfile` and the parity check.
- Run the Cloud Run deploy with `--region=africa-south1 --port=8080 --max-instances=3 --concurrency=80 --memory=256Mi` and `--service-account=esd-site-run@esdmotorsport-prod.iam.gserviceaccount.com`, where that service account is created with no roles.
- Grant `allUsers` the `roles/run.invoker` role on this one service only, never at project level.
- Keep the Artifact Registry repository private: no `allUsers` reader binding.
- Create no service account keys. Deploys use the owner's own `gcloud auth login`. No key or credential file goes into the repo.
- Add no IAM members besides the owner.
- Create a billing budget alert for the project. Done 2026-12-05: "ESDMotorsport monthly budget", USD 10 a month, scoped to this project only, alerts at 50%, 90% and 100% to the billing account admins. It alerts only; it does not stop spending. The instance cap limits compute cost, but per-request and network egress charges still grow with traffic, so the alert is the signal to act (lower max-instances or add Cloud Armor).
- After deploy, check headers (including HSTS) and TLS on the live https URL.

## 5. Abuse cases

- Attacker floods the URL: capped instances limit compute cost, but request and egress charges still grow; the budget alert is the signal, and Cloud Armor is the next step if traffic becomes hostile.
- Attacker tries script injection: CSP `script-src 'self'`, no inline script, nosniff, frame-ancestors none.
- Attacker with a leaked owner login: out of scope for the repo; enable 2-step verification.

## 6. Dependencies and infrastructure

- Base image `nginxinc/nginx-unprivileged:1.28-alpine`, pinned by digest. Google Cloud: Cloud Run, Artifact Registry. No new npm dependencies.

## 7. Knowingly accepted

- Public invoker access (required for a public website).
- HSTS without `includeSubDomains` or preload for now; revisit when a custom domain is attached.

## 8. Open questions

- Custom domain and its DNS: not part of this change. Cloud Run domain mappings are not available in every region; check africa-south1 before planning one, otherwise a load balancer is needed.

## 9. Review

Recorded 2026-12-05 from the review history. This section is a factual record; it is not the review marker the Kit's gates read.

- **Reviewer:** the `code-reviewer` agent (pinned to `claude-opus-5-5` in `.claude/agents/code-reviewer.md`), reviewing as an attacker, with the verdict recorded by the review recorder. No record here confirms which model actually ran.
- **Change reviewed:** PR #7 (merge commit `5f1ce67`): the production image, the header-parity check and this note. Six review rounds on the staged diff: five found weaknesses (the first in this note's controls and config drift, the later ones mostly in the parity check) and the sixth returned PASS with no Critical or Warning findings, as the PR body states. The PR review on head `ccd1f19` also returned PASS. The 12 review-caught defects are logged in `.claude/defects.jsonl` (entries 28 to 39, committed in PR #8).
- **Later edits:** PR #9 added the budget-alert line and corrected an overclaim about what the instance cap limits (compute cost, not request or egress charges). Two review rounds: the first returned a security-verdict FAIL for that overclaim (logged as a Warning, entry 40), and the second returned PASS.
- **Not recorded here:** the post-deploy header and TLS check of the live Cloud Run URL. Nothing in this note proves it was done.
- **Known limit:** the parity check guards against accidental drift, not a determined committer (see section 4).
- **Superseded by:** `firebase-hosting.md`. Production moved to Firebase Hosting; the Cloud Run service was deleted on 2026-12-05, and its registry repository and service account on 2026-12-06 (see section 8 of `firebase-hosting.md`). This note no longer describes a live origin.
- **Owner acceptance:** not recorded. Adrian Linde to confirm.
