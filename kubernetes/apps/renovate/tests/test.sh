#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)
echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

cj=$(echo "$built" | yq e 'select(.kind == "CronJob" and .metadata.name == "renovate")' -)
[ -n "$cj" ] || { echo "FAIL: no CronJob renovate"; exit 1; }
[ "$(echo "$cj" | yq e '.spec.concurrencyPolicy' -)" = "Forbid" ] || { echo "FAIL: runs must not overlap"; exit 1; }
echo "$cj" | yq e '.spec.jobTemplate.spec.template.spec.containers[0].image' - | grep -Eq '^ghcr\.io/renovatebot/renovate:[^@]+@sha256:[0-9a-f]{64}$' || { echo "FAIL: image must be pinned by tag and digest"; exit 1; }
env=$(echo "$cj" | yq e '.spec.jobTemplate.spec.template.spec.containers[0].env' -)
echo "$env" | yq e '.[] | select(.name == "RENOVATE_TOKEN") | .valueFrom.secretKeyRef.name' - | grep -qx 'renovate-secrets' || { echo "FAIL: token must come from renovate-secrets"; exit 1; }
[ "$(echo "$env" | yq e '.[] | select(.name == "RENOVATE_REPOSITORIES") | .value' -)" = "fabriciooml/davros" ] || { echo "FAIL: must target only fabriciooml/davros"; exit 1; }
[ "$(echo "$env" | yq e '.[] | select(.name == "RENOVATE_PLATFORM") | .value' -)" = "github" ] || { echo "FAIL: platform must be github"; exit 1; }
[ "$(echo "$env" | yq e '.[] | select(.name == "RENOVATE_ONBOARDING") | .value' -)" = "false" ] || { echo "FAIL: onboarding PR must stay off"; exit 1; }
[ "$(echo "$cj" | yq e '.spec.jobTemplate.spec.template.spec.automountServiceAccountToken' -)" = "false" ] || { echo "FAIL: no service-account token needed"; exit 1; }
echo "$built" | yq e 'select(.kind == "ClusterRole" or .kind == "ClusterRoleBinding" or .kind == "Role" or .kind == "RoleBinding") | .kind' - | grep -q . && { echo "FAIL: renovate needs no cluster RBAC"; exit 1; }

# the encrypted token must be listed in the kustomization or Flux apps breaks
grep -q 'secret.sops.yaml' kustomization.yaml || { echo "FAIL: secret.sops.yaml not in kustomization"; exit 1; }
grep -q 'ENC\[' secret.sops.yaml || { echo "FAIL: secret.sops.yaml is not SOPS-encrypted"; exit 1; }

echo "PASS"
