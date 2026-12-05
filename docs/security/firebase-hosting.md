# Threat note: production hosting on Firebase Hosting

- **Change:** moves production hosting from the Cloud Run service `esd-motorsport` (africa-south1, nginx image) to Firebase Hosting in the existing Google Cloud project `esdmotorsport-prod`. Firebase Hosting serves the static files directly, with the security headers set in `firebase.json`. The custom domain is esdmotorsport.com; the owner's other session reports it is registered outside Google (see section 8; not verified here), with DNS to be pointed at Firebase.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-05
- **Status:** reviewed (see section 9); owner acceptance not recorded; custom domain still to be verified

## 1. What is protected

- The public site's integrity: visitors must get the real pages, not altered ones (no defacement, no injected script).
- The project and its billing: nobody else should be able to deploy, change settings or run up cost.
- The domain: a hijacked domain or DNS zone means a hijacked site, whatever Firebase serves.
- Data class: public only. No data, no secrets, no accounts. The contact flow opens WhatsApp client-side; nothing is sent to the host.

## 2. Who can reach it

- Anyone on the internet can read the site. That is intended.
- Only project IAM members and the owner's own Firebase/Google login can deploy. No CI tokens and no service account keys are created; deploys use the owner's own login.
- Whoever controls the registrar account and DNS zone can redirect the domain (see section 4).

## 3. Trust boundaries and data flow

- Visitor browser -> Google CDN (TLS, managed by Firebase) -> Firebase Hosting (static files). Fonts load from Google Fonts in the visitor's browser; the CSP allows only its two origins (fonts.googleapis.com for styles, fonts.gstatic.com for fonts).
- Deploy path: `scripts/build-hosting-dir.sh` (also the Hosting pre-upload build step) builds `.firebase-public/` from the committed HEAD, containing only `index.html`, `script.js`, `styles.css` and `assets/`; then `firebase deploy --only hosting` uploads it from the owner's machine.

## 4. What could go wrong

- Header drift against the scanned test copy -> `.claude/ci-checks.d/13-firebase-header-parity.sh` compares the headers in `firebase.json` to `test-env/nginx.conf` exactly. Limits: it guards against accidental or careless drift, not a determined committer. The check also pins `hosting.public` and the pre-upload build step. The backstop is PR review of any change to these files plus the live check after deploy (see "Deploy requirements" for what that check does and does not verify).
- HSTS is not in the scanned test copy. Verified live on 2026-12-05, on `esdmotorsport-prod.web.app` only: Firebase Hosting adds exactly one `Strict-Transport-Security: max-age=31556926; includeSubDomains; preload` header, on pages and on 404s. So do not also set one in `firebase.json` (that would duplicate it); check 13 keeps forbidding it. Expected but not yet verified on the custom domain (it is not attached in Firebase yet): re-check by counting the HSTS lines on the apex and on `www` once it does. If the apex serves it, every subdomain of the custom domain is forced to HTTPS by browsers that have seen the header, so no subdomain may be HTTP-only, permanently.
- Wrong files published (`node_modules`, `.git`, `.claude`, notes) -> the publish root is pinned to `.firebase-public` by check 13, and that directory is built from the committed allow-list at HEAD (symlinks refused). Because the Firebase CLI reads `firebase.json` from the working tree, the build step also refuses to run unless the tree is clean, HEAD equals `origin/main` (as last fetched) and check 13 passes, so a deploy cannot carry uncommitted header changes or unmerged site files. Check 13 also forbids `rewrites`, `redirects` and `postdeploy`. The `ignore` list in `firebase.json` is only a second layer for dotfiles and `node_modules`; it does not exclude docs or tests, which is why the pinned publish root matters.
- Domain or DNS takeover -> registrar account with 2-step verification, registrar lock on, renewal date recorded, and only the DNS records Firebase asks for (no extra records, no wildcard). If the DNS host is Cloudflare, the records for Firebase must stay DNS-only (not proxied), so that Firebase terminates TLS and sends the headers verified here; proxying would put another party in front of them and needs its own check. Registrar account security is the owner's responsibility and is not enforced by the repo.
- Cost abuse -> Hosting free-tier limits plus the existing project budget alert (USD 10 a month, alert only). It does not stop spending; request and egress charges still grow with traffic, so the alert is the signal to act.
- Extra permanent origins -> Firebase always also serves the site at `esdmotorsport-prod.web.app` and `esdmotorsport-prod.firebaseapp.com`, with the same headers. The old Cloud Run service must be retired after cutover so there is not a second origin with different configuration (see "Deploy requirements"). The owner confirms the deletion.
- Public by design: the Hosting site is meant to be public; there is no invoker or auth to configure.

### Deploy requirements

This note is only true if the deploy does all of the following:

