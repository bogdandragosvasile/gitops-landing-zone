# AGENTS.md — operating guide for AI agents

This repository is meant to be **operated through an AI coding agent** (Claude
Code, Codex, Cursor, Gemini CLI, Copilot, Aider…). The human states intent
("install it", "add my app", "rotate the Grafana password"). The agent runs
`./lz`, edits files, tests, and reports back.

This file is the single source of truth for agents. `CLAUDE.md` imports it.
Read it fully before acting, then read `docs/SECURITY.md` before touching
anything secret-related.

---

## 1. What this repository is

A reproducible **local GitOps platform for Linux + systemd**:

```
systemd-creds ─▶ age identity ─▶ secrets/*.sops.yaml (git) ─▶ OpenBao ─▶ External Secrets ─▶ pods
FreeIPA ─(LDAPS)─▶ Keycloak ─(OIDC + groups claim)─▶ Argo CD · Gitea · Grafana · OpenBao
```

| Layer | Runs in | Components |
|---|---|---|
| Host | systemd | `gitops-lz` unit, systemd-creds credential `gitops-lz-age` |
| Compose (`compose/compose.yaml`, network `gitops` 172.20.0.0/24) | Docker | `lz-dns` .2 (CoreDNS), `gitea` .10 (+ `gitea-db`, `gitea-runner`), `openbao` .11, `freeipa` .12 |
| Cluster (`k3d/k3d-config.yaml`) | k3d / k3s | Argo CD (app-of-apps), External Secrets, Keycloak (+ Postgres, realm-as-code), MetalLB (ingress 172.20.0.200), Traefik, cert-manager (`lz-ca`), kube-prometheus-stack, Loki, Alloy, portal, demo apps |

Diagrams are in `docs/ARCHITECTURE.md`. The everyday human manual is
`docs/MANUAL.md`.

## 2. Map of the repository

| Path | What it is | Edit? |
|---|---|---|
| `lz` | The only entry point (`./lz help`) | yes, carefully |
| `config/lz.conf` | Non-secret settings: domain, IPs, ports, groups | yes; put per-machine overrides in `config/lz.local.conf` (gitignored) |
| `config/versions.env` | **Every** pinned version (tools, images, charts) | yes; this is the only place versions live |
| `secrets/*.sops.yaml` | Encrypted secrets | **only** via `./lz secrets edit` / `./lz sops` |
| `.sops.yaml`, `config/age-recipients.txt` | Public recipients | via `./lz secrets recipients` |
| `scripts/phases/NN-*.sh` | Idempotent bootstrap phases 00–15 | yes |
| `scripts/lib/*.sh` | `common` (config, logging, render), `creds` (systemd-creds + SOPS), `bao`, `pki`, `runtime`, `images` | yes |
| `compose/` | Compose stack, CoreDNS zone, OpenBao config + policies | yes |
| `k3d/`, `systemd/` | Cluster config, unit templates | yes |
| `gitops-repo/` | **Templates** rendered and pushed to Gitea as `platform/gitops-infra`; Argo CD syncs from there | yes, then `./lz bootstrap --only 10` |
| `app-repos/<app>/` | Demo apps, each pushed as its own Gitea repo | yes |
| `tests/` | `secrets-flow.sh`, `openbao-integration.sh`, `validate-manifests.sh`, mocks | yes |
| `.claude/` | Claude Code sub-agents + skills (usable as playbooks by any agent) | yes |
| `docs/` | Manual, security, troubleshooting, add-your-app, architecture | keep in sync with code |

`gitops-repo/` files are templates. `${VAR}` placeholders are rendered from
the whitelist `LZ_TEMPLATE_VARS` in `scripts/lib/common.sh`. Rendering fails on
unset variables. Placeholders never hold secrets.

## 3. Hard rules (never break these)

1. **Never print, log, commit, paste or summarise a decrypted secret.** Use
   `./lz secrets view <path>` only when the human explicitly asks for that
   specific value, then show just that one value.
