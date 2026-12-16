data "aws_caller_identity" "me" {}

data "aws_availability_zones" "available" {
  state = "available"
}

# Ubuntu 24.04 LTS (SSM agent preinstalled, unattended-upgrades on by default).
# Canonical's public SSM parameter always points at the current AMI; in Learner Lab
# describe-images on Canonical's account returns nothing, the parameter works.
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

locals {
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)
  ssm_prefix = "/${var.prefix}"
  log_groups = {
    app    = "/${var.prefix}/app"
    system = "/${var.prefix}/system"
    mysql  = "/${var.prefix}/mysql"
  }
}

# Created before any VM so the CloudWatch agent never races Terraform for them.
resource "aws_cloudwatch_log_group" "this" {
  for_each          = local.log_groups
  name              = each.value
  retention_in_days = var.backup_retention_days
}

module "network" {
  source            = "../../modules/network"
  prefix            = var.prefix
  vpc_cidr          = var.vpc_cidr
  azs               = local.azs
  region            = var.region
  ami_id            = data.aws_ssm_parameter.ubuntu_ami.insecure_value
  nat_instance_type = var.nat_instance_type

  flow_log_bucket_arn = module.storage.bucket_arn
}

module "storage" {
  source                = "../../modules/storage"
  prefix                = var.prefix
  account_id            = data.aws_caller_identity.me.account_id
  backup_retention_days = var.backup_retention_days
  region                = var.region
  bootstrap_dir         = "${path.root}/../../../scripts/node"
}

module "security" {
  source              = "../../modules/security"
  prefix              = var.prefix
  region              = var.region
  account_id          = data.aws_caller_identity.me.account_id
  vpc_id              = module.network.vpc_id
  vpc_cidr            = var.vpc_cidr
  use_lab_role        = var.use_lab_role
  bucket_arn          = module.storage.bucket_arn
  ecr_repository_arn  = module.storage.ecr_repository_arn
  ssm_prefix          = local.ssm_prefix
  github_repo         = var.github_repo
  password_min_length = var.password_min_length
}

module "database" {
  source = "../../modules/database"
  providers = {
    aws          = aws
    aws.untagged = aws.untagged
  }
  enable_dlm            = var.enable_dlm
  prefix                = var.prefix
  region                = var.region
  vpc_id                = module.network.vpc_id
  ami_id                = data.aws_ssm_parameter.ubuntu_ami.insecure_value
  instance_type         = var.db_instance_type
  subnet_ids            = module.network.db_subnet_ids
  subnet_cidrs          = module.network.db_subnet_cidrs
  app_subnet_cidrs      = module.network.app_subnet_cidrs
  security_group_id     = module.security.db_sg_id
  instance_profile      = module.security.db_instance_profile
  dlm_role_arn          = module.security.dlm_role_arn
  bucket                = module.storage.bucket_name
  ssm_prefix            = local.ssm_prefix
  rpo_hours             = var.rpo_hours
  backup_retention_days = var.backup_retention_days
  password_min_length   = var.password_min_length
  log_group_mysql       = local.log_groups.mysql
  log_group_system      = local.log_groups.system
  bootstrap_etag        = module.storage.bootstrap_etag

  depends_on = [module.network, aws_cloudwatch_log_group.this]
}

module "cluster" {
  source               = "../../modules/cluster"
  prefix               = var.prefix
  region               = var.region
  vpc_id               = module.network.vpc_id
  ami_id               = data.aws_ssm_parameter.ubuntu_ami.insecure_value
  public_subnet_ids    = module.network.public_subnet_ids
  app_subnet_ids       = module.network.app_subnet_ids
  app_subnet_cidrs     = module.network.app_subnet_cidrs
  alb_sg_id            = module.security.alb_sg_id
  node_sg_id           = module.security.node_sg_id
  instance_profile     = module.security.node_instance_profile
  server_instance_type = var.server_instance_type
  node_instance_type   = var.node_instance_type
  agent_min            = var.agent_min
  agent_max            = var.agent_max
  agent_use_spot       = var.agent_use_spot
  traffic_pattern      = var.traffic_pattern
  peak_schedule        = var.peak_schedule
  bucket               = module.storage.bucket_name
  ecr_repository_url   = module.storage.ecr_repository_url
  ssm_prefix           = local.ssm_prefix
  db_host              = module.database.db_host
  app_name             = var.app_name
  owner                = var.owner
  password_min_length  = var.password_min_length
  hpa_cpu_target       = var.hpa_cpu_target
  log_group_app        = local.log_groups.app
  log_group_system     = local.log_groups.system
  bootstrap_etag       = module.storage.bootstrap_etag
  access_log_bucket    = module.storage.bucket_name

  depends_on = [module.network, module.database, aws_cloudwatch_log_group.this, module.storage]
}

module "monitoring" {
  source              = "../../modules/monitoring"
  prefix              = var.prefix
  region              = var.region
  alert_email         = var.alert_email
  alert_cpu_pct       = var.alert_cpu_pct
  alert_5xx_per_min   = var.alert_5xx_per_min
  alb_arn_suffix      = module.cluster.alb_arn_suffix
  target_group_suffix = module.cluster.target_group_arn_suffix
  asg_name            = module.cluster.asg_name
  server_instance_id  = module.cluster.server_instance_id
  db_instance_ids     = module.database.instance_ids
  log_groups          = local.log_groups
  monthly_budget_usd  = var.monthly_budget_usd
  create_budget       = var.create_budget
}
