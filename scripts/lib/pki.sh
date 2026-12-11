#!/usr/bin/env bash
# shellcheck shell=bash
# ============================================================================
# pki.sh — the landing-zone CA and the OpenBao listener certificate.
#
# Keys only ever exist in shell variables and inside SOPS. openssl reads them
# through process substitution (/dev/fd pipes), never from a file on disk.
# ============================================================================

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# pki_new_ca — prints "<key-pem>\n<cert-pem>" (key first). EC P-256, 10 years.
pki_new_ca() {
  local key crt
  key="$(openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 2>/dev/null)"
  crt="$(openssl req -x509 -new -sha256 -days 3650 \
          -key <(printf '%s\n' "$key") \
          -subj "/O=${LZ_NAME}/CN=${LZ_NAME} root CA" \
          -addext "basicConstraints=critical,CA:TRUE,pathlen:1" \
          -addext "keyUsage=critical,keyCertSign,cRLSign" \
          -addext "subjectKeyIdentifier=hash" 2>/dev/null)"
  printf '%s\n%s\n' "$key" "$crt"
}

# pki_issue_openbao <ca-key-pem> <ca-crt-pem> — prints "<key-pem>\n<cert-pem>".
# 397 days (browser max). `lz start` re-issues it when < 30 days remain.
pki_issue_openbao() {
  local ca_key="$1" ca_crt="$2" key csr crt
  key="$(openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 2>/dev/null)"
  csr="$(openssl req -new -sha256 -key <(printf '%s\n' "$key") \
          -subj "/O=${LZ_NAME}/CN=$(fqdn bao)" 2>/dev/null)"
  crt="$(openssl x509 -req -sha256 -days 397 \
          -in <(printf '%s\n' "$csr") \
          -CA <(printf '%s\n' "$ca_crt") -CAkey <(printf '%s\n' "$ca_key") \
          -set_serial "0x$(openssl rand -hex 16)" \
          -extfile <(cat <<EOF
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:$(fqdn bao),DNS:openbao,DNS:localhost,IP:127.0.0.1,IP:${IP_OPENBAO}
EOF
) 2>/dev/null)"
  printf '%s\n%s\n' "$key" "$crt"
}

# Split helpers for the "<key>\n<cert>" bundles above.
pki_bundle_key() { awk '/-----BEGIN PRIVATE KEY-----/,/-----END PRIVATE KEY-----/'; }
pki_bundle_crt() { awk '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/'; }

# pki_expires_within <pem-cert> <seconds> — true if the cert expires soon.
pki_expires_within() {
  ! openssl x509 -noout -checkend "$2" -in <(printf '%s\n' "$1") >/dev/null 2>&1
}
