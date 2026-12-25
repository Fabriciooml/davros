#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -summary

class=$(echo "$built" | yq e 'select(.kind == "StorageClass" and .metadata.name == "local-path")' -)
[ -n "$class" ] || { echo "FAIL: local-path StorageClass not found"; exit 1; }
[ "$(echo "$class" | yq e '.provisioner' -)" = "rancher.io/local-path" ] || { echo "FAIL: provisioner must be rancher.io/local-path"; exit 1; }
[ "$(echo "$class" | yq e '.reclaimPolicy' -)" = "Retain" ] || { echo "FAIL: reclaimPolicy must be Retain so imported data is never deleted with its PVC"; exit 1; }
[ "$(echo "$class" | yq e '.volumeBindingMode' -)" = "WaitForFirstConsumer" ] || { echo "FAIL: volumeBindingMode must be WaitForFirstConsumer"; exit 1; }

config=$(echo "$built" | yq e 'select(.kind == "ConfigMap" and .metadata.name == "local-path-config") | .data."config.json"' -)
path=$(echo "$config" | yq e -p=json '.nodePathMap[0].paths[0]' -)
[ "$path" = "/var/lib/local-pv" ] || { echo "FAIL: volumes must live on /var/lib/local-pv (the bind-mounted LV), got $path"; exit 1; }

image=$(echo "$built" | yq e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' -)
case "$image" in
  *:latest|*:) echo "FAIL: provisioner image must be pinned"; exit 1 ;;
  *:v*@sha256:*) ;;
  *) echo "FAIL: provisioner image must carry a version tag and digest, got $image"; exit 1 ;;
esac

# Every image, including the one inside the helperPod.yaml ConfigMap string, must be tag@sha256:<64hex>.
helper=$(echo "$built" | yq e 'select(.kind == "ConfigMap" and .metadata.name == "local-path-config") | .data."helperPod.yaml"' -)
imgs=$( { echo "$built" | yq e '.. | select(has("image")) | .image' - ; echo "$helper" | yq e '.. | select(has("image")) | .image' - ; } | grep -v '^---$' | grep -v '^null$')
[ "$(echo "$imgs" | wc -l)" -ge 2 ] || { echo "FAIL: expected provisioner and helper images"; exit 1; }
echo "$imgs" | grep -q busybox || { echo "FAIL: busybox helper image not found"; exit 1; }
echo "$imgs" | while read -r img; do
  echo "$img" | grep -Eq '^[^@]+:[^@:/]+@sha256:[0-9a-f]{64}$' || { echo "FAIL: $img must be pinned as tag@sha256:<64hex>"; exit 1; }
done

default=$(echo "$class" | yq e '.metadata.annotations."storageclass.kubernetes.io/is-default-class" // "false"' -)
[ "$default" = "false" ] || { echo "FAIL: local-path must not be the default class"; exit 1; }

echo "PASS"
