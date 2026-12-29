#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

built=$(kustomize build .)

echo "$built" | kubeconform -strict -ignore-missing-schemas -skip Secret -summary

hr=$(echo "$built" | yq e 'select(.kind == "HelmRelease" and .metadata.name == "nextcloud")' -)
[ -n "$hr" ] || { echo "FAIL: no HelmRelease nextcloud"; exit 1; }
v() { echo "$hr" | yq e "$1" -; }

echo "$(v '.spec.chart.spec.version')" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "FAIL: chart version must be pinned"; exit 1; }
[ "$(v '.spec.chart.spec.sourceRef.name')" = "nextcloud" ] || { echo "FAIL: chart must come from the nextcloud HelmRepository"; exit 1; }
[ "$(v '.spec.values.nextcloud.host')" = "cloud.local.fabriciooml.dev" ] || { echo "FAIL: host"; exit 1; }
[ "$(v '.spec.values.nextcloud.trustedDomains[0]')" = "cloud.local.fabriciooml.dev" ] || { echo "FAIL: trusted domain"; exit 1; }
[ "$(v '.spec.values.nextcloud.existingSecret.enabled')" = "true" ] || { echo "FAIL: admin creds must come from a secret"; exit 1; }
[ "$(v '.spec.values.nextcloud.podSecurityContext.runAsUser')" = "1000" ] || { echo "FAIL: must run as uid 1000 (media identity)"; exit 1; }
[ "$(v '.spec.values.nextcloud.podSecurityContext.runAsGroup')" = "1000" ] || { echo "FAIL: must run as gid 1000 (media identity)"; exit 1; }
[ "$(v '.spec.values.nextcloud.extraInitContainers[] | select(.name == "fix-ownership") | .securityContext.runAsUser')" = "0" ] || { echo "FAIL: local-path ignores fsGroup; a root init container must chown the PVCs to 1000"; exit 1; }
[ "$(v '.spec.values.nextcloud.extraVolumes[] | select(.name == "pool-data") | .hostPath.path')" = "/mnt/pool-data" ] || { echo "FAIL: media pool hostPath"; exit 1; }
[ "$(v '.spec.values.nextcloud.extraVolumeMounts[] | select(.name == "pool-data") | .mountPath')" = "/mnt/pool-data" ] || { echo "FAIL: media pool mount"; exit 1; }
[ "$(v '.spec.values.nextcloud.extraVolumeMounts[] | select(.name == "pool-data") | .readOnly')" != "true" ] || { echo "FAIL: media pool must be read-write"; exit 1; }
[ "$(v '.spec.values.nextcloud.extraEnv[] | select(.name == "OVERWRITEPROTOCOL") | .value')" = "https" ] || { echo "FAIL: behind Traefik TLS needs OVERWRITEPROTOCOL=https"; exit 1; }
[ "$(v '.spec.values.nextcloud.extraEnv[] | select(.name == "TRUSTED_PROXIES") | .value')" = "10.42.0.0/16" ] || { echo "FAIL: trusted proxies"; exit 1; }
[ "$(v '.spec.values.internalDatabase.enabled')" = "false" ] || { echo "FAIL: no sqlite"; exit 1; }
[ "$(v '.spec.values.externalDatabase.type')" = "postgresql" ] || { echo "FAIL: postgresql"; exit 1; }
[ "$(v '.spec.values.externalDatabase.host')" = "postgres.postgres.svc.cluster.local" ] || { echo "FAIL: shared postgres host"; exit 1; }
[ "$(v '.spec.values.externalDatabase.existingSecret.secretName')" = "nextcloud-secrets" ] || { echo "FAIL: db creds secret"; exit 1; }
[ "$(v '.spec.values.externalRedis.enabled')" = "null" ] || { echo "FAIL: externalRedis sets REDIS_HOST, which makes the entrypoint write php conf as non-root"; exit 1; }
echo "$(v '.spec.values.nextcloud.configs."redis.config.php"')" | grep -q "'host' => 'redis'" || { echo "FAIL: redis must be configured via redis.config.php"; exit 1; }
[ "$(v '.spec.values.cronjob.enabled')" = "true" ] || { echo "FAIL: background jobs need cron"; exit 1; }
[ "$(v '.spec.values.persistence.storageClass')" = "local-path" ] || { echo "FAIL: html on local-path"; exit 1; }
[ "$(v '.spec.values.persistence.nextcloudData.enabled')" = "true" ] || { echo "FAIL: data dir needs its own PVC (excluded from host backup)"; exit 1; }
[ "$(v '.spec.values.persistence.nextcloudData.storageClass')" = "local-path" ] || { echo "FAIL: data dir on local-path"; exit 1; }

redis=$(echo "$built" | yq e 'select(.kind == "Deployment" and .metadata.name == "redis")' -)
echo "$redis" | yq e '.spec.template.spec.containers[0].image' - | grep -Eq '@sha256:[0-9a-f]{64}$' || { echo "FAIL: redis image must be digest-pinned"; exit 1; }

job=$(echo "$built" | yq e 'select(.kind == "Job" and .metadata.name == "nextcloud-db-init")' -)
[ -n "$job" ] || { echo "FAIL: no db init Job"; exit 1; }
echo "$job" | grep -q 'CREATE ROLE' || { echo "FAIL: init job must create the role"; exit 1; }
echo "$job" | grep -q 'WHERE NOT EXISTS' || { echo "FAIL: init job must be idempotent"; exit 1; }

dump=$(echo "$built" | yq e 'select(.kind == "CronJob" and .metadata.name == "nextcloud-db-dump")' -)
[ "$(echo "$dump" | yq e '.spec.schedule' -)" = "15 2 * * *" ] || { echo "FAIL: dump must run before the 02:45 host rsync"; exit 1; }
pvc=$(echo "$built" | yq e 'select(.kind == "PersistentVolumeClaim" and .metadata.name == "nextcloud-db-dumps")' -)
[ "$(echo "$pvc" | yq e '.spec.storageClassName' -)" = "local-path" ] || { echo "FAIL: dumps on local-path so rsync covers them"; exit 1; }

route=$(echo "$built" | yq e 'select(.kind == "IngressRoute" and .metadata.name == "nextcloud")' -)
echo "$route" | grep -qF 'Host(`cloud.local.fabriciooml.dev`)' || { echo "FAIL: LAN host missing"; exit 1; }
[ "$(echo "$route" | yq e '.spec.routes[0].services[0].port' -)" = "8080" ] || { echo "FAIL: chart service listens on 8080"; exit 1; }

echo "PASS"
