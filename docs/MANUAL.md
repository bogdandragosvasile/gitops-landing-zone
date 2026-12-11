# GitOps Landing Zone — User Manual

A reproducible local GitOps platform for **Linux + systemd**. It provides one
identity (FreeIPA), one secret store (OpenBao) and one root of trust (a master
key sealed in systemd-creds). Everything starts unattended after a reboot.

> [!NOTE]
> This manual is also served at `https://portal.lz.internal/manual.html`. The
> source is `docs/MANUAL.md` in the landing-zone repository.

## 1. What you get

| Component | Role | Where |
|---|---|---|
| **FreeIPA** | Users, groups, Kerberos: the identity source of truth | compose, `https://ipa.lz.internal` |
| **Keycloak** | OIDC broker; federates FreeIPA over LDAPS | k3d, `https://keycloak.lz.internal` |
| **OpenBao** | Runtime secret store, auto-unsealed (static seal) | compose, `https://bao.lz.internal:8200` |
| **SOPS + age** | Encrypted secrets in git (transport and bootstrap) | `secrets/*.sops.yaml` |
| **systemd-creds** | Holds the age master key, bound to this machine | `~/.config/credstore.encrypted/` or `/etc/credstore.encrypted/` |
| **External Secrets** | OpenBao → Kubernetes Secrets | k3d |
| **Argo CD** | GitOps (app-of-apps), SSO | `https://argocd.lz.internal` |
| **Gitea** + runner | Git, packages, Actions, SSO | `https://gitea.lz.internal` (git over `:3000`) |
| **Prometheus / Grafana / Loki / Alloy** | Metrics, dashboards (SSO), logs | `https://grafana.lz.internal` |
| **cert-manager** | `lz-ca` ClusterIssuer (landing-zone CA) | k3d |
| **MetalLB + Traefik** | LoadBalancer IP `172.20.0.200`, ingress | k3d |
| **CoreDNS (lz-dns)** | Authoritative for `lz.internal`, wildcard to the ingress | compose, `172.20.0.2` |

Authorisation everywhere is driven by two FreeIPA groups:

| Group | Argo CD | Grafana | Gitea | OpenBao |
|---|---|---|---|---|
| `lz-admins` | admin | Admin | site admin | `lz-admin` (everything) |
| `lz-developers` | read-only + sync `dev` project | Editor | user | `lz-developer` (`secret/apps/*`) |

## 2. Requirements

* Linux with **systemd as PID 1** (WSL2: `[boot] systemd=true` in `/etc/wsl.conf`).
* systemd **≥ 256** recommended. The credential is then user-scoped and you never
  need sudo to decrypt it. Older versions use a system credential and `sudo`.
* Docker Engine with compose v2, your user in the `docker` group, cgroup v2.
* 16 GiB RAM (FreeIPA ≈ 2 GiB, Keycloak ≈ 1 GiB, monitoring ≈ 2 GiB), 30 GB of disk.
* x86-64-v3 CPU for the default FreeIPA image (`almalinux-10-*`). On older CPUs,
  set `FREEIPA_IMAGE_TAG=fedora-44` in `config/versions.env`.
* `curl git openssl python3 tar` and sudo **once** (for `/etc/hosts`, plus linger or the
  system unit).

Run `./lz doctor` to check all of this without changing anything.

## 3. Install

```bash
git clone https://github.com/bogdandragosvasile/gitops-landing-zone.git
cd gitops-landing-zone
./lz bootstrap          # ≈ 25–40 min on first run (FreeIPA install is ~15 min)
```

`./lz bootstrap` runs every phase in order. Each phase is idempotent, so you
can resume with `./lz bootstrap --from NN` or re-run a single one with
`--only NN`.

| Phase | What it does |
|---|---|
| 00 | Host checks; pinned, checksum-verified CLIs into `~/.local/bin` |
| 01 | **Master key** → systemd-creds; generate every secret → `secrets/platform.sops.yaml` |
| 02 | `/etc/hosts` block for `*.lz.internal` |
| 03 | `lz start`: decrypt runtime secrets to tmpfs, start DNS, Gitea, OpenBao, FreeIPA |
| 04 | OpenBao init (root token + recovery key → SOPS), audit, kv-v2, policies, seed |
| 05 | FreeIPA groups, users `lzadmin` and `dev`, Keycloak bind account, CA → OpenBao |
| 06 | Gitea admin, org, repo, read-only token for Argo CD → OpenBao |
| 07 | k3d cluster (persistent CoreDNS forward + Traefik config) |
| 08 | OpenBao kubernetes auth for External Secrets |
| 09 | External Secrets + ClusterSecretStore + Argo CD (bootstrap installs) |
| 10 | Render `gitops-repo/` and `app-repos/`, scan for leaked secrets, push to Gitea |
| 11 | App-of-apps; wait for the platform to converge |
| 12 | Build and import the portal and demo images |
| 13 | SSO for Gitea and OpenBao (Argo CD and Grafana are declarative) |
| 14 | End-to-end verification |
| 15 | systemd unit: start on boot |

