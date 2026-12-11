#!/usr/bin/env bash
# PHASE: Start compose services (DNS, Gitea, OpenBao, FreeIPA)
#
# Same code path the systemd unit uses on every boot (lz_start): decrypt the
# runtime secrets into tmpfs, render configs, `docker compose up`.
source "$(dirname "$0")/../lib/runtime.sh"
lz_start
