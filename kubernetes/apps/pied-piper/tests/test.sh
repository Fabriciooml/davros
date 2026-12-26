#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

dep=$(echo "$built" | yq e 'select(.kind == "Deployment" and .metadata.name == "pied-piper")' -)
[ -n "$dep" ] || { echo "FAIL: no Deployment pied-piper"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].image' -)" = "ghcr.io/fabriciooml/pied_piper:main" ] || { echo "FAIL: image must follow :main"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].imagePullPolicy' -)" = "Always" ] || { echo "FAIL: must pull Always"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.enableServiceLinks' -)" = "false" ] || { echo "FAIL: must disable service-link env vars"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].ports[0].name' -)" = "http" ] || { echo "FAIL: container port must be named http (the PodMonitor scrapes it)"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].ports[0].containerPort' -)" = "2000" ] || { echo "FAIL: app listens on 2000"; exit 1; }
secret_ref=$(echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "DATABASE_URL") | .valueFrom.secretKeyRef.name' -)
[ "$secret_ref" = "pied-piper-secrets" ] || { echo "FAIL: DATABASE_URL must come from the pied-piper-secrets secret"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "JWT_SECRET_KEY") | .valueFrom.secretKeyRef.name' -)" = "pied-piper-secrets" ] || { echo "FAIL: JWT_SECRET_KEY must come from the pied-piper-secrets secret"; exit 1; }
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "PBH_SOURCE") | .value' -)" = "wfs" ] || { echo "FAIL: production must import from PBH (PBH_SOURCE=wfs)"; exit 1; }
# the secret file is created (and sops-encrypted) by the database setup script; if present it must be encrypted
if [ -f pied-piper-secrets.sops.yaml ]; then
  grep -q '^sops:' pied-piper-secrets.sops.yaml || { echo "FAIL: pied-piper-secrets.sops.yaml must be sops-encrypted"; exit 1; }
fi
# kustomize build strips trailing comments, and Flux reads the marker from the source file in git;
# it must sit on the same line as the digest value or the setter silently stops updating
grep -Eq '^[[:space:]]+fabriciooml\.dev/image-digest: sha256:[0-9a-f]{64} # \{"\$imagepolicy": "flux-system:pied-piper:digest"\}$' deployment.yaml || { echo "FAIL: digest marker missing"; exit 1; }

route=$(echo "$built" | yq e 'select(.kind == "IngressRoute" and .metadata.name == "pied-piper")' -)
echo "$route" | grep -qF 'Host(`carnaval.local.fabriciooml.dev`)' || { echo "FAIL: LAN host missing"; exit 1; }
echo "$route" | grep -qF 'Host(`carnaval.fabriciooml.dev`) && !PathPrefix(`/admin`) && !PathPrefix(`/api/admin`)' || { echo "FAIL: public host must exclude admin paths"; exit 1; }
[ "$(echo "$route" | yq e '.spec.routes | length' -)" = "2" ] || { echo "FAIL: expect LAN route plus guarded public route"; exit 1; }

# The app hides the Admin tools and /metrics on every host in PUBLIC_HOSTS, so the public host must be listed there.
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "PUBLIC_HOSTS") | .value' -)" = "carnaval.fabriciooml.dev" ] || { echo "FAIL: PUBLIC_HOSTS must list the public host"; exit 1; }

pol=$(echo "$built" | yq e 'select(.kind == "ImagePolicy" and .metadata.name == "pied-piper")' -)
[ "$(echo "$pol" | yq e '.spec.digestReflectionPolicy' -)" = "Always" ] || { echo "FAIL: policy must reflect the digest of the moving tag"; exit 1; }
[ "$(echo "$pol" | yq e '.spec.imageRepositoryRef.name' -)" = "pied-piper" ] || { echo "FAIL: policy must reference ImageRepository pied-piper"; exit 1; }
[ "$(echo "$pol" | yq e '.spec.filterTags.pattern' -)" = "^main\$" ] || { echo "FAIL: must follow main"; exit 1; }
repo=$(echo "$built" | yq e 'select(.kind == "ImageRepository" and .metadata.name == "pied-piper")' -)
[ "$(echo "$dep" | yq e '.spec.template.spec.containers[0].image' -)" = "$(echo "$repo" | yq e '.spec.image' -):main" ] || { echo "FAIL: image must be the ImageRepository image:main"; exit 1; }

echo "PASS"
