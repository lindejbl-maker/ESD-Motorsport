# Project checks for scripts/ci-local.sh

Every `*.sh` file in this folder runs, in name order, each time `scripts/ci-local.sh`
runs (pre-commit, by hand, and from any hosted CI). A file fails the build by exiting
non-zero. Put this stack's own checks here: lint, type-check, format check, build,
dependency audit, `gitleaks detect`, E2E. Example `10-lint.sh`:

    #!/bin/bash
    set -e
    npm run lint        # or: ruff check . / golangci-lint run / cargo clippy

Keep each file fast enough to run on every commit; put slow suites behind an
environment guard or in the hosted pipeline only. Files are run with `bash`, so they
need no executable bit.
