#!/bin/bash
# k3s agent (worker) launched by the Auto Scaling group in either zone.
set -euo pipefail
# shellcheck source=SCRIPTDIR/common.sh
. /opt/bootstrap/common.sh

log "k3s agent bootstrap"
retry apt-get update -y
retry apt-get install -y jq
harden

AZ=$(imds placement/availability-zone)
TYPE=$(imds instance-type)
log "waiting for the k3s server at $K3S_SERVER_IP:6443"
until timeout 3 bash -c "</dev/tcp/$K3S_SERVER_IP/6443" 2>/dev/null; do sleep 10; done

K3S_TOKEN=$(ssm_get k3s/token)
export K3S_TOKEN
export K3S_URL="https://$K3S_SERVER_IP:6443"
retry curl -sfL -o /tmp/k3s-install.sh https://get.k3s.io
INSTALL_K3S_CHANNEL=v1.31 sh /tmp/k3s-install.sh agent \
  --node-label "topology.kubernetes.io/zone=$AZ" \
  --node-label "node.kubernetes.io/instance-type=$TYPE"
unset K3S_TOKEN

# Ship the app's JSON logs (one stream per instance) to CloudWatch Logs.
install_cwagent ', { "file_path": "/var/log/containers/tutoring-app-*_tutoring_app-*.log", "log_group_name": "'"$LOG_GROUP_APP"'", "log_stream_name": "{instance_id}/app" }'
log "k3s agent joined"
