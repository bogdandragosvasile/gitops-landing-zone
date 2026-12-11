#!/usr/bin/env bash
# PHASE: Federated login — Gitea + OpenBao → Keycloak (→ FreeIPA)
#
# ArgoCD and Grafana are wired declaratively (Helm values + ExternalSecrets).
# Gitea and OpenBao run outside Kubernetes, so they are configured here.
source "$(dirname "$0")/../lib/bao.sh"

ISSUER="https://keycloak.${LZ_DOMAIN}/realms/${KEYCLOAK_REALM}"
LZ_CA="$LZ_STATE_DIR/ca.crt"
discovery_ok() { curl -fsS --max-time 5 --cacert "$LZ_CA" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1" "$ISSUER/.well-known/openid-configuration" >/dev/null; }
wait_until 900 "Keycloak realm ${KEYCLOAK_REALM}" discovery_ok

# --- Gitea --------------------------------------------------------------------------
gitea() { docker exec --user git gitea gitea "$@"; }
auth_id="$(gitea admin auth list 2>/dev/null | awk '$2 == "keycloak" {print $1}')"
oauth_args=(
  --name keycloak --provider openidConnect
  --key gitea --secret "$(secret_get .oidc.gitea)"
  --auto-discover-url "$ISSUER/.well-known/openid-configuration"
  --scopes "openid,email,profile,groups"
  --group-claim-name groups --admin-group "$LZ_ADMIN_GROUP"
  --skip-local-2fa
)
if [[ -n "$auth_id" ]]; then
  gitea admin auth update-oauth --id "$auth_id" "${oauth_args[@]}" >/dev/null
  log_ok "Gitea: OIDC source 'keycloak' updated"
else
  gitea admin auth add-oauth "${oauth_args[@]}" >/dev/null
  log_ok "Gitea: OIDC source 'keycloak' added"
fi
# The running server loads OAuth providers (and their OIDC discovery) at start
# only; without a restart it keeps the old issuer ("issuer in token does not
# match issuer in OpenIDConfig discovery").
docker restart gitea >/dev/null
gitea_healthy() { [[ "$(docker inspect -f '{{.State.Health.Status}}' gitea 2>/dev/null)" == healthy ]]; }
wait_until 120 "Gitea restarted with the OIDC source" gitea_healthy

# --- OpenBao ------------------------------------------------------------------------
bao_auth_enabled oidc || { bao auth enable oidc >/dev/null; log_ok "OpenBao: auth/oidc enabled"; }
secret_get .oidc.openbao | bao write auth/oidc/config \
  oidc_discovery_url="$ISSUER" \
  oidc_discovery_ca_pem=@/openbao/tls/ca.crt \
  oidc_client_id=openbao \
  oidc_client_secret=- \
  default_role=default >/dev/null
bao write auth/oidc/role/default \
  role_type=oidc user_claim=preferred_username groups_claim=groups \
  oidc_scopes=openid,profile,email,groups \
  allowed_redirect_uris="https://bao.${LZ_DOMAIN}:${OPENBAO_PORT}/ui/vault/auth/oidc/oidc/callback" \
  allowed_redirect_uris="http://localhost:8250/oidc/callback" \
  token_policies=default token_ttl=8h >/dev/null
log_ok "OpenBao: OIDC role 'default'"

accessor="$(bao read -field=accessor sys/auth/oidc)"
map_group() {  # map_group <ipa-group> <policy>
  local g="$1" policy="$2" gid
  bao write identity/group name="$g" type=external policies="$policy" >/dev/null
  gid="$(bao read -field=id "identity/group/name/$g")"
  if ! bao read -format=json "identity/group/name/$g" | yq -p json -e '.data.alias.name' >/dev/null 2>&1; then
    bao write identity/group-alias name="$g" mount_accessor="$accessor" canonical_id="$gid" >/dev/null
  fi
  log_ok "OpenBao: group $g → policy $policy"
}
map_group "$LZ_ADMIN_GROUP" lz-admin
map_group "$LZ_DEV_GROUP"   lz-developer
