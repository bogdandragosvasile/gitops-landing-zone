#!/usr/bin/env bash
# ============================================================================
# Static validation of everything that gets deployed:
#   * every template renders (no unset variable, valid YAML)
#   * every ArgoCD Application's Helm chart renders with our values
#   * kubeconform: core schemas + strict CRD schemas generated from the
#     pinned chart versions (ESO, cert-manager, MetalLB, Prometheus operator,
#     ArgoCD, k3s HelmChartConfig)
#   * docker compose config, k3d config, Corefile render
#
#   tests/validate-manifests.sh            (needs helm, yq, kubeconform, python3)
# ============================================================================
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$SRC/scripts/lib/common.sh"
export OPENBAO_SEAL_KEY_ID="validate-1"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
fail=0
err() { log_error "$*"; fail=$((fail + 1)); }

K8S_VERSION="${K8S_SCHEMA_VERSION:-master}"
SCHEMAS="$WORK/schemas"; mkdir -p "$SCHEMAS"
# CRDs themselves come verbatim from upstream charts — not re-validated.
KC=(kubeconform -strict -summary -output text -kubernetes-version "$K8S_VERSION" -skip CustomResourceDefinition
    -schema-location default
    -schema-location "$SCHEMAS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json")

# --- 1. Render all templates ----------------------------------------------------
log_step "Render templates"
render_dir() {
  local src="$1" dst="$2" f
  mkdir -p "$dst"; ( cd "$src" && tar cf - . ) | ( cd "$dst" && tar xf - )
  while IFS= read -r -d '' f; do
    render_template "$f" "$f.t" || { err "render failed: ${f#"$dst"/}"; continue; }
    mv "$f.t" "$f"
  done < <(find "$dst" -type f \( -name '*.yaml' -o -name '*.yml' -o -name '*.example' -o -name '*.html' -o -name 'Dockerfile' -o -name 'Corefile' -o -name '*.hcl' \) -print0)
}
render_dir "$SRC/gitops-repo" "$WORK/gitops"
render_dir "$SRC/app-repos"   "$WORK/apps"
render_dir "$SRC/compose"     "$WORK/compose"
render_template "$SRC/k3d/k3d-config.yaml" "$WORK/k3d-config.yaml" || err "k3d config render"

# compose.yaml is interpolated by docker compose itself (exported env), not rendered.
leftover="$(grep -rnoE --exclude=compose.yaml '\$\{(LZ|IP|GITEA|OPENBAO|KEYCLOAK|CHART|K3D|K3S|METALLB|INGRESS|DOCKER)_[A-Z_]*\}' "$WORK" || true)"
[[ -z "$leftover" ]] || err "unrendered variables:\n$leftover"

while IFS= read -r -d '' f; do
  yq eval-all '.' "$f" >/dev/null 2>"$WORK/yq.err" || err "invalid YAML: ${f#"$WORK"/}: $(head -1 "$WORK/yq.err")"
done < <(find "$WORK" -type f \( -name '*.yaml' -o -name '*.yml' -o -name '*.example' \) -print0)
log_ok "templates rendered + YAML valid"

# --- 2. CRD schemas from the pinned charts --------------------------------------
log_step "CRD schemas from pinned charts"
helm repo add argo https://argoproj.github.io/argo-helm --force-update >/dev/null
helm repo add external-secrets https://charts.external-secrets.io --force-update >/dev/null
helm repo add jetstack https://charts.jetstack.io --force-update >/dev/null
helm repo add metallb https://metallb.github.io/metallb --force-update >/dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
helm repo add codecentric https://codecentric.github.io/helm-charts --force-update >/dev/null
helm repo add grafana https://grafana.github.io/helm-charts --force-update >/dev/null
helm repo add grafana-community https://grafana-community.github.io/helm-charts --force-update >/dev/null
helm repo update >/dev/null

