#!/bin/bash
# Run kubectl on the k3s server through SSM (the API is never exposed):
#   scripts/ops/kubectl.sh get pods -n tutoring -o wide
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh
args=$(printf '%q ' "$@")
ssm_run "$(instance_id k3s-server)" 120 "KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl $args"
