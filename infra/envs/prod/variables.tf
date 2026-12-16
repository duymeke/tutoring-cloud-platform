# Every value of the personal variant lives in terraform.tfvars (no secrets there).

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "prefix" {
  description = "Variant resource name prefix"
  type        = string
}

variable "owner" {
  description = "Shown in tags and on the app's home page"
  type        = string
}

variable "app_name" {
  description = "Variant theme"
  type        = string
}

variable "vpc_cidr" {
  type = string
}

variable "traffic_pattern" {
  type = string
  validation {
    condition     = contains(["steady", "spiky", "scheduled-peaks"], var.traffic_pattern)
    error_message = "traffic_pattern must be steady, spiky or scheduled-peaks."
  }
}

variable "rpo_hours" {
  type = number
}

variable "rto_hours" {
  type = number
}

variable "monthly_budget_usd" {
  type = number
}

variable "db_engine" {
  type = string
  validation {
    condition     = var.db_engine == "mysql"
    error_message = "This platform implements the MySQL variant."
  }
}

variable "clickhouse_required" {
  type = bool
}

variable "cluster_type" {
  type = string
}

variable "hpa_cpu_target" {
  type = number
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

# --- platform sizing and environment -------------------------------------------

variable "alert_email" {
  description = "Where alarms and budget alerts are sent (confirm the SNS e-mail)"
  type        = string
}

variable "use_lab_role" {
  description = "AWS Academy Learner Lab: reuse LabRole/LabInstanceProfile (IAM creation is blocked). false = create least-privilege roles."
  type        = bool
  default     = true
}

variable "create_budget" {
  description = "Create the AWS Budget (some Learner Lab accounts deny budgets:*; then set it in the console)"
  type        = bool
  default     = true
}

variable "enable_dlm" {
  description = "Scheduled EBS snapshots with Data Lifecycle Manager (set false if the lab denies dlm:*)"
  type        = bool
  default     = true
}

variable "github_repo" {
  description = "owner/repo, used for the GitHub OIDC deploy role when use_lab_role = false"
  type        = string
  default     = ""
}

variable "node_instance_type" {
  type    = string
  default = "t3.small"
}

variable "server_instance_type" {
  type    = string
  default = "t3.small"
}

variable "db_instance_type" {
  type    = string
  default = "t3.small"
}

variable "nat_instance_type" {
  type    = string
  default = "t3.nano"
}

variable "agent_min" {
  type    = number
  default = 2
}

variable "agent_max" {
  type    = number
  default = 4
}

variable "agent_use_spot" {
  description = "Run k3s agents on Spot capacity (cheaper; may be unavailable in Learner Lab)"
  type        = bool
  default     = false
}

variable "peak_schedule" {
  description = "scheduled-peaks: when to add nodes before the tutoring rush and remove them after"
  type = object({
    time_zone      = string
    scale_out_cron = string
    scale_in_cron  = string
    peak_desired   = number
  })
  default = {
    time_zone      = "Asia/Almaty"
    scale_out_cron = "30 16 * * 1-5"
    scale_in_cron  = "30 22 * * 1-5"
    peak_desired   = 3
  }
}