2. **Never run** `./lz secrets export-key`, `./lz teardown --purge`,
   `docker compose down -v`, `systemd-creds decrypt`, `k3d cluster delete`, or
   `git push --force` on `main`. These are human-only. Explain what they do and
   let the human run them.
3. **Never write a `kind: Secret` manifest** or put a credential in a values
   file, template, env var in compose, URL, or command-line argument. Use an
   `ExternalSecret` that reads from OpenBao, files in tmpfs, stdin, or
   `curl -K <(…)` / `GIT_ASKPASS`.
4. **Never add a secret to `LZ_TEMPLATE_VARS`.** Phase 10 canary-scans the
   rendered tree against every SOPS value and refuses to push on a hit. Don't
   bypass that scan; fix the leak instead.
5. **Users and groups are created in FreeIPA**, never in Keycloak (its LDAP
   provider is read-only). Realm changes go in
   `gitops-repo/manifests/keycloak-config/realm.yaml`, never click-ops.
6. **Versions live only in `config/versions.env`.** Manifests reference `${CHART_*}` / `${*_VERSION}`.
7. **Use `./lz` for platform operations.** Don't hand-roll `docker compose`,
   `bao`, or `sops` commands with secrets: `./lz bao …`, `./lz ipa …` and `./lz sops …` load
   the keys safely.
8. **Run the tests before you commit** (section 7). Report honestly what you
   ran and what you couldn't, e.g. "no Docker here, so not run live".
9. **Every Ingress is HTTPS** (`lz-ca` issuer, `tls:`, redirect middleware;
   see `docs/ADD_YOUR_APP.md` section 7). validate-manifests enforces it. Never add
   `--insecure`/`-k` to get past a certificate error: run `./lz trust`, or pass
   `--cacert ~/.local/state/gitops-lz/ca.crt`.
10. Don't weaken security to make something work: no `--insecure`, no
   `tls_skip_verify`, no wider OpenBao policies, no open NetworkPolicies, no
   `0.0.0.0` binds. Ask the human first.

## 4. What needs the human

The agent can't (and shouldn't) do these. Ask for them clearly, and only when
they're actually needed:

| Moment | What the human does | Why |
|---|---|---|
| Phase 00 (first run) | Be in the `docker` group; log out and in if just added | Docker socket access |
| Phase 02 / `./lz hosts` | Type the sudo password | writes `/etc/hosts` |
| Phase 05 / `./lz trust` | sudo (same session) | adds the landing-zone + FreeIPA CAs to the OS trust store and browser policies |
| Phase 15 / `./lz service install` | sudo once (linger, or the system unit when systemd < 256) | boot-time autostart |
| `LZ_CRED_SCOPE=system` hosts | sudo for `systemd-creds encrypt/decrypt` | system credential store |
| Right after phase 01 | **Back up the master key offline**: `./lz secrets export-key` to paper or an offline vault, or add a YubiKey/offline age recipient | without it, losing the machine loses every secret |
| Restoring on a new host | Paste the backed-up identity into `./lz init --import` | the agent must never see or handle it |
| Browser actions | First SSO login, trusting the CA in the browser, GitHub device codes | interactive |

If a phase needs sudo and you have no TTY, stop and ask the human to run
`./lz bootstrap --only NN` themselves.

## 5. Playbooks

Each playbook is a sequence the agent can run end to end. Commands are run from
the repo root.

### 5.1 First install ("set it up")

1. `./lz doctor` and report any failing check: systemd ≥ 256? docker group?
   cgroup v2? x86-64-v3 for FreeIPA (else set
   `FREEIPA_IMAGE_TAG=fedora-44` in `config/lz.local.conf`)? RAM ≥ 16 GiB?
2. `./lz bootstrap`. Takes 25–40 minutes; phase 05 waits for the FreeIPA
   install (~15 min). Run it in the background or with a long timeout and
   stream progress.
