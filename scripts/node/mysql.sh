#!/bin/bash
# MySQL 8 host: data on its own EBS volume, GTID replication, least-privilege roles,
# variant password policy, scheduled logical backups and CloudWatch metrics.
# MYSQL_ROLE=primary|replica comes from /etc/tutoring/node.env.
set -euo pipefail
# shellcheck source=SCRIPTDIR/common.sh
. /opt/bootstrap/common.sh

log "mysql bootstrap: role=$MYSQL_ROLE server_id=$SERVER_ID"
retry apt-get update -y
retry apt-get install -y mysql-server jq rsync gzip
harden
systemctl stop mysql

# --- 1. data on the separate persistent disk ------------------------------------------
DEV="/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${DATA_VOLUME_ID//-/}"
for _ in $(seq 1 90); do [ -e "$DEV" ] && break; sleep 5; done
[ -e "$DEV" ] || { log "data volume $DATA_VOLUME_ID not attached"; exit 1; }
blkid "$DEV" >/dev/null || mkfs.ext4 -q -L mysqldata "$DEV"
mkdir -p /mnt/mysqldata
mount "$DEV" /mnt/mysqldata
if [ -z "$(find /mnt/mysqldata -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)" ]; then
  log "empty data volume: seeding from the package datadir"
  rsync -a /var/lib/mysql/ /mnt/mysqldata/
fi
umount /mnt/mysqldata
UUID=$(blkid -s UUID -o value "$DEV")
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID /var/lib/mysql ext4 defaults,nofail 0 2" >>/etc/fstab
mount /var/lib/mysql
chown -R mysql:mysql /var/lib/mysql

# --- 2. server config: replication-ready, X protocol port closed --------------------------
MY_IP=$(imds local-ipv4)
cat >/etc/mysql/mysql.conf.d/zz-tutoring.cnf <<EOF
[mysqld]
bind-address               = 0.0.0.0
mysqlx                     = OFF
server-id                  = $SERVER_ID
report_host                = $MY_IP
log_bin                    = mysql-bin
binlog_format              = ROW
binlog_expire_logs_seconds = 1209600
gtid_mode                  = ON
enforce_gtid_consistency   = ON
relay_log                  = relay-bin
skip_name_resolve          = ON
max_connections            = 150
innodb_buffer_pool_size    = 256M
EOF
systemctl enable --now mysql
until mysqladmin ping --silent; do sleep 2; done

# --- 3. secrets: SSM -> 0400 files, never in user data or on the command line ------------
for u in admin app_rw app_ro repl; do write_secret "db/${u}_password" "$SECRETS_DIR/${u}_password"; done
pw() { cat "$SECRETS_DIR/$1_password"; }

# --- 4. variant password policy (min 16, symbol required), enforced by the server ---------
installed=$(mysql -Nse "SELECT COUNT(*) FROM mysql.component WHERE component_urn='file://component_validate_password'")
[ "$installed" = "1" ] || mysql -e "INSTALL COMPONENT 'file://component_validate_password'"
mysql <<SQL
SET PERSIST validate_password.policy = 'MEDIUM';
SET PERSIST validate_password.length = ${PASSWORD_MIN_LENGTH};
SET PERSIST validate_password.mixed_case_count = 1;
SET PERSIST validate_password.number_count = 1;
SET PERSIST validate_password.special_char_count = 1;
SQL

# --- 5. roles ----------------------------------------------------------------------------
if [ "$MYSQL_ROLE" = "primary" ]; then
  mysql -e "CREATE DATABASE IF NOT EXISTS tutoring CHARACTER SET utf8mb4"
  # shellcheck disable=SC2153
  for host in $APP_HOSTS; do
    mysql <<SQL
CREATE USER IF NOT EXISTS 'admin'@'$host' IDENTIFIED BY '$(pw admin)';
ALTER USER 'admin'@'$host' IDENTIFIED BY '$(pw admin)';
GRANT ALL PRIVILEGES ON tutoring.* TO 'admin'@'$host';
GRANT PROCESS, REPLICATION CLIENT ON *.* TO 'admin'@'$host';

CREATE USER IF NOT EXISTS 'app_rw'@'$host' IDENTIFIED BY '$(pw app_rw)' WITH MAX_USER_CONNECTIONS 60;
ALTER USER 'app_rw'@'$host' IDENTIFIED BY '$(pw app_rw)';
-- CREATE/ALTER/INDEX: the app creates its table on startup (see ADR-0003)
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX ON tutoring.* TO 'app_rw'@'$host';

CREATE USER IF NOT EXISTS 'app_ro'@'$host' IDENTIFIED BY '$(pw app_ro)' WITH MAX_USER_CONNECTIONS 10;
ALTER USER 'app_ro'@'$host' IDENTIFIED BY '$(pw app_ro)';
GRANT SELECT ON tutoring.* TO 'app_ro'@'$host';
SQL
  done
  # shellcheck disable=SC2153
  for host in $DB_HOSTS; do
    mysql <<SQL
CREATE USER IF NOT EXISTS 'repl'@'$host' IDENTIFIED BY '$(pw repl)';
ALTER USER 'repl'@'$host' IDENTIFIED BY '$(pw repl)';
GRANT REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO 'repl'@'$host';
SQL
  done
  log "primary ready"
else
  # Replica: wait for the primary to create the replication user, then follow it by GTID.
  log "waiting for primary $PEER_IP"
  until MYSQL_PWD="$(pw repl)" mysql -h "$PEER_IP" -u repl --ssl-mode=REQUIRED -e 'SELECT 1' >/dev/null 2>&1; do sleep 10; done
  configured=$(mysql -Nse "SELECT COUNT(*) FROM performance_schema.replication_connection_configuration")
  if [ "$configured" = "0" ]; then
    mysql <<SQL
CHANGE REPLICATION SOURCE TO
  SOURCE_HOST = '$PEER_IP', SOURCE_PORT = 3306,
  SOURCE_USER = 'repl', SOURCE_PASSWORD = '$(pw repl)',
  SOURCE_AUTO_POSITION = 1, SOURCE_SSL = 1, GET_SOURCE_PUBLIC_KEY = 1;
START REPLICA;
SQL
  fi
  mysql -e "SET PERSIST read_only = ON; SET PERSIST super_read_only = ON;"
  log "replica following $PEER_IP"
fi

# --- 6. backups and metrics ------------------------------------------------------------------
install -m 0750 /opt/bootstrap/mysql-backup.sh /usr/local/bin/mysql-backup
install -m 0750 /opt/bootstrap/mysql-metrics.sh /usr/local/bin/mysql-metrics
BACKUP_EVERY=$((RPO_HOURS / 2 > 0 ? RPO_HOURS / 2 : 1)) # logical dump twice per RPO window
cat >/etc/cron.d/tutoring-mysql <<EOF
SHELL=/bin/bash
PATH=/snap/bin:/usr/local/bin:/usr/bin:/bin
15 */$BACKUP_EVERY * * * root /usr/local/bin/mysql-backup >>/var/log/mysql-backup.log 2>&1
* * * * * root /usr/local/bin/mysql-metrics >/dev/null 2>&1
EOF

install_cwagent ', { "file_path": "/var/log/mysql/error.log", "log_group_name": "'"$LOG_GROUP_MYSQL"'", "log_stream_name": "{instance_id}/error" },
  { "file_path": "/var/log/mysql-backup.log", "log_group_name": "'"$LOG_GROUP_MYSQL"'", "log_stream_name": "{instance_id}/backup" }'

log "mysql bootstrap done"
