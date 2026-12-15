#!/bin/bash
# DB failover drill: promote the replica and point mysql.tutoring.internal at it.
#   scripts/ops/db-failover.sh            # planned: fence the old primary first (no data loss)
#   scripts/ops/db-failover.sh --crash    # unplanned: stop the primary VM first, then promote
# Prints timestamps so you can compute downtime (RTO) and compare item ids (RPO).
# Run scripts/ops/probe.sh in another terminal during the drill.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh

MODE=${1:-planned}
ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name tutoring.internal \
  --query 'HostedZones[0].Id' --output text | sed 's|/hostedzone/||')
CURRENT_IP=$(aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
  --query "ResourceRecordSets[?Name=='mysql.tutoring.internal.'].ResourceRecords[0].Value" --output text)

PRIMARY=""
REPLICA=""
for role in mysql-primary mysql-replica; do
  id=$(instance_id "$role" || true)
  [ -n "$id" ] || continue
  if [ "$(private_ip "$id")" = "$CURRENT_IP" ]; then PRIMARY=$id; else REPLICA=$id; fi
done
# after a crash drill the old primary is stopped; find it by IP
[ -n "$PRIMARY" ] || PRIMARY=$(aws ec2 describe-instances --filters "Name=private-ip-address,Values=$CURRENT_IP" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
[ -n "$REPLICA" ] || { echo "no running replica found"; exit 1; }
NEW_IP=$(private_ip "$REPLICA")
echo "[$(ts)] current primary $PRIMARY ($CURRENT_IP) -> promoting $REPLICA ($NEW_IP), mode=$MODE"

T0=$(date +%s)
if [ "$MODE" = "--crash" ]; then
  echo "[$(ts)] stopping primary VM (simulated crash)"
  aws ec2 stop-instances --instance-ids "$PRIMARY" --force >/dev/null
else
  echo "[$(ts)] fencing old primary (read-only) and waiting for the replica to catch up"
  ssm_run "$PRIMARY" 60 "mysql -e 'SET GLOBAL super_read_only = ON; SELECT @@global.gtid_executed\\G'"
fi

echo "[$(ts)] promoting replica"
ssm_run "$REPLICA" 120 "set -e
for i in \$(seq 1 30); do
  lag=\$(mysql -e 'SHOW REPLICA STATUS\\G' | awk -F': ' '/ Seconds_Behind_Source:/{print \$2}')
  [ \"\$lag\" = '0' ] || [ \"\$lag\" = 'NULL' ] && break; sleep 1
done
mysql -e 'STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF;'
mysql -e 'SELECT @@hostname, @@global.read_only, MAX(id) AS last_item_id FROM tutoring.items'"

echo "[$(ts)] repointing mysql.tutoring.internal -> $NEW_IP"
aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "$(jq -n --arg ip "$NEW_IP" \
  '{Changes: [{Action: "UPSERT", ResourceRecordSet: {Name: "mysql.tutoring.internal", Type: "A", TTL: 10, ResourceRecords: [{Value: $ip}]}}]}')" >/dev/null

echo "[$(ts)] restarting app pods so pooled connections move to the new primary"
ssm_run "$(instance_id k3s-server)" 300 "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
kubectl -n tutoring rollout restart deploy/tutoring-app && kubectl -n tutoring rollout status deploy/tutoring-app --timeout=240s"

echo "[$(ts)] failover finished in $(($(date +%s) - T0)) s (see probe CSV for user-visible downtime)"
echo "Rebuild a replica afterwards: see docs/runbooks.md#rebuild-replica"
