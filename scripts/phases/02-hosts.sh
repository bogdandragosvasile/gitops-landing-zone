#!/usr/bin/env bash
# PHASE: /etc/hosts entries for *.${LZ_DOMAIN} (sudo, idempotent)
source "$(dirname "$0")/../lib/common.sh"
exec "$LZ_ROOT/lz" hosts
