#!/usr/bin/env bash
# PHASE: Render gitops-repo + app-repos, canary-scan for secrets, push to Gitea
#
# Templates only ever receive non-secret variables (LZ_TEMPLATE_VARS). As a
# second line of defence every decrypted SOPS value is used as a canary: if
# any of them shows up in the rendered tree, nothing is pushed.
source "$(dirname "$0")/../lib/bao.sh"
require_cmd git

GITEA_LOCAL="http://127.0.0.1:${GITEA_HTTP_PORT}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

render_tree() {  # render_tree <src-dir> <dst-dir>
  local src="$1" dst="$2" f rel
  mkdir -p "$dst"
  ( cd "$src" && tar cf - . ) | ( cd "$dst" && tar xf - )
  while IFS= read -r -d '' f; do
    # shellcheck disable=SC2016  # literal "${" — only files with placeholders
    grep -q '\${' "$f" 2>/dev/null || continue
    render_template "$f" "$f.lz-tmp" && mv "$f.lz-tmp" "$f"
  done < <(find "$dst" -type f \( -name '*.yaml' -o -name '*.yml' -o -name '*.json' -o -name '*.html' -o -name '*.conf' -o -name '*.md' -o -name 'Dockerfile' \) -print0)
}

ADMIN_PW="$(secret_get .gitea.admin_password)"
gitea_api() {
  local m="$1" p="$2" d="${3:-}"
  local args=(-fsS -X "$m" -H 'Content-Type: application/json' "$GITEA_LOCAL/api/v1$p")
  [[ -n "$d" ]] && args+=(--data-binary "$d")
  curl -K <(printf 'user = "%s:%s"\n' "$GITEA_ADMIN_USER" "$ADMIN_PW") "${args[@]}"
}

# push_repo <dir> <repo-name> — force-push <dir> as the single commit on main.
ASKPASS="$WORK/askpass.sh"
# shellcheck disable=SC2016  # $LZ_GIT_PASSWORD expands when git runs the helper
printf '#!/bin/sh\nprintf "%%s" "$LZ_GIT_PASSWORD"\n' > "$ASKPASS"; chmod 0700 "$ASKPASS"
push_repo() {
  local dir="$1" name="$2"
  gitea_api GET "/repos/$GITEA_ORG/$name" >/dev/null 2>&1 \
    || gitea_api POST "/orgs/$GITEA_ORG/repos" "{\"name\":\"$name\",\"private\":true,\"default_branch\":\"main\"}" >/dev/null
  (
    cd "$dir"
    git init -q -b main
    git add -A
    git -c user.name="lz bootstrap" -c user.email="bootstrap@${LZ_DOMAIN}" \
        -c commit.gpgsign=false commit -q -m "Rendered by lz — $(date -u +%FT%TZ)" >/dev/null
    LZ_GIT_PASSWORD="$ADMIN_PW" GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0 \
      git -c credential.helper= push -q --force \
        "http://${GITEA_ADMIN_USER}@127.0.0.1:${GITEA_HTTP_PORT}/${GITEA_ORG}/${name}.git" main
  )
  log_ok "pushed $GITEA_ORG/$name"
}

ensure_webhook() {  # ensure_webhook <repo-name>
  local url="https://argocd.${LZ_DOMAIN}/api/webhook" hooks id
  hooks="$(gitea_api GET "/repos/$GITEA_ORG/$1/hooks")"
  # Drop Argo CD hooks pointing anywhere else (e.g. the pre-HTTPS http:// URL).
  for id in $(yq -p json -r ".[] | select(.config.url | test(\"/api/webhook\$\")) | select(.config.url != \"$url\") | .id" <<<"$hooks"); do
    gitea_api DELETE "/repos/$GITEA_ORG/$1/hooks/$id" >/dev/null && log_ok "removed stale webhook #$id on $GITEA_ORG/$1"
  done
  if grep -qF "$url" <<<"$hooks"; then return 0; fi
  gitea_api POST "/repos/$GITEA_ORG/$1/hooks" \
    "{\"type\":\"gitea\",\"config\":{\"url\":\"$url\",\"content_type\":\"json\"},\"events\":[\"push\"],\"active\":true}" >/dev/null
  log_ok "webhook $GITEA_ORG/$1 → ArgoCD"
}

# --- gitops-infra ---------------------------------------------------------------
render_tree "$LZ_ROOT/gitops-repo" "$WORK/gitops-infra"
# The portal manual is generated from docs/MANUAL.md (single source).
python3 "$LZ_ROOT/scripts/lib/md2html.py" "$LZ_ROOT/docs/MANUAL.md" \
  > "$WORK/gitops-infra/manifests/portal/src/manual.html"

# --- app repos --------------------------------------------------------------------
for d in "$LZ_ROOT"/app-repos/*/; do
  render_tree "$d" "$WORK/apps/$(basename "$d")"
done

canary_scan "$WORK"

push_repo "$WORK/gitops-infra" "$GITEA_REPO"
ensure_webhook "$GITEA_REPO"
for d in "$WORK"/apps/*/; do
  name="$(basename "$d")"
  push_repo "$d" "$name"
  ensure_webhook "$name"
done
unset ADMIN_PW

# Don't wait for webhooks or the 3-minute poll: ask Argo CD to re-read Git now.
if kubectl -n argocd get applications >/dev/null 2>&1; then
  kubectl -n argocd annotate applications --all argocd.argoproj.io/refresh=normal --overwrite >/dev/null \
    && log_ok "Argo CD refresh requested for all applications"
fi
