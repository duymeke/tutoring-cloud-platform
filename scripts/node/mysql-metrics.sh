#!/bin/bash
# Every minute: replication lag (replica), connections (writable host), data disk usage.
set -euo pipefail
export PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
set -a
# shellcheck disable=SC1091
. /etc/tutoring/node.env
set +a
DIMS="Prefix=${SSM_PREFIX#/}"

put() {
  aws cloudwatch put-metric-data --region "$REGION" --namespace Tutoring/MySQL \
    --dimensions "$DIMS" --metric-name "$1" --value "$2" --unit "$3"
}

disk=$(df --output=pcent /var/lib/mysql | tail -1 | tr -dc '0-9')
put DataDiskUsedPercent "$disk" Percent

if [ "$(mysql -Nse 'SELECT @@global.read_only')" = "0" ]; then
  conns=$(mysql -Nse "SHOW GLOBAL STATUS LIKE 'Threads_connected'" | awk '{print $2}')
  put ThreadsConnected "$conns" Count
else
  status=$(mysql -e 'SHOW REPLICA STATUS\G')
  io=$(awk -F': ' '/ Replica_IO_Running:/{print $2}' <<<"$status")
  sql=$(awk -F': ' '/ Replica_SQL_Running:/{print $2}' <<<"$status")
  lag=$(awk -F': ' '/ Seconds_Behind_Source:/{print $2}' <<<"$status")
  # Broken replication sends nothing: the alarm treats missing data as breaching.
  if [ "$io" = "Yes" ] && [ "$sql" = "Yes" ] && [ "$lag" != "NULL" ]; then
    put ReplicaLagSeconds "$lag" Seconds
  fi
fi
