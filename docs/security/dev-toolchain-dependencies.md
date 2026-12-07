# Threat note: dev toolchain dependencies (npm)

- **Change:** adds a `package.json` and lockfile with development-only tooling (Vitest, jsdom, ESLint, Prettier, Playwright, Stryker) for tests and quality checks of the static site.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-04
- **Status:** reviewed (see section 9); owner acceptance recorded only for the licence allowance

## 1. What is protected

- The developer machine and any CI runner that installs the packages: source code, local credentials, the Kit's governance markers.
- The integrity of the deployed site. Nothing from `node_modules` ships to the site; the site stays plain HTML, CSS and JS.
- Data class: public marketing content. The client's WhatsApp number is already public on the site.

## 2. Who can reach it

| Actor                                | Can reach it how                                                                         | Meant to? |
| ------------------------------------ | ---------------------------------------------------------------------------------------- | --------- |
| Anonymous internet                   | Not reachable. The Playwright test server binds to 127.0.0.1 and only runs during tests. | n/a       |
| Logged-in user (own data)            | No logins exist.                                                                         | n/a       |
| Logged-in user (someone else's data) | No logins exist.                                                                         | n/a       |
| Another tenant                       | No tenants.                                                                              | n/a       |
| Operator / admin                     | Runs `npm ci` and the test scripts locally.                                              | Yes       |
| Another internal service             | None.                                                                                    | n/a       |

## 3. Trust boundaries and data flow

```
[npm registry] --(untrusted code)--> [npm ci: lockfile + integrity check] --> [dev machine / CI: tests, lint, mutation]
[repo source] --> [jsdom / Playwright browser, local only] --> test results
```

Untrusted code enters at `npm ci`. Nothing from that tree is copied into the site files.

## 4. What could go wrong

| Threat                     | Example here                                                             | Control                                                                                                                     | Where                                                              |
| -------------------------- | ------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| **Tampering**              | A compromised or typo-squatted package runs code at install or test time | Committed lockfile with sha512 integrity, registry-only sources, `npm ci`, supply-chain check (signatures and attestations) | `package-lock.json`, `.claude/ci-checks.d/38-supply-chain.slow.sh` |
| **Tampering**              | A new dependency is added without scrutiny                               | New dependencies need a reason line                                                                                         | `scripts/check-new-dependencies.sh`, `.claude/dependency-notes.md` |
| **Information disclosure** | Test code sends data out                                                 | e2e tests block Google Fonts and answer `wa.me` themselves; no secrets are used by tests                                    | `e2e/site.spec.js`                                                 |
| **Denial of service**      | A known-vulnerable package (e.g. `qs` via the Stryker chain)             | Dev-only, never exposed to input from outside; `npm audit` runs in the slow checks                                          | `.claude/ci-checks.d/25-dependency-audit.slow.sh`                  |
| **Elevation of privilege** | An install script runs with the user's rights                            | Install scripts must be listed by name; only `fsevents` (optional, macOS) is                                                | `.claude/install-scripts.allow`, `38-supply-chain.slow.sh`         |

## 5. Abuse cases

Worst case is a malicious package running code on a developer machine during `npm ci` or the tests. It cannot reach the live site, because deployment copies only the static files.

## 6. Dependencies and infrastructure

All are `devDependencies` and the package is `"private": true`: vitest, @vitest/coverage-v8, jsdom, eslint, @eslint/js, globals, prettier, @playwright/test, @stryker-mutator/core, @stryker-mutator/vitest-runner. Each is needed for one Kit check (unit tests and coverage, lint, format, e2e, mutation). No new network paths or permissions.

## 7. Knowingly accepted

- `npm audit` currently reports 5 moderate findings, all in the Stryker chain through `typed-rest-client` and `qs`. Accepted for now: dev-only, not reachable from outside. Revisit when Stryker publishes a fix.
- The supply-chain scan reports 6 Medium findings (`qs` and `minimatch`, dev-only). They are recorded with a reason and a revisit date of 2027-03-04 in `osv-scanner.toml`.
- Licences: MPL-2.0 (`lightningcss` and its platform packages) and CC-BY-4.0 (`caniuse-lite`) are allowed by package name in `.claude/licence-allow`. Dev-only and not distributed; MPL-2.0 is file-level copyleft. Accepted by Adrian Linde on 2026-12-05. The alternatives (drop mutation testing to remove `caniuse-lite`; swap the test runner to remove `lightningcss`) were declined as disproportionate. The allowance is by package name and skips the licence check for those packages entirely, so a later licence change in them would not be flagged; re-check when upgrading them.
- Mutation-testing tooling pulls in older helper packages (`des.js`, `js-md4`, `tunnel`), also dev-only.

## 8. Open questions

- Answered 2026-12-05: the Cloud Run image (`deploy/Dockerfile`) copies only the nginx config, `index.html`, `script.js`, `styles.css`, `assets/` and `.well-known/security.txt`, and `.dockerignore` is an allow-list, so `node_modules` never reaches production. This holds as long as the image-based deploy in `cloud-run-deployment.md` is used; a source-based deploy is forbidden there because it would bypass the Dockerfile.

## 9. Review

Recorded 2026-12-05 from the review history. This section is a factual record; it is not the review marker the Kit's gates read.

- **Reviewer:** the `code-reviewer` agent (pinned to `claude-opus-5-5` in `.claude/agents/code-reviewer.md`), reviewing as an attacker, with the verdict recorded by the review recorder. No record here confirms which model actually ran.
- **Change reviewed:** PR #3 (merge commit `2adb774`, 2026-12-04), which added the toolchain. The reviewer's findings are logged in `.claude/defects.jsonl` (entries 15 to 19, dated 2026-12-04; their `commit` field `6b9681c` is the HEAD when the review ran, not the PR head: a stale N/A decision, a missing threat note, a Critical quality gate that failed on the committed baseline, a wrong enforcement point in this note, and an incomplete accepted-risk register). The PR does not record the number of rounds, and none is claimed here. The PR body states that the slow checks passed on `6b9681c`, which is before the PR head `d54ee67` that turned on the dependency-audit and supply-chain checks; no record here shows those checks passing on `d54ee67`.
- **Later edits:** PR #9 recorded the licence acceptance and the production image contents (section 7 and section 8). Two review rounds, the second returning PASS.
- **Owner decision recorded in section 7:** the licence allowances for `lightningcss` (MPL-2.0) and `caniuse-lite` (CC-BY-4.0), accepted by Adrian Linde on 2026-12-05. This is the only acceptance in this note that names the owner.
- **Other accepted risks in section 7** (the `npm audit` findings, the supply-chain findings with a revisit date of 2027-03-04, the older mutation-testing helper packages) are recorded there without owner attribution. Owner acceptance of those is not recorded.
- **Known limit:** the licence allowance is by package name, so a later licence change in those packages would not be flagged; re-check on upgrade.
- **Owner acceptance of the note as a whole:** not recorded beyond the licence allowance. Adrian Linde to confirm.
