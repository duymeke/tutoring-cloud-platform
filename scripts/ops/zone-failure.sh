#!/bin/bash
# Zone-failure drill for the app tier.
#   scripts/ops/zone-failure.sh fail us-east-1a   # take zone A out of the ASG and kill its agents
#   scripts/ops/zone-failure.sh restore            # give the ASG both app subnets back
# Run scripts/ops/probe.sh in another terminal to record what users saw.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=SCRIPTDIR/lib.sh
. scripts/ops/lib.sh

ASG="$PREFIX-k3s-agents"
ACTION=${1:?usage: zone-failure.sh fail <az> | restore}

subnet_of() {
  aws ec2 describe-subnets --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Tier,Values=app" "Name=availability-zone,Values=$1" \
    --query 'Subnets[0].SubnetId' --output text
}

if [ "$ACTION" = "fail" ]; then
  AZ=${2:?which zone, e.g. us-east-1a}
  OTHER=$(aws ec2 describe-subnets --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Tier,Values=app" \
    --query "Subnets[?AvailabilityZone!='$AZ'].SubnetId" --output text)
  echo "[$(ts)] ASG $ASG now launches only in $OTHER"
  aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$OTHER"
  IDS=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query "AutoScalingGroups[0].Instances[?AvailabilityZone=='$AZ'].InstanceId" --output text)
  echo "[$(ts)] terminating agents in $AZ: $IDS"
  for id in $IDS; do
    aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$id" --no-should-decrement-desired-capacity >/dev/null
  done
  echo "[$(ts)] zone $AZ is 'down'. Watch: kubectl get pods -o wide, the ALB target group and probe.sh"
elif [ "$ACTION" = "restore" ]; then
  ALL=$(aws ec2 describe-subnets --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Tier,Values=app" \
    --query 'Subnets[].SubnetId' --output text | tr '\t' ',')
  aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$ALL"
  echo "[$(ts)] ASG spans both app subnets again ($ALL); rebalancing will add a node in the recovered zone"
else
  echo "unknown action $ACTION"
  exit 2
fi
