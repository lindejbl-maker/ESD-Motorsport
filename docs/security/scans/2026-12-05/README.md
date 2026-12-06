# Raw scan output, 2026-12-05

These are the raw outputs of the testssl and ZAP baseline scans described in `docs/security/firebase-hosting.md` (sections 4 and 8). They were copied unchanged from the session's output files on 2026-12-06. They are a record of what the tools printed; they are not a CI run, they were not produced by a committed script, and nothing here proves the scans can be repeated with the same result.

| File                                       | Tool                  | Target                                                       |
| ------------------------------------------ | --------------------- | ------------------------------------------------------------ |
| `testssl-web-app.txt`                      | testssl 3.2           | `esdmotorsport-prod.web.app`                                 |
| `testssl-www.txt`                          | testssl 3.2           | `www.esdmotorsport.com`                                      |
| `testssl-apex-before-redirect-removed.txt` | testssl 3.2           | `esdmotorsport.com` while it still redirected to `www`       |
| `testssl-apex-after-redirect-removed.txt`  | testssl 3.2           | `esdmotorsport.com` after the redirect was removed           |
| `zap-baseline-web-app.txt`                 | ZAP baseline          | `https://esdmotorsport-prod.web.app`                         |
| `zap-baseline-www.txt`                     | ZAP baseline          | `https://www.esdmotorsport.com`                              |
| `zap-baseline-apex.txt`                    | ZAP baseline (`-m 2`) | `https://esdmotorsport.com` (after the redirect was removed) |

Notes:

- The exact commands are known only for the apex ZAP baseline (`zap-baseline.py -t https://esdmotorsport.com -m 2`). The other commands were not saved.
- The testssl files start with the container's platform warning; that is part of the raw output.
- The ZAP active scan was not run. These files cover the passive baseline only.
- `testssl-web-app.txt` ends with `exit=0` and `zap-baseline-web-app.txt` ends with `exit=2`. These look like lines added by the session's wrapper, not tool output; ZAP's exit code 2 is its code for warnings without failures. The testssl version (3.2) rests on the session record, as none of the saved files shows a version banner.
- The testssl files are plain text without severity labels. Three of them (web.app, www, apex after the change) contain a BREACH "potentially NOT ok" line, and all four contain a LUCKY13 "potentially VULNERABLE" line, which were not assessed further. The "no HIGH or CRITICAL" statements in the threat note come from the session's reading of the tool's output at the time, not from these files.
- Only the files listed above are included.
