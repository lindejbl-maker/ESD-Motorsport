---
name: static-site-publish-patterns
description: Checks for changes that add files to the published static site (Firebase Hosting + nginx images) in ESD-Motorsport
metadata:
  type: project
---

Seen on the security.txt change (2026-12-07, agent/security-txt):

- firebase.json `"ignore": ["firebase.json", "**/.*", "**/node_modules/**"]`. CORRECTED (round 2): round 1 note said this drops every
  dot-path; that was an unverified assumption. firebase-tools lib/listFiles.js globs `**/*` with dot:true, nodir:true and passes the
  ignore list to glob; under minimatch `**/.*` matches a path whose LAST segment starts with "." (dot-named files), not files inside a
  dot-named folder, and glob only prunes children for ignore patterns ending in `/**`. So `.well-known/security.txt` is listed. The
  author ran the 15.38.1 lister and a test pins the ignore list. I cannot read ~/.npm (guard blocks paths outside the project), so
  this rests on glob semantics + the author's recorded check; still no live/upload check. Still check firebase.json on new dot paths.
- Two publish paths with different inputs: build-hosting-dir.sh uses `git archive HEAD` (committed files only, refuses symlinks); the
  Dockerfiles `COPY dir/` from the docker build context = working tree, incl. git-ignored files (.DS_Store). A test using
  `git ls-files --others --exclude-standard` does not see ignored files -> suggest COPY of the single file.
- .claude/pii-allow is in the guard's gated list (ask prompt) and check-pii.sh matches the regex against the extracted address
  only (grep -Eq, case-sensitive), so an anchored ^addr$ entry is narrow. Accept it; suggest `expires:` (check-allowlist-expiry.sh).
- .claude/owasp-lists = top10 only.
- Round 3: Dockerfiles now COPY the single file, nginx `charset utf-8;` (global, harmless; both confs have only `location /`,
  no dotfile deny rule, so .well-known is served). Only open item left: MX precondition enforced by merge confirmation (Warning).
