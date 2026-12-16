# Self-hosted MySQL 8: primary in zone A, GTID async replica in zone B.
# Data lives on a separate encrypted EBS volume per host; DLM snapshots it every rpo_hours.
# Apps connect to mysql.<zone> (Route 53 private record), so failover = promote + repoint the record.

terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.untagged]
    }
  }
}

variable "enable_dlm" { type = bool }
variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_id" { type = string }
variable "ami_id" { type = string }
variable "instance_type" { type = string }
variable "subnet_ids" { type = list(string) }
variable "subnet_cidrs" { type = list(string) }
variable "app_subnet_cidrs" { type = list(string) }
variable "security_group_id" { type = string }
variable "instance_profile" { type = string }
variable "dlm_role_arn" { type = string }
variable "bucket" { type = string }
variable "ssm_prefix" { type = string }
variable "rpo_hours" { type = number }
variable "backup_retention_days" { type = number }
variable "password_min_length" { type = number }
variable "log_group_mysql" { type = string }
variable "log_group_system" { type = string }
variable "bootstrap_etag" { type = string }

locals {
  roles      = ["primary", "replica"]
  private_ip = [for c in var.subnet_cidrs : cidrhost(c, 10)] # 10.x.21.10, 10.x.22.10
  zone_name  = "tutoring.internal"
  db_host    = "mysql.${local.zone_name}"
  # MySQL account host patterns: "net/mask" per subnet
  app_hosts = join(" ", [for c in var.app_subnet_cidrs : "${cidrhost(c, 0)}/${cidrnetmask(c)}"])
  db_hosts  = join(" ", [for c in var.subnet_cidrs : "${cidrhost(c, 0)}/${cidrnetmask(c)}"])
}

data "aws_subnet" "db" {
  count = length(var.subnet_ids)
  id    = var.subnet_ids[count.index]
}

resource "aws_ebs_volume" "data" {
  count             = 2
  availability_zone = data.aws_subnet.db[count.index].availability_zone
  size              = 20
  type              = "gp3"
  encrypted         = true
  tags = {
    Name   = "${var.prefix}-mysql-${local.roles[count.index]}-data"
    Backup = "${var.prefix}-mysql"
  }
}

resource "aws_instance" "mysql" {
  count                  = 2
  ami                    = var.ami_id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_ids[count.index]
  private_ip             = local.private_ip[count.index]
  vpc_security_group_ids = [var.security_group_id]
  iam_instance_profile   = var.instance_profile
  ebs_optimized          = true

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    role             = local.roles[count.index]
    server_id        = count.index + 1
    region           = var.region
    bucket           = var.bucket
    ssm_prefix       = var.ssm_prefix
    volume_id        = aws_ebs_volume.data[count.index].id
    peer_ip          = local.private_ip[1 - count.index]
    app_hosts        = local.app_hosts
    db_hosts         = local.db_hosts
    password_min     = var.password_min_length
    rpo_hours        = var.rpo_hours
    log_group_mysql  = var.log_group_mysql
    log_group_system = var.log_group_system
    bootstrap_etag   = var.bootstrap_etag
  })

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 12
  }

  lifecycle {
    ignore_changes = [ami, user_data] # never replace the DB host because a new AMI came out
  }

  tags = {
    Name = "${var.prefix}-mysql-${local.roles[count.index]}"
    Role = "mysql-${local.roles[count.index]}"
  }
}

resource "aws_volume_attachment" "data" {
  count       = 2
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[count.index].id
  instance_id = aws_instance.mysql[count.index].id
}

# --- private DNS name the app uses ---------------------------------------------------

resource "aws_route53_zone" "internal" {
  name = local.zone_name
  vpc {
    vpc_id = var.vpc_id
  }
}

resource "aws_route53_record" "mysql" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = local.db_host
  type    = "A"
  ttl     = 10
  records = [aws_instance.mysql[0].private_ip]

  lifecycle {
    ignore_changes = [records] # the failover script repoints it; don't flip it back on apply
  }
}

resource "aws_route53_record" "hosts" {
  count   = 2
  zone_id = aws_route53_zone.internal.zone_id
  name    = "mysql-${local.roles[count.index]}.${local.zone_name}"
  type    = "A"
  ttl     = 60
  records = [aws_instance.mysql[count.index].private_ip]
}

# --- scheduled EBS snapshots (RPO 4 h kept backup_retention_days) ------------------

resource "aws_dlm_lifecycle_policy" "mysql" {
  count              = var.enable_dlm ? 1 : 0
  provider           = aws.untagged # no tags: dlm:TagResource is denied in Learner Lab
  description        = "${var.prefix} MySQL data volumes every ${var.rpo_hours}h kept ${var.backup_retention_days}d"
  execution_role_arn = var.dlm_role_arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      Backup = "${var.prefix}-mysql"
    }

    schedule {
      name      = "every-${var.rpo_hours}h"
      copy_tags = true

      create_rule {
        interval      = var.rpo_hours
        interval_unit = "HOURS"
        times         = ["00:00"]
      }

      retain_rule {
        interval      = var.backup_retention_days
        interval_unit = "DAYS"
      }

      tags_to_add = {
        SnapshotCreator = "dlm"
      }
    }
  }
}

output "instance_ids" { value = aws_instance.mysql[*].id }
output "private_ips" { value = aws_instance.mysql[*].private_ip }
output "db_host" { value = local.db_host }
output "zone_id" { value = aws_route53_zone.internal.zone_id }
