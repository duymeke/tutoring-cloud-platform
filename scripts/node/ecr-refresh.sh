#!/bin/bash
# Refresh the ECR pull secret used by the app pods (ECR tokens expire after 12 h).
set -euo pipefail
export PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
set -a
# shellcheck disable=SC1091
. /etc/tutoring/node.env
set +a

registry="${ECR_URL%%/*}"
kubectl get namespace tutoring >/dev/null 2>&1 || kubectl create namespace tutoring
aws ecr get-login-password --region "$REGION" |
  kubectl -n tutoring create secret docker-registry ecr-pull \
    --docker-server="$registry" --docker-username=AWS --docker-password="$(cat)" \
    --dry-run=client -o yaml | kubectl apply -f -
echo "[$(date -Is)] ecr pull secret refreshed"
