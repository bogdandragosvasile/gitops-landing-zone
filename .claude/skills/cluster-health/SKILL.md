---
name: cluster-health
description: Full landing-zone verification — compose services, OpenBao seal, ESO, ArgoCD apps, in-cluster DNS, Keycloak↔FreeIPA federation, SSO wiring.
allowed-tools: Bash(./lz *) Bash(kubectl *)
---

# Cluster health

Run `./lz bootstrap --only 14` (read-only checks) and `./lz status`.

Additionally, on failure:
- `kubectl get pods -A | grep -vE 'Running|Completed'`
- `kubectl get externalsecrets -A` — anything not `SecretSynced`?
- `docker logs --tail 50 openbao` / `docker logs --tail 50 freeipa`

Report PASS/FAIL per check with the failing detail. Never include secret values.
