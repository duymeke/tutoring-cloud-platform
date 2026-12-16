# k3s on autoscaled VMs: one server (control plane) in zone A, agents in an Auto Scaling
# group across both app subnets. The ALB sends traffic to Traefik (k3s ingress) on every agent.

variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_id" { type = string }
variable "ami_id" { type = string }
variable "public_subnet_ids" { type = list(string) }
variable "app_subnet_ids" { type = list(string) }
variable "app_subnet_cidrs" { type = list(string) }
variable "alb_sg_id" { type = string }
variable "node_sg_id" { type = string }
variable "instance_profile" { type = string }
variable "server_instance_type" { type = string }
variable "node_instance_type" { type = string }
variable "agent_min" { type = number }
variable "agent_max" { type = number }
variable "agent_use_spot" { type = bool }
variable "traffic_pattern" { type = string }
variable "peak_schedule" {
  type = object({
    time_zone      = string
    scale_out_cron = string
    scale_in_cron  = string
    peak_desired   = number
  })
}
variable "bucket" { type = string }
variable "ecr_repository_url" { type = string }
variable "ssm_prefix" { type = string }
variable "db_host" { type = string }
variable "app_name" { type = string }
variable "owner" { type = string }
variable "password_min_length" { type = number }
variable "hpa_cpu_target" { type = number }
variable "log_group_app" { type = string }
variable "log_group_system" { type = string }
variable "bootstrap_etag" { type = string }
variable "access_log_bucket" { type = string }

locals {
  server_ip = cidrhost(var.app_subnet_cidrs[0], 10) # 10.x.11.10
  common_env = {
    region           = var.region
    bucket           = var.bucket
    ssm_prefix       = var.ssm_prefix
    server_ip        = local.server_ip
    log_group_app    = var.log_group_app
    log_group_system = var.log_group_system
    bootstrap_etag   = var.bootstrap_etag
  }
}

# ===================== k3s server =====================

resource "aws_instance" "server" {
  ami                    = var.ami_id
  instance_type          = var.server_instance_type
  subnet_id              = var.app_subnet_ids[0]
  private_ip             = local.server_ip
  vpc_security_group_ids = [var.node_sg_id]
  iam_instance_profile   = var.instance_profile
  ebs_optimized          = true

  user_data = templatefile("${path.module}/user_data.sh.tftpl", merge(local.common_env, {
    node_role = "k3s-server"
    extra_env = join("\n", [
      "ECR_URL=${var.ecr_repository_url}",
      "DB_HOST=${var.db_host}",
      "APP_NAME='${var.app_name}'",
      "APP_OWNER='${var.owner}'",
      "PASSWORD_MIN_LENGTH=${var.password_min_length}",
      "HPA_CPU_TARGET=${var.hpa_cpu_target}",
    ])
  }))

  metadata_options {
    http_tokens                 = "required"
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  lifecycle {
    ignore_changes = [ami]
  }

  tags = { Name = "${var.prefix}-k3s-server", Role = "k3s-server" }
}

# ===================== k3s agents (Auto Scaling group) =====================

resource "aws_launch_template" "agent" {
  name_prefix            = "${var.prefix}-k3s-agent-"
  image_id               = var.ami_id
  instance_type          = var.node_instance_type
  vpc_security_group_ids = [var.node_sg_id]
  update_default_version = true

  iam_instance_profile {
    name = var.instance_profile
  }

  user_data = base64encode(templatefile("${path.module}/user_data.sh.tftpl", merge(local.common_env, {
    node_role = "k3s-agent"
    extra_env = ""
  })))

  metadata_options {
    http_tokens                 = "required"
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      encrypted   = true
      volume_type = "gp3"
      volume_size = 20
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-agent", Role = "k3s-agent" }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-k3s-agent" }
  }
}

