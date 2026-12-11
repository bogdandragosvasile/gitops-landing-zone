# External Secrets Operator (kubernetes auth, role "external-secrets").
# Read-only: platform secrets + application secrets.
path "${OPENBAO_KV_MOUNT}/data/${OPENBAO_KV_PREFIX}/*"     { capabilities = ["read"] }
path "${OPENBAO_KV_MOUNT}/metadata/${OPENBAO_KV_PREFIX}/*" { capabilities = ["read", "list"] }
path "${OPENBAO_KV_MOUNT}/data/apps/*"                     { capabilities = ["read"] }
path "${OPENBAO_KV_MOUNT}/metadata/apps/*"                 { capabilities = ["read", "list"] }
