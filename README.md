# GitOps Landing Zone

A reproducible local GitOps platform for **Linux + systemd**: one identity
(**FreeIPA**), one secret store (**OpenBao**), secrets in git with **SOPS + age**,
and a master key that never leaves **systemd-creds**. After the first
bootstrap it starts by itself on every boot. No passwords to type, no `.env`.

![linux](https://img.shields.io/badge/Linux%20%2B%20systemd-required-success)
![stack](https://img.shields.io/badge/k3s%201.37%20%C2%B7%20Argo%20CD%203.6%20%C2%B7%20OpenBao%202.7%20%C2%B7%20FreeIPA%204.13%20%C2%B7%20Keycloak%2026.8-blue)

![Platform architecture](docs/diagrams/architecture.svg)

## Quick start with an AI agent (recommended)

The repository is built to be operated by an AI coding agent. Open it in
Claude Code, Codex, Cursor, Gemini CLI or Copilot and say what you want:

> *"Set up the landing zone on this machine."*
> *"Add alice to the developers group."*
> *"Deploy my app from ./my-app with a DATABASE_URL secret and SSO."*
> *"Upgrade everything to the latest versions."*

The agent follows [`AGENTS.md`](AGENTS.md): hard security rules, step-by-step
playbooks for every common task, and the short list of steps that stay with
you (sudo, backing up the master key, destructive operations). Claude Code
loads it through [`CLAUDE.md`](CLAUDE.md), together with 7 sub-agents and 13 skills
in `.claude/`.

## Quick start by hand

```bash
git clone https://github.com/bogdandragosvasile/gitops-landing-zone.git
cd gitops-landing-zone
./lz doctor        # read-only host checks
./lz bootstrap     # ≈ 25–40 min the first time
./lz secrets view .users.lzadmin_password    # sign in everywhere as lzadmin
```

Then back up the master key **offline** (`./lz secrets export-key`, or add an
offline age recipient) and commit `.sops.yaml`, `config/age-recipients.txt` and
`secrets/`. They contain only public keys and ciphertext.

## What you get

| | Service | URL |
|---|---|---|
| Identity | FreeIPA (users, groups, Kerberos) | `https://ipa.lz.internal` |
| | Keycloak (OIDC broker, LDAPS federation) | `http://keycloak.lz.internal` |
| Secrets | OpenBao (raft, TLS, static-seal auto-unseal) | `https://bao.lz.internal:8200` |
| | External Secrets Operator (OpenBao → k8s) | — |
| GitOps | Argo CD 3 (app-of-apps, SSO) | `http://argocd.lz.internal` |
| | Gitea + Actions runner (SSO) | `http://gitea.lz.internal:3000` |
| Observability | Prometheus, Grafana (SSO), Loki, Alloy | `http://grafana.lz.internal` |
| Platform | k3d/k3s, MetalLB, Traefik, cert-manager (`lz-ca`), CoreDNS for `lz.internal` | `http://portal.lz.internal` |
| Demo apps | Headscale, Industry 4.0 | `http://headscale.lz.internal` … |

Access is driven by two FreeIPA groups: `lz-admins` (admin everywhere) and
`lz-developers` (read/sync in Argo CD, Editor in Grafana, `secret/apps/*` in OpenBao).

## Requirements

Linux with systemd as PID 1 (WSL2 with `systemd=true` works), systemd ≥ 256
recommended. Also: Docker Engine + compose v2, cgroup v2, 16 GiB RAM, and an
x86-64-v3 CPU for the default FreeIPA image (or switch to the `fedora-*` tag).
macOS and Windows are no longer supported, because systemd-creds is the root of trust.

## Commands

```text
./lz bootstrap [--from NN|--only NN]   install / resume / re-run one phase (./lz phases)
./lz start | stop | restart | status    what the systemd unit does on boot/shutdown
./lz secrets view|edit|sync|recipients|export-key
./lz bao … | ./lz ipa … | ./lz sops …  admin CLIs with the keys loaded (no passwords typed)
./lz hosts  |  ./lz service install     /etc/hosts block, systemd unit
./lz backup | restore <file>            age-encrypted backups
./lz teardown [--purge]
```

## Repository layout

```
lz                      control script (the only entry point)
config/lz.conf          non-secret settings (domain, IPs, names)
config/versions.env     every pinned version — Renovate keeps it current
secrets/*.sops.yaml     encrypted secrets (SOPS + age)
compose/                CoreDNS, Gitea, PostgreSQL, act_runner, OpenBao, FreeIPA
k3d/k3d-config.yaml     cluster + persistent CoreDNS forward + Traefik config
systemd/                unit templates (user / system scope)
scripts/phases/         bootstrap phases 00–15
scripts/lib/            common, creds (systemd-creds/SOPS), bao, pki, runtime, images
gitops-repo/            rendered + pushed to Gitea as platform/gitops-infra
app-repos/              demo apps, each pushed as its own Gitea repo
tests/                  secrets-flow (mocked systemd-creds), validate-manifests (kubeconform)
.claude/                agent federation (7 agents, 13 skills)
```

## Documentation

| | |
|---|---|
| [`AGENTS.md`](AGENTS.md) | Operating guide for AI agents: rules, playbooks, human-only steps |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Diagrams: platform, trust chain, identity, boot, phases, SSO, secret delivery |
| [`docs/MANUAL.md`](docs/MANUAL.md) | Full manual: install, sign-in, secrets, operations, upgrades (also at `portal.lz.internal/manual.html`) |
| [`docs/SECURITY.md`](docs/SECURITY.md) | Trust chain, threat model, master-key backup, rotation |
| [`docs/ADD_YOUR_APP.md`](docs/ADD_YOUR_APP.md) | Deploy an application with secrets + SSO |
| [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) | systemd-creds, FreeIPA container, OpenBao, ESO, DNS |
| [`CHANGELOG.md`](CHANGELOG.md) | Release history; v2.0.0 is a breaking rewrite |

## Development

```bash
tests/secrets-flow.sh          # init → SOPS → runtime rendering, systemd-creds mocked
tests/openbao-integration.sh   # real OpenBao server: init → SOPS, seed, restart → auto-unseal, k8s auth
tests/validate-manifests.sh    # render + helm template + kubeconform (strict CRD schemas)
ln -sf ../../scripts/pre-commit-hook.sh .git/hooks/pre-commit   # gitleaks + SOPS check + shellcheck
```

CI (`.github/workflows/ci.yaml`) runs shellcheck, gitleaks and all three test suites.

## License

MIT
