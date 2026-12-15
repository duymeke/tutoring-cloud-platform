# Runbooks

All commands run from the repository root on your laptop, with Learner Lab credentials in `~/.aws/credentials`
(`AWS_REGION=us-east-1`). Operator scripts reach the VMs only through SSM — no SSH.

Tools: Terraform ≥ 1.6, AWS CLI v2, the **Session Manager plugin**, `jq`, Docker, `k6` (load test).

---

## 1. Build the platform from scratch

```bash
# 1.1 Remote state (once per AWS account)
cd infra/bootstrap
terraform init && terraform apply           # S3 state bucket + DynamoDB lock
terraform output -raw backend_hcl > ../envs/prod/backend.hcl
cd ../envs/prod

# 1.2 Edit terraform.tfvars: owner (name + student ID), alert_email
# 1.3 Apply — time it for the "destroy and re-apply" evidence
terraform init -backend-config=backend.hcl
time terraform apply                         # ~8–12 min
```

Then: **confirm the SNS e-mail** ("AWS Notification - Subscription Confirmation") or alarms will not reach you.

The VMs keep bootstrapping for ~5 more minutes (MySQL install, k3s install, agents joining). Check:

```bash
scripts/ops/kubectl.sh get nodes -o wide -L topology.kubernetes.io/zone   # 1 server + 2 agents Ready
```

If `create_budget = true` fails with AccessDenied in Learner Lab, set it to `false`, re-apply, and create the $25
budget in the Billing console by hand (screenshot it).

## 2. Deploy the app

**Through CI (normal path).** In GitHub → Settings → Secrets and variables → Actions add
`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` (Learner Lab → AWS Details; refresh them every lab
session). Create an environment named `production`. Push to `main`: `test → secrets → iac → build → deploy`.

**By hand (first time, or CI credentials expired).**

```bash
SHA=$(git rev-parse HEAD)
ECR=$(terraform -chdir=infra/envs/prod output -raw ecr_repository_url)
aws ecr get-login-password | docker login -u AWS --password-stdin "${ECR%%/*}"
docker build -t "$ECR:$SHA" . && docker push "$ECR:$SHA"
scripts/ops/deploy.sh "$SHA"
URL=$(terraform -chdir=infra/envs/prod output -raw app_url)
curl -sk "$URL/info" | jq
```

## 3. Rollback

- Automatic: `tutoring-deploy` runs `kubectl rollout undo` when the new pods don't become ready in 300 s; the CI job fails.
- Manual: Actions → **rollback** → Run workflow → SHA of the last good release. Or `scripts/ops/deploy.sh <old-sha>`.
- Quick: `scripts/ops/kubectl.sh -n tutoring rollout undo deploy/tutoring-app`.

**Bad-release drill:** on a branch, change `DB_URL` host in `k8s/app/configmap.yaml` to `wrong.tutoring.internal`,
merge → deploy job fails on readiness, rolls back, old pods keep serving (probe shows no errors). Revert the commit.

## 4. Drills (run `scripts/ops/probe.sh` in a second terminal for each; stop it with Ctrl-C to get the summary)

### 4.1 Zero-downtime rolling update
`scripts/ops/kubectl.sh -n tutoring rollout restart deploy/tutoring-app` (or push a commit) while the probe runs.
Expected: `failed 0`. Why: `maxUnavailable: 0`, readiness on `/readyz`, `preStop sleep 8`, PDB.

### 4.2 Self-healing (pod and node)
```bash
scripts/ops/kubectl.sh -n tutoring delete pod -l app=tutoring-app --wait=false   # pods come back
aws ec2 terminate-instances --instance-ids <one agent id>                         # ASG replaces the node (~4 min)
```

### 4.2b Node drain (planned maintenance)
```bash
scripts/ops/kubectl.sh get nodes
scripts/ops/kubectl.sh drain <agent-node-name> --ignore-daemonsets --delete-emptydir-data --timeout=180s
scripts/ops/kubectl.sh -n tutoring get pods -o wide        # pods rescheduled, PDB kept 1+ available
scripts/ops/kubectl.sh uncordon <agent-node-name>
```

