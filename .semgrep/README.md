# Project Semgrep rules

Every `*.yml` / `*.yaml` file in this folder is run by `.claude/ci-checks.d/27-sast-plus.slow.sh` (turned on with
`install-agent-governance-kit.sh --with=sast-plus`) next to the generic rule packs. Write a rule for each invariant a
generic pack cannot know about, above all access control (OWASP A01), the flaw tools find least often.

Example: every Express route handler must call `authorize(` before it touches data. Save as `.semgrep/routes-authorize.yml`:

```yaml
rules:
  - id: route-without-authorize
    languages: [javascript, typescript]
    severity: ERROR
    message: Route handler does not call authorize() before using the request
    patterns:
      - pattern-either:
          - pattern: $APP.$METHOD($PATH, async (req, res) => { ... })
          - pattern: $APP.$METHOD($PATH, (req, res) => { ... })
      - pattern-not: $APP.$METHOD($PATH, async (req, res) => { ... authorize(...); ... })
      - pattern-not: $APP.$METHOD($PATH, (req, res) => { ... authorize(...); ... })
      - metavariable-regex:
          metavariable: $METHOD
          regex: ^(get|post|put|patch|delete)$
```

Test a rule with `semgrep --config .semgrep --test` (put a file beside it with `# ruleid:` / `# ok:` comments), and keep
rules small and specific: a noisy rule gets waived and then ignored. Editing this folder asks the user (the guard
protects it), because deleting a rule silently switches a check off.
