# Object storage (attachments, DB backups, bootstrap scripts, deploy bundles) and the image registry.

variable "prefix" { type = string }
variable "account_id" { type = string }
variable "backup_retention_days" { type = number }
variable "region" { type = string }
variable "bootstrap_dir" {
  description = "Folder with node bootstrap scripts, uploaded to s3://bucket/bootstrap/"
  type        = string
}

resource "aws_s3_bucket" "data" {
  bucket        = "${var.prefix}-data-${var.account_id}"
  force_destroy = true # teardown after grading must be one command
}

resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data" {
  bucket = aws_s3_bucket.data.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "data" {
  bucket                  = aws_s3_bucket.data.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "data" {
  bucket = aws_s3_bucket.data.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Regional ELB log-delivery accounts (only regions Learner Lab offers).
locals {
  elb_account = lookup({ "us-east-1" = "127311923021", "us-west-2" = "797873946194" }, var.region, "127311923021")
}

resource "aws_s3_bucket_policy" "data" {
  bucket     = aws_s3_bucket.data.id
  depends_on = [aws_s3_bucket_public_access_block.data]
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.data.arn, "${aws_s3_bucket.data.arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "AlbAccessLogs"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.elb_account}:root" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.data.arn}/logs/alb/AWSLogs/${var.account_id}/*"
      },
      {
        Sid       = "FlowLogsWrite"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.data.arn}/logs/vpc-flow/AWSLogs/${var.account_id}/*"
        Condition = { StringEquals = { "aws:SourceAccount" = var.account_id } }
      },
      {
        Sid       = "FlowLogsAcl"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = ["s3:GetBucketAcl", "s3:ListBucket"]
        Resource  = aws_s3_bucket.data.arn
        Condition = { StringEquals = { "aws:SourceAccount" = var.account_id } }
      },
    ]
  })
}

resource "aws_s3_bucket_lifecycle_configuration" "data" {
  bucket     = aws_s3_bucket.data.id
  depends_on = [aws_s3_bucket_versioning.data]

  # Variant: backups are kept backup_retention_days (14) days.
  rule {
    id     = "expire-db-backups"
    status = "Enabled"
    filter {
      prefix = "backups/"
    }
    expiration {
      days = var.backup_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  rule {
    id     = "expire-access-and-flow-logs"
    status = "Enabled"
    filter {
      prefix = "logs/"
    }
    expiration {
      days = var.backup_retention_days
    }
  }

  rule {
    id     = "expire-old-deploy-bundles"
    status = "Enabled"
    filter {
      prefix = "deploy/"
    }
    expiration {
      days = 30
    }
  }

  rule {
    id     = "attachments-old-versions"
    status = "Enabled"
    filter {
      prefix = "items/"
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Bootstrap scripts read by the VMs at first boot (keeps user_data small and secret-free).
resource "aws_s3_object" "bootstrap" {
  for_each = fileset(var.bootstrap_dir, "**")
  bucket   = aws_s3_bucket.data.id
  key      = "bootstrap/${each.value}"
  source   = "${var.bootstrap_dir}/${each.value}"
  etag     = filemd5("${var.bootstrap_dir}/${each.value}")
}

# --- container registry ------------------------------------------------------------

resource "aws_ecr_repository" "app" {
  name                 = "${var.prefix}/tutoring-app"
  image_tag_mutability = "IMMUTABLE" # every image is tagged with its git SHA
  force_delete         = true
  image_scanning_configuration {
    scan_on_push = true
  }
  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 20 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 20
      }
      action = { type = "expire" }
    }]
  })
}

output "bucket_name" { value = aws_s3_bucket.data.id }
output "bucket_arn" { value = aws_s3_bucket.data.arn }
output "bucket_policy_id" { value = aws_s3_bucket_policy.data.id }
output "ecr_repository_url" { value = aws_ecr_repository.app.repository_url }
output "ecr_repository_arn" { value = aws_ecr_repository.app.arn }
output "bootstrap_etag" {
  description = "Changes whenever a bootstrap script changes"
  value       = md5(join("", [for o in aws_s3_object.bootstrap : o.etag]))
}
