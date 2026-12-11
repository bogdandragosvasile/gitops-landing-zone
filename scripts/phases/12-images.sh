#!/usr/bin/env bash
# PHASE: Build + import local images (portal, app-repos/*/build.sh)
#
# Single-arch builds, `docker save` → `ctr import` on every node: k3d's own
# importer chokes on multi-arch manifests, and imagePullPolicy: Never keeps
# everything offline.
source "$(dirname "$0")/../lib/images.sh"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
cp -R "$LZ_ROOT/gitops-repo/manifests/portal/src" "$WORK/portal"
for f in "$WORK/portal"/*.html "$WORK/portal/Dockerfile"; do
  render_template "$f" "$f.tmp" && mv "$f.tmp" "$f"
done
python3 "$LZ_ROOT/scripts/lib/md2html.py" "$LZ_ROOT/docs/MANUAL.md" > "$WORK/portal/manual.html"
build_and_import landing-portal:latest "$WORK/portal"
kubectl -n portal rollout restart deploy/portal >/dev/null 2>&1 || true

for d in "$LZ_ROOT"/app-repos/*/; do
  [[ -x "$d/build.sh" ]] || continue
  log_info "app-repos/$(basename "$d")/build.sh"
  ( cd "$d" && ./build.sh )
done
