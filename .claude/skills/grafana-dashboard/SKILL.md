---
name: grafana-dashboard
description: Add a Grafana dashboard the GitOps way (ConfigMap picked up by the sidecar). Use when managing monitoring dashboards.
allowed-tools: Read Write
---

# Grafana dashboard

Dashboards are code. Add a ConfigMap to `gitops-repo/manifests/monitoring/resources/`:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: grafana-dashboard-<name>
  namespace: monitoring
  labels:
    grafana_dashboard: "1"
data:
  <name>.json: |
    { ...dashboard JSON... }
```

Push gitops-infra; the Grafana sidecar loads it. Humans sign in to Grafana with SSO —
there is no shared admin password to use for API uploads.
