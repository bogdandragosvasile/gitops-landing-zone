#!/usr/bin/env bash
# shellcheck shell=bash
# ============================================================================
# bao.sh — OpenBao helpers. The CLI runs inside the openbao container, so no
# host install is needed. The token is handed to `docker exec` through the
# environment of that single call (never argv, never exported).
# ============================================================================

# shellcheck source=scripts/lib/creds.sh
source "$(dirname "${BASH_SOURCE[0]}")/creds.sh"

if [[ -n "${_LZ_BAO_LOADED:-}" ]]; then return 0; fi
_LZ_BAO_LOADED=1

OPENBAO_CONTAINER=openbao
_LZ_BAO_TOKEN=""

# bao_raw <args...> — no token (status, init).
bao_raw() {
  docker exec -i \
    -e BAO_ADDR="https://127.0.0.1:${OPENBAO_PORT}" \
    -e BAO_CACERT=/openbao/tls/ca.crt \
    "$OPENBAO_CONTAINER" bao "$@"
}

# bao_login — loads the root token from the SOPS-encrypted init file.
# Automation uses the root token; humans should log in via OIDC (Keycloak).
bao_login() {
  [[ -n "$_LZ_BAO_TOKEN" ]] && return 0
  [[ -f "$LZ_BAO_INIT_FILE" ]] || die "OpenBao is not initialised yet (${LZ_BAO_INIT_FILE#"$LZ_ROOT"/} missing)."
  _LZ_BAO_TOKEN="$(secret_get .root_token "$LZ_BAO_INIT_FILE")"
}

# bao <args...> — authenticated CLI call.
bao() {
  bao_login
  BAO_TOKEN="$_LZ_BAO_TOKEN" docker exec -i \
    -e BAO_TOKEN \
    -e BAO_ADDR="https://127.0.0.1:${OPENBAO_PORT}" \
    -e BAO_CACERT=/openbao/tls/ca.crt \
    "$OPENBAO_CONTAINER" bao "$@"
}

# bao_status_json — prints `bao status -format=json` (exit code 2 = sealed is OK).
bao_status_json() {
  local out rc=0
  out="$(bao_raw status -format=json 2>/dev/null)" || rc=$?
  (( rc == 0 || rc == 2 )) || return 1
  printf '%s' "$out"
}

bao_is_initialized() { [[ "$(bao_status_json | yq -p json '.initialized')" == "true" ]]; }
bao_is_unsealed()    { [[ "$(bao_status_json | yq -p json '.sealed')" == "false" ]]; }
bao_is_up()          { bao_status_json >/dev/null; }

# kv helpers — all paths are relative to ${OPENBAO_KV_MOUNT}/${OPENBAO_KV_PREFIX}/
bao_kv_put_json() {           # JSON object on stdin
  bao kv put -mount="$OPENBAO_KV_MOUNT" "${OPENBAO_KV_PREFIX}/$1" - >/dev/null
}
bao_kv_patch_json() {         # JSON object on stdin, merges into existing keys
  bao kv patch -mount="$OPENBAO_KV_MOUNT" "${OPENBAO_KV_PREFIX}/$1" - >/dev/null
}
bao_kv_get() {                # <path> <field>
  bao kv get -mount="$OPENBAO_KV_MOUNT" -field="$2" "${OPENBAO_KV_PREFIX}/$1"
}
bao_kv_has() {                # <path> <field>
  bao kv get -mount="$OPENBAO_KV_MOUNT" -field="$2" "${OPENBAO_KV_PREFIX}/$1" >/dev/null 2>&1
}

# bao_kv_set_field <path> <field> — value on stdin; creates the path if needed.
bao_kv_set_field() {
  local path="$1" field="$2" json
  json="$(k="$field" v="$(cat)" yq -n -o json -I0 '.[strenv(k)] = strenv(v)')"
  if bao kv metadata get -mount="$OPENBAO_KV_MOUNT" "${OPENBAO_KV_PREFIX}/$path" >/dev/null 2>&1; then
    bao_kv_patch_json "$path" <<<"$json"
  else
    bao_kv_put_json "$path" <<<"$json"
  fi
}

bao_auth_enabled()   { bao read -format=json sys/auth 2>/dev/null   | yq -p json -e ".data.\"$1/\"" >/dev/null 2>&1; }
bao_secrets_enabled(){ bao read -format=json sys/mounts 2>/dev/null | yq -p json -e ".data.\"$1/\"" >/dev/null 2>&1; }
