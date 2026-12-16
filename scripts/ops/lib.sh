#!/bin/bash
# Helpers for the operator scripts (run from your laptop or CI with AWS credentials).
set -euo pipefail

PREFIX=${PREFIX:-ci-dinmukhamed-suleim-7398}
export AWS_REGION=${AWS_REGION:-us-east-1}
export AWS_DEFAULT_REGION=$AWS_REGION
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="$PREFIX-data-$ACCOUNT"
ECR_URL="$ACCOUNT.dkr.ecr.$AWS_REGION.amazonaws.com/$PREFIX/tutoring-app"
export PREFIX ACCOUNT BUCKET ECR_URL

ts() { date -u +%H:%M:%S; }

# Instance id of the running instance with tag Role=<role> (first one).
instance_id() {
  aws ec2 describe-instances \
    --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Role,Values=$1" "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}'
}

private_ip() {
  aws ec2 describe-instances --instance-ids "$1" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text
}

alb_dns() {
  aws elbv2 describe-load-balancers --names "$(echo "$PREFIX-alb" | cut -c1-32)" \
    --query 'LoadBalancers[0].DNSName' --output text
}

# Run a shell script on an instance through SSM Run Command; print output; return its exit code.
# Usage: ssm_run <instance-id> <timeout-seconds> <script text>
ssm_run() {
  local id=$1 timeout=$2 script=$3 cmd status params
  # AWS-RunShellScript runs /bin/sh (dash on Ubuntu): feed the script to bash so pipefail etc. work
  params=$(jq -n --arg s "$script" '{commands: ["bash <<'"'"'SSM_SCRIPT_EOF'"'"'\n" + $s + "\nSSM_SCRIPT_EOF"], executionTimeout: ["'"$timeout"'"]}')
  cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
    --comment "$PREFIX ops" --parameters "$params" --timeout-seconds 60 \
    --query Command.CommandId --output text)
  while true; do
    sleep 3
    status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
      --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending | InProgress | Delayed) continue ;; esac
    break
  done
  aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
    --query '[StandardOutputContent,StandardErrorContent]' --output text
  [ "$status" = "Success" ]
}
