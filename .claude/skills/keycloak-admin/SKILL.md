---
name: keycloak-admin
description: Call the Keycloak Admin REST API (read-mostly). Use for inspecting realms, clients, federated users.
allowed-tools: Bash(curl *) Bash(./lz *) Read
---

# Keycloak Admin API call

Arguments: `<METHOD> <endpoint>`, e.g. `GET /admin/realms/lz/users?username=lzadmin`.

```bash
source scripts/lib/creds.sh
KC="https://keycloak.${LZ_DOMAIN}"; R=(--cacert "$LZ_STATE_DIR/ca.crt" --resolve "keycloak.${LZ_DOMAIN}:443:127.0.0.1")
TOKEN=$(curl -fsS "${R[@]}" "$KC/realms/master/protocol/openid-connect/token" \
  -K <(printf 'data = "grant_type=password&client_id=admin-cli&username=admin&password=%s"\n' "$(secret_get .keycloak.admin_password)") \
  | yq -p json '.access_token')
curl -fsS "${R[@]}" -X <METHOD> -H "Authorization: Bearer $TOKEN" "$KC<endpoint>"
```

The realm is code (`gitops-repo/manifests/keycloak-config/realm.yaml`): make lasting changes there,
not through the API. Users and groups belong to FreeIPA (the LDAP provider is read-only).
