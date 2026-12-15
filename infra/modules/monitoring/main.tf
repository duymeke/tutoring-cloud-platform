# Alarms (variant thresholds + extras), dashboard, log groups, saved log query, budget.

variable "prefix" { type = string }
variable "region" { type = string }
variable "alert_email" { type = string }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "alb_arn_suffix" { type = string }
variable "target_group_suffix" { type = string }
variable "asg_name" { type = string }
variable "server_instance_id" { type = string }
variable "db_instance_ids" { type = list(string) }
variable "log_groups" { type = map(string) }
variable "monthly_budget_usd" { type = number }
variable "create_budget" { type = bool }

resource "aws_sns_topic" "alerts" {
  name              = "${var.prefix}-alerts"
  kms_master_key_id = "alias/aws/sns"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  actions = [aws_sns_topic.alerts.arn]
}

# ---- 1. Variant: CPU above 80 % (k3s agents, averaged over the ASG) ----
resource "aws_cloudwatch_metric_alarm" "agents_cpu" {
  alarm_name          = "${var.prefix}-agents-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "k3s agents average CPU > ${var.alert_cpu_pct}% for 5 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = var.asg_name }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 5
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "db_cpu" {
  count               = length(var.db_instance_ids)
  alarm_name          = "${var.prefix}-mysql-${count.index == 0 ? "primary" : "replica"}-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "MySQL host CPU > ${var.alert_cpu_pct}% for 5 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = var.db_instance_ids[count.index] }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- 2. Variant: more than 10 5xx responses per minute ----
resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.prefix}-5xx-above-${var.alert_5xx_per_min}-per-min"
  alarm_description   = "More than ${var.alert_5xx_per_min} HTTP 5xx per minute (app + load balancer)"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "total"
    expression  = "FILL(target, 0) + FILL(elb, 0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }
}

# ---- 3. Unhealthy targets behind the load balancer ----
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${var.prefix}-unhealthy-targets"
  alarm_description   = "At least one k3s agent fails /readyz for 2 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.target_group_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- 4. p95 latency ----
