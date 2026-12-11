---
name: netpol-test
description: Test connectivity from a namespace to platform services. Use when verifying NetworkPolicy rules.
allowed-tools: Bash(kubectl *)
---

# Network policy test

Source namespace: `$ARGUMENTS`.

```bash
kubectl run netpol-test --rm -i --restart=Never -n "$ARGUMENTS" --image=docker.io/library/busybox:stable -- sh -c '
  for t in argocd-server.argocd:80 keycloak-keycloakx-http.keycloak:80 grafana.monitoring:80 keycloak-postgres.keycloak:5432; do
    if nc -z -w 3 ${t%:*}.svc.cluster.local ${t#*:}; then echo "OK      $t"; else echo "BLOCKED $t"; fi
  done
  nslookup bao.lz.internal >/dev/null && echo "DNS     bao.lz.internal ok"'
```

Expected: platform namespaces are default-deny ingress; only same-namespace, Traefik,
monitoring and API-server webhook traffic is allowed (see `manifests/local-ingress/`).
