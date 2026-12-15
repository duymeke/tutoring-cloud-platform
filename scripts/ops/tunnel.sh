#!/bin/bash
# Open Grafana (localhost:3000) or Prometheus (localhost:9090) through SSM port forwarding.
#   scripts/ops/tunnel.sh grafana | prometheus
# Needs the Session Manager plugin for the AWS CLI on your laptop.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh
case "${1:-grafana}" in
  grafana) remote=30300 local=3000 ;;
  prometheus) remote=30900 local=9090 ;;
  *) echo "grafana or prometheus"; exit 2 ;;
esac
echo "Grafana user: admin, password: aws ssm get-parameter --with-decryption --name /$PREFIX/app/grafana_admin_password"
aws ssm start-session --target "$(instance_id k3s-server)" --document-name AWS-StartPortForwardingSession \
  --parameters "portNumber=$remote,localPortNumber=$local"
