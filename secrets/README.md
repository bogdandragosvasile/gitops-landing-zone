# secrets/

Encrypted with [SOPS](https://github.com/getsops/sops) to the age recipients
in `config/age-recipients.txt` (rules in `/.sops.yaml`). Safe to commit.

| File | Created by | Contents |
|---|---|---|
| `platform.sops.yaml` | `./lz init` | every platform secret: service passwords, OIDC client secrets, FreeIPA passwords, OpenBao static seal key, landing-zone CA + OpenBao TLS key |
| `openbao-init.sops.yaml` | phase 04 | OpenBao root token + recovery key (from `bao operator init`) |

The age **identity** that decrypts them is not here: it is sealed in
systemd-creds on the host (`./lz status` shows where). Work with the files
through `./lz`:

```bash
./lz secrets view .grafana          # decrypt one subtree to stdout
./lz secrets edit                   # $EDITOR on the decrypted file (sops edit)
./lz secrets sync                   # push changes into OpenBao → ESO → pods
```

Plain sops works too: `export SOPS_AGE_KEY_CMD="$PWD/scripts/age-identity"`.

The pre-commit hook refuses any file under `secrets/` that is not SOPS-encrypted.
