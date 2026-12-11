# Troubleshooting

## Start-up order (what `lz start` does)

1. Load the age identity: `systemd-creds --user decrypt` (user scope, also at boot), or
   `$CREDENTIALS_DIRECTORY` from `LoadCredentialEncrypted=` (system-scope unit).
2. Re-issue the OpenBao TLS certificate if fewer than 30 days remain.
3. Render `~/.local/state/gitops-lz/{coredns,openbao}`, then write the secret
   files into `$LZ_RUNTIME_DIR/secrets` (tmpfs, 0700).
4. `docker compose up -d`. Wait for the OpenBao API, then for the auto-unseal.
5. `k3d cluster start`, then wait for the nodes to be Ready.

Logs: `journalctl --user -u gitops-lz` (user scope) or `journalctl -u gitops-lz`.

## systemd-creds

* `systemd-creds --user …: Unknown option`: systemd < 256. Set
  `LZ_CRED_SCOPE=system` in `config/lz.local.conf` *before* `./lz init`.
* Decrypt fails after a TPM reset, a firmware update that changed PCRs, or
  reinstalling the OS: the credential is bound to the old key material.
  Restore it with `./lz init --import` and your offline backup (`docs/SECURITY.md`).
* No TPM: credentials are bound to `/var/lib/systemd/credential.secret`. Keep
  that file and your disk encrypted.

## FreeIPA container

FreeIPA runs systemd inside the container and needs a writable cgroup. The
compose file uses `cgroup: host` plus a read-write `/sys/fs/cgroup` bind
mount, which works on rootless Docker and on most rootful setups. If systemd
fails with `Read-only file system` on cgroups, switch to the upstream-preferred
rootful setup:

```bash
echo '{ "userns-remap": "default" }' | sudo tee /etc/docker/daemon.json   # merge with existing keys!
sudo systemctl restart docker
```

…and remove `cgroup: host` and the `/sys/fs/cgroup` volume from the `freeipa`
service. Note that `userns-remap` affects every container on the daemon.

The first start runs `ipa-server-install` (10–20 min): `docker logs -f freeipa`.
If it failed half-way, wipe the volume and retry:
`docker compose -p gitops-lz rm -sf freeipa && docker volume rm gitops-lz_freeipa-data && ./lz bootstrap --from 03`.

## OpenBao

```bash
./lz status                                  # initialized / sealed / seal type
docker logs openbao | tail -50
./lz bao status
```

* **Sealed after start**: the seal key file is missing from tmpfs or wrong.
  `./lz restart` re-renders it. If `openbao.seal_key` was edited in SOPS,
  follow the rotation procedure in `docs/SECURITY.md`; the old key is needed
  to unwrap.
* **"OpenBao is empty but openbao-init.sops.yaml exists"**: you purged the
  volume. Move the stale file away and re-run phase 04.

## External Secrets

```bash
kubectl get clustersecretstore openbao -o jsonpath='{.status.conditions}'
kubectl get externalsecrets -A
kubectl -n external-secrets logs deploy/external-secrets --tail=50
```

* `permission denied` from OpenBao: check the role
  (`./lz bao read auth/kubernetes/role/external-secrets`) and that the
  ClusterRoleBinding `external-secrets-openbao-auth-delegator` exists.
* TLS errors: ConfigMap `external-secrets/lz-ca` must hold the CA that signed
  OpenBao's certificate. Re-run phase 09.

## DNS

* In-cluster: k3s CoreDNS forwards `lz.internal` to `lz-dns` (`172.20.0.2`)
  through the `coredns-custom` ConfigMap, which k3s re-applies on every start.
* Host: `/etc/hosts` block written by `./lz hosts` (ingress names → 127.0.0.1,
  `ipa` → its bridge IP).
* `dig @172.20.0.2 gitea.lz.internal` from the host checks lz-dns directly.

## Keycloak ↔ FreeIPA

```bash
./lz bootstrap --only 14                     # includes a forced LDAP full sync
kubectl -n keycloak logs job/keycloak-config-cli
```

* `PKIX path building failed`: Secret `keycloak/freeipa-ca` missing or stale.
  Re-run phase 05, then force-sync the ExternalSecret.
* Users present but no groups in tokens: the client must include the `groups`
  scope (it is a default scope for every client in `realm.yaml`).