3. On failure, read the error, fix it (`docs/TROUBLESHOOTING.md`), and resume
   with `./lz bootstrap --from NN`. Don't restart from 00.
4. When phase 14 passes, tell the human:
   - URLs (`./lz status`, portal `https://portal.lz.internal`)
   - sign in as **lzadmin**; ask before showing `./lz secrets view .users.lzadmin_password`
   - **back up the master key now** (section 4)
   - commit `.sops.yaml`, `config/age-recipients.txt`, `secrets/` (they are encrypted)

### 5.2 Daily operations

| Intent | Command |
|---|---|
| "is it healthy?" | `./lz status`, then `./lz bootstrap --only 14` for the full check |
| "start / stop it" | `./lz start` / `./lz stop` (or `systemctl --user start/stop gitops-lz`) |
| "it broke after reboot" | `journalctl --user -u gitops-lz -n 100`, then `./lz status`, then the matching section of `docs/TROUBLESHOOTING.md` |
| "back it up" | `./lz backup` (age-encrypted to `backups/`) |
| "restore" | `./lz restore backups/<file>.tar.age` (confirm with the human first) |

### 5.3 Add a user or grant access

```bash
./lz ipa user-add alice --first=Alice --last=Doe --email=alice@lz.internal --random
./lz ipa group-add-member lz-developers --users=alice
./lz ipa user-find --all alice           # verify
```

`./lz ipa` runs the FreeIPA CLI as admin. The admin password goes to `kinit`
over stdin, and the ticket is destroyed afterwards. `--random` makes FreeIPA
print a one-time password. Pass it **only to the human**, and tell them it must
be changed at first login (the FreeIPA UI or `kpasswd`). Removing access:
`./lz ipa group-remove-member …` or `./lz ipa user-disable alice`. Access follows groups:
`lz-admins` (admin everywhere) and `lz-developers` (developer).

### 5.4 Deploy a new application

Follow `docs/ADD_YOUR_APP.md` exactly:

1. Create `app-repos/<app>/` with `manifests/` (Deployment, Service, Ingress
   `<app>.lz.internal`, optional `ExternalSecret`) and a `build.sh` if it has an image.
2. Copy `gitops-repo/apps-examples/my-app.yaml.example` to `gitops-repo/apps/<app>.yaml` (project `dev`).
3. Add `<app>` to `INGRESS_HOSTS` in `config/lz.conf`, then `./lz hosts`.
4. `tests/validate-manifests.sh`, then `./lz bootstrap --only 12` (images),
   then `--only 10` (push). Argo CD syncs it.
5. Verify: `kubectl -n <ns> get pods,ingress,externalsecret`, and `curl -sI http://<app>.lz.internal`.

### 5.5 Give an application a secret

1. The **human** provides the value (never invent real credentials). Store it:
   `./lz bao kv put -mount=secret apps/<app> KEY=-`, with the value on stdin.
   Generated random values are fine: `openssl rand -base64 32 | ./lz bao kv put -mount=secret apps/<app> KEY=-`.
2. Add `manifests/externalsecret.yaml` from
   `gitops-repo/apps-examples/my-app-externalsecret.yaml.example`, then push.
3. Verify `kubectl -n <ns> get externalsecret <app>` shows `SecretSynced`.
   Report the key names only, never the values.

### 5.6 Add single sign-on to an application

1. `./lz secrets edit`: add `oidc.<app>` (random 48 chars).
2. Add `<app>` to the OIDC seeding loop in `scripts/phases/04-openbao.sh`, then run `./lz secrets sync`.
3. Add a client in `gitops-repo/manifests/keycloak-config/realm.yaml`
   (`secret: $(env:OIDC_<APP>_SECRET)`, redirect URIs, `groups` default scope),
   and add the env var to `keycloak-config/externalsecret.yaml`.
4. Configure the app's OIDC with issuer
   `https://keycloak.lz.internal/realms/lz`, and authorise on the `groups` claim.
