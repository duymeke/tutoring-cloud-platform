# One-time setup of the protected remote state: an encrypted, versioned,
# private S3 bucket plus a DynamoDB table for state locking.
# Run once with local state:  terraform init && terraform apply
# Then copy the outputs into infra/envs/prod/backend.hcl.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.70"
    }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "prefix" {
  type    = string
  default = "ci-dinmukhamed-suleim-7398"
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.prefix
      ManagedBy = "terraform"
      Component = "tf-state"
    }
  }
}

data "aws_caller_identity" "me" {}

# Created by the AWS CLI: the Learner Lab SCP denies s3:GetBucketObjectLockConfiguration,
# which the aws_s3_bucket resource always reads. Its settings below are normal resources.
resource "terraform_data" "state_bucket" {
  input = "${var.prefix}-tfstate-${data.aws_caller_identity.me.account_id}"

  provisioner "local-exec" {
    command = "${path.module}/../../scripts/ops/s3-bucket.sh create ${self.input} ${var.region}"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "${path.module}/../../scripts/ops/s3-bucket.sh delete ${self.input}"
  }
}

locals {
  state_bucket     = terraform_data.state_bucket.output
  state_bucket_arn = "arn:aws:s3:::${terraform_data.state_bucket.output}"
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = local.state_bucket
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = local.state_bucket
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = local.state_bucket
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "state_tls_only" {
  bucket = local.state_bucket
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [local.state_bucket_arn, "${local.state_bucket_arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

resource "aws_dynamodb_table" "lock" {
  name         = "${var.prefix}-tflock"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"
  attribute {
    name = "LockID"
    type = "S"
  }
  server_side_encryption {
    enabled = true
  }
  point_in_time_recovery {
    enabled = true
  }
}

output "backend_hcl" {
  value = <<-EOT
    bucket         = "${local.state_bucket}"
    key            = "prod/terraform.tfstate"
    region         = "${var.region}"
    dynamodb_table = "${aws_dynamodb_table.lock.name}"
    encrypt        = true
  EOT
}
