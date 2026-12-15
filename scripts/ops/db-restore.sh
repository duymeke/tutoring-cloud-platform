#!/bin/bash
# Restore drill against the 1 h RTO: replication copies mistakes too, so recover from the
# latest logical backup in S3.
#   scripts/ops/db-restore.sh --simulate-loss   # DROP the database first (the disaster), then restore
#   scripts/ops/db-restore.sh                   # restore the latest dump over the current data
# Prints the dump used (its time = recovery point) and the total time (compare with RTO).
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh

ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name tutoring.internal --query 'HostedZones[0].Id' --output text | sed 's|/hostedzone/||')
PRIMARY_IP=$(aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
  --query "ResourceRecordSets[?Name=='mysql.tutoring.internal.'].ResourceRecords[0].Value" --output text)
PRIMARY=$(aws ec2 describe-instances --filters "Name=private-ip-address,Values=$PRIMARY_IP" "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)

LATEST=$(aws s3 ls "s3://$BUCKET/backups/mysql/" --recursive | sort | tail -1 | awk '{print $4}')
[ -n "$LATEST" ] || { echo "no backups yet in s3://$BUCKET/backups/mysql/"; exit 1; }
echo "[$(ts)] primary $PRIMARY ($PRIMARY_IP); latest backup: $LATEST"

T0=$(date +%s)
if [ "${1:-}" = "--simulate-loss" ]; then
  echo "[$(ts)] DISASTER: dropping database tutoring on the primary (replicates to the replica too)"
  ssm_run "$PRIMARY" 60 "mysql -e 'SELECT COUNT(*) AS items_before, MAX(id) AS last_id FROM tutoring.items; DROP DATABASE tutoring;'"
fi

echo "[$(ts)] restoring $LATEST"
ssm_run "$PRIMARY" 3000 "set -euo pipefail
export PATH=/snap/bin:\$PATH
aws s3 cp --region $AWS_REGION s3://$BUCKET/$LATEST - | gunzip | mysql
mysql -e 'SELECT COUNT(*) AS items_after, MAX(id) AS last_id, MAX(created_at) AS newest FROM tutoring.items'"

URL="https://$(alb_dns)"
echo "[$(ts)] waiting for the app to report ready at $URL/readyz"
until [ "$(curl -sk -o /dev/null -w '%{http_code}' "$URL/readyz")" = "200" ]; do sleep 2; done
echo "[$(ts)] RESTORED in $(($(date +%s) - T0)) s (RTO target 3600 s)"
