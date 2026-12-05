# Threat note: production hosting on Firebase Hosting

- **Change:** moves production hosting from the Cloud Run service `esd-motorsport` (africa-south1, nginx image) to Firebase Hosting in the existing Google Cloud project `esdmotorsport-prod`. Firebase Hosting serves the static files directly, with the security headers set in `firebase.json`. The custom domain esdmotorsport.co.za is to be registered by the owner at a South African registrar, with DNS pointed at Firebase.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-05
- **Status:** draft (section 9 to be filled in by the reviewer)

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
- HSTS is not in the scanned test copy. Firebase Hosting may add its own `Strict-Transport-Security`; to verify on the live site. Do not also set one in `firebase.json` unless the live check shows none, to avoid duplicate HSTS headers; adding one means changing check 13 in the same reviewed PR, because it forbids HSTS today.
- Wrong files published (`node_modules`, `.git`, `.claude`, notes) -> the publish root is pinned to `.firebase-public` by check 13, and that directory is built from the committed allow-list at HEAD (symlinks refused). Because the Firebase CLI reads `firebase.json` from the working tree, the build step also refuses to run unless the tree is clean, HEAD equals `origin/main` (as last fetched) and check 13 passes, so a deploy cannot carry uncommitted header changes or unmerged site files. Check 13 also forbids `rewrites`, `redirects` and `postdeploy`. The `ignore` list in `firebase.json` is only a second layer for dotfiles and `node_modules`; it does not exclude docs or tests, which is why the pinned publish root matters.
- Domain or DNS takeover -> registrar account with 2-step verification, registrar lock on, renewal date recorded, and only the DNS records Firebase asks for (no extra records, no wildcard). Registrar account security is the owner's responsibility and is not enforced by the repo.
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

- Firebase Hosting and its CDN in project `esdmotorsport-prod`; the Firebase CLI on the owner's machine; a South African registrar (not yet chosen). No new npm dependencies, no server code.

## 7. Knowingly accepted

- A static site on a shared Google CDN.
- No custom WAF.
- The domain is registered outside Google, so its security sits with the registrar.

## 8. Open questions

- HSTS behaviour on Firebase Hosting: does it add the header, with what max-age? Verify on the live site.
- If Firebase's HSTS carries `includeSubDomains` or `preload`, it binds every subdomain of esdmotorsport.co.za. Check before relying on subdomains.
- Which registrar will hold esdmotorsport.co.za?
- Keep the Cloud Run service as a fallback for a limited time, or delete it at cutover? A fallback means two origins for that period.

## 9. Review

To be recorded by the reviewer.
