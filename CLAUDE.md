# GitOps Landing Zone — agent guide

Local GitOps platform for **Linux + systemd**. Entry point: `./lz` (see `./lz help`).
Read `docs/SECURITY.md` before touching anything secret-related.

## Architecture

```
compose (docker network ${DOCKER_NETWORK} 172.20.0.0/24)     k3d cluster (k3s)
  lz-dns   172.20.0.2  authoritative lz.internal            Traefik → MetalLB 172.20.0.200
  gitea    172.20.0.10 (+ postgres, act_runner)             Argo CD (app-of-apps, self-managed)
  openbao  172.20.0.11 raft, TLS, static seal               External Secrets → ClusterSecretStore openbao
  freeipa  172.20.0.12 users/groups/Kerberos                Keycloak (+postgres, realm-as-code)
                                                            kube-prometheus-stack, Loki, Alloy
                                                            cert-manager (lz-ca), MetalLB, portal, demo apps
```

Secrets: `systemd-creds → age → secrets/*.sops.yaml → OpenBao → ESO → pods`.
Identity: `FreeIPA → (LDAPS) → Keycloak → (OIDC, groups claim) → Argo CD / Gitea / Grafana / OpenBao`.

## Agent federation

```
orchestrator (depth 0)
├── platform-infra (1)
│   ├── cluster-lifecycle (2) — network, compose, k3d, metallb, images, systemd unit
│   └── gitea-argocd (2)      — gitea, ESO/argocd bootstrap, render+push, app-of-apps
├── security (1)              — systemd-creds, sops/age, openbao, ESO, cert-manager, netpol
├── identity (1)              — freeipa, keycloak realm, SSO wiring
└── observability (1)         — prometheus, grafana, loki, alloy
```

Agents coordinate through `.claude/team-state.json` (flags: `cluster_ready`,
`openbao_ready`, `argocd_ready`, `keycloak_ready`, `monitoring_ready`).

## Skills

`/bootstrap-phase` `/sops-secret` `/openbao-kv` `/cluster-health` `/kubectl-status`
`/argocd-sync` `/docker-build-import` `/helm-validate` `/gitea-api` `/keycloak-admin`
`/kustomize-build` `/grafana-dashboard` `/netpol-test`

## Hard rules

1. **Never print, log, commit or paste a decrypted secret.** Use `./lz secrets view` only when the user explicitly asks for a value.
2. **Never run `./lz secrets export-key`** (human-only, offline backup) or `./lz teardown --purge`.
3. **No `kind: Secret` in git**: use an `ExternalSecret` that reads from OpenBao.
4. **Templates get non-secret variables only** (`LZ_TEMPLATE_VARS` in `scripts/lib/common.sh`). Phase 10 canary-scans rendered output against every SOPS value.
5. **Versions live in `config/versions.env` only.** Applications reference `${CHART_*}`.
6. Users and groups are created in **FreeIPA**; the Keycloak LDAP provider is read-only. Realm changes go in `gitops-repo/manifests/keycloak-config/realm.yaml`.
7. Run `tests/secrets-flow.sh` and `tests/validate-manifests.sh` before proposing changes.

## Key invariants

- Container secret files exist only in tmpfs (`$LZ_RUNTIME_DIR/secrets`); `lz stop` wipes them.
- k3s re-applies `coredns-custom` and the Traefik `HelmChartConfig` on every start, so there's nothing to re-patch after a restart.
- k3d's image importer breaks on multi-arch: build single-arch, `ctr import` (`scripts/lib/images.sh`); `imagePullPolicy: Never`.
- Argo CD can cache stale revisions: `kubectl -n argocd rollout restart deploy/argocd-repo-server`.
- FreeIPA upgrades only within the same OS major (`almalinux-10-*`).
