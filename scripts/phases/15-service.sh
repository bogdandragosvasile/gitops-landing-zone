#!/usr/bin/env bash
# PHASE: systemd unit — start the landing zone autonomously on boot
source "$(dirname "$0")/../lib/common.sh"
exec "$LZ_ROOT/lz" service install
