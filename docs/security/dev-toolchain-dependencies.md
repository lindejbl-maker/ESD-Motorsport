# Threat note: dev toolchain dependencies (npm)

- **Change:** adds a `package.json` and lockfile with development-only tooling (Vitest, jsdom, ESLint, Prettier, Playwright, Stryker) for tests and quality checks of the static site.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-04
- **Status:** reviewed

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

- Answered 2026-12-05: the Cloud Run image (`deploy/Dockerfile`) copies only the nginx config, `index.html`, `script.js`, `styles.css` and `assets/`, and `.dockerignore` is an allow-list, so `node_modules` never reaches production. This holds as long as the image-based deploy in `cloud-run-deployment.md` is used; a source-based deploy is forbidden there because it would bypass the Dockerfile.

## 9. Review

To be recorded by the reviewer.
