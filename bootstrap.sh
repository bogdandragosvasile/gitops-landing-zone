#!/usr/bin/env bash
# Kept for muscle memory — everything lives in ./lz now.
exec "$(dirname "$(readlink -f "$0")")/lz" bootstrap "$@"
