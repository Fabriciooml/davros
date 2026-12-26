#!/usr/bin/env bash
# Sets up what pied-piper needs from the cluster: the pied_piper role and database on the shared Postgres,
# and the sops-encrypted secret holding its DATABASE_URL and JWT_SECRET_KEY (the key that signs logins).
# Safe to re-run; run it whenever pied-piper is deployed to a fresh cluster.
#
# The secret file in git is the source of truth for the password:
#   - secret file missing: generate a password, write the secret (encrypted), and create the role with it
#   - secret file present: read the password from it, and make the role and database match
# So on a rebuilt cluster the role comes back with the password the app already has. Nothing rotates.
# A secret that predates JWT_SECRET_KEY gets one added; an existing key is never replaced.
# To rotate everything: delete kubernetes/apps/pied-piper/pied-piper-secrets.sops.yaml and run this again
# (rotating the JWT key logs everyone out).
#
# Changes REAL state (a role and a database in the postgres namespace): run it through `make pied-piper-setup`.
set -euo pipefail

root="${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
secret_file="$root/kubernetes/apps/pied-piper/pied-piper-secrets.sops.yaml"
kustomization="$root/kubernetes/apps/pied-piper/kustomization.yaml"

if [ -f "$secret_file" ]; then
  url=$(sops --decrypt --extract '["stringData"]["DATABASE_URL"]' "$secret_file")
  password=${url#*pied_piper:}
  password=${password%%@*}
  new_secret=0
  echo "using the password already stored in $(basename "$secret_file")"
else
  password=$(openssl rand -hex 24)   # hex only, so it is safe in a URL and in SQL
  new_secret=1
fi
case "$password" in
  ''|*[!0-9a-f]*) echo "FAIL: password must be non-empty lowercase hex"; exit 1 ;;
esac

# SQL goes through stdin so the password never shows up in a process list.
kubectl -n postgres exec -i deploy/postgres -- psql -U root -d postgres -v ON_ERROR_STOP=1 -q <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'pied_piper') THEN
    CREATE ROLE pied_piper LOGIN PASSWORD '$password';
  ELSE
    ALTER ROLE pied_piper WITH LOGIN PASSWORD '$password';
  END IF;
END \$\$;
SELECT 'CREATE DATABASE pied_piper OWNER pied_piper ENCODING ''UTF8'''
  WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'pied_piper')
\gexec
SQL

if [ "$new_secret" = 1 ]; then
  # The plaintext exists only until sops has encrypted it in place, and is removed if that fails.
  trap 'rm -f "$secret_file"' ERR
  umask 077
  cat > "$secret_file" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: pied-piper-secrets
  namespace: pied-piper
type: Opaque
stringData:
  DATABASE_URL: postgresql+asyncpg://pied_piper:${password}@postgres.postgres.svc.cluster.local:5432/pied_piper
  JWT_SECRET_KEY: $(openssl rand -hex 32)
YAML
  sops --encrypt --in-place --encrypted-regex '^(data|stringData)$' "$secret_file"
  trap - ERR
  echo "wrote $(basename "$secret_file") (encrypted): commit it"
fi

if [ "$new_secret" = 0 ] && ! sops --decrypt --extract '["stringData"]["JWT_SECRET_KEY"]' "$secret_file" >/dev/null 2>&1; then
  sops --set "[\"stringData\"][\"JWT_SECRET_KEY\"] \"$(openssl rand -hex 32)\"" "$secret_file"
  echo "added JWT_SECRET_KEY to $(basename "$secret_file"): commit it"
fi

grep -q 'pied-piper-secrets.sops.yaml' "$kustomization" || echo "  - pied-piper-secrets.sops.yaml" >> "$kustomization"
echo "pied-piper setup is in place"