resource "aws_cloudwatch_metric_alarm" "latency_p95" {
  alarm_name          = "${var.prefix}-p95-latency-above-1s"
  alarm_description   = "p95 response time > 1 s for 3 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = { LoadBalancer = var.alb_arn_suffix }
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- 5. Replication lag (custom metric pushed every minute by the replica) ----
resource "aws_cloudwatch_metric_alarm" "replication_lag" {
  alarm_name          = "${var.prefix}-mysql-replication-lag"
  alarm_description   = "Replica > 60 s behind, or not reporting (replication broken / replica down)"
  namespace           = "Tutoring/MySQL"
  metric_name         = "ReplicaLagSeconds"
  dimensions          = { Prefix = var.prefix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- 6. DB data disk filling up ----
resource "aws_cloudwatch_metric_alarm" "db_disk" {
  alarm_name          = "${var.prefix}-mysql-data-disk-above-80"
  alarm_description   = "MySQL data volume more than 80% full"
  namespace           = "Tutoring/MySQL"
  metric_name         = "DataDiskUsedPercent"
  dimensions          = { Prefix = var.prefix }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- dashboard ----
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.prefix}-overview"
  dashboard_body = jsonencode({
    widgets = [
      { type = "text", x = 0, y = 0, width = 24, height = 2, properties = { markdown = "## ${var.prefix} — Tutoring sessions platform\nLoad balancer · k3s nodes · MySQL. App RED metrics per route, pod restarts and HPA replicas: in-cluster Grafana." } },
      { type = "metric", x = 0, y = 2, width = 8, height = 6, properties = { title = "Requests per minute", region = var.region, stat = "Sum", period = 60,
      metrics = [["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix]] } },
      { type = "metric", x = 8, y = 2, width = 8, height = 6, properties = { title = "5xx per minute (alarm > ${var.alert_5xx_per_min})", region = var.region, stat = "Sum", period = 60,
        metrics = [["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", var.alb_arn_suffix], [".", "HTTPCode_ELB_5XX_Count", ".", "."]],
      annotations = { horizontal = [{ value = var.alert_5xx_per_min, label = "alarm" }] } } },
      { type = "metric", x = 16, y = 2, width = 8, height = 6, properties = { title = "Latency p50 / p95 (s)", region = var.region, period = 60,
      metrics = [["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50" }], ["...", { stat = "p95" }]] } },
      { type = "metric", x = 0, y = 8, width = 8, height = 6, properties = { title = "Healthy / unhealthy targets", region = var.region, stat = "Maximum", period = 60,
      metrics = [["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.target_group_suffix, "LoadBalancer", var.alb_arn_suffix], [".", "UnHealthyHostCount", ".", ".", ".", "."]] } },
      { type = "metric", x = 8, y = 8, width = 8, height = 6, properties = { title = "k3s agents CPU % (alarm > ${var.alert_cpu_pct})", region = var.region, stat = "Average", period = 60,
        metrics = [["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name], [".", ".", "InstanceId", var.server_instance_id, { label = "k3s server" }]],
      annotations = { horizontal = [{ value = var.alert_cpu_pct, label = "alarm" }] } } },
      { type = "metric", x = 16, y = 8, width = 8, height = 6, properties = { title = "Agents in service (node autoscaling)", region = var.region, stat = "Average", period = 60,
      metrics = [["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.asg_name], [".", "GroupDesiredCapacity", ".", "."]] } },
      { type = "metric", x = 0, y = 14, width = 8, height = 6, properties = { title = "MySQL replication lag (s)", region = var.region, stat = "Maximum", period = 60,
      metrics = [["Tutoring/MySQL", "ReplicaLagSeconds", "Prefix", var.prefix]] } },
      { type = "metric", x = 8, y = 14, width = 8, height = 6, properties = { title = "MySQL connections", region = var.region, stat = "Maximum", period = 60,
      metrics = [["Tutoring/MySQL", "ThreadsConnected", "Prefix", var.prefix]] } },
      { type = "metric", x = 16, y = 14, width = 8, height = 6, properties = { title = "MySQL data disk used %", region = var.region, stat = "Maximum", period = 300,
      metrics = [["Tutoring/MySQL", "DataDiskUsedPercent", "Prefix", var.prefix]] } },
      { type = "metric", x = 0, y = 20, width = 12, height = 6, properties = { title = "MySQL hosts CPU %", region = var.region, stat = "Average", period = 60,
      metrics = [for i, id in var.db_instance_ids : ["AWS/EC2", "CPUUtilization", "InstanceId", id, { label = i == 0 ? "primary" : "replica" }]] } },
      { type = "alarm", x = 12, y = 20, width = 12, height = 6, properties = { title = "Alarms", alarms = concat(
        [aws_cloudwatch_metric_alarm.agents_cpu.arn, aws_cloudwatch_metric_alarm.http_5xx.arn, aws_cloudwatch_metric_alarm.unhealthy_targets.arn,
        aws_cloudwatch_metric_alarm.latency_p95.arn, aws_cloudwatch_metric_alarm.replication_lag.arn, aws_cloudwatch_metric_alarm.db_disk.arn],
      aws_cloudwatch_metric_alarm.db_cpu[*].arn) } },
    ]
  })
}

# ---- saved Logs Insights query: follow one request_id through every log line ----
resource "aws_cloudwatch_query_definition" "request_trace" {
  name            = "${var.prefix}/trace-request-id"
  log_group_names = [var.log_groups["app"]]
  query_string    = <<-EOT
    fields @timestamp, @logStream as pod
    | parse @message '"request_id": "*"' as request_id
    | parse @message '"method": "*"' as method
    | parse @message '"path": "*"' as path
    | parse @message '"status": *,' as status
    | parse @message '"duration_ms": *}' as duration_ms
    | filter request_id = "REPLACE_WITH_REQUEST_ID"
    | sort @timestamp asc
  EOT
}

resource "aws_cloudwatch_query_definition" "errors" {
  name            = "${var.prefix}/5xx-requests"
  log_group_names = [var.log_groups["app"]]
  query_string    = <<-EOT
    fields @timestamp, @logStream as pod
    | parse @message '"request_id": "*"' as request_id
    | parse @message '"path": "*"' as path
    | parse @message '"status": *,' as status
    | filter status >= 500
    | sort @timestamp desc
    | limit 50
  EOT
}

# ---- budget alert at the variant cap ($25) ----
resource "aws_budgets_budget" "monthly" {
  count        = var.create_budget ? 1 : 0
  name         = "${var.prefix}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}

output "dashboard_url" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${aws_cloudwatch_dashboard.main.dashboard_name}"
}
output "sns_topic_arn" { value = aws_sns_topic.alerts.arn }
