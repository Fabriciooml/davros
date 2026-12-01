#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

dep=$(echo "$built" | yq e 'select(.kind == "Deployment" and .metadata.name == "k2-cam")' -)
[ -n "$dep" ] || { echo "FAIL: no Deployment k2-cam"; exit 1; }
c='.spec.template.spec.containers[0]'
[ "$(echo "$dep" | yq e "$c.image" -)" = "ghcr.io/fabriciooml/k2-pro-fix-cam:main" ] || { echo "FAIL: image must follow :main"; exit 1; }
[ "$(echo "$dep" | yq e "$c.imagePullPolicy" -)" = "Always" ] || { echo "FAIL: must pull Always"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.enableServiceLinks' -)" = "false" ] || { echo "FAIL: disable service links"; exit 1; }
[ "$(echo "$dep" | yq e "$c.env[] | select(.name == \"PRINTER_IP\") | .value" -)" != "" ] || { echo "FAIL: PRINTER_IP required"; exit 1; }
[ "$(echo "$dep" | yq e "$c.readinessProbe.httpGet.path" -)" = "/healthz" ] || { echo "FAIL: readiness path"; exit 1; }
[ "$(echo "$dep" | yq e "$c.livenessProbe.httpGet.path" -)" = "/healthz" ] || { echo "FAIL: liveness path"; exit 1; }
# kustomize build strips trailing comments, and Flux reads the marker from the source file in git
grep -Eq '^[[:space:]]+fabriciooml\.dev/image-digest: sha256:[0-9a-f]{64} # \{"\$imagepolicy": "flux-system:k2-cam:digest"\}$' deployment.yaml || { echo "FAIL: digest marker missing"; exit 1; }

echo "$built" | yq e 'select(.kind == "IngressRoute") | .spec.routes[0].match' - | grep -qF 'Host(`k2cam.local.fabriciooml.dev`)' || { echo "FAIL: host missing"; exit 1; }

pol=$(echo "$built" | yq e 'select(.kind == "ImagePolicy" and .metadata.name == "k2-cam")' -)
[ "$(echo "$pol" | yq e '.spec.digestReflectionPolicy' -)" = "Always" ] || { echo "FAIL: policy must reflect the digest"; exit 1; }
[ "$(echo "$pol" | yq e '.spec.filterTags.pattern' -)" = "^main\$" ] || { echo "FAIL: must follow main"; exit 1; }
repo=$(echo "$built" | yq e 'select(.kind == "ImageRepository" and .metadata.name == "k2-cam")' -)
[ "$(echo "$dep" | yq e "$c.image" -)" = "$(echo "$repo" | yq e '.spec.image' -):main" ] || { echo "FAIL: image must match ImageRepository"; exit 1; }

echo "PASS"
