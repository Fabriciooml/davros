#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

dep() { echo "$built" | yq e "select(.kind == \"Deployment\" and .metadata.name == \"$1\")" -; }

for name in immich-server immich-machine-learning immich-postgres immich-valkey; do
  d=$(dep "$name")
  [ -n "$d" ] || { echo "FAIL: no Deployment $name"; exit 1; }
  [ "$(echo "$d" | yq e '.spec.strategy.type' -)" = "Recreate" ] || { echo "FAIL: $name needs Recreate (RWO volume or single instance)"; exit 1; }
  [ "$(echo "$d" | yq e '.spec.template.spec.enableServiceLinks' -)" = "false" ] || { echo "FAIL: $name must disable service-link env vars"; exit 1; }
  echo "$d" | yq e '.spec.template.spec.containers[0].image' - | grep -Eq '@sha256:[0-9a-f]{64}$' || { echo "FAIL: $name image must be digest-pinned"; exit 1; }
  [ "$(echo "$d" | yq e '.spec.template.spec.containers[0].resources.limits.memory' -)" != "null" ] || { echo "FAIL: $name needs a memory limit (node has little spare RAM)"; exit 1; }
done

srv=$(dep immich-server); ml=$(dep immich-machine-learning)
srv_tag=$(echo "$srv" | yq e '.spec.template.spec.containers[0].image' - | sed -E 's/^[^:]+:([^@]+)@.*/\1/')
ml_tag=$(echo "$ml" | yq e '.spec.template.spec.containers[0].image' - | sed -E 's/^[^:]+:([^@]+)@.*/\1/')
[ "$srv_tag" = "$ml_tag" ] || { echo "FAIL: server ($srv_tag) and machine-learning ($ml_tag) must run the same version"; exit 1; }
[ "$(echo "$ml" | yq e '.spec.template.spec.containers[0].resources.limits.memory' -)" = "2Gi" ] || { echo "FAIL: ML memory limit must stay 2Gi"; exit 1; }
[ "$(echo "$ml" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "MACHINE_LEARNING_WORKERS") | .value' -)" = "1" ] || { echo "FAIL: ML must run one worker"; exit 1; }
echo "$(dep immich-postgres)" | yq e '.spec.template.spec.containers[0].image' - | grep -q 'vectorchord' || { echo "FAIL: postgres must be the VectorChord build"; exit 1; }
[ "$(echo "$srv" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "DB_HOSTNAME") | .value' -)" = "immich-postgres" ] || { echo "FAIL: server must use its own postgres, not the shared one"; exit 1; }

for pvc in immich-library immich-postgres-data immich-ml-cache immich-db-dumps; do
  p=$(echo "$built" | yq e "select(.kind == \"PersistentVolumeClaim\" and .metadata.name == \"$pvc\")" -)
  [ "$(echo "$p" | yq e '.spec.storageClassName' -)" = "local-path" ] || { echo "FAIL: $pvc must be on local-path"; exit 1; }
done

dump=$(echo "$built" | yq e 'select(.kind == "CronJob" and .metadata.name == "immich-db-dump")' -)
[ "$(echo "$dump" | yq e '.spec.schedule' -)" = "20 2 * * *" ] || { echo "FAIL: dump must run before the 02:45 host rsync"; exit 1; }

route=$(echo "$built" | yq e 'select(.kind == "IngressRoute" and .metadata.name == "immich")' -)
echo "$route" | grep -qF 'Host(`photos.local.fabriciooml.dev`)' || { echo "FAIL: LAN host missing"; exit 1; }
[ "$(echo "$route" | yq e '.spec.routes[0].services[0].port' -)" = "2283" ] || { echo "FAIL: server port"; exit 1; }

echo "PASS"
