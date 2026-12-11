#!/usr/bin/env bash
# PHASE: Master key → systemd-creds, platform secrets → SOPS (one-time)
#
#   ./lz init              first install on this machine
#   ./lz init --import     move an existing landing zone to a new machine:
#                          reads the age identity from stdin (your offline
#                          backup) and seals it into this host's systemd-creds
#
# Result:
#   * systemd credential  $LZ_CRED_NAME   (encrypted age identity, host/TPM bound)
#   * config/age-recipients.txt          (public key — commit it)
#   * .sops.yaml                         (creation rules — commit it)
#   * secrets/platform.sops.yaml         (every platform secret, encrypted — commit it)
source "$(dirname "$0")/../lib/creds.sh"
source "$(dirname "$0")/../lib/pki.sh"

require_linux_systemd
require_cmd age-keygen sops yq openssl

IMPORT=0
[[ "${1:-}" == "--import" ]] && IMPORT=1

# --- Helpers ------------------------------------------------------------------
gen_password() {  # alnum only: safe in URLs, form bodies, LDIF, CLI flags
  local len="${1:-32}" out=""
  while (( ${#out} < len )); do
    out+="$(openssl rand -base64 64 | tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "${out:0:len}"
}


# --- 1. Master key --------------------------------------------------------------
scope="$(lz_cred_scope)"
log_info "Credential scope: $scope ($(lz_cred_path))"

if lz_cred_exists; then
  log_ok "Master key already sealed in systemd-creds"
  (( IMPORT )) && die "--import refused: a credential already exists on this machine."
else
  if (( IMPORT )); then
    log_info "Paste the age identity (AGE-SECRET-KEY-...) and press Ctrl-D:"
    identity="$(grep -E '^AGE-SECRET-KEY-(PQ-)?1' | head -1 || true)"
    [[ -n "$identity" ]] || die "No AGE-SECRET-KEY line on stdin."
  else
    [[ -f "$LZ_SECRETS_FILE" ]] && die "${LZ_SECRETS_FILE#"$LZ_ROOT"/} exists but this machine has no master key. Use './lz init --import' with your offline backup."
    # age >= 1.3 defaults to a post-quantum hybrid (ML-KEM-768 + X25519) key.
    identity="$(age-keygen 2>/dev/null | grep -E '^AGE-SECRET-KEY-(PQ-)?1')"
  fi
  printf '%s\n' "$identity" | lz_cred_store
  # Round-trip: what systemd-creds hands back must be the same identity.
  [[ "$(lz_age_identity | age-keygen -y)" == "$(age-keygen -y <<<"$identity")" ]] \
    || die "systemd-creds round-trip failed — credential is unusable."
  log_ok "Master key sealed into systemd-creds ($scope scope)"
  unset identity
fi

lz_load_identity
recipient="$(age-keygen -y <<<"$_LZ_AGE_IDENTITY")"

# --- 2. Recipients + .sops.yaml -----------------------------------------------
if ! grep -q "$recipient" "$LZ_RECIPIENTS_FILE" 2>/dev/null; then
  {
    echo "# age recipients (public keys) every SOPS file is encrypted to."
    echo "# Line 1 is this machine's systemd-creds-held master key. Add an offline"
    echo "# backup key (e.g. age-plugin-yubikey) below, then: ./lz secrets recipients"
    echo "$recipient"
    [[ -n "${LZ_AGE_BACKUP_RECIPIENT:-}" ]] && echo "$LZ_AGE_BACKUP_RECIPIENT"
  } > "$LZ_RECIPIENTS_FILE"
  log_ok "Wrote ${LZ_RECIPIENTS_FILE#"$LZ_ROOT"/}"
fi
lz_write_sops_config
log_ok "Wrote .sops.yaml"

# --- 3. Platform secrets --------------------------------------------------------
if [[ -f "$LZ_SECRETS_FILE" ]]; then
  lz_sops decrypt "$LZ_SECRETS_FILE" >/dev/null || die "Cannot decrypt ${LZ_SECRETS_FILE#"$LZ_ROOT"/} with this master key."
  log_ok "${LZ_SECRETS_FILE#"$LZ_ROOT"/} exists and decrypts"
  exit 0
fi

log_info "Generating platform secrets..."
ca_bundle="$(pki_new_ca)"
ca_key="$(pki_bundle_key <<<"$ca_bundle")"
ca_crt="$(pki_bundle_crt <<<"$ca_bundle")"
bao_bundle="$(pki_issue_openbao "$ca_key" "$ca_crt")"

install -d -m 0755 "$LZ_ROOT/secrets"
# Values reach yq through its own environment only (never argv, never disk).
GITEA_ADMIN="$(gen_password 32)" GITEA_DB="$(gen_password 32)" GITEA_RUNNER="$(gen_password 48)" \
ARGOCD_ADMIN="$(gen_password 32)" \
KC_ADMIN="$(gen_password 32)" KC_DB="$(gen_password 32)" \
GRAFANA_ADMIN="$(gen_password 32)" \
IPA_ADMIN="$(gen_password 32)" IPA_DS="$(gen_password 32)" IPA_KC_BIND="$(gen_password 32)" \
OIDC_GITEA="$(gen_password 48)" OIDC_ARGOCD="$(gen_password 48)" \
OIDC_GRAFANA="$(gen_password 48)" OIDC_OPENBAO="$(gen_password 48)" \
USER_LZADMIN="$(gen_password 24)" USER_DEV="$(gen_password 24)" \
SEAL_KEY="$(openssl rand -hex 32)" SEAL_KEY_ID="${LZ_NAME}-$(date -u +%Y%m%d)-1" \
CA_KEY="$ca_key" CA_CRT="$ca_crt" \
BAO_KEY="$(pki_bundle_key <<<"$bao_bundle")" BAO_CRT="$(pki_bundle_crt <<<"$bao_bundle")" \
yq -n '
  .gitea.admin_password        = strenv(GITEA_ADMIN)  |
  .gitea.db_password           = strenv(GITEA_DB)     |
  .gitea.runner_token          = strenv(GITEA_RUNNER) |
  .argocd.admin_password       = strenv(ARGOCD_ADMIN) |
  .keycloak.admin_password     = strenv(KC_ADMIN)     |
  .keycloak.db_password        = strenv(KC_DB)        |
  .grafana.admin_password      = strenv(GRAFANA_ADMIN)|
  .freeipa.admin_password      = strenv(IPA_ADMIN)    |
  .freeipa.ds_password         = strenv(IPA_DS)       |
  .freeipa.keycloak_bind_password = strenv(IPA_KC_BIND) |
  .oidc.gitea                  = strenv(OIDC_GITEA)   |
  .oidc.argocd                 = strenv(OIDC_ARGOCD)  |
  .oidc.grafana                = strenv(OIDC_GRAFANA) |
  .oidc.openbao                = strenv(OIDC_OPENBAO) |
  .users.lzadmin_password      = strenv(USER_LZADMIN) |
  .users.dev_password          = strenv(USER_DEV)     |
  .openbao.seal_key            = strenv(SEAL_KEY)     |
  .openbao.seal_key_id         = strenv(SEAL_KEY_ID)  |
  .pki.ca_key                  = strenv(CA_KEY)       |
  .pki.ca_crt                  = strenv(CA_CRT)       |
  .pki.openbao_key             = strenv(BAO_KEY)      |
  .pki.openbao_crt             = strenv(BAO_CRT)
' | sops_encrypt_to "$LZ_SECRETS_FILE"
unset ca_key ca_bundle bao_bundle

lz_sops decrypt "$LZ_SECRETS_FILE" >/dev/null || die "Generated file does not decrypt — aborting."
log_ok "Wrote ${LZ_SECRETS_FILE#"$LZ_ROOT"/} (encrypted to $(lz_recipients | tr ',' '\n' | wc -l) recipient(s))"

cat >&2 <<EOF

  Next:
    1. Make an OFFLINE backup of the master key — without it, and if this
       machine's TPM/host key is lost, every secret is unrecoverable:
         ./lz secrets export-key
       (or add a second, offline recipient to config/age-recipients.txt and
       run ./lz secrets recipients)
    2. Commit .sops.yaml, config/age-recipients.txt and secrets/*.sops.yaml —
       they only contain public keys and ciphertext.
EOF
