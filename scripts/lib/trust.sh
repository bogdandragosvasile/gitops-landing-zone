#!/usr/bin/env bash
# ============================================================================
# Host trust for the landing-zone CAs, so every https://*.lz.internal page and
# CLI call verifies without warnings or --insecure:
#   * gitops-lz-ca          — issues OpenBao's cert and (via cert-manager lz-ca)
#                             every Ingress certificate
#   * gitops-lz-freeipa-ca  — FreeIPA's own CA (https://ipa.lz.internal, LDAPS)
#
# Targets: the OS trust store (Debian/Ubuntu, Fedora/RHEL, Arch, openSUSE),
# Firefox / Firefox ESR (enterprise policy, merged into an existing
# policies.json) and Chrome/Chromium (per-user NSS database via certutil).
# Only PUBLIC certificates are handled here.
# ============================================================================
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

LZ_TRUST_DIR="$LZ_STATE_DIR/trust"
LZ_TRUST_NAMES=(gitops-lz-ca gitops-lz-freeipa-ca)

_trust_sudo() { if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi; }
# The trust-store tools live in /usr/sbin, which isn't on a normal user's PATH
# (they run under sudo, whose secure_path has it).
_trust_have() { PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin" command -v "$1" >/dev/null; }

# Collect the CA files into $LZ_TRUST_DIR. The FreeIPA CA is only available
# once FreeIPA is installed; it is skipped (with a note) before that.
_trust_collect() {
  install -d -m 0755 "$LZ_TRUST_DIR"
  [[ -s "$LZ_STATE_DIR/ca.crt" ]] || die "No landing-zone CA at $LZ_STATE_DIR/ca.crt — run ./lz start first."
  cp "$LZ_STATE_DIR/ca.crt" "$LZ_TRUST_DIR/gitops-lz-ca.crt"
  if docker exec freeipa test -s /etc/ipa/ca.crt >/dev/null 2>&1; then
    docker exec freeipa cat /etc/ipa/ca.crt > "$LZ_TRUST_DIR/gitops-lz-freeipa-ca.crt"
  else
    rm -f "$LZ_TRUST_DIR/gitops-lz-freeipa-ca.crt"
    log_info "FreeIPA CA not available yet — trusting the landing-zone CA only"
  fi
}

# --- OS trust store --------------------------------------------------------------
# Prints "<anchor-dir> <update-command>" for this distro, or nothing.
_trust_os_layout() {
  if _trust_have update-ca-certificates && [[ -d /usr/local/share/ca-certificates ]]; then
    echo "/usr/local/share/ca-certificates update-ca-certificates"      # Debian, Ubuntu, Alpine
  elif _trust_have update-ca-trust && [[ -d /etc/pki/ca-trust/source/anchors ]]; then
    echo "/etc/pki/ca-trust/source/anchors update-ca-trust"            # Fedora, RHEL, Alma
  elif _trust_have update-ca-trust && [[ -d /etc/ca-certificates/trust-source/anchors ]]; then
    echo "/etc/ca-certificates/trust-source/anchors update-ca-trust"   # Arch
  elif _trust_have update-ca-certificates && [[ -d /etc/pki/trust/anchors ]]; then
    echo "/etc/pki/trust/anchors update-ca-certificates"               # openSUSE
  fi
}

_trust_os() {  # _trust_os install|remove
  local layout dir cmd n changed=0
  layout="$(_trust_os_layout)"
  if [[ -z "$layout" ]]; then
    log_warn "Unknown OS trust store layout — add $LZ_TRUST_DIR/*.crt to it manually"
    return 0
  fi
  read -r dir cmd <<<"$layout"
  for n in "${LZ_TRUST_NAMES[@]}"; do
    if [[ "$1" == install && -s "$LZ_TRUST_DIR/$n.crt" ]]; then
      if ! cmp -s "$LZ_TRUST_DIR/$n.crt" "$dir/$n.crt" 2>/dev/null; then
        _trust_sudo install -m 0644 "$LZ_TRUST_DIR/$n.crt" "$dir/$n.crt"; changed=1
      fi
    elif [[ "$1" == remove && -e "$dir/$n.crt" ]]; then
      _trust_sudo rm -f "$dir/$n.crt"; changed=1
    fi
  done
  if (( changed )); then
    _trust_sudo "$cmd" >/dev/null 2>&1 || log_warn "$cmd failed"
  fi
  log_ok "OS trust store: ${1%e}ed ($dir)"
}

# --- Firefox (enterprise policy) -------------------------------------------------
# Firefox keeps its own store. /etc/firefox/policies is read by the distro and
# snap packages; Firefox ESR reads /etc/firefox-esr/policies. The CA files are
# copied next to policies.json so even the snap can read them.
_trust_firefox() {  # _trust_firefox install|remove
  local d bin
  for d in firefox firefox-esr; do
    bin="$d"
    command -v "$bin" >/dev/null || [[ -d "/etc/$d/policies" ]] || continue
    local pdir="/etc/$d/policies"
    _trust_sudo install -d -m 0755 "$pdir"
    local n paths=()
    for n in "${LZ_TRUST_NAMES[@]}"; do
      if [[ "$1" == install && -s "$LZ_TRUST_DIR/$n.crt" ]]; then
        _trust_sudo install -m 0644 "$LZ_TRUST_DIR/$n.crt" "$pdir/$n.crt"
        paths+=("$pdir/$n.crt")
      else
        _trust_sudo rm -f "$pdir/$n.crt"
      fi
    done
    # Merge into (never overwrite) an existing policies.json.
    # shellcheck disable=SC2016  # python source
    _trust_sudo python3 - "$pdir/policies.json" "$1" "$pdir" "${paths[@]}" <<'PY'
import json, os, sys
f, mode, pdir, *paths = sys.argv[1:]
doc = json.load(open(f)) if os.path.exists(f) else {}
pol = doc.setdefault("policies", {})
certs = pol.setdefault("Certificates", {})
# Drop every landing-zone entry (also ones from older installs elsewhere).
keep = [p for p in certs.get("Install", []) if not (os.path.basename(p).startswith("gitops-lz") and p.endswith(".crt"))]
certs["Install"] = keep + (paths if mode == "install" else [])
if not certs["Install"]:
    certs.pop("Install")
if not certs:
    pol.pop("Certificates")
tmp = f + ".lz-new"
with open(tmp, "w") as out:
    json.dump(doc, out, indent=2)
    out.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, f)
PY
    log_ok "Firefox ($d): ${1%e}ed via $pdir/policies.json (restart Firefox)"
  done
}

