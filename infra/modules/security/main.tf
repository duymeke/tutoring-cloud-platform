# Security groups (chained by group, not by CIDR), IAM roles and the secrets in SSM Parameter Store.

variable "prefix" { type = string }
variable "region" { type = string }
variable "account_id" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "use_lab_role" { type = bool }
variable "bucket_arn" { type = string }
variable "ecr_repository_arn" { type = string }
variable "ssm_prefix" { type = string }
variable "github_repo" { type = string }
variable "password_min_length" { type = number }

# ===================== security groups =====================

resource "aws_security_group" "alb" {
  name        = "${var.prefix}-alb"
  description = "Load balancer: the only thing reachable from the internet"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-alb" }
}

resource "aws_security_group" "node" {
  name        = "${var.prefix}-k3s-node"
  description = "k3s server and agents"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-k3s-node" }
}

resource "aws_security_group" "db" {
  name        = "${var.prefix}-mysql"
  description = "MySQL primary and replica"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-mysql" }
}

# --- ALB
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from the internet (redirected to HTTPS)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0" #trivy:ignore:AVD-AWS-0107 public load balancer
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from the internet"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0" #trivy:ignore:AVD-AWS-0107 public load balancer
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To the k3s ingress (Traefik) on the nodes"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.node.id
}

# --- k3s nodes
resource "aws_vpc_security_group_ingress_rule" "node_from_alb" {
  security_group_id            = aws_security_group.node.id
  description                  = "Ingress traffic from the load balancer only"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_ingress_rule" "node_self" {
  security_group_id            = aws_security_group.node.id
  description                  = "Cluster traffic between k3s nodes (API 6443, kubelet 10250, flannel VXLAN 8472)"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.node.id
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.node.id
  description       = "Images, packages, AWS APIs via NAT; MySQL in the VPC"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0" #trivy:ignore:AVD-AWS-0104 egress via NAT
}

# --- MySQL
resource "aws_vpc_security_group_ingress_rule" "db_from_nodes" {
  security_group_id            = aws_security_group.db.id
  description                  = "MySQL from the app tier only"
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  referenced_security_group_id = aws_security_group.node.id
}

resource "aws_vpc_security_group_ingress_rule" "db_replication" {
  security_group_id            = aws_security_group.db.id
  description                  = "Replication between primary and replica"
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  referenced_security_group_id = aws_security_group.db.id
}

resource "aws_vpc_security_group_egress_rule" "db_all" {
  security_group_id = aws_security_group.db.id
  description       = "Packages, S3 backups, SSM, CloudWatch; replication"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0" #trivy:ignore:AVD-AWS-0104 egress via NAT
}

# ===================== secrets (SSM Parameter Store, SecureString) =====================
# Generated here so nobody types them; they exist only in SSM and in the encrypted,
# access-controlled remote state. VMs read them at boot into 0400 files.

resource "random_password" "db" {
  for_each         = toset(["admin", "app_rw", "app_ro", "repl"])
  length           = max(24, var.password_min_length)
  special          = true
  override_special = "!#%*-_=+"
  min_special      = 2
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
}

resource "random_password" "secret_key" {
  length  = 48
  special = false
}

resource "random_password" "grafana" {
  length           = 24
  special          = true
  override_special = "!#%*-_=+"
  min_special      = 1
}

resource "aws_ssm_parameter" "grafana" {
  name        = "${var.ssm_prefix}/app/grafana_admin_password"
  description = "Grafana admin password (in-cluster dashboards)"
  type        = "SecureString"
  value       = random_password.grafana.result
}

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

resource "aws_ssm_parameter" "db" {
  for_each    = random_password.db
  name        = "${var.ssm_prefix}/db/${each.key}_password"
  description = "MySQL ${each.key} password"
  type        = "SecureString"
  value       = each.value.result

  lifecycle {
    ignore_changes = [value] # rotated by scripts/ops/rotate-app-rw.sh, not by Terraform
  }
}

