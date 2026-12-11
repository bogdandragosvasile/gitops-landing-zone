# Members of ${LZ_DEV_GROUP}: manage application secrets under apps/,
# read nothing of the platform itself.
path "${OPENBAO_KV_MOUNT}/data/apps/*"     { capabilities = ["create", "read", "update", "patch", "delete", "list"] }
path "${OPENBAO_KV_MOUNT}/metadata/apps/*" { capabilities = ["read", "list", "delete"] }
path "${OPENBAO_KV_MOUNT}/metadata/"       { capabilities = ["list"] }
