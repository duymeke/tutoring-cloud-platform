#!/bin/bash
# Runs ON the k3s server (called by CI through SSM Run Command, or by hand):
#   tutoring-deploy <git-sha>
# 1. downloads the manifests CI uploaded to s3://$BUCKET/deploy/<sha>/
# 2. creates the Kubernetes Secrets from the 0400 files fetched from SSM at boot
# 3. renders and applies the manifests with image <ECR_URL>:<sha>
# 4. waits for the rollout; if readiness fails, rolls back and exits non-zero (CI fails).
set -euo pipefail
export PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
set -a
# shellcheck disable=SC1091
. /etc/tutoring/node.env
set +a

SHA=${1:?usage: tutoring-deploy <git-sha>}
[[ "$SHA" =~ ^[0-9a-f]{7,40}$ ]] || { echo "bad sha: $SHA"; exit 2; }
WORK=/opt/tutoring/releases/$SHA
SECRETS=/etc/tutoring/secrets

echo "== deploy $SHA"
mkdir -p "$WORK"
aws s3 sync --region "$REGION" --delete "s3://$BUCKET/deploy/$SHA/" "$WORK/src/"

kubectl apply -f "$WORK/src/k8s/00-namespaces.yaml"
/usr/local/bin/ecr-refresh

# Kubernetes Secrets are created here, at deploy time, never stored in git.
kubectl -n tutoring create secret generic app-secrets \
  --from-file=secret_key="$SECRETS/secret_key" \
  --from-file=db_password="$SECRETS/app_rw_password" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-file=admin-password="$SECRETS/grafana_admin_password" \
  --dry-run=client -o yaml | kubectl apply -f -

export IMAGE="$ECR_URL:$SHA" GIT_SHA="$SHA"
export APP_NAME APP_OWNER BUCKET DB_HOST PASSWORD_MIN_LENGTH HPA_CPU_TARGET REGION
# shellcheck disable=SC2016  # literal list of variables envsubst may replace
VARS='${IMAGE} ${GIT_SHA} ${APP_NAME} ${APP_OWNER} ${BUCKET} ${DB_HOST} ${PASSWORD_MIN_LENGTH} ${HPA_CPU_TARGET} ${REGION}'
rm -rf "$WORK/rendered" && mkdir -p "$WORK/rendered"
(cd "$WORK/src/k8s" && find . -name '*.yaml' ! -name '00-namespaces.yaml') | sort | while read -r f; do
  mkdir -p "$WORK/rendered/$(dirname "$f")"
  envsubst "$VARS" <"$WORK/src/k8s/$f" >"$WORK/rendered/$f"
done
# Grafana dashboards are JSON files shipped as a ConfigMap
kubectl -n monitoring create configmap grafana-dashboards \
  --from-file="$WORK/src/k8s/monitoring/dashboards/" --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -R -f "$WORK/rendered/"

if ! kubectl -n tutoring rollout status deploy/tutoring-app --timeout=300s; then
  echo "!! rollout of $SHA failed readiness — rolling back"
  kubectl -n tutoring rollout undo deploy/tutoring-app
  kubectl -n tutoring rollout status deploy/tutoring-app --timeout=300s || true
  exit 1
fi
kubectl -n tutoring get deploy,rs,pods,hpa -o wide
echo "== deployed $SHA"