resource "aws_ssm_parameter" "secret_key" {
  name        = "${var.ssm_prefix}/app/secret_key"
  description = "App SECRET_KEY (48 chars)"
  type        = "SecureString"
  value       = random_password.secret_key.result
}

resource "aws_ssm_parameter" "k3s_token" {
  name        = "${var.ssm_prefix}/k3s/token"
  description = "k3s cluster join token"
  type        = "SecureString"
  value       = random_password.k3s_token.result
}

# ===================== IAM =====================
# Learner Lab forbids creating IAM roles, so use_lab_role = true reuses LabRole.
# The least-privilege roles below are what this platform uses in a normal account
# (use_lab_role = false); the report compares the two (gap analysis).

data "aws_iam_instance_profile" "lab" {
  count = var.use_lab_role ? 1 : 0
  name  = "LabInstanceProfile"
}

data "aws_iam_role" "lab" {
  count = var.use_lab_role ? 1 : 0
  name  = "LabRole"
}

locals {
  own        = var.use_lab_role ? 0 : 1
  param_arn  = "arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.ssm_prefix}"
  ssm_kms    = "arn:aws:kms:${var.region}:${var.account_id}:alias/aws/ssm"
  ec2_assume = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }] })
}

# --- k3s nodes
resource "aws_iam_role" "node" {
  count              = local.own
  name               = "${var.prefix}-k3s-node"
  assume_role_policy = local.ec2_assume
}

