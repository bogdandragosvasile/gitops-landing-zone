#!/usr/bin/env bash
# ./lz backup — consistent, age-encrypted backup of all stateful data.
#
# Contents: OpenBao raft snapshot, Gitea dump, FreeIPA /data, Keycloak DB.
# The archive is encrypted to config/age-recipients.txt, so it is safe to
# copy off-host. SOPS files are in git already; the master key is NOT in
# the backup (keep your offline copy from `./lz secrets export-key`).
source "$(dirname "$0")/lib/bao.sh"
require_cmd age

TS="$(date -u +%Y%m%dT%H%M%SZ)"
OUT_DIR="$LZ_ROOT/backups"; install -d -m 0700 "$OUT_DIR"
ensure_runtime_dir
WORK="$(mktemp -d -p "$LZ_RUNTIME_DIR")"; trap 'rm -rf "$WORK"' EXIT   # tmpfs

log_info "OpenBao raft snapshot"
bao operator raft snapshot save /tmp/lz.snap >/dev/null
docker cp openbao:/tmp/lz.snap "$WORK/openbao.snap"; docker exec openbao rm -f /tmp/lz.snap

log_info "Gitea dump"
docker exec --user git gitea gitea dump --type tar.gz --file /tmp/gitea-dump.tar.gz >/dev/null
docker cp gitea:/tmp/gitea-dump.tar.gz "$WORK/"; docker exec gitea rm -f /tmp/gitea-dump.tar.gz

log_info "Keycloak database"
if kubectl -n keycloak get pod keycloak-postgres-0 >/dev/null 2>&1; then
  kubectl -n keycloak exec keycloak-postgres-0 -- sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' > "$WORK/keycloak.sql"
fi

log_info "FreeIPA /data (brief stop for consistency)"
docker stop -t 120 freeipa >/dev/null
docker run --rm --volumes-from freeipa -v "$WORK:/backup" docker.io/library/alpine:3.25 \
  tar -C /data -czf /backup/freeipa-data.tgz . 
docker start freeipa >/dev/null

# ── CUSTOM: add application dumps here (write into "$WORK") ──────────────────

tar -C "$WORK" -cf - . | age -R "$LZ_RECIPIENTS_FILE" -o "$OUT_DIR/lz-backup-$TS.tar.age"
log_ok "Backup: backups/lz-backup-$TS.tar.age ($(du -h "$OUT_DIR/lz-backup-$TS.tar.age" | cut -f1), age-encrypted)"
