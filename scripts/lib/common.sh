#!/usr/bin/env bash
# shellcheck shell=bash
# ============================================================================
# common.sh — shared helpers for every lz script.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
#
# Loads config/versions.env + config/lz.conf (+ optional config/lz.local.conf),
# defines logging, waiting, compose and path helpers. Never loads a secret:
# secrets are fetched on demand through lib/creds.sh (systemd-creds → age →
# SOPS) or lib/bao.sh (OpenBao).
# ============================================================================
set -euo pipefail

if [[ -n "${_LZ_COMMON_LOADED:-}" ]]; then return 0; fi
_LZ_COMMON_LOADED=1

LZ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export LZ_ROOT

# Tools installed by phase 00 land here.
export PATH="$HOME/.local/bin:$PATH"

# --- Config -------------------------------------------------------------------
_lz_load_env_file() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  set -a
  # shellcheck disable=SC1090
  source "$f"
  set +a
}
_lz_load_env_file "$LZ_ROOT/config/versions.env"
_lz_load_env_file "$LZ_ROOT/config/lz.conf"
_lz_load_env_file "$LZ_ROOT/config/lz.local.conf"

# --- Paths --------------------------------------------------------------------
# Non-secret rendered state (Corefile, hosts, CA certificate, k3d config).
LZ_STATE_DIR="${LZ_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/$LZ_NAME}"
# Secret material that containers need as files. MUST be tmpfs: systemd sets
# RUNTIME_DIRECTORY for the service; interactively we use $XDG_RUNTIME_DIR.
if [[ -n "${RUNTIME_DIRECTORY:-}" ]]; then
  LZ_RUNTIME_DIR="${RUNTIME_DIRECTORY%%:*}"
elif [[ -z "${LZ_RUNTIME_DIR:-}" && -d "/run/$LZ_NAME" && -O "/run/$LZ_NAME" ]]; then
  # The system-scoped unit is running; share its RuntimeDirectory so that
  # interactive `lz` commands see the same secret files compose references.
  LZ_RUNTIME_DIR="/run/$LZ_NAME"
else
  LZ_RUNTIME_DIR="${LZ_RUNTIME_DIR:-${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/$LZ_NAME}"
fi
LZ_SECRETS_DIR="$LZ_RUNTIME_DIR/secrets"
LZ_SECRETS_FILE="$LZ_ROOT/secrets/platform.sops.yaml"
LZ_BAO_INIT_FILE="$LZ_ROOT/secrets/openbao-init.sops.yaml"
LZ_RECIPIENTS_FILE="$LZ_ROOT/config/age-recipients.txt"
export LZ_STATE_DIR LZ_RUNTIME_DIR LZ_SECRETS_DIR

# k3d server container name — also the OpenBao kubernetes-auth API host.
K3D_SERVER_NODE="k3d-${K3D_CLUSTER_NAME}-server-0"
export K3D_SERVER_NODE

# --- Logging ------------------------------------------------------------------
if [[ -t 2 ]]; then
  _C_B=$'\033[1;34m' _C_G=$'\033[1;32m' _C_Y=$'\033[1;33m' _C_R=$'\033[1;31m' _C_0=$'\033[0m'
else
  _C_B='' _C_G='' _C_Y='' _C_R='' _C_0=''
fi
log_info()  { printf '%s[INFO]%s %s\n' "$_C_B" "$_C_0" "$*" >&2; }
log_ok()    { printf '%s[ OK ]%s %s\n' "$_C_G" "$_C_0" "$*" >&2; }
log_warn()  { printf '%s[WARN]%s %s\n' "$_C_Y" "$_C_0" "$*" >&2; }
log_error() { printf '%s[ERR ]%s %s\n' "$_C_R" "$_C_0" "$*" >&2; }
die()       { log_error "$*"; exit 1; }
log_step()  { printf '\n%s==> %s%s\n' "$_C_B" "$*" "$_C_0" >&2; }

require_cmd() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "Required command not found: $c (run: ./lz bootstrap --only 00)"
  done
}

# --- Host checks --------------------------------------------------------------
require_linux_systemd() {
  [[ "$(uname -s)" == "Linux" ]] || die "Linux only — systemd-creds is the root of trust (see docs/SECURITY.md)."
  command -v systemctl >/dev/null 2>&1 || die "systemd not found."
  # LZ_TEST_MODE: offline test-suite only (tests/ mocks systemd-creds).
  [[ -d /run/systemd/system || "${LZ_TEST_MODE:-0}" == "1" ]] \
    || die "systemd is not PID 1 (WSL2: set [boot] systemd=true in /etc/wsl.conf)."
  command -v systemd-creds >/dev/null 2>&1 || die "systemd-creds not found (needs systemd >= 250)."
}

systemd_major_version() {
  systemctl --version 2>/dev/null | awk 'NR==1 { print $2 + 0 }'
}

# --- Waiting ------------------------------------------------------------------
# wait_until <timeout-seconds> <description> <command...>
wait_until() {
  local timeout="$1" desc="$2"; shift 2
  local elapsed=0 step=3
  log_info "Waiting for ${desc} (up to ${timeout}s)..."
  until "$@" >/dev/null 2>&1; do
    if (( elapsed >= timeout )); then
      log_error "${desc}: not ready after ${timeout}s"
      return 1
    fi
    sleep "$step"
    elapsed=$((elapsed + step))
  done
  log_ok "${desc} (${elapsed}s)"
}

