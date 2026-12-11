#!/usr/bin/env bash
# Read-only host preflight. Exit code = number of failed checks.
source "$(dirname "$0")/lib/creds.sh"

fails=0
# check <description> <command...>   — hard requirement
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then log_ok "$d"; else log_error "$d"; fails=$((fails + 1)); fi; }
# advise <description> <command...>  — recommendation only
advise() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then log_ok "$d"; else log_warn "$d — not satisfied"; fi; }

check  "Linux"                          test "$(uname -s)" = Linux
check  "systemd is PID 1"               test -d /run/systemd/system
check  "systemd-creds available"        command -v systemd-creds
log_info "systemd $(systemd_major_version); credential scope: $(lz_cred_scope) → $(lz_cred_path)"
advise "master key credential present (./lz init)" lz_cred_exists
advise "TPM2 present (else bound to the host key /var/lib/systemd/credential.secret)" test -e /dev/tpmrm0
check  "cgroup v2"                      test -f /sys/fs/cgroup/cgroup.controllers
check  "docker reachable"               docker info
check  "docker compose v2"              docker compose version

# shellcheck disable=SC2329  # invoked through advise
port_ok() {  # free, or already published by one of our containers
  [[ -z "$(ss -ltnH "( sport = :$1 )" 2>/dev/null)" ]] || grep -q ":$1->" <<<"$(docker ps --format '{{.Ports}}')"
}
for p in 80 443 "$GITEA_HTTP_PORT" "$GITEA_SSH_PORT" "$OPENBAO_PORT" 6443; do
  advise "port $p free or used by the landing zone" port_ok "$p"
done
for t in k3d kubectl helm sops age yq argocd; do
  advise "$t installed (phase 00 installs it)" command -v "$t"
done
advise "/etc/hosts block present (./lz hosts)" grep -q "^# ${LZ_NAME} begin" /etc/hosts
exit "$fails"
