---
name: gitea-api
description: Call the Gitea REST API as the admin. Use for repo, org and user operations.
allowed-tools: Bash(curl *) Bash(./lz *) Read
---

# Gitea API call

Arguments: `<METHOD> <endpoint> [json-body]`, e.g. `GET /api/v1/repos/platform/gitops-infra`.

```bash
source scripts/lib/creds.sh
curl -fsS -X <METHOD> -H 'Content-Type: application/json' \
  -K <(printf 'user = "%s:%s"\n' "$GITEA_ADMIN_USER" "$(secret_get .gitea.admin_password)") \
  [--data-binary '<body>'] "http://127.0.0.1:${GITEA_HTTP_PORT}<endpoint>"
```

Credentials go through `-K <(...)` so they never appear in argv. Report the JSON response.