crds() {  # crds <chart> <version> [helm args]
  local chart="$1" ver="$2"; shift 2
  helm template crds "$chart" --version "$ver" --include-crds "$@" 2>/dev/null \
    | yq ea -o json -I0 '[.] | .[] | select(.kind == "CustomResourceDefinition")' 
}
{
  crds argo/argo-cd "$CHART_ARGOCD"
  crds external-secrets/external-secrets "$CHART_EXTERNAL_SECRETS"
  crds jetstack/cert-manager "$CHART_CERT_MANAGER" --set crds.enabled=true
  crds metallb/metallb "$CHART_METALLB"
  crds prometheus-community/kube-prometheus-stack "$CHART_KUBE_PROMETHEUS_STACK"
  # k3s ships HelmChartConfig; minimal schema so the k3d file entry validates.
  # k3s ships Traefik's CRDs; minimal Middleware schema (only what we use).
  echo '{"kind":"CustomResourceDefinition","spec":{"group":"traefik.io","names":{"kind":"Middleware"},"versions":[{"name":"v1alpha1","schema":{"openAPIV3Schema":{"type":"object","properties":{"spec":{"type":"object","properties":{"redirectScheme":{"type":"object","additionalProperties":false,"properties":{"scheme":{"type":"string"},"permanent":{"type":"boolean"},"port":{"type":"string"}}}}}}}}}]}}'
  echo '{"kind":"CustomResourceDefinition","spec":{"group":"helm.cattle.io","names":{"kind":"HelmChartConfig"},"versions":[{"name":"v1","schema":{"openAPIV3Schema":{"type":"object","properties":{"spec":{"type":"object","properties":{"valuesContent":{"type":"string"},"failurePolicy":{"type":"string"}}}}}}}]}}'
} | python3 -c 'import json,sys; print(json.dumps([json.loads(l) for l in sys.stdin if l.strip()]))' \
  | python3 "$SRC/tests/lib/crd2schema.py" "$SCHEMAS"

