#!/usr/bin/env bash
# ============================================================================
# Integration test against a REAL OpenBao server binary (no Docker needed):
#   lz init → render runtime → bao server (static seal, TLS, raft)
#   → phase 04 (init, root token → SOPS, audit, kv, policies, seed)
#   → restart → auto-unseal without any human input   (the autonomy claim)
#   → phase 04 --seed-only, phase 08 (kubernetes auth), kv helpers
#
#   tests/openbao-integration.sh        (downloads bao $OPENBAO_VERSION once)
# ============================================================================
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
BAO_PID=""
cleanup() { [[ -n "$BAO_PID" ]] && kill "$BAO_PID" 2>/dev/null; wait 2>/dev/null; rm -rf "$WORK" "${LZ_RUNTIME_DIR:-/nonexistent}"; }
trap cleanup EXIT

pass=0 fail=0
check(){ local d="$1"; shift; if "$@" >/dev/null 2>&1; then echo "  ok   $d"; pass=$((pass+1)); else echo "  FAIL $d"; fail=$((fail+1)); fi; }

# --- bao binary (cached) --------------------------------------------------------
# shellcheck disable=SC1091
source "$SRC/config/versions.env"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/gitops-lz-tests"; mkdir -p "$CACHE"
BAO_BIN="$CACHE/bao-$OPENBAO_VERSION"
if [[ ! -x "$BAO_BIN" ]]; then
  base="https://github.com/openbao/openbao/releases/download/v$OPENBAO_VERSION"
  tgz="openbao_${OPENBAO_VERSION}_linux_amd64.tar.gz"
  curl -fsSL -o "$WORK/$tgz" "$base/$tgz"
  want="$(curl -fsSL "$base/checksums.txt" | awk -v n="$tgz" '$2==n {print $1}')"
  [[ "$(sha256sum "$WORK/$tgz" | cut -d' ' -f1)" == "$want" ]] || { echo "bao checksum mismatch"; exit 1; }
  tar -xzf "$WORK/$tgz" -C "$WORK" bao && mv "$WORK/bao" "$BAO_BIN"
fi
echo "using $("$BAO_BIN" version)"

