# AI Governance Kit 2.26.1: feedback from applying it to ESD-Motorsport

Observed while applying the Kit to a small static site (HTML, CSS, JS, GCP-bound) and enabling its opt-in checks on 2026-12-04 and 2026-12-05. Everything below happened in this repo; none of it is speculation. Ordered by how much it cost.

## 1. The run dashboard under-reports and does not say so

- Only some scripts call `scripts/kit-run-record.sh`: the `ci-local.sh` steps, the review and PR recorders, the push and merge approval gates, the review-marker guard and the two release gates. The git hooks (`pre-commit`, `pre-push`, `commit-msg`, `post-commit`), `defect-density.sh`, `count-kloc.sh`, `log-defect.sh`, `density-trend-audit.sh`, `init-defect-density-baseline.sh` and the helper scripts never write to the log.
- The page shows those rows as "never ran". They did run: the pre-commit hook ran on every commit, and the density report ran in every slow CI run (as `ci.check-40-defect-density-report`, not as `density.*`).
- The reviewer canary ran and caught 9 of 9, but the `canary.reviewer-canary` row stayed "never ran". The same goes for the slow-pass merge gate, which is enforced inside the merge-approval gate.
- Result: the owner sees about a third of the page as "never ran" and reads it as broken tools.
- Suggestions: add recorder calls to the scripts above; or show a separate state ("not instrumented") for functions that cannot record; or map `ci.check-*` runs onto the functions they exercise. The header already says the page is "a REPORT, not evidence", which is easy to miss.

## 2. The dashboard is a snapshot and nothing refreshes it

- `scripts/kit-dashboard.sh` writes `index.html` and `latest.json` once. No hook or CI step calls it, so the page was stale (498 vs 585 log records on 2026-12-04) within minutes of use.
- Suggestions: regenerate at the end of `ci-local.sh` and after a commit; or print "generated at ... (N newer records)" on the page.

## 3. `count-kloc.sh` counts `.claude`

- It counted the generated dashboard page and the per-agent worktree copies of the site under `.claude/worktrees`, inflating the KLOC denominator. We keep a locally owned copy that excludes `.claude` (`--exclude-dir` for cloc, and in the `find` fallback).
- Suggestion: exclude `.claude` upstream.

## 4. The stock no-skips check cannot read Vitest 5

- Vitest 5 with `--reporter=json` writes the report to `.vitest/json/output.json` and prints only a "report written" line, so `35-no-skipped-tests.slow.sh` failed with "could not count skipped tests (got '')".
- We worked around it with a `.claude/skipped-tests-command` one-liner (`--outputFile`, then `jq`).
- Suggestion: pass `--outputFile` and read the file, or read the file when stdout holds no JSON.

## 5. The stock ZAP active-scan script: three problems

- **It cannot start ZAP on macOS with OrbStack.** It runs the container with `--user "$(id -u):$(id -g)"`; ZAP then prints "Failed to start ZAP :(" because that uid cannot write ZAP's home inside the image. Without `--user` it starts. We keep a locally owned copy without the flag.
- **The test-host check can be fooled.** The host is extracted with `sed -E 's#^[a-z]+://([^/:]+).*#\1#'`, which does not stop at `?` or user info. A URL with a test-looking name in the user-info part, or after a `?`, passes the allowlist while ZAP attacks a different host. Our copy rejects any URL containing `@`, stops at `/ ? # :` and requires the host to match `^[A-Za-z0-9.-]+$`.
- **It cannot tell what it is attacking.** `host.docker.internal:<port>` means "whatever listens on that port" (we use 18473; 8080 is far more likely to collide). If the test container is down and another local app holds the port, the confirmation line and the host pattern both pass and the active scan hits that app. We added an identity-header check (`.claude/dast-identity`) that refuses the scan unless the target sends a known header, and it fails closed if the file is missing or has no header line (an empty header value would otherwise match the blank line that ends a header block).
- Suggestion: build an optional identity check, and the stricter host parsing, into the stock script.

## 6. `ci-local.sh --heavy` makes billed model calls without saying so

- To refresh the mutation record we ran `--heavy`, which also ran the reviewer canary (nine model calls). Nothing in the command or its output warns about cost.
- Suggestion: print a one-line cost notice before the canary starts, or let `--heavy` take a list of checks.

## 7. The review gate reads too much into command text

- The PreToolUse guard has a read-only allowlist, but it is narrow: it lets through one command, or a pipe into `head`, `tail`, `wc`, `grep`, `diff` or `cmp`, whose first verb is on a short list (`cat`, `ls`, `grep`, `head`, `test`, `git log/show/diff`, ...), written with plain characters only (`2>&1` and `>/dev/null` are ignored). Common read-only shapes such as `cd ... && ls`, quoted paths, `find`, `jq`, `sed`, or a pipe into `jq` or `sort` are blocked when their text mentions a marker or the review input folder. We hit this several times while only inspecting files; each time we had to rewrite the command.
- Suggestion: widen the read-only allowlist, or decide on the write target instead of on mentions of the names.

## 8. A large diff silently stops a review from being recorded

- The recorder declined a review because the reviewer read 923 of 8,636 diff lines (almost all of it a generated lockfile). The only trace was a line in `.claude/.recorder.log`; the reviewer itself reported PASS.
- Suggestion: tell the reviewer in its result, or leave lockfiles out of the review input and list them separately.

## 9. Pull-request reviews lack the security inputs

- `security-sensitive.txt` is generated from the staged diff, so for a PR review (clean tree) it was empty even though the PR added `package.json` and `package-lock.json`. The reviewer had to notice this itself and decide to apply the OWASP scorecard anyway.
- Suggestion: compute it from the PR diff when a PR review is prepared (`prepare-review.sh --pr N`).

## 10. The diff-tests gate blocks a formatting-only commit

- A Prettier-only reformat of three source files was refused ("source changed with no test file in the change"). We had to bundle it with the unit tests.
- Suggestion: a documented, narrow waiver for commits that provably change only whitespace (for example when `git diff -w` is empty).

## 11. The personal-data check flags example URLs in comments

- A comment explaining a URL trick (`name@host` with a dot in it) was flagged as an email address. We reworded the comment.
- `.claude/pii-allow` would also have worked. Low priority: a note in the failure message that comments count (and that `pii-allow` exists) would save time.

## 12. Smaller things

- The infra gate patterns cover Terraform, cloud CLIs and registry pushes, but not `docker compose up` or `docker run`, so a local test container needs no approval. That seems right, but the default pattern list does not say it.
- `--list-options` shows `deps` and `supply-chain` as "looks applicable now: re-check" after a `package.json` appears, but nothing re-prompts. The stale "not applicable" records stayed until a PR review caught them.
- Enabling `supply-chain` on a fresh Node project fails on its first run until the licence, install-script and osv allow-lists are filled in. The failure messages are clear; a "seed from the current lockfile for review" mode would be quicker.