- Build the directory with `scripts/build-hosting-dir.sh`; never point Hosting at the repo root.
- Run `firebase deploy --only hosting --project esdmotorsport-prod` from a clean tree of the merged `main`.
- Create no `firebase login:ci` token and no service account key. Deploys use the owner's own login. No credential file goes into the repo.
- After deploy, verify the live headers. `.claude/ci-checks.d/36-security-headers.slow.sh` (pointed at the live URL via `.claude/headers-url`, then remove that file) checks presence only (plus that X-Content-Type-Options is nosniff): CSP, Referrer-Policy, some frame protection, and HSTS on https. It does not check other header values, Permissions-Policy, COOP, CORP, duplicates or other paths. So also run `curl -sI` against `/` and a missing path, compare every value with `firebase.json`, and count the `Strict-Transport-Security` lines. Also run testssl and a ZAP baseline against the custom domain once it resolves.
- Add the custom domain only after DNS ownership is confirmed at the registrar.
- Keep TLS managed by Firebase; do not upload a self-managed certificate.
- Retire the Cloud Run service `esd-motorsport` after cutover (owner confirms the deletion).

## 5. Abuse cases

- Attacker floods the site: traffic is served from Google's CDN, so compute is not the issue; request and egress charges can still grow. The budget alert is the signal; no custom WAF is in place.
- Attacker tries script injection: CSP `script-src 'self'`, no inline script, nosniff, frame-ancestors none, all to verify by hand on the live site (see "Deploy requirements").
- Attacker with a leaked owner login or registrar login: out of scope for the repo; 2-step verification on both accounts.
- Attacker takes over a dangling DNS record after the Cloud Run retirement: remove any record that no longer points to Firebase.

## 6. Dependencies and infrastructure

- Firebase Hosting and its CDN in project `esdmotorsport-prod`; the Firebase CLI on the owner's machine; a registrar and DNS host outside Google (see section 8). No new npm dependencies, no server code.

## 7. Knowingly accepted

- A static site on a shared Google CDN.
- No custom WAF.
- The domain is registered outside Google (as reported; see section 8), so its security sits with the registrar.

## 8. Open questions

- Partly answered 2026-12-05 (web.app only): Firebase's HSTS has `max-age=31556926; includeSubDomains; preload` (see section 4); re-verify on the custom domain. The owner does not plan to submit the domain to a browser preload list, but because the header already meets the preload bar and nothing checks who submits, a third party could; treat the "no HTTP-only subdomain" rule as permanent.
- First live verification, 2026-12-05, on https://esdmotorsport-prod.web.app: all seven `firebase.json` headers present with exact values on `/` and on a missing path, one HSTS header; testssl 3.2 grade A+ with no HIGH or worse findings; ZAP baseline 0 failures, 62 passes, 6 informational warnings (cache headers, missing COEP, no SRI on the Google Fonts stylesheet, a comment keyword match in `script.js`). The active ZAP scan was not run against the live site. The raw testssl and ZAP output was written to a session scratchpad and is not stored in the repo, so these numbers rest on the owner's session record; save the output next time. Repeat against the custom domain once it resolves.
- Registrar and DNS host for esdmotorsport.com: the owner's other session reports Cloudflare Registrar with Cloudflare DNS and no records yet. That is not verified here. Cloudflare sets proxy status per record, so each record added for Firebase must be checked to be DNS-only (grey cloud) once added; and Cloudflare Registrar only works with Cloudflare DNS, so if the registrar is confirmed the DNS-only rule in section 4 applies. Confirm the registrar, and confirm 2-step verification and the registrar lock on that account.
- Custom domain not yet attached in Firebase: until it is, nothing in this note has been verified on esdmotorsport.com (headers, HSTS, TLS).
- Keep the Cloud Run service as a fallback for a limited time, or delete it at cutover? A fallback means two origins for that period.

## 9. Review

Recorded 2026-12-05 from the review history. This section is a factual record; it is not the review marker the Kit's gates read.

- **Reviewer:** the `code-reviewer` agent (pinned to `claude-opus-5-5` in `.claude/agents/code-reviewer.md`), reviewing as an attacker, with the verdict recorded by the review recorder. No record here confirms which model actually ran.
- **Change reviewed:** PR #11 (merge commit `edb94d8`). Four review rounds on the staged diff; the final staged round and the PR review on head `5170ac5` returned PASS. Warnings found and fixed along the way (`.claude/defects.jsonl`, entries 41 to 43): the publish root was not pinned by the parity check; the note overclaimed what the live header check verifies; the deploy mixed committed and uncommitted inputs with no deploy-time guard.
- **Later edits:** PR #13 (merge commit `e1b6a2f`) recorded the first live verification and the HSTS finding. Two review rounds: the first found the HSTS result stated more broadly than tested (web.app only; logged as entry 44) and it was fixed; the second returned PASS.
- **First release:** 2026-12-05 to `esdmotorsport-prod.web.app`; the build guard requires HEAD to equal `origin/main`. Live check (session record only; the raw output is not stored): all seven `firebase.json` headers present with exact values on a page and on a 404, one HSTS header; testssl 3.2 grade A+; ZAP baseline 0 failures. Details and limits are in section 8.
- **Known limits:** HSTS is verified on web.app only, not on the custom domain (not yet attached in Firebase); the deploy guard lives in `firebase.json`, so a deliberate local edit can bypass it, and the backstop is PR review; the active ZAP scan was not run against the live site; the raw scan output is not stored in the repo.
- **Still open before this note is closed out:** the custom domain and its re-verification, and retiring the Cloud Run service.
- **Owner acceptance:** not recorded. Adrian Linde to confirm.
