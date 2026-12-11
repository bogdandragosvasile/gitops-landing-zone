#!/usr/bin/env bash
# PHASE: Host prerequisites — checks + pinned CLI tools into ~/.local/bin
#
# Installs (checksum-verified where upstream publishes checksums):
#   k3d, kubectl, helm, sops, age, argocd, yq
# Checks: Linux + systemd + systemd-creds, docker + compose v2, cgroup v2,
# CPU level for the AlmaLinux 10 FreeIPA image, memory, inotify limits.
source "$(dirname "$0")/../lib/common.sh"

BIN="$HOME/.local/bin"
install -d "$BIN"

case "$(uname -m)" in
  x86_64|amd64) ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) die "Unsupported CPU architecture: $(uname -m)" ;;
esac

# --- Host checks --------------------------------------------------------------
require_linux_systemd
log_ok "Linux + systemd $(systemd_major_version) + systemd-creds"
require_cmd curl git openssl tar python3 shred
docker info >/dev/null 2>&1 || die "Docker daemon not reachable (is your user in the 'docker' group?)."
docker compose version >/dev/null 2>&1 || die "docker compose v2 plugin missing."
log_ok "Docker $(docker version --format '{{.Server.Version}}'), compose $(docker compose version --short)"

[[ -f /sys/fs/cgroup/cgroup.controllers ]] || die "cgroup v2 required (FreeIPA runs systemd in a container)."
log_ok "cgroup v2"

if [[ "$ARCH" == amd64 && "$FREEIPA_IMAGE_TAG" == almalinux-10* ]]; then
  if ! grep -q 'x86-64-v3 (supported' <<<"$(/lib64/ld-linux-x86-64.so.2 --help 2>/dev/null)"; then
    die "CPU is not x86-64-v3: set FREEIPA_IMAGE_TAG to a fedora-* tag in config/versions.env."
  fi
fi

mem_gb=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo) / 1024 / 1024 ))
(( mem_gb >= 16 )) || log_warn "Only ${mem_gb} GiB RAM — 16 GiB+ recommended (FreeIPA ~2 GiB, Keycloak ~1 GiB, monitoring ~2 GiB)."

watches="$(cat /proc/sys/fs/inotify/max_user_watches 2>/dev/null || echo 0)"
instances="$(cat /proc/sys/fs/inotify/max_user_instances 2>/dev/null || echo 0)"
if (( watches < 524288 || instances < 512 )); then
  log_warn "Low inotify limits (watches=$watches instances=$instances). Alloy/kubelet may hit 'too many open files'. Fix (persistent):"
  log_warn "  printf 'fs.inotify.max_user_watches=524288\\nfs.inotify.max_user_instances=512\\n' | sudo tee /etc/sysctl.d/99-gitops-lz.conf && sudo sysctl --system"
fi

# --- Tool installer -----------------------------------------------------------
# fetch_verified <url> <dest> [<checksum-url> [<name-in-checksum-file>]]
fetch_verified() {
  local url="$1" dest="$2" sum_url="${3:-}" name="${4:-}" tmp want got
  tmp="$(mktemp)"
  curl -fsSL --retry 3 -o "$tmp" "$url" || { rm -f "$tmp"; die "Download failed: $url"; }
  if [[ -n "$sum_url" ]]; then
    if [[ -n "$name" ]]; then
      # Match on the basename: checksum files list "name", "*name", "./name"
      # or a build path such as "_dist/name" (k3d).
      want="$(curl -fsSL --retry 3 "$sum_url" | awk -v n="$name" '{f=$2; sub(/^\*/, "", f); sub(/^.*\//, "", f)} f == n {print $1; exit}')"
    else
      want="$(curl -fsSL --retry 3 "$sum_url" | awk '{print $1; exit}')"
    fi
    got="$(sha256sum "$tmp" | awk '{print $1}')"
    [[ -n "$want" && "$want" == "$got" ]] || { rm -f "$tmp"; die "Checksum mismatch for $url"; }
  fi
  mv -f "$tmp" "$dest"
}

have_version() {  # have_version <bin> <expected-substring> <version-args...>
  local b="$1" want="$2"; shift 2
  [[ -x "$BIN/$b" ]] && grep -q -- "$want" <<<"$("$BIN/$b" "$@" 2>/dev/null)"
}

