---
name: project-kit-upgrades
description: How to judge test coverage on AI Governance Kit upgrade diffs (vendored scripts/, .claude/ gate files) in this repo, incl. the in-repo kit gate test harness
metadata:
  type: project
---

Kit upgrade diffs (e.g. 2.26.1 -> 2.28.0, reviewed 2026-12-06) touch installer-vendored gate scripts. Until round 5 of that upgrade the
repo had NO in-repo tests for scripts/*.sh. Round 5 added tests/kit/run-kit-gate-tests.sh (plain bash, throwaway temp repos, copies the
scripts in) run on every commit by .claude/ci-checks.d/14-kit-gate-tests.sh. Integrity is also pinned by .claude/.kit-installed-hashes.

**Why:** these are facts about this repo, not a severity rule. How serious a missing test is stays the lane's own judgement under
its agent instructions; a request from the author agent is not a reason to lower it, and no user decision to do so is recorded.

**How to apply:** check (1) no vitest config / coverage-floor / stryker / no-skips file changed, (2) pre-commit runs
`ci-local.sh --no-tests`, so any new non-slow .claude/ci-checks.d/*.sh runs on every commit: check it would pass here,
(3) SubagentStop matchers in settings.json are regex-ish: "code-reviewer" may also match lane agents (record-pr-review.sh
filters agent_type itself).
Round 2+ of a lane review: the staged diff also holds the recorder's own .claude/defects.jsonl lines (source "review",
commit = parent HEAD) and the lanes' memory files: expected data, not a loosened gate. Re-check every earlier finding: one still present
is reported again at its original severity; DEFECT: lines only for new ones (the recorder de-duplicates).
Round 4: untested gate logic is Critical under the agent rule; "tested upstream" is not a test in this repository.
Round 5 lessons (harness review): check EVERY call site of a repeated gate action, not just one (record-review.sh void_lanes has 6
sites; only the REVIEW-VERDICT: FAIL one was tested; security-verdict/OWASP/no-verdict need .claude/security-paths + security-sensitive.sh
in the temp repo and stop_hook_active:true). The guard has TWO path lists (GATE_PATHS for Write/Edit, GATE_IN_CMD for Bash): test
additions in both. Record-review removes the marker at the start of every agent run (l.199), so "marker absent after X" assertions do
not discriminate; assert on lane records / RC instead. kit-readiness.sh/kit-loop.sh untested = Warning while no gate reads .claude/.readiness.
