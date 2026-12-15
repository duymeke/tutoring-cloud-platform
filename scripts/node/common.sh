#!/bin/bash
# Shared helpers for every VM role. Sourced by the role scripts; never run directly.
set -euo pipefail
export PATH=/snap/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive

set -a
# shellcheck disable=SC1091
. /etc/tutoring/node.env
set +a
PREFIX="${SSM_PREFIX#/}"
export PREFIX
SECRETS_DIR=/etc/tutoring/secrets

log() { echo "[$(date -Is)] $*"; }

imds() {
  local token
  token=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')
  curl -sS -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$1"
}

# Read one SecureString from SSM Parameter Store (path relative to SSM_PREFIX).
ssm_get() {
  aws ssm get-parameter --region "$REGION" --with-decryption \
    --name "$SSM_PREFIX/$1" --query Parameter.Value --output text
}

# Fetch a secret into a root-only 0400 file. Never echo the value.
write_secret() {
  local name=$1 file=$2
  install -d -m 0700 "$SECRETS_DIR"
  (umask 077 && ssm_get "$name" >"$file.tmp")
  chmod 0400 "$file.tmp"
  mv -f "$file.tmp" "$file"
}

retry() {
  local n=0
  until "$@"; do
    n=$((n + 1))
    [ "$n" -ge 30 ] && return 1
    sleep 10
  done
}

# Baseline hardening: no SSH daemon (access is SSM Session Manager), automatic security patches.
harden() {
  systemctl disable --now ssh.socket ssh.service 2>/dev/null || true
  retry apt-get install -y unattended-upgrades
  cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
  # Reboot for kernel fixes at a quiet hour; the second zone keeps serving.
  cat >/etc/apt/apt.conf.d/52tutoring-reboot <<'EOF'
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:30";
EOF
}

# CloudWatch agent: memory/disk metrics + log shipping. $1 = extra "collect_list" JSON entries.
install_cwagent() {
  local extra_logs=$1
  retry curl -sSfo /tmp/cwagent.deb https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb
  dpkg -i -E /tmp/cwagent.deb
  cat >/opt/aws/amazon-cloudwatch-agent/etc/tutoring.json <<EOF
{
  "agent": { "metrics_collection_interval": 60, "run_as_user": "root" },
  "metrics": {
    "namespace": "CWAgent",
    "append_dimensions": { "InstanceId": "\${aws:InstanceId}", "AutoScalingGroupName": "\${aws:AutoScalingGroupName}" },
    "metrics_collected": {
      "mem": { "measurement": ["mem_used_percent"] },
      "disk": { "measurement": ["used_percent"], "resources": ["/"] }
    }
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          { "file_path": "/var/log/bootstrap.log", "log_group_name": "$LOG_GROUP_SYSTEM", "log_stream_name": "{instance_id}/bootstrap" },
          { "file_path": "/var/log/syslog", "log_group_name": "$LOG_GROUP_SYSTEM", "log_stream_name": "{instance_id}/syslog" }
          $extra_logs
        ]
      }
    }
  }
}
EOF
  /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 \
    -c file:/opt/aws/amazon-cloudwatch-agent/etc/tutoring.json -s
}
