# Personal variant — CSS4005 final project. No secrets in this file.
prefix                  = "ci-dinmukhamed-suleim-7398"
app_name                = "Tutoring sessions"
owner                   = "Dinmukhamed Suleimenov - S23067737" # TODO: full name and student ID
vpc_cidr                = "10.125.0.0/16"
traffic_pattern         = "scheduled-peaks"
rpo_hours               = 4
rto_hours               = 1
monthly_budget_usd      = 25
db_engine               = "mysql"
clickhouse_required     = false
cluster_type            = "k3s-on-autoscaled-vms"
hpa_cpu_target          = 50
password_min_length     = 16
password_require_symbol = true
alert_cpu_pct           = 80
alert_5xx_per_min       = 10
backup_retention_days   = 14

# Environment
region       = "us-east-1"
alert_email  = "suleimenovdimash7@gmail.com" # TODO: your e-mail for alarms
use_lab_role = true                          # AWS Academy Learner Lab
github_repo  = ""                            # e.g. "your-github/css4005-final-project"
enable_dlm   = false                         # Learner Lab denies dlm:CreateLifecyclePolicy