# --- 3. Every Application ---------------------------------------------------------
log_step "ArgoCD Applications → helm template / kustomize-less dirs → kubeconform"
for app in "$WORK"/gitops/apps/*.yaml; do
  name="$(yq '.metadata.name' "$app")"
  [[ "$name" == root ]] && continue
  out="$WORK/out-$name.yaml"; : > "$out"
  ns="$(yq '.spec.destination.namespace' "$app")"
  srcs="$(yq -o json -I0 '(.spec.sources // [.spec.source])' "$app")"
  n="$(yq -p json 'length' <<<"$srcs")"
  for ((i = 0; i < n; i++)); do
    printf '\n---\n' >> "$out"
    s="$(yq -p json -o json -I0 ".[$i]" <<<"$srcs")"
    chart="$(yq -p json '.chart // ""' <<<"$s")"
    path="$(yq -p json '.path // ""' <<<"$s")"
    repo="$(yq -p json '.repoURL' <<<"$s")"
    if [[ -n "$chart" ]]; then
      ver="$(yq -p json '.targetRevision' <<<"$s")"
      rel="$(yq -p json '.helm.releaseName // ""' <<<"$s")"; rel="${rel:-$name}"
      vf=()
      while IFS= read -r v; do
        [[ -n "$v" && "$v" != null ]] && vf+=(-f "$WORK/gitops/${v#\$values/}")
      done < <(yq -p json '.helm.valueFiles[]?' <<<"$s")
      if ! helm template "$rel" "$chart" --repo "$repo" --version "$ver" -n "$ns" "${vf[@]}" \
            --kube-version 1.37.0 >> "$out" 2>"$WORK/helm.err"; then
        err "$name: helm template $chart $ver failed: $(tail -3 "$WORK/helm.err")"
      fi
    elif [[ -n "$path" ]]; then
      case "$repo" in
        */"${GITEA_REPO}".git) dir="$WORK/gitops/$path" ;;
        *) dir="$WORK/apps/$(basename "$repo" .git)/$path" ;;
      esac
      [[ -d "$dir" ]] || { err "$name: path $path not found"; continue; }
      find "$dir" -maxdepth 1 -name '*.yaml' -exec sh -c 'cat "$1"; printf "\n---\n"' _ {} \; >> "$out"
    fi
  done
  if "${KC[@]}" "$out" > "$WORK/kc.out" 2>&1; then
    log_ok "$name: $(tail -1 "$WORK/kc.out")"
  else
    err "$name: kubeconform"; grep -v '^Summary' "$WORK/kc.out" | head -15 >&2
  fi
  # Schema-valid but rejected by the API server: duplicate mountPath in one
  # container (e.g. chart-provided + values-provided volume at the same path).
  dups="$(yq -N '
    select(.spec.template.spec.containers != null) |
    .kind + "/" + .metadata.name as $w |
    .spec.template.spec.containers[] |
    [.volumeMounts[]?.mountPath] | group_by(.) | map(select(length > 1) | .[0]) | .[] |
    $w + " " + .' "$out" 2>/dev/null | sort -u)"
  [[ -z "$dups" ]] || err "$name: duplicate volume mountPath: $dups"
  # Every Ingress serves HTTPS with an lz-ca certificate, unless it opts out
  # explicitly (gitops-lz/plain-http: "<reason>", e.g. Headscale).
  notls="$(yq -N '
    select(.kind == "Ingress") |
    select(.metadata.annotations."gitops-lz/plain-http" == null) |
    select((.spec.tls | length) == 0 or .metadata.annotations."cert-manager.io/cluster-issuer" != "lz-ca") |
    .metadata.namespace + "/" + .metadata.name' "$out" 2>/dev/null | sort -u | tr '\n' ' ')"
  [[ -z "${notls// /}" ]] || err "$name: Ingress without TLS from lz-ca: $notls"
  # TLS Ingresses must name their entrypoints explicitly: with no annotation
  # Traefik also binds the internal metrics port, and a stale "web" left by an
  # earlier install would keep the router off HTTPS.
  noep="$(yq -N '
    select(.kind == "Ingress" and (.spec.tls | length) > 0) |
    select((.metadata.annotations."traefik.ingress.kubernetes.io/router.entrypoints" // "") != "web,websecure") |
    .metadata.namespace + "/" + .metadata.name' "$out" 2>/dev/null | sort -u | tr '\n' ' ')"
  [[ -z "${noep// /}" ]] || err "$name: TLS Ingress without entrypoints web,websecure: $noep"
done

# --- MetalLB address plan ---------------------------------------------------------
# INGRESS_IP must not sit inside the auto-assign pool, or any other
# LoadBalancer service can grab it first and Traefik gets no address.
if python3 - "$INGRESS_IP" "$METALLB_IP_START" "$METALLB_IP_END" "$DOCKER_SUBNET" "$DOCKER_IP_RANGE" \
     "$K3D_NODE_IP_START" "$K3D_AGENTS" "$IP_DNS $IP_GITEA $IP_OPENBAO $IP_FREEIPA" <<'PY'
import ipaddress as ip, sys
ing, start, end, subnet, dyn, k3d, agents, statics = sys.argv[1:]
ing, start, end, k3d = map(ip.ip_address, (ing, start, end, k3d))
subnet, dyn, agents = ip.ip_network(subnet), ip.ip_network(dyn), int(agents)
statics = [ip.ip_address(s) for s in statics.split()]
problems = []
if start <= ing <= end: problems.append("INGRESS_IP is inside METALLB_IP_START..END")
if agents > 6: problems.append("K3D_AGENTS > 6 does not fit the 10-address k3d block")
k3d_block = [k3d + i for i in range(10)]   # server +0..2, agents +3..8, lb +9
metallb = [ing] + [start + i for i in range(int(end) - int(start) + 1)]
for a in [ing, start, end] + k3d_block + statics:
    if a not in subnet: problems.append(f"{a} outside DOCKER_SUBNET")
    if a in dyn: problems.append(f"{a} inside DOCKER_IP_RANGE (docker may hand it out)")
for a in k3d_block:
    if a in statics or a in metallb: problems.append(f"k3d node block overlaps {a}")
print("; ".join(sorted(set(problems)))); sys.exit(1 if problems else 0)
PY
then log_ok "address plan (ingress $INGRESS_IP, MetalLB $METALLB_IP_START-$METALLB_IP_END, k3d nodes from $K3D_NODE_IP_START)"
else err "address plan"; fi

# --- 4. Bootstrap-only manifests + k3d -------------------------------------------
log_step "k3d config + embedded manifests"
for i in $(seq 0 $(( $(yq '.files | length' "$WORK/k3d-config.yaml") - 1 ))); do
  yq ".files[$i].source" "$WORK/k3d-config.yaml" > "$WORK/k3d-file-$i.yaml"
  "${KC[@]}" "$WORK/k3d-file-$i.yaml" >/dev/null 2>&1 || { err "k3d file $i fails kubeconform"; "${KC[@]}" "$WORK/k3d-file-$i.yaml" >&2 || true; }
done
log_ok "k3d embedded manifests"

# --- 5. compose -------------------------------------------------------------------
if docker compose version >/dev/null 2>&1; then
  mkdir -p "$WORK/secrets"; for s in gitea_db_password gitea_runner_token openbao_seal_key openbao_tls_key freeipa_install_options; do echo x > "$WORK/secrets/$s"; done
  if LZ_SECRETS_DIR="$WORK/secrets" compose config -q; then log_ok "docker compose config"; else err "docker compose config"; fi
else
  log_warn "docker compose not installed — compose.yaml checked as YAML only"
fi

echo
if (( fail )); then log_error "validate-manifests: $fail problem(s)"; exit 1; fi
log_ok "validate-manifests: all checks passed"
