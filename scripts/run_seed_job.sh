#!/usr/bin/env bash
# Run scripts/seed_dspace.py inside the cluster as a Kubernetes Job, so GeoInfo's files move at
# datacenter speed and the run survives a closed Cloud Shell tab. Same arguments as the script.
#
# Usage:  DSPACE_EMAIL=you@nmt.edu DSPACE_PASSWORD=... scripts/run_seed_job.sh [seed_dspace.py args]
#         e.g. scripts/run_seed_job.sh                      # 10 per series (the default)
#              scripts/run_seed_job.sh --series gm,ofgm --count 10000
#
# The credentials go into a Kubernetes Secret, not the Job spec. Re-running is safe: items
# already imported are skipped. Starting it again deletes the running Job first.
set -euo pipefail
cd "$(dirname "$0")/.."

NS=${NS:-dspace}
JOB=geoinfo-seed
: "${DSPACE_EMAIL:?export DSPACE_EMAIL (a DSpace administrator)}"
: "${DSPACE_PASSWORD:?export DSPACE_PASSWORD}"
URL=${DSPACE_URL:-$(cd envs/prod/app && terraform output -raw url)}
ARGS=("$@")
echo "DSpace:    $URL"
echo "Arguments: ${ARGS[*]+${ARGS[*]}}"

kubectl -n "$NS" create configmap geoinfo-seed-script --from-file=scripts/seed_dspace.py \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create secret generic geoinfo-seed-login \
  --from-literal=DSPACE_EMAIL="$DSPACE_EMAIL" --from-literal=DSPACE_PASSWORD="$DSPACE_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" delete job "$JOB" --ignore-not-found --wait=true

# ${ARGS[@]+...}: macOS bash 3.2 treats an empty array as unbound under set -u.
args_json=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' ${ARGS[@]+"${ARGS[@]}"})
kubectl -n "$NS" apply -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB}
  labels: {app: geoinfo-seed}
spec:
  # Done items are skipped, so an interrupted pod just starts over.
  backoffLimit: 4
  ttlSecondsAfterFinished: 604800
  template:
    metadata:
      labels: {app: geoinfo-seed}
      annotations:
        # Autopilot otherwise moves pods off nodes it scales down, killing the run mid-way.
        cluster-autoscaler.kubernetes.io/safe-to-evict: "false"
    spec:
      restartPolicy: Never
      containers:
        - name: seed
          # The script is standard-library Python; it downloads its GeoInfo parser (pinned,
          # checksummed) from invenio-infra through the cluster's NAT.
          image: python:3.12-slim
          command: [python3, -u, /seed/seed_dspace.py]
          args: ${args_json}
          env:
            - {name: DSPACE_URL, value: "${URL}"}
            - {name: XDG_CACHE_HOME, value: /tmp}
          envFrom:
            - secretRef: {name: geoinfo-seed-login}
          resources:
            # Files (up to --max-file-mb, default 250) are held in memory while uploading.
            requests: {cpu: 500m, memory: 2Gi, ephemeral-storage: 1Gi}
            limits: {cpu: 500m, memory: 2Gi, ephemeral-storage: 1Gi}
          volumeMounts:
            - {name: script, mountPath: /seed}
      volumes:
        - name: script
          configMap: {name: geoinfo-seed-script}
EOF

echo
echo "Started. Follow with:  kubectl -n $NS logs -f job/$JOB"
echo "(Ctrl-C stops following, not the job.)"
