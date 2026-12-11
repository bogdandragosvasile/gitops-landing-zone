#!/usr/bin/env bash
# PHASE: End-to-end verification (read-only)
source "$(dirname "$0")/../lib/bao.sh"

pass=0 fail=0
t() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then log_ok "$d"; pass=$((pass+1)); else log_error "$d"; fail=$((fail+1)); fi; }

container_up() { [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; }
for c in lz-dns gitea-db gitea gitea-runner openbao freeipa; do t "container $c running" container_up "$c"; done

t "OpenBao unsealed (static seal)" bao_is_unsealed
t "OpenBao kv has platform/gitea"  bao_kv_has gitea admin_password
t "FreeIPA ipa.service active"     docker exec freeipa systemctl is-active --quiet ipa.service

t "ClusterSecretStore openbao Ready" kubectl wait clustersecretstore/openbao --for=condition=Ready --timeout=10s
not_ready="$(kubectl get externalsecrets -A -o json | yq -p json '[.items[] | select(.status.conditions[]? | select(.type == "Ready" and .status != "True"))] | length')"
t "all ExternalSecrets Ready (not ready: $not_ready)" test "$not_ready" = 0

unhealthy="$(kubectl -n argocd get applications -o json | yq -p json '[.items[] | select(.status.health.status != "Healthy" or .status.sync.status != "Synced") | .metadata.name] | join(" ")')"
t "all ArgoCD applications Synced/Healthy${unhealthy:+ (not: $unhealthy)}" test -z "$unhealthy"

# In-cluster DNS (k3s CoreDNS → coredns-custom → lz-dns).
dns_check() {
  kubectl run "lz-dnscheck-$RANDOM" --rm -i --restart=Never --quiet --image=docker.io/library/busybox:stable \
    -- sh -c "nslookup gitea.${LZ_DOMAIN} && nslookup bao.${LZ_DOMAIN} && nslookup ipa.${LZ_DOMAIN} && nslookup keycloak.${LZ_DOMAIN}"
}
t "in-cluster DNS for *.${LZ_DOMAIN}" dns_check

LZ_CA="$LZ_STATE_DIR/ca.crt"
ISSUER="https://keycloak.${LZ_DOMAIN}/realms/${KEYCLOAK_REALM}"
t "Keycloak OIDC discovery" curl -fsS --cacert "$LZ_CA" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1" "$ISSUER/.well-known/openid-configuration"

# FreeIPA → Keycloak federation: trigger a full LDAP sync, expect lzadmin.
kc_federation() {
  local kc="https://keycloak.${LZ_DOMAIN}" tok id
  tok="$(curl -fsS --cacert "$LZ_CA" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1" "$kc/realms/master/protocol/openid-connect/token" \
          -K <(printf 'data = "grant_type=password&client_id=admin-cli&username=admin&password=%s"\n' "$(secret_get .keycloak.admin_password)") \
          | yq -p json '.access_token')"
  id="$(curl -fsS --cacert "$LZ_CA" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1" -H "Authorization: Bearer $tok" \
          "$kc/admin/realms/${KEYCLOAK_REALM}/components?type=org.keycloak.storage.UserStorageProvider&name=freeipa" | yq -p json '.[0].id')"
  curl -fsS --cacert "$LZ_CA" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1" -X POST -H "Authorization: Bearer $tok" \
    "$kc/admin/realms/${KEYCLOAK_REALM}/user-storage/$id/sync?action=triggerFullSync" >/dev/null
  curl -fsS --cacert "$LZ_CA" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1" -H "Authorization: Bearer $tok" \
    "$kc/admin/realms/${KEYCLOAK_REALM}/users?username=lzadmin&exact=true" | yq -p json -e '.[0].federationLink' >/dev/null
}
t "Keycloak federates FreeIPA (LDAPS sync finds lzadmin)" kc_federation

# HTTPS as a user meets it: the HOST trust store (no --cacert), so this also
# proves `./lz trust` worked and cert-manager issued every certificate.
https_trusted() {  # https_trusted <host> [port]
  local h="$1.${LZ_DOMAIN}" port="${2:-443}" resolve=()
  # Ingress names go through the k3d load balancer on the host; ipa/bao resolve via /etc/hosts.
  [[ "$1" == ipa || "$1" == bao ]] || resolve=(--resolve "$h:$port:127.0.0.1")
  curl -fsS -o /dev/null "${resolve[@]}" "https://$h:$port/"
}
for h in argocd keycloak grafana prometheus portal gitea; do
  t "https://$h.${LZ_DOMAIN} trusted by the host" https_trusted "$h"
done
t "https://ipa.${LZ_DOMAIN} trusted by the host (FreeIPA CA)" https_trusted ipa
t "https://bao.${LZ_DOMAIN}:${OPENBAO_PORT} trusted by the host" curl -fsS -o /dev/null "https://bao.${LZ_DOMAIN}:${OPENBAO_PORT}/v1/sys/health"
redirects_to_https() {
  local loc
  loc="$(curl -sS -o /dev/null -w '%{redirect_url}' --resolve "argocd.${LZ_DOMAIN}:80:127.0.0.1" "http://argocd.${LZ_DOMAIN}/")"
  [[ "$loc" == https://argocd.${LZ_DOMAIN}/* ]]
}
t "http:// redirects to https://" redirects_to_https

# Real SSO logins (browser flow, host trust store): proves the apps reach
# Keycloak over HTTPS on the back channel too, not just the browser.
for app in grafana argocd gitea; do
  if out="$(secret_get .users.lzadmin_password | python3 "$LZ_ROOT/scripts/lib/sso_check.py" "$app" "$LZ_DOMAIN" lzadmin 2>&1)"; then
    log_ok "SSO login: $out"; pass=$((pass+1))
  else
    log_error "SSO login: $out"; fail=$((fail+1))
  fi
done

t "Gitea OIDC source present" bash -c "docker exec --user git gitea gitea admin auth list | grep -q keycloak"
t "OpenBao OIDC auth enabled" bao_auth_enabled oidc

echo
log_info "verify: $pass passed, $fail failed"
(( fail == 0 ))