resource "aws_iam_role_policy" "node" {
  count = local.own
  name  = "least-privilege"
  role  = aws_iam_role.node[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "ReadOwnSecrets", Effect = "Allow", Action = ["ssm:GetParameter", "ssm:GetParameters"],
      Resource = ["${local.param_arn}/app/*", "${local.param_arn}/k3s/*", "${local.param_arn}/db/app_rw_password"] },
      { Sid = "DecryptSsm", Effect = "Allow", Action = "kms:Decrypt", Resource = "*",
      Condition = { StringEquals = { "kms:ViaService" = "ssm.${var.region}.amazonaws.com" } } },
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      { Sid = "EcrPull", Effect = "Allow", Action = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"],
      Resource = var.ecr_repository_arn },
      { Sid = "Attachments", Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject"], Resource = "${var.bucket_arn}/items/*" },
      { Sid = "BootstrapAndDeploy", Effect = "Allow", Action = "s3:GetObject", Resource = ["${var.bucket_arn}/bootstrap/*", "${var.bucket_arn}/deploy/*"] },
      { Sid = "ListBucket", Effect = "Allow", Action = "s3:ListBucket", Resource = var.bucket_arn },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "node_managed" {
  for_each   = var.use_lab_role ? toset([]) : toset(["arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore", "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"])
  role       = aws_iam_role.node[0].name
  policy_arn = each.value
}

resource "aws_iam_instance_profile" "node" {
  count = local.own
  name  = "${var.prefix}-k3s-node"
  role  = aws_iam_role.node[0].name
}

# --- MySQL hosts
resource "aws_iam_role" "db" {
  count              = local.own
  name               = "${var.prefix}-mysql"
  assume_role_policy = local.ec2_assume
}

resource "aws_iam_role_policy" "db" {
  count = local.own
  name  = "least-privilege"
  role  = aws_iam_role.db[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "ReadDbSecrets", Effect = "Allow", Action = ["ssm:GetParameter", "ssm:GetParameters"], Resource = "${local.param_arn}/db/*" },
      { Sid = "RotateAppRw", Effect = "Allow", Action = "ssm:PutParameter", Resource = "${local.param_arn}/db/app_rw_password" },
      { Sid = "DecryptSsm", Effect = "Allow", Action = "kms:Decrypt", Resource = "*",
      Condition = { StringEquals = { "kms:ViaService" = "ssm.${var.region}.amazonaws.com" } } },
      { Sid = "Backups", Effect = "Allow", Action = ["s3:PutObject", "s3:GetObject"], Resource = "${var.bucket_arn}/backups/*" },
      { Sid = "Bootstrap", Effect = "Allow", Action = "s3:GetObject", Resource = "${var.bucket_arn}/bootstrap/*" },
      { Sid = "ListBucket", Effect = "Allow", Action = "s3:ListBucket", Resource = var.bucket_arn },
      { Sid = "ReplicationMetrics", Effect = "Allow", Action = "cloudwatch:PutMetricData", Resource = "*",
      Condition = { StringEquals = { "cloudwatch:namespace" = "Tutoring/MySQL" } } },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "db_managed" {
  for_each   = var.use_lab_role ? toset([]) : toset(["arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore", "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"])
  role       = aws_iam_role.db[0].name
  policy_arn = each.value
}

resource "aws_iam_instance_profile" "db" {
  count = local.own
  name  = "${var.prefix}-mysql"
  role  = aws_iam_role.db[0].name
}

# --- Data Lifecycle Manager (scheduled EBS snapshots)
resource "aws_iam_role" "dlm" {
  count = local.own
  name  = "${var.prefix}-dlm"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole",
  Principal = { Service = "dlm.amazonaws.com" } }] })
}

resource "aws_iam_role_policy_attachment" "dlm" {
  count      = local.own
  role       = aws_iam_role.dlm[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# --- GitHub Actions deploy role via OIDC (no long-lived keys)
resource "aws_iam_openid_connect_provider" "github" {
  count           = var.use_lab_role || var.github_repo == "" ? 0 : 1
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

resource "aws_iam_role" "ci" {
  count = length(aws_iam_openid_connect_provider.github)
  name  = "${var.prefix}-github-deploy"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.github[0].arn }
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike   = { "token.actions.githubusercontent.com:sub" = "repo:${var.github_repo}:*" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "ci" {
  count = length(aws_iam_role.ci)
  name  = "push-and-deploy"
  role  = aws_iam_role.ci[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      { Sid = "EcrPush", Effect = "Allow", Resource = var.ecr_repository_arn, Action = [
        "ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage", "ecr:DescribeImages", "ecr:DescribeImageScanFindings"] },
      { Sid = "DeployBundle", Effect = "Allow", Action = "s3:PutObject", Resource = "${var.bucket_arn}/deploy/*" },
      { Sid = "FindServer", Effect = "Allow", Action = "ec2:DescribeInstances", Resource = "*" },
      { Sid      = "RunDeployOnServer", Effect = "Allow", Action = "ssm:SendCommand",
        Resource = ["arn:aws:ec2:${var.region}:${var.account_id}:instance/*", "arn:aws:ssm:${var.region}::document/AWS-RunShellScript"],
      Condition = { StringEquals = { "ssm:resourceTag/Role" = "k3s-server" } } },
      { Sid = "ReadCommandResult", Effect = "Allow", Action = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"], Resource = "*" },
    ]
  })
}

# ===================== outputs =====================

output "alb_sg_id" { value = aws_security_group.alb.id }
output "node_sg_id" { value = aws_security_group.node.id }
output "db_sg_id" { value = aws_security_group.db.id }

output "node_instance_profile" {
  value = var.use_lab_role ? data.aws_iam_instance_profile.lab[0].name : aws_iam_instance_profile.node[0].name
}

output "db_instance_profile" {
  value = var.use_lab_role ? data.aws_iam_instance_profile.lab[0].name : aws_iam_instance_profile.db[0].name
}

output "dlm_role_arn" {
  value = var.use_lab_role ? data.aws_iam_role.lab[0].arn : aws_iam_role.dlm[0].arn
}

output "ci_role_arn" {
  value = length(aws_iam_role.ci) > 0 ? aws_iam_role.ci[0].arn : null
}
