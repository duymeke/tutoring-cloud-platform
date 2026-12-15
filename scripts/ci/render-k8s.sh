#!/bin/bash
# Render k8s/ with sample values (same envsubst list as tutoring-deploy) for schema checks in CI.
set -euo pipefail
OUT=${1:-/tmp/k8s-rendered}
export IMAGE=123456789012.dkr.ecr.us-east-1.amazonaws.com/ci/tutoring-app:0123456789abcdef GIT_SHA=0123456789abcdef
export APP_NAME="Tutoring sessions" APP_OWNER="CI render" BUCKET=example-bucket DB_HOST=mysql.tutoring.internal
export PASSWORD_MIN_LENGTH=16 HPA_CPU_TARGET=50 REGION=us-east-1
# shellcheck disable=SC2016
VARS='${IMAGE} ${GIT_SHA} ${APP_NAME} ${APP_OWNER} ${BUCKET} ${DB_HOST} ${PASSWORD_MIN_LENGTH} ${HPA_CPU_TARGET} ${REGION}'
rm -rf "$OUT" && mkdir -p "$OUT"
cd "$(dirname "$0")/../../k8s"
find . -name '*.yaml' | while read -r f; do
  mkdir -p "$OUT/$(dirname "$f")"
  envsubst "$VARS" <"$f" >"$OUT/$f"
done
echo "$OUT"
