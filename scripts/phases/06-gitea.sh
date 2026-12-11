#!/usr/bin/env bash
# PHASE: Gitea — admin, organisation, gitops repo, read-only token for ArgoCD
source "$(dirname "$0")/../lib/bao.sh"

GITEA_LOCAL="http://127.0.0.1:${GITEA_HTTP_PORT}"
wait_until 180 "Gitea API" http_ok "$GITEA_LOCAL/api/healthz"

ADMIN_PW="$(secret_get .gitea.admin_password)"

# --- Admin user (password always synced from SOPS → rotation = edit + rerun) ---
admins="$(docker exec --user git gitea gitea admin user list --admin 2>/dev/null | awk 'NR>1 {print $2}')"
if grep -qx "$GITEA_ADMIN_USER" <<<"$admins"; then
  docker exec --user git gitea gitea admin user change-password \
    --username "$GITEA_ADMIN_USER" --password "$ADMIN_PW" --must-change-password=false >/dev/null
  log_ok "admin $GITEA_ADMIN_USER exists (password synced)"
else
  docker exec --user git gitea gitea admin user create --admin \
    --username "$GITEA_ADMIN_USER" --password "$ADMIN_PW" \
    --email "$GITEA_ADMIN_EMAIL" --must-change-password=false >/dev/null
  log_ok "admin $GITEA_ADMIN_USER created"
fi

# gitea_api <METHOD> <path> [json] — credentials go through a curl config on
# a pipe (-K), never through argv.
gitea_api() {
  local m="$1" p="$2" d="${3:-}"
  local args=(-fsS -X "$m" -H 'Content-Type: application/json' "$GITEA_LOCAL/api/v1$p")
  [[ -n "$d" ]] && args+=(--data-binary "$d")
  curl -K <(printf 'user = "%s:%s"\n' "$GITEA_ADMIN_USER" "$ADMIN_PW") "${args[@]}"
}

if gitea_api GET "/orgs/$GITEA_ORG" >/dev/null 2>&1; then
  log_ok "org $GITEA_ORG exists"
else
  gitea_api POST /orgs "{\"username\":\"$GITEA_ORG\",\"visibility\":\"private\"}" >/dev/null
  log_ok "org $GITEA_ORG created (private)"
fi

if gitea_api GET "/repos/$GITEA_ORG/$GITEA_REPO" >/dev/null 2>&1; then
  log_ok "repo $GITEA_ORG/$GITEA_REPO exists"
else
  gitea_api POST "/orgs/$GITEA_ORG/repos" "{\"name\":\"$GITEA_REPO\",\"private\":true,\"auto_init\":false,\"default_branch\":\"main\"}" >/dev/null
  log_ok "repo $GITEA_ORG/$GITEA_REPO created"
fi

# --- Read-only token for ArgoCD (runtime secret → OpenBao only) -----------------
if bao_kv_has gitea argocd_token; then
  log_ok "ArgoCD read token already in OpenBao"
else
  tok="$(gitea_api POST "/users/$GITEA_ADMIN_USER/tokens" \
        "{\"name\":\"argocd-read-$(date -u +%Y%m%d%H%M%S)\",\"scopes\":[\"read:repository\",\"read:organization\"]}" \
        | yq -p json '.sha1')"
  [[ -n "$tok" && "$tok" != null ]] || die "Could not create the ArgoCD token"
  printf '%s' "$tok" | bao_kv_set_field gitea argocd_token
  unset tok
  log_ok "ArgoCD read-only token created → OpenBao"
fi
unset ADMIN_PW
