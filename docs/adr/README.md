# Architecture decision records

| # | Decision | Status |
|---|---|---|
| [0001](0001-single-nat-instance.md) | One NAT instance instead of NAT gateways | accepted |
| [0002](0002-k3s-on-autoscaled-vms.md) | k3s on autoscaled VMs, single server | accepted |
| [0003](0003-self-hosted-mysql-gtid-replication.md) | Self-hosted MySQL, GTID async replica, DNS failover | accepted |
| [0004](0004-secrets-and-learner-lab-iam.md) | Secrets in SSM Parameter Store; Learner Lab IAM gap | accepted |
| [0005](0005-self-signed-tls-on-alb.md) | Self-signed certificate on the ALB | accepted |
| [0006](0006-scheduled-plus-reactive-scaling.md) | Scheduled + reactive scaling for scheduled peaks | accepted |
| [0007](0007-deploy-through-ssm.md) | Deploy through SSM Run Command, no public Kubernetes API | accepted |
