# VPC with three tiers in two zones: public (LB, NAT), app (k3s), db (MySQL).
# Subnets: public 10.x.1/2.0/24, app 10.x.11/12.0/24, db 10.x.21/22.0/24.

variable "prefix" { type = string }
variable "vpc_cidr" { type = string }
variable "azs" { type = list(string) }
variable "region" { type = string }
variable "ami_id" { type = string }
variable "nat_instance_type" { type = string }
variable "flow_log_bucket_arn" { type = string }

locals {
  public_cidrs = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, 1 + i)]
  app_cidrs    = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, 11 + i)]
  db_cidrs     = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, 21 + i)]
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

# VPC flow logs (accepted + rejected) to S3, expired with the other logs after 14 days.
resource "aws_flow_log" "vpc" {
  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = "${var.flow_log_bucket_arn}/logs/vpc-flow/"
  tags                 = { Name = "${var.prefix}-flow-logs" }
}

# Lock down the default security group so nothing can use it by accident.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-default-deny" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-igw" }
}

resource "aws_subnet" "public" {
  count                   = length(var.azs)
  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.public_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.prefix}-public-${var.azs[count.index]}", Tier = "public" }
}

resource "aws_subnet" "app" {
  count             = length(var.azs)
  vpc_id            = aws_vpc.this.id
  cidr_block        = local.app_cidrs[count.index]
  availability_zone = var.azs[count.index]
  tags              = { Name = "${var.prefix}-app-${var.azs[count.index]}", Tier = "app" }
}

resource "aws_subnet" "db" {
  count             = length(var.azs)
  vpc_id            = aws_vpc.this.id
  cidr_block        = local.db_cidrs[count.index]
  availability_zone = var.azs[count.index]
  tags              = { Name = "${var.prefix}-db-${var.azs[count.index]}", Tier = "db" }
}

# --- routing -------------------------------------------------------------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.prefix}-rt-public" }
}

resource "aws_route_table_association" "public" {
  count          = length(var.azs)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One private route table for app + db: default route to the single NAT instance (ADR-0001).
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-rt-private" }
}

resource "aws_route" "private_nat" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}

resource "aws_route_table_association" "app" {
  count          = length(var.azs)
  subnet_id      = aws_subnet.app[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "db" {
  count          = length(var.azs)
  subnet_id      = aws_subnet.db[count.index].id
  route_table_id = aws_route_table.private.id
}

# Free gateway endpoint: S3 traffic (backups, images layers, bootstrap) skips the NAT.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
  tags              = { Name = "${var.prefix}-s3-endpoint" }
}

# --- NAT instance (cheaper than a NAT gateway, see ADR-0001) ---------------------

resource "aws_security_group" "nat" {
  name        = "${var.prefix}-nat"
  description = "NAT instance: forward traffic from private subnets only"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "Traffic to forward, from inside the VPC only"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Forwarded traffic to the internet"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"] #trivy:ignore:AVD-AWS-0104 NAT must reach the internet
  }

  tags = { Name = "${var.prefix}-nat" }
}

resource "aws_instance" "nat" {
  ami                         = var.ami_id
  instance_type               = var.nat_instance_type
  subnet_id                   = aws_subnet.public[0].id
  vpc_security_group_ids      = [aws_security_group.nat.id]
  associate_public_ip_address = true
  source_dest_check           = false
  user_data_replace_on_change = true
  ebs_optimized               = true
  user_data = templatefile("${path.module}/nat.sh.tftpl", {
    vpc_cidr = var.vpc_cidr
  })

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 8
  }

  tags = { Name = "${var.prefix}-nat", Role = "nat" }
}

# --- second layer on the DB tier: stateless, deny-by-default network ACL ----------

resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = aws_subnet.db[*].id
  tags       = { Name = "${var.prefix}-nacl-db" }
}

# Inbound: MySQL from the app tier and from the other DB subnet (replication).
resource "aws_network_acl_rule" "db_in_mysql" {
  for_each       = { for i, c in concat(local.app_cidrs, local.db_cidrs) : tostring(100 + i * 10) => c }
  network_acl_id = aws_network_acl.db.id
  rule_number    = tonumber(each.key)
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = each.value
  from_port      = 3306
  to_port        = 3306
}

# Inbound: replies to connections the DB hosts opened (apt, S3, SSM, replication client).
resource "aws_network_acl_rule" "db_in_ephemeral" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 200
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

# Outbound: HTTPS/HTTP for packages, S3, SSM and CloudWatch (via NAT / endpoint).
resource "aws_network_acl_rule" "db_out_web" {
  for_each       = { "300" = 443, "310" = 80 }
  network_acl_id = aws_network_acl.db.id
  rule_number    = tonumber(each.key)
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = each.value
  to_port        = each.value
}

# Outbound: replication client to the other DB subnet.
resource "aws_network_acl_rule" "db_out_mysql" {
  for_each       = { for i, c in local.db_cidrs : tostring(320 + i * 10) => c }
  network_acl_id = aws_network_acl.db.id
  rule_number    = tonumber(each.key)
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = each.value
  from_port      = 3306
  to_port        = 3306
}

# Outbound: replies to app-tier and replica connections (ephemeral ports), VPC only.
resource "aws_network_acl_rule" "db_out_ephemeral" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 400
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 1024
  to_port        = 65535
}

# DNS (VPC resolver) and NTP from the DB hosts.
resource "aws_network_acl_rule" "db_out_udp" {
  for_each       = { "410" = 53, "420" = 123 }
  network_acl_id = aws_network_acl.db.id
  rule_number    = tonumber(each.key)
  egress         = true
  protocol       = "udp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = each.value
  to_port        = each.value
}

resource "aws_network_acl_rule" "db_in_udp_replies" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 210
  egress         = false
  protocol       = "udp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

output "vpc_id" { value = aws_vpc.this.id }
output "public_subnet_ids" { value = aws_subnet.public[*].id }
output "app_subnet_ids" { value = aws_subnet.app[*].id }
output "db_subnet_ids" { value = aws_subnet.db[*].id }
output "app_subnet_cidrs" { value = local.app_cidrs }
output "db_subnet_cidrs" { value = local.db_cidrs }
output "nat_instance_id" { value = aws_instance.nat.id }
