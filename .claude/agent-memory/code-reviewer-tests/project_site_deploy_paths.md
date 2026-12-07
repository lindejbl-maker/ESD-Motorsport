---
name: project-site-deploy-paths
description: ESD-Motorsport static site ships through 3 paths (Firebase, deploy/ nginx image, test-env image); e2e only hits python http.server at repo root, so tests of "is it published" must check all three configs; vitest tests also run inside the Stryker sandbox
metadata:
  type: project
---

The site ships via three different paths: Firebase Hosting (firebase.json: public .firebase-public built by scripts/build-hosting-dir.sh
from `git archive HEAD`, plus an `ignore` list `["firebase.json", "**/.*", "**/node_modules/**"]`), deploy/Dockerfile + .dockerignore
allow-list, and test-env/Dockerfile (both images COPY from the working tree, so git-ignored files like .DS_Store ship there).
Playwright e2e serves the repo root with `python3 -m http.server`, so an e2e pass proves nothing about any real host.

CORRECTION (round 2, 2026-12-07): `**/.*` does NOT drop files inside a dot folder. It matches only paths whose LAST segment starts
with `.`; glob prunes a directory's children only for ignore patterns ending in `/**`. So `.well-known/security.txt` IS uploaded
(the author checked firebase-tools 15.38.1 lib/listFiles.js; the reviewer guard blocks reading ~/.npm, so verify by reasoning).
A dot-named FILE (e.g. `.well-known/.foo`) would still be dropped.

Round 3 (2026-12-07): both nginx confs now have server-level `charset utf-8;` (nginx default charset_types includes text/plain).

Stryker trap: `npm run mutation` runs EVERY vitest file inside `.stryker-tmp/sandbox-*` (cwd = sandbox; tests read files via
process.cwd()). stryker.conf.json ignorePatterns drops `scripts`, `e2e`, `.claude`, `assets` from the sandbox, and `.stryker-tmp/`
is git-ignored, so a vitest test that reads scripts/* or runs `git ls-files -- <rel path>` passes under `vitest run` but fails
Stryker's initial run (mutation freshness check then blocks). Ask for paths resolved from `git rev-parse --show-toplevel`.

**Why:** round 1 I rated the ignore glob a Critical on a wrong reading; round 3 found the sandbox trap in tests/security-txt.test.js.

**How to apply:** for any change that adds a shipped file or folder, check firebase.json ignore/headers, .dockerignore, both
Dockerfiles and build-hosting-dir.sh, and ask for a test that covers each. For any new vitest file that reads repo files, check
stryker.conf.json ignorePatterns. See also [[project-kit-upgrades]].
