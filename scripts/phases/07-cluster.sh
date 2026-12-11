#!/usr/bin/env bash
# PHASE: k3d cluster (k3s + persistent CoreDNS forward + Traefik config)
source "$(dirname "$0")/../lib/common.sh"
require_cmd k3d kubectl

CFG="$LZ_STATE_DIR/k3d-config.yaml"
install -d "$LZ_STATE_DIR"
render_template "$LZ_ROOT/k3d/k3d-config.yaml" "$CFG"

if k3d_cluster_exists; then
  log_ok "Cluster $K3D_CLUSTER_NAME exists"
  k3d cluster start "$K3D_CLUSTER_NAME" >/dev/null 2>&1 || true
else
  k3d cluster create --config "$CFG"
fi
k3d kubeconfig merge "$K3D_CLUSTER_NAME" --kubeconfig-merge-default --kubeconfig-switch-context >/dev/null
log_ok "kubectl context: $(kubectl config current-context)"

wait_until 180 "API server" kubectl get --raw /readyz
kubectl wait --for=condition=Ready nodes --all --timeout=180s >/dev/null
log_ok "Nodes Ready"
wait_until 180 "coredns-custom ConfigMap (k3s manifests)" kubectl -n kube-system get cm coredns-custom
wait_until 300 "Traefik" kubectl -n kube-system rollout status deploy/traefik --timeout=5s