5. `./lz bootstrap --only 10`, then test login as `dev` and as `lzadmin`.

### 5.7 Rotate a platform secret

1. `./lz secrets edit` and change the value.
2. `./lz secrets sync` (OpenBao), then re-run the owning phase: FreeIPA/bind → 05, Gitea → 06, SSO → 13.
3. Force ESO to refresh:
   `kubectl annotate externalsecret -A --all force-sync=$(date +%s) --overwrite`
4. Commit `secrets/platform.sops.yaml`. The diff is ciphertext only.

OpenBao seal key, age identity and root-token rotation have their own
procedures in `docs/SECURITY.md`. Walk the human through them; don't automate them.

### 5.8 Upgrade versions

1. Find the latest releases from live sources (`gh api repos/<org>/<repo>/releases/latest`,
   `helm search repo <chart> --versions`), never from memory. Renovate also opens PRs.
2. Edit `config/versions.env` only. Read upstream release notes for breaking changes.
3. `tests/validate-manifests.sh`, then `./lz bootstrap --only 00` (CLIs),
   `--only 03` (compose images), and `--only 10` (charts via Argo CD).
4. Caveats: FreeIPA upgrades only within the same OS major (`almalinux-10-*`);
   PostgreSQL major upgrades need dump and restore; OpenBao has no downgrade.
   Take `./lz backup` first.

### 5.9 Move to a new machine

Human: `git clone …`, then `./lz init --import` and paste the identity. Agent:
`./lz bootstrap`. Data (Gitea repos, OpenBao runtime keys, FreeIPA users)
comes from `./lz restore <backup>`.

## 6. Coding conventions

- **Bash**: `#!/usr/bin/env bash`, `set -euo pipefail` (via `scripts/lib/common.sh`),
  shellcheck-clean with `.shellcheckrc`. Use the `log_info/log_ok/log_warn/die`
  helpers, `require_cmd`, and `wait_until <secs> "<label>" <cmd…>`.
- **Phases**: first line after the shebang is `# PHASE: <description>` (shown by
  `./lz phases`). They must be **idempotent**: check state before changing it.
- **Secrets in code**: `secret_get .path` (memory), `secret_set .path` (stdin),
  `bao_kv_get/bao_kv_set_field` for OpenBao. Pipe values; never echo them into argv.
- **Manifests**: Argo CD `Application`s in `gitops-repo/apps/` carry a
  `sync-wave` annotation, automated `prune` + `selfHeal`, and `retry`. Charts
  are pinned with `${CHART_*}`. Namespaces get NetworkPolicies in
  `manifests/local-ingress/`.
- **Commits**: Conventional Commits (`feat:`, `fix:`, `docs:`, `chore(deps):`, `feat!:` for breaking).
  Update `CHANGELOG.md` under `[Unreleased]`.
- **Docs**: when behaviour changes, update `docs/MANUAL.md`, which also renders
  as the portal's `manual.html`, plus this file if the agent workflow changes.

## 7. Testing

```bash
shellcheck -x lz bootstrap.sh teardown.sh scripts/*.sh scripts/lib/*.sh scripts/phases/*.sh tests/*.sh
tests/secrets-flow.sh          # init → SOPS → rotation → canary scan → runtime render (systemd-creds mocked)
tests/openbao-integration.sh   # real OpenBao binary: init → SOPS, seed, restart → auto-unseal, k8s auth, least privilege
tests/validate-manifests.sh    # render templates + helm template + kubeconform with strict CRD schemas
gitleaks dir --no-banner --redact -c .gitleaks.toml .
```

None of these need Docker or root. CI (`.github/workflows/ci.yaml`) runs all of
them on every push and PR. For changes to compose, k3d or the cluster, also run
a live `./lz bootstrap --from NN` on a real host when one is available, and say
so if you couldn't.

## 8. Sub-agents and skills

