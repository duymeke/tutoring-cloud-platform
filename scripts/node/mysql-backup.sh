#!/bin/bash
# Logical backup of the tutoring database to S3 (backups/ expires after 14 days by bucket lifecycle).
# Runs on both hosts from cron but only does work on the writable one, so it keeps
# working after a failover.
set -euo pipefail
export PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
set -a
# shellcheck disable=SC1091
. /etc/tutoring/node.env
set +a

[ "$(mysql -Nse 'SELECT @@global.read_only')" = "0" ] || exit 0

ts=$(date -u +%Y%m%dT%H%M%SZ)
key="backups/mysql/$(date -u +%Y/%m/%d)/tutoring-$ts.sql.gz"
start=$(date +%s)
mysqldump --single-transaction --routines --triggers --events --set-gtid-purged=OFF \
  --databases tutoring | gzip -6 | aws s3 cp - "s3://$BUCKET/$key" --sse AES256 --region "$REGION"
echo "[$(date -Is)] backup ok s3://$BUCKET/$key in $(($(date +%s) - start))s"

aws cloudwatch put-metric-data --region "$REGION" --namespace Tutoring/MySQL \
  --dimensions "Prefix=${SSM_PREFIX#/}" --metric-name BackupSucceeded --value 1 --unit Count
