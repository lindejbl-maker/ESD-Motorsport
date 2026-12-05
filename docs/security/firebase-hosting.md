# Threat note: production hosting on Firebase Hosting

- **Change:** moves production hosting from the Cloud Run service `esd-motorsport` (africa-south1, nginx image) to Firebase Hosting in the existing Google Cloud project `esdmotorsport-prod`. Firebase Hosting serves the static files directly, with the security headers set in `firebase.json`. The custom domain is esdmotorsport.com; it is registered with Cloudflare, Inc. and delegated to Cloudflare's name servers (public WHOIS and NS lookups on 2026-12-05; see section 8), with its DNS records pointing at Firebase as of 2026-12-05.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-05
- **Status:** reviewed (see section 9); owner acceptance not recorded; custom domain checked live on both hostnames (see section 8); still open: the owner's decision on the apex having no HSTS, CAA and DNSSEC, scan-output retention, registrar 2-step verification and lock, and retiring the Cloud Run service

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
- HSTS is not in the scanned test copy. Verified live on 2026-12-05, on `esdmotorsport-prod.web.app` only: Firebase Hosting adds exactly one `Strict-Transport-Security: max-age=31556926; includeSubDomains; preload` header, on pages and on 404s. So do not also set one in `firebase.json` (that would duplicate it); check 13 keeps forbidding it. On the custom domain the value differs: verified live on 2026-12-05 on `www.esdmotorsport.com` only, Firebase sends exactly one `Strict-Transport-Security: max-age=31556926`, with no `includeSubDomains` and no `preload`, on pages and on 404s. So the web.app reasoning above does not carry over: browsers that have seen this header on `www` apply it to `www` only, and nothing forces other subdomains to HTTPS. On the apex, checked about 18:20 UTC after its certificate was issued: `https://esdmotorsport.com/` answers with a 301 to `https://www.esdmotorsport.com/` and that redirect response for `/` carries no `Strict-Transport-Security` header (other apex paths were not checked; the same response does carry all seven `firebase.json` headers, read by eye, not compared by script); `http://esdmotorsport.com/` redirects to the HTTPS apex first. So a visitor who starts at the apex is redirected to `www` and picks up only `www`'s max-age header there; the apex's own response (as far as tested) is not covered by HSTS. The apex is not eligible for the preload list as it stands, mainly because the list needs the HSTS header on the apex response itself (a redirect included), and also because neither hostname sends `includeSubDomains` or `preload`. If the apex ever starts sending `includeSubDomains`, treat the "no HTTP-only subdomain" rule as permanent.
- Wrong files published (`node_modules`, `.git`, `.claude`, notes) -> the publish root is pinned to `.firebase-public` by check 13, and that directory is built from the committed allow-list at HEAD (symlinks refused). Because the Firebase CLI reads `firebase.json` from the working tree, the build step also refuses to run unless the tree is clean, HEAD equals `origin/main` (as last fetched) and check 13 passes, so a deploy cannot carry uncommitted header changes or unmerged site files. Check 13 also forbids `rewrites`, `redirects` and `postdeploy`. The `ignore` list in `firebase.json` is only a second layer for dotfiles and `node_modules`; it does not exclude docs or tests, which is why the pinned publish root matters.
- Domain or DNS takeover -> registrar account with 2-step verification, registrar lock on, renewal date recorded, and only the DNS records Firebase asks for (no extra records, no wildcard). The DNS host is Cloudflare (section 8), so the records for Firebase must stay DNS-only (not proxied), so that Firebase terminates TLS and sends the headers verified here; proxying would put another party in front of them and needs its own check. Registrar account security is the owner's responsibility and is not enforced by the repo.
- Cost abuse -> Hosting free-tier limits plus the existing project budget alert (USD 10 a month, alert only). It does not stop spending; request and egress charges still grow with traffic, so the alert is the signal to act.
- Extra permanent origins -> Firebase always also serves the site at `esdmotorsport-prod.web.app` and `esdmotorsport-prod.firebaseapp.com`, with the same `firebase.json` headers (HSTS differs by hostname, see section 4; `firebaseapp.com` was not checked). The old Cloud Run service must be retired after cutover so there is not a second origin with different configuration (see "Deploy requirements"). The owner confirms the deletion.
- Public by design: the Hosting site is meant to be public; there is no invoker or auth to configure.

### Deploy requirements

This note is only true if the deploy does all of the following:

