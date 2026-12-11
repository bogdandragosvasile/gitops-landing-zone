#!/usr/bin/env bash
# shellcheck shell=bash
# images.sh — build a single-arch image and import it into every k3d node.
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

host_platform() {
  case "$(uname -m)" in
    x86_64|amd64) echo linux/amd64 ;;
    aarch64|arm64) echo linux/arm64 ;;
    *) die "unsupported arch $(uname -m)" ;;
  esac
}

# build_and_import <image:tag> <context-dir>
build_and_import() {
  local image="$1" ctx="$2" tar node
  require_cmd docker
  docker build --quiet --platform "$(host_platform)" --build-arg "NGINX_TAG=${NGINX_TAG}" -t "$image" "$ctx" >/dev/null
  tar="$(mktemp --suffix=.tar)"
  docker save "$image" -o "$tar"
  for node in $(k3d_nodes); do
    docker cp "$tar" "$node:/tmp/lz-image.tar"
    docker exec "$node" ctr -n k8s.io images import /tmp/lz-image.tar >/dev/null
    docker exec "$node" rm -f /tmp/lz-image.tar
  done
  rm -f "$tar"
  log_ok "$image imported into $(k3d_nodes | wc -l) node(s)"
}
