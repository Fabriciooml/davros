#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -summary

dep=$(echo "$built" | yq e 'select(.kind == "Deployment" and .metadata.name == "holyarrs")' -)
[ -n "$dep" ] || { echo "FAIL: no Deployment holyarrs"; exit 1; }
[ "$(echo "$dep" | yq e '.metadata.namespace' -)" = "arr" ] || { echo "FAIL: must live in arr"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].image' - | grep -Eq '^holyarrs/holyarrs:1\.3\.32@sha256:[0-9a-f]{64}$' || { echo "FAIL: image must be pinned to 1.3.32 with a digest"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.strategy.type' -)" = "Recreate" ] || { echo "FAIL: RWO volume needs Recreate"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.enableServiceLinks' -)" = "false" ] || { echo "FAIL: service-link env vars must be off"; exit 1; }
for kv in PUID=1000 PGID=1000 UMASK=002 TZ=America/Sao_Paulo HOLYARRS_ALLOWED_HOSTS=holyarrs.local.fabriciooml.dev; do
  k=${kv%%=*}
  v=${kv#*=}
  [ "$(echo "$dep" | yq e ".spec.template.spec.containers[0].env[] | select(.name == \"$k\") | .value" -)" = "$v" ] || { echo "FAIL: $k must be $v"; exit 1; }
done
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].volumeMounts[] | select(.name == "config") | .mountPath' -)" = "/config" ] || { echo "FAIL: config must mount at /config"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].volumeMounts[] | select(.name == "data") | .mountPath' -)" = "/data" ] || { echo "FAIL: data must mount at /data"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.volumes[] | select(.name == "data") | .hostPath.path' -)" = "/mnt/pool-data" ] || { echo "FAIL: data hostPath must be /mnt/pool-data"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].resources.limits.memory' -)" != "null" ] || { echo "FAIL: memory limit required"; exit 1; }

pvc=$(echo "$built" | yq e 'select(.kind == "PersistentVolumeClaim" and .metadata.name == "holyarrs-config")' -)
[ "$(echo "$pvc" | yq e '.spec.storageClassName' -)" = "local-path" ] || { echo "FAIL: config must be on local-path"; exit 1; }

svc=$(echo "$built" | yq e 'select(.kind == "Service" and .metadata.name == "holyarrs")' -)
[ "$(echo "$svc" | yq e '.spec.ports[0].port' -)" = "6262" ] || { echo "FAIL: Service port must be 6262"; exit 1; }


route=$(echo "$built" | yq e 'select(.kind == "IngressRoute" and .metadata.name == "holyarrs")' -)
echo "$route" | grep -qF 'Host(`holyarrs.local.fabriciooml.dev`)' || { echo "FAIL: LAN host holyarrs.local.fabriciooml.dev missing"; exit 1; }
[ "$(echo "$route" | yq e '.spec.routes[0].services[0].port' -)" = "6262" ] || { echo "FAIL: route must target port 6262"; exit 1; }
[ "$(echo "$route" | yq e '.spec.tls | has("secretName")' -)" = "false" ] || { echo "FAIL: route must use the default TLSStore"; exit 1; }

echo "PASS"
