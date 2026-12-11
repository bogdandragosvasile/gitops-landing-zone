#!/usr/bin/env bash
# PHASE: OpenBao kubernetes auth for External Secrets Operator
#
# ESO authenticates with a projected ServiceAccount token. OpenBao validates
# it through the TokenReview API, using the *client's own* JWT as reviewer
# (ESO's SA is bound to system:auth-delegator) — so no long-lived reviewer
# token is ever stored in OpenBao.
source "$(dirname "$0")/../lib/bao.sh"
require_cmd kubectl

ca="$(kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d)"
[[ "$ca" == *"BEGIN CERTIFICATE"* ]] || die "Could not read the cluster CA from kubeconfig"

if ! bao_auth_enabled kubernetes; then
  bao auth enable kubernetes >/dev/null
  log_ok "auth/kubernetes enabled"
fi

printf '%s\n' "$ca" | bao write auth/kubernetes/config \
  kubernetes_host="https://${K3D_SERVER_NODE}:6443" \
  kubernetes_ca_cert=- \
  disable_local_ca_jwt=true >/dev/null
log_ok "auth/kubernetes → https://${K3D_SERVER_NODE}:6443"

bao write auth/kubernetes/role/external-secrets \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=external-secrets \
  token_policies=external-secrets \
  token_ttl=1h token_max_ttl=4h >/dev/null
log_ok "role external-secrets → policy external-secrets"
