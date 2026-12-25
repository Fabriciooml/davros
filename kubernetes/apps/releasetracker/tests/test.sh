#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

dep=$(echo "$built" | yq e 'select(.kind == "Deployment" and .metadata.name == "releasetracker")' -)
[ -n "$dep" ] || { echo "FAIL: no Deployment releasetracker"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.replicas' -)" = "1" ] || { echo "FAIL: single instance only, SQLite data dir is not shareable"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.strategy.type' -)" = "Recreate" ] || { echo "FAIL: RWO volume needs Recreate"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].image' - | grep -Eq '^ghcr\.io/dalamudx/releasetracker:[^@]+@sha256:[0-9a-f]{64}$' || { echo "FAIL: image must be pinned by tag and digest"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].args[0]' -)" = "migrate-and-serve" ] || { echo "FAIL: must run migrate-and-serve so upgrades migrate the DB"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.enableServiceLinks' -)" = "false" ] || { echo "FAIL: must disable service-link env vars"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].volumeMounts[] | select(.name == "data") | .mountPath' -)" = "/app/backend/data" ] || { echo "FAIL: data must mount at /app/backend/data"; exit 1; }

# read-only tracker: no cluster access of any kind
echo "$built" | yq e 'select(.kind == "ServiceAccount" or .kind == "ClusterRole" or .kind == "ClusterRoleBinding" or .kind == "Role" or .kind == "RoleBinding") | .kind' - | grep -q . && { echo "FAIL: releasetracker must not get RBAC or a ServiceAccount (executors stay unused)"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.automountServiceAccountToken' -)" = "false" ] || { echo "FAIL: must not mount a service-account token"; exit 1; }

pvc=$(echo "$built" | yq e 'select(.kind == "PersistentVolumeClaim" and .metadata.name == "releasetracker-data")' -)
[ "$(echo "$pvc" | yq e '.spec.storageClassName' -)" = "local-path" ] || { echo "FAIL: data must be on local-path (covered by k8s-data-backup.sh)"; exit 1; }

route=$(echo "$built" | yq e 'select(.kind == "IngressRoute" and .metadata.name == "releasetracker")' -)
echo "$route" | grep -qF 'Host(`releases.local.fabriciooml.dev`)' || { echo "FAIL: LAN host missing"; exit 1; }
[ "$(echo "$route" | grep -o 'Host(' | wc -l | tr -d ' ')" = "1" ] || { echo "FAIL: LAN-only, exactly one host"; exit 1; }

echo "PASS"