# --- Chrome / Chromium (per-user NSS database) -----------------------------------
_trust_nss() {  # _trust_nss install|remove
  local db="sql:$HOME/.pki/nssdb" n browser=""
  for n in google-chrome google-chrome-stable chromium chromium-browser brave-browser microsoft-edge; do
    command -v "$n" >/dev/null && { browser="$n"; break; }
  done
  [[ -n "$browser" || -d "$HOME/.pki/nssdb" ]] || return 0
  if ! command -v certutil >/dev/null; then
    log_warn "Chromium-based browser found but no certutil — install libnss3-tools (Debian/Ubuntu) or nss-tools (Fedora), then ./lz trust"
    return 0
  fi
  if [[ ! -f "$HOME/.pki/nssdb/cert9.db" ]]; then
    install -d -m 0700 "$HOME/.pki/nssdb"
    certutil -d "$db" -N --empty-password
  fi
  for n in "${LZ_TRUST_NAMES[@]}"; do
    certutil -d "$db" -D -n "$n" >/dev/null 2>&1 || true
    if [[ "$1" == install && -s "$LZ_TRUST_DIR/$n.crt" ]]; then
      certutil -d "$db" -A -t "C,," -n "$n" -i "$LZ_TRUST_DIR/$n.crt"
    fi
  done
  log_ok "Chrome/Chromium NSS: ${1%e}ed (~/.pki/nssdb${browser:+, $browser})"
}

# lz_trust install|remove — idempotent.
lz_trust() {
  local mode="${1:-install}"
  [[ "$mode" == install || "$mode" == remove ]] || die "usage: ./lz trust [--remove]"
  if [[ $EUID -ne 0 ]] && ! sudo -n true 2>/dev/null && [[ ! -t 0 ]]; then
    log_warn "Trusting the CAs needs sudo, and there is no terminal to ask for the password."
    log_warn "Run it yourself: ./lz trust"
    return 0
  fi
  if [[ "$mode" == install ]]; then _trust_collect; fi
  _trust_os "$mode"
  _trust_firefox "$mode"
  _trust_nss "$mode"
}
