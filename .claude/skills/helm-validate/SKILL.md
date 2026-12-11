---
name: helm-validate
description: Render every ArgoCD Application (helm template + plain dirs) and validate with kubeconform using strict CRD schemas. Use before pushing manifest changes.
allowed-tools: Bash(tests/*) Bash(helm *)
---

# Helm / manifest validation

Run `tests/validate-manifests.sh`. It renders templates (fails on unset variables), templates
each chart at its pinned version with our values, and runs kubeconform with strict schemas
generated from the charts' CRDs (ESO, cert-manager, MetalLB, Prometheus operator, ArgoCD).

For one chart: `helm template x <repo>/<chart> --version <v> -f <rendered-values>`.
