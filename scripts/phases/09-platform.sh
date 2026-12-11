#!/usr/bin/env bash
# PHASE: External Secrets + OpenBao ClusterSecretStore + ArgoCD (bootstrap installs)
#
# These are installed once with Helm so ArgoCD can come up with credentials
# (repo token, OIDC secret, admin hash) already delivered by ESO. From the
# app-of-apps sync onwards ArgoCD owns all of them (same release names,
# same values files).
source "$(dirname "$0")/../lib/common.sh"
require_cmd helm kubectl

M="$LZ_ROOT/gitops-repo/manifests"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

apply_rendered() {  # apply_rendered <file-or-dir>
  local f
  for f in $( [[ -d "$1" ]] && find "$1" -maxdepth 1 -name '*.yaml' | sort || echo "$1" ); do
    render_template "$f" | kubectl apply -f - >/dev/null
  done
}

# --- External Secrets -----------------------------------------------------------
kubectl create namespace external-secrets --dry-run=client -o yaml | kubectl apply -f - >/dev/null
# The landing-zone CA (public) so ESO can verify OpenBao's TLS certificate.
kubectl -n external-secrets create configmap lz-ca --from-file=ca.crt="$LZ_STATE_DIR/ca.crt" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

render_template "$M/external-secrets/values.yaml" "$TMP/eso-values.yaml"
helm upgrade --install external-secrets external-secrets/external-secrets \
  -n external-secrets --version "$CHART_EXTERNAL_SECRETS" \
  -f "$TMP/eso-values.yaml" --wait --timeout 10m >/dev/null
log_ok "External Secrets Operator $CHART_EXTERNAL_SECRETS"

apply_rendered "$M/openbao-store"
wait_until 180 "ClusterSecretStore openbao Ready" \
  kubectl wait clustersecretstore/openbao --for=condition=Ready --timeout=5s

# --- ArgoCD -----------------------------------------------------------------------
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - >/dev/null
render_template "$M/argocd/values.yaml" "$TMP/argocd-values.yaml"
helm upgrade --install argocd argo/argo-cd \
  -n argocd --version "$CHART_ARGOCD" \
  -f "$TMP/argocd-values.yaml" --wait --timeout 15m >/dev/null
log_ok "ArgoCD chart $CHART_ARGOCD"

apply_rendered "$M/argocd/secrets"
for es in $(kubectl -n argocd get externalsecret -o name); do
  wait_until 180 "$es synced" kubectl -n argocd wait "$es" --for=condition=Ready --timeout=5s
done
kubectl -n argocd rollout restart deploy/argocd-server deploy/argocd-repo-server >/dev/null
kubectl -n argocd rollout status deploy/argocd-server --timeout=180s >/dev/null
log_ok "ArgoCD credentials delivered by External Secrets"
