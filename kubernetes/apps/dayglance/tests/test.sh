#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

for name in dayglance dayglance-webdav; do
  dep=$(echo "$built" | yq e "select(.kind == \"Deployment\" and .metadata.name == \"$name\")" -)
  [ -n "$dep" ] || { echo "FAIL: no Deployment $name"; exit 1; }
  echo "$dep" | yq e '.spec.template.spec.containers[0].image' - | grep -Eq ':v?[0-9][0-9.]*@sha256:[0-9a-f]{64}$' || { echo "FAIL: $name image must be pinned by tag and digest so Renovate can follow it"; exit 1; }
  [ "$(echo "$dep" | yq e '.spec.template.spec.enableServiceLinks' -)" = "false" ] || { echo "FAIL: $name service-link env vars must be off"; exit 1; }
  [ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].resources.limits.memory' -)" != "null" ] || { echo "FAIL: $name memory limit missing"; exit 1; }
done

dav=$(echo "$built" | yq e 'select(.kind == "Deployment" and .metadata.name == "dayglance-webdav")' -)
[ "$(echo "$dav" | yq e '.spec.strategy.type' -)" = "Recreate" ] || { echo "FAIL: RWO volume needs Recreate"; exit 1; }
[ "$(echo "$dav" | yq e '.spec.template.spec.containers[0].volumeMounts[] | select(.name == "data") | .mountPath' -)" = "/data" ] || { echo "FAIL: WebDAV data must mount at /data"; exit 1; }

pvc=$(echo "$built" | yq e 'select(.kind == "PersistentVolumeClaim" and .metadata.name == "dayglance-webdav-data")' -)
[ "$(echo "$pvc" | yq e '.spec.storageClassName' -)" = "local-path" ] || { echo "FAIL: WebDAV data must be on local-path"; exit 1; }

cfg=$(echo "$built" | yq e 'select(.kind == "ConfigMap" and .metadata.name == "dayglance-webdav-config") | .data."config.yml"' -)
echo "$cfg" | yq e ".users[0].username" - | grep -qx "{env}WEBDAV_USER" || { echo "FAIL: WebDAV user must come from the environment"; exit 1; }
echo "$cfg" | grep -q '{env}WEBDAV_PASSWORD' || { echo "FAIL: WebDAV password must come from the environment"; exit 1; }
echo "$cfg" | grep -qF 'https://dayglance.fabriciooml.dev' || { echo "FAIL: CORS must allow the public DayGlance host"; exit 1; }

sec=$(echo "$built" | yq e 'select(.kind == "Secret" and .metadata.name == "dayglance-webdav-secrets")' -)
echo "$sec" | yq e '.stringData.WEBDAV_PASSWORD' - | grep -q '^ENC\[' || { echo "FAIL: WebDAV password must be SOPS-encrypted"; exit 1; }

route=$(echo "$built" | yq e 'select(.kind == "IngressRoute" and .metadata.name == "dayglance")' -)
for h in dayglance.local.fabriciooml.dev dayglance.fabriciooml.dev dayglance-dav.fabriciooml.dev; do
  echo "$route" | grep -qF "Host(\`$h\`)" || { echo "FAIL: host $h missing"; exit 1; }
done
[ "$(echo "$route" | yq e '.spec.routes | length' -)" = "3" ] || { echo "FAIL: expect LAN, public app and public WebDAV routes"; exit 1; }
[ "$(echo "$route" | yq e '.spec.tls | has("secretName")' -)" = "false" ] || { echo "FAIL: route must use the default TLSStore"; exit 1; }

echo "PASS"
