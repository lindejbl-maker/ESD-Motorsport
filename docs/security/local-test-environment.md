# Threat note: local test environment (OrbStack / Docker)

- **Change:** adds `test-env/` (nginx container serving the static site on 127.0.0.1:18473), a `.dockerignore`, `.claude/dast-url` and `.claude/dast-active`, an identity-header guard for the active scan (`.claude/dast-identity`), and turns on the Kit's web-hygiene and DAST checks (ZAP baseline, ZAP active scan, Nuclei, testssl) against that container.
- **Author / date:** Claude Code with Adrian Linde, 2026-12-04
- **Status:** reviewed (see section 9); owner acceptance not recorded

## 1. What is protected

- The developer machine and its network: scanners send attack traffic, so they must hit only the throwaway container.
- Any real site: the scanners must never be pointed at production or someone else's host.
- Data class: public marketing content only. The container holds a copy of the site files and no data, secrets or accounts.

## 2. Who can reach it

| Actor                              | Can reach it how                                                                                     | Meant to? |
| ---------------------------------- | ---------------------------------------------------------------------------------------------------- | --------- |
| Anonymous internet                 | Not reachable: the port is published on 127.0.0.1 only.                                              | No        |
| Other devices on the local network | Not reachable for the same reason.                                                                   | No        |
| Operator / admin                   | Starts and stops it with `docker compose`; scanner containers reach it as host.docker.internal:18473 | Yes       |
| Another internal service           | Other local containers could reach the host port; none of them hold anything related to it.          | Tolerated |

## 3. Trust boundaries and data flow

```
[scanner containers: ZAP, Nuclei] --(attack traffic)--> [host 127.0.0.1:18473] --> [nginx container: static files only]
```

The scanners are the untrusted side only in the sense that they send hostile requests. The target holds nothing to steal or change.

## 4. What could go wrong

| Threat                     | Example here                                            | Control                                                                                                                                                                                                               | Where                                                                                              |
| -------------------------- | ------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| **Tampering**              | An active scan hits a real or shared system by mistake  | URL lives in one file; the active scan needs an exact confirmation line, a test-looking host, and the target must send the header named in `.claude/dast-identity` (it fails closed if that file is missing or empty) | `.claude/dast-url`, `.claude/dast-active`, `.claude/dast-identity`, `31-dast-zap-full-api.slow.sh` |
| **Information disclosure** | The container is reachable from the network             | Published on 127.0.0.1 only                                                                                                                                                                                           | `test-env/compose.yaml`                                                                            |
| **Information disclosure** | Secrets or repo history baked into the image            | `.dockerignore` allows only the site files; the Dockerfile copies explicit paths                                                                                                                                      | `.dockerignore`, `test-env/Dockerfile`                                                             |
| **Elevation of privilege** | A vulnerability in nginx gives a shell in the container | Unprivileged nginx image, read-only root filesystem, all capabilities dropped, no-new-privileges, no volumes, no secrets                                                                                              | `test-env/compose.yaml`                                                                            |
| **Denial of service**      | The active scan overloads the machine                   | The spider is limited to 5 minutes (`-m 5`); the active scan itself has no time cap and is bounded only by the few URLs of this small static site. The container has pid and memory limits and is disposable          | `31-dast-zap-full-api.slow.sh`                                                                     |
| **Tampering**              | Scanner or base images change underneath us             | Base image pinned by tag; ZAP and Nuclei use their published images (Nuclei `latest` is unpinned, see section 7)                                                                                                      | `test-env/Dockerfile`                                                                              |

## 5. Abuse cases

Worst case is someone copying the DAST URL file to a real host and running the active scan. The confirmation-line, test-host and identity-header checks make that fail rather than run: another service on the same port does not send the header, and a URL with user info or odd characters is rejected, and the repository holds no production address.

## 6. Dependencies and infrastructure

- `nginxinc/nginx-unprivileged:1.28-alpine` for the test site.
- Scanner images pulled by the Kit scripts: `ghcr.io/zaproxy/zaproxy:stable`, `projectdiscovery/nuclei:latest`, testssl.
- A local Docker engine (OrbStack). No cloud resources, no new permissions, no network path beyond localhost.
- The nginx security headers (CSP, frame protection, nosniff, referrer and permissions policy, COOP/CORP) are what a production host for this site is expected to send. The real GCP hosting must send the same headers.

## 7. Knowingly accepted

- `.claude/ci-checks.d/31-dast-zap-full-api.slow.sh` is a locally owned copy: the stock script runs ZAP as the host user id, which cannot write ZAP's home inside the image, so the active scan could not start. The `--user` flag was removed, and two guards were added to it: stricter host parsing and the identity-header check. A Kit update must not drop them. The scan target is the disposable container, so running as the image's default user is acceptable.
- The scanner images are not pinned to digests: ZAP (`stable`), Nuclei (`latest`) and testssl (`latest`). Accepted while the target is a local container; pin them (for Nuclei via `.claude/nuclei-image`) if a scan is ever pointed at anything else.
- testssl has nothing to test over plain http. TLS settings are the hosting platform's job and are not covered here.
- The ZAP baseline reports four low-risk warnings (a comment in the page source, cacheable content, no integrity attribute on the Google Fonts stylesheet, no cross-origin embedder policy header). They do not fail the check. The active scan adds one more: ZAP tried to bypass a 403 on two URLs (nginx returns 403 or 404 for paths that do not exist; nothing protected sits behind them). Neither scan fails on warnings.

## 8. Open questions

- Which headers will the GCP hosting actually send? This note and `test-env/nginx.conf` assume the set above. Production over https must also send `Strict-Transport-Security`; plain http here cannot show it.

## 9. Review

Recorded 2026-12-05 from the review history. This section is a factual record; it is not the review marker the Kit's gates read.

- **Reviewer:** the `code-reviewer` agent (pinned to `claude-opus-5-5` in `.claude/agents/code-reviewer.md`), reviewing as an attacker, with the verdict recorded by the review recorder. No record here confirms which model actually ran.
- **Change reviewed:** PR #4 (merge commit `3803873`, 2026-12-05): the `test-env/` container and the web and DAST checks. The reviewer's findings are logged in `.claude/defects.jsonl` (entries 20 to 24, dated 2026-12-04: an unverified scan-target identity, a spider-cap description that did not match the code, an end-of-life base image tag, a host-parsing bypass in the allow-list check, and a fail-open guard on an empty identity). The PR does not record the number of rounds, and none is claimed here.
- **Scan results recorded in the PR:** security headers, ZAP baseline, ZAP active scan (140 pass, 0 fail; the PR counts 2 low-risk alerts, which are the 403-bypass attempt on two URLs described in section 7), Nuclei and testssl all exited 0 against the test container.
- **Known limits:** the active scan only targets the test container (an identity-header check makes it fail closed); scanner images are not pinned to digests, which is accepted in section 7; testssl has nothing to test over plain http. The test container is not production: see `firebase-hosting.md` for the live host. Check 13 compares the headers configured in `firebase.json` to this copy's `nginx.conf` (minus X-Test-Env); Firebase also adds HSTS itself, and the check guards against accidental drift only.
- **Owner acceptance:** not recorded. Adrian Linde to confirm.