### 4.3 Zone failure (app tier)
```bash
scripts/ops/zone-failure.sh fail us-east-1a     # zone a agents gone, ASG launches only in b
scripts/ops/kubectl.sh -n tutoring get pods -o wide
scripts/ops/zone-failure.sh restore
```
Record: failed requests and longest outage from the probe, time until the replacement node is Ready.

### 4.4 DB failover (measures RTO/RPO for a replica promotion)
```bash
scripts/ops/db-failover.sh            # planned: fence, promote, repoint DNS, restart pods
# or: scripts/ops/db-failover.sh --crash  (stops the primary VM first)
```
Record: downtime of writes from the probe CSV; `last_item_id` printed by the promoted replica vs the last successful
write in the probe = data lost (RPO). Afterwards rebuild a replica (4.6).

### 4.5 Restore from backup (RTO 1 h)
```bash
aws s3 ls s3://$(terraform -chdir=infra/envs/prod output -raw bucket)/backups/mysql/ --recursive | tail -3
scripts/ops/db-restore.sh --simulate-loss     # DROP DATABASE, then restore the latest dump; prints total seconds
```
Take a manual dump right before if you want a small RPO: `scripts/ops/kubectl.sh` is not needed —
`aws ssm send-command ... mysql-backup` or wait for the 2-hourly cron (`/var/log/mysql-backup.log`).

### 4.6 Rebuild a replica after failover {#rebuild-replica}
Simplest: `terraform apply -replace='module.database.aws_instance.mysql[0]' -replace='module.database.aws_ebs_volume.data[0]'`
recreates the old primary empty; then on it (SSM session) point it at the new primary:
`CHANGE REPLICATION SOURCE TO SOURCE_HOST='<new primary ip>', SOURCE_USER='repl', SOURCE_PASSWORD='…', SOURCE_AUTO_POSITION=1, SOURCE_SSL=1; START REPLICA;`
(If binlogs were purged, load the latest dump first with `RESET MASTER` and `SET GLOBAL gtid_purged`.)

### 4.7 Load test + autoscaling
```bash
k6 run -e BASE_URL=$(terraform -chdir=infra/envs/prod output -raw app_url) loadtest/k6-peak.js
watch -n 10 scripts/ops/kubectl.sh -n tutoring get hpa,pods
```
Screens: k6 summary, Grafana "Tutoring sessions" dashboard, CloudWatch dashboard (requests, CPU, agents in service).

### 4.8 Alarm fires and resolves
Easiest: the 5xx alarm. Stop MySQL on the primary for ~2 minutes while the probe and some load run:
```bash
aws ssm start-session --target <primary id>      # then: sudo systemctl stop mysql; sleep 150; sudo systemctl start mysql
```
`/readyz` returns 503 → targets unhealthy → ALB 5xx > 10/min → e-mail "ALARM", then "OK" after MySQL is back.
Alternative: CPU alarm with `stress-ng --cpu 2 --timeout 600` on an agent.

### 4.9 Secrets rotation
`scripts/ops/rotate-app-rw.sh` — new `app_rw` password with zero downtime (MySQL dual password).

### 4.10 Destroy and re-apply (reproducibility)
```bash
cd infra/envs/prod
time terraform destroy
time terraform apply
```
Then redeploy (section 2). Record both times.

## 5. Access for screenshots

| What | How |
|---|---|
| Shell on any VM | `aws ssm start-session --target <instance id>` |
| kubectl | `scripts/ops/kubectl.sh <args>` |
| Grafana | `scripts/ops/tunnel.sh grafana` → http://localhost:3000 (admin / SSM `…/app/grafana_admin_password`) |
| Prometheus | `scripts/ops/tunnel.sh prometheus` → http://localhost:9090 (Alerts, Targets) |
| CloudWatch dashboard | `terraform output dashboard_url` |
| App logs, one request | CloudWatch → Logs Insights → Saved queries → `…/trace-request-id`; get an id with `curl -skI $URL/info \| grep x-request-id` |

## 6. Teardown after grading
```bash
terraform -chdir=infra/envs/prod destroy
cd infra/bootstrap && terraform destroy     # empty the state bucket versions first if it refuses
```
Screenshot: EC2 / VPC / Load balancers empty, Billing page.
