#!/bin/bash
# k3s server (control plane). Tainted, so app pods run on the agents only.
set -euo pipefail
# shellcheck source=SCRIPTDIR/common.sh
. /opt/bootstrap/common.sh

log "k3s server bootstrap"
retry apt-get update -y
retry apt-get install -y jq gettext-base
harden

AZ=$(imds placement/availability-zone)
K3S_TOKEN=$(ssm_get k3s/token)
export K3S_TOKEN
retry curl -sfL -o /tmp/k3s-install.sh https://get.k3s.io
INSTALL_K3S_CHANNEL=v1.31 sh /tmp/k3s-install.sh server \
  --node-taint node-role.kubernetes.io/control-plane=true:NoSchedule \
  --node-label "topology.kubernetes.io/zone=$AZ" \
  --tls-san "$K3S_SERVER_IP" \
  --write-kubeconfig-mode 0600 \
  --secrets-encryption
unset K3S_TOKEN
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done

# App secrets for the deploy step: SSM -> root-only 0400 files on this host.
write_secret app/secret_key "$SECRETS_DIR/secret_key"
write_secret db/app_rw_password "$SECRETS_DIR/app_rw_password"
write_secret app/grafana_admin_password "$SECRETS_DIR/grafana_admin_password"

install -m 0750 /opt/bootstrap/tutoring-deploy.sh /usr/local/bin/tutoring-deploy
install -m 0750 /opt/bootstrap/ecr-refresh.sh /usr/local/bin/ecr-refresh
install -m 0750 /opt/bootstrap/node-cleanup.sh /usr/local/bin/node-cleanup
cat >/etc/cron.d/tutoring-k3s <<'EOF'
SHELL=/bin/bash
PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
KUBECONFIG=/etc/rancher/k3s/k3s.yaml
# ECR tokens last 12 h: refresh the image pull secret every 6 h
0 */6 * * * root /usr/local/bin/ecr-refresh >>/var/log/ecr-refresh.log 2>&1
# Remove nodes the Auto Scaling group terminated (NotReady for > 10 min)
*/5 * * * * root /usr/local/bin/node-cleanup >>/var/log/node-cleanup.log 2>&1
EOF

install_cwagent ''

# If this server was replaced, redeploy the last good release on its own.
if current=$(aws s3 cp "s3://$BUCKET/deploy/current" - --region "$REGION" 2>/dev/null); then
  log "redeploying last release $current"
  /usr/local/bin/tutoring-deploy "$current" || log "redeploy failed; run the deploy workflow"
fi
log "k3s server ready"
