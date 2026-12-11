---
name: sops-secret
description: Inspect or change platform secrets (SOPS + age, master key in systemd-creds) and push them to OpenBao. Use when rotating or adding a platform secret.
allowed-tools: Bash(./lz *) Read
---

# SOPS secrets

The master key never leaves systemd-creds; `./lz` decrypts in memory only.

- Structure (keys only, no values): `./lz secrets view | yq 'keys'` — then drill down with `.gitea | keys`.
- Change or add: `./lz secrets edit` (opens `$EDITOR` through `sops edit`).
- Push to OpenBao (ESO refreshes pods within the ExternalSecret refreshInterval): `./lz secrets sync`.
- Services whose password is set at install time (Gitea admin, FreeIPA users, Keycloak bind account) re-sync when you re-run their phase: `./lz bootstrap --only 05` / `--only 06`.

Rules: never print a value unless the user explicitly asks for that one value; never run `./lz secrets export-key`.
