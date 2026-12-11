#!/usr/bin/env bash
# PHASE: Root Application (app-of-apps) and wait for the platform to converge
source "$(dirname "$0")/../lib/common.sh"
require_cmd kubectl

render_template "$LZ_ROOT/gitops-repo/apps/root-app.yaml" | kubectl apply -f - >/dev/null
log_ok "Root application applied"

app_healthy() {
  [[ "$(kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null)" == "Synced/Healthy" ]]
}

# Order follows the sync waves; Keycloak's first boot is the slow one.
for app in metallb metallb-config external-secrets openbao-store cert-manager cert-manager-config argocd \
           keycloak-postgres keycloak keycloak-config monitoring loki alloy local-ingress gitea-proxy; do
  wait_until 900 "application $app Synced/Healthy" app_healthy "$app" \
    || log_warn "$app is not healthy yet — check: kubectl -n argocd get application $app -o yaml"
done

# https://gitea.${LZ_DOMAIN}: the selector-less Service needs an EndpointSlice
# pointing at the compose container. Argo CD excludes EndpointSlices by default,
# so it is applied here (idempotent).
render_template "$LZ_ROOT/gitops-repo/manifests/gitea-proxy/endpointslice.yaml" | kubectl apply -f - >/dev/null \
  && log_ok "gitea-proxy EndpointSlice → ${IP_GITEA}:3000"

kubectl -n argocd get applications
