#!/usr/bin/env bash
# pre-commit: gitleaks + "secrets/ must be SOPS-encrypted" + shellcheck + YAML.
# Install: ln -sf ../../scripts/pre-commit-hook.sh .git/hooks/pre-commit
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
export PATH="$HOME/.local/bin:$PATH"
fail=0
say() { printf '[pre-commit] %s\n' "$*" >&2; }

mapfile -t staged < <(git diff --cached --name-only --diff-filter=ACMR)
(( ${#staged[@]} )) || exit 0

# 1. secrets/: only SOPS ciphertext may be committed.
for f in "${staged[@]}"; do
  case "$f" in
    secrets/*.sops.yaml)
      # Must carry SOPS age metadata AND every value must be ciphertext.
      if ! git show ":$f" | yq -e '.sops.age | length > 0' >/dev/null 2>&1 \
         || ! git show ":$f" | yq -e '[del(.sops) | .. | select(tag == "!!str") | select(test("^ENC\\[") | not)] | length == 0' >/dev/null 2>&1; then
        say "FAIL $f is not (fully) SOPS-encrypted"; fail=1
      fi ;;
    secrets/README.md) ;;
    secrets/*) say "FAIL $f: only *.sops.yaml may live in secrets/"; fail=1 ;;
  esac
done

# 2. gitleaks on the staged diff.
if command -v gitleaks >/dev/null; then
  gitleaks git --staged --no-banner --redact -c .gitleaks.toml >/dev/null 2>&1 \
    || { say "FAIL gitleaks found a secret (run: gitleaks git --staged -v)"; fail=1; }
else
  say "WARN gitleaks not installed — secret scan skipped"
fi

# 3. shellcheck staged shell scripts.
if command -v shellcheck >/dev/null; then
  sh_files=()
  for f in "${staged[@]}"; do
    [[ "$f" == *.sh || "$f" == lz || "$f" == scripts/age-identity ]] && sh_files+=("$f")
  done
  (( ${#sh_files[@]} )) && { shellcheck -x "${sh_files[@]}" || fail=1; }
fi

# 4. YAML parses.
for f in "${staged[@]}"; do
  [[ "$f" == *.yaml || "$f" == *.yml ]] || continue
  git show ":$f" | yq ea '.' >/dev/null 2>&1 || { say "FAIL invalid YAML: $f"; fail=1; }
done

if (( fail )); then say "commit blocked"; exit 1; fi
say "ok"
