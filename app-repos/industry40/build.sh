#!/usr/bin/env bash
# Build the industry40 image (single-arch) and import it into every k3d node.
# Called by phase 12 (scripts/phases/12-images.sh); index.html is rendered
# first so links point at this landing zone's domain.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LZ_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../../scripts/lib/images.sh
source "$LZ_ROOT/scripts/lib/images.sh"

CTX="$(mktemp -d)"; trap 'rm -rf "$CTX"' EXIT
cp "$HERE/Dockerfile" "$CTX/"
render_template "$HERE/index.html" "$CTX/index.html"
build_and_import industry40:dev "$CTX"
