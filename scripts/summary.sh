#!/usr/bin/env bash
# Printed at the end of `./lz bootstrap`. No secrets are printed.
source "$(dirname "$0")/lib/common.sh"
d="$LZ_DOMAIN"
cat <<EOF

==============================================================
  GitOps Landing Zone is up            (domain: ${d})
==============================================================
  Portal       http://portal.${d}
  ArgoCD       http://argocd.${d}             SSO (Keycloak)
  Gitea        http://gitea.${d}:${GITEA_HTTP_PORT}        SSO (Keycloak)
  Grafana      http://grafana.${d}            SSO (Keycloak)
  Keycloak     http://keycloak.${d}           realm: ${KEYCLOAK_REALM}
  OpenBao      https://bao.${d}:${OPENBAO_PORT}       SSO (method: OIDC)
  FreeIPA      https://ipa.${d}               users & groups
  Prometheus   http://prometheus.${d}

  Sign in everywhere as FreeIPA user 'lzadmin' (group ${LZ_ADMIN_GROUP}):
      ./lz secrets view .users.lzadmin_password
  Developer account 'dev' (group ${LZ_DEV_GROUP}):
      ./lz secrets view .users.dev_password

  Trust the landing-zone CA for OpenBao's HTTPS (optional):
      sudo cp ${LZ_STATE_DIR}/ca.crt /usr/local/share/ca-certificates/${LZ_NAME}.crt
      sudo update-ca-certificates

  Lifecycle:   ./lz status | ./lz stop | ./lz start
  On boot:     systemd unit '${LZ_NAME}' (./lz service status)
  Back up the master key OFFLINE if you have not:  ./lz secrets export-key
==============================================================
EOF
