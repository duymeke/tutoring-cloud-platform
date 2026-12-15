#!/bin/bash
# Security evidence: each DB role can do its job and is DENIED one thing it must not do;
# a weak password is rejected by MySQL and by the app's /api/admin/check-password.
# Runs the client side on the k3s server (an app-subnet host, like the pods).
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh

SERVER=$(instance_id k3s-server)
PRIMARY=$(instance_id mysql-primary)

echo "===== role checks from the app tier ($SERVER) ====="
ssm_run "$SERVER" 300 "set -u
export PATH=/snap/bin:\$PATH DEBIAN_FRONTEND=noninteractive
command -v mysql >/dev/null || apt-get install -y -qq mysql-client-core-8.0 >/dev/null
get() { aws ssm get-parameter --region $AWS_REGION --with-decryption --name /$PREFIX/db/\$1_password --query Parameter.Value --output text; }
try() { # user, expectation, sql
  echo \"--- \$1 (\$2): \$3\"
  MYSQL_PWD=\"\$(get \$1)\" mysql -h mysql.tutoring.internal -u \$1 -e \"\$3\" tutoring 2>&1 | tail -3
}
try app_ro ALLOWED 'SELECT COUNT(*) FROM items'
try app_ro DENIED  \"INSERT INTO items (title, description, created_at) VALUES ('ro', 'x', NOW())\"
try app_rw ALLOWED \"INSERT INTO items (title, description, created_at) VALUES ('role check', 'app_rw insert', NOW())\"
try app_rw DENIED  'DROP TABLE items'
try app_rw DENIED  'SELECT user, host FROM mysql.user'
try admin  ALLOWED 'SHOW GRANTS'
try admin  DENIED  \"CREATE USER 'intruder'@'%' IDENTIFIED BY 'Xx-1234567890-abc!'\"
try admin  DENIED  'SHUTDOWN'"

echo "===== password policy enforced by MySQL (primary $PRIMARY) ====="
ssm_run "$PRIMARY" 60 "mysql -e \"SHOW VARIABLES LIKE 'validate_password%'\"
echo '--- weak password (expect ERROR 1819):'
mysql -e \"CREATE USER 'weak'@'localhost' IDENTIFIED BY 'Tutor2026!'\" 2>&1 || true
echo '--- strength scores:'
mysql -e \"SELECT VALIDATE_PASSWORD_STRENGTH('Tutor2026!') AS weak_10_chars, VALIDATE_PASSWORD_STRENGTH('Tutoring-Sessions-2026!') AS strong_23_chars\""

echo "===== password policy enforced by the app ====="
URL="https://$(alb_dns)"
for p in 'Tutor2026!' 'TutoringSessions2026' 'Tutoring-Sessions-2026!'; do
  echo "--- $p"
  curl -sk -H 'content-type: application/json' -d "{\"password\":\"$p\"}" "$URL/api/admin/check-password"
  echo
done
