#!/bin/bash
# Deploy one release (image tag = git SHA) to the k3s cluster. Used by CI and by hand:
#   scripts/ops/deploy.sh <git-sha>
# Uploads k8s/ to S3, runs tutoring-deploy on the k3s server via SSM (no SSH, no open
# API port), and fails if the rollout does not become ready (the server rolls back).
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh

SHA=${1:?usage: deploy.sh <git-sha>}
aws ecr describe-images --repository-name "$PREFIX/tutoring-app" --image-ids "imageTag=$SHA" >/dev/null \
  || { echo "image $ECR_URL:$SHA not found — build and push it first"; exit 1; }

echo "[$(ts)] uploading manifests for $SHA"
aws s3 sync --delete --only-show-errors k8s/ "s3://$BUCKET/deploy/$SHA/k8s/"

SERVER=$(instance_id k3s-server)
[ -n "$SERVER" ] || { echo "k3s server not running"; exit 1; }
echo "[$(ts)] running tutoring-deploy on $SERVER"
if ssm_run "$SERVER" 900 "/usr/local/bin/tutoring-deploy $SHA"; then
  echo "$SHA" | aws s3 cp - "s3://$BUCKET/deploy/current"
  echo "[$(ts)] deployed $SHA"
else
  echo "[$(ts)] DEPLOY FAILED — the server rolled back to the previous ReplicaSet"
  exit 1
fi