- Build the directory with `scripts/build-hosting-dir.sh`; never point Hosting at the repo root.
- Run `firebase deploy --only hosting --project esdmotorsport-prod` from a clean tree of the merged `main`.
- Create no `firebase login:ci` token and no service account key. Deploys use the owner's own login. No credential file goes into the repo.
- After deploy, verify the live headers. `.claude/ci-checks.d/36-security-headers.slow.sh` (pointed at the live URL via `.claude/headers-url`, then remove that file) checks presence only (plus that X-Content-Type-Options is nosniff): CSP, Referrer-Policy, some frame protection, and HSTS on https. It does not check other header values, Permissions-Policy, COOP, CORP, duplicates or other paths. So also run `curl -sI` against `/` and a missing path, compare every value with `firebase.json`, and count the `Strict-Transport-Security` lines. Also run testssl against both custom hostnames and a ZAP baseline against `www`; while the apex only redirects, check its redirect and headers with `curl -sI` instead of a ZAP baseline.
- Add the custom domain only after DNS ownership is confirmed (Firebase's TXT ownership record). On 2026-12-05 the domain was attached after that record was created in the Cloudflare dashboard, and Firebase reported OWNERSHIP_ACTIVE (before `dig` could see the record); the owner's registrar account security (2-step verification, registrar lock) is still unconfirmed, so this requirement is met for DNS ownership only.
- Keep TLS managed by Firebase; do not upload a self-managed certificate.
- Retire the Cloud Run service `esd-motorsport` after cutover (owner confirms the deletion).

## 5. Abuse cases

- Attacker floods the site: traffic is served from Google's CDN, so compute is not the issue; request and egress charges can still grow. The budget alert is the signal; no custom WAF is in place.
- Attacker tries script injection: CSP `script-src 'self'`, no inline script, nosniff, frame-ancestors none, all to verify by hand on the live site (see "Deploy requirements").
- Attacker with a leaked owner login or registrar login: out of scope for the repo; 2-step verification on both accounts.
- Attacker takes over a dangling DNS record after the Cloud Run retirement: remove any record that no longer points to Firebase.

## 6. Dependencies and infrastructure

- Firebase Hosting and its CDN in project `esdmotorsport-prod`; the Firebase CLI on the owner's machine; Cloudflare as registrar and authoritative DNS host (WHOIS and NS lookups on 2026-12-05; account 2-step verification and registrar lock unconfirmed; see section 8). No new npm dependencies, no server code.

## 7. Knowingly accepted

- A static site on a shared Google CDN.
- No custom WAF.
- The domain is registered with Cloudflare, Inc., outside Google (see section 8), so its security sits with that registrar account.
- Proposed, not yet accepted by the owner: the apex `esdmotorsport.com` sends no HSTS header on its redirect for `/` (other apex paths were not checked; why Firebase omits it on that redirect was not investigated). A first request typed or bookmarked as `http://esdmotorsport.com` therefore starts in plaintext, unless the browser upgrades it by itself (for example an HTTPS-first mode), and could be intercepted before the redirect, however often the visitor has used the site before. The `www` header, which has no `includeSubDomains`, does not cover the apex. This is listed for the owner's decision in section 8.

## 8. Open questions

- Partly answered 2026-12-05: on web.app Firebase's HSTS has `max-age=31556926; includeSubDomains; preload`; on `www.esdmotorsport.com` it is `max-age=31556926` only (see section 4). The apex's redirect to `www` for `/` sends no HSTS header (section 4). The owner does not plan to submit the domain to a browser preload list, and the domain does not meet the preload requirements as it stands: the apex's redirect for `/` sends no HSTS header (section 4), and neither hostname sends `includeSubDomains` or `preload`. Keep the "no HTTP-only subdomain" rule as a precaution for now, and re-check the apex and `www` headers whenever Firebase's behaviour or `firebase.json` changes.
- First live verification, 2026-12-05, on https://esdmotorsport-prod.web.app: all seven `firebase.json` headers present with exact values on `/` and on a missing path, one HSTS header; testssl 3.2 grade A+ with no HIGH or worse findings; ZAP baseline 0 failures, 62 passes, 6 informational warnings (cache headers, missing COEP, no SRI on the Google Fonts stylesheet, a comment keyword match in `script.js`). The active ZAP scan was not run against the live site. The raw testssl and ZAP output was written to a session scratchpad and is not stored in the repo, so these numbers rest on the owner's session record; save the output next time. Repeat on both custom hostnames (see the state bullets below).
- Registrar and DNS host for esdmotorsport.com: on 2026-12-05 public WHOIS shows the registrar as Cloudflare, Inc., and `dig NS` against 8.8.8.8 and 1.1.1.1 returns `maxim.ns.cloudflare.com` and `marge.ns.cloudflare.com`, so Cloudflare is the authoritative DNS host (consistent with the owner's other session's report). Cloudflare sets proxy status per record, so each record added for Firebase must be checked to be DNS-only (grey cloud), as in the state bullet below. Still unconfirmed: 2-step verification and the registrar lock on the owner's Cloudflare account.
- Decision for the owner: accept the apex having no HSTS (section 7), or change the setup. Options to look at: serve the site on the apex directly instead of redirecting (this may give the apex Firebase's own HSTS header, which on `www` is `max-age` only; untested), or put a redirect with HSTS in front of the apex, which would probably need a proxy or redirect rule outside Firebase (check 13 forbids `redirects` and an HSTS header in `firebase.json`, and a Cloudflare proxy would conflict with the DNS-only rule in section 4) and its own check. Not decided or tested here.
- Custom domain, state on 2026-12-05 (about 18:00 to 18:20 UTC, session record only; times approximate):
  - DNS: the owner's Cloudflare DNS records page was read (read-only, in the owner's own browser session) and holds exactly three records, all DNS-only: apex A `199.36.158.100`, `www` CNAME `esdmotorsport-prod.web.app`, and apex TXT `hosting-site=esdmotorsport-prod`. The registrar account's 2-step verification and registrar lock were not viewed and stay unconfirmed.
  - Publication lag: after the records showed in the dashboard, the apex A and TXT records were not served by Cloudflare's name servers at first; the A record appeared on a later poll within the same session (exact delay not recorded) and the TXT record some minutes after that, and both then resolved on 1.1.1.1. Firebase reported ownership as active before the TXT record was visible to `dig`; that ordering is unexplained.
  - Firebase: both hostnames are attached and HOST_ACTIVE, OWNERSHIP_ACTIVE; at about 18:15 UTC the API listed both certificates as propagating; `www` already served a certificate that verified (curl verify result 0, testssl), and the apex did by about 18:20 UTC (see the last sentence of this bullet). The apex is set to redirect to `www`. At about 18:10 UTC `https://esdmotorsport.com` still presented a certificate for `firebaseapp.com` and `*.firebaseapp.com` (name mismatch, curl exit code 60); by about 18:20 UTC it served a certificate for `esdmotorsport.com` issued 2026-12-05 and valid to 2027-03-05, and it verified.
  - `www.esdmotorsport.com` over HTTPS: all seven `firebase.json` headers match exactly, on `/` and on a missing path, checked by a script comparing each value, and one HSTS header on each (value in section 4). Scans of `www.esdmotorsport.com` from the same session (output in a session scratchpad, not stored in the repo): testssl 3.2 overall grade A+ (score 93) with no HIGH or CRITICAL lines; ZAP baseline 0 failures, 62 passes, 6 warnings (cache-control directives, suspicious comments in `script.js`, storable and cacheable content, retrieved from cache, no SRI on the Google Fonts stylesheet, missing COEP), the same kinds as on web.app. The active ZAP scan was not run. testssl 3.2 on the apex gave the same result (overall grade A+, score 93, no HIGH or CRITICAL lines; also session scratchpad only). No ZAP baseline was run on the apex, because it only redirects to `www`.
  - Still to do on the custom domain: save scan output in the repo, and a decision on CAA and DNSSEC. Retiring the Cloud Run service is separate (section 4).
- Keep the Cloud Run service as a fallback for a limited time, or delete it at cutover? A fallback means two origins for that period.

## 9. Review

Recorded 2026-12-05 from the review history. This section is a factual record; it is not the review marker the Kit's gates read.

- **Reviewer:** the `code-reviewer` agent (pinned to `claude-opus-5-5` in `.claude/agents/code-reviewer.md`), reviewing as an attacker, with the verdict recorded by the review recorder. No record here confirms which model actually ran.
- **Change reviewed:** PR #11 (merge commit `edb94d8`). Four review rounds on the staged diff; the final staged round and the PR review on head `5170ac5` returned PASS. Warnings found and fixed along the way (`.claude/defects.jsonl`, entries 41 to 43): the publish root was not pinned by the parity check; the note overclaimed what the live header check verifies; the deploy mixed committed and uncommitted inputs with no deploy-time guard.
- **Later edits:** PR #13 (merge commit `e1b6a2f`) recorded the first live verification and the HSTS finding. Two review rounds: the first found the HSTS result stated more broadly than tested (web.app only; logged as entry 44) and it was fixed; the second returned PASS.
- **First release:** 2026-12-05 to `esdmotorsport-prod.web.app`; the build guard requires HEAD to equal `origin/main`. Live check (session record only; the raw output is not stored): all seven `firebase.json` headers present with exact values on a page and on a 404, one HSTS header; testssl 3.2 grade A+; ZAP baseline 0 failures. Details and limits are in section 8.
- **Known limits:** headers and HSTS are verified on web.app, on `www.esdmotorsport.com` and on the apex's redirect response for `/` (apex headers read by eye; a missing apex path was not checked; that redirect sends no HSTS); testssl ran on web.app, `www` and the apex, and the ZAP baseline on web.app and `www` (section 8); the deploy guard lives in `firebase.json`, so a deliberate local edit can bypass it, and the backstop is PR review; the active ZAP scan was not run against the live site; the raw scan output is not stored in the repo.
- **Still open before this note is closed out:** the owner's decision on the apex having no HSTS (sections 7 and 8), the CAA and DNSSEC decision, saving scan output in the repo, confirming registrar 2-step verification and lock, and retiring the Cloud Run service.
- **Owner acceptance:** not recorded. Adrian Linde to confirm.
