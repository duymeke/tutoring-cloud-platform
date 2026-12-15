#!/bin/bash
# Zero-downtime rotation of the app_rw MySQL password (MySQL 8 dual passwords):
#  1. ALTER USER ... RETAIN CURRENT PASSWORD   (old and new both work)
#  2. store the new value in SSM, refresh the 0400 file and the k8s Secret, restart pods
#  3. ALTER USER ... DISCARD OLD PASSWORD      (old one stops working)
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh

PRIMARY_IP=$(aws route53 list-resource-record-sets --hosted-zone-id "$(aws route53 list-hosted-zones-by-name \
  --dns-name tutoring.internal --query 'HostedZones[0].Id' --output text | sed 's|/hostedzone/||')" \
  --query "ResourceRecordSets[?Name=='mysql.tutoring.internal.'].ResourceRecords[0].Value" --output text)
PRIMARY=$(aws ec2 describe-instances --filters "Name=private-ip-address,Values=$PRIMARY_IP" "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
SERVER=$(instance_id k3s-server)
PARAM="/$PREFIX/db/app_rw_password"

echo "[$(ts)] 1/3 new password on $PRIMARY (old one retained)"
# The new password is generated ON the DB host and written to SSM from there: it never passes
# through this laptop, the SSM command text or the shell history.
ssm_run "$PRIMARY" 120 "set -euo pipefail
export PATH=/snap/bin:\$PATH
NEW=\$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 22)-\$(tr -dc '!#%*=+' </dev/urandom | head -c 2)Aa1
. /etc/tutoring/node.env
for host in \$APP_HOSTS; do
  mysql -e \"ALTER USER 'app_rw'@'\$host' IDENTIFIED BY '\$NEW' RETAIN CURRENT PASSWORD\"
done
aws ssm put-parameter --region $AWS_REGION --name $PARAM --type SecureString --overwrite --value \"\$NEW\" >/dev/null
umask 077; printf '%s' \"\$NEW\" > /etc/tutoring/secrets/app_rw_password.tmp
chmod 0400 /etc/tutoring/secrets/app_rw_password.tmp
mv -f /etc/tutoring/secrets/app_rw_password.tmp /etc/tutoring/secrets/app_rw_password
echo rotated"

echo "[$(ts)] 2/3 refresh secret file on the k3s server and restart pods"
ssm_run "$SERVER" 400 "set -euo pipefail
export PATH=/snap/bin:/usr/local/bin:\$PATH KUBECONFIG=/etc/rancher/k3s/k3s.yaml
umask 077
aws ssm get-parameter --region $AWS_REGION --with-decryption --name $PARAM --query Parameter.Value --output text > /etc/tutoring/secrets/app_rw_password.tmp
chmod 0400 /etc/tutoring/secrets/app_rw_password.tmp && mv -f /etc/tutoring/secrets/app_rw_password.tmp /etc/tutoring/secrets/app_rw_password
kubectl -n tutoring create secret generic app-secrets --from-file=secret_key=/etc/tutoring/secrets/secret_key \
  --from-file=db_password=/etc/tutoring/secrets/app_rw_password --dry-run=client -o yaml | kubectl apply -f -
kubectl -n tutoring rollout restart deploy/tutoring-app
kubectl -n tutoring rollout status deploy/tutoring-app --timeout=300s"

echo "[$(ts)] 3/3 discard the old password"
ssm_run "$PRIMARY" 60 ". /etc/tutoring/node.env
for host in \$APP_HOSTS; do mysql -e \"ALTER USER 'app_rw'@'\$host' DISCARD OLD PASSWORD\"; done
mysql -e \"SELECT user, host, password_last_changed FROM mysql.user WHERE user = 'app_rw'\""
echo "[$(ts)] app_rw rotated with no downtime"
