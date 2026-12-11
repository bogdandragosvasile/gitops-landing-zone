# Add your own application

The landing zone is a base platform. Applications are Argo CD `Application`s
that point at their own repositories in the local Gitea.

## 1. Repository

Create `platform/my-app` in Gitea (UI with SSO, or the `/gitea-api` skill). Argo CD
can already read it, because a single credential template covers every repo
under the org.

```
my-app/
├── Dockerfile
└── manifests/
    ├── deployment.yaml      # image: my-app:dev, imagePullPolicy: Never
    ├── service.yaml
    ├── ingress.yaml         # host: my-app.lz.internal, ingressClassName: traefik
    └── externalsecret.yaml  # optional — see step 3
```

## 2. Register the Application

```bash
cp gitops-repo/apps-examples/my-app.yaml.example gitops-repo/apps/my-app.yaml
# edit name / repo / namespace, then re-render + push:
./lz bootstrap --only 10
```

The root app-of-apps creates the Application within seconds (Gitea → Argo CD
webhook). The `dev` AppProject allows workloads, Ingresses, ExternalSecrets,
Certificates and ServiceMonitors.

## 3. Secrets

Never commit a `kind: Secret`. Put values in OpenBao under `secret/apps/my-app`.
Use the UI (`https://bao.lz.internal:8200`, method **OIDC**, as a member of
`lz-developers`) or:

```bash
./lz bao kv put -mount=secret apps/my-app API_KEY=-     # value on stdin
```

Then add `manifests/externalsecret.yaml` (template:
`gitops-repo/apps-examples/my-app-externalsecret.yaml.example`). ESO creates the
Secret `my-app` with every key under `apps/my-app`.

## 4. Image

```bash
source scripts/lib/images.sh
build_and_import my-app:dev ./my-app
```

## 5. Hostname

* **In-cluster**: any `*.lz.internal` name resolves to the ingress, so there's
  nothing to do.
* **Host**: add `my-app` to `INGRESS_HOSTS` in `config/lz.conf`, then `./lz hosts`.

## 6. Single sign-on (optional)

1. Add the client secret to SOPS (`./lz secrets edit`, e.g. `oidc.my-app`), add
   `my-app` to the OIDC seeding loop in `scripts/phases/04-openbao.sh`, then
   `./lz secrets sync`.
2. Add a client to `gitops-repo/manifests/keycloak-config/realm.yaml`:
   `secret: $(env:OIDC_MYAPP_SECRET)`, redirect URIs, `groups` in `defaultClientScopes`.
3. Add `OIDC_MYAPP_SECRET` to `manifests/keycloak-config/externalsecret.yaml`.
4. Authorise with the `groups` claim (`lz-admins`, `lz-developers`, or a new
   FreeIPA group).

## 7. TLS (required)

Every Ingress serves HTTPS with a certificate from `lz-ca`, and
`tests/validate-manifests.sh` fails if one doesn't:

```yaml
metadata:
  annotations:
    cert-manager.io/cluster-issuer: lz-ca
    traefik.ingress.kubernetes.io/router.entrypoints: web,websecure
    traefik.ingress.kubernetes.io/router.middlewares: kube-system-lz-https-redirect@kubernetescrd
spec:
  tls:
    - hosts:
        - my-app.lz.internal
      secretName: my-app-tls
```

The install host already trusts the CA (`./lz trust`). If an app really must
stay on HTTP, opt out explicitly with
`gitops-lz/plain-http: "<reason>"` (see Headscale).

## 8. A domain agent (optional)

For larger apps managed by the Claude Code federation, add
`.claude/agents/my-app.md` following `platform-infra.md`.
