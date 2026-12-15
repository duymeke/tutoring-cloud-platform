output "app_url" {
  description = "HTTPS endpoint (self-signed certificate: the browser shows a warning, see ADR-0005)"
  value       = "https://${module.cluster.alb_dns_name}"
}

output "alb_dns_name" {
  value = module.cluster.alb_dns_name
}

output "bucket" {
  value = module.storage.bucket_name
}

output "ecr_repository_url" {
  value = module.storage.ecr_repository_url
}

output "k3s_server_instance_id" {
  description = "Use with: aws ssm start-session --target <id>"
  value       = module.cluster.server_instance_id
}

output "agent_asg_name" {
  value = module.cluster.asg_name
}

output "db_instance_ids" {
  value = module.database.instance_ids
}

output "db_private_ips" {
  value = module.database.private_ips
}

output "db_host" {
  value = module.database.db_host
}

output "route53_zone_id" {
  value = module.database.zone_id
}

output "ssm_prefix" {
  value = local.ssm_prefix
}

output "dashboard_url" {
  value = module.monitoring.dashboard_url
}

output "ci_role_arn" {
  description = "Role GitHub Actions assumes through OIDC (null in Learner Lab)"
  value       = module.security.ci_role_arn
}
