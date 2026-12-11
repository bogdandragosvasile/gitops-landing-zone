# CLAUDE.md

@AGENTS.md

`AGENTS.md` (imported above) is the operating guide for every AI agent in
this repo. Its hard rules, human-only steps, playbooks and gotchas apply to
you in full. This file adds only what is specific to **Claude Code**.

## Sub-agents (`.claude/agents/`)

| Agent | Model | Use it for |
|---|---|---|
| `orchestrator` | opus | Multi-domain work: dispatches the others in phase order, runs `/cluster-health` |
| `platform-infra` → `cluster-lifecycle`, `gitea-argocd` | opus → sonnet | compose, k3d, MetalLB, images, systemd unit / Gitea, ESO + Argo CD bootstrap, render + push |
| `security` | opus | systemd-creds, SOPS/age, OpenBao, ExternalSecrets, cert-manager, NetworkPolicies |
| `identity` | sonnet | FreeIPA users/groups, Keycloak realm, OIDC clients, SSO wiring |
| `observability` | sonnet | Prometheus, Grafana, Loki, Alloy, dashboards, alerts |

Delegate a task to the agent that owns the paths it touches (ownership is
listed in each agent file). Cross-domain tasks go to `orchestrator`. Agents
coordinate through `.claude/team-state.json` (gitignored) with the flags
`cluster_ready`, `openbao_ready`, `argocd_ready`, `keycloak_ready` and `monitoring_ready`.

## Skills (slash commands, `.claude/skills/`)

| Skill | When |
|---|---|
| `/bootstrap-phase NN` | run or repair one phase |
| `/cluster-health` | full verification (phase 14 + diagnostics) |
| `/sops-secret` | inspect structure / edit / sync platform secrets |
| `/openbao-kv <app> <key>` | application secret + ExternalSecret |
| `/kubectl-status <ns>`, `/argocd-sync <app>` | workload state, sync and wait |
| `/helm-validate`, `/kustomize-build` | render + kubeconform before pushing |
| `/docker-build-import <img> <dir>` | single-arch build + import into k3d |
| `/gitea-api`, `/keycloak-admin` | REST calls with credentials passed safely |
| `/grafana-dashboard`, `/netpol-test` | dashboards as code, connectivity checks |

## Permissions (`.claude/settings.json`)

Routine commands (`./lz status|phases|doctor|bootstrap|start|stop|secrets sync|bao|ipa`,
`kubectl`, `helm`, `tests/*`, `shellcheck`) are pre-allowed. These are
**denied**, and you should not try to work around them: `./lz secrets export-key`,
`./lz teardown`, `systemd-creds decrypt`, `docker compose down -v`,
`k3d cluster delete`, and reading `/run/*/gitops-lz/secrets/*`. When a task
needs one of them, hand it to the human (AGENTS.md section 4).

## Working style

- Long-running commands (`./lz bootstrap`, phase 05) belong in the background
  with output streamed. Don't poll in a tight loop.
- Before committing, run the test block in AGENTS.md section 7, and include
  the pass counts in your summary.
- Use plan mode for anything that changes the trust chain (`scripts/lib/creds.sh`,
  `bao.sh`, `pki.sh`, `compose/openbao/`, the systemd units) and get the human's OK first.
