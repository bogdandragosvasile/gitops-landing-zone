#!/usr/bin/env bash
# PHASE: FreeIPA — install, groups, users, Keycloak bind account, CA → OpenBao + host trust
#
# First start runs ipa-server-install inside the container (10-20 min).
source "$(dirname "$0")/../lib/bao.sh"
# shellcheck source=scripts/lib/trust.sh
source "$(dirname "$0")/../lib/trust.sh"

IPA=freeipa
CC="FILE:/run/lz-admin.ccache"
LDAPI="ldapi://%2Frun%2Fslapd-${LZ_REALM//./-}.socket"

ipa_ready() { docker exec "$IPA" systemctl is-active --quiet ipa.service; }
log_info "FreeIPA's first start runs ipa-server-install — follow with: docker logs -f $IPA"
wait_until 2400 "FreeIPA server" ipa_ready

ipa()  { docker exec -i -e KRB5CCNAME="$CC" "$IPA" ipa "$@"; }
ldapmod() { docker exec -i "$IPA" ldapmodify -Q -Y EXTERNAL -H "$LDAPI"; }

secret_get .freeipa.admin_password | docker exec -i -e KRB5CCNAME="$CC" "$IPA" kinit admin >/dev/null \
  || die "kinit admin failed"
trap 'docker exec -e KRB5CCNAME="$CC" "$IPA" kdestroy >/dev/null 2>&1 || true' EXIT
log_ok "Kerberos ticket for admin"

# --- Groups -----------------------------------------------------------------------
for g in "$LZ_ADMIN_GROUP" "$LZ_DEV_GROUP"; do
  if ipa group-show "$g" >/dev/null 2>&1; then
    log_ok "group $g exists"
  else
    ipa group-add "$g" --desc="GitOps landing zone: $g" >/dev/null
    log_ok "group $g created"
  fi
done

# --- Managed-account password policy -------------------------------------------
# lzadmin/dev have passwords that live in SOPS + OpenBao, so they must not
# expire after IPA's default 90 days. IPA rejects an expiry beyond the
# applicable policy's max life, so these accounts get their own group with a
# long-lifetime policy; real users keep the global policy.
MANAGED_GROUP=lz-managed
MANAGED_MAXLIFE_DAYS=20000
if ! ipa group-show "$MANAGED_GROUP" >/dev/null 2>&1; then
  ipa group-add "$MANAGED_GROUP" --desc="Accounts whose passwords are managed in SOPS/OpenBao" >/dev/null
fi
if ! ipa pwpolicy-show "$MANAGED_GROUP" >/dev/null 2>&1; then
  ipa pwpolicy-add "$MANAGED_GROUP" --maxlife="$MANAGED_MAXLIFE_DAYS" --priority=10 >/dev/null
fi
log_ok "password policy for $MANAGED_GROUP (max life ${MANAGED_MAXLIFE_DAYS}d)"

# --- Users ------------------------------------------------------------------------
# ensure_user <uid> <first> <last> <password> <groups...>
ensure_user() {
  local uid="$1" first="$2" last="$3" pw="$4"; shift 4
  if ! ipa user-show "$uid" >/dev/null 2>&1; then
    printf '%s\n%s\n' "$pw" "$pw" | ipa user-add "$uid" --first="$first" --last="$last" \
      --email="$uid@${LZ_DOMAIN}" --password >/dev/null
    log_ok "user $uid created"
  fi
  # Passwords set by an admin are "expired" in IPA. Join the managed group
  # first, then push the expiry out to just inside that group's policy.
  ipa group-add-member "$MANAGED_GROUP" --users="$uid" >/dev/null 2>&1 || true
  local exp; exp="$(date -u -d "+$(( MANAGED_MAXLIFE_DAYS - 10 )) days" +%Y%m%d000000Z)"
  ldapmod >/dev/null <<EOF
dn: uid=$uid,cn=users,cn=accounts,${LZ_BASE_DN}
changetype: modify
replace: krbPasswordExpiration
krbPasswordExpiration: $exp
EOF
  local g
  for g in "$@"; do
    ipa group-add-member "$g" --users="$uid" >/dev/null 2>&1 || true
  done
}
ensure_user lzadmin Platform Admin "$(secret_get .users.lzadmin_password)" "$LZ_ADMIN_GROUP" "$LZ_DEV_GROUP"
ensure_user dev     Local    Developer "$(secret_get .users.dev_password)" "$LZ_DEV_GROUP"

# --- Keycloak LDAP bind account (system account, not a user) --------------------
BIND_DN="uid=keycloak,cn=sysaccounts,cn=etc,${LZ_BASE_DN}"
BIND_PW="$(secret_get .freeipa.keycloak_bind_password)"
if docker exec "$IPA" ldapsearch -Q -Y EXTERNAL -H "$LDAPI" -b "$BIND_DN" -s base dn >/dev/null 2>&1; then
  ldapmod >/dev/null <<EOF
dn: $BIND_DN
changetype: modify
replace: userPassword
userPassword: $BIND_PW
EOF
  log_ok "sysaccount keycloak: password synced"
else
  ldapmod >/dev/null <<EOF
dn: $BIND_DN
changetype: add
objectclass: account
objectclass: simplesecurityobject
uid: keycloak
userPassword: $BIND_PW
passwordExpirationTime: 20380119031407Z
nsIdleTimeout: 0
EOF
  log_ok "sysaccount keycloak created"
fi
unset BIND_PW

# --- IPA CA → OpenBao (Keycloak trusts it for LDAPS via External Secrets) --------
docker exec "$IPA" cat /etc/ipa/ca.crt | bao_kv_set_field freeipa ca_crt
log_ok "FreeIPA CA certificate stored in OpenBao"

# --- Trust the landing-zone + FreeIPA CAs on this host -----------------------------
# Every https://*.${LZ_DOMAIN} page then verifies in the OS, Firefox and Chrome.
lz_trust install
