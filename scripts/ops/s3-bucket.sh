#!/bin/bash
# Create or delete an S3 bucket from Terraform (terraform_data + local-exec).
# Why: AWS Academy Learner Lab's service control policy denies s3:GetBucketObjectLockConfiguration,
# which the aws_s3_bucket resource always reads, so Terraform cannot manage the bucket itself.
# Everything else about the bucket (versioning, encryption, policy, lifecycle…) stays in Terraform.
#   s3-bucket.sh create <bucket> <region>   # idempotent: adopts an existing bucket you own
#   s3-bucket.sh delete <bucket>            # empties every version + delete marker, then deletes
set -euo pipefail
action=$1
bucket=$2

case "$action" in
  create)
    region=$3
    if aws s3api head-bucket --bucket "$bucket" 2>/dev/null; then
      echo "bucket $bucket already exists"
    elif [ "$region" = "us-east-1" ]; then
      aws s3api create-bucket --bucket "$bucket" --region "$region" >/dev/null
    else
      aws s3api create-bucket --bucket "$bucket" --region "$region" \
        --create-bucket-configuration "LocationConstraint=$region" >/dev/null
    fi
    aws s3api wait bucket-exists --bucket "$bucket"
    ;;
  delete)
    aws s3api head-bucket --bucket "$bucket" 2>/dev/null || exit 0
    while true; do
      objects=$(aws s3api list-object-versions --bucket "$bucket" --max-items 500 --output json \
        --query '{v: Versions[].{Key: Key, VersionId: VersionId}, d: DeleteMarkers[].{Key: Key, VersionId: VersionId}}' |
        jq -c '[(.v // [])[], (.d // [])[]]')
      [ "$objects" = "[]" ] && break
      aws s3api delete-objects --bucket "$bucket" --delete "{\"Objects\": $objects, \"Quiet\": true}" >/dev/null
    done
    aws s3api delete-bucket --bucket "$bucket"
    ;;
  *)
    echo "usage: s3-bucket.sh create <bucket> <region> | delete <bucket>" >&2
    exit 2
    ;;
esac