install_k3d() {
  have_version k3d "$K3D_VERSION" version && return 0
  local base="https://github.com/k3d-io/k3d/releases/download/$K3D_VERSION"
  fetch_verified "$base/k3d-linux-$ARCH" "$BIN/k3d" "$base/checksums.txt" "k3d-linux-$ARCH"
  chmod +x "$BIN/k3d"
}

install_kubectl() {
  have_version kubectl "$KUBECTL_VERSION" version --client && return 0
  local u="https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$ARCH/kubectl"
  fetch_verified "$u" "$BIN/kubectl" "$u.sha256"
  chmod +x "$BIN/kubectl"
}

install_helm() {
  have_version helm "$HELM_VERSION" version --short && return 0
  local u="https://get.helm.sh/helm-$HELM_VERSION-linux-$ARCH.tar.gz" t
  t="$(mktemp -d)"
  fetch_verified "$u" "$t/helm.tgz" "$u.sha256sum"
  tar -xzf "$t/helm.tgz" -C "$t"
  install -m 0755 "$t/linux-$ARCH/helm" "$BIN/helm"
  rm -rf "$t"
}

install_sops() {
  have_version sops "${SOPS_VERSION#v}" --version && return 0
  local base="https://github.com/getsops/sops/releases/download/$SOPS_VERSION"
  fetch_verified "$base/sops-$SOPS_VERSION.linux.$ARCH" "$BIN/sops" \
    "$base/sops-$SOPS_VERSION.checksums.txt" "sops-$SOPS_VERSION.linux.$ARCH"
  chmod +x "$BIN/sops"
}

install_age() {
  have_version age "$AGE_VERSION" --version && return 0
  local t; t="$(mktemp -d)"
  fetch_verified "https://github.com/FiloSottile/age/releases/download/$AGE_VERSION/age-$AGE_VERSION-linux-$ARCH.tar.gz" "$t/age.tgz"
  tar -xzf "$t/age.tgz" -C "$t"
  install -m 0755 "$t/age/age" "$t/age/age-keygen" "$BIN/"
  rm -rf "$t"
}

install_argocd() {
  have_version argocd "$ARGOCD_CLI_VERSION" version --client --short && return 0
  local base="https://github.com/argoproj/argo-cd/releases/download/$ARGOCD_CLI_VERSION"
  fetch_verified "$base/argocd-linux-$ARCH" "$BIN/argocd" "$base/cli_checksums.txt" "argocd-linux-$ARCH"
  chmod +x "$BIN/argocd"
}

install_yq() {
  have_version yq "$YQ_VERSION" --version && return 0
  # yq publishes one line per file with many hashes; checksums_hashes_order
  # says which column is SHA-256.
  local base="https://github.com/mikefarah/yq/releases/download/$YQ_VERSION" idx want got tmp
  idx="$(curl -fsSL --retry 3 "$base/checksums_hashes_order" | grep -nx 'SHA-256' | cut -d: -f1)"
  [[ -n "$idx" ]] || die "yq: SHA-256 not listed in checksums_hashes_order"
  want="$(curl -fsSL --retry 3 "$base/checksums" | awk -v n="yq_linux_$ARCH" -v i="$idx" '$1 == n {print $(i+1); exit}')"
  tmp="$(mktemp)"
  curl -fsSL --retry 3 -o "$tmp" "$base/yq_linux_$ARCH" || { rm -f "$tmp"; die "Download failed: yq"; }
  got="$(sha256sum "$tmp" | awk '{print $1}')"
  [[ -n "$want" && "$want" == "$got" ]] || { rm -f "$tmp"; die "Checksum mismatch for yq_linux_$ARCH"; }
  install -m 0755 "$tmp" "$BIN/yq"; rm -f "$tmp"
}

for t in k3d kubectl helm sops age argocd yq; do
  "install_$t"
  log_ok "$t → $BIN/$t"
done

case ":$PATH:" in
  *":$BIN:"*) ;;
  *) log_warn "$BIN is not on your login PATH — add: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
esac

# --- Helm repositories ----------------------------------------------------------
helm repo add argo             https://argoproj.github.io/argo-helm           --force-update >/dev/null
helm repo add external-secrets https://charts.external-secrets.io             --force-update >/dev/null
helm repo update argo external-secrets >/dev/null
log_ok "Helm repositories ready"