http_ok() { curl -fsS -o /dev/null --max-time 5 "$@"; }

# --- Naming -------------------------------------------------------------------
fqdn() { printf '%s.%s' "$1" "$LZ_DOMAIN"; }

# --- Docker / compose ---------------------------------------------------------
compose() {
  docker compose --project-name "$LZ_NAME" \
    --project-directory "$LZ_ROOT/compose" \
    -f "$LZ_ROOT/compose/compose.yaml" "$@"
}

# k3d server/agent node container names of this cluster.
k3d_nodes() {
  docker ps -a --format '{{.Names}}' \
    --filter "label=k3d.cluster=${K3D_CLUSTER_NAME}" \
    | grep -E -- '-(server|agent)-[0-9]+$' || true
}

k3d_cluster_exists() {
  [[ -n "$(docker ps -a -q --filter "label=k3d.cluster=${K3D_CLUSTER_NAME}")" ]]
}

# --- Runtime (tmpfs) directory ------------------------------------------------
ensure_runtime_dir() {
  install -d -m 0700 "$LZ_RUNTIME_DIR" "$LZ_SECRETS_DIR"
  local fstype
  fstype="$(stat -f -c %T "$LZ_RUNTIME_DIR" 2>/dev/null || echo unknown)"
  if [[ "$fstype" != "tmpfs" && "${LZ_ALLOW_NON_TMPFS_RUNTIME:-0}" != "1" ]]; then
    die "$LZ_RUNTIME_DIR is on '$fstype', not tmpfs — refusing to write secret files there."
  fi
}

# write_secret_file <name> — reads the value on stdin and writes it into the
# tmpfs secrets dir. Compose bind-mounts these files into the containers.
write_secret_file() {
  local name="$1" tmp
  ensure_runtime_dir
  tmp="$(mktemp "$LZ_SECRETS_DIR/.${name}.XXXXXX")"
  # 0644 inside a 0700 directory: other host users cannot traverse the
  # directory, while non-root container users can still read the bind mount.
  chmod 0644 "$tmp"
  cat > "$tmp"
  mv -f "$tmp" "$LZ_SECRETS_DIR/$name"
}

wipe_runtime_secrets() {
  [[ -d "$LZ_SECRETS_DIR" ]] || return 0
  find "$LZ_SECRETS_DIR" -type f -exec shred -u {} + 2>/dev/null \
    || find "$LZ_SECRETS_DIR" -type f -delete
}

# --- Templating ---------------------------------------------------------------
# Only these variables are ever substituted into templates. None of them is a
# secret, so a rendered file cannot contain one by construction (phase 11
# still double-checks with a canary scan before pushing anything).
LZ_TEMPLATE_VARS=(
  LZ_NAME LZ_DOMAIN LZ_REALM LZ_BASE_DN LZ_BIND_ADDR
  DOCKER_NETWORK DOCKER_SUBNET DOCKER_GATEWAY DOCKER_IP_RANGE
  IP_DNS IP_GITEA IP_OPENBAO IP_FREEIPA
  METALLB_IP_START METALLB_IP_END INGRESS_IP
  K3D_CLUSTER_NAME K3D_AGENTS K3D_SERVER_NODE K3S_IMAGE_TAG
  GITEA_HTTP_PORT GITEA_SSH_PORT GITEA_ADMIN_USER GITEA_ADMIN_EMAIL GITEA_ORG GITEA_REPO
  OPENBAO_PORT OPENBAO_KV_MOUNT OPENBAO_KV_PREFIX OPENBAO_SEAL_KEY_ID
  KEYCLOAK_REALM LZ_ADMIN_GROUP LZ_DEV_GROUP
  OPENBAO_VERSION FREEIPA_IMAGE_TAG GITEA_VERSION ACT_RUNNER_VERSION POSTGRES_VERSION COREDNS_VERSION
  KEYCLOAK_VERSION KEYCLOAK_CONFIG_CLI_TAG HEADSCALE_VERSION NGINX_TAG
  CHART_ARGOCD CHART_EXTERNAL_SECRETS CHART_METALLB CHART_CERT_MANAGER CHART_KEYCLOAKX
  CHART_KUBE_PROMETHEUS_STACK CHART_LOKI CHART_ALLOY
)

# render_template <src> [dst] — substitutes ${VAR} for VAR in LZ_TEMPLATE_VARS
# only; any other ${...} (Helm/ArgoCD/shell syntax) is left untouched. Fails
# loudly if a referenced allowed variable is unset.
render_template() {
  local src="$1" dst="${2:-/dev/stdout}"
  LZ_TPL_VARS="${LZ_TEMPLATE_VARS[*]}" python3 - "$src" > "$dst" <<'PY'
import os, re, sys
allowed = set(os.environ["LZ_TPL_VARS"].split())
src = sys.argv[1]
text = open(src, encoding="utf-8").read()
def sub(m):
    key = m.group(1)
    if key not in allowed:
        return m.group(0)
    if key not in os.environ:
        sys.exit(f"render_template: {key} is not set (referenced in {src})")
    return os.environ[key]
sys.stdout.write(re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", sub, text))
PY
}
