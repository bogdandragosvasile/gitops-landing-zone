# Members of the FreeIPA group ${LZ_ADMIN_GROUP} (via Keycloak OIDC).
path "*" {
  capabilities = ["create", "read", "update", "patch", "delete", "list", "sudo"]
}
