---
name: docker-build-import
description: Build a single-arch image and import it into every k3d node (offline, imagePullPolicy Never). Use when building application images.
allowed-tools: Bash(docker *) Bash(bash *)
---

# Docker build + k3d import

Arguments: `<image:tag> <context-dir>`

```bash
source scripts/lib/images.sh
build_and_import <image:tag> <context-dir>
```

`build_and_import` builds for the host platform (`linux/amd64` or `linux/arm64`), `docker save`s
the image and `ctr -n k8s.io images import`s it on every server/agent node — k3d's own importer
fails on multi-arch manifests. Use `imagePullPolicy: Never` in the Deployment.
