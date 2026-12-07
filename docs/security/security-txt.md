# Threat note: publish security.txt

- **Change:** adds `/.well-known/security.txt` (RFC 9116) to the public site, so someone who finds a security problem knows where to report it.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-07
- **Status:** not deployed. Do not merge until the contact address receives mail (see section 7).

## 1. What is protected

- The report channel: reports must reach the owner and nobody else.
- The site's integrity, as in `firebase-hosting.md`. Data class: public only.

## 2. Who can reach it

- Anyone on the internet can read the file. That is intended.
- It changes only through the reviewed repository and the owner's own deploy.

## 3. Trust boundaries and data flow

- Visitor -> Firebase Hosting -> static text file. Reports then travel by email, outside this site.

## 4. What could go wrong

- The address does not receive mail, so reports are lost -> on 2026-12-07 `dig +short esdmotorsport.com MX` returned nothing. Mail must be set up and a test message received before this is merged, because any later deploy of `main` publishes the file. Only the merge confirmation enforces this.
- The address collects spam -> accepted; it is a role address, not a personal one.
- The file goes stale -> `Expires` is 2027-11-30; `tests/security-txt.test.js` fails from 30 days before that date.
- Publishing a dot folder publishes more than intended -> the build copies `.well-known/` from the committed HEAD only, so every file in it ships; the same test requires that `security.txt` is the only tracked file there.
- Hosting drops the dot folder, so the file answers 404 -> on 2026-12-07 the file lister of `firebase-tools` 15.38.1 (`lib/listFiles.js`), given the staged site files and this `firebase.json` ignore list, included `.well-known/security.txt`. `**/.*` matches dot-named files, not files inside a dot-named folder. A test pins the ignore list, so changing it means repeating this check. This is not an upload or a live check (section 8).

## 5. Abuse cases

- Junk or false "bug bounty" mail to the address: the file offers no reward and no policy link; the owner treats reports as unverified.

## 6. Dependencies and infrastructure

- No new packages. Receiving mail needs MX and related DNS records (for example Cloudflare Email Routing), which would add to the records listed in `firebase-hosting.md`; the Firebase A record and `www` CNAME stay DNS-only.

## 7. Knowingly accepted

- Nothing yet. Open: set up the mailbox before merge.

## 8. Open questions

- After deploy, check that the file answers 200 as `text/plain; charset=utf-8` on `https://esdmotorsport.com`.

## 9. Review

- Recorded by the Kit's reviewer lanes on the staged diff; this note is not a review marker.
- **Owner acceptance:** not recorded.
