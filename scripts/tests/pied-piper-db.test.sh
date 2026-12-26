#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../pied-piper-db.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A fake repo, and fake kubectl / sops / openssl that record what they are given.
mkdir -p "$work/repo/kubernetes/apps/pied-piper" "$work/bin"
kustomization="$work/repo/kubernetes/apps/pied-piper/kustomization.yaml"
secret="$work/repo/kubernetes/apps/pied-piper/pied-piper-secrets.sops.yaml"
printf 'resources:\n  - deployment.yaml\n' > "$kustomization"

cat > "$work/bin/kubectl" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG/kubectl-args"
cat >> "$FAKE_LOG/kubectl-stdin"
SH
cat > "$work/bin/openssl" <<'SH'
#!/usr/bin/env bash
echo called >> "$FAKE_LOG/openssl-calls"
echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SH
cat > "$work/bin/sops" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "--decrypt" ]; then
  echo "postgresql+asyncpg://pied_piper:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb@postgres.postgres.svc.cluster.local:5432/pied_piper"
  exit 0
fi
[ -z "${FAKE_SOPS_FAIL:-}" ] || exit 1
# "encrypt": hide the value and add the sops marker
file="${@: -1}"
sed -i 's/DATABASE_URL: .*/DATABASE_URL: ENC[fake]/' "$file"
echo "sops:" >> "$file"
SH
chmod +x "$work/bin/"*

run() { FAKE_LOG="$work/log" PATH="$work/bin:$PATH" REPO_ROOT="$work/repo" bash "$script" >/dev/null 2>&1; }
mkdir -p "$work/log"

# 1. Fresh cluster, no secret in git: generates a password and writes an encrypted secret.
run
[ -f "$secret" ] || { echo "FAIL: secret file must be written"; exit 1; }
grep -q '^sops:' "$secret" || { echo "FAIL: secret must be sops-encrypted"; exit 1; }
! grep -q 'aaaaaaaa' "$secret" || { echo "FAIL: no plaintext password may remain in the secret file"; exit 1; }
grep -q "CREATE ROLE pied_piper LOGIN PASSWORD 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'" "$work/log/kubectl-stdin" || { echo "FAIL: role must be created with the generated password"; exit 1; }
grep -q 'CREATE DATABASE pied_piper' "$work/log/kubectl-stdin" || { echo "FAIL: database must be created"; exit 1; }
! grep -q 'aaaaaaaa' "$work/log/kubectl-args" || { echo "FAIL: the password must go through stdin, never through arguments"; exit 1; }
[ "$(grep -c 'pied-piper-secrets.sops.yaml' "$kustomization")" = "1" ] || { echo "FAIL: secret must be listed in the kustomization"; exit 1; }

# 2. Rebuilt cluster, secret already in git: reuses its password, generates nothing, changes nothing.
rm -f "$work/log/"* ; mkdir -p "$work/log"
before=$(cat "$secret")
run
[ ! -e "$work/log/openssl-calls" ] || { echo "FAIL: must not generate a new password when the secret exists"; exit 1; }
grep -q "PASSWORD 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'" "$work/log/kubectl-stdin" || { echo "FAIL: role must get the password stored in the secret"; exit 1; }
[ "$(cat "$secret")" = "$before" ] || { echo "FAIL: an existing secret must not be rewritten"; exit 1; }
[ "$(grep -c 'pied-piper-secrets.sops.yaml' "$kustomization")" = "1" ] || { echo "FAIL: kustomization must not get a duplicate entry"; exit 1; }

# 3. Encryption fails: no plaintext secret may be left behind.
rm -f "$secret"
if FAKE_SOPS_FAIL=1 run; then echo "FAIL: must fail when sops fails"; exit 1; fi
[ ! -e "$secret" ] || { echo "FAIL: plaintext secret left behind after an encryption failure"; exit 1; }

echo "PASS"