resource "aws_autoscaling_group" "agents" {
  name                      = "${var.prefix}-k3s-agents"
  vpc_zone_identifier       = var.app_subnet_ids
  min_size                  = var.agent_min
  max_size                  = var.agent_max
  desired_capacity          = var.agent_min
  health_check_type         = "ELB"
  health_check_grace_period = 420
  target_group_arns         = [aws_lb_target_group.web.arn]
  default_instance_warmup   = 180
  wait_for_capacity_timeout = "0"
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupMinSize", "GroupMaxSize"]

  dynamic "launch_template" {
    for_each = var.agent_use_spot ? [] : [1]
    content {
      id      = aws_launch_template.agent.id
      version = "$Latest"
    }
  }

  dynamic "mixed_instances_policy" {
    for_each = var.agent_use_spot ? [1] : []
    content {
      instances_distribution {
        on_demand_base_capacity                  = 0
        on_demand_percentage_above_base_capacity = 0
        spot_allocation_strategy                 = "price-capacity-optimized"
      }
      launch_template {
        launch_template_specification {
          launch_template_id = aws_launch_template.agent.id
          version            = "$Latest"
        }
        override { instance_type = var.node_instance_type }
        override { instance_type = "t3a.small" }
      }
    }
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.prefix}-k3s-agent"
    propagate_at_launch = true
  }

  lifecycle {
    ignore_changes = [desired_capacity] # owned by scaling policies at runtime
  }

  depends_on = [aws_instance.server]
}

# Reactive node scaling: keep average agent CPU near 60 % (pods scale first via HPA at 50 %).
resource "aws_autoscaling_policy" "cpu" {
  name                   = "${var.prefix}-agents-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.agents.name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 60
  }
}

# Variant traffic pattern "scheduled-peaks": add capacity before the evening tutoring rush.
resource "aws_autoscaling_schedule" "peak_start" {
  count                  = var.traffic_pattern == "scheduled-peaks" ? 1 : 0
  scheduled_action_name  = "${var.prefix}-peak-start"
  autoscaling_group_name = aws_autoscaling_group.agents.name
  recurrence             = var.peak_schedule.scale_out_cron
  time_zone              = var.peak_schedule.time_zone
  min_size               = var.peak_schedule.peak_desired
  max_size               = var.agent_max
  desired_capacity       = var.peak_schedule.peak_desired
}

resource "aws_autoscaling_schedule" "peak_end" {
  count                  = var.traffic_pattern == "scheduled-peaks" ? 1 : 0
  scheduled_action_name  = "${var.prefix}-peak-end"
  autoscaling_group_name = aws_autoscaling_group.agents.name
  recurrence             = var.peak_schedule.scale_in_cron
  time_zone              = var.peak_schedule.time_zone
  min_size               = var.agent_min
  max_size               = var.agent_max
  desired_capacity       = var.agent_min
}

# ===================== load balancer =====================

resource "aws_lb" "web" {
  name                       = substr("${var.prefix}-alb", 0, 32)
  load_balancer_type         = "application"
  internal                   = false #trivy:ignore:AVD-AWS-0053 public entry point
  security_groups            = [var.alb_sg_id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  idle_timeout               = 60
  tags                       = { Name = "${var.prefix}-alb" }

  access_logs {
    bucket  = var.access_log_bucket
    prefix  = "logs/alb"
    enabled = true
  }
}

resource "aws_lb_target_group" "web" {
  name                 = substr("${var.prefix}-tg", 0, 32)
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  deregistration_delay = 30

  health_check {
    path                = "/healthz" # liveness only: a DB outage must not make the ASG replace nodes
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

# Self-signed certificate (no domain in Learner Lab) — browsers warn, traffic is still TLS. ADR-0005.
resource "tls_private_key" "web" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "web" {
  private_key_pem       = tls_private_key.web.private_key_pem
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = ["*.elb.amazonaws.com", "tutoring.local"]
  subject {
    common_name  = "tutoring.local"
    organization = var.prefix
  }
}

resource "aws_acm_certificate" "web" {
  private_key      = tls_private_key.web.private_key_pem
  certificate_body = tls_self_signed_cert.web.cert_pem
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.web.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.web.arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web.arn
  }
}

output "alb_dns_name" { value = aws_lb.web.dns_name }
output "alb_arn_suffix" { value = aws_lb.web.arn_suffix }
output "target_group_arn_suffix" { value = aws_lb_target_group.web.arn_suffix }
output "asg_name" { value = aws_autoscaling_group.agents.name }
output "server_instance_id" { value = aws_instance.server.id }
output "server_private_ip" { value = local.server_ip }
