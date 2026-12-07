---
name: project-esd-motorsport-context
description: What this repo is (static GCP-hosted site + AI Governance Kit 2.26.1, upgrading to 2.28.0 with reviewer lanes) and which review findings recur in its Kit config, hosting/header-parity and site reformat reviews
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
Threat-note section 9 (review records, 2026-12-05): cross-check every PR/round claim against .claude/defects.jsonl (entries
group by HEAD commit and timestamp = review rounds; e.g. 28-39 = PR #7's 12 defects, 41-43 PR #11, 44 PR #13, 15-19 PR #3, 20-24
PR #4). Only owner risk acceptance on record: licences in dev-toolchain s7 (Adrian, 2026-12-05); npm audit/osv acceptances are NOT
owner-attributed, so flag any "owner decision" wording that sweeps them in. Flag gate-existence used as proof a review happened.
Verify cited SHAs without a shell: `.git/logs/HEAD` (plain-text reflog: commits, merges via pull, epoch+0200) and the
`PR-HEAD-SHA:` line at the end of each `.claude/review-input/pr-N.diff` (true PR heads: #3=d54ee67, not 6b9681c; #4=177def1;
#7=ccd1f19; #9=ba61d1d; #11=5170ac5; #13=86a0a94). A defects.jsonl `commit` is HEAD at review time, NOT the PR head.
Reflog epoch -> UTC: 2026-12-04T00:00Z = 1796342400 (add 86400/day). PR #7 rounds = 5 defect timestamp groups (08:23/27/29/33/35)
+ a passing 6th. PR bodies are NOT in the repo (pr-N.diff has no body), so "the PR body states" claims are unverifiable here; accept if attributed.
Threat-note s9 records were finalised in round 3 (2026-12-05, branch agent/threat-note-signoffs) with PASS.
Custom domain (2026-12-05, branch agent/domain-com-notes): esdmotorsport.com (NOT .co.za). Registrar/DNS facts (Cloudflare
Registrar + DNS, no records) come from the owner's OTHER session, unverified here: flag any line stating registration, registrar,
"does not resolve" or attachment as fact without attribution (s8 attributes it; s1 Change line/s7 did not in round 1).
Cloudflare proxy status is per record, so "DNS-only mode" with no records means nothing yet; Cloudflare Registrar forces Cloudflare DNS.
Round 2 PASS: s1/s7 now attributed. Residual nit: s6 says "registrar and DNS host outside Google" unhedged (points to s8). When the
domain gets attached later, re-check s4/s8/s9 "not attached" lines are updated together and HSTS/headers re-verified on apex + www.
Apex HSTS decision (2026-12-05, branch agent/apex-hsts-decision): apex redirect to www removed, apex serves site with max-age-only HSTS.
Round 2 PASS (no Warnings). Open apex items: ZAP baseline, a read testssl grade, optional canonical tag. Watch for "had not finished"
style claims beyond the verified fact ("no grade was read"), and alternatives stated as definite ("would need") where earlier text hedged.
Recurring in these note edits: when text is deleted, grep the note for cross-references to it (round 1: s8 "Date header quoted
in section 4" left dangling); compare the Status line, s8 "Still to do" and s9 "Still open" lists item by item; flag s9 lines
that describe a review of the PR being written ("its review record is on that PR's page") as future-event claims.
PR #21 PR-diff review (2026-12-05, PASS, no Warnings): suggestions only (line 70 hedge, "had not finished", s7 residual heading, "first visit" scope).
Close-out (2026-12-06, branch agent/close-out-docs): raw scans saved in docs/security/scans/2026-12-05/ (plain-text testssl, NO
severity labels; files show BREACH "potentially NOT ok" and LUCKY13 "potentially VULNERABLE"), so "no HIGH or CRITICAL lines"
is not provable from them (Warning round 1). Artifact Registry repo esd-site + SA esd-site-run deleted 2026-12-06; GCP SAs CAN be
undeleted within 30 days, so flag "cannot be undone" for SAs. Open items left: CAA/DNSSEC, canonical tag, registrar 2SV/lock, owner acceptance.
Round 2 (2026-12-06): the fixes were only in the WORKING TREE (unstaged.diff), not staged. Always diff the claimed fix against
staged.diff vs unstaged.diff (git status "MM"/"AM" = unstaged edits on top). Residual: the "no HIGH" caveat is scoped to the s8 custom-domain
bullet; s4 line ~28 and the s8 web.app bullet still state it bare (README disclaims it globally). apex-before testssl has no BREACH line (301).
Round 3 (2026-12-06): staged now, PASS, no Warnings. Caveats in s4/s8 web.app/s8 custom-domain; SA "may be restorable". Scan facts:
web.app testssl score 96 (www/apex 93); web.app testssl + zap files end with wrapper `exit=` lines; scans show issuer GTS WR3.
For PR reviews (`prepare-review.sh --pr N`) security-sensitive.txt is computed from the empty staged diff, so check .claude/security-paths against the PR's files yourself (docs/security/ matches).
PR #25 (2026-12-06, close-out docs): raw scans saved in docs/security/scans/2026-12-05/ (4 testssl, 3 ZAP; web.app files end with
wrapper `exit=N` lines). Saved scans cover testssl+ZAP only, NOT the curl header/404/HSTS-count checks: flag citations of the scan
folder for those. AR repo esd-site + SA esd-site-run deleted 2026-12-06 (session record). Open list now: CAA/DNSSEC, canonical tag, registrar 2SV/lock.
PR #25 follow-up (2026-12-06, staged): s9 First release now separates scan files from session-only header/HSTS checks; README notes
wrapper exit= lines (only testssl-web-app exit=0, zap-baseline-web-app exit=2) and no testssl version banner in any file. PASS, no Warnings.
Canonical tag (2026-12-06, branch agent/canonical-tag): index.html gets `<link rel="canonical" href="https://esdmotorsport.com/">` (apex).
Threat note s1 line 5, s4 line 28 ("has not been made"), s8 line 76, s9 line 92 deliberately left open until after deploy: when the
follow-up lands, check all FOUR lines change together. Site-only html change: security-sensitive.txt empty, no OWASP lines. PASS.
PR #26 (2026-12-06, canonical tag to https://esdmotorsport.com/ in index.html, PASS): no CSP/allow-list impact (rel=canonical is not fetched;
build-hosting-dir FILES already has index.html); no .github/ so merge never deploys. Follow-up: after deploy, threat note "optional canonical link tag" items (Status, s8, s9) must close together.
Canonical deploy note (2026-12-06, branch agent/canonical-live, staged, PASS no Warnings): all four lines closed together; deployed from
3b0d60b; live check = curl + text count on 3 hosts, a session record (no saved file). Open list now: CAA/DNSSEC, registrar 2SV/lock, owner acceptance.
PR #27 (2026-12-06, canonical tag release note, head a346bba): PASS, no Warnings. Canonical tag closed as an open item; open now =
CAA/DNSSEC, registrar 2SV+lock, owner acceptance. Recurring nit: live checks without saved output should say "session record".
Defect-log PRs (agent/defect-log-N): check defects.jsonl hunk is pure append, 7 fields (date,severity,class,files,source,commit,kloc_at_fix), no dup (commit,class). These paths match no security-paths regex: no OWASP lines. PR #28 PASS.
DNSSEC/CAA note (2026-12-06, branch agent/dnssec-note, round 1 PASS w/ 2 Warnings): owner enabled DNSSEC (DS key tag 2371 alg 13 seen at .com)
and reports CAA pki.goog+letsencrypt.org, but dig saw NO CAA and NO DNSKEY even from Cloudflare NS, plus aa flag on 1.1.1.1/8.8.8.8 answers
=> session DNS likely intercepted; flag notes that scope that doubt to public resolvers only. Also check "bullet above/below" cross-refs
in s8 (Still to do sits BEFORE the state bullets). Open: CAA seen served, DNSSEC chain confirmed, registrar 2SV/lock, owner acceptance.
Round 2 (2026-12-06) PASS, no Warnings: DoH (cloudflare-dns.com) showed DS 2371 + DNSKEY 256/257 with AD => DNSSEC closed (one resolver,
once). DoH Cloudflare+Google: NO CAA (AD set on NODATA = authenticated absence). Open now: CAA served, registrar 2SV/lock, owner acceptance.
PR #29 (2026-12-06, DNSSEC/CAA note, head b312074): PASS, no Warnings. DNSSEC closed (DS keytag 2371 alg 13, AD via Cloudflare DoH, one
resolver once); CAA owner-reported (pki.goog, letsencrypt.org) but NOT seen served -> open now = CAA served, registrar 2SV+lock, owner
acceptance. Session-machine dig is suspect (AA flag from 1.1.1.1/8.8.8.8: local interception), so only DoH counts. Saved scans show
issuer GTS WR3 (pki.goog) on all hosts and "DNS CAA RR not offered" on apex/www; s4 line 30 "no extra records" rule predates CAA.
CAA served (2026-12-06, branch agent/caa-served, staged, PASS no Warnings): dashboard showed only 3 records (owner's CAA report was wrong);
session added CAA issue pki.goog + letsencrypt.org; Cloudflare then served 10 CAA (issue+issuewild for pki.goog, letsencrypt, comodoca,
digicert, ssl.com; Cloudflare-added = inference). s4 rule now has a CAA exception. Open = decide on extra CAs, registrar 2SV+lock, owner
acceptance. Residual nit: s8 line ~72 "holds exactly three records" (dated 2026-12-05 bullet) is now 5 records; check it on next edit.
NOTE: .claude/security-paths line 5 `(^|/)security/` matches docs/security/*, so threat-note PRs need the top10 scorecard.
PR #30 (2026-12-06, agent/caa-served, head 8cb6485 = merge of main/PR #31 into fe55de7; PASS both heads, no Warnings): DNSSEC confirmed in
dashboard; session added CAA issue pki.goog + letsencrypt.org; 10 CAA served (Cloudflare adds comodoca/digicert/ssl.com, issue+issuewild).
Open now: decide on extra CAs, registrar 2SV+lock, owner acceptance. pr-N.diff is overwritten per run: a re-review cannot byte-compare to the prior head's diff.
ZAP full active check 31-dast-zap-full-api.slow.sh (2026-12-06, branch agent/zap-heap): .claude/ci-checks.d/ is NOT in security-paths
(security-sensitive.txt empty, no OWASP lines). PR #31 added -silent/--pull always (add-on update theory); still failed once; now
-z "-silent -Xmx3g" (heap theory, hedged as suspected). PASS. For such edits check gating lines 49-62 untouched and comments stay hedged.
ZAP full active scan check (.claude/ci-checks.d/31-...slow.sh, kit-local owned): script is `set -u` only (no -e), so `$?` capture is safe.
2026-12-06 branch agent/zap-retry: exit 3 retried once (OOMKilled seen in ONE inspected run, cause unknown). ci-checks.d edits
leave security-sensitive.txt empty. Watch comment/log wording that generalises one inspected run to all exit 3s.
Round 2 PASS (wording hedged: "two runs failed", "one inspected run OOMKilled"). Open optional nits: no identity re-probe before the
retry; exit 3 is ZAP's generic "other failure" (also start/target errors), so "the scanner stopped" is slightly broad.
ZAP check .claude/ci-checks.d/31-dast-zap-full-api.slow.sh matches NO security-paths regex (no OWASP lines). PR #34 (2026-12-06, head
42c0566, PASS): retry-once on exit 3 only; zap_rc 0/2/other unchanged; OOMKilled=true seen once, cause not understood. Open nit: the
dast-identity probe is not re-run before the retry attempt. For retry loops check `A && B || break` precedence and which rc reaches zap_rc.
PR #32 (2026-12-06, agent/defect-log-data, head 438a6a1, PASS): defect-log + memory only, 3 appended lines (2 db31c9b, 1 5a20cf1). Merge-in-main branches: pr-N.diff vs main shows only data files.
Memory file is getting repetitive (ZAP facts stated 3x): consolidate on next edit.
Registrar note (2026-12-06, branch agent/registrar-check, PASS w/ Warning): dashboard showed 2FA Inactive, auto-renew off, expiry 2027-12-05,
transfer Unlock disabled by 60-day new-registration rule. Edit updated Status/s5/s8 Still to do/s9 but LEFT STALE "registrar 2SV/lock
unconfirmed" in s4 Deploy req (~l43), s6 (~l56), s8 registrar bullet (~l69), dated s8 DNS bullet (~l72). Always grep the WHOLE note for the
old wording of a closed/changed item, not just the three open lists.
Round 2 (2026-12-06) PASS w/ Warning: 4 stale lines fixed, but s4 "Domain or DNS takeover ->" mitigation line (~l30, unchanged) still lists
"registrar account with 2-step verification, registrar lock on" as the control with no note it is absent. Also grep s4 "what stops it"
mitigations (not only status wording) when a finding shows a control missing. Nit: s4/s6 "blocked only by the 60-day rule" overstates.
Round 3 (2026-12-06) PASS, no Warnings: s4 l30 now notes 2SV/lock not shown in place; whole-note grep clean. Open lists (Status, s8
Still to do, s9) agree: extra CAA CAs, turn on registrar 2SV, re-check transfer lock after 60 days (~2027-02), auto-renew decision, owner acceptance.
Kit upgrade 2.26.1 -> 2.28.0 (2026-12-06, branch agent/kit-2.28.0, correctness lane PASS w/ 1 Warning): adds reviewer LANES
(.claude/review-lanes = correctness,security,tests; agents code-reviewer-security/-tests, pinned like code-reviewer; per-lane records in
.claude/.review-lanes.d/, marker only when all lanes PASS the same staged hash; any lane FAIL voids all). Warning: CLAUDE.md Agent Topology
still says "two code-reviewer agents, never a differently named agent, max 2, last one wins": check it gets updated for lanes. ci-local.sh
now runs non-slow checks in PARALLEL (KIT_CI_JOBS, cap 4; *.serial.sh to opt out): new local ci-checks that write files need .serial.sh.
Kit scripts/agents/settings in such upgrades match NO security-paths regex -> security-sensitive.txt empty, no OWASP lines.
SubagentStop matcher "code-reviewer" contains '-' so Claude Code treats it as an unanchored regex: it also fires for lane agents (harmless:
record-pr-review.sh exits for non code-reviewer types; record-review is idempotent per lane).
Round 2 (2026-12-06) PASS, no Warnings: CLAUDE.md rewritten for 3 lanes (matches void_lanes, post-commit rm, review-lanes in GATE_PATHS);
7 defect lines appended (commit b211fa8: 3 tests, 1 correctness, 3 security). PR merge reviews still record ONLY agent_type code-reviewer
(record-pr-review.sh l87): lanes do not apply to PR review. Nit left: CLAUDE.md pins bullet says "bump the agent file" (now 3 files).
Round 3 (2026-12-06) PASS w/ 1 Warning: CLAUDE.md fixed (3 files, PR review = code-reviewer only); defects.jsonl now 9 b211fa8 lines.
Warning: tests-lane note body neutralised but its MEMORY.md INDEX line still says "Warning not Critical". When a memory rule is
removed, check the index hook line too (MEMORY.md is always loaded, so it carries the rule on its own).
Round 4 (2026-12-06) PASS, no Warnings: tests-lane index line neutral; unstaged.diff empty; 13 b211fa8 defect lines (two share a class but
differ in files = recorder dedupes on the whole entry, not class alone). security-sensitive.txt still empty -> no OWASP lines.
Round 5 (2026-12-06) FAIL: new tests/kit/run-kit-gate-tests.sh (+ ci-check 14, runs every commit). Critical: `TMP_ROOT=$(cd "$(mktemp -d ..)" && pwd -P)`
-> mktemp failure gives `cd ""` (no-op, rc 0 in bash) so TMP_ROOT = cwd = REAL repo and the EXIT trap rm -rf's it. For any shell test harness check:
mktemp result validated before use, rm -rf traps guarded; GIT_INDEX_FILE/GIT_DIR/GIT_WORK_TREE unset before `git init` temp repos (pre-commit
exports them; git re-reads the index after pre-commit). record-review.sh l199 removes the marker on every reviewer run (single-lane FAIL relies on it).
Round 6 (2026-12-06) PASS w/ 2 Warnings: mktemp validated + cleanup guarded by `*/kit-gate-tests.??????`, GIT_* unset + sentinel test, check 14
pins harness sha256 (cannot verify a sha without a shell). Warnings: no-jq prepare-review test SKIPS when /usr/bin/jq exists (macOS 15+ ships it;
fix = symlink-farm PATH without jq); TERM test uses system-wide `ps|grep sleep 31.7` + `pkill -f` (cross-talk with concurrent worktree runs).
For shell test harnesses also check: "skipped" branches that print but never count, and process matching by global name instead of own PIDs.
PR #35 (2026-12-06, agent/registrar-check, head 4de4fae, PASS no Warnings): registrar dashboard read: 2FA Inactive, auto-renew off, expiry
2027-12-05, transfer Unlock disabled (60-day new-registration rule, not an owner lock), DNSSEC active, WHOIS redaction on. Open now = extra
CAs decision, turn on registrar 2FA, re-check transfer lock after 60 days (~2027-02-03, no date recorded in note), auto-renew decision, owner acceptance.
PR #37 (2026-12-06, agent/kit-2.28.0, head 5bf7260 = single commit on b211fa8, PASS no Warnings): PR diff == committed diff (check
.git/logs/HEAD for extra commits). Harness fixes in: mktemp validated + cleanup case-guard, GIT_* unset + GIT_CEILING_DIRECTORIES, check 14
pins harness sha256. No PR-path matches security-paths -> no OWASP. Nits: harness l~2285 "any order" test duplicates l~2260; interrupt test
relies on `sleep 2` timing; "code-reviewer" matcher + lane matcher = two concurrent recorder runs per lane (proof write race, fails closed).
Defect-log check recipe: grep .claude/.recorder.log for "defect logged:" at each new line's timestamp; every appended line must have one (proves
recorder-written, not hand-added). A lane re-run on the same diff re-logs its finding in new wording (e.g. defects.jsonl 111 vs 113) = Suggestion, never hand-edit.
PR #38 (2026-12-07, agent/defect-log-data-3, head 5f99619 on 2f0ec36, PASS): data only (3 memory notes + 5 defect lines). Lanes log the same
finding under differently worded classes (lines for comment-only lanes file appear twice) and rate it differently (security memory: Suggestion,
tests lane: Warning) -> Suggestion only; review-source lines do not feed the release gate. "code-reviewer-security/" does NOT match the
security-paths regex (needs ^ or / before "security"), so data PRs need no OWASP lines.
security.txt (2026-12-07, agent/security-txt, PASS w/ 2 Warnings): .well-known/ added to build DIRS, .dockerignore, both Dockerfiles;
check 13 compares DIRS vs .dockerignore only. Round 1 Warnings: firebase.json `ignore` "**/.*" unverified for .well-known; no MX for security@.
CORRECTION (round 2, 2026-12-07): "**/.*" matches dot-NAMED files only, not files inside a dot folder (glob ignore only prunes children for
patterns ending in /**); owner ran firebase-tools 15.38.1 lib/listFiles.js and it listed .well-known/security.txt (session record; I cannot
read ~/.npm, guard blocks paths outside the project). A test now pins the ignore list. Lane memory notes claiming "drops dot folders" were wrong.
Still: MX precondition enforced only by merge confirmation. For new published paths always check firebase.json `ignore`, not just the build list.
Round 3 (2026-12-07) FAIL: tests/security-txt.test.js reads scripts/build-hosting-dir.sh + runs `git ls-files` relative to cwd. Stryker
(stryker.conf.json, required check 45-mutation.heavy) runs vitest with cwd = .stryker-tmp/sandbox-* (worker process.chdir), ignorePatterns
drops scripts/ .claude/ e2e/ assets/, and .stryker-tmp is git-ignored -> ENOENT + empty ls-files -> dry run fails. For ANY new vitest test
that reads repo files or calls git: check it against stryker ignorePatterns and the sandbox cwd (fix: resolve from `git rev-parse --show-toplevel`).
nginx `charset utf-8;` at server level is parity-safe (check 12 compares whole stripped conf; 13 only add_header lines).
