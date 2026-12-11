#!/usr/bin/env bash
# ============================================================================
# Offline test of the secrets chain: systemd-creds (mocked) → age → SOPS →
# runtime rendering. Runs on a throw-away copy of the repo with a throw-away
# HOME; needs real sops, age, yq, openssl, envsubst.
#
#   tests/secrets-flow.sh
# ============================================================================
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0 fail=0
ok()   { echo "  ok   $*"; pass=$((pass + 1)); }
bad()  { echo "  FAIL $*"; fail=$((fail + 1)); }
check(){ local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

mkdir -p "$WORK/repo" "$WORK/home"
tar -C "$SRC" --exclude=.git --exclude=secrets --exclude=.sops.yaml \
    --exclude=config/age-recipients.txt -cf - . | tar -C "$WORK/repo" -xf -
chmod +x "$SRC"/tests/mocks/*

export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
export PATH="$SRC/tests/mocks:$PATH" LZ_TEST_MODE=1
RUNTIME_BASE="$( [[ -d /dev/shm ]] && echo /dev/shm || echo "$WORK" )"
export LZ_RUNTIME_DIR="$RUNTIME_BASE/lz-test-$$"
[[ "$RUNTIME_BASE" == /dev/shm ]] || export LZ_ALLOW_NON_TMPFS_RUNTIME=1
cd "$WORK/repo"

echo "== scope detection"
check "systemd 257 → user scope"   bash -c 'source scripts/lib/creds.sh; [[ $(lz_cred_scope) == user ]]'
check "systemd 255 → system scope" env MOCK_SYSTEMD_VERSION=255 bash -c 'source scripts/lib/creds.sh; [[ $(lz_cred_scope) == system ]]'

echo "== lz init"
./lz init >"$WORK/init.log" 2>&1 || { cat "$WORK/init.log"; bad "lz init"; }
CRED="$XDG_CONFIG_HOME/credstore.encrypted/gitops-lz-age"
check "credential written to user credstore" test -s "$CRED"
check "age recipients written"            grep -q '^age1' config/age-recipients.txt
check ".sops.yaml has the recipient"      grep -q "$(grep '^age1' config/age-recipients.txt)" .sops.yaml
check "secrets file is SOPS-encrypted"    grep -q 'ENC\[AES256_GCM' secrets/platform.sops.yaml
identity="$(bash -c 'source scripts/lib/creds.sh; lz_age_identity')"
check "identity never written to repo/state" bash -c "! grep -rqF '$identity' . '$HOME'"
check "credential file is not plaintext"  bash -c "! grep -qF '$identity' '$CRED'"
check "credential file is 0600"           bash -c "[[ \$(stat -c %a '$CRED') == 600 ]]"

pw="$(./lz secrets view .gitea.admin_password 2>/dev/null)"
check "decrypt via ./lz secrets view"     test "${#pw}" -eq 32
check "plaintext absent from secrets file" bash -c "! grep -qF '$pw' secrets/platform.sops.yaml"
check "seal key is 32 bytes hex"          bash -c '[[ $(./lz secrets view .openbao.seal_key) =~ ^[0-9a-f]{64}$ ]]'
check "CA + OpenBao cert chain verifies"  bash -c 'openssl verify -CAfile <(./lz secrets view .pki.ca_crt) <(./lz secrets view .pki.openbao_crt)'

echo "== idempotency + recovery"
check "second init is a no-op"            ./lz init
mv "$CRED" "$WORK/cred.bak"
check "init refuses: secrets but no key"  bash -c '! ./lz init'
check "init --import restores the key"    bash -c "printf '%s\n' '$identity' | ./lz init --import"
check "imported key decrypts secrets"     ./lz secrets view .grafana
check "init refuses to overwrite key"     bash -c "! (printf '%s\n' '$identity' | ./lz init --import)"

echo "== secret_set (rotation path)"
check "secret_set writes encrypted"       bash -c 'source scripts/lib/creds.sh; printf "rotated-value-123" | secret_set .grafana.admin_password "$LZ_SECRETS_FILE"'
check "rotated value decrypts"            bash -c '[[ $(./lz secrets view .grafana.admin_password) == rotated-value-123 ]]'
check "rotated value not in plaintext"    bash -c '! grep -q rotated-value-123 secrets/platform.sops.yaml'

echo "== canary scan (phase 10 guard)"
mkdir -p "$WORK/render"; cp -R gitops-repo/manifests "$WORK/render/"
check "clean tree passes"                 bash -c "source scripts/lib/creds.sh; canary_scan '$WORK/render'"
printf 'leak: %s\n' "$(./lz secrets view .oidc.argocd)" > "$WORK/render/leak.yaml"
check "injected OIDC secret is caught"    bash -c "! (source scripts/lib/creds.sh; canary_scan '$WORK/render')"
rm "$WORK/render/leak.yaml"
./lz secrets view .pki.ca_key | sed -n 3p > "$WORK/render/keyline.txt"
check "one line of the CA key is caught"  bash -c "! (source scripts/lib/creds.sh; canary_scan '$WORK/render')"

echo "== second (offline) recipient"
backup_id="$(age-keygen 2>/dev/null | grep '^AGE-SECRET-KEY')"
age-keygen -y <<<"$backup_id" >> config/age-recipients.txt
check "lz secrets recipients re-encrypts" ./lz secrets recipients
check "backup key alone decrypts"         bash -c "SOPS_AGE_KEY='$backup_id' sops decrypt secrets/platform.sops.yaml >/dev/null"
check ".sops.yaml lists both recipients"  bash -c "[[ \$(grep -o 'age1[a-z0-9]*' .sops.yaml | sort -u | wc -l) -eq 2 ]]"

echo "== pre-commit SOPS check expression"
SOPS_EXPR='[del(.sops) | .. | select(tag == "!!str") | select(test("^ENC\\[") | not)] | length == 0'
check "encrypted file passes"             yq -e "$SOPS_EXPR" secrets/platform.sops.yaml
check "plaintext file fails"              bash -c "! (./lz secrets view | yq -e '$SOPS_EXPR')"

echo "== ./lz ipa (password via stdin only)"
mkdir -p "$WORK/fakebin"
cat > "$WORK/fakebin/docker" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_DOCKER_ARGV"
[[ " $* " == *" kinit admin"* ]] && cat > "$MOCK_DOCKER_STDIN"
exit 0
MOCK
chmod +x "$WORK/fakebin/docker"
export MOCK_DOCKER_ARGV="$WORK/docker.argv" MOCK_DOCKER_STDIN="$WORK/docker.stdin"
check "lz ipa runs kinit + ipa + kdestroy"  bash -c "PATH='$WORK/fakebin':\$PATH ./lz ipa user-find && grep -q 'freeipa kinit admin' '$WORK/docker.argv' && grep -q 'freeipa ipa user-find' '$WORK/docker.argv' && grep -q kdestroy '$WORK/docker.argv'"
check "admin password reached kinit stdin"  bash -c "[[ \$(cat '$WORK/docker.stdin') == \$(./lz secrets view .freeipa.admin_password) ]]"
check "admin password never in argv"        bash -c "! grep -qF \"\$(./lz secrets view .freeipa.admin_password)\" '$WORK/docker.argv'"

echo "== k3d static node IPs"
check "server-0 → .20, agent-1 → .24, lb → .29" bash -c 'source scripts/lib/runtime.sh; [[ $(k3d_node_static_ip k3d-gitops-lz-server-0) == 172.20.0.20 && $(k3d_node_static_ip k3d-gitops-lz-agent-1) == 172.20.0.24 && $(k3d_node_static_ip k3d-gitops-lz-serverlb) == 172.20.0.29 && -z $(k3d_node_static_ip lz-dns) ]]'

echo "== systemd unit templates"
check "user unit does not use LoadCredentialEncrypted" bash -c "! grep -q '^LoadCredentialEncrypted' systemd/gitops-lz.user.service.in"
check "system unit loads the encrypted credential"     grep -q '^LoadCredentialEncrypted=@LZ_CRED_NAME@:' systemd/gitops-lz.system.service.in
check "units point at existing docs"                   bash -c "for d in \$(grep -oh 'file://@LZ_ROOT@/[^ ]*' systemd/*.in | sed 's|file://@LZ_ROOT@/||' | sort -u); do [[ -f \$d ]] || exit 1; done"

echo "== runtime rendering"
bash -c 'source scripts/lib/runtime.sh; render_dns_config; render_openbao_config; render_runtime_secrets' \
  >"$WORK/render.log" 2>&1 || { cat "$WORK/render.log"; bad "render"; }
STATE="$XDG_STATE_HOME/gitops-lz"
check "Corefile rendered"                 grep -q 'lz.internal:53' "$STATE/coredns/Corefile"
check "dns records: gitea + bao explicit"  bash -c "grep -A1 -F 'gitea\\.lz\\.internal' '$STATE/coredns/lz.records' | grep -qF '172.20.0.10' && grep -A1 -F '\"^bao\\.lz' '$STATE/coredns/lz.records' | grep -qF '172.20.0.11'"
check "dns: every explicit block falls through" bash -c "[[ \$(grep -c '^template' '$STATE/coredns/lz.records') -eq \$(grep -c 'fallthrough' '$STATE/coredns/lz.records') ]]"
check "dns: records imported before wildcard" bash -c "awk '/import \\/etc\\/coredns\\/lz.records/{i=NR} /IN A 172.20.0.200/{w=NR} END{exit !(i && w && i<w)}' '$STATE/coredns/Corefile'"
check "openbao.hcl has seal key id"       grep -q "current_key_id = \"gitops-lz-" "$STATE/openbao/config/openbao.hcl"
seal="$(./lz secrets view .openbao.seal_key)"
check "seal key NOT in openbao.hcl"       bash -c "! grep -rq '$seal' '$STATE'"
check "seal key file in tmpfs dir"        bash -c "[[ \$(cat '$LZ_RUNTIME_DIR/secrets/openbao_seal_key') == '$seal' ]]"
check "secrets dir is 0700"               bash -c "[[ \$(stat -c %a '$LZ_RUNTIME_DIR/secrets') == 700 ]]"
check "freeipa options rendered"          grep -q -- '--realm=LZ.INTERNAL' "$LZ_RUNTIME_DIR/secrets/freeipa_install_options"
check "freeipa skips cgroup RAM probe"    grep -qx -- '--skip-mem-check' "$LZ_RUNTIME_DIR/secrets/freeipa_install_options"
check "wipe removes secret files"         bash -c "source scripts/lib/common.sh; wipe_runtime_secrets; [[ -z \$(ls -A '$LZ_RUNTIME_DIR/secrets') ]]"
rm -rf "$LZ_RUNTIME_DIR"

echo "== compose config resolves"
if docker compose version >/dev/null 2>&1; then
  check "docker compose config"           bash -c 'source scripts/lib/runtime.sh; render_runtime_secrets; compose config -q'
else
  echo "  skip docker compose not installed"
fi

echo
echo "passed: $pass  failed: $fail"
(( fail == 0 ))