# --- isolated repo + HOME, mocked systemd-creds/docker/argocd/kubectl ----------
mkdir -p "$WORK/repo" "$WORK/home"
tar -C "$SRC" --exclude=.git --exclude=secrets --exclude=.sops.yaml --exclude=config/age-recipients.txt -cf - . | tar -C "$WORK/repo" -xf -
chmod +x "$SRC"/tests/mocks/* "$SRC"/tests/mocks-bao/*
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
export PATH="$SRC/tests/mocks-bao:$SRC/tests/mocks:$PATH" LZ_TEST_MODE=1
export LZ_RUNTIME_DIR="/dev/shm/lz-bao-test-$$"
[[ -d /dev/shm ]] || { export LZ_RUNTIME_DIR="$WORK/run" LZ_ALLOW_NON_TMPFS_RUNTIME=1; }
PORT=$(( 20000 + RANDOM % 20000 ))
printf 'OPENBAO_PORT=%s\n' "$PORT" > "$WORK/repo/config/lz.local.conf"
cd "$WORK/repo"

echo "== lz init + runtime render"
./lz init >/dev/null 2>&1
bash -c 'source scripts/lib/runtime.sh; render_openbao_config; render_runtime_secrets' >/dev/null 2>&1
STATE="$XDG_STATE_HOME/gitops-lz/openbao"
mkdir -p "$WORK/raft"
# Map the in-container paths of the rendered config onto the test dirs.
sed -e "s|/openbao/file|$WORK/raft|" \
    -e "s|/openbao/tls/tls.crt|$STATE/tls/tls.crt|" \
    -e "s|/openbao/tls/tls.key|$LZ_RUNTIME_DIR/secrets/openbao_tls_key|" \
    -e "s|file:///openbao/secrets/seal.key|file://$LZ_RUNTIME_DIR/secrets/openbao_seal_key|" \
    -e "s|0.0.0.0:8200|127.0.0.1:$PORT|" -e "s|0.0.0.0:8201|127.0.0.1:$((PORT+1))|" \
    -e "s|127.0.0.1:8201|127.0.0.1:$((PORT+1))|" \
    "$STATE/config/openbao.hcl" > "$WORK/openbao.hcl"
export MOCK_BAO_BIN="$BAO_BIN" MOCK_BAO_ADDR="https://127.0.0.1:$PORT" MOCK_BAO_CACERT="$STATE/tls/ca.crt"

start_bao() {
  "$BAO_BIN" server -config="$WORK/openbao.hcl" > "$WORK/bao.log" 2>&1 &
  BAO_PID=$!
  for _ in $(seq 1 50); do
    BAO_ADDR="$MOCK_BAO_ADDR" BAO_CACERT="$MOCK_BAO_CACERT" "$BAO_BIN" status >/dev/null 2>&1; rc=$?
    (( rc == 0 || rc == 2 )) && return 0; sleep 0.2
  done
  cat "$WORK/bao.log"; return 1
}
check "bao server starts with rendered config (TLS + static seal)" start_bao

echo "== phase 04 (init, configure, seed)"
bash scripts/phases/04-openbao.sh > "$WORK/p04.log" 2>&1 || { tail -20 "$WORK/p04.log"; }
check "openbao-init.sops.yaml written"          test -s secrets/openbao-init.sops.yaml
check "…and encrypted (no plaintext token)"     bash -c "! grep -q 's\.\|hvs\.' secrets/openbao-init.sops.yaml || grep -q 'ENC\[' secrets/openbao-init.sops.yaml"
check "root token decrypts from SOPS"           bash -c '[[ -n $(./lz sops decrypt --extract "[\"root_token\"]" secrets/openbao-init.sops.yaml) ]]'
check "TLS verified against landing-zone CA"    bash -c "curl -fsS --cacert '$MOCK_BAO_CACERT' $MOCK_BAO_ADDR/v1/sys/health"
check "seal type is static, unsealed"           bash -c 'source scripts/lib/bao.sh; s=$(bao_status_json); [[ $(yq -p json .type <<<"$s") == static && $(yq -p json .sealed <<<"$s") == false ]]'
check "kv-v2 mounted at secret/"                bash -c 'source scripts/lib/bao.sh; bao_secrets_enabled secret'
for p in lz-admin lz-developer external-secrets; do
  check "policy $p"                             bash -c "source scripts/lib/bao.sh; bao policy read $p"
done
check "external-secrets policy rendered paths"  bash -c 'source scripts/lib/bao.sh; bao policy read external-secrets | grep -q "secret/data/platform/\*"'
check "audit device enabled"                    bash -c 'source scripts/lib/bao.sh; bao read -format=json sys/audit | yq -p json -e ".data | length > 0"'
check "seeded gitea.admin_password == SOPS"     bash -c 'source scripts/lib/bao.sh; [[ $(bao_kv_get gitea admin_password) == $(secret_get .gitea.admin_password) ]]'
check "seeded oidc/openbao client secret"       bash -c 'source scripts/lib/bao.sh; [[ $(bao_kv_get oidc/openbao client_secret) == $(secret_get .oidc.openbao) ]]'
check "argocd bcrypt + mtime seeded"            bash -c 'source scripts/lib/bao.sh; bao_kv_get argocd admin_password_bcrypt | grep -qE "^[\$]2a[\$]10[\$]" && bao_kv_has argocd admin_password_mtime'
check "pki ca_crt seeded"                       bash -c 'source scripts/lib/bao.sh; bao_kv_get pki ca_crt | grep -q "BEGIN CERTIFICATE"'

echo "== runtime-only keys survive a re-seed"
check "bao_kv_set_field (runtime token)"        bash -c 'source scripts/lib/bao.sh; printf tok-123 | bao_kv_set_field gitea argocd_token'
check "phase 04 --seed-only"                    bash scripts/phases/04-openbao.sh --seed-only
check "runtime token kept after re-seed"        bash -c 'source scripts/lib/bao.sh; [[ $(bao_kv_get gitea argocd_token) == tok-123 ]]'
mtime1="$(bash -c 'source scripts/lib/bao.sh; bao_kv_get argocd admin_password_mtime')"
check "phase 04 full re-run is idempotent"      bash scripts/phases/04-openbao.sh
check "argocd hash not re-generated needlessly" bash -c "source scripts/lib/bao.sh; [[ \$(bao_kv_get argocd admin_password_mtime) == '$mtime1' ]]"

echo "== autonomy: restart → auto-unseal, no human input"
kill "$BAO_PID"; wait "$BAO_PID" 2>/dev/null || true; BAO_PID=""
check "server restarts"                         start_bao
check "unsealed by itself (static seal)"        bash -c 'source scripts/lib/bao.sh; for i in $(seq 1 25); do bao_is_unsealed && exit 0; sleep 0.2; done; exit 1'
check "data intact after restart"               bash -c 'source scripts/lib/bao.sh; [[ $(bao_kv_get gitea argocd_token) == tok-123 ]]'

echo "== phase 08 (kubernetes auth)"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null -subj /CN=k3s-test-ca -days 1 -out "$WORK/k8s-ca.crt" 2>/dev/null
export MOCK_K8S_CA="$WORK/k8s-ca.crt"
bash scripts/phases/08-openbao-k8s-auth.sh > "$WORK/p08.log" 2>&1 || tail -10 "$WORK/p08.log"
check "auth/kubernetes configured"              bash -c 'source scripts/lib/bao.sh; bao read -format=json auth/kubernetes/config | yq -p json -e ".data.kubernetes_host == \"https://k3d-gitops-lz-server-0:6443\" and .data.disable_local_ca_jwt == true"'
check "CA passed through stdin"                 bash -c 'source scripts/lib/bao.sh; bao read -field=kubernetes_ca_cert auth/kubernetes/config | grep -q "BEGIN CERTIFICATE"'
check "role external-secrets bound to ESO SA"   bash -c 'source scripts/lib/bao.sh; bao read -format=json auth/kubernetes/role/external-secrets | yq -p json -e ".data.bound_service_account_names[0] == \"external-secrets\" and .data.token_policies[0] == \"external-secrets\""'
check "phase 08 idempotent"                     bash scripts/phases/08-openbao-k8s-auth.sh

echo "== external-secrets policy is least-privilege"
tok="$(bash -c 'source scripts/lib/bao.sh; bao token create -policy=external-secrets -field=token')"
eso() { BAO_TOKEN="$tok" BAO_ADDR="$MOCK_BAO_ADDR" BAO_CACERT="$MOCK_BAO_CACERT" "$BAO_BIN" "$@"; }
check "ESO can read platform/gitea"             eso kv get -mount=secret platform/gitea
check "ESO cannot write"                        bash -c "! BAO_TOKEN='$tok' BAO_ADDR='$MOCK_BAO_ADDR' BAO_CACERT='$MOCK_BAO_CACERT' '$BAO_BIN' kv put -mount=secret platform/x a=b"
check "ESO cannot read sys/"                    bash -c "! BAO_TOKEN='$tok' BAO_ADDR='$MOCK_BAO_ADDR' BAO_CACERT='$MOCK_BAO_CACERT' '$BAO_BIN' read sys/auth"

echo
echo "passed: $pass  failed: $fail"
(( fail == 0 ))