After phase 01, back up the master key **offline** (see section 5.4) and commit
`.sops.yaml`, `config/age-recipients.txt` and `secrets/`.

## 4. Signing in

Every UI uses **FreeIPA accounts through Keycloak**:

```bash
./lz secrets view .users.lzadmin_password   # lzadmin ∈ lz-admins, lz-developers
./lz secrets view .users.dev_password       # dev     ∈ lz-developers
```

* **Argo CD**: *Log in via FreeIPA (Keycloak)*. CLI: `argocd login argocd.lz.internal --sso --grpc-web --plaintext`.
* **Gitea**: *Sign in with keycloak*. The account is created on first login, and
  `lz-admins` members become site admins.
* **Grafana**: *Sign in with FreeIPA (Keycloak)*. The role comes from the group.
* **OpenBao**: method **OIDC**, role `default`. CLI: `bao login -method=oidc`.
* **FreeIPA UI** (`https://ipa.lz.internal`): `admin` with
  `./lz secrets view .freeipa.admin_password`, or any IPA user for self-service.

Break-glass local admins exist for Argo CD, Grafana, Gitea and Keycloak. Their
passwords are in `./lz secrets view .<service>`.

### Adding people

Users and groups live in FreeIPA only (Keycloak's LDAP link is read-only):

```bash
./lz ipa user-add alice --first=Alice --last=Doe --email=alice@lz.internal --random
./lz ipa group-add-member lz-developers --users=alice
```

`--random` prints a one-time password that must be changed at first login.

Keycloak picks the change up on the next login (or the 5-minute changed-users sync).

### HTTPS and certificate trust

Every UI is served over **HTTPS**, and plain `http://` redirects to it.
The one exception is Headscale, which stays on HTTP because phone Tailscale
apps can't trust a private CA.
- **Ingress certificates** are issued by cert-manager's `lz-ca` ClusterIssuer
  and renewed automatically.
- **OpenBao** uses a certificate from the same landing-zone CA.
- **FreeIPA** has its own CA.

**Phase 05 trusts both CAs on the install host automatically:**
- the OS trust store (Debian/Ubuntu, Fedora/RHEL, Arch, openSUSE), so `curl`,
  `git` and the CLIs work;
- Firefox and Firefox ESR, through an enterprise policy merged into any
  existing `policies.json` (restart Firefox afterwards);
- Chrome/Chromium, through the per-user NSS database (needs `certutil`:
  `libnss3-tools` / `nss-tools`).

```bash
./lz trust            # re-run (idempotent), e.g. after installing a browser
./lz trust --remove   # undo; also done by ./lz teardown --purge
```

Other machines that reach the landing zone need both certificates from
`~/.local/state/gitops-lz/trust/` imported into their trust store.

## 5. Secrets

### 5.1 Model

```
systemd-creds → age identity → secrets/*.sops.yaml (git) → OpenBao → External Secrets → pods
```

* **Platform** secrets are generated once by `./lz init`, stored in SOPS, and
  seeded into OpenBao under `secret/platform/*`.
* **Application** secrets go straight into OpenBao under `secret/apps/<app>`
  (UI or CLI, for `lz-developers`). An `ExternalSecret` delivers them to the
  namespace.
* Nothing in `gitops-repo/` or `app-repos/` is a secret, and phase 10 enforces it.

### 5.2 Everyday commands

```bash
./lz secrets view .grafana              # decrypt one subtree
./lz secrets edit                       # sops edit with the master key loaded
./lz secrets sync                       # push SOPS → OpenBao (ESO refreshes within 1h)
./lz bao kv get -mount=secret platform/gitea      # break-glass root CLI
export SOPS_AGE_KEY_CMD="$PWD/scripts/age-identity"   # plain `sops` works too
```

### 5.3 Application secrets

```bash
# as an lz-developer (OIDC) in the OpenBao UI, or:
./lz bao kv put -mount=secret apps/my-app DATABASE_URL=-   # value on stdin
```

Then commit an `ExternalSecret`. See `gitops-repo/apps-examples/my-app-externalsecret.yaml.example`.

### 5.4 Backing up the master key

> [!WARNING]
> If this machine dies and you have no copy of the age identity, every SOPS file is lost.

* `./lz secrets export-key` prints it once, for paper or an offline vault.
* Or add an offline recipient (for example `age-plugin-yubikey`) to
  `config/age-recipients.txt` and run `./lz secrets recipients`.

Restore on a new machine with `./lz init --import`, then `./lz bootstrap`.

Details, the threat model and rotation are in `docs/SECURITY.md`.

## 6. Daily operations

```bash
./lz status        # credential, containers, OpenBao seal state, Argo CD apps
./lz stop          # k3d stop, compose stop, tmpfs secrets wiped
./lz start         # what the systemd unit runs on boot
./lz service status
./lz backup        # age-encrypted: OpenBao snapshot, Gitea dump, FreeIPA /data, Keycloak DB
./lz restore backups/lz-backup-<ts>.tar.age
./lz teardown      # delete cluster + containers (volumes kept); --purge deletes data
```

The unit is `systemctl --user status gitops-lz` (user scope) or
`systemctl status gitops-lz` (system scope). On boot it waits for Docker,
decrypts the runtime secrets into its RuntimeDirectory (tmpfs), starts compose
and k3d, and OpenBao unseals itself.

## 7. Deploying your own application

See `docs/ADD_YOUR_APP.md`. In short:

1. Create `platform/my-app` in Gitea with `manifests/`. Argo CD can already read
   every repo in the org.
2. Copy `gitops-repo/apps-examples/my-app.yaml.example` to `apps/my-app.yaml` and push.
3. Use host `my-app.lz.internal`. It resolves in-cluster automatically (wildcard);
   on the host, add it to `INGRESS_HOSTS` in `config/lz.conf` and run `./lz hosts`.
4. Secrets: OpenBao `secret/apps/my-app` plus an `ExternalSecret`.
5. SSO: add a client to `gitops-repo/manifests/keycloak-config/realm.yaml`.

## 8. Headscale (mobile access)

Headscale runs at `http://headscale.lz.internal` and ships split DNS for
`lz.internal`. Register the landing-zone host as a subnet router for
`172.20.0.0/24`, and phones on the tailnet can reach every service by name.
Full steps are in `app-repos/headscale/README.md`.

## 9. Upgrading

Every version is pinned in `config/versions.env`, and Renovate opens PRs
against it. To upgrade by hand: edit the file, then run

```bash
./lz bootstrap --only 03   # compose images (OpenBao, FreeIPA, Gitea, PostgreSQL, CoreDNS)
./lz bootstrap --only 10   # re-render + push → Argo CD upgrades charts and in-cluster images
```

> [!IMPORTANT]
> FreeIPA can only be upgraded in place within the same OS major version
> (`almalinux-10-*`). PostgreSQL major upgrades need a dump and restore.

## 10. Troubleshooting

| Symptom | Check / fix |
|---|---|
| `lz start`: "not tmpfs" | `$XDG_RUNTIME_DIR` is unset (e.g. `su` without login). Use `machinectl shell` or a real login session. |
| OpenBao stays sealed | `./lz status`; the seal key file must exist in `$XDG_RUNTIME_DIR/gitops-lz/secrets/`; `docker logs openbao` |
| FreeIPA container exits immediately | cgroup v2 + `cgroup: host` required. On rootful Docker the upstream-preferred alternative is `userns-remap` (see `docs/TROUBLESHOOTING.md`). |
| FreeIPA "CPU does not support x86-64-v3" | `FREEIPA_IMAGE_TAG=fedora-44` in `config/versions.env` |
| ExternalSecret `SecretSyncedError` | `kubectl -n external-secrets logs deploy/external-secrets`; `kubectl get clustersecretstore openbao -o yaml` |
| Keycloak login: "invalid credentials" for an IPA user | phase 14's federation check; `docker exec freeipa ipa user-status <uid>` (locked?) |
| Argo CD cannot reach Gitea | `kubectl run -it --rm t --image=busybox -- nslookup gitea.lz.internal` (should be `172.20.0.10`) |
| Grafana/Gitea OIDC redirect errors | redirect URIs live in `realm.yaml`; re-sync the `keycloak-config` app |
| `systemd-creds: … Operation not permitted` | user scope needs systemd ≥ 256; set `LZ_CRED_SCOPE=system` in `config/lz.local.conf` before `./lz init` |

More detail is in `docs/TROUBLESHOOTING.md`.