`.claude/agents/` defines a 7-agent hierarchy (orchestrator → platform-infra
{cluster-lifecycle, gitea-argocd}, security, identity, observability), each
with owned paths. Agents coordinate through `.claude/team-state.json` flags
(`cluster_ready`, `openbao_ready`, `argocd_ready`, `keycloak_ready`,
`monitoring_ready`). `.claude/skills/*/SKILL.md` are short playbooks
(`sops-secret`, `openbao-kv`, `bootstrap-phase`, `cluster-health`, …). Agents
other than Claude Code can read them as plain Markdown.

When you split work across agents, respect the ownership in each agent file.
**Security** owns `secrets/`, `scripts/lib/{creds,bao,pki}.sh`, `compose/openbao/`
and every ExternalSecret. **Identity** owns FreeIPA and Keycloak.

## 9. Known gotchas

- Container secret files exist only in tmpfs (`$LZ_RUNTIME_DIR/secrets`). `./lz stop`
  wipes them, so after a reboot run `./lz start` (or the unit), not `docker compose up`.
- k3s re-applies `coredns-custom` and the Traefik `HelmChartConfig` on every
  start, so there's nothing to re-patch after a restart.
- k3d's image importer breaks on multi-arch images. Build single-arch and use
  `ctr import` (`scripts/lib/images.sh`), with `imagePullPolicy: Never`.
- Argo CD can cache stale revisions: `kubectl -n argocd rollout restart deploy/argocd-repo-server`.
- FreeIPA upgrades only within the same OS major (`almalinux-10-*`); the first
  start takes 10–20 minutes.
- OpenBao 2.7 only accepts **declarative** audit devices (`compose/openbao/openbao.hcl`).
  `bao audit enable` returns HTTP 400.
- `bao read -format=json` wraps results in `.data`, so `sys/auth` and
  `sys/mounts` lookups need `.data."<path>/"`.
- age ≥ 1.4 generates post-quantum identities (`AGE-SECRET-KEY-PQ-1…`). Match both forms.
- After adding a user to the `docker` group, a systemd **user manager** that is
  already running keeps its old groups. `sudo systemctl restart user@$(id -u)`
  (or reboot) before running `./lz` from `systemd-run --user` or the unit.
- Running the bootstrap over SSH: enable linger first
  (`sudo loginctl enable-linger $USER`), so `/run/user/<uid>` (the tmpfs with the
  runtime secrets) survives the end of the session. Launch with
  `systemd-run --user --unit=lz-bootstrap …` so a dropped connection doesn't kill it.
- `LoadCredentialEncrypted=` does not work in a **user** unit (it needs the
  root-only host key). The user unit lets `lz start` call `systemd-creds --user decrypt`.
- CoreDNS runs plugins in compiled order (`template` before `hosts`), and a
  `template` block whose regex doesn't match answers NXDOMAIN unless it has
  `fallthrough`. Keep every record of the zone as `template` blocks.
- keycloak-config-cli owns LDAP `subComponents` completely: any mapper not
  declared in `realm.yaml` (including Keycloak's defaults) is deleted.
- Argo CD **excludes `Endpoints`/`EndpointSlice`** by default: it silently skips
  them in an app's directory. Apply those with kubectl from a phase (see the
  gitea-proxy EndpointSlice in phase 11).
- Fields set by phase 09's bootstrap Helm install (e.g. an Ingress annotation)
  are not removed when you delete them from the values later. Change them to a
  new value instead of deleting them.
- An Argo CD sync operation is pinned to the revision it started with. If it keeps
  retrying a manifest you've since fixed, remove `.operation` from the Application
  and let automated sync start a new one.

## 10. Reporting back to the human

- Say what you changed (files), what you ran, and the results (test counts, phase output).
- Say clearly what was **not** verified live.
- Never include secret values. Refer to them by path (`.grafana.admin_password`).
- If a human-only step is pending (section 4), finish with it as an explicit request.
