#!/usr/bin/env bash
# ./lz restore <backups/lz-backup-*.tar.age> — restores what backup.sh saved.
# Decrypts with the systemd-creds master key; plaintext only touches tmpfs.
source "$(dirname "$0")/lib/bao.sh"
require_cmd age

ARCHIVE="${1:-}"; [[ -f "$ARCHIVE" ]] || die "Usage: ./lz restore <backup.tar.age>"
ensure_runtime_dir
WORK="$(mktemp -d -p "$LZ_RUNTIME_DIR")"; trap 'rm -rf "$WORK"' EXIT
lz_load_identity
age -d -i <(printf '%s\n' "$_LZ_AGE_IDENTITY") "$ARCHIVE" | tar -C "$WORK" -xf -
log_ok "Decrypted $(find "$WORK" -mindepth 1 -maxdepth 1 | wc -l) item(s)"

read -r -p "Overwrite OpenBao, Gitea, FreeIPA and Keycloak data? Type 'restore': " ack
[[ "$ack" == restore ]] || die "Aborted."

if [[ -f "$WORK/openbao.snap" ]]; then
  docker cp "$WORK/openbao.snap" openbao:/tmp/lz.snap
  bao operator raft snapshot restore -force /tmp/lz.snap
  docker exec openbao rm -f /tmp/lz.snap
  log_ok "OpenBao restored"
fi
if [[ -f "$WORK/freeipa-data.tgz" ]]; then
  docker stop -t 120 freeipa >/dev/null
  docker run --rm --volumes-from freeipa -v "$WORK:/backup:ro" docker.io/library/alpine:3.25 \
    sh -c 'find /data -mindepth 1 -delete && tar -C /data -xzf /backup/freeipa-data.tgz'
  docker start freeipa >/dev/null
  log_ok "FreeIPA restored"
fi
if [[ -f "$WORK/gitea-dump.tar.gz" ]]; then
  log_warn "Gitea: restore from gitea-dump.tar.gz is manual — see https://docs.gitea.com/administration/backup-and-restore"
  cp "$WORK/gitea-dump.tar.gz" "$LZ_RUNTIME_DIR/"
  log_info "  copied to $LZ_RUNTIME_DIR/gitea-dump.tar.gz (tmpfs)"
fi
if [[ -f "$WORK/keycloak.sql" ]]; then
  kubectl -n keycloak exec -i keycloak-postgres-0 -- sh -c 'psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < "$WORK/keycloak.sql"
  kubectl -n keycloak rollout restart statefulset/keycloak-keycloakx >/dev/null
  log_ok "Keycloak database restored"
fi
