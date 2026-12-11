#!/usr/bin/env bash
# PHASE: OpenBao — initialise, audit, kv-v2, policies, seed secrets from SOPS
#
#   04-openbao.sh             full phase (idempotent)
#   04-openbao.sh --seed-only re-seed kv from SOPS (`./lz secrets sync`)
#
# The static seal auto-unseals OpenBao, so `operator init` yields recovery
# keys (not unseal keys) plus the root token. Both go straight into
# secrets/openbao-init.sops.yaml — they are never written in plaintext.
source "$(dirname "$0")/../lib/bao.sh"

SEED_ONLY=0
[[ "${1:-}" == "--seed-only" ]] && SEED_ONLY=1
KV="$OPENBAO_KV_MOUNT"

wait_until 120 "OpenBao API" bao_is_up

# --- 1. Initialise --------------------------------------------------------------
if (( ! SEED_ONLY )) && ! bao_is_initialized; then
  [[ -f "$LZ_BAO_INIT_FILE" ]] && die "${LZ_BAO_INIT_FILE#"$LZ_ROOT"/} exists but OpenBao is empty — stale file from a purged install? Move it away first."
  log_info "Initialising OpenBao (static seal → 1 recovery share)"
  init_json="$(bao_raw operator init -format=json -recovery-shares=1 -recovery-threshold=1)" \
    || die "bao operator init failed"
  if ! printf '%s' "$init_json" \
      | yq -p json -o yaml '{"root_token": .root_token, "recovery_keys_b64": .recovery_keys_b64}' \
      | sops_encrypt_to "$LZ_BAO_INIT_FILE"; then
    # Last resort so the root of OpenBao is not lost: tmpfs only, 0600.
    ensure_runtime_dir
    printf '%s' "$init_json" > "$LZ_SECRETS_DIR/openbao-init.json"; chmod 0600 "$LZ_SECRETS_DIR/openbao-init.json"
    die "Could not encrypt the init output. It is in $LZ_SECRETS_DIR/openbao-init.json (tmpfs) — encrypt it manually NOW."
  fi
  unset init_json
  log_ok "Initialised — root token + recovery key sealed in ${LZ_BAO_INIT_FILE#"$LZ_ROOT"/}"
fi
wait_until 60 "OpenBao unsealed" bao_is_unsealed

# --- 2. Base configuration ------------------------------------------------------
if (( ! SEED_ONLY )); then
  # The audit device is declarative (openbao.hcl); just confirm it is active.
  if bao read -format=json sys/audit | yq -p json -e '.data | length > 0' >/dev/null 2>&1; then
    log_ok "Audit device active → container stdout (docker logs openbao)"
  else
    log_warn "No audit device active — check the audit stanza in openbao.hcl"
  fi
  if ! bao_secrets_enabled "$KV"; then
    bao secrets enable -path="$KV" -version=2 kv >/dev/null
    log_ok "kv-v2 mounted at $KV/"
  fi
  for p in "$LZ_ROOT"/compose/openbao/policies/*.hcl; do
    name="$(basename "$p" .hcl)"
    render_template "$p" | bao policy write "$name" - >/dev/null
    log_ok "Policy $name"
  done
fi

# --- 3. Seed platform secrets ---------------------------------------------------
# kv patch keeps keys that only exist at runtime (Gitea tokens, FreeIPA CA).
kv_merge() {  # kv_merge <path> — JSON object on stdin
  local path="$1" json; json="$(cat)"
  if bao kv metadata get -mount="$KV" "${OPENBAO_KV_PREFIX}/$path" >/dev/null 2>&1; then
    bao_kv_patch_json "$path" <<<"$json"
  else
    bao_kv_put_json "$path" <<<"$json"
  fi
  log_ok "seeded $KV/${OPENBAO_KV_PREFIX}/$path"
}

S="$(lz_sops decrypt --output-type json "$LZ_SECRETS_FILE")"
q() { yq -p json -o json -I0 "$1" <<<"$S"; }

q "{\"admin_user\": \"${GITEA_ADMIN_USER}\", \"admin_password\": .gitea.admin_password, \"db_password\": .gitea.db_password, \"runner_token\": .gitea.runner_token}" | kv_merge gitea

# ArgoCD wants a bcrypt hash. Re-hash only when the password changed, so that
# a re-sync does not log every admin session out.
argo_pw="$(q '.argocd.admin_password' | yq -p json '.')"
current_pw="$(bao_kv_get argocd admin_password 2>/dev/null || true)"
if [[ "$argo_pw" != "$current_pw" ]] || ! bao_kv_has argocd admin_password_bcrypt; then
  require_cmd argocd
  hash="$(argocd account bcrypt --password "$argo_pw")"
  H="$hash" P="$argo_pw" T="$(date -u +%FT%TZ)" yq -n -o json -I0 \
    '{"admin_password": strenv(P), "admin_password_bcrypt": strenv(H), "admin_password_mtime": strenv(T)}' \
    | kv_merge argocd
fi
unset argo_pw current_pw hash

q '{"admin_user": "admin", "admin_password": .keycloak.admin_password, "db_user": "keycloak", "db_name": "keycloak", "db_password": .keycloak.db_password}' | kv_merge keycloak
q '{"admin_user": "admin", "admin_password": .grafana.admin_password}' | kv_merge grafana
q "{\"admin_password\": .freeipa.admin_password, \"keycloak_bind_dn\": \"uid=keycloak,cn=sysaccounts,cn=etc,${LZ_BASE_DN}\", \"keycloak_bind_password\": .freeipa.keycloak_bind_password}" | kv_merge freeipa
for c in gitea argocd grafana openbao; do
  q "{\"client_id\": \"$c\", \"client_secret\": .oidc.$c}" | kv_merge "oidc/$c"
done
q '{"lzadmin_password": .users.lzadmin_password, "dev_password": .users.dev_password}' | kv_merge users
q '{"ca_crt": .pki.ca_crt, "ca_key": .pki.ca_key}' | kv_merge pki
unset S
log_ok "OpenBao seeded from ${LZ_SECRETS_FILE#"$LZ_ROOT"/}"
