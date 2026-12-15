# Evidence checklist (screenshots for the report)

Save each file in `docs/evidence/` with the given name. Commands are in [runbooks.md](runbooks.md).
Keep the AWS console region **N. Virginia (us-east-1)**. Crop to the useful part; the resource prefix
`ci-dinmukhamed-suleim-7398` should be visible where possible. Numbers marked **📏** must also be written down.

## A. Build and infrastructure (after `terraform apply`)

| # | File | Where | What must be visible |
|---|---|---|---|
| 01 | `01-terraform-apply.png` | terminal | end of `time terraform apply`: "Apply complete! Resources: N added" and the `real` time 📏 |
| 02 | `02-terraform-outputs.png` | terminal | `terraform output` (app_url, bucket, db_host…) |
| 03 | `03-state-backend.png` | S3 console | tfstate bucket: Versioning enabled, encryption, Block public access ON |
| 04 | `04-vpc-subnets.png` | VPC → Subnets, filter prefix | 6 subnets, CIDRs 10.125.1/2/11/12/21/22.0/24, 2 AZs |
| 05 | `05-route-tables.png` | VPC → Route tables | private RT: 0.0.0.0/0 → NAT instance ENI, S3 endpoint |
| 06 | `06-security-groups.png` | EC2 → Security groups | mysql SG inbound 3306 **from the k3s-node SG** (not a CIDR) |
| 07 | `07-nacl-db.png` | VPC → Network ACLs | DB NACL inbound/outbound rules |
| 08 | `08-ec2-instances.png` | EC2 → Instances | nat, k3s-server, 2× k3s-agent (both AZs), mysql-primary/replica, all running |
| 09 | `09-asg.png` | EC2 → Auto Scaling groups | min 2 / max 4, both subnets, **Automatic scaling** tab: target tracking + 2 scheduled actions |
| 10 | `10-alb-listeners.png` | EC2 → Load balancers | listeners 80 (redirect) and 443 (TLS policy), 2 AZs |
| 11 | `11-target-group-healthy.png` | Target groups | agents healthy, health check path `/readyz` |
| 12 | `12-s3-bucket.png` | S3 data bucket → Properties/Management | versioning, encryption, lifecycle rules (backups 14 days) |
| 13 | `13-ecr-images.png` | ECR repo | images tagged with git SHAs, immutable tags, scan results |
| 14 | `14-ssm-parameters.png` | Systems Manager → Parameter Store | SecureString params (values hidden!) |
| 15 | `15-no-ssh.png` | Session Manager session on a VM | `ss -tlnp` (no :22), `ls -l /etc/tutoring/secrets` (`-r--------`) |

## B. Kubernetes and the app

| # | File | Command / place | What |
|---|---|---|---|
| 16 | `16-nodes-zones.png` | `scripts/ops/kubectl.sh get nodes -L topology.kubernetes.io/zone` | nodes in 2 zones |
| 17 | `17-pods-spread.png` | `scripts/ops/kubectl.sh -n tutoring get pods,hpa,pdb -o wide` | 2+ pods on different nodes/zones, HPA 50 % |
| 18 | `18-app-https.png` | browser `app_url` | home page with your name, version = git SHA (certificate warning visible is fine) |
| 19 | `19-presigned-url.png` | `curl -skI $URL/api/items/<id>/attachment` after uploading a file | `307` with an S3 `X-Amz-Expires=300` link |
| 20 | `20-ci-pipeline.png` | GitHub Actions | green run: test, gitleaks, iac, build, deploy |
| 21 | `21-ci-scans.png` | Actions run → artifacts / logs | Trivy image table, gitleaks "no leaks found" |
| 22 | `22-rollback.png` | failed bad-release deploy log | "rollout … failed readiness — rolling back", probe with 0 failures |

## C. Database and security

| # | File | Command | What |
|---|---|---|---|
| 23 | `23-replication.png` | SSM on replica: `sudo mysql -e "SHOW REPLICA STATUS\G"` | `Replica_IO/SQL_Running: Yes`, `Auto_Position: 1`, lag 0 |
| 24 | `24-role-checks.png` | `scripts/ops/db-role-checks.sh` | each role: allowed ✓ and **ERROR 1142/1227 denied** |
| 25 | `25-password-policy.png` | same script, bottom part | MySQL **ERROR 1819** for the weak password, app `"ok": false` / `true` |
| 26 | `26-backups-s3.png` | S3 → `backups/mysql/…` | dump files every 2 h |
| 27 | `27-snapshots.png` | EC2 → Snapshots / Lifecycle Manager | DLM policy every 4 h, retain 14 days, snapshots |

## D. Drills (📏 = write the number into the report table)

| # | File | Drill | Numbers |
|---|---|---|---|
| 28 | `28-rolling-update-probe.png` | 4.1 | probe summary: failed 0 📏 |
| 29 | `29-self-healing.png` | 4.2 | pod/node replaced, time to Ready 📏 |
| 30 | `30-zone-failure.png` | 4.3 | probe summary (failed, longest outage) 📏, pods moved to the other zone |
| 31 | `31-db-failover.png` | 4.4 | script output + probe: write downtime 📏, data lost 📏 |
| 32 | `32-restore.png` | 4.5 | "RESTORED in N s" 📏 (≤ 3600), dump timestamp = recovery point 📏 |
| 33 | `33-load-test-k6.png` | 4.7 | k6 summary (p95, error rate) 📏 |
| 34 | `34-hpa-scaling.png` | 4.7 | HPA replicas growing / Grafana panel |
| 35 | `35-asg-scaling.png` | 4.7 | CloudWatch "Agents in service" rising |
| 36 | `36-destroy-reapply.png` | 4.10 | `real` times of destroy and apply 📏 |

## E. Monitoring and cost

| # | File | Where | What |
|---|---|---|---|
| 37 | `37-cw-dashboard.png` | CloudWatch dashboard | all widgets with data |
| 38 | `38-grafana.png` | Grafana (tunnel) | RED panels, HPA replicas, pod restarts |
| 39 | `39-alarms-list.png` | CloudWatch → Alarms | 6+ alarms incl. CPU > 80, 5xx > 10/min |
| 40 | `40-alarm-firing.png` | Alarms + e-mail | alarm in ALARM, e-mail received |
| 41 | `41-alarm-resolved.png` | same | back to OK, "OK" e-mail |
| 42 | `42-logs-insights-request-id.png` | Logs Insights saved query | one `request_id` across log lines |
| 43 | `43-budget.png` | Billing → Budgets | $25 budget with alerts |
| 44 | `44-pricing-calculator.png` | calculator.aws | 24/7 monthly estimate 📏 |
| 45 | `45-actual-spend.png` | Billing / Learner Lab budget panel | actual spend 📏 |
| 46 | `46-teardown.png` | after `terraform destroy` | empty EC2/VPC/LB lists |

## F. Extra items the assignment asks for

| # | File | Command | What |
|---|---|---|---|
| 47 | `47-db-unreachable.png` | laptop: `nc -vz -w 5 <alb-dns> 3306`; console: MySQL instances have **no public IP**; from a k3s agent `nc -vz 10.125.21.10 3306` works | DB not reachable from the internet, reachable from the app tier |
| 48 | `48-node-drain.png` | `scripts/ops/kubectl.sh drain <agent-node> --ignore-daemonsets --delete-emptydir-data` + probe | pods move, probe failed 0, then `uncordon` |
| 49 | `49-shared-cluster-ui.png` (optional) | Prometheus → Alerts / Targets | all targets UP |
