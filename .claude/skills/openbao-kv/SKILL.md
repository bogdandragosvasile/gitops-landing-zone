---
name: openbao-kv
description: Store an application secret in OpenBao and deliver it to a namespace with an ExternalSecret. Use when an app needs credentials.
allowed-tools: Bash(./lz bao *) Bash(kubectl *) Read Write
---

# Application secret via OpenBao

Arguments: `<app-name> <key>` — the value comes from the user, never from you.

1. The user writes the value (UI: `https://bao.<domain>:8200`, method OIDC; or CLI):
   `./lz bao kv put -mount=secret apps/<app-name> <key>=-` (value on stdin)
2. Create `manifests/externalsecret.yaml` in the app repo from
   `gitops-repo/apps-examples/my-app-externalsecret.yaml.example`.
3. Commit + push the app repo; ArgoCD syncs, ESO creates the Secret.
4. Verify: `kubectl -n <ns> get externalsecret <app-name>` → `Ready=True`.

Never write a `kind: Secret` manifest.
